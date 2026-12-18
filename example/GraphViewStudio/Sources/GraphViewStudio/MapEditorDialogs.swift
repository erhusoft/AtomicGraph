import AppKit

@MainActor
final class NodeEditorForm: NSStackView {
    private let titleField: NSTextField
    private let moduleField: NSTextField
    private let appearancePicker: NodeAppearancePicker
    private let documentationView: NSTextView

    init(existing: ProjectMap.Node?) {
        titleField = NSTextField(string: existing?.name ?? "")
        let components = existing?.path.split(separator: "/") ?? []
        let inferredModule = components.count > 3 ? String(components[2]) : "Root"
        let module = existing?.module ?? (existing == nil ? "General" : inferredModule)
        moduleField = NSTextField(string: module)
        appearancePicker = NodeAppearancePicker(existing: existing, defaultColor: NodeAppearance.layer(for: module).color)
        documentationView = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 100))
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 0))
        orientation = .vertical
        alignment = .leading
        spacing = 6
        titleField.identifier = NSUserInterfaceItemIdentifier("nodeTitle")
        moduleField.identifier = NSUserInterfaceItemIdentifier("nodeModule")
        titleField.placeholderString = "Title"
        moduleField.placeholderString = "Module"
        let scroll = NSScrollView()
        scroll.identifier = NSUserInterfaceItemIdentifier("nodeDocumentation")
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        documentationView.string = existing?.documentation ?? ""
        documentationView.isVerticallyResizable = true
        documentationView.autoresizingMask = [.width]
        scroll.documentView = documentationView
        for item in [titleField, moduleField, appearancePicker, scroll] {
            addArrangedSubview(item)
            item.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        scroll.heightAnchor.constraint(equalToConstant: 110).isActive = true
        frame.size.height = fittingSize.height
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func values() throws -> MapEditorDialogs.NodeValues {
        let selected = try appearancePicker.selectedAppearance()
        return MapEditorDialogs.NodeValues(title: titleField.stringValue, module: moduleField.stringValue,
                                           documentation: documentationView.string,
                                           colorHex: selected.colorHex, symbolName: selected.symbolName)
    }
}

@MainActor
enum MapEditorDialogs {
    struct NodeValues {
        let title: String
        let module: String
        let documentation: String
        let colorHex: String?
        let symbolName: String?
    }

    static func node(_ existing: ProjectMap.Node?) -> NodeValues? {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "New Node" : "Edit Node"
        alert.informativeText = "Choose a color and an SF Symbol for the node."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let form = NodeEditorForm(existing: existing)
        alert.accessoryView = form
        alert.window.appearance = StudioTheme.appearance
        while alert.runModal() == .alertFirstButtonReturn {
            do {
                return try form.values()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        return nil
    }

    /// The name of a new port on a card, or `nil` when cancelled.
    static func portName() -> String? {
        let alert = NSAlert()
        alert.messageText = "Add Port"
        alert.informativeText = "Links can be wired to and from this row in the Cards view."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    static func connection(nodes: [ProjectMap.Node], selectedID: String?, existing: ProjectMap.Edge? = nil) -> (String, String, String)? {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "New Connection" : "Edit Connection"
        alert.informativeText = "Choose the source and destination nodes."
        alert.addButton(withTitle: existing == nil ? "Connect" : "Save")
        alert.addButton(withTitle: "Cancel")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 100)
        let from = NSPopUpButton()
        let to = NSPopUpButton()
        for node in nodes {
            let title = node.path.isEmpty ? node.name : "\(node.name) — \(node.path)"
            from.addItem(withTitle: title)
            to.addItem(withTitle: title)
        }
        if let index = nodes.firstIndex(where: { $0.id == (existing?.from ?? selectedID) }) { from.selectItem(at: index) }
        if let index = nodes.firstIndex(where: { $0.id == existing?.to }) {
            to.selectItem(at: index)
        } else if nodes.count > 1 {
            to.selectItem(at: from.indexOfSelectedItem == 0 ? 1 : 0)
        }
        let label = NSTextField(string: existing?.label ?? "")
        label.placeholderString = "Connection label (optional)"
        for item in [from, to, label] {
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn,
              nodes.indices.contains(from.indexOfSelectedItem), nodes.indices.contains(to.indexOfSelectedItem) else { return nil }
        return (nodes[from.indexOfSelectedItem].id, nodes[to.indexOfSelectedItem].id, label.stringValue)
    }

    static func chooseConnection(_ edges: [ProjectMap.Edge], nodes: [ProjectMap.Node], editing: Bool) -> ProjectMap.Edge? {
        let names = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.name) })
        let alert = NSAlert()
        alert.messageText = editing ? "Edit Connection" : "Delete Connection"
        alert.informativeText = editing ? "Choose the connection to edit." : "Choose the connection to delete."
        alert.addButton(withTitle: editing ? "Continue" : "Delete")
        alert.addButton(withTitle: "Cancel")
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
        for edge in edges {
            popup.addItem(withTitle: "\(names[edge.from] ?? edge.from) → \(names[edge.to] ?? edge.to) · \(edge.label ?? edge.kind.rawValue)")
        }
        alert.accessoryView = popup
        guard alert.runModal() == .alertFirstButtonReturn, edges.indices.contains(popup.indexOfSelectedItem) else { return nil }
        return edges[popup.indexOfSelectedItem]
    }

}

/// Edits a node type: its shape plus the color and symbol of ``NodeAppearancePicker``.
@MainActor
final class NodeTypeEditorForm: NSStackView {
    private let shapePopup = NSPopUpButton()
    private let appearancePicker: NodeAppearancePicker

    init(type: GraphNodeType) {
        appearancePicker = NodeAppearancePicker(colorHex: type.colorHex, symbolName: type.symbol,
                                                defaultColor: StudioTheme.neutralNode)
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 0))
        orientation = .vertical
        alignment = .leading
        spacing = 6
        shapePopup.identifier = NSUserInterfaceItemIdentifier("typeShape")
        shapePopup.addItems(withTitles: GraphNodeShape.allCases.map(\.title))
        shapePopup.selectItem(at: GraphNodeShape.allCases.firstIndex(of: type.shape) ?? 0)
        let label = NSTextField(labelWithString: "Shape")
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        for item in [label, shapePopup, appearancePicker] as [NSView] {
            addArrangedSubview(item)
            item.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        frame.size.height = fittingSize.height
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func values() throws -> (colorHex: String?, shape: GraphNodeShape, symbol: String?) {
        let appearance = try appearancePicker.selectedAppearance()
        let shape = GraphNodeShape.allCases[max(0, shapePopup.indexOfSelectedItem)]
        return (appearance.colorHex, shape, appearance.symbolName)
    }
}

extension MapEditorDialogs {
    static func nodeType(_ type: GraphNodeType) -> (colorHex: String?, shape: GraphNodeShape, symbol: String?)? {
        let alert = NSAlert()
        alert.messageText = "Edit Type “\(type.name)”"
        alert.informativeText = "Every node of this type uses this shape, color and SF Symbol unless it sets its own."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let form = NodeTypeEditorForm(type: type)
        alert.accessoryView = form
        alert.window.appearance = StudioTheme.appearance
        while alert.runModal() == .alertFirstButtonReturn {
            do {
                return try form.values()
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        return nil
    }
}
