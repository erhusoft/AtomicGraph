import Foundation

/// What starts a trigger, a function no call in the project reaches. The name tells the app's own entry points apart
/// from the callbacks the system makes and from code that no one calls.
///
/// The cases are in sidebar order. UI events are recognized from the scanner's ``SwiftDeclaration/uiEvent``, stored as
/// the node's `ui` property, not from the name.
enum TriggerCategory: Int, CaseIterable, Hashable, Sendable {
    /// Where the app starts: `main`, `launch`, `applicationDidFinishLaunching`, the launch callbacks.
    case entryPoint
    /// Called by the system or a delegate: notifications, background refreshes, deep links, `did…`/`will…`.
    case systemCallback
    /// What the user does or a view's lifecycle: a `Button`'s action, `onTapGesture`, `onAppear`, `task`, `@IBAction`.
    case uiEvent
    /// Nothing in the project calls it and its name says nothing about who does.
    case unreferenced

    var title: String {
        switch self {
        case .entryPoint: "Entry points"
        case .systemCallback: "System & callbacks"
        case .uiEvent: "UI events"
        case .unreferenced: "Unreferenced"
        }
    }

    /// One sentence on what the category means.
    var summary: String {
        switch self {
        case .entryPoint: "An entry point: the app starts here."
        case .systemCallback: "A system callback: the system or a delegate calls it."
        case .uiEvent: "A UI event: a user action or a view's lifecycle runs it."
        case .unreferenced: "Unreferenced: no call in the project reaches it."
        }
    }

    /// Argument labels of the `application`/`scene` callbacks that start the app rather than react to an event.
    private static let launchLabels = ["didFinishLaunchingWithOptions", "willFinishLaunchingWithOptions", "willConnectTo"]
    /// Names that are callbacks as they are, or as the first word of a longer name (`handleDeepLink`).
    private static let callbackWords = ["did", "will", "perform", "handle", "userNotificationCenter"]

    /// The category of a trigger named `name`, whose parameters are written as in the map (`_ url: URL`).
    static func categorize(name: String, inputs: [String] = [], uiEvent: String? = nil) -> TriggerCategory {
        if uiEvent != nil { return .uiEvent }
        if name == "application" || name == "scene" {
            let launches = inputs.contains { input in launchLabels.contains { input.hasPrefix($0 + " ") || input.hasPrefix($0 + ":") } }
            return launches ? .entryPoint : .systemCallback
        }
        if FlowTreeModel.entryNames.contains(name) { return .entryPoint }
        if callbackWords.contains(where: { startsWithWord(name, $0) }) { return .systemCallback }
        if name.hasSuffix("Refresh") { return .systemCallback }
        let lowered = name.lowercased()
        if lowered.contains("deeplink") || lowered.contains("universallink") { return .systemCallback }
        // `open(_ url: URL)` is how a deep link or a document arrives.
        if name == "open", inputs.contains(where: { parameterType($0).hasPrefix("URL") }) { return .systemCallback }
        return .unreferenced
    }

    /// Whether `name` is `word`, or starts with it followed by a capitalized word: `didReceive` for `did`, not `didactic`.
    private static func startsWithWord(_ name: String, _ word: String) -> Bool {
        guard name.hasPrefix(word) else { return false }
        guard let next = name.dropFirst(word.count).first else { return true }
        return next.isUppercase
    }

    /// The type of a parameter written `label name: Type`.
    private static func parameterType(_ input: String) -> String {
        guard let colon = input.firstIndex(of: ":") else { return "" }
        return input[input.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
}

/// A trigger as the sidebar lists it.
struct TriggerListing: Equatable, Sendable {
    let id: String
    /// `Owner.name`, or the name alone outside any type.
    let title: String
    let module: String?
    let category: TriggerCategory
    /// Conditions and calls written in the trigger's own body.
    let conditions: Int
    let actions: Int
}

/// One category of the sidebar: its header, how many triggers match, and the triggers shown under it.
struct TriggerSection: Equatable {
    let category: TriggerCategory
    let count: Int
    let isCollapsed: Bool
    /// Empty while the section is collapsed.
    let triggers: [TriggerListing]
}

/// Groups triggers into the sidebar's sections.
enum TriggerOutline {
    /// The sections for `listings`, in category order and keeping the listings' order inside each. A trigger shows when
    /// its title or module matches `query` and its module is not hidden; a category with none is left out.
    static func sections(_ listings: [TriggerListing], query: String, hiddenModules: Set<String>,
                         collapsed: Set<TriggerCategory>) -> [TriggerSection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = ExplorerSearchQuery(trimmed)
        var grouped: [TriggerCategory: [TriggerListing]] = [:]
        for listing in listings {
            if let module = listing.module, hiddenModules.contains(module) { continue }
            guard trimmed.isEmpty || search.matches(listing.title) || listing.module.map(search.matches) == true else { continue }
            grouped[listing.category, default: []].append(listing)
        }
        return TriggerCategory.allCases.compactMap { category in
            guard let triggers = grouped[category], !triggers.isEmpty else { return nil }
            let isCollapsed = collapsed.contains(category)
            return TriggerSection(category: category, count: triggers.count, isCollapsed: isCollapsed, triggers: isCollapsed ? [] : triggers)
        }
    }
}
