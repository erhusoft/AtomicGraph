import Foundation
import AtomicGraph

/// One visible row of the Tree view.
struct FlowTreeRow: Equatable {
    enum Kind: Equatable {
        /// The root: the function the tree starts from.
        case trigger
        /// A condition or loop: `if`, `guard`, `switch`, `for`, `while`, `repeat`, `do`.
        case condition
        /// One branch of a condition: `then`, `else`, a `case`, a loop body, a `catch`.
        case branch
        /// A call; it opens into the called function's flow.
        case action
        /// One of the functions an ambiguous call may reach.
        case candidate
        /// A call back into a function already open above it: the tree stops there.
        case recursion
    }

    /// The row's path from the root, stable while the map does not change: the key for opening and closing it.
    let id: String
    let depth: Int
    let kind: Kind
    let title: String
    /// The type the row's function is declared in (`AppCoordinator`), shown before its name.
    let owner: String?
    /// The function node the row stands for: the root, a call's single target, a candidate.
    let nodeID: String?
    /// The module of ``nodeID``, when it has one.
    let module: String?
    /// The source line of a condition or call, in the function it is written in.
    let line: Int?
    let hasChildren: Bool
    let isExpanded: Bool
    /// Where a condition, branch or call row is written; ``FlowTreeModel/detail(of:)`` reads it.
    var origin: Origin? = nil

    /// The function a row is written in and the row's position in that function's flow.
    enum Origin: Equatable {
        case condition(function: String, index: Int)
        case branch(function: String, condition: Int, branch: Int)
        case action(function: String, index: Int)
    }
}

/// One branch of a condition, as the details list it.
struct FlowBranchSummary: Equatable {
    let title: String
    let meaning: String
    /// The calls in the branch, those in conditions nested in it included.
    let actions: Int
}

/// What a condition row stands for.
struct FlowConditionDetail: Equatable {
    /// The function the condition is written in.
    let function: String
    let condition: SwiftFlowCondition
    let branches: [FlowBranchSummary]
    /// The calls the condition makes itself, in its test (`if signedIn()`, `for x in items()`).
    let testCalls: [FunctionFlow.Action]
}

/// What a branch row stands for.
struct FlowBranchDetail: Equatable {
    let function: String
    /// The condition the branch belongs to.
    let condition: SwiftFlowCondition
    let title: String
    let meaning: String
    /// The calls in the branch, those in nested conditions included, in source order.
    let calls: [FunctionFlow.Action]
}

/// What a call row stands for, or the call a recursion row comes from.
struct FlowActionDetail: Equatable {
    /// The function the call is written in.
    let function: String
    let call: FunctionFlow.Action
}

/// The details of a row that is written in a function's flow.
enum FlowRowDetail: Equatable {
    case condition(FlowConditionDetail)
    case branch(FlowBranchDetail)
    case action(FlowActionDetail)
}

extension SwiftFlowCondition {
    /// The kind in words: `if statement`, `for-in loop`.
    var kindTitle: String {
        switch kind {
        case .if: "if statement"
        case .guard: "guard statement"
        case .switch: "switch"
        case .for: "for-in loop"
        case .while: "while loop"
        case .repeat: "repeat-while loop"
        case .do: "do-catch"
        }
    }

    /// When the branch titled `title` runs.
    func meaning(ofBranch title: String) -> String {
        switch kind {
        case .if: title == "then" ? "When the condition holds" : "Otherwise"
        case .guard: "Otherwise: the guard fails and leaves the scope"
        case .switch: title == "default" ? "When no other case matches" : "When \(text) matches \(title)"
        case .for, .while, .repeat: "Each iteration"
        case .do:
            if title == "do" { "The body that may throw" } else if title == "catch" { "When any error is thrown" } else { "When an error is thrown: \(title)" }
        }
    }

    /// Whether `scope` lies in branch `branch` of the condition at `index`, directly or through nested conditions. The
    /// walk goes up the parents with a bound, so a malformed flow cannot loop.
    fileprivate static func scope(_ scope: SwiftFlowScope?, isIn branch: SwiftFlowScope, of flow: FunctionFlow) -> Bool {
        var current = scope
        var steps = 0
        while let next = current, steps <= flow.conditions.count {
            if next == branch { return true }
            guard flow.conditions.indices.contains(next.condition) else { return false }
            current = flow.conditions[next.condition].parent
            steps += 1
        }
        return false
    }
}

/// The functions the tree reads: their titles, modules and flows, decoded once per map.
private struct FlowTreeIndex: Equatable {
    var titles: [String: String] = [:]
    /// The type or extension each function is declared in, by name.
    var owners: [String: String] = [:]
    var modules: [String: String] = [:]
    var flows: [String: FunctionFlow] = [:]
    /// Functions with a flow that no call in the project reaches, by title.
    var triggers: [String] = []
    /// Each trigger's category, from its name and parameters.
    var categories: [String: TriggerCategory] = [:]
    /// The triggers as the sidebar lists them, in ``triggers`` order.
    var listings: [TriggerListing] = []
}

private struct FlowTreeIndexRule: Rule {
    let map: Attribute<ProjectMap?>

    var value: FlowTreeIndex {
        var index = FlowTreeIndex()
        guard let map = map.value else { return index }
        var called = Set<String>()
        var inputs: [String: [String]] = [:]
        var uiEvents: [String: String] = [:]
        // Functions, and UI events (custom nodes the generator marks with a `ui` property), have flows.
        for node in map.nodes where node.kind == .function || node.properties?["ui"] != nil {
            inputs[node.id] = node.inputs
            uiEvents[node.id] = node.properties?["ui"]?.first
            index.titles[node.id] = node.name
            index.modules[node.id] = node.module ?? ProjectMap.moduleName(forPath: node.path)
            guard let lines = node.properties?[FunctionFlow.property] else { continue }
            let flow = FunctionFlow(lines: lines)
            index.flows[node.id] = flow
            for action in flow.actions { called.formUnion(action.targets) }
        }
        // A function's owner is the type or extension that contains it.
        let names = Dictionary(map.nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for edge in map.edges where edge.kind == .connection && edge.type == GraphBuiltins.contains.id && index.titles[edge.to] != nil {
            guard let owner = names[edge.from], owner.kind != .file else { continue }
            index.owners[edge.to] = owner.name.hasPrefix("extension ") ? String(owner.name.dropFirst(10)) : owner.name
        }
        // Entry points by name first (`launch`, `main`), then the rest by name.
        index.triggers = index.flows.keys.filter { !called.contains($0) }.sorted {
            let first = FlowTreeModel.entryNames.contains(index.titles[$0] ?? "") ? 0 : 1
            let second = FlowTreeModel.entryNames.contains(index.titles[$1] ?? "") ? 0 : 1
            return (first, index.titles[$0] ?? $0, $0) < (second, index.titles[$1] ?? $1, $1)
        }
        for id in index.triggers {
            let title = index.titles[id] ?? id
            let category = TriggerCategory.categorize(name: title, inputs: inputs[id] ?? [], uiEvent: uiEvents[id])
            index.categories[id] = category
            let flow = index.flows[id]
            index.listings.append(TriggerListing(id: id, title: index.owners[id].map { "\($0).\(title)" } ?? title, module: index.modules[id],
                                                 category: category, conditions: flow?.conditions.count ?? 0,
                                                 actions: flow?.actions.count ?? 0))
        }
        return index
    }
}

/// What the user opened and closed: rows open by default (the root, conditions and branches) close when listed in
/// `collapsed`, and rows closed by default (calls) open when listed in `expanded`.
private struct FlowTreeState: Equatable {
    var expanded: Set<String> = []
    var collapsed: Set<String> = []
}

private struct FlowTreeRowsRule: Rule {
    let index: Attribute<FlowTreeIndex>
    let root: Attribute<String?>
    let state: Attribute<FlowTreeState>
    let limit: Attribute<Int>

    var value: [FlowTreeRow] {
        FlowTreeBuilder(index: index.value, state: state.value, limit: limit.value).rows(from: root.value, openAll: false).rows
    }
}

/// Builds the rows with an explicit stack, so a chain of any depth builds without recursion.
private struct FlowTreeBuilder {
    /// A row still to emit and what it stands for.
    private struct Pending {
        enum Content {
            case function(String, asTrigger: Bool)
            case condition(function: String, index: Int)
            case branch(function: String, condition: Int, branch: Int)
            case action(function: String, index: Int)
            case candidate(String)
            case recursion(title: String, nodeID: String, line: Int)
        }
        let id: String
        let depth: Int
        let content: Content
    }

    let index: FlowTreeIndex
    let state: FlowTreeState
    let limit: Int

    private func title(_ id: String) -> String { index.titles[id] ?? id }

    private func isOpen(_ id: String, byDefault: Bool, openAll: Bool) -> Bool {
        if openAll { return true }
        return byDefault ? !state.collapsed.contains(id) : state.expanded.contains(id)
    }

    /// The conditions and calls written directly in `scope` of `function`, in source order.
    private func items(of function: String, in scope: SwiftFlowScope?) -> [(id: String, content: Pending.Content, line: Int, column: Int)] {
        guard let flow = index.flows[function] else { return [] }
        var items: [(id: String, content: Pending.Content, line: Int, column: Int)] = []
        for (position, condition) in flow.conditions.enumerated() where condition.parent == scope {
            items.append(("c\(position)", .condition(function: function, index: position), condition.line, condition.column))
        }
        for (position, action) in flow.actions.enumerated() where action.parent == scope {
            items.append(("a\(position)", .action(function: function, index: position), action.line, action.column))
        }
        // In a condition's test the calls come first; elsewhere conditions and calls interleave as written.
        items.sort { ($0.line, $0.column, $0.id) < ($1.line, $1.column, $1.id) }
        return items
    }

    /// The rows from `root`; with `openAll`, every row is open. Also returns the IDs of the calls it opened, which
    /// is how ``FlowTreeModel/expandAll()`` remembers them.
    func rows(from root: String?, openAll: Bool) -> (rows: [FlowTreeRow], openedCalls: [String]) {
        guard let root, index.titles[root] != nil else { return ([], []) }
        var rows: [FlowTreeRow] = []
        var openedCalls: [String] = []
        var stack = [Pending(id: "root", depth: 0, content: .function(root, asTrigger: true))]
        // The functions whose flow is open above the current row, with the depth of the row that opened each: a call
        // back into one of them is a recursion. Rows come out depth first, so the path is cut back to the row's depth.
        var path: [(depth: Int, function: String)] = []
        var open: [String: Int] = [:]
        func enter(_ function: String, at depth: Int) {
            path.append((depth, function))
            open[function, default: 0] += 1
        }
        while let pending = stack.popLast(), rows.count < limit {
            while let last = path.last, last.depth >= pending.depth {
                path.removeLast()
                open[last.function]! -= 1
                if open[last.function] == 0 { open[last.function] = nil }
            }
            var children: [Pending] = []
            let row: FlowTreeRow
            switch pending.content {
            case let .function(function, asTrigger):
                let items = items(of: function, in: nil)
                let expanded = !items.isEmpty && isOpen(pending.id, byDefault: asTrigger, openAll: openAll)
                if expanded {
                    children = items.map { Pending(id: pending.id + "/" + $0.id, depth: pending.depth + 1, content: $0.content) }
                    enter(function, at: pending.depth)
                    if !asTrigger { openedCalls.append(pending.id) }
                }
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: asTrigger ? .trigger : .candidate, title: title(function),
                                  owner: index.owners[function], nodeID: function, module: index.modules[function], line: nil,
                                  hasChildren: !items.isEmpty, isExpanded: expanded)
            case let .condition(function, position):
                let condition = index.flows[function]!.conditions[position]
                let tests = items(of: function, in: SwiftFlowScope(condition: position, branch: SwiftFlowScope.test))
                let hasChildren = !tests.isEmpty || !condition.branches.isEmpty
                let expanded = hasChildren && isOpen(pending.id, byDefault: true, openAll: openAll)
                if expanded {
                    children = tests.map { Pending(id: pending.id + "/" + $0.id, depth: pending.depth + 1, content: $0.content) }
                    children += condition.branches.indices.map {
                        Pending(id: pending.id + "/b\($0)", depth: pending.depth + 1,
                                content: .branch(function: function, condition: position, branch: $0))
                    }
                }
                let text = condition.text.isEmpty ? condition.kind.rawValue : "\(condition.kind.rawValue) \(condition.text)"
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .condition, title: text, owner: nil, nodeID: nil, module: nil,
                                  line: condition.line, hasChildren: hasChildren, isExpanded: expanded,
                                  origin: .condition(function: function, index: position))
            case let .branch(function, condition, branch):
                let items = items(of: function, in: SwiftFlowScope(condition: condition, branch: branch))
                let expanded = !items.isEmpty && isOpen(pending.id, byDefault: true, openAll: openAll)
                if expanded {
                    children = items.map { Pending(id: pending.id + "/" + $0.id, depth: pending.depth + 1, content: $0.content) }
                }
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .branch,
                                  title: index.flows[function]!.conditions[condition].branches[branch], owner: nil, nodeID: nil, module: nil,
                                  line: nil, hasChildren: !items.isEmpty, isExpanded: expanded,
                                  origin: .branch(function: function, condition: condition, branch: branch))
            case let .action(function, position):
                let action = index.flows[function]!.actions[position]
                let targets = action.targets.filter { index.titles[$0] != nil }
                if targets.count == 1, open[targets[0]] != nil {
                    row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .recursion, title: action.name, owner: index.owners[targets[0]], nodeID: targets[0],
                                      module: index.modules[targets[0]], line: action.line, hasChildren: false, isExpanded: false,
                                      origin: .action(function: function, index: position))
                    break
                }
                let opensInto: [Pending]
                if targets.count == 1 {
                    let target = targets[0]
                    opensInto = items(of: target, in: nil).map {
                        Pending(id: pending.id + "/" + $0.id, depth: pending.depth + 1, content: $0.content)
                    }
                } else {
                    opensInto = targets.map {
                        Pending(id: pending.id + "/t" + $0, depth: pending.depth + 1, content: .candidate($0))
                    }
                }
                let expanded = !opensInto.isEmpty && isOpen(pending.id, byDefault: false, openAll: openAll)
                if expanded {
                    children = opensInto
                    if targets.count == 1 { enter(targets[0], at: pending.depth) }
                    openedCalls.append(pending.id)
                }
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .action, title: action.name,
                                  owner: targets.count == 1 ? index.owners[targets[0]] : nil,
                                  nodeID: targets.count == 1 ? targets[0] : nil,
                                  module: targets.count == 1 ? index.modules[targets[0]] : nil, line: action.line,
                                  hasChildren: !opensInto.isEmpty, isExpanded: expanded, origin: .action(function: function, index: position))
            case let .candidate(function):
                if open[function] != nil {
                    row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .recursion, title: title(function), owner: index.owners[function], nodeID: function,
                                      module: index.modules[function], line: nil, hasChildren: false, isExpanded: false)
                    break
                }
                let items = items(of: function, in: nil)
                let expanded = !items.isEmpty && isOpen(pending.id, byDefault: false, openAll: openAll)
                if expanded {
                    children = items.map {
                        Pending(id: pending.id + "/" + $0.id, depth: pending.depth + 1, content: $0.content)
                    }
                    enter(function, at: pending.depth)
                    openedCalls.append(pending.id)
                }
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .candidate, title: title(function), owner: index.owners[function], nodeID: function,
                                  module: index.modules[function], line: nil, hasChildren: !items.isEmpty, isExpanded: expanded)
            case let .recursion(title, nodeID, line):
                row = FlowTreeRow(id: pending.id, depth: pending.depth, kind: .recursion, title: title, owner: index.owners[nodeID], nodeID: nodeID,
                                  module: index.modules[nodeID], line: line, hasChildren: false, isExpanded: false)
            }
            rows.append(row)
            stack.append(contentsOf: children.reversed())
        }
        return (rows, openedCalls)
    }
}

/// The Tree view's model. The map's flows, the root, what is open and the rows are attributes of an
/// AtomicGraph graph: opening a row rebuilds the rows while the decoded flows stay cached.
@MainActor
final class FlowTreeModel {
    /// Names of the functions an app starts from, listed first among the triggers.
    nonisolated static let entryNames: Set<String> = ["main", "launch", "run", "start", "applicationDidFinishLaunching",
                                                      "application", "scene", "body"]

    let graph: Graph
    private let subgraph: Subgraph
    private let mapInput: Attribute<ProjectMap?>
    private let rootInput: Attribute<String?>
    private let stateInput: Attribute<FlowTreeState>
    private let limitInput: Attribute<Int>
    private let indexAttribute: Attribute<FlowTreeIndex>
    private let rowsAttribute: Attribute<[FlowTreeRow]>

    init() {
        let graph = Graph()
        let subgraph = Subgraph(graph: graph)
        self.graph = graph
        self.subgraph = subgraph
        let attributes = subgraph.apply {
            let map = Attribute(value: Optional<ProjectMap>.none)
            let root = Attribute(value: Optional<String>.none)
            let state = Attribute(value: FlowTreeState())
            let limit = Attribute(value: 5_000)
            let index = Attribute(FlowTreeIndexRule(map: map))
            let rows = Attribute(FlowTreeRowsRule(index: index, root: root, state: state, limit: limit))
            return (map, root, state, limit, index, rows)
        }
        (mapInput, rootInput, stateInput, limitInput, indexAttribute, rowsAttribute) = attributes
    }

    var map: ProjectMap? { mapInput.value }

    func setMap(_ map: ProjectMap?) {
        mapInput.value = map
        stateInput.value = FlowTreeState()
        if let root = rootInput.value, indexAttribute.value.titles[root] == nil { rootInput.value = nil }
    }

    /// The function the tree starts from; a new root starts with its calls closed.
    var rootID: String? {
        get { rootInput.value }
        set {
            guard newValue != rootInput.value else { return }
            rootInput.value = newValue
            stateInput.value = FlowTreeState()
        }
    }

    /// The most rows the tree builds, so opening everything in a large map stays bounded.
    var rowLimit: Int {
        get { limitInput.value }
        set { if newValue != limitInput.value { limitInput.value = max(1, newValue) } }
    }

    var rows: [FlowTreeRow] { rowsAttribute.value }

    /// Functions with a flow that no call in the project reaches: the app's entry points and event handlers.
    var triggers: [String] { indexAttribute.value.triggers }

    func title(of id: String) -> String? { indexAttribute.value.titles[id] }
    /// `Owner.name`, or the name alone for a function outside any type.
    func qualifiedTitle(of id: String) -> String {
        let title = indexAttribute.value.titles[id] ?? id
        return indexAttribute.value.owners[id].map { "\($0).\(title)" } ?? title
    }
    func module(of id: String) -> String? { indexAttribute.value.modules[id] }
    func hasFlow(_ id: String) -> Bool { indexAttribute.value.flows[id] != nil }

    /// The trigger's category; `nil` for a function that is no trigger.
    func category(of id: String) -> TriggerCategory? { indexAttribute.value.categories[id] }

    /// The triggers with their titles, modules, categories and flow counts, in ``triggers`` order.
    var triggerListings: [TriggerListing] { indexAttribute.value.listings }

    /// The function, condition, branch or call a row is written in, for a condition, branch, call or recursion row;
    /// `nil` for the root, a candidate, or a row not shown.
    func detail(of rowID: String) -> FlowRowDetail? {
        guard let origin = rows.first(where: { $0.id == rowID })?.origin else { return nil }
        let flows = indexAttribute.value.flows
        switch origin {
        case let .condition(function, position):
            guard let flow = flows[function], flow.conditions.indices.contains(position) else { return nil }
            let condition = flow.conditions[position]
            let branches = condition.branches.enumerated().map { branch, title in
                let scope = SwiftFlowScope(condition: position, branch: branch)
                return FlowBranchSummary(title: title, meaning: condition.meaning(ofBranch: title),
                                         actions: flow.actions.filter { SwiftFlowCondition.scope($0.parent, isIn: scope, of: flow) }.count)
            }
            let test = SwiftFlowScope(condition: position, branch: SwiftFlowScope.test)
            return .condition(FlowConditionDetail(function: function, condition: condition, branches: branches,
                                                  testCalls: Self.sorted(flow.actions.filter { $0.parent == test })))
        case let .branch(function, position, branch):
            guard let flow = flows[function], flow.conditions.indices.contains(position),
                  flow.conditions[position].branches.indices.contains(branch) else { return nil }
            let condition = flow.conditions[position]
            let scope = SwiftFlowScope(condition: position, branch: branch)
            let title = condition.branches[branch]
            return .branch(FlowBranchDetail(function: function, condition: condition, title: title,
                                            meaning: condition.meaning(ofBranch: title),
                                            calls: Self.sorted(flow.actions.filter { SwiftFlowCondition.scope($0.parent, isIn: scope, of: flow) })))
        case let .action(function, position):
            guard let flow = flows[function], flow.actions.indices.contains(position) else { return nil }
            return .action(FlowActionDetail(function: function, call: flow.actions[position]))
        }
    }

    private static func sorted(_ calls: [FunctionFlow.Action]) -> [FunctionFlow.Action] {
        calls.sorted { ($0.line, $0.column) < ($1.line, $1.column) }
    }

    /// The functions in the project that calls from `id` lead to, directly or not, and their modules, sorted. A call
    /// that stays ambiguous leads to each of its targets. The walk is breadth first, with a queue.
    func reach(of id: String) -> (functions: Int, modules: [String]) {
        let index = indexAttribute.value
        var seen: Set<String> = [id]
        var queue = [id]
        var cursor = 0
        while cursor < queue.count {
            let function = queue[cursor]
            cursor += 1
            for action in index.flows[function]?.actions ?? [] {
                for target in action.targets where index.titles[target] != nil && seen.insert(target).inserted {
                    queue.append(target)
                }
            }
        }
        let reached = queue.dropFirst()
        return (reached.count, Set(reached.compactMap { index.modules[$0] }).sorted())
    }

    /// How many conditions and calls the function's own body has.
    func flowCounts(of id: String) -> (conditions: Int, actions: Int) {
        let flow = indexAttribute.value.flows[id]
        return (flow?.conditions.count ?? 0, flow?.actions.count ?? 0)
    }

    /// Opens a closed row or closes an open one.
    func toggle(_ rowID: String) {
        guard let row = rows.first(where: { $0.id == rowID }), row.hasChildren else { return }
        var state = stateInput.value
        let opensByDefault = row.kind == .trigger || row.kind == .condition || row.kind == .branch
        if opensByDefault {
            if row.isExpanded { state.collapsed.insert(rowID) } else { state.collapsed.remove(rowID) }
        } else {
            if row.isExpanded { state.expanded.remove(rowID) } else { state.expanded.insert(rowID) }
        }
        stateInput.value = state
    }

    /// Opens every row, as far as ``rowLimit`` allows.
    func expandAll() {
        let builder = FlowTreeBuilder(index: indexAttribute.value, state: FlowTreeState(), limit: limitInput.value)
        stateInput.value = FlowTreeState(expanded: Set(builder.rows(from: rootInput.value, openAll: true).openedCalls))
    }

    /// Closes every call, back to the root's own conditions and branches.
    func collapseAll() {
        stateInput.value = FlowTreeState()
    }
}
