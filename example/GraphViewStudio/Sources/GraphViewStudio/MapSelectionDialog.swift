import AppKit

/// The choice of what to map, shown after a project is analyzed: one checkbox per kind of node, module and relation,
/// each with how many the analysis found, and the size of the map the choice would make, kept up to date. It also
/// says where the calls come from (verified by the compiler or estimated from syntax) and lets the user turn the
/// compiler step off, or on for the next analysis.
@MainActor
final class MapSelectionForm: NSStackView {
    /// The analysis the map is built from: the one given, or its syntactic alternative while the compiler is off.
    private(set) var analysis: ProjectAnalysis
    private let analyzed: ProjectAnalysis
    private(set) var selection: MapSelection
    /// Whether calls are to be verified by the compiler (the user's preference).
    private(set) var verifiesCalls: Bool
    /// Called after every change of the selection.
    var onChange: (() -> Void)?
    /// Called when the user turns the compiler step on or off.
    var onVerifyCallsChange: ((Bool) -> Void)?
    let totalsLabel = StudioTheme.label("", size: 12, weight: .semibold)
    let callSourceLabel = StudioTheme.label("", size: 11, color: StudioTheme.textSecondary)
    let compilerCheckbox = NSButton(checkboxWithTitle: "Verify calls with the compiler (builds the package; can be slow)",
                                    target: nil, action: nil)
    private var columns = NSStackView()
    private var footerWidth: NSLayoutConstraint?
    private let footer = NSStackView()
    private var kindBoxes: [String: NSButton] = [:]
    private var moduleBoxes: [String: NSButton] = [:]
    private var relationBoxes: [String: NSButton] = [:]
    private static let columnWidth: CGFloat = 176
    /// Lists longer than this scroll.
    private static let visibleRows = 16

    init(analysis: ProjectAnalysis, selection: MapSelection, verifiesCalls: Bool = false) {
        analyzed = analysis
        self.analysis = verifiesCalls ? analysis : analysis.withSyntacticCalls()
        self.selection = selection
        self.verifiesCalls = verifiesCalls
        super.init(frame: NSRect(x: 0, y: 0, width: Self.columnWidth * 3 + 32, height: 0))
        orientation = .vertical
        alignment = .leading
        spacing = 10
        addArrangedSubview(makeColumns())

        compilerCheckbox.target = self
        compilerCheckbox.action = #selector(compilerToggled)
        compilerCheckbox.font = StudioTheme.font(11)
        compilerCheckbox.controlSize = .small
        compilerCheckbox.state = verifiesCalls ? .on : .off
        callSourceLabel.identifier = NSUserInterfaceItemIdentifier("mapSelectionCallSource")
        let calls = NSStackView(views: [callSourceLabel, compilerCheckbox])
        calls.orientation = .vertical
        calls.alignment = .leading
        calls.spacing = 4
        addArrangedSubview(calls)

        let all = NSButton(title: "Select All", target: self, action: #selector(checkAll))
        let none = NSButton(title: "Select None", target: self, action: #selector(checkNone))
        for button in [all, none] {
            button.controlSize = .small
            button.font = StudioTheme.font(11)
        }
        totalsLabel.identifier = NSUserInterfaceItemIdentifier("mapSelectionTotals")
        for view in [totalsLabel, NSView(), all, none] as [NSView] { footer.addArrangedSubview(view) }
        footer.orientation = .horizontal
        footer.spacing = 8
        addArrangedSubview(footer)
        footerWidth = footer.widthAnchor.constraint(equalTo: columns.widthAnchor)
        footerWidth?.isActive = true
        refresh()
        layoutSubtreeIfNeeded()
        frame.size = fittingSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Whether the selection keeps any node.
    var canGenerate: Bool { analysis.totals(for: selection).nodes > 0 }

    func kindCheckbox(_ id: String) -> NSButton? { kindBoxes[id] }
    func moduleCheckbox(_ name: String) -> NSButton? { moduleBoxes[name] }
    func relationCheckbox(_ id: String) -> NSButton? { relationBoxes[id] }

    /// Checks or unchecks every box.
    func setAll(included: Bool) {
        selection = included ? .everything : MapSelection(
            excludedKinds: Set(analysis.kinds.map(\.id)), excludedModules: Set(analysis.modules.map(\.id)),
            excludedRelations: Set(analysis.relations.map(\.id)))
        refresh()
        onChange?()
    }

    private func makeColumns() -> NSStackView {
        kindBoxes = [:]
        moduleBoxes = [:]
        relationBoxes = [:]
        columns = NSStackView()
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.spacing = 16
        columns.addArrangedSubview(column("Kinds", analysis.kinds, prefix: "kind", boxes: &kindBoxes))
        columns.addArrangedSubview(column("Modules", analysis.modules, prefix: "module", boxes: &moduleBoxes))
        columns.addArrangedSubview(column("Relations", analysis.relations, prefix: "relation", boxes: &relationBoxes))
        return columns
    }

    /// Turning the compiler off shows the syntactic calls at once; turning it on shows the compiler's when the
    /// analysis has them, and otherwise takes effect at the next analysis.
    @objc private func compilerToggled() {
        verifiesCalls = compilerCheckbox.state == .on
        let replacement = verifiesCalls ? analyzed : analyzed.withSyntacticCalls()
        if replacement.document != analysis.document {
            analysis = replacement
            let old = columns
            let position = arrangedSubviews.firstIndex(of: old) ?? 0
            removeArrangedSubview(old)
            old.removeFromSuperview()
            insertArrangedSubview(makeColumns(), at: position)
            footerWidth?.isActive = false
            footerWidth = footer.widthAnchor.constraint(equalTo: columns.widthAnchor)
            footerWidth?.isActive = true
            layoutSubtreeIfNeeded()
            frame.size = fittingSize
        } else {
            analysis = replacement
        }
        refresh()
        onVerifyCallsChange?(verifiesCalls)
        onChange?()
    }

    private func column(_ title: String, _ entries: [ProjectAnalysis.Entry], prefix: String,
                        boxes: inout [String: NSButton]) -> NSView {
        // Flipped, so that a list in a scroll view starts at its top.
        let list = FlippedStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 3
        for entry in entries {
            let box = NSButton(checkboxWithTitle: "\(entry.name) (\(entry.count))", target: self, action: #selector(toggled(_:)))
            box.font = StudioTheme.font(12)
            box.controlSize = .small
            box.identifier = NSUserInterfaceItemIdentifier("\(prefix):\(entry.id)")
            boxes[entry.id] = box
            list.addArrangedSubview(box)
        }
        if entries.isEmpty {
            list.addArrangedSubview(StudioTheme.label("None found", size: 11, color: StudioTheme.textTertiary))
        }
        let section = NSStackView()
        section.orientation = .vertical
        section.alignment = .leading
        section.spacing = 6
        section.addArrangedSubview(StudioTheme.sectionLabel(title))
        if entries.count > Self.visibleRows {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            list.frame.size = list.fittingSize
            scroll.documentView = list
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(Self.visibleRows) * 20).isActive = true
            scroll.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
            section.addArrangedSubview(scroll)
        } else {
            section.addArrangedSubview(list)
        }
        section.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
        return section
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let identifier = sender.identifier?.rawValue, let colon = identifier.firstIndex(of: ":") else { return }
        let id = String(identifier[identifier.index(after: colon)...])
        let included = sender.state == .on
        switch identifier[..<colon] {
        case "kind": selection.setKind(id, included: included)
        case "module": selection.setModule(id, included: included)
        default: selection.setRelation(id, included: included)
        }
        refresh()
        onChange?()
    }

    @objc private func checkAll() { setAll(included: true) }
    @objc private func checkNone() { setAll(included: false) }

    private func refresh() {
        for (id, box) in kindBoxes { box.state = selection.includesKind(id) ? .on : .off }
        for (name, box) in moduleBoxes { box.state = selection.includesModule(name) ? .on : .off }
        for (id, box) in relationBoxes { box.state = selection.includesRelation(id) ? .on : .off }
        let totals = analysis.totals(for: selection)
        totalsLabel.stringValue = "\(totals.nodes) nodes • \(totals.links) links"
        totalsLabel.textColor = totals.nodes > 0 ? StudioTheme.textPrimary : StudioTheme.danger
        if let resolution = analysis.callResolution {
            callSourceLabel.stringValue = "Calls: " + resolution.summary
        } else {
            callSourceLabel.stringValue = "Calls: Estimated from syntax" + (verifiesCalls ? " (the compiler is used from the next analysis)" : "")
        }
        callSourceLabel.textColor = analysis.callResolution?.source == .compiler ? StudioTheme.textPrimary : StudioTheme.textSecondary
    }
}

private final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

extension MapEditorDialogs {
    /// Asks what to map once the project is analyzed; `nil` when cancelled. Generate is off while nothing is kept.
    /// The checkbox for the compiler step reads and writes ``CallVerificationPreference`` in `preferences`.
    static func mapSelection(analysis: ProjectAnalysis, initial: MapSelection,
                             preferences: UserDefaults = .standard) -> MapSelection? {
        let alert = NSAlert()
        alert.messageText = "Choose What to Map"
        let files = analysis.kinds.first { $0.id == GraphBuiltins.file.id }?.count ?? 0
        let nodes = analysis.document.nodes.count
        alert.informativeText = "“\(analysis.document.title)” was analyzed: \(files) file\(files == 1 ? "" : "s"), "
            + "\(nodes) node\(nodes == 1 ? "" : "s"), \(analysis.document.links.count) links. Uncheck what the map should leave out."
        alert.addButton(withTitle: "Generate")
        alert.addButton(withTitle: "Cancel")
        let form = MapSelectionForm(analysis: analysis, selection: initial,
                                    verifiesCalls: CallVerificationPreference.isEnabled(in: preferences))
        let generate = alert.buttons[0]
        generate.isEnabled = form.canGenerate
        form.onChange = { [weak form, weak alert] in
            generate.isEnabled = form?.canGenerate ?? false
            alert?.layout()
        }
        form.onVerifyCallsChange = { CallVerificationPreference.setEnabled($0, in: preferences) }
        alert.accessoryView = form
        alert.window.appearance = StudioTheme.appearance
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return form.selection
    }
}
