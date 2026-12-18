import AppKit

/// A scroll view for the studio's panels. Its scroller always floats over the content and fades out, whatever the
/// system "Show scroll bars" setting says: with "Always", AppKit would switch to a legacy scroller with a track behind
/// it that also takes width from the content.
final class StudioScrollView: NSScrollView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        super.scrollerStyle = .overlay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        // The system resets the style when its preference changes; keep the overlay one.
        set { super.scrollerStyle = .overlay }
    }
}
