import Foundation

/// A planned event as a template writes it: its title in the scanner's style and its ``SwiftDeclaration/uiEvent`` kind.
struct FlowEventTemplate: Equatable, Sendable {
    let title: String
    let kind: String

    init(_ title: String, _ kind: String) {
        self.title = title
        self.kind = kind
    }

    /// A `Button` with its label: `Button "Sign in"`.
    static func button(_ label: String) -> FlowEventTemplate { FlowEventTemplate("Button \"\(label)\"", "Button") }

    /// A modifier, titled with its bare name as the scanner does: `onAppear`.
    static func modifier(_ kind: String) -> FlowEventTemplate { FlowEventTemplate(kind, kind) }
}

/// A screen the library adds: its name and the planned events it starts with.
struct FlowScreenTemplate: Equatable, Sendable {
    let name: String
    let events: [FlowEventTemplate]
}

/// A step that holds others: a condition with Then and Else branches, or a delay.
enum FlowLogic: String, CaseIterable, Sendable {
    case condition, delay, loop, animate

    var title: String {
        switch self {
        case .condition: "Condition"
        case .delay: "Delay"
        case .loop: "Loop"
        case .animate: "Animate"
        }
    }

    var symbol: String {
        switch self {
        case .condition: "arrow.triangle.branch"
        case .delay: "timer"
        case .loop: "repeat"
        case .animate: "sparkles"
        }
    }

    var summary: String {
        switch self {
        case .condition: "Runs its Then steps when an expression holds, else its Else steps."
        case .delay: "Waits, then runs its steps."
        case .loop: "Runs its steps for each list item or a number of times."
        case .animate: "Runs actions, then runs On Complete after the duration."
        }
    }

    /// A new step of this kind.
    var defaultContent: FlowDesign.Node.Content {
        switch self {
        case .condition: .condition(expression: "condition")
        case .delay: .delay(seconds: 0.5)
        case .loop: .loop(expression: "3")
        case .animate: .animate(duration: "0.3", curve: .easeInOut)
        }
    }
}

/// The tabs of the Flow view's library.
enum FlowLibraryTab: Int, CaseIterable, Sendable {
    case all, screens, triggers, actions

    var title: String {
        switch self {
        case .all: "All"
        case .screens: "Screens"
        case .triggers: "Triggers"
        case .actions: "Actions"
        }
    }
}

/// Something the library adds to the flow: a screen from a template, a planned trigger of one kind, or an action.
struct FlowLibraryItem: Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case screen(FlowScreenTemplate)
        /// A trigger of this ``SwiftDeclaration/uiEvent`` kind, added to a screen.
        case event(String)
        /// An action, added to an event's steps.
        case action(FlowAction.Kind)
        /// A condition or a delay, added to an event's steps.
        case logic(FlowLogic)
    }

    /// The step it adds, for an action or a condition or a delay.
    var stepContent: FlowDesign.Node.Content? {
        switch content {
        case .action(let kind): .action(kind.defaultAction)
        case .logic(let logic): logic.defaultContent
        case .screen, .event: nil
        }
    }

    /// Unique in the library: `screen.list`, `trigger.Button`, `action.openSheet`.
    let id: String
    let title: String
    /// An SF Symbol.
    let symbol: String
    /// Words a search finds it by, besides its title.
    let keywords: [String]
    let content: Content
    /// A user snapshot, copied with its chains when this item is inserted.
    var prefab: FlowPrefab? = nil

    /// The tab it belongs to: never ``FlowLibraryTab/all``.
    var tab: FlowLibraryTab {
        switch content {
        case .screen: .screens
        case .event: .triggers
        case .action, .logic: .actions
        }
    }

    /// The event kind it adds, for a trigger.
    var eventKind: String? {
        if case .event(let kind) = content { return kind }
        return nil
    }

    /// The action it adds, for an action.
    var actionKind: FlowAction.Kind? {
        if case .action(let kind) = content { return kind }
        return nil
    }

    var screenTemplate: FlowScreenTemplate? {
        if case .screen(let template) = content { return template }
        return nil
    }

    /// Whether `search` finds it: in its title, its keywords, its event kind or its template's name.
    func matches(_ search: ExplorerSearchQuery) -> Bool {
        if search.matches(title) || keywords.contains(where: search.matches) { return true }
        switch content {
        case .screen(let template): return search.matches(template.name)
        case .event(let kind): return search.matches(kind)
        case .action(let kind): return search.matches(kind.rawValue)
        case .logic(let logic): return search.matches(logic.rawValue)
        }
    }

    /// One line on what a click adds, for the chip's tooltip.
    var summary: String {
        switch content {
        case .screen(let template):
            let events = template.events.map(\.title)
            return "Adds a planned \(template.name)" + (events.isEmpty ? " with no events" : " with " + events.joined(separator: ", "))
        case .event(let kind):
            return "\(kind): " + GraphStudioViewController.flowEventSummary(kind) + " Adds it to the selected screen."
        case .action(let kind):
            return "\(kind.title): \(kind.summary) Adds it to the selected event, or to a new button on the selected screen."
        case .logic(let logic):
            return "\(logic.title): \(logic.summary) Adds it to the selected event or branch, or to a new button on the selected screen."
        }
    }
}

/// A collapsible group of the library, in one tab.
struct FlowLibraryGroup: Equatable, Sendable {
    /// Unique in the library: `screens.basics`, `triggers.tap`.
    let id: String
    let title: String
    let tab: FlowLibraryTab
    let items: [FlowLibraryItem]
}

/// A group as the library shows it: the items that match, or none while it is closed.
struct FlowLibrarySection: Equatable {
    let group: FlowLibraryGroup
    /// How many of its items match.
    let count: Int
    let isCollapsed: Bool
    /// Empty while the section is collapsed.
    let items: [FlowLibraryItem]
}

/// What the Flow view's library offers: screen templates, triggers and actions, in groups.
enum FlowLibrary {
    /// The pasteboard type a chip is dragged with; its value is the item's ``FlowLibraryItem/id``.
    static let pasteboardType = "com.graphviewstudio.flow-library-item"

    private static func screen(_ id: String, _ title: String, _ name: String, _ symbol: String, _ keywords: [String],
                               _ events: [FlowEventTemplate]) -> FlowLibraryItem {
        FlowLibraryItem(id: "screen." + id, title: title, symbol: symbol, keywords: keywords,
                        content: .screen(FlowScreenTemplate(name: name, events: events)))
    }

    private static func event(_ kind: String, _ title: String, _ symbol: String, _ keywords: [String]) -> FlowLibraryItem {
        FlowLibraryItem(id: "trigger." + kind, title: title, symbol: symbol, keywords: keywords, content: .event(kind))
    }

    private static func action(_ kind: FlowAction.Kind, _ keywords: [String]) -> FlowLibraryItem {
        FlowLibraryItem(id: "action." + kind.rawValue, title: kind.title, symbol: kind.symbol, keywords: keywords, content: .action(kind))
    }

    /// Every group, in the order the All tab shows them.
    static let groups: [FlowLibraryGroup] = [
        FlowLibraryGroup(id: "screens.basics", title: "Basics", tab: .screens, items: [
            screen("blank", "Blank", "NewScreen", "rectangle.portrait", ["empty", "new", "view"], []),
            screen("list", "List", "ListScreen", "list.bullet.rectangle.portrait", ["table", "rows", "feed", "collection"],
                   [.modifier("onTapGesture"), .modifier("refreshable"), .modifier("task")]),
            screen("detail", "Detail", "DetailScreen", "doc.text", ["item", "show", "view"],
                   [.button("Edit"), .modifier("onAppear")]),
            screen("form", "Form", "FormScreen", "rectangle.and.pencil.and.ellipsis", ["input", "field", "edit", "text"],
                   [.modifier("onSubmit"), .button("Save"), .button("Cancel")]),
        ]),
        FlowLibraryGroup(id: "screens.account", title: "Account", tab: .screens, items: [
            screen("login", "Login", "LoginScreen", "person.badge.key", ["sign in", "auth", "password", "log in"],
                   [.button("Sign in"), .button("Forgot password?")]),
            screen("signup", "Sign up", "SignUpScreen", "person.badge.plus", ["register", "create account", "auth", "join"],
                   [.button("Create account")]),
            screen("profile", "Profile", "ProfileScreen", "person.crop.circle", ["user", "account", "me"],
                   [.button("Edit profile"), .button("Sign out")]),
            screen("settings", "Settings", "SettingsScreen", "gearshape", ["preferences", "options", "toggle"],
                   [.modifier("onChange"), .button("Sign out")]),
        ]),
        FlowLibraryGroup(id: "screens.commerce", title: "Commerce", tab: .screens, items: [
            screen("paywall", "Paywall", "PaywallScreen", "crown", ["subscription", "purchase", "premium", "in-app", "store"],
                   [.button("Subscribe"), .button("Restore purchases"), .button("Not now")]),
            screen("checkout", "Checkout", "CheckoutScreen", "cart", ["pay", "payment", "purchase", "order", "cart"],
                   [.button("Pay"), .button("Cancel")]),
        ]),
        FlowLibraryGroup(id: "screens.onboarding", title: "Onboarding", tab: .screens, items: [
            screen("welcome", "Welcome", "WelcomeScreen", "hand.wave", ["intro", "start", "splash", "onboarding"],
                   [.button("Get started")]),
            screen("permissions", "Permissions", "PermissionsScreen", "lock.shield", ["privacy", "notifications", "location", "allow"],
                   [.button("Allow"), .button("Not now")]),
        ]),
        FlowLibraryGroup(id: "triggers.tap", title: "Tap", tab: .triggers, items: [
            event("Button", "Button", "hand.tap", ["tap", "click", "press", "action"]),
            event("onTapGesture", "Tap gesture", "hand.point.up.left", ["tap", "click", "gesture"]),
            event("onLongPressGesture", "Long press", "hand.point.up.braille", ["hold", "press", "gesture"]),
        ]),
        FlowLibraryGroup(id: "triggers.lifecycle", title: "Lifecycle", tab: .triggers, items: [
            event("onAppear", "Appear", "eye", ["show", "load", "lifecycle"]),
            event("onDisappear", "Disappear", "eye.slash", ["hide", "close", "lifecycle"]),
            event("task", "Task", "clock", ["async", "load", "fetch", "lifecycle"]),
        ]),
        FlowLibraryGroup(id: "triggers.input", title: "Input", tab: .triggers, items: [
            event("onSubmit", "Submit", "return", ["enter", "field", "form", "text"]),
            event("onChange", "Change", "arrow.triangle.2.circlepath", ["value", "toggle", "picker", "observe"]),
            event("onDrag", "Drag", "hand.draw", ["pan", "gesture", "move"]),
            event("onScroll", "Scroll", "scroll", ["wheel", "offset", "gesture"]),
        ]),
        FlowLibraryGroup(id: "triggers.system", title: "System", tab: .triggers, items: [
            event("onOpenURL", "Open URL", "link", ["deep link", "url", "universal link"]),
            event("refreshable", "Refresh", "arrow.clockwise", ["pull to refresh", "reload", "list"]),
            event("onTimer", "Timer", "timer", ["tick", "interval", "clock"]),
        ]),
        FlowLibraryGroup(id: "actions.navigation", title: "Navigation", tab: .actions, items: [
            action(.openPage, ["push", "navigation link", "full screen cover", "present", "stack", "destination"]),
            action(.openSheet, ["sheet", "modal", "present", "bottom sheet", "detent"]),
            action(.popover, ["present", "tooltip", "menu"]),
            action(.dismissPage, ["back", "pop", "close", "dismiss"]),
            action(.dismissSheet, ["close", "dismiss", "modal"]),
        ]),
        FlowLibraryGroup(id: "actions.other", title: "Other", tab: .actions, items: [
            action(.goToURL, ["link", "web", "safari", "open url"]),
            action(.showAlert, ["alert", "message", "dialog", "error"]),
            action(.callFunction, ["invoke", "method", "code"]),
            action(.setVariable, ["assign", "value", "expression"]),
        ]),
        FlowLibraryGroup(id: "actions.logic", title: "Logic", tab: .actions, items: [
            FlowLibraryItem(id: "logic.condition", title: FlowLogic.condition.title, symbol: FlowLogic.condition.symbol,
                            keywords: ["if", "else", "branch", "when"], content: .logic(.condition)),
            FlowLibraryItem(id: "logic.delay", title: FlowLogic.delay.title, symbol: FlowLogic.delay.symbol,
                            keywords: ["wait", "timer", "after", "later"], content: .logic(.delay)),
            FlowLibraryItem(id: "logic.loop", title: FlowLogic.loop.title, symbol: FlowLogic.loop.symbol,
                            keywords: ["repeat", "range", "array", "iterate"], content: .logic(.loop)),
            FlowLibraryItem(id: "logic.animate", title: FlowLogic.animate.title, symbol: FlowLogic.animate.symbol,
                            keywords: ["motion", "complete", "duration", "timing"], content: .logic(.animate)),
        ]),
    ]

    /// Every item, in library order.
    static var items: [FlowLibraryItem] { groups.flatMap(\.items) }

    static func item(id: String) -> FlowLibraryItem? { items.first { $0.id == id } }

    /// The groups `tab` shows with the items `query` finds, in library order; a group with no match is left out, and a
    /// closed group keeps its header but lists no items, unless a search is under way.
    static func sections(tab: FlowLibraryTab, query: String, collapsed: Set<String>, prefabs: [FlowPrefab] = []) -> [FlowLibrarySection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = ExplorerSearchQuery(trimmed)
        var catalog: [FlowLibraryGroup] = []
        for category in [FlowLibraryTab.screens, .triggers, .actions] {
            let own = prefabs.map(\.libraryItem).filter { $0.tab == category }
            if !own.isEmpty {
                catalog.append(FlowLibraryGroup(id: "prefabs.\(category.rawValue)", title: "My prefabs", tab: category, items: own))
            }
            catalog += groups.filter { $0.tab == category }
        }
        return catalog.compactMap { group in
            guard tab == .all || group.tab == tab else { return nil }
            let items = trimmed.isEmpty ? group.items : group.items.filter { $0.matches(search) }
            guard !items.isEmpty else { return nil }
            let isCollapsed = trimmed.isEmpty && collapsed.contains(group.id)
            return FlowLibrarySection(group: group, count: items.count, isCollapsed: isCollapsed, items: isCollapsed ? [] : items)
        }
    }
}

extension FlowDesign {
    /// The title a new planned event of `kind` gets: `Button "New"` for a button, else the kind itself.
    static func defaultTitle(for kind: String) -> String {
        switch kind {
        case "Button": "Button \"New\""
        case "onDrag": "Drag"
        case "onScroll": "Scroll"
        case "onTimer": "Timer"
        default: kind
        }
    }

    /// Adds a screen from a template with its events; its name is made unique as ``addScreen(named:avoiding:)`` does.
    @discardableResult
    mutating func addScreen(_ template: FlowScreenTemplate, avoiding taken: Set<String> = []) -> String {
        let id = addScreen(named: template.name, avoiding: taken)
        for event in template.events { addEvent(to: id, title: event.title, kind: event.kind) }
        return id
    }
}
