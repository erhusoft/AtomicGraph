import AppKit

@MainActor
final class FlowTextEditor: NSViewController, NSTextViewDelegate {
    private let titleText: String
    private let help: String
    private let initial: String
    private let preview: (String) throws -> String
    private let apply: (String) throws -> Void
    private let editor = NSTextView()
    private let result = NSTextField(wrappingLabelWithString: "")
    var onClose: (() -> Void)?

    init(title: String, help: String, initial: String, preview: @escaping (String) throws -> String,
         apply: @escaping (String) throws -> Void) {
        self.titleText = title
        self.help = help
        self.initial = initial
        self.preview = preview
        self.apply = apply
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 405, height: 270)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let content = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
        content.wantsLayer = true
        content.layer?.backgroundColor = StudioTheme.panel.themed
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        let title = StudioTheme.label(titleText, size: 14, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: help)
        hint.font = StudioTheme.font(11.5)
        hint.textColor = StudioTheme.textSecondary
        result.font = StudioTheme.font(11)
        result.maximumNumberOfLines = 3
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.string = initial
        editor.delegate = self
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        scroll.documentView = editor
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEdit))
        let save = NSButton(title: "Save", target: self, action: #selector(saveEdit))
        let buttons = NSStackView(views: [cancel, save])
        for item in [title, hint, scroll, result, buttons] as [NSView] { stack.addArrangedSubview(item) }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -14),
            hint.widthAnchor.constraint(equalTo: stack.widthAnchor),
            result.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = content
        refreshPreview()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) {
        refreshPreview()
    }

    private func refreshPreview() {
        do {
            result.stringValue = try preview(editor.string)
            result.textColor = StudioTheme.textSecondary
        } catch {
            show(error)
        }
    }

    private func show(_ error: Error) {
        result.stringValue = error.localizedDescription
        result.textColor = StudioTheme.danger
    }

    @objc private func cancelEdit() { onClose?() }

    @objc private func saveEdit() {
        do {
            try apply(editor.string)
            onClose?()
        } catch {
            show(error)
        }
    }
}
