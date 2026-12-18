import Foundation

/// What the user plans in the Flow view: screens, triggers and the actions they run, which are not in the code yet. A
/// design is kept per project, apart from the map, so generating the map again keeps it; it never changes the sources.
///
/// Planned ids start with `design:`. A planned event (a trigger) may go on a planned screen or a real one, and planned
/// actions may go on a planned event or a real one; an action that opens a screen may lead to any screen.
struct FlowDesign: Codable, Equatable {
    struct Screen: Codable, Equatable {
        let id: String
        var name: String
    }

    struct Event: Codable, Equatable {
        let id: String
        /// The screen it is on: planned or real.
        let screen: String
        var title: String
        /// A trigger's ``SwiftDeclaration/uiEvent`` kind: `Button`, `onAppear`, `task`…
        var kind: String
        var input: FlowTriggerSettings?
        var presentation: FlowInteractionPresentation?
    }

    /// Which list of a condition a step is in; a delay has only ``then``.
    enum Branch: String, Codable, Sendable {
        case then
        case otherwise = "else"
        case onComplete
    }

    /// A list of steps: an event's own, or a branch of a condition or a delay of that event.
    struct Container: Hashable, Sendable {
        let event: String
        /// The condition or delay it is in; `nil` for the event's own steps.
        var parent: String? = nil
        var branch: Branch = .then
    }

    /// One step an event runs: an action, a condition with Then and Else branches, or a delay before its steps.
    ///
    /// Steps are kept flat, each naming the step it is in, so a chain of any depth is stored, read and walked without
    /// recursion.
    struct Node: Equatable {
        enum Content: Codable, Equatable, Sendable {
            case action(FlowAction)
            case condition(expression: String)
            case delay(seconds: Double)
            case loop(expression: String)
            case animate(duration: String, curve: FlowAnimationCurve)

            var secondaryBranch: Branch? {
                switch self {
                case .condition: .otherwise
                case .animate: .onComplete
                default: nil
                }
            }

            var hasSecondaryBranch: Bool { secondaryBranch != nil }

            /// Whether steps go inside it.
            var holdsSteps: Bool {
                if case .action = self { return false }
                return true
            }
        }

        let id: String
        /// The event that runs it: planned or real.
        let event: String
        /// The condition or delay it is in; `nil` at the top of its event's steps.
        var parent: String? = nil
        var branch: Branch = .then
        var content: Content
        var call: FlowCallSettings?
        var delayExpression: String?
        var presentation: FlowInteractionPresentation?

        var action: FlowAction? {
            if case .action(let action) = content { return action }
            return nil
        }

        var container: Container { Container(event: event, parent: parent, branch: branch) }
    }

    var screens: [Screen] = []
    var events: [Event] = []
    /// Every event's steps, flat: a list's steps are the ones naming its event, parent and branch, in this order.
    var nodes: [Node] = []
    /// The screen the app starts at, as the design chooses it: planned or real; `nil` leaves the start to the code.
    var startScreen: String?
    var variables: [FlowVariable]?

    /// The Else row of a condition, as the flow shows it: selecting it targets the else branch.
    static func elseID(of condition: String) -> String { condition + "#else" }

    /// The condition of an Else row's id.
    static func condition(ofElse id: String) -> String? {
        id.hasSuffix("#else") ? String(id.dropLast(5)) : nil
    }

    static func completionID(of animation: String) -> String { animation + "#complete" }

    static func owner(ofBranch id: String) -> (id: String, branch: Branch)? {
        if let id = condition(ofElse: id) { return (id, .otherwise) }
        if id.hasSuffix("#complete") { return (String(id.dropLast("#complete".count)), .onComplete) }
        return nil
    }

    static func secondaryID(of owner: String, branch: Branch) -> String {
        branch == .onComplete ? completionID(of: owner) : elseID(of: owner)
    }

    /// The kinds a planned event can be, in menu order: triggers only, since showing a screen is an action.
    static let eventKinds = ["Button", "onTapGesture", "onLongPressGesture", "onAppear", "onDisappear", "task", "onSubmit",
                             "onChange", "onDrag", "onScroll", "onOpenURL", "refreshable", "onTimer"]

    static func isPlanned(_ id: String) -> Bool { id.hasPrefix("design:") }

    static func newID(_ kind: String) -> String { "design:\(kind):\(UUID().uuidString)" }

    init() {}

    // MARK: Coding

    private enum CodingKeys: String, CodingKey { case screens, events, nodes, startScreen, variables }
    /// What older designs kept: links from an event to a screen, now Open Page, Open Sheet or Popover actions.
    private enum LegacyKeys: String, CodingKey { case links }
    private struct LegacyLink: Codable {
        let id: String
        let event: String
        let to: String
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        screens = try container.decodeIfPresent([Screen].self, forKey: .screens) ?? []
        events = try container.decodeIfPresent([Event].self, forKey: .events) ?? []
        nodes = try container.decodeIfPresent([Node].self, forKey: .nodes) ?? []
        startScreen = try container.decodeIfPresent(String.self, forKey: .startScreen)
        variables = try container.decodeIfPresent([FlowVariable].self, forKey: .variables)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let links = try legacy.decodeIfPresent([LegacyLink].self, forKey: .links) ?? []
        migrate(links)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(screens, forKey: .screens)
        try container.encode(events, forKey: .events)
        try container.encode(nodes, forKey: .nodes)
        try container.encodeIfPresent(startScreen, forKey: .startScreen)
        try container.encodeIfPresent(variables, forKey: .variables)
    }

    /// Turns what older designs planned into triggers with actions: an event of a navigation kind (`sheet`,
    /// `NavigationLink`…) becomes a button whose actions show its screens the way the kind did, or, with no link, one
    /// such action with no target; a link from any other event, planned or real, becomes an Open Page push. A link's
    /// id is kept as its action's.
    private mutating func migrate(_ links: [LegacyLink]) {
        var oldKinds: [String: String] = [:]
        let linked = Set(links.map(\.event))
        for index in events.indices where SwiftDeclaration.navigationEvents.contains(events[index].kind) {
            let old = events[index]
            oldKinds[old.id] = old.kind
            events[index].kind = "Button"
            if old.title == old.kind { events[index].title = Self.defaultTitle(for: "Button") }
            if !linked.contains(old.id) {
                nodes.append(Node(id: Self.newID("node"), event: old.id, content: .action(.migrating(kind: old.kind, target: nil))))
            }
        }
        for link in links where !nodes.contains(where: { $0.id == link.id }) {
            nodes.append(Node(id: link.id, event: link.event, content: .action(.migrating(kind: oldKinds[link.event] ?? "", target: link.to))))
        }
    }

    // MARK: Screens and events

    /// Adds a screen; a name already taken, by a planned screen or one of `taken` (such as the real screens), gets a
    /// number (`Profile 2`).
    @discardableResult
    mutating func addScreen(named name: String, avoiding taken: Set<String> = []) -> String {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Screen" : name
        var unique = base
        var number = 2
        while taken.contains(unique) || screens.contains(where: { $0.name == unique }) {
            unique = "\(base) \(number)"
            number += 1
        }
        let id = Self.newID("screen")
        screens.append(Screen(id: id, name: unique))
        return id
    }

    @discardableResult
    mutating func addEvent(to screen: String, title: String, kind: String) -> String {
        let id = Self.newID("event")
        events.append(Event(id: id, screen: screen, title: title, kind: kind))
        return id
    }

    /// Renames a planned screen or event; a blank name is ignored.
    mutating func rename(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let index = screens.firstIndex(where: { $0.id == id }) { screens[index].name = trimmed }
        if let index = events.firstIndex(where: { $0.id == id }) { events[index].title = trimmed }
        if node(id) != nil { updatePresentation(id) { $0.name = trimmed } }
    }

    /// Chooses the screen the app starts at, planned or real; `nil` clears the choice.
    mutating func setStartScreen(_ id: String?) {
        startScreen = id
    }

    mutating func setKind(_ id: String, _ kind: String) {
        if let index = events.firstIndex(where: { $0.id == id }) { events[index].kind = kind }
    }

    // MARK: Steps

    /// An event's own steps, in the order it runs them; the steps in their branches are not listed.
    func actions(of event: String) -> [Node] { children(of: Container(event: event)) }

    /// The steps of a list, in order.
    func children(of container: Container) -> [Node] { nodes.filter { $0.container == container } }

    /// The steps in the same list as `id`, with it.
    func siblings(of id: String) -> [Node] { node(id).map { children(of: $0.container) } ?? [] }

    func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// The action of a step, when it is one.
    func action(_ id: String) -> FlowAction? { node(id)?.action }

    /// The list a step is in.
    func container(of id: String) -> Container? { node(id)?.container }

    /// Where a step added "into" `id` goes: a condition's Then branch, an Else row's branch, a delay's steps, or, for
    /// an action, the list it is in; `nil` for an id that is no step.
    func container(into id: String) -> Container? {
        if let branch = Self.owner(ofBranch: id), let node = node(branch.id), node.content.secondaryBranch == branch.branch {
            return Container(event: node.event, parent: branch.id, branch: branch.branch)
        }
        guard let node = node(id) else { return nil }
        return node.content.holdsSteps ? Container(event: node.event, parent: id) : node.container
    }

    /// Adds a step at the end of a list. A parent that is not a condition or a delay of the same event puts it at the
    /// top of the event's steps instead, and a delay has no else branch.
    @discardableResult
    mutating func add(_ content: Node.Content, into container: Container) -> String {
        var container = container
        if let parent = container.parent {
            let holder = node(parent)
            if holder?.event != container.event || holder?.content.holdsSteps != true {
                container = Container(event: container.event)
            } else if container.branch != holder?.content.secondaryBranch {
                container.branch = .then
            }
        } else {
            container.branch = .then
        }
        let id = Self.newID("node")
        nodes.append(Node(id: id, event: container.event, parent: container.parent, branch: container.branch, content: content))
        return id
    }

    /// Adds a step to the list `id` is in, right after it; `nil` for an id that is no step.
    @discardableResult
    mutating func insert(_ content: Node.Content, after id: String) -> String? {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return nil }
        let anchor = nodes[index]
        let newID = Self.newID("node")
        // A list's order is the order of its steps in the flat list, so the slot after the anchor is next to it.
        nodes.insert(Node(id: newID, event: anchor.event, parent: anchor.parent, branch: anchor.branch, content: content), at: index + 1)
        return newID
    }

    /// Adds an action at the end of an event's own steps.
    @discardableResult
    mutating func addAction(_ action: FlowAction, to event: String) -> String {
        add(.action(action), into: Container(event: event))
    }

    mutating func setAction(_ id: String, _ action: FlowAction) {
        setContent(id, .action(action))
    }

    /// Changes a step's parameters; a step keeps its kind: an action stays an action, a condition a condition.
    mutating func setContent(_ id: String, _ content: Node.Content) {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return }
        switch (nodes[index].content, content) {
        case let (.action(old), .action(action)):
            if old.kind != action.kind || old.function != action.function { nodes[index].call = nil }
            nodes[index].content = content
        case (.condition, .condition), (.delay, .delay), (.loop, .loop), (.animate, .animate):
            nodes[index].content = content
        default: break
        }
    }

    /// Points an action that opens a screen at `screen`; other steps stay as they are.
    mutating func setTarget(of id: String, to screen: String?) {
        guard let action = action(id) else { return }
        setAction(id, action.withTarget(screen))
    }

    /// Moves a step `offset` places in its list, as far as it can go; its own steps go with it.
    mutating func move(_ id: String, by offset: Int) {
        guard offset != 0, let node = node(id) else { return }
        let siblings = nodes.indices.filter { nodes[$0].container == node.container }
        guard let position = siblings.firstIndex(where: { nodes[$0].id == id }) else { return }
        let destination = min(max(position + offset, 0), siblings.count - 1)
        guard destination != position else { return }
        // Rotate the steps between the two places, keeping the slots of the list's steps in the flat list.
        var ordered = siblings.map { nodes[$0] }
        let moved = ordered.remove(at: position)
        ordered.insert(moved, at: destination)
        for (slot, index) in siblings.enumerated() { nodes[index] = ordered[slot] }
    }

    /// Plans a way from an event to a screen: an Open Page push at the end of its steps; `nil` when it already pushes
    /// that screen.
    @discardableResult
    mutating func addLink(from event: String, to screen: String) -> String? {
        let push = FlowAction.openPage(target: screen, style: .push)
        guard !actions(of: event).contains(where: { $0.action == push }) else { return nil }
        return addAction(push, to: event)
    }

    // MARK: Removing

    /// Removes a planned screen, event or step, with what depends on it: a screen's events, an event's steps, a
    /// condition's or a delay's steps at every depth. An action that opened a removed screen stays, with no target, and
    /// a removed start screen is no longer the start.
    mutating func remove(_ id: String) {
        var gone: Set<String> = [id]
        if screens.contains(where: { $0.id == id }) {
            screens.removeAll { $0.id == id }
            if startScreen == id { startScreen = nil }
            for event in events where event.screen == id { gone.insert(event.id) }
        }
        events.removeAll { gone.contains($0.id) }
        // The steps inside a removed step, breadth first.
        var inside: [String: [String]] = [:]
        for node in nodes { if let parent = node.parent { inside[parent, default: []].append(node.id) } }
        var queue = [id]
        var head = 0
        while head < queue.count {
            for child in inside[queue[head]] ?? [] where gone.insert(child).inserted { queue.append(child) }
            head += 1
        }
        nodes.removeAll { gone.contains($0.id) || gone.contains($0.event) }
        for index in nodes.indices {
            if let action = nodes[index].action, let target = action.target, gone.contains(target) {
                nodes[index].content = .action(action.withTarget(nil))
            }
        }
    }
}

extension FlowDesign.Node: Codable {
    private enum CodingKeys: String, CodingKey { case id, event, parent, branch, content, call, delayExpression, presentation }

    /// Steps saved before chains had no parent or branch: they are an event's own.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        event = try container.decode(String.self, forKey: .event)
        parent = try container.decodeIfPresent(String.self, forKey: .parent)
        branch = try container.decodeIfPresent(FlowDesign.Branch.self, forKey: .branch) ?? .then
        content = try container.decode(Content.self, forKey: .content)
        call = try container.decodeIfPresent(FlowCallSettings.self, forKey: .call)
        delayExpression = try container.decodeIfPresent(String.self, forKey: .delayExpression)
        presentation = try container.decodeIfPresent(FlowInteractionPresentation.self, forKey: .presentation)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(event, forKey: .event)
        try container.encodeIfPresent(parent, forKey: .parent)
        if branch != .then { try container.encode(branch, forKey: .branch) }
        try container.encode(content, forKey: .content)
        try container.encodeIfPresent(call, forKey: .call)
        try container.encodeIfPresent(delayExpression, forKey: .delayExpression)
        try container.encodeIfPresent(presentation, forKey: .presentation)
    }
}
