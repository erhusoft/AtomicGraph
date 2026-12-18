import AppKit

/// What the rule HUD shows at one moment.
struct RuleHUDSnapshot {
    struct Engine {
        var name: String
        var nodes: UInt64
        var edges: UInt64
        var updates: UInt64
        var invalidations: UInt64
        var changes: UInt64
        var transactions: UInt64
    }
    var rules: [String: Int]
    var tickDuration: TimeInterval
    var drawDuration: TimeInterval
    var framesPerSecond: Double
    var visibleNodes: Int
    var visibleEdges: Int
    var engines: [Engine]
}

/// Live engine counters, rule evaluations, and frame timings (⌥⌘D).
@MainActor
final class RuleHUDView: NSVisualEffectView {
    var provider: (() -> RuleHUDSnapshot)?
    var onReset: (() -> Void)?
    private let body = NSTextField(labelWithString: "")
    private var timer: Timer?
    private var previous: (time: CFTimeInterval, rules: [String: Int], engines: [RuleHUDSnapshot.Engine])?
    private var baseline: [String: RuleHUDSnapshot.Engine] = [:]
    private(set) var renderedText = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        StudioTheme.fill(self, with: StudioTheme.panel)
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = StudioTheme.border.themed
        setAccessibilityLabel("AtomicGraph stats")
        let title = StudioTheme.sectionLabel("ATOMICGRAPH STATS")
        let reset = NSButton(title: "Reset", target: self, action: #selector(resetTapped))
        reset.isBordered = false
        reset.font = StudioTheme.font(10.5, .medium)
        reset.contentTintColor = StudioTheme.accent
        body.font = StudioTheme.mono(10.5)
        body.textColor = StudioTheme.textSecondary
        body.maximumNumberOfLines = 0
        for view in [title, reset, body] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            reset.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            reset.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            body.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            body.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            body.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            body.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            widthAnchor.constraint(equalToConstant: 355),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHidden: Bool {
        didSet { isHidden ? stop() : start() }
    }

    private func start() {
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        previous = nil
    }

    /// Reads a fresh snapshot and redraws the text.
    func refresh() {
        guard let snapshot = provider?() else { return }
        let now = CACurrentMediaTime()
        let elapsed = previous.map { now - $0.time } ?? 0
        var lines: [String] = []
        lines.append("FORCE VIEW  \(snapshot.visibleNodes) nodes · \(snapshot.visibleEdges) edges")
        lines.append("")
        for engine in snapshot.engines {
            let base = baseline[engine.name]
            let prior = previous?.engines.first { $0.name == engine.name }
            func shown(_ value: UInt64, _ start: UInt64?) -> UInt64 { value >= (start ?? 0) ? value - (start ?? 0) : 0 }
            func rate(_ value: UInt64, _ old: UInt64?) -> String {
                guard elapsed > 0, let old else { return "0/s" }
                return String(format: "%.0f/s", Double(value >= old ? value - old : 0) / elapsed)
            }
            lines.append(engine.name.uppercased())
            lines.append("  attrs \(engine.nodes) · deps \(engine.edges)")
            lines.append("  updates \(shown(engine.updates, base?.updates))  \(rate(engine.updates, prior?.updates))")
            lines.append("  invalidations \(shown(engine.invalidations, base?.invalidations))  \(rate(engine.invalidations, prior?.invalidations))")
            lines.append("  changes \(shown(engine.changes, base?.changes)) · transactions \(shown(engine.transactions, base?.transactions))")
        }
        lines.append("")
        lines.append("RULE RE-EVALUATIONS")
        let width = max(18, snapshot.rules.keys.map(\.count).max() ?? 0)
        lines.append("rule".padding(toLength: width, withPad: " ", startingAt: 0) + "   total    /s")
        for (rule, total) in snapshot.rules.sorted(by: { $0.key < $1.key }) {
            let delta = total - (previous?.rules[rule] ?? total)
            let rate = elapsed > 0 ? Double(max(0, delta)) / elapsed : 0
            lines.append(rule.padding(toLength: width, withPad: " ", startingAt: 0)
                         + String(format: " %7d %5.0f", total, rate))
        }
        if snapshot.rules.isEmpty { lines.append("no evaluations since reset") }
        lines.append("")
        lines.append(String(format: "frame  tick %.2f ms · draw %.2f ms", snapshot.tickDuration * 1000, snapshot.drawDuration * 1000))
        lines.append(String(format: "       %d nodes · %.0f fps", snapshot.visibleNodes, snapshot.framesPerSecond))
        renderedText = lines.joined(separator: "\n")
        body.stringValue = renderedText
        previous = (now, snapshot.rules, snapshot.engines)
    }

    @objc private func resetTapped() {
        baseline = Dictionary(uniqueKeysWithValues: (provider?().engines ?? []).map { ($0.name, $0) })
        onReset?()
        previous = nil
        refresh()
    }
}
