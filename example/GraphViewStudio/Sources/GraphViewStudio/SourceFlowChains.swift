import Foundation

/// Projects a trigger's stored Swift flow into read-only rows. Only a uniquely resolved call with an edge in the map
/// can expand into another body. Each body expands once per trigger; every call site still gets its own row.
final class SourceFlowChains {
    private enum Element {
        case condition(Int)
        case call(Int)
        case branch(condition: Int, index: Int)
    }

    private struct Body {
        let flow: FunctionFlow
        var elements: [SwiftFlowScope?: [Element]] = [:]

        init(_ flow: FunctionFlow) {
            self.flow = flow
            let durationConstructors = Set(flow.actions.compactMap { action in
                action.targets.isEmpty ? action.source?.delay?.constructor : nil
            })
            for (index, condition) in flow.conditions.enumerated() {
                elements[condition.parent, default: []].append(.condition(index))
            }
            for (index, action) in flow.actions.enumerated() {
                let position = FunctionFlow.Position(line: action.line, column: action.column)
                if !durationConstructors.contains(position) {
                    elements[action.parent, default: []].append(.call(index))
                }
            }
            for scope in elements.keys {
                elements[scope]?.sort { Self.order(of: $0, in: flow) < Self.order(of: $1, in: flow) }
            }
        }

        private static func order(of element: Element, in flow: FunctionFlow) -> (Int, Int, Int, Int) {
            switch element {
            case .condition(let index):
                let condition = flow.conditions[index]
                return (condition.line, condition.column, 0, index)
            case .call(let index):
                let call = flow.actions[index]
                let position = call.source?.evaluation
                return (position?.line ?? call.line, position?.column ?? call.column, 1, index)
            case .branch:
                preconditionFailure("Branches are scheduled by their condition.")
            }
        }
    }

    private struct Pending {
        let function: String
        let depth: Int
        let element: Element
    }

    private let calls: [String: Set<String>]
    private let nodeName: (String) -> String?
    private let readFlow: (String) -> FunctionFlow?
    private var bodies: [String: Body] = [:]
    private var missingBodies: Set<String> = []

    init(calls: [String: Set<String>] = [:], nodeName: @escaping (String) -> String? = { _ in nil },
         readFlow: @escaping (String) -> FunctionFlow?) {
        self.calls = calls
        self.nodeName = nodeName
        self.readFlow = readFlow
    }

    private func body(of function: String) -> Body? {
        if let body = bodies[function] { return body }
        guard !missingBodies.contains(function), let flow = readFlow(function), !flow.isEmpty else {
            missingBodies.insert(function)
            return nil
        }
        let body = Body(flow)
        bodies[function] = body
        return body
    }

    func steps(for event: String) -> [UserFlow.Step] {
        var steps: [UserFlow.Step] = []
        var stack: [Pending] = []
        var expanded: Set<String> = [event]
        let eventPrefix = "source:\(event.utf8.count):\(event):"

        func push(_ scope: SwiftFlowScope?, in body: Body, function: String, depth: Int) {
            for element in (body.elements[scope] ?? []).reversed() {
                stack.append(Pending(function: function, depth: depth, element: element))
            }
        }

        if let body = body(of: event) { push(nil, in: body, function: event, depth: 0) }
        while let pending = stack.popLast() {
            guard let body = body(of: pending.function) else { continue }
            let prefix = eventPrefix + "\(pending.function.utf8.count):\(pending.function):"

            func append(_ suffix: String, _ kind: UserFlow.Step.SourceKind, _ title: String) {
                steps.append(UserFlow.Step(id: prefix + suffix, event: event, depth: pending.depth, kind: .source(kind, title)))
            }

            switch pending.element {
            case .call(let index):
                let action = body.flow.actions[index]
                if action.targets.isEmpty, let delay = action.source?.delay {
                    let title = delay.seconds.map { "Wait " + UserFlow.seconds($0) } ?? "Wait · " + delay.expression
                    append("call:\(index)", .delay, title)
                } else {
                    let constructor = action.name == "init" && action.targets.count == 1 ? nodeName(action.targets[0]) : nil
                    append("call:\(index)", .action, action.source?.callee ?? constructor ?? action.name)
                }
                if action.targets.count == 1, let target = action.targets.first,
                   calls[pending.function]?.contains(target) == true, expanded.insert(target).inserted,
                   let targetBody = self.body(of: target) {
                    push(nil, in: targetBody, function: target, depth: pending.depth + 1)
                }
            case .condition(let index):
                let condition = body.flow.conditions[index]
                let keyword = condition.kind.rawValue.capitalized
                append("condition:\(index)", .condition, condition.text.isEmpty ? keyword : keyword + " " + condition.text)
                var branches = Array(condition.branches.indices)
                let test = SwiftFlowScope(condition: index, branch: SwiftFlowScope.test)
                if body.elements[test] != nil {
                    branches.insert(test.branch, at: condition.kind == .repeat ? branches.endIndex : branches.startIndex)
                }
                for branch in branches.reversed() {
                    if condition.kind == .if, branch == 0 {
                        push(SwiftFlowScope(condition: index, branch: branch), in: body, function: pending.function, depth: pending.depth + 1)
                    } else {
                        let depth = pending.depth + (branch == SwiftFlowScope.test ? 1 : 0)
                        stack.append(Pending(function: pending.function, depth: depth, element: .branch(condition: index, index: branch)))
                    }
                }
            case .branch(let condition, let index):
                let label = index == SwiftFlowScope.test ? "Test" : body.flow.conditions[condition].branches[index]
                let title = label.prefix(1).uppercased() + label.dropFirst()
                append("condition:\(condition):branch:\(index)", .branch, title)
                push(SwiftFlowScope(condition: condition, branch: index), in: body, function: pending.function, depth: pending.depth + 1)
            }
        }
        return steps
    }
}
