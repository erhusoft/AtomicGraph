import AppKit

/// A flipped document view inside a magnifying scroll view that moves like a canvas: a press that moves drags the
/// view as a hand would, unless it starts on something the subclass moves (``beginItemDrag(at:)``); a press that
/// hardly moves is a click (``click(at:count:)``); ⌘ with the scroll wheel asks for a zoom around the pointer
/// (``onZoomRequest``).
@MainActor
class PanningDocumentView: NSView {
    /// The scroll wheel asks for a zoom, centered on a point of the document.
    var onZoomRequest: ((CGFloat, NSPoint) -> Void)?

    /// A press in progress: where it started in the window and where the view was scrolled then.
    private var pressStart: NSPoint?
    private var pressOrigin: NSPoint = .zero
    private(set) var pressMoved = false
    /// How far a press moves before it is a drag rather than a click.
    private static let dragThreshold: CGFloat = 3

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// A click that did not move, at `point` in this view's coordinates. Subclasses select or open what is there.
    func click(at point: NSPoint, count: Int = 1) {}

    /// Whether a press at `point` moves something of the document rather than the view; subclasses say yes for what
    /// they let the user move, such as a card.
    func beginItemDrag(at point: NSPoint) -> Bool { false }

    /// The item moves `offset` (in document points) from where it was when the press started.
    func dragItem(by offset: CGSize) {}

    /// The item was put down.
    func endItemDrag() {}

    /// Whether the press in progress moves an item.
    private var draggingItem = false
    /// Where the pointer is during a press, in window coordinates.
    private(set) var pointerInWindow: NSPoint?

    /// Scrolls the clip view to `origin`, kept inside the document.
    func scroll(clipTo origin: NSPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        let x = min(max(0, origin.x), max(0, frame.width - clip.bounds.width))
        let y = min(max(0, origin.y), max(0, frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// A press starts, at a point in window coordinates.
    func beginPointer(atWindow point: NSPoint) {
        pressStart = point
        pointerInWindow = point
        pressOrigin = enclosingScrollView?.contentView.bounds.origin ?? .zero
        pressMoved = false
        draggingItem = beginItemDrag(at: convert(point, from: nil))
    }

    /// The press moves: past a few points it drags the document.
    func movePointer(toWindow point: NSPoint) {
        guard let start = pressStart, let scroll = enclosingScrollView else { return }
        pointerInWindow = point
        let dx = point.x - start.x, dy = point.y - start.y
        if !pressMoved, hypot(dx, dy) < Self.dragThreshold { return }
        pressMoved = true
        // Window points grow upward and this view is flipped; the zoom scales how far the content moves.
        let zoom = max(scroll.magnification, 0.01)
        if draggingItem {
            dragItem(by: CGSize(width: dx / zoom, height: -dy / zoom))
        } else {
            self.scroll(clipTo: NSPoint(x: pressOrigin.x - dx / zoom, y: pressOrigin.y + dy / zoom))
        }
    }

    /// The press ends: if it never became a drag, it is a click.
    func endPointer(atWindow point: NSPoint, count: Int = 1) {
        defer {
            pressStart = nil
            pointerInWindow = nil
            draggingItem = false
        }
        if draggingItem, pressMoved { endItemDrag() }
        guard pressStart != nil, !pressMoved else { return }
        click(at: convert(point, from: nil), count: count)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        beginPointer(atWindow: event.locationInWindow)
    }

    override func mouseDragged(with event: NSEvent) {
        movePointer(toWindow: event.locationInWindow)
        if pressMoved { NSCursor.closedHand.set() }
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = pressMoved
        endPointer(atWindow: event.locationInWindow, count: event.clickCount)
        if dragged { window?.invalidateCursorRects(for: self) }
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .openHand)
    }

    /// ⌘ with the scroll wheel zooms around the pointer, as in the other graphs; a plain scroll moves the view.
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), let scroll = enclosingScrollView else { return super.scrollWheel(with: event) }
        let factor = pow(1.01, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 6))
        onZoomRequest?(scroll.magnification * factor, convert(event.locationInWindow, from: nil))
    }

    override func magnify(with event: NSEvent) {
        enclosingScrollView?.magnify(with: event)
    }
}
