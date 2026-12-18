import CoreGraphics
import Foundation

/// The app's user flow, read from a map: its screens and the transitions between them.
///
/// A screen is a type that is a SwiftUI view or a view controller and that either has UI events or is where one leads;
/// a view that is only embedded in others (a row, a badge) is a component and stays out. A transition starts at an
/// event of a screen and ends at the first screen the event builds, directly (`NavigationLink`, `.sheet { Detail() }`,
/// `Button { push(Detail()) }`) or through the calls it makes, followed breadth first through resolved calls only, so
/// an ambiguous call never invents a transition.
struct UserFlow: Equatable {
    struct Event: Equatable {
        let id: String
        /// `Button "Sign in"`, `sheet`, `tapped` for an `@IBAction`.
        let title: String
        /// The ``SwiftDeclaration/uiEvent`` kind: `Button`, `onAppear`, `NavigationLink`, `IBAction`…
        var kind: String
        let line: Int?
        /// Planned in the design, not written in the code.
        var isPlanned = false
        /// The planned steps it runs, as its card lists them under it.
        var steps: [Step] = []
        /// The steps found in the source, regenerated with the map.
        var sourceSteps: [Step] = []

        var presentation: FlowInteractionPresentation?
        var input: FlowTriggerSettings?

        var visiblePlannedSteps: [Step] { steps.filter { !$0.isHidden } }

        var displayedSteps: [Step] { sourceSteps + visiblePlannedSteps }
    }

    /// A step of an event, as a row under it.
    struct Step: Equatable {
        enum SourceKind: Equatable {
            case action, condition, branch, delay

            var symbol: String {
                switch self {
                case .action: "function"
                case .condition: "arrow.triangle.branch"
                case .branch: "arrow.turn.down.right"
                case .delay: "timer"
                }
            }
        }

        enum Kind: Equatable {
            case action(FlowAction)
            /// `If <expression>`: its Then steps follow, one level in.
            case condition(String)
            /// The Else row of a condition, level with it: its else steps follow, one level in.
            case otherwise(condition: String)
            /// `Wait <seconds> s`: its steps follow, one level in.
            case delay(Double)
            case loop(String)
            case animate(duration: String, curve: FlowAnimationCurve)
            case onComplete(animation: String)
            case source(SourceKind, String)
        }

        /// The node's id; an Else row's is ``FlowDesign/elseID(of:)`` of its condition.
        let id: String
        /// The event that runs it.
        let event: String
        /// How far it is indented under its event: 0 for the event's own steps.
        let depth: Int
        let kind: Kind
        /// The branch it is in, as a transition from it is labeled: `if isValid`, `else`, `after 0.5 s`; `nil` for an
        /// event's own steps.
        var context: String? = nil
        var presentation: FlowInteractionPresentation?
        var delayExpression: String?
        var isHidden = false
        var isDisabled = false

        var action: FlowAction? {
            if case .action(let action) = kind { return action }
            return nil
        }

        var isBranch: Bool {
            switch kind {
            case .otherwise, .onComplete: true
            default: false
            }
        }

        var isPlanned: Bool {
            if case .source = kind { return false }
            return true
        }

        /// Short: `If isValid`, `Else`, `Wait 0.5 s`, or the action's type.
        var title: String {
            if let name = presentation?.name { return name }
            return switch kind {
            case .action(let action): action.kind.title
            case .condition(let expression): "If " + expression
            case .otherwise: "Else"
            case .delay(let seconds): "Wait " + (delayExpression.map { $0 + " s" } ?? UserFlow.seconds(seconds))
            case .loop(let expression): "Loop · " + expression
            case .animate(let duration, _): "Animate · " + duration + " s"
            case .onComplete: "On Complete"
            case .source(_, let title): title
            }
        }

        /// The row's text, with an action's parameters: `Open Sheet → LoginScreen · medium`.
        func text(screenName: (String) -> String?, functions: FlowFunctionCatalog? = nil, compact: Bool = false) -> String {
            if let name = presentation?.name { return name }
            return action?.title(screenName: screenName, functions: functions, compact: compact) ?? title
        }
    }

    /// `0.5 s`, `1 s`.
    static func seconds(_ value: Double) -> String { String(format: "%g s", value) }

    /// An event's steps as rows, in the order they run: each condition followed by its Then steps, its Else row and
    /// its else steps; each delay by its steps. Walked with a stack, so a chain of any depth is fine; a step whose
    /// parent is not there, or not a condition or a delay, is left out.
    static func outline(_ nodes: [FlowDesign.Node], event: String,
                        presentation: FlowInteractionPresentation? = nil) -> [Step] {
        let lists = Dictionary(grouping: nodes, by: \.container)
        struct Item {
            let node: FlowDesign.Node
            let depth: Int
            let context: String?
            let hidden: Bool
            let disabled: Bool
            var secondary: FlowDesign.Branch?
        }
        var steps: [Step] = []
        var stack = (lists[.init(event: event)] ?? []).reversed().map {
            Item(node: $0, depth: 0, context: nil, hidden: presentation?.collapsed == true,
                 disabled: presentation?.disabled == true)
        }
        var visited: Set<String> = []
        while let item = stack.popLast() {
            let node = item.node
            let disabled = item.disabled || node.presentation?.disabled == true
            if let branch = item.secondary {
                let kind: Step.Kind = branch == .onComplete ? .onComplete(animation: node.id) : .otherwise(condition: node.id)
                steps.append(Step(id: FlowDesign.secondaryID(of: node.id, branch: branch), event: event, depth: item.depth,
                                  kind: kind, context: item.context, isHidden: item.hidden, isDisabled: disabled))
                continue
            }
            guard visited.insert(node.id).inserted else { continue }
            let kind: Step.Kind
            let innerContext: String?
            switch node.content {
            case .action(let action): (kind, innerContext) = (.action(action), nil)
            case .condition(let expression): (kind, innerContext) = (.condition(expression), "if " + expression)
            case .delay(let seconds): (kind, innerContext) = (.delay(seconds), "after " + (node.delayExpression.map { $0 + " s" } ?? Self.seconds(seconds)))
            case .loop(let expression): (kind, innerContext) = (.loop(expression), "loop")
            case .animate(let duration, let curve): (kind, innerContext) = (.animate(duration: duration, curve: curve), "animate")
            }
            steps.append(Step(id: node.id, event: event, depth: item.depth, kind: kind, context: item.context,
                              presentation: node.presentation, delayExpression: node.delayExpression, isHidden: item.hidden, isDisabled: disabled))
            guard node.content.holdsSteps else { continue }
            let hidden = item.hidden || node.presentation?.collapsed == true
            if let branch = node.content.secondaryBranch {
                for child in (lists[.init(event: event, parent: node.id, branch: branch)] ?? []).reversed() {
                    stack.append(Item(node: child, depth: item.depth + 1, context: branch == .onComplete ? "on complete" : "else",
                                      hidden: hidden || node.presentation?.secondaryCollapsed == true, disabled: disabled))
                }
                stack.append(Item(node: node, depth: item.depth, context: item.context,
                                  hidden: hidden, disabled: disabled, secondary: branch))
            }
            for child in (lists[.init(event: event, parent: node.id)] ?? []).reversed() {
                stack.append(Item(node: child, depth: item.depth + 1, context: innerContext, hidden: hidden, disabled: disabled))
            }
        }
        return steps
    }

    struct Screen: Equatable {
        let id: String
        let name: String
        let module: String?
        /// In source order.
        var events: [Event]
        /// Planned in the design, not written in the code.
        var isPlanned = false
    }

    struct Transition: Equatable {
        let from: String
        let event: String
        let to: String
        /// `Owner.name` of each function between the event and the screen it builds, in call order.
        let via: [String]
        /// The event itself navigates: a `NavigationLink`, `.sheet`, `.fullScreenCover`, `.popover`, `.navigationDestination`.
        let isNavigation: Bool
        /// It leads to a screen in the same or an earlier column: a way back, such as signing out.
        var isBack: Bool
        /// The planned action it comes from, when it is planned rather than found in the code.
        var link: String? = nil
        /// A planned transition's small label: how it shows the screen (`push`, `sheet · medium`).
        var label: String? = nil
        /// A planned Dismiss: back from its screen to one that leads there. It is always a way back and leaves the
        /// columns alone.
        var isDismiss = false
    }

    /// How the app reaches a screen when it starts: an entry point's calls build it.
    struct Launch: Equatable {
        /// The entry point, `Owner.name`.
        let entry: String
        let to: String
        /// `Owner.name` of each function between the entry point and the screen.
        let via: [String]
    }

    /// By column, then in source order.
    var screens: [Screen] = []
    /// The screens the app starts at, in the order its entry points reach them.
    var launches: [Launch] = []
    /// By screen, then by event, in the order each event reaches its screens.
    var transitions: [Transition] = []
    /// Each screen's column: how many transitions from an entry screen it takes to reach it.
    var layers: [String: Int] = [:]
    /// The screen the design chooses as the app's start, when the flow shows it: the first column starts with it.
    var startScreen: String?
    /// The imported declarations a planned call can reference.
    var functions = FlowFunctionCatalog()

    var entryScreens: [Screen] { screens.filter { layers[$0.id] == 0 } }

    func screen(_ id: String) -> Screen? { screens.first { $0.id == id } }

    func event(_ id: String) -> Event? {
        for screen in screens { if let event = screen.events.first(where: { $0.id == id }) { return event } }
        return nil
    }

    /// A step shown under an event.
    func step(_ id: String) -> Step? {
        for screen in screens {
            for event in screen.events {
                if let step = event.sourceSteps.first(where: { $0.id == id }) ?? event.steps.first(where: { $0.id == id }) {
                    return step
                }
            }
        }
        return nil
    }

    /// This flow with what the design plans: its screens, its events (on planned or real screens) and the steps of
    /// every event. An action that opens a screen that exists is a transition; a Dismiss goes back to every screen that
    /// leads to its own. Columns are worked out again for the whole.
    func applying(_ design: FlowDesign) -> UserFlow {
        var flow = self
        for screen in design.screens {
            flow.screens.append(Screen(id: screen.id, name: screen.name, module: nil, events: [], isPlanned: true))
        }
        for event in design.events {
            guard let index = flow.screens.firstIndex(where: { $0.id == event.screen }) else { continue }
            flow.screens[index].events.append(Event(id: event.id, title: event.title, kind: event.kind, line: nil, isPlanned: true, presentation: event.presentation, input: event.input))
        }
        var nodes: [String: [FlowDesign.Node]] = [:]
        for node in design.nodes { nodes[node.event, default: []].append(node) }
        let screenIDs = Set(flow.screens.map(\.id))
        flow.startScreen = design.startScreen.flatMap { screenIDs.contains($0) ? $0 : nil }
        var dismissals: [(screen: String, step: Step)] = []
        for screenIndex in flow.screens.indices {
            let screen = flow.screens[screenIndex].id
            for eventIndex in flow.screens[screenIndex].events.indices {
                let event = flow.screens[screenIndex].events[eventIndex].id
                guard let planned = nodes[event] else { continue }
                let steps = Self.outline(planned, event: event, presentation: flow.screens[screenIndex].events[eventIndex].presentation)
                flow.screens[screenIndex].events[eventIndex].steps = steps
                for step in steps {
                    guard !step.isDisabled, let action = step.action else { continue }
                    if action.kind == .dismissPage || action.kind == .dismissSheet {
                        dismissals.append((screen, step))
                    } else if let target = action.target, screenIDs.contains(target) {
                        flow.transitions.append(Transition(from: screen, event: event, to: target, via: [], isNavigation: true,
                                                           isBack: false, link: step.id, label: Self.label(of: step)))
                    }
                }
            }
        }
        flow.assignLayers()
        // Back to the screens that lead here, each once, in the order their transitions come.
        for (screen, step) in dismissals {
            var sources: [String] = []
            for transition in flow.transitions where transition.to == screen && transition.from != screen && !transition.isDismiss
                && !sources.contains(transition.from) {
                sources.append(transition.from)
            }
            for source in sources {
                flow.transitions.append(Transition(from: screen, event: step.event, to: source, via: [], isNavigation: true, isBack: true,
                                                   link: step.id, label: Self.label(of: step), isDismiss: true))
            }
        }
        return flow
    }

    /// A planned transition's label: its branch and how it shows the screen, `if isValid · push`.
    private static func label(of step: Step) -> String? {
        let parts = [step.context, step.action?.styleLabel].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Whether a type with these supertypes draws a screen.
    static func isViewType(_ inherited: [String]) -> Bool {
        inherited.contains { name in
            name == "View" || name == "SwiftUI.View" || name.hasSuffix("ViewController")
        }
    }

    static func build(_ map: ProjectMap) -> UserFlow {
        var byID: [String: ProjectMap.Node] = [:]
        for node in map.nodes where byID[node.id] == nil { byID[node.id] = node }
        let viewTypes = Set(map.nodes.filter { node in
            let type = map.nodeType(of: node)
            return (type == "struct" || type == "class") && isViewType(node.properties?["inherits"] ?? [])
        }.map(\.id))
        var owners: [String: String] = [:]
        var calls: [String: [String]] = [:]
        for edge in map.edges {
            if edge.kind == .connection, edge.type == GraphBuiltins.contains.id {
                owners[edge.to] = edge.from
            } else if edge.kind == .candidateCall || (edge.kind == .connection && edge.type == GraphBuiltins.calls.id),
                      edge.label == GraphBuiltins.certainCallLabel {
                // Calls between functions are stored as `candidateCall` edges; a possible call has no `call` label.
                calls[edge.from, default: []].append(edge.to)
            }
        }
        // Each view type's events: the UI event nodes it contains.
        var events: [String: [Event]] = [:]
        for node in map.nodes {
            guard let kind = node.properties?["ui"]?.first, let owner = owners[node.id], viewTypes.contains(owner) else { continue }
            events[owner, default: []].append(Event(id: node.id, title: node.name, kind: kind, line: node.line))
        }
        func title(_ id: String) -> String {
            guard let node = byID[id] else { return id }
            if let owner = owners[id].flatMap({ byID[$0] }), owner.kind != .file {
                let name = owner.name.hasPrefix("extension ") ? String(owner.name.dropFirst(10)) : owner.name
                return name + "." + node.name
            }
            return node.name
        }
        let sourceOrder: (String, String) -> Bool = { first, second in
            let a = byID[first], b = byID[second]
            return (a?.path ?? "", a?.line ?? 0, first) < (b?.path ?? "", b?.line ?? 0, second)
        }
        for key in calls.keys { calls[key]?.sort(by: sourceOrder) }
        let chains = SourceFlowChains(calls: calls.mapValues(Set.init), nodeName: { byID[$0]?.name }) { id in
            byID[id]?.properties?[FunctionFlow.property].map(FunctionFlow.init(lines:))
        }
        /// The screens `start` builds, breadth first through the calls, with the functions on the way; a view type
        /// ends a path, and `own` (the screen the start belongs to) is no destination.
        func reach(from start: String, own: String?) -> [(to: String, via: [String])] {
            var found: [(to: String, via: [String])] = []
            var parent: [String: String] = [start: start]
            var queue = [start]
            var head = 0
            while head < queue.count {
                let current = queue[head]
                head += 1
                for next in calls[current] ?? [] where parent[next] == nil {
                    parent[next] = current
                    guard viewTypes.contains(next) else {
                        queue.append(next)
                        continue
                    }
                    guard next != own else { continue }
                    var via: [String] = []
                    var step = current
                    while step != start {
                        via.append(title(step))
                        step = parent[step] ?? start
                    }
                    found.append((next, via.reversed()))
                }
            }
            return found
        }
        var transitions: [Transition] = []
        var targets = Set<String>()
        for screen in events.keys.sorted(by: sourceOrder) {
            events[screen] = events[screen]?.sorted { ($0.line ?? 0, $0.id) < ($1.line ?? 0, $1.id) }.map { event in
                var event = event
                event.sourceSteps = chains.steps(for: event.id)
                return event
            }
            for event in events[screen] ?? [] {
                for (to, via) in reach(from: event.id, own: screen) {
                    transitions.append(Transition(from: screen, event: event.id, to: to, via: via,
                                                  isNavigation: SwiftDeclaration.navigationEvents.contains(event.kind), isBack: false))
                    targets.insert(to)
                }
            }
        }
        // The app's start: entry points no call reaches (`launch`, `main`, the launch callbacks).
        var called = Set<String>()
        for edge in map.edges where edge.kind == .candidateCall || edge.type == GraphBuiltins.calls.id { called.insert(edge.to) }
        let entries = map.nodes.filter { node in
            node.kind == .function && node.properties?["ui"] == nil && !called.contains(node.id)
                && TriggerCategory.categorize(name: node.name, inputs: node.inputs) == .entryPoint
        }.map(\.id).sorted(by: sourceOrder)
        var launches: [Launch] = []
        for entry in entries {
            for (to, via) in reach(from: entry, own: nil) where !launches.contains(where: { $0.to == to }) {
                launches.append(Launch(entry: title(entry), to: to, via: via))
                targets.insert(to)
            }
        }
        var flow = UserFlow()
        flow.functions = FlowFunctionCatalog(map)
        let screenIDs = Set(events.keys).union(targets).sorted(by: sourceOrder)
        flow.screens = screenIDs.map { id in
            let node = byID[id]
            return Screen(id: id, name: node?.name ?? id, module: node.map { $0.module ?? ProjectMap.moduleName(forPath: $0.path) },
                          events: events[id] ?? [])
        }
        flow.transitions = transitions
        flow.launches = launches
        flow.assignLayers()
        return flow
    }

    /// Columns from the start: a depth-first search from the screens the app starts at (or, without any, from those
    /// nothing leads to) marks the transitions that close a loop as ways back; every other transition goes at least
    /// one column right, each screen in the column of the longest path to it. Starts with fewer ways in go first, so a
    /// sign-in screen comes before the home it leads to. A chosen ``startScreen`` is the first start of all, and every
    /// transition into it is a way back, so it is in the first column. All loops, no recursion.
    mutating func assignLayers() {
        let order = Dictionary(uniqueKeysWithValues: screens.enumerated().map { ($1.id, $0) })
        var outgoing: [String: [String]] = [:]
        var incoming: [String: Int] = [:]
        var pairs = Set<String>()
        for transition in transitions where transition.from != transition.to && !transition.isDismiss {
            guard pairs.insert(transition.from + "\u{1F}" + transition.to).inserted else { continue }
            outgoing[transition.from, default: []].append(transition.to)
            incoming[transition.to, default: 0] += 1
        }
        let rank: (String, String) -> Bool = { (incoming[$0] ?? 0, order[$0] ?? 0) < (incoming[$1] ?? 0, order[$1] ?? 0) }
        var roots: [String] = []
        for launch in launches where order[launch.to] != nil && !roots.contains(launch.to) { roots.append(launch.to) }
        if roots.isEmpty { roots = screens.map(\.id).filter { incoming[$0] == nil } }
        roots.sort(by: rank)
        let start = startScreen.flatMap { order[$0] != nil ? $0 : nil }
        if let start {
            roots.removeAll { $0 == start }
            roots.insert(start, at: 0)
        }
        let rootSet = Set(roots)
        let starts = roots + screens.map(\.id).filter { !rootSet.contains($0) }.sorted(by: rank)
        // 1 while on the search path, 2 once finished.
        var state: [String: Int] = [:]
        var back = Set<String>()
        for start in starts where state[start] == nil {
            state[start] = 1
            var stack: [(id: String, next: Int)] = [(start, 0)]
            while let top = stack.last {
                let targets = outgoing[top.id] ?? []
                guard top.next < targets.count else {
                    state[top.id] = 2
                    stack.removeLast()
                    continue
                }
                stack[stack.count - 1].next += 1
                let target = targets[top.next]
                if state[target] == 1 {
                    back.insert(top.id + "\u{1F}" + target)
                } else if state[target] == nil {
                    state[target] = 1
                    stack.append((target, 0))
                }
            }
        }
        if let start {
            for (from, targets) in outgoing where targets.contains(start) { back.insert(from + "\u{1F}" + start) }
        }
        // Longest path over what is left, which has no loops.
        var degree: [String: Int] = [:]
        for (from, targets) in outgoing {
            for target in targets where !back.contains(from + "\u{1F}" + target) { degree[target, default: 0] += 1 }
        }
        var layers: [String: Int] = [:]
        var queue = starts.filter { degree[$0] == nil }
        for id in queue { layers[id] = 0 }
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for target in outgoing[current] ?? [] where !back.contains(current + "\u{1F}" + target) {
                layers[target] = max(layers[target] ?? 0, (layers[current] ?? 0) + 1)
                degree[target, default: 1] -= 1
                if degree[target] == 0 { queue.append(target) }
            }
        }
        self.layers = layers
        for index in transitions.indices {
            let transition = transitions[index]
            transitions[index].isBack = transition.isDismiss || transition.from == transition.to
                || back.contains(transition.from + "\u{1F}" + transition.to)
        }
        // The start screen heads the first column.
        let first: (String) -> Int = { $0 == start ? 0 : 1 }
        screens.sort { (layers[$0.id] ?? 0, first($0.id), order[$0.id] ?? 0) < (layers[$1.id] ?? 0, first($1.id), order[$1.id] ?? 0) }
    }
}

/// Places the user flow's screens as cards in columns, one per layer, left to right. Inside a column a screen goes
/// next to the screens that lead to it: sorted by the height of the first event row pointing at it.
enum UserFlowLayout {
    static let cardWidth: CGFloat = 250
    static let headerHeight: CGFloat = 52
    static let eventHeight: CGFloat = 28
    /// A step's row under its event.
    static let stepHeight: CGFloat = 22
    /// How far each level of steps is indented, and the deepest level drawn further in.
    static let stepIndent: CGFloat = 14
    static let maxIndentLevel = 6
    static let footer: CGFloat = 10
    /// Wide enough for a `via` label between columns.
    static let columnGap: CGFloat = 210
    static let rowGap: CGFloat = 36
    static let margin: CGFloat = 40
    /// Room above the cards for the arrows that go over them: ways back and starts past the first column.
    static let top: CGFloat = 72
    /// The App start node, left of the first column when the app's entry points build a screen.
    static let launchSize = CGSize(width: 130, height: 40)
    static let launchGap: CGFloat = 200

    struct Result {
        var cards: [String: CGRect] = [:]
        /// Each event's row inside its card.
        var events: [String: CGRect] = [:]
        /// Each step's row, under its event.
        var steps: [String: CGRect] = [:]
        /// The App start node, when the flow has launches.
        var launch: CGRect?
        var size: CGSize = .zero
    }

    static func cardHeight(_ screen: UserFlow.Screen, hidingSourceOf hidden: Set<String> = []) -> CGFloat {
        let steps = screen.events.reduce(0) { count, event in
            count + event.visiblePlannedSteps.count + (hidden.contains(event.id) ? 0 : event.sourceSteps.count)
        }
        return cardHeight(eventCount: screen.events.count, stepCount: steps)
    }

    /// A card listing `eventCount` events with `stepCount` steps under them; an empty card keeps a row for
    /// "No events".
    static func cardHeight(eventCount: Int, stepCount: Int = 0) -> CGFloat {
        headerHeight + CGFloat(max(eventCount, 1)) * eventHeight + CGFloat(stepCount) * stepHeight + footer
    }

    /// The row of a step `depth` levels in, under the top of the card's rows at `y`.
    static func stepRow(cardX x: CGFloat, y: CGFloat, depth: Int) -> CGRect {
        let indent = 18 + CGFloat(min(depth, maxIndentLevel)) * stepIndent
        return CGRect(x: x + 6 + indent, y: y, width: cardWidth - 12 - indent, height: stepHeight)
    }

    static func layout(_ flow: UserFlow, hidingSourceOf hidden: Set<String> = []) -> Result {
        var result = Result()
        guard !flow.screens.isEmpty else { return result }
        var columns: [Int: [UserFlow.Screen]] = [:]
        for screen in flow.screens { columns[flow.layers[screen.id] ?? 0, default: []].append(screen) }
        var arriving: [String: [UserFlow.Transition]] = [:]
        for transition in flow.transitions where !transition.isBack { arriving[transition.to, default: []].append(transition) }
        var height: CGFloat = 0
        let deepest = columns.keys.max() ?? 0
        let launched = flow.launches.contains { flow.layers[$0.to] != nil } || flow.startScreen.map { flow.layers[$0] != nil } == true
        let left = margin + (launched ? launchSize.width + launchGap : 0)
        for column in 0...deepest {
            guard var screens = columns[column] else { continue }
            if column > 0 {
                // Next to what leads here: the lowest arrow start, from the columns already placed.
                let anchor: (UserFlow.Screen) -> CGFloat = { screen in
                    arriving[screen.id]?.compactMap { ($0.link.flatMap { result.steps[$0] } ?? result.events[$0.event])?.midY }.min()
                        ?? .greatestFiniteMagnitude
                }
                let order = Dictionary(uniqueKeysWithValues: screens.enumerated().map { ($1.id, $0) })
                screens.sort { (anchor($0), order[$0.id] ?? 0) < (anchor($1), order[$1.id] ?? 0) }
            }
            let x = left + CGFloat(column) * (cardWidth + columnGap)
            var y = top
            for screen in screens {
                let card = CGRect(x: x, y: y, width: cardWidth, height: cardHeight(screen, hidingSourceOf: hidden))
                result.cards[screen.id] = card
                var rowY = y + headerHeight
                for event in screen.events {
                    result.events[event.id] = CGRect(x: x + 6, y: rowY, width: cardWidth - 12, height: eventHeight)
                    rowY += eventHeight
                    for step in hidden.contains(event.id) ? event.visiblePlannedSteps : event.displayedSteps {
                        result.steps[step.id] = stepRow(cardX: x, y: rowY, depth: step.depth)
                        rowY += stepHeight
                    }
                }
                y = card.maxY + rowGap
            }
            height = max(height, y - rowGap)
        }
        if launched {
            // Level with the start screen, else with the first screen it starts at in the first column, or with the
            // first column's top.
            let chosen = flow.startScreen.flatMap { result.cards[$0] }.map(\.minY)
            let first = chosen ?? flow.launches.compactMap { launch in result.cards[launch.to].flatMap { flow.layers[launch.to] == 0 ? $0 : nil } }
                .map(\.minY).min() ?? top
            result.launch = CGRect(x: margin, y: first + 26 - launchSize.height / 2, width: launchSize.width, height: launchSize.height)
        }
        result.size = CGSize(width: left + margin + CGFloat(deepest + 1) * cardWidth + CGFloat(deepest) * columnGap,
                             height: height + margin)
        return result
    }
}
