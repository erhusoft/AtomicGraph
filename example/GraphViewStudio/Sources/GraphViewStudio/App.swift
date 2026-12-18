import AppKit

@main
@MainActor
final class GraphStudioApp: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var window: NSWindow?
    private let history = RecentMapsStore()
    private let studio = GraphStudioViewController()
    private lazy var welcome = WelcomeViewController(history: history)
    private var closingConfirmed = false

    static func main() {
        let application = NSApplication.shared
        let delegate = GraphStudioApp()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1400, height: 850),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = StudioTheme.appearance
        StudioTheme.observeSystemAppearance()
        window.title = "Welcome to GraphView Studio"
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.backgroundColor = StudioTheme.window
        window.delegate = self
        window.minSize = NSSize(width: 900, height: 600)
        window.contentViewController = welcome
        window.setContentSize(NSSize(width: 1000, height: 650))
        installMenus()
        studio.onShowWelcome = { [weak self] in self?.closeMap() }
        studio.onDocumentChanged = { [weak self] in self?.updateWindowTitle() }
        studio.onMapOpened = { [weak self] url in
            guard let self else { return }
            self.history.record(url)
            self.welcome.refreshHistory()
            self.showStudio()
        }
        studio.onGenerationStateChanged = { [weak self] generating in self?.welcome.setGenerating(generating) }
        welcome.onOpenRecent = { [weak self] url in
            guard let self else { return }
            guard self.studio.confirmDocumentReplacement() else { return }
            do {
                try self.studio.openMap(at: url)
            } catch {
                NSAlert(error: error).runModal()
            }
        }
        welcome.onOpen = { [weak self] in self?.studio.openProjectMap() }
        welcome.onNew = { [weak self] in self?.newMap() }
        welcome.onGenerate = { [weak self] in self?.studio.generateProjectMap() }
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let path = CommandLine.arguments.dropFirst().first(where: { $0.hasSuffix(".json") }) {
            do {
                try studio.openMap(at: URL(fileURLWithPath: path))
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }

    private func showWelcome() {
        guard let window else { return }
        welcome.refreshHistory()
        studio.useStandardContentLayout()
        if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0 === studio.titleAccessory }) {
            window.removeTitlebarAccessoryViewController(at: index)
        }
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.titleVisibility = .hidden
        window.contentViewController = welcome
        window.title = "Welcome to Graph View Studio"
        window.isDocumentEdited = false
        window.setContentSize(NSSize(width: 1000, height: 650))
    }

    private func showStudio() {
        guard let window, window.contentViewController !== studio else { return }
        window.titleVisibility = .hidden
        window.addTitlebarAccessoryViewController(studio.titleAccessory)
        window.contentViewController = studio
        studio.useExpandedTitlebar(in: window)
        updateWindowTitle()
        window.setContentSize(NSSize(width: 1400, height: 850))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard studio.confirmDocumentReplacement() else { return false }
        closingConfirmed = true
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if closingConfirmed { return .terminateNow }
        return studio.confirmDocumentReplacement() ? .terminateNow : .terminateCancel
    }

    private func updateWindowTitle() {
        guard let window, window.contentViewController === studio else { return }
        window.title = studio.document?.url?.lastPathComponent ?? (studio.document == nil ? "GraphView Studio" : "Untitled Map")
        window.isDocumentEdited = studio.document?.isEdited ?? false
        studio.updateTitlebar()
    }

    private func installMenus() {
        let main = NSMenu()
        let applicationItem = NSMenuItem(title: "GraphView Studio", action: nil, keyEquivalent: "")
        let applicationMenu = NSMenu(title: "GraphView Studio")
        applicationMenu.addItem(withTitle: "Quit GraphView Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        applicationItem.submenu = applicationMenu
        main.addItem(applicationItem)

        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        let file = NSMenu(title: "File")
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
        }
        add(file, "New Map", #selector(newMap), "n")
        add(file, "Open Map…", #selector(openMap), "o")
        add(file, "Map Swift Code…", #selector(mapCode))
        add(file, "Regenerate from Sources…", #selector(regenerate), "r")
        add(file, "Skip Compiler Verification", #selector(skipCompilerStep), ".")
        add(file, "Import Notes Folder…", #selector(importNotes))
        add(file, "Export Graph as JSON…", #selector(exportGraph), "e", modifiers: [.command, .shift])
        file.addItem(.separator())
        add(file, "Save", #selector(save), "s")
        add(file, "Save As…", #selector(saveAs), "s", modifiers: [.command, .shift])
        add(file, "Close Map", #selector(closeMap), "w")
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: "Edit")
        for (title, action, key, modifiers) in [
            ("Undo", "undo:", "z", NSEvent.ModifierFlags.command),
            ("Redo", "redo:", "z", [.command, .shift]),
            ("Cut", "cut:", "x", .command),
            ("Copy", "copy:", "c", .command),
            ("Paste", "paste:", "v", .command),
            ("Select All", "selectAll:", "a", .command),
        ] {
            let item = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            edit.addItem(item)
        }
        edit.addItem(.separator())
        add(edit, "Search Nodes", #selector(focusSearch), "f")
        edit.addItem(.separator())
        add(edit, "Add Node…", #selector(addNode))
        add(edit, "Edit Selected Node…", #selector(editNode))
        add(edit, "Delete Selected Node…", #selector(deleteNode))
        edit.addItem(.separator())
        add(edit, "Add Connection…", #selector(addConnection))
        add(edit, "Edit Connection…", #selector(editConnection))
        add(edit, "Delete Connection…", #selector(deleteConnection))
        editItem.submenu = edit
        main.addItem(editItem)

        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        let viewMenu = NSMenu(title: "View")
        add(viewMenu, "Command Palette…", #selector(showCommandPalette), "k")
        add(viewMenu, "Graph Filters and Settings…", #selector(showGraphOptions), "o", modifiers: [.command, .option])
        viewMenu.addItem(.separator())
        add(viewMenu, "Show Navigation", #selector(toggleNavigation), "0")
        add(viewMenu, "Show Details", #selector(toggleDetails), "0", modifiers: [.command, .option])
        viewMenu.addItem(.separator())
        add(viewMenu, "Show AtomicGraph Stats", #selector(toggleRuleHUD), "d", modifiers: [.command, .option])
        viewMenu.addItem(.separator())
        let appearanceItem = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        let appearances = NSMenu(title: "Appearance")
        for choice in StudioAppearance.allCases {
            add(appearances, choice.title, #selector(chooseAppearance(_:)))
            appearances.items.last?.representedObject = choice.rawValue
        }
        appearanceItem.submenu = appearances
        viewMenu.addItem(appearanceItem)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)
        NSApplication.shared.mainMenu = main
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(skipCompilerStep) { return studio.isVerifyingCalls }
        if item.action == #selector(chooseAppearance(_:)) {
            item.state = item.representedObject as? String == StudioTheme.preference.rawValue ? .on : .off
            return true
        }
        if studio.isGenerating { return false }
        switch item.action {
        case #selector(closeMap):
            return window?.contentViewController === studio
        case #selector(focusSearch), #selector(showCommandPalette), #selector(showGraphOptions):
            return window?.contentViewController === studio
        case #selector(toggleNavigation):
            item.title = studio.isNavigationVisible ? "Hide Navigation" : "Show Navigation"
            return window?.contentViewController === studio
        case #selector(toggleRuleHUD):
            item.title = studio.isRuleHUDVisible ? "Hide AtomicGraph Stats" : "Show AtomicGraph Stats"
            return window?.contentViewController === studio
        case #selector(toggleDetails):
            item.title = studio.isDetailsVisible ? "Hide Details" : "Show Details"
            return window?.contentViewController === studio
        case #selector(save), #selector(saveAs), #selector(regenerate), #selector(exportGraph),
             #selector(addNode), #selector(addConnection):
            return studio.document != nil
        case #selector(editNode), #selector(deleteNode), #selector(editConnection), #selector(deleteConnection):
            return studio.document != nil && studio.inspectedNodeID != nil
        default:
            return true
        }
    }

    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        guard let choice = (sender.representedObject as? String).flatMap(StudioAppearance.init(rawValue:)) else { return }
        StudioTheme.choose(choice)
    }
    @objc private func newMap() { if studio.newMap() { showStudio() } }
    @objc private func openMap() { studio.openProjectMap() }
    @objc private func mapCode() { studio.generateProjectMap() }
    @objc private func regenerate() { studio.regenerateMap() }
    @objc private func skipCompilerStep() { studio.skipCompilerStep() }
    @objc private func importNotes() { if studio.importNotesAction() { showStudio() } }
    @objc private func exportGraph() { studio.exportGraphAction() }
    @objc private func save() { studio.saveMap() }
    @objc private func saveAs() { studio.saveMap(asNew: true) }
    @objc private func closeMap() { if studio.closeMap() { showWelcome() } }
    @objc private func focusSearch() { studio.focusSearch() }
    @objc private func showCommandPalette() { studio.showCommandPalette() }
    @objc private func showGraphOptions() { studio.showGraphOptions(nil) }
    @objc private func toggleNavigation() { studio.toggleNavigation(nil) }
    @objc private func toggleDetails() { studio.toggleDetails(nil) }
    @objc private func toggleRuleHUD() { studio.toggleRuleHUD(nil) }
    @objc private func addNode() { studio.addNodeAction() }
    @objc private func editNode() { studio.editNodeAction() }
    @objc private func deleteNode() { studio.deleteNodeAction() }
    @objc private func addConnection() { studio.addConnectionAction() }
    @objc private func editConnection() { studio.editConnectionAction() }
    @objc private func deleteConnection() { studio.deleteConnectionAction() }
}
