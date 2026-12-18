import Foundation

/// Where in a function's body something is written: a branch of one of its conditions, or the condition's test.
struct SwiftFlowScope: Equatable, Hashable, Sendable {
    /// The branch index that stands for the condition's test (`if a()`, `for x in b()`), evaluated before any branch.
    static let test = -1

    /// The condition's index in the function's ``SwiftDeclaration/conditions``.
    var condition: Int
    /// The branch's index in the condition's ``SwiftFlowCondition/branches``, or ``test``.
    var branch: Int
}

/// A condition or loop written in a function body, with the branches it chooses between.
struct SwiftFlowCondition: Equatable, Sendable {
    enum Kind: String, Sendable {
        case `if`, `guard`, `switch`, `for`, `while`, `repeat`, `do`
    }

    var kind: Kind
    /// The condition as written, with whitespace folded: `action == "done"`, `let task = find(id)`, `item in items()`.
    var text: String
    var line: Int
    var column: Int
    /// The branch the condition is written in; `nil` at the top of the body.
    var parent: SwiftFlowScope?
    /// `then`/`else`, `else` alone for a guard, one per `case`, `each` for a loop, `do`/`catch` clauses.
    var branches: [String]
}

/// A function's flow: its conditions and its calls, each in the branch it is written in. It is the trigger →
/// condition → action structure the Tree view draws.
///
/// The flow is flat, with parent indices instead of nesting, so reading it needs no recursion. It is stored in the
/// function node's ``ProjectMap/Node/properties`` under ``property``, one line per condition and call, which both map
/// formats keep as they are.
struct FunctionFlow: Equatable, Sendable {
    struct Position: Equatable, Hashable, Sendable {
        let line: Int
        let column: Int

        var stored: String { "\(line):\(column)" }
    }

    struct SourceCall: Equatable, Sendable {
        struct Delay: Equatable, Sendable {
            let expression: String
            let seconds: Double?
            /// The duration constructor, if written as a call, is part of the wait.
            let constructor: Position?
        }

        let callee: String
        /// The call follows the evaluation of its receiver and arguments.
        let evaluation: Position
        var delay: Delay?
    }

    struct Action: Equatable, Sendable {
        var name: String
        var line: Int
        var column: Int
        var parent: SwiftFlowScope?
        /// The node IDs the call may reach: one when it is resolved, several when it stays ambiguous, none when it
        /// calls something outside the project.
        var targets: [String]
        var source: SourceCall? = nil
    }

    static let property = "flow"

    var conditions: [SwiftFlowCondition]
    var actions: [Action]

    var isEmpty: Bool { conditions.isEmpty && actions.isEmpty }

    init(conditions: [SwiftFlowCondition], actions: [Action]) {
        self.conditions = conditions.map {
            var condition = $0
            condition.text = Self.folded(condition.text)
            return condition
        }
        self.actions = actions
    }

    // Stored lines, fields separated by tabs (no field holds one):
    //   ?  kind  line:column  parent  branches (separated by U+001F)  text
    //   !  name  line:column  parent  targets (separated by U+001F)  [callee  evaluation  [delay  seconds  constructor]]
    // A parent is `-` for the body, `<condition>.<branch>` otherwise, `<condition>.t` for a test.
    private static let listSeparator: Character = "\u{1F}"

    var lines: [String] {
        let separator = String(Self.listSeparator)
        var lines: [String] = []
        lines.reserveCapacity(conditions.count + actions.count)
        for condition in conditions {
            lines.append(["?", condition.kind.rawValue, "\(condition.line):\(condition.column)", Self.encode(condition.parent),
                          condition.branches.map(Self.folded).joined(separator: separator), condition.text].joined(separator: "\t"))
        }
        for action in actions {
            var fields = ["!", action.name, "\(action.line):\(action.column)", Self.encode(action.parent),
                          action.targets.joined(separator: separator)]
            if let source = action.source {
                fields += [source.callee, source.evaluation.stored]
                if let delay = source.delay {
                    fields += [delay.expression, delay.seconds.map { String($0) } ?? "", delay.constructor?.stored ?? ""]
                }
            }
            lines.append(fields.joined(separator: "\t"))
        }
        return lines
    }

    /// Reads stored lines; a line it does not understand is skipped.
    init(lines: [String]) {
        var conditions: [SwiftFlowCondition] = []
        var actions: [Action] = []
        for line in lines {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, let position = Self.position(fields[2]) else { continue }
            let parent = Self.decode(fields[3])
            let list = fields[4].isEmpty ? [] : fields[4].split(separator: Self.listSeparator, omittingEmptySubsequences: false).map(String.init)
            if fields[0] == "?", fields.count >= 6, let kind = SwiftFlowCondition.Kind(rawValue: fields[1]) {
                conditions.append(SwiftFlowCondition(kind: kind, text: fields[5], line: position.line, column: position.column,
                                                     parent: parent, branches: list))
            } else if fields[0] == "!" {
                var action = Action(name: fields[1], line: position.line, column: position.column, parent: parent, targets: list)
                if fields.count >= 7, let evaluation = Self.position(fields[6]) {
                    var source = SourceCall(callee: fields[5], evaluation: evaluation)
                    if fields.count >= 10, !fields[7].isEmpty {
                        let seconds = Double(fields[8]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                        source.delay = SourceCall.Delay(expression: fields[7], seconds: seconds, constructor: Self.position(fields[9]))
                    }
                    action.source = source
                }
                actions.append(action)
            }
        }
        self.init(conditions: conditions, actions: actions)
    }

    /// Collapses runs of whitespace (newlines and tabs included) into single spaces, so text fits on one line.
    static func folded(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == Self.listSeparator }).joined(separator: " ")
    }

    private static func encode(_ scope: SwiftFlowScope?) -> String {
        guard let scope else { return "-" }
        return "\(scope.condition)." + (scope.branch == SwiftFlowScope.test ? "t" : "\(scope.branch)")
    }

    private static func decode(_ text: String) -> SwiftFlowScope? {
        let parts = text.split(separator: ".")
        guard parts.count == 2, let condition = Int(parts[0]) else { return nil }
        if parts[1] == "t" { return SwiftFlowScope(condition: condition, branch: SwiftFlowScope.test) }
        return Int(parts[1]).map { SwiftFlowScope(condition: condition, branch: $0) }
    }

    private static func position(_ text: String) -> Position? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let line = Int(parts[0]), let column = Int(parts[1]) else { return nil }
        return Position(line: line, column: column)
    }
}
