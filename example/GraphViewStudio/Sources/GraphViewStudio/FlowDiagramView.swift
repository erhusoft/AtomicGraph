import AppKit

/// Places the Tree view's rows as a left-to-right flowchart: one column per depth, a leaf per line in the order the
/// code has, and each row level with the middle of its children, like a fork. Built with loops over the rows (which
/// come depth first), so a chain of any depth lays out without recursion.
enum FlowDiagramLayout {
    static let columnGap: CGFloat = 56
    static let rowGap: CGFloat = 14
    static let margin: CGFloat = 32

    struct Result {
        var frames: [String: CGRect] = [:]
        /// Each row's parent, for the links.
        var parents: [String: String] = [:]
        var size: CGSize = .zero
    }

    static func layout(_ rows: [FlowTreeRow], size: (FlowTreeRow) -> CGSize) -> Result {
        var result = Result()
        guard !rows.isEmpty else { return result }
        let sizes = rows.map(size)
        var columnWidths: [Int: CGFloat] = [:]
        for (row, rowSize) in zip(rows, sizes) { columnWidths[row.depth] = max(columnWidths[row.depth] ?? 0, rowSize.width) }
        let deepest = rows.map(\.depth).max() ?? 0
        var columnX: [CGFloat] = []
        var x = margin
        for depth in 0...deepest {
            columnX.append(x)
            x += (columnWidths[depth] ?? 0) + columnGap
        }
        // Parents and children, from the depth-first order.
        var children = Array(repeating: [Int](), count: rows.count)
        var stack: [Int] = []
        for index in rows.indices {
            while let last = stack.last, rows[last].depth >= rows[index].depth { stack.removeLast() }
            if let parent = stack.last {
                children[parent].append(index)
                result.parents[rows[index].id] = rows[parent].id
            }
            stack.append(index)
        }
        // Leaves take the next line, top to bottom; then each parent, children first, sits between its first and
        // last child. Going backwards through a depth-first order visits every child before its parent.
        var midY = Array(repeating: CGFloat(0), count: rows.count)
        var cursor = margin
        for index in rows.indices where children[index].isEmpty {
            midY[index] = cursor + sizes[index].height / 2
            cursor += sizes[index].height + rowGap
        }
        for index in rows.indices.reversed() where !children[index].isEmpty {
            midY[index] = (midY[children[index].first!] + midY[children[index].last!]) / 2
        }
        for index in rows.indices {
            result.frames[rows[index].id] = CGRect(x: columnX[rows[index].depth], y: midY[index] - sizes[index].height / 2,
                                                   width: sizes[index].width, height: sizes[index].height)
        }
        result.size = CGSize(width: x - columnGap + margin, height: cursor - rowGap + margin)
        return result
    }
}

/// The Tree view's rows drawn as a flowchart: the trigger, conditions as decision boxes with pointed ends, branches as
/// colored labels, calls as boxes that open with their badge, and curved links from each row to its children.
///
/// The list (``FlowTreeDocumentView``) keeps the selection and what is open; the diagram shows the same rows and
/// sends clicks and keys to it, so switching between the two keeps everything.
@MainActor
final class FlowDiagramView: PanningDocumentView {
    weak var list: FlowTreeDocumentView?
    var colorForModule: ((String) -> NSColor)?
    private var rows: [FlowTreeRow] = []
    private var layoutResult = FlowDiagramLayout.Result()

    private static let height: CGFloat = 36
    private static let branchHeight: CGFloat = 24
    private static let triggerHeight: CGFloat = 42
    private static let badge: CGFloat = 18

    // MARK: Layout

    private static func titleFont(_ kind: FlowTreeRow.Kind) -> NSFont {
        switch kind {
        case .trigger: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        case .condition: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        case .branch: StudioTheme.font(10.5, .bold)
        default: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
        }
    }

    private static let moduleFont = StudioTheme.font(10, .semibold)
    private static let lineFont = StudioTheme.mono(9.5, .medium)

    private func text(of row: FlowTreeRow) -> (owner: String, title: String) {
        (row.owner.map { $0 + "." } ?? "", row.title)
    }

    private func boxSize(of row: FlowTreeRow) -> CGSize {
        let font = Self.titleFont(row.kind)
        let (owner, title) = text(of: row)
        let titleWidth = ((owner + title) as NSString).size(withAttributes: [.font: font]).width
        switch row.kind {
        case .branch:
            return CGSize(width: min(titleWidth, 320) + 20, height: Self.branchHeight)
        case .condition:
            // Both pointed ends, the icon, a gap and the line number.
            return CGSize(width: min(titleWidth, 420) + Self.height + 30 + (row.line == nil ? 0 : 38), height: Self.height)
        default:
            let module = row.module.map { ($0 as NSString).size(withAttributes: [.font: Self.moduleFont]).width + 20 } ?? 0
            let badge = row.hasChildren ? Self.badge + 8 : 0
            let note: CGFloat = row.kind == .recursion ? 18 : 0
            return CGSize(width: min(titleWidth, 420) + 40 + module + badge + note,
                          height: row.kind == .trigger ? Self.triggerHeight : Self.height)
        }
    }

    /// Re-reads the rows and lays them out.
    func reload() {
        rows = list?.model?.rows ?? []
        layoutResult = FlowDiagramLayout.layout(rows) { boxSize(of: $0) }
        updateSize()
        needsDisplay = true
    }

    func updateSize() {
        let visible = enclosingScrollView.map { $0.contentView.bounds.size } ?? bounds.size
        let size = NSSize(width: max(visible.width, layoutResult.size.width), height: max(visible.height, layoutResult.size.height))
        if frame.size != size { setFrameSize(size) }
    }

    func frame(of id: String) -> NSRect? { layoutResult.frames[id] }

    /// The size the boxes and links take, before any zoom.
    var contentSize: CGSize { layoutResult.size }

    /// Scrolls so the root shows at the leading edge, level with the middle of the view.
    func revealRoot() {
        guard let root = layoutResult.frames["root"], let clip = enclosingScrollView?.contentView else { return }
        scroll(clipTo: NSPoint(x: root.minX - FlowDiagramLayout.margin, y: root.midY - clip.bounds.height / 2))
    }



    /// The open/close badge of a box that opens.
    func toggleRect(of id: String) -> NSRect? {
        guard let frame = layoutResult.frames[id], let row = rows.first(where: { $0.id == id }), row.hasChildren,
              row.kind != .condition, row.kind != .branch else { return nil }
        return NSRect(x: frame.maxX - Self.badge - 8, y: frame.midY - Self.badge / 2, width: Self.badge, height: Self.badge)
    }

    func rowID(at point: NSPoint) -> String? {
        rows.first { layoutResult.frames[$0.id]?.contains(point) == true }?.id
    }

    /// Brings the selected box into view.
    func revealSelection() {
        guard let id = list?.selectedRowID, let frame = layoutResult.frames[id] else { return }
        scrollToVisible(frame.insetBy(dx: -40, dy: -40))
    }

    // MARK: Events

    /// A click at `point`: the badge opens or closes the box, anywhere else selects it. Conditions and branches open
    /// and close with a click as well, since they have no badge.
    override func click(at point: NSPoint, count: Int = 1) {
        guard let id = rowID(at: point), let list else { return }
        let row = rows.first { $0.id == id }
        if toggleRect(of: id)?.insetBy(dx: -4, dy: -4).contains(point) == true || count == 2
            || (row?.hasChildren == true && (row?.kind == .condition || row?.kind == .branch) && list.selectedRowID == id) {
            list.toggleRow(id)
            if count == 2 { return }
            if list.selectedRowID == id { return }
        }
        list.selectRow(id)
    }



    override func keyDown(with event: NSEvent) {
        guard let list else { return super.keyDown(with: event) }
        list.keyDown(with: event)
        revealSelection()
    }

    // MARK: Drawing

    private static func branchColor(_ title: String) -> NSColor {
        switch title {
        case "then", "do", "each", "loop": StudioTheme.vivid(0x4ADE80)
        case "else": StudioTheme.vivid(0xF87171)
        default: title.hasPrefix("catch") ? StudioTheme.vivid(0xF87171) : StudioTheme.vivid(0x22D3EE)
        }
    }

    private func accent(of row: FlowTreeRow) -> NSColor {
        row.kind == .branch ? Self.branchColor(row.title) : FlowTreeDocumentView.style(for: row.kind).color
    }

    override func draw(_ dirtyRect: NSRect) {
        StudioTheme.canvas.setFill()
        dirtyRect.fill()
        // A dot grid, as on the other canvases.
        StudioTheme.gridDot.setFill()
        let step: CGFloat = 24
        var y = floor(dirtyRect.minY / step) * step
        while y < dirtyRect.maxY {
            var x = floor(dirtyRect.minX / step) * step
            while x < dirtyRect.maxX {
                NSRect(x: x, y: y, width: 1.5, height: 1.5).fill()
                x += step
            }
            y += step
        }
        guard !rows.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        // Links first, under the boxes: a curve from the parent's right edge to the child's left edge.
        for row in rows {
            guard let parent = layoutResult.parents[row.id], let from = layoutResult.frames[parent],
                  let to = layoutResult.frames[row.id] else { continue }
            let bounds = NSRect(x: from.maxX, y: min(from.midY, to.midY), width: to.minX - from.maxX, height: abs(from.midY - to.midY))
            guard bounds.insetBy(dx: -4, dy: -4).intersects(dirtyRect) else { continue }
            let path = NSBezierPath()
            let start = NSPoint(x: from.maxX, y: from.midY), end = NSPoint(x: to.minX, y: to.midY)
            let bend = (end.x - start.x) * 0.55
            path.move(to: start)
            path.curve(to: end, controlPoint1: NSPoint(x: start.x + bend, y: start.y), controlPoint2: NSPoint(x: end.x - bend, y: end.y))
            path.lineWidth = 1.6
            let color = byID[parent].map { $0.kind == .branch ? accent(of: $0) : accent(of: row) } ?? StudioTheme.textTertiary
            color.withAlphaComponent(0.5).setStroke()
            if row.kind == .recursion { path.setLineDash([4, 4], count: 2, phase: 0) }
            path.stroke()
            // An arrowhead on the child's side.
            let head = NSBezierPath()
            head.move(to: end)
            head.line(to: NSPoint(x: end.x - 7, y: end.y - 4))
            head.line(to: NSPoint(x: end.x - 7, y: end.y + 4))
            head.close()
            color.withAlphaComponent(0.7).setFill()
            head.fill()
        }
        for row in rows {
            guard let frame = layoutResult.frames[row.id], frame.insetBy(dx: -6, dy: -6).intersects(dirtyRect) else { continue }
            drawBox(row, in: frame, selected: row.id == list?.selectedRowID)
        }
    }

    private func drawBox(_ row: FlowTreeRow, in frame: NSRect, selected: Bool) {
        let color = accent(of: row)
        let shape: NSBezierPath
        switch row.kind {
        case .condition:
            // A decision: pointed ends, as a flowchart's diamond stretched to fit its text.
            let inset = frame.height / 2
            shape = NSBezierPath()
            shape.move(to: NSPoint(x: frame.minX, y: frame.midY))
            shape.line(to: NSPoint(x: frame.minX + inset, y: frame.minY))
            shape.line(to: NSPoint(x: frame.maxX - inset, y: frame.minY))
            shape.line(to: NSPoint(x: frame.maxX, y: frame.midY))
            shape.line(to: NSPoint(x: frame.maxX - inset, y: frame.maxY))
            shape.line(to: NSPoint(x: frame.minX + inset, y: frame.maxY))
            shape.close()
        case .branch:
            shape = NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2)
        default:
            shape = NSBezierPath(roundedRect: frame, xRadius: row.kind == .trigger ? 11 : 8, yRadius: row.kind == .trigger ? 11 : 8)
        }
        if selected {
            StudioTheme.accent.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: frame.insetBy(dx: -5, dy: -5), xRadius: 12, yRadius: 12).fill()
        }
        (row.kind == .branch ? color.withAlphaComponent(0.16) : StudioTheme.blend(StudioTheme.node, with: color, 0.08)).setFill()
        shape.fill()
        shape.lineWidth = selected ? 2.2 : (row.kind == .trigger ? 1.8 : 1.2)
        (selected ? StudioTheme.accent : color.withAlphaComponent(row.kind == .branch ? 0.0 : 0.75)).setStroke()
        if row.kind == .candidate || row.kind == .recursion { shape.setLineDash([5, 3], count: 2, phase: 0) }
        shape.stroke()

        let font = Self.titleFont(row.kind)
        if row.kind == .branch {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (row.title as NSString).size(withAttributes: attributes)
            (row.title as NSString).draw(in: NSRect(x: frame.minX + 10, y: frame.midY - size.height / 2, width: frame.width - 20, height: size.height),
                                          withAttributes: attributes)
            return
        }
        var x = frame.minX + (row.kind == .condition ? frame.height / 2 : 12)
        let style = FlowTreeDocumentView.style(for: row.kind)
        if let icon = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: row.kind == .trigger ? 12 : 10, weight: .semibold))?.tinted(color) {
            icon.draw(in: NSRect(x: x, y: frame.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
            x += icon.size.width + 7
        }
        let titleColor: NSColor = switch row.kind {
        case .condition: StudioTheme.vivid(0xFDBA74)
        case .recursion: StudioTheme.textTertiary
        case .action where row.nodeID == nil && !row.hasChildren: StudioTheme.textSecondary
        default: StudioTheme.textPrimary
        }
        let (owner, title) = text(of: row)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        let ownerAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular), .foregroundColor: StudioTheme.textTertiary,
        ]
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: titleColor, .paragraphStyle: paragraph]
        let ownerWidth = (owner as NSString).size(withAttributes: ownerAttributes).width
        let titleSize = (title as NSString).size(withAttributes: titleAttributes)
        let moduleWidth = row.module.map { ($0 as NSString).size(withAttributes: [.font: Self.moduleFont]).width + 12 } ?? 0
        let reserved = (row.hasChildren && row.kind != .condition ? Self.badge + 12 : 8) + (row.kind == .condition ? frame.height / 2 : 0)
            + (row.kind == .condition && row.line != nil ? 34 : 0) + (moduleWidth > 0 && row.kind != .condition ? moduleWidth + 8 : 0)
        let available = frame.maxX - reserved - x
        if !owner.isEmpty, ownerWidth + titleSize.width <= available {
            (owner as NSString).draw(at: NSPoint(x: x, y: frame.midY - titleSize.height / 2), withAttributes: ownerAttributes)
            x += ownerWidth
        }
        let titleWidth = min(titleSize.width, max(20, frame.maxX - reserved - x))
        (title as NSString).draw(in: NSRect(x: x, y: frame.midY - titleSize.height / 2, width: titleWidth, height: titleSize.height),
                                 withAttributes: titleAttributes)
        x += titleWidth + 8
        if row.kind == .recursion {
            ("↺" as NSString).draw(at: NSPoint(x: x, y: frame.midY - 8), withAttributes: [.font: StudioTheme.font(12), .foregroundColor: StudioTheme.textTertiary])
        }
        if row.kind == .condition, let line = row.line {
            ("L\(line)" as NSString).draw(at: NSPoint(x: frame.maxX - frame.height / 2 - 30, y: frame.midY - 6),
                                          withAttributes: [.font: Self.lineFont, .foregroundColor: StudioTheme.textTertiary])
        }
        if let module = row.module, row.kind != .condition {
            let tagColor = colorForModule?(module) ?? StudioTheme.neutralNode
            let attributes: [NSAttributedString.Key: Any] = [.font: Self.moduleFont, .foregroundColor: tagColor]
            let size = (module as NSString).size(withAttributes: attributes)
            let right = frame.maxX - (row.hasChildren ? Self.badge + 14 : 10)
            let tag = NSRect(x: right - size.width - 12, y: frame.midY - 8, width: size.width + 12, height: 16)
            tagColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: tag, xRadius: 8, yRadius: 8).fill()
            (module as NSString).draw(at: NSPoint(x: tag.minX + 6, y: tag.midY - size.height / 2), withAttributes: attributes)
        }
        if let badge = toggleRect(of: row.id) {
            let circle = NSBezierPath(ovalIn: badge)
            color.withAlphaComponent(0.2).setFill()
            circle.fill()
            color.withAlphaComponent(0.8).setStroke()
            circle.lineWidth = 1
            circle.stroke()
            let sign = row.isExpanded ? "−" : "+"
            let attributes: [NSAttributedString.Key: Any] = [.font: StudioTheme.font(12, .bold), .foregroundColor: color]
            let size = (sign as NSString).size(withAttributes: attributes)
            (sign as NSString).draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attributes)
        }
    }
}
