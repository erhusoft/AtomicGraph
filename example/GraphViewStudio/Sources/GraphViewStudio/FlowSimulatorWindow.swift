import AppKit

@MainActor
final class FlowSimulatorWindow: NSWindowController, NSWindowDelegate {
    private let controller: FlowSimulatorController

    init(snapshot: @escaping () -> (FlowDesign, UserFlow)?) {
        controller = FlowSimulatorController(snapshot: snapshot)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 590),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Interaction Simulator"
        window.minSize = NSSize(width: 770, height: 520)
        window.isReleasedWhenClosed = false
        window.appearance = StudioTheme.appearance
        window.contentViewController = controller
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        controller.stopPlayback()
    }
}

@MainActor
final class FlowSimulatorController: NSViewController {
    private let snapshot: () -> (FlowDesign, UserFlow)?
    private(set) var simulator: FlowSimulator?
    private var playback: Task<Void, Never>?
    private let screenTitle = StudioTheme.label("", size: 22, weight: .semibold)
    private let screenPath = NSTextField(wrappingLabelWithString: "")
    private let status = StudioTheme.label("", size: 12, color: StudioTheme.textSecondary)
    private let clock = StudioTheme.label("", size: 12, weight: .medium, color: StudioTheme.textSecondary)
    private let triggers = FlowMenuButton(frame: .zero, pullsDown: false)
    private let startPicker = FlowMenuButton(frame: .zero, pullsDown: false)
    private let offsetX = FlowTextField(value: "0", monospaced: true)
    private let offsetY = FlowTextField(value: "0", monospaced: true)
    private let gestures = FlowGesturePad()
    private let alertText = NSTextField(wrappingLabelWithString: "")
    private let state = NSTextView()
    private let trace = NSTextView()
    private lazy var step = button("Step", "forward.frame", #selector(stepForward))
    private lazy var play = button("Run", "play.fill", #selector(runPlayback))
    private lazy var stop = button("Stop", "stop.fill", #selector(stopPressed))
    private lazy var timer = button("Next Timer", "timer", #selector(advanceTimer))
    private lazy var clear = button("Dismiss", "xmark", #selector(dismissAlert))
    private lazy var offsetFields = NSStackView(views: [StudioTheme.label("X", size: 11), offsetX,
                                                       StudioTheme.label("Y", size: 11), offsetY])
    private lazy var alertBox = NSStackView(views: [alertText, clear])

    init(snapshot: @escaping () -> (FlowDesign, UserFlow)?) {
        self.snapshot = snapshot
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 590))
        root.wantsLayer = true
        root.layer?.backgroundColor = StudioTheme.window.themed

        let title = StudioTheme.label("Interaction Simulator", size: 20, weight: .semibold)
        let subtitle = StudioTheme.label("Planned actions and navigation on a virtual clock", size: 12, color: StudioTheme.textSecondary)
        let heading = stack([title, subtitle], spacing: 4)
        let toolbar = NSStackView(views: [play, step, stop, button("Reset", "arrow.counterclockwise", #selector(resetPressed))])
        toolbar.spacing = 7
        let header = NSStackView(views: [heading, NSView(), toolbar])
        header.alignment = .centerY
        header.spacing = 12
        toolbar.setContentHuggingPriority(.required, for: .horizontal)
        play.keyEquivalent = "\r"

        let sidebar = makeSidebar()
        let stateScroll = makeLog(state)
        let traceScroll = makeLog(trace)
        let activity = stack([status, logTitle("VARIABLES"), stateScroll, logTitle("TRACE"), traceScroll], spacing: 9)
        stateScroll.heightAnchor.constraint(equalToConstant: 125).isActive = true
        traceScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        stateScroll.widthAnchor.constraint(equalTo: activity.widthAnchor).isActive = true
        traceScroll.widthAnchor.constraint(equalTo: activity.widthAnchor).isActive = true

        let columns = NSStackView(views: [sidebar, activity])
        columns.alignment = .top
        columns.spacing = 20
        sidebar.widthAnchor.constraint(equalToConstant: 275).isActive = true
        let container = stack([header, columns], spacing: 19)
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)
        NSLayoutConstraint.activate([
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            container.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            header.widthAnchor.constraint(equalTo: container.widthAnchor),
            columns.widthAnchor.constraint(equalTo: container.widthAnchor),
            activity.heightAnchor.constraint(equalTo: columns.heightAnchor),
            activity.widthAnchor.constraint(equalTo: columns.widthAnchor, constant: -295),
        ])
        view = root
        resetPressed()
    }

    private func makeSidebar() -> NSStackView {
        screenPath.font = StudioTheme.font(11.5)
        screenPath.textColor = StudioTheme.textSecondary
        screenPath.maximumNumberOfLines = 3
        let screenCard = stack([logTitle("CURRENT SCREEN"), screenTitle, screenPath], spacing: 7)
        screenCard.edgeInsets = NSEdgeInsets(top: 13, left: 13, bottom: 14, right: 13)
        StudioTheme.styleControl(screenCard, radius: 10)
        screenTitle.lineBreakMode = .byTruncatingTail
        screenTitle.widthAnchor.constraint(equalTo: screenCard.widthAnchor, constant: -26).isActive = true
        screenPath.widthAnchor.constraint(equalTo: screenCard.widthAnchor, constant: -26).isActive = true

        startPicker.target = self
        startPicker.action = #selector(resetPressed)
        startPicker.setAccessibilityLabel("Simulation start screen")
        triggers.target = self
        triggers.action = #selector(triggerChanged)
        triggers.setAccessibilityLabel("Trigger to fire")
        for field in [offsetX, offsetY] {
            field.widthAnchor.constraint(equalToConstant: 70).isActive = true
        }
        offsetX.setAccessibilityLabel("Horizontal displacement")
        offsetY.setAccessibilityLabel("Vertical displacement")
        offsetFields.spacing = 8
        gestures.onInput = { [weak self] x, y in self?.sendGesture(x: x, y: y) }
        gestures.heightAnchor.constraint(equalToConstant: 60).isActive = true
        let timeRow = NSStackView(views: [clock, timer])
        timeRow.alignment = .centerY
        timeRow.spacing = 9
        alertBox.orientation = .vertical
        alertBox.alignment = .leading
        alertBox.edgeInsets = NSEdgeInsets(top: 10, left: 11, bottom: 10, right: 11)
        alertBox.spacing = 7
        StudioTheme.styleControl(alertBox)
        alertText.textColor = StudioTheme.textPrimary
        alertText.font = StudioTheme.font(11.5)
        alertText.widthAnchor.constraint(equalTo: alertBox.widthAnchor, constant: -22).isActive = true

        let sidebar = stack([screenCard, startPicker, logTitle("TRIGGER"), triggers, offsetFields, gestures, timeRow, alertBox], spacing: 10)
        for row in [screenCard, startPicker, triggers, gestures, alertBox] as [NSView] {
            row.widthAnchor.constraint(equalTo: sidebar.widthAnchor).isActive = true
        }
        return sidebar
    }

    private func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func logTitle(_ text: String) -> NSTextField {
        StudioTheme.label(text, size: 10.5, weight: .semibold, color: StudioTheme.textSecondary)
    }

    private func button(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
        let tint: NSColor
        switch symbol {
        case "play.fill": tint = UserFlowDocumentView.actionColor
        case "stop.fill": tint = StudioTheme.danger
        default: tint = UserFlowDocumentView.plannedColor
        }
        return FlowPanelButton(title: title, symbol: symbol, tint: tint, target: self, action: action)
    }

    private func makeLog(_ view: NSTextView) -> NSScrollView {
        let scroll = StudioScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = StudioTheme.sidebar
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.masksToBounds = true
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = StudioTheme.border.themed
        scroll.hasVerticalScroller = true
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = StudioTheme.textPrimary
        view.backgroundColor = StudioTheme.sidebar
        view.textContainerInset = NSSize(width: 10, height: 8)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return scroll
    }

    private var selected: UserFlow.Event? {
        let id = triggers.selectedItem?.representedObject as? String
        return simulator?.availableTriggers.first { $0.id == id }
    }

    private func render() {
        guard let simulator else {
            screenTitle.stringValue = "No active project"
            return
        }
        screenTitle.stringValue = simulator.screenName ?? "No screen"
        screenPath.stringValue = simulator.navigation.map { layer in
            layer.presentation.rawValue.capitalized + " · " + simulator.name(of: layer.id)
        }.joined(separator: "\n")
        clock.stringValue = "Clock · " + UserFlow.seconds(simulator.time)
        if let deadline = simulator.nextChange {
            clock.toolTip = "Next scheduled change at " + UserFlow.seconds(deadline)
        } else {
            clock.toolTip = nil
        }

        let prior = triggers.selectedItem?.representedObject as? String
        let available = simulator.availableTriggers
        if triggers.itemArray.compactMap({ $0.representedObject as? String }) != available.map(\.id) || triggers.numberOfItems == 0 {
            triggers.removeAllItems()
            for event in available {
                let disabled = event.presentation?.disabled == true
                triggers.addChoice(event.title + (disabled ? " · Disabled" : ""), value: event.id,
                                   symbol: UserFlowDocumentView.eventSymbol(event.kind),
                                   tint: disabled ? StudioTheme.textTertiary : UserFlowDocumentView.actionColor)
            }
            if let index = available.firstIndex(where: { $0.id == prior }) { triggers.selectItem(at: index) }
            else if !available.isEmpty { triggers.selectItem(at: 0) }
            else { triggers.addChoice("No planned triggers", symbol: "hand.raised.slash", tint: StudioTheme.textTertiary) }
        }
        triggers.isEnabled = !available.isEmpty && playback == nil
        alertBox.isHidden = simulator.alert == nil
        alertText.stringValue = simulator.alert.map { "Simulated alert\n" + $0 } ?? ""

        switch simulator.status {
        case .idle: status.stringValue = "Ready"
        case .running: status.stringValue = playback == nil ? "Ready to step" : "Running"
        case .waiting: status.stringValue = "Waiting on the virtual clock"
        case .failed: status.stringValue = "Stopped with an error"
        case .cancelled: status.stringValue = "Stopped"
        }
        if simulator.activeAnimations > 0 { status.stringValue += " · Animation active" }
        status.textColor = simulator.status == .failed ? StudioTheme.danger : StudioTheme.textSecondary
        state.string = simulator.variables.isEmpty ? "No project variables." : simulator.variables.keys.sorted().map {
            "\($0) = \(simulator.variables[$0]?.description ?? "")"
        }.joined(separator: "\n")
        let storage = NSMutableAttributedString(string: "")
        for entry in simulator.trace {
            let time = String(format: "%7.3f", entry.time)
            let color: NSColor
            switch entry.kind {
            case .error: color = StudioTheme.danger
            case .event: color = StudioTheme.accent
            case .clock: color = StudioTheme.textTertiary
            default: color = StudioTheme.textPrimary
            }
            storage.append(NSAttributedString(string: "\(time) s  \(entry.message)\n",
                                              attributes: [.foregroundColor: color, .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)]))
        }
        trace.textStorage?.setAttributedString(storage)
        trace.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
        updateControls()
    }

    private func updateControls() {
        let canFire = selected.map { $0.presentation?.disabled != true && $0.kind != "onTimer" } ?? false
        let canContinue = simulator?.status == .running || simulator?.status == .waiting
        let manual = playback == nil
        play.isEnabled = manual && (canFire || canContinue)
        step.isEnabled = manual && (canFire || canContinue)
        stop.isEnabled = !manual || canContinue || simulator?.nextTimer != nil
        timer.isEnabled = manual && simulator?.nextTimer != nil
        offsetFields.isHidden = selected?.kind != "onDrag" && selected?.kind != "onScroll"
        gestures.isHidden = offsetFields.isHidden
        gestures.acceptsInput = manual && !canContinue && canFire
        gestures.kind = selected?.kind == "onDrag" ? .drag : .scroll
    }

    @objc private func triggerChanged() { updateControls() }

    @objc func resetPressed() {
        stopPlayback()
        let prior = startPicker.selectedItem?.representedObject as? String
        startPicker.removeAllItems()
        startPicker.addChoice("Project start", symbol: "bolt.fill", tint: StudioTheme.vivid(0xFACC15))
        if let (design, flow) = snapshot() {
            for screen in flow.screens {
                startPicker.addChoice("Start at " + screen.name, value: screen.id, symbol: "rectangle.portrait", tint: StudioTheme.accent)
            }
            simulator = FlowSimulator(design: design, flow: flow)
            if let prior, let index = startPicker.itemArray.firstIndex(where: { $0.representedObject as? String == prior }) {
                startPicker.selectItem(at: index)
                simulator?.reset(startingAt: prior)
            }
        } else {
            simulator = nil
        }
        triggers.removeAllItems()
        render()
    }

    @objc private func stopPressed() {
        stopPlayback()
        simulator?.cancel()
        render()
    }

    @objc private func dismissAlert() {
        simulator?.clearAlert()
        render()
    }

    @objc private func advanceTimer() {
        simulator?.advanceToNextTimer()
        render()
    }

    @objc private func stepForward() {
        queueSelectionIfIdle()
        advanceOneStep()
        render()
    }

    @objc private func runPlayback() {
        guard playback == nil else { return }
        queueSelectionIfIdle()
        playPending()
    }

    private func playPending() {
        playback = Task { [weak self] in
            while !Task.isCancelled, let self, simulator?.status == .running || simulator?.status == .waiting {
                advanceOneStep()
                render()
                try? await Task.sleep(for: .milliseconds(85))
            }
            guard !Task.isCancelled, let self else { return }
            playback = nil
            render()
        }
        render()
    }

    private func advanceOneStep() {
        if simulator?.status == .waiting { simulator?.advanceToNextWork() }
        else { simulator?.step() }
    }

    func stopPlayback() {
        playback?.cancel()
        playback = nil
    }

    private func queueSelectionIfIdle() {
        guard let selected, simulator?.status != .running, simulator?.status != .waiting else { return }
        let input: FlowSimulator.Input = selected.kind == "onDrag" || selected.kind == "onScroll"
            ? .offset(x: Double(offsetX.stringValue) ?? .nan, y: Double(offsetY.stringValue) ?? .nan) : .none
        simulator?.fire(selected.id, input: input)
    }

    private func sendGesture(x: Double, y: Double) {
        guard let selected, playback == nil else { return }
        offsetX.stringValue = String(x)
        offsetY.stringValue = String(y)
        simulator?.fire(selected.id, input: .offset(x: x, y: y))
        playPending()
    }
}

@MainActor
private final class FlowGesturePad: NSView {
    enum Kind { case drag, scroll }

    var kind: Kind = .drag {
        didSet {
            label.stringValue = kind == .drag ? "Drag here or enter X and Y" : "Scroll here or enter X and Y"
            setAccessibilityLabel(label.stringValue)
        }
    }
    var acceptsInput = true
    var onInput: ((Double, Double) -> Void)?
    private var origin: NSPoint?
    private let label = StudioTheme.label("", size: 11, color: StudioTheme.textSecondary)

    init() {
        super.init(frame: .zero)
        StudioTheme.styleControl(self)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        kind = .drag
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        if acceptsInput, kind == .drag { origin = event.locationInWindow }
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = origin else { return }
        origin = nil
        guard acceptsInput, kind == .drag else { return }
        let end = event.locationInWindow
        onInput?(end.x - start.x, start.y - end.y)
    }

    override func scrollWheel(with event: NSEvent) {
        guard acceptsInput, kind == .scroll else { return }
        onInput?(event.scrollingDeltaX, event.scrollingDeltaY)
    }
}
