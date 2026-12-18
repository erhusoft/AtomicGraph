import Foundation

enum FlowScalar: Equatable, Sendable, CustomStringConvertible, Decodable {
    case boolean(Bool), number(Double), string(String), null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .boolean(value) }
        else if let value = try? container.decode(Double.self), value.isFinite { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    var description: String {
        switch self {
        case .boolean(let value): String(value)
        case .number(let value): String(value)
        case .string(let value): String(reflecting: value)
        case .null: "null"
        }
    }
}

enum FlowValue: Equatable, Sendable, CustomStringConvertible {
    case boolean(Bool), number(Double), string(String), null, array([FlowScalar])

    init(_ value: FlowScalar) {
        switch value {
        case .boolean(let value): self = .boolean(value)
        case .number(let value): self = .number(value)
        case .string(let value): self = .string(value)
        case .null: self = .null
        }
    }

    var description: String {
        switch self {
        case .boolean(let value): FlowScalar.boolean(value).description
        case .number(let value): FlowScalar.number(value).description
        case .string(let value): FlowScalar.string(value).description
        case .null: "null"
        case .array(let values): "[" + values.map(\.description).joined(separator: ", ") + "]"
        }
    }
}

struct FlowExpressionError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A bounded expression language for the simulator. Parsing and evaluation both use explicit stacks.
enum FlowExpression {
    private static let maximumBytes = 8_192

    static func isIdentifier(_ value: String) -> Bool {
        guard let first = value.first, isIdentifierHead(first) else { return false }
        return value.dropFirst().allSatisfy { isIdentifierHead($0) || $0.isNumber }
    }

    private static func isIdentifierHead(_ value: Character) -> Bool { value.isLetter || value == "_" }

    private enum Token {
        case value(FlowValue), variable(String), operation(String), open, close
    }

    private struct Scanner {
        let characters: [Character]
        var index = 0
        var current: Character? { index < characters.count ? characters[index] : nil }

        mutating func quotedEnd() throws {
            index += 1
            while let character = current {
                index += 1
                if character == "\"" { return }
                if character == "\\" { index += 1 }
            }
            throw FlowExpressionError("Unterminated string.")
        }

        mutating func next() throws -> Token? {
            while current?.isWhitespace == true { index += 1 }
            guard let character = current else { return nil }
            let start = index
            switch character {
            case "(":
                index += 1
                return .open
            case ")":
                index += 1
                return .close
            case "\"":
                try quotedEnd()
                let data = Data(String(characters[start..<index]).utf8)
                guard let value = try? JSONDecoder().decode(String.self, from: data) else {
                    throw FlowExpressionError("Invalid string escape.")
                }
                return .value(.string(value))
            case "[":
                index += 1
                while let next = current, next != "]" {
                    if next == "[" { throw FlowExpressionError("Lists contain only scalar values.") }
                    if next == "\"" { try quotedEnd() } else { index += 1 }
                }
                guard current == "]" else { throw FlowExpressionError("Missing closing bracket.") }
                index += 1
                let data = Data(String(characters[start..<index]).utf8)
                guard let values = try? JSONDecoder().decode([FlowScalar].self, from: data) else {
                    throw FlowExpressionError("Use a JSON list of numbers, strings, booleans, or null.")
                }
                return .value(.array(values))
            default:
                break
            }
            if FlowExpression.isIdentifierHead(character) {
                index += 1
                while let next = current, FlowExpression.isIdentifierHead(next) || next.isNumber { index += 1 }
                let name = String(characters[start..<index])
                switch name {
                case "true": return .value(.boolean(true))
                case "false": return .value(.boolean(false))
                case "null": return .value(.null)
                default: return .variable(name)
                }
            }
            if character.isNumber || character == "." {
                while let next = current, next.isNumber || next == "." { index += 1 }
                if current == "e" || current == "E" {
                    index += 1
                    if current == "+" || current == "-" { index += 1 }
                    while current?.isNumber == true { index += 1 }
                }
                guard let value = Double(String(characters[start..<index])), value.isFinite else {
                    throw FlowExpressionError("Invalid number.")
                }
                return .value(.number(value))
            }
            index += 1
            if let next = current {
                let pair = String([character, next])
                if ["==", "!=", "<=", ">=", "&&", "||"].contains(pair) {
                    index += 1
                    return .operation(pair)
                }
            }
            guard "+-*/%!<>".contains(character) else {
                throw FlowExpressionError("Unexpected character “\(character)”.")
            }
            return .operation(String(character))
        }
    }

    private enum Node {
        case value(FlowValue), variable(String), unary(String, Int), binary(String, Int, Int)
    }

    private static let precedence = ["(": 0, "||": 1, "&&": 2, "==": 3, "!=": 3,
                                     "<": 4, "<=": 4, ">": 4, ">=": 4, "+": 5, "-": 5,
                                     "*": 6, "/": 6, "%": 6, "negate": 7, "!": 7]

    private static func compile(_ source: String) throws -> (nodes: [Node], root: Int) {
        guard source.utf8.count <= maximumBytes else { throw FlowExpressionError("Expression exceeds 8,192 bytes.") }
        var scanner = Scanner(characters: Array(source))
        var nodes: [Node] = []
        var operands: [Int] = []
        var operators: [String] = []
        var needsOperand = true

        func append(_ node: Node) {
            operands.append(nodes.count)
            nodes.append(node)
        }

        func reduce(_ operation: String) throws {
            guard operation != "(", let right = operands.popLast() else {
                throw FlowExpressionError("Unbalanced parentheses.")
            }
            if operation == "negate" || operation == "!" {
                append(.unary(operation, right))
            } else {
                guard let left = operands.popLast() else { throw FlowExpressionError("Expected another operand.") }
                append(.binary(operation, left, right))
            }
        }

        while let token = try scanner.next() {
            switch (token, needsOperand) {
            case (.value(let value), true):
                append(.value(value))
                needsOperand = false
            case (.variable(let name), true):
                append(.variable(name))
                needsOperand = false
            case (.open, true):
                operators.append("(")
            case (.close, false):
                while let top = operators.last, top != "(" {
                    operators.removeLast()
                    try reduce(top)
                }
                guard operators.popLast() == "(" else { throw FlowExpressionError("Unexpected closing parenthesis.") }
            case (.operation(let operation), true) where operation == "-" || operation == "!":
                operators.append(operation == "-" ? "negate" : "!")
            case (.operation(let operation), false) where operation != "!":
                while let top = operators.last, precedence[top, default: 0] >= precedence[operation, default: 0] {
                    operators.removeLast()
                    try reduce(top)
                }
                operators.append(operation)
                needsOperand = true
            default:
                throw FlowExpressionError(needsOperand ? "Expected an operand." : "Expected an operator.")
            }
        }
        guard !needsOperand else { throw FlowExpressionError("Expected an operand.") }
        while let operation = operators.popLast() { try reduce(operation) }
        guard operands.count == 1, let root = operands.first else { throw FlowExpressionError("Invalid expression.") }
        return (nodes, root)
    }

    static func evaluate(_ source: String, variables: [String: FlowValue] = [:]) throws -> FlowValue {
        let (nodes, root) = try compile(source)
        enum Work {
            case visit(Int), unary(String), left(String, Int), binary(String, FlowValue)
        }
        var jobs: [Work] = [.visit(root)]
        var values: [FlowValue] = []
        while let work = jobs.popLast() {
            switch work {
            case .visit(let id):
                switch nodes[id] {
                case .value(let value): values.append(value)
                case .variable(let name):
                    guard let value = variables[name] else { throw FlowExpressionError("Unknown variable “\(name)”.") }
                    values.append(value)
                case .unary(let operation, let child):
                    jobs.append(.unary(operation))
                    jobs.append(.visit(child))
                case .binary(let operation, let left, let right):
                    jobs.append(.left(operation, right))
                    jobs.append(.visit(left))
                }
            case .unary(let operation):
                switch (operation, values.removeLast()) {
                case ("negate", .number(let number)): values.append(.number(-number))
                case ("!", .boolean(let flag)): values.append(.boolean(!flag))
                default: throw FlowExpressionError("Invalid operand for \(operation).")
                }
            case .left(let operation, let right):
                let left = values.removeLast()
                switch (operation, left) {
                case ("&&", .boolean(false)), ("||", .boolean(true)):
                    values.append(left)
                default:
                    jobs.append(.binary(operation, left))
                    jobs.append(.visit(right))
                }
            case .binary(let operation, let left):
                let right = values.removeLast()
                values.append(try binary(operation, left, right))
            }
        }
        return values.removeLast()
    }

    private static func binary(_ operation: String, _ left: FlowValue, _ right: FlowValue) throws -> FlowValue {
        switch (operation, left, right) {
        case ("==", _, _): return .boolean(left == right)
        case ("!=", _, _): return .boolean(left != right)
        case ("&&", .boolean(let lhs), .boolean(let rhs)): return .boolean(lhs && rhs)
        case ("||", .boolean(let lhs), .boolean(let rhs)): return .boolean(lhs || rhs)
        case ("+", .string(let lhs), .string(let rhs)):
            guard lhs.utf8.count + rhs.utf8.count <= maximumBytes else { throw FlowExpressionError("Text result exceeds 8,192 bytes.") }
            return .string(lhs + rhs)
        case ("<", .string(let lhs), .string(let rhs)): return .boolean(lhs < rhs)
        case ("<=", .string(let lhs), .string(let rhs)): return .boolean(lhs <= rhs)
        case (">", .string(let lhs), .string(let rhs)): return .boolean(lhs > rhs)
        case (">=", .string(let lhs), .string(let rhs)): return .boolean(lhs >= rhs)
        case (_, .number(let lhs), .number(let rhs)):
            let result: Double
            switch operation {
            case "+": result = lhs + rhs
            case "-": result = lhs - rhs
            case "*": result = lhs * rhs
            case "/" where rhs == 0, "%" where rhs == 0: throw FlowExpressionError("Division by zero.")
            case "/": result = lhs / rhs
            case "%": result = lhs.truncatingRemainder(dividingBy: rhs)
            case "<": return .boolean(lhs < rhs)
            case "<=": return .boolean(lhs <= rhs)
            case ">": return .boolean(lhs > rhs)
            case ">=": return .boolean(lhs >= rhs)
            default: throw FlowExpressionError("Invalid operator \(operation) for numbers.")
            }
            guard result.isFinite else { throw FlowExpressionError("Numeric result is out of range.") }
            return .number(result)
        default:
            throw FlowExpressionError("Incompatible operands for \(operation).")
        }
    }
}
