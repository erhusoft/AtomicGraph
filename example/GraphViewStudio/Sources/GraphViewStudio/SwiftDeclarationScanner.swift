import Foundation
import SwiftParser
import SwiftSyntax

/// One parameter of a function, initializer or subscript, as far as call matching needs it.
struct SwiftParameter: Equatable, Sendable {
    /// The argument label, `_` when there is none.
    var label: String
    var type: String
    var hasDefault: Bool
    var isVariadic: Bool

    /// Whether a trailing closure can be passed for it.
    var takesClosure: Bool { type.contains("->") }
}

/// One call written in a function body.
struct SwiftCall: Equatable, Sendable {
    enum Base: Equatable, Sendable {
        /// `f()`.
        case none
        /// `self.f()`.
        case selfValue
        /// `super.f()`.
        case superValue
        /// `Type.f()`, `Type(…)`, `Self.init(…)`.
        case type(String)
        /// `value.f()`, `self.a.b.f()`, `value?.f()`: a chain of names whose types may be known.
        case path([String])
        /// A value whose type the code spells out: a literal (`"a".f()` is a `String`, `[1].f()` an `Array`).
        case value(String)
        /// The result of another call: `make().f()`, `Type(…).f()`, `a.b().f()`.
        indirect case call(SwiftCall)
        /// `.f()`, `values[0].f()`, `(x as T).f()` and anything else whose receiver's type is unknown here.
        case expression
    }

    /// The called name; `init` for `Type(…)` and `.init(…)`.
    var name: String
    var base: Base
    /// One per argument: its label, `_` when unlabeled, `*` for the first trailing closure (which drops its label);
    /// further trailing closures keep theirs.
    var labels: [String]
    var line: Int
    var column: Int
    /// The branch of the caller's conditions the call is written in; `nil` at the top of the body.
    var scope: SwiftFlowScope? = nil
    var source: FunctionFlow.SourceCall? = nil
}

/// Where a local without a written type gets its value: a value (``SwiftCall/Base``) or, for a `for` loop's variable,
/// an element of one.
struct SwiftValueOrigin: Equatable, Sendable {
    var value: SwiftCall.Base
    /// The local is an element of `value` (`for x in value`).
    var isElement = false
}

/// One clause of an `#if` block: declarations in different clauses of the same block are alternatives, of which the
/// compiler builds one.
struct SwiftConditionalBranch: Equatable, Hashable, Sendable {
    /// The block, as `<path>:<offset of #if>`.
    let block: String
    /// The clause's index in the block (`#if` is 0, each `#elseif` and `#else` one more).
    let clause: Int
}

/// One declaration found in a Swift file.
struct SwiftDeclaration: Equatable, Sendable {
    enum Kind: String, Sendable {
        case `struct`, `class`, `enum`, `protocol`, actor, `typealias`, `associatedtype`, `extension`
        case function, initializer, `deinit`, `subscript`, property, `case`
        /// A UI event's closure: a `Button`'s action, `onTapGesture`, `onAppear`, `task`… It makes calls like a function.
        case event
    }

    var kind: Kind
    /// The name with argument labels for functions (`moved(by:)`), the extended type for an extension.
    var name: String
    /// The name without labels (`moved`).
    var baseName: String
    /// The qualified name of the enclosing type, extension or (for a local declaration) function.
    var container: String?
    /// The file, as passed to the scanner.
    var path: String = ""
    var line: Int
    var column: Int
    var isStatic = false
    /// Declared inside a function, initializer, accessor or closure body.
    var isLocal = false
    /// Inside a `#if` clause, which the compiler may not have compiled.
    var isConditional = false
    /// Declared in an extension of its container rather than in the container's own body.
    var isInExtension = false
    /// The index, in the same scan, of the type, extension or function this declaration is written in.
    var parent: Int?
    var inherited: [String] = []
    var documentation: String?
    var inputs: [String] = []
    var output: String?
    /// Names called in the body (functions, initializers, deinitializers and subscripts only).
    var calls: [String] = []
    /// The calls in the body, with their receivers and labels.
    var callSites: [SwiftCall] = []
    /// The conditions and loops in the body (functions, initializers, deinitializers and subscripts only), in the
    /// order they are written; each call site's ``SwiftCall/scope`` points into them.
    var conditions: [SwiftFlowCondition] = []
    var parameters: [SwiftParameter] = []
    /// A property's type, as written or as the type it is initialized with (`= Graph()`).
    var valueType: String?
    /// For functions, initializers and subscripts: the types of parameters and local variables, by name.
    var localTypes: [String: String] = [:]
    /// For functions, initializers and subscripts: where each local whose type is not written gets its value
    /// (`let x = make()`, `guard let y = x.find()`, `for z in x.items`).
    var localOrigins: [String: SwiftValueOrigin] = [:]
    /// Generic parameters, with the first constraint written for each (`<R: Rule>`, `where R: Rule`), `""` for none.
    var genericParameters: [String: String] = [:]
    /// The innermost `#if` clause the declaration is written in.
    var conditionalBranch: SwiftConditionalBranch?
    /// What the user or the view does to run it: `Button`, a modifier such as `onTapGesture` or `onAppear` for an
    /// ``Kind/event``, `IBAction` for a method marked `@IBAction`; `nil` for anything else.
    var uiEvent: String?

    /// The ``uiEvent`` kinds that show another screen: what they build is where they lead.
    static let navigationEvents: Set<String> = ["NavigationLink", "sheet", "fullScreenCover", "popover", "navigationDestination"]

    var qualifiedName: String { container.map { "\($0).\(name)" } ?? name }

    /// `[local ][static ]<kind> <qualified name>[ : <inherited>]`, as the fixtures write it.
    var inventoryLine: String {
        "L\(line) " + (isLocal ? "local " : "") + (isStatic ? "static " : "") + "\(kind.rawValue) \(qualifiedName)"
            + (inherited.isEmpty ? "" : " : " + inherited.joined(separator: ", "))
    }
}

/// Lists the declarations of a Swift file with swift-syntax: types, extensions, functions, initializers,
/// deinitializers, subscripts, properties, enum cases, type aliases and associated types.
///
/// What it does not report: local variables and constants (in function, accessor and closure bodies), closures,
/// and members of local types. Local functions and local types are reported, marked local. Every `#if` branch is
/// scanned, so a declaration repeated across branches appears once per branch.
enum SwiftDeclarationScanner {
    static func scan(source: String, path: String) throws -> [SwiftDeclaration] {
        let tree = Parser.parse(source: source)
        guard !tree.hasError else { throw GraphModelError.invalid("Syntax errors in \(path).") }
        return scan(tree: tree, path: path)
    }

    static func scan(tree: SourceFileSyntax, path: String) -> [SwiftDeclaration] {
        let visitor = DeclarationVisitor(path: path, tree: tree)
        visitor.walk(tree)
        return visitor.declarations
    }
}

private final class DeclarationVisitor: SyntaxVisitor {
    private enum ScopeKind { case type, function, body }

    private struct Scope {
        let kind: ScopeKind
        var isExtension = false
        /// The qualified name declarations inside take as their container; `nil` for closures and accessors.
        let name: String?
        /// The declaration that records the calls made inside, for functions.
        let declaration: Int?
        /// The declaration that encloses what is written inside: a type, an extension or a function.
        var owner: Int?
    }

    private let converter: SourceLocationConverter
    private let path: String
    private var conditionalDepth = 0
    /// The `#if` clauses being visited, innermost last.
    private var branches: [SwiftConditionalBranch] = []
    private(set) var declarations: [SwiftDeclaration] = []
    private var scopes: [Scope] = []
    /// The branches being visited, innermost last, each with the function it belongs to.
    private var flowScopes: [(owner: Int, scope: SwiftFlowScope)] = []
    /// The condition recorded for a statement or expression, by its syntax node.
    private var conditionsByNode: [SyntaxIdentifier: (owner: Int, condition: Int)] = [:]
    /// For each visited code block, `switch` case and `catch` clause, whether it opened a branch to close.
    private var openedBranches: [Bool] = []

    init(path: String, tree: SourceFileSyntax) {
        converter = SourceLocationConverter(fileName: path, tree: tree)
        self.path = path
        super.init(viewMode: .sourceAccurate)
    }

    private var isLocal: Bool { scopes.contains { $0.kind != .type } }
    private var enclosingType: String? { scopes.last { $0.kind == .type }?.name }
    private var container: String? { scopes.last { $0.name != nil }?.name }

    @discardableResult
    private func record(_ kind: SwiftDeclaration.Kind, name: String, baseName: String? = nil, at token: TokenSyntax,
                        trivia: Trivia, modifiers: DeclModifierListSyntax? = nil,
                        inheritance: InheritanceClauseSyntax? = nil, container: String?? = nil) -> Int {
        let location = converter.location(for: token.positionAfterSkippingLeadingTrivia)
        let isStatic = modifiers?.contains {
            $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class)
        } ?? false
        declarations.append(SwiftDeclaration(
            kind: kind, name: name, baseName: baseName ?? name, container: container ?? self.container,
            path: path, line: location.line, column: location.column, isStatic: isStatic, isLocal: isLocal,
            isConditional: conditionalDepth > 0,
            isInExtension: scopes.last { $0.name != nil }?.isExtension ?? false,
            parent: scopes.last { $0.owner != nil }?.owner,
            inherited: inheritance?.inheritedTypes.map { $0.type.trimmedDescription } ?? [],
            documentation: SwiftDocumentation.comment(in: trivia)))
        declarations[declarations.count - 1].conditionalBranch = branches.last
        return declarations.count - 1
    }

    private func pushType(_ index: Int, isExtension: Bool = false) {
        scopes.append(Scope(kind: .type, isExtension: isExtension, name: declarations[index].qualifiedName, declaration: nil,
                            owner: index))
    }

    /// A name as written without its backticks: `` `class` `` declares `class`.
    private static func plain(_ token: TokenSyntax) -> String {
        let text = token.text
        return text.count > 1 && text.hasPrefix("`") && text.hasSuffix("`") ? String(text.dropFirst().dropLast()) : text
    }

    private func pushFunction(_ index: Int, inputs: [String] = [], output: String? = nil) {
        declarations[index].inputs = inputs
        declarations[index].output = output
        scopes.append(Scope(kind: .function, name: declarations[index].qualifiedName, declaration: index, owner: index))
    }

    private func pop() { scopes.removeLast() }

    private static func signature(_ base: String, _ labels: [String]) -> String {
        base + "(" + labels.map { $0 + ":" }.joined() + ")"
    }

    private static func inputs(_ clause: FunctionParameterClauseSyntax) -> [String] {
        clause.parameters.map { $0.with(\.trailingComma, nil).trimmedDescription }
    }

    /// `let x: T`, `let x = T(…)`, `let x = T<U>(…)`, `let x = T.init(…)`.
    private static func valueType(of binding: PatternBindingSyntax) -> String? {
        if let annotation = binding.typeAnnotation { return annotation.type.trimmedDescription }
        guard let call = binding.initializer?.value.as(FunctionCallExprSyntax.self) else { return nil }
        var called = call.calledExpression
        if let member = called.as(MemberAccessExprSyntax.self), member.declName.baseName.tokenKind == .keyword(.`init`),
           let base = member.base {
            called = base
        }
        if let generic = called.as(GenericSpecializationExprSyntax.self) { called = generic.expression }
        guard let name = called.as(DeclReferenceExprSyntax.self).map({ plain($0.baseName) }), name.first?.isUppercase == true else {
            return nil
        }
        return name
    }

    /// Parameter names inside the body, with their types.
    private static func parameterTypes(_ clause: FunctionParameterClauseSyntax) -> [String: String] {
        var types: [String: String] = [:]
        for parameter in clause.parameters {
            let name = plain(parameter.secondName ?? parameter.firstName)
            if name != "_" { types[name] = parameter.type.trimmedDescription }
        }
        return types
    }

    /// `<T, R: Rule>` and `where T: P` → `["T": "P", "R": "Rule"]`.
    private static func genericParameters(_ clause: GenericParameterClauseSyntax?,
                                          _ whereClause: GenericWhereClauseSyntax?) -> [String: String] {
        var result: [String: String] = [:]
        for parameter in clause?.parameters ?? [] {
            result[plain(parameter.name)] = parameter.inheritedType?.trimmedDescription ?? ""
        }
        for requirement in whereClause?.requirements ?? [] {
            guard case let .conformanceRequirement(conformance) = requirement.requirement else { continue }
            let name = conformance.leftType.trimmedDescription
            if result[name] == "" { result[name] = conformance.rightType.trimmedDescription }
        }
        return result
    }

    private static func parameters(_ clause: FunctionParameterClauseSyntax, labels: [String]) -> [SwiftParameter] {
        zip(clause.parameters, labels).map { parameter, label in
            SwiftParameter(label: label, type: parameter.type.trimmedDescription, hasDefault: parameter.defaultValue != nil,
                           isVariadic: parameter.ellipsis != nil)
        }
    }

    // Types and extensions.

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        let index = record(.struct, name: Self.plain(node.name), at: node.structKeyword, trivia: node.leadingTrivia,
                           modifiers: node.modifiers, inheritance: node.inheritanceClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushType(index)
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { pop() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        let index = record(.class, name: Self.plain(node.name), at: node.classKeyword, trivia: node.leadingTrivia,
                           modifiers: node.modifiers, inheritance: node.inheritanceClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushType(index)
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { pop() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        let index = record(.enum, name: Self.plain(node.name), at: node.enumKeyword, trivia: node.leadingTrivia,
                           modifiers: node.modifiers, inheritance: node.inheritanceClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushType(index)
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { pop() }

    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        pushType(record(.protocol, name: Self.plain(node.name), at: node.protocolKeyword, trivia: node.leadingTrivia,
                        modifiers: node.modifiers, inheritance: node.inheritanceClause))
        return .visitChildren
    }
    override func visitPost(_ node: ProtocolDeclSyntax) { pop() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        let index = record(.actor, name: Self.plain(node.name), at: node.actorKeyword, trivia: node.leadingTrivia,
                           modifiers: node.modifiers, inheritance: node.inheritanceClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushType(index)
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { pop() }

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        // An extension's members belong to the extended type, whatever encloses the extension.
        pushType(record(.extension, name: node.extendedType.trimmedDescription, at: node.extensionKeyword,
                        trivia: node.leadingTrivia, modifiers: node.modifiers, inheritance: node.inheritanceClause,
                        container: .some(nil)), isExtension: true)
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { pop() }

    override func visit(_ node: TypeAliasDeclSyntax) -> SyntaxVisitorContinueKind {
        record(.typealias, name: Self.plain(node.name), at: node.typealiasKeyword, trivia: node.leadingTrivia, modifiers: node.modifiers)
        return .skipChildren
    }

    override func visit(_ node: AssociatedTypeDeclSyntax) -> SyntaxVisitorContinueKind {
        record(.associatedtype, name: Self.plain(node.name), at: node.associatedtypeKeyword, trivia: node.leadingTrivia,
               modifiers: node.modifiers, inheritance: node.inheritanceClause)
        return .skipChildren
    }

    // Functions and their kin.

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let parameters = node.signature.parameterClause.parameters
        let isOperator: Bool = switch node.name.tokenKind {
        case .binaryOperator, .prefixOperator, .postfixOperator: true
        default: false
        }
        let labels = parameters.map { isOperator ? "_" : Self.plain($0.firstName) }
        let index = record(.function, name: Self.signature(Self.plain(node.name), labels), baseName: Self.plain(node.name),
                           at: node.funcKeyword, trivia: node.leadingTrivia, modifiers: node.modifiers)
        declarations[index].parameters = Self.parameters(node.signature.parameterClause, labels: labels)
        declarations[index].localTypes = Self.parameterTypes(node.signature.parameterClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        if node.attributes.contains(where: { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription == "IBAction" }) {
            declarations[index].uiEvent = "IBAction"
        }
        pushFunction(index, inputs: Self.inputs(node.signature.parameterClause),
                     output: node.signature.returnClause?.type.trimmedDescription)
        return .visitChildren
    }
    override func visitPost(_ node: FunctionDeclSyntax) { pop() }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        let labels = node.signature.parameterClause.parameters.map { Self.plain($0.firstName) }
        let index = record(.initializer, name: Self.signature("init", labels), baseName: "init", at: node.initKeyword,
                           trivia: node.leadingTrivia, modifiers: node.modifiers)
        declarations[index].parameters = Self.parameters(node.signature.parameterClause, labels: labels)
        declarations[index].localTypes = Self.parameterTypes(node.signature.parameterClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushFunction(index, inputs: Self.inputs(node.signature.parameterClause))
        return .visitChildren
    }
    override func visitPost(_ node: InitializerDeclSyntax) { pop() }

    override func visit(_ node: DeinitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        pushFunction(record(.deinit, name: "deinit", at: node.deinitKeyword, trivia: node.leadingTrivia,
                            modifiers: node.modifiers))
        return .visitChildren
    }
    override func visitPost(_ node: DeinitializerDeclSyntax) { pop() }

    override func visit(_ node: SubscriptDeclSyntax) -> SyntaxVisitorContinueKind {
        // A subscript parameter has an argument label only when it is written twice (`row row: Int`).
        let labels = node.parameterClause.parameters.map { $0.secondName == nil ? "_" : Self.plain($0.firstName) }
        let index = record(.subscript, name: Self.signature("subscript", labels), baseName: "subscript",
                           at: node.subscriptKeyword, trivia: node.leadingTrivia, modifiers: node.modifiers)
        declarations[index].parameters = Self.parameters(node.parameterClause, labels: labels)
        declarations[index].localTypes = Self.parameterTypes(node.parameterClause)
        declarations[index].genericParameters = Self.genericParameters(node.genericParameterClause, node.genericWhereClause)
        pushFunction(index, inputs: Self.inputs(node.parameterClause), output: node.returnClause.type.trimmedDescription)
        return .visitChildren
    }
    override func visitPost(_ node: SubscriptDeclSyntax) { pop() }

    // Properties and enum cases.

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        if isLocal {
            guard let owner = scopes.last(where: { $0.declaration != nil })?.declaration else { return .visitChildren }
            for binding in node.bindings {
                guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier else { continue }
                if let type = Self.valueType(of: binding) {
                    declarations[owner].localTypes[Self.plain(name)] = type
                } else {
                    // Recorded even when unknown (`.expression`): the local hides properties of the same name.
                    declarations[owner].localOrigins[Self.plain(name)] = SwiftValueOrigin(
                        value: binding.initializer.map { base(of: $0.value) } ?? .expression)
                }
            }
            return .visitChildren
        }
        for binding in node.bindings {
            var patterns: [PatternSyntax] = [binding.pattern]
            var names: [TokenSyntax] = []
            while !patterns.isEmpty {
                let pattern = patterns.removeFirst()
                if let identifier = pattern.as(IdentifierPatternSyntax.self) {
                    names.append(identifier.identifier)
                } else if let tuple = pattern.as(TuplePatternSyntax.self) {
                    patterns.append(contentsOf: tuple.elements.map(\.pattern))
                }
            }
            for name in names {
                let index = record(.property, name: Self.plain(name), at: node.bindingSpecifier, trivia: node.leadingTrivia,
                                   modifiers: node.modifiers)
                if names.count == 1 { declarations[index].valueType = Self.valueType(of: binding) }
            }
        }
        return .visitChildren
    }

    override func visit(_ node: EnumCaseDeclSyntax) -> SyntaxVisitorContinueKind {
        for element in node.elements {
            let index = record(.case, name: Self.plain(element.name), at: element.name, trivia: node.leadingTrivia,
                               modifiers: node.modifiers)
            // Associated values, as written: `case value(Int)` → ["Int"].
            declarations[index].inputs = element.parameterClause?.parameters.map { $0.with(\.trailingComma, nil).trimmedDescription } ?? []
        }
        return .skipChildren
    }

    override func visit(_ node: IfConfigClauseSyntax) -> SyntaxVisitorContinueKind {
        conditionalDepth += 1
        var clause = 0
        if let list = node.parent?.as(IfConfigClauseListSyntax.self) {
            for (index, element) in list.enumerated() where element.id == node.id { clause = index }
        }
        let block = node.parent?.parent?.position ?? node.position
        branches.append(SwiftConditionalBranch(block: "\(path):\(block.utf8Offset)", clause: clause))
        return .visitChildren
    }
    override func visitPost(_ node: IfConfigClauseSyntax) {
        conditionalDepth -= 1
        branches.removeLast()
    }

    // Conditions and loops, and the branch each call is written in.

    private var functionOwner: Int? { scopes.last(where: { $0.declaration != nil })?.declaration }

    private func currentFlowScope(of owner: Int) -> SwiftFlowScope? {
        flowScopes.last { $0.owner == owner }?.scope
    }

    /// Records a condition of the innermost function and opens its test, which holds what is evaluated before the
    /// branches (`if a()`, `for x in b()`); ``endCondition(_:)`` closes it.
    private func beginCondition(_ node: some SyntaxProtocol, kind: SwiftFlowCondition.Kind, text: String, branches: [String],
                                parent: SwiftFlowScope?? = nil) {
        guard let owner = functionOwner else { return }
        let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let index = declarations[owner].conditions.count
        declarations[owner].conditions.append(SwiftFlowCondition(
            kind: kind, text: text, line: location.line, column: location.column,
            parent: parent ?? currentFlowScope(of: owner), branches: branches))
        conditionsByNode[node.id] = (owner, index)
        flowScopes.append((owner, SwiftFlowScope(condition: index, branch: SwiftFlowScope.test)))
    }

    private func endCondition(_ node: some SyntaxProtocol) {
        guard conditionsByNode.removeValue(forKey: node.id) != nil else { return }
        flowScopes.removeLast()
    }

    /// Opens branch `branch` of the condition recorded for `node`, if any; ``closeBranch()`` closes it.
    private func openBranch(of node: Syntax?, _ branch: Int) {
        guard let node, let condition = conditionsByNode[node.id] else {
            openedBranches.append(false)
            return
        }
        flowScopes.append((condition.owner, SwiftFlowScope(condition: condition.condition, branch: branch)))
        openedBranches.append(true)
    }

    private func closeBranch() {
        if openedBranches.removeLast() { flowScopes.removeLast() }
    }

    override func visit(_ node: IfExprSyntax) -> SyntaxVisitorContinueKind {
        // `else if` is a condition inside the outer `if`'s else branch.
        var parent: SwiftFlowScope?? = nil
        if let outer = node.parent?.as(IfExprSyntax.self), let elseBody = outer.elseBody, elseBody.id == Syntax(node).id,
           let condition = conditionsByNode[outer.id] {
            parent = .some(SwiftFlowScope(condition: condition.condition, branch: 1))
        }
        beginCondition(node, kind: .if, text: node.conditions.trimmedDescription,
                       branches: node.elseBody == nil ? ["then"] : ["then", "else"], parent: parent)
        return .visitChildren
    }
    override func visitPost(_ node: IfExprSyntax) { endCondition(node) }

    override func visit(_ node: GuardStmtSyntax) -> SyntaxVisitorContinueKind {
        beginCondition(node, kind: .guard, text: node.conditions.trimmedDescription, branches: ["else"])
        return .visitChildren
    }
    override func visitPost(_ node: GuardStmtSyntax) { endCondition(node) }

    override func visit(_ node: SwitchExprSyntax) -> SyntaxVisitorContinueKind {
        let labels = node.cases.compactMap { $0.as(SwitchCaseSyntax.self) }.map { item -> String in
            var label = item.label.trimmedDescription
            if label.hasSuffix(":") { label.removeLast() }
            return label
        }
        beginCondition(node, kind: .switch, text: node.subject.trimmedDescription, branches: labels)
        return .visitChildren
    }
    override func visitPost(_ node: SwitchExprSyntax) { endCondition(node) }

    override func visit(_ node: SwitchCaseSyntax) -> SyntaxVisitorContinueKind {
        let switchNode = node.parent?.parent
        let index = node.parent?.as(SwitchCaseListSyntax.self)?.compactMap { $0.as(SwitchCaseSyntax.self) }
            .firstIndex { $0.id == node.id } ?? 0
        openBranch(of: switchNode?.is(SwitchExprSyntax.self) == true ? switchNode : nil, index)
        return .visitChildren
    }
    override func visitPost(_ node: SwitchCaseSyntax) { closeBranch() }

    override func visitPost(_ node: ForStmtSyntax) { endCondition(node) }

    override func visit(_ node: WhileStmtSyntax) -> SyntaxVisitorContinueKind {
        beginCondition(node, kind: .while, text: node.conditions.trimmedDescription, branches: ["loop"])
        return .visitChildren
    }
    override func visitPost(_ node: WhileStmtSyntax) { endCondition(node) }

    override func visit(_ node: RepeatStmtSyntax) -> SyntaxVisitorContinueKind {
        beginCondition(node, kind: .repeat, text: node.condition.trimmedDescription, branches: ["loop"])
        return .visitChildren
    }
    override func visitPost(_ node: RepeatStmtSyntax) { endCondition(node) }

    override func visit(_ node: DoStmtSyntax) -> SyntaxVisitorContinueKind {
        // A `do` without `catch` only scopes; with clauses it chooses between the body and a handler.
        guard !node.catchClauses.isEmpty else { return .visitChildren }
        let handlers = node.catchClauses.map { clause in
            clause.catchItems.isEmpty ? "catch" : "catch \(clause.catchItems.trimmedDescription)"
        }
        beginCondition(node, kind: .do, text: "", branches: ["do"] + handlers)
        return .visitChildren
    }
    override func visitPost(_ node: DoStmtSyntax) { endCondition(node) }

    override func visit(_ node: CatchClauseSyntax) -> SyntaxVisitorContinueKind {
        let doNode = node.parent?.parent
        let index = node.parent?.as(CatchClauseListSyntax.self).flatMap { Array($0).firstIndex { $0.id == node.id } } ?? 0
        openBranch(of: doNode?.is(DoStmtSyntax.self) == true ? doNode : nil, index + 1)
        return .visitChildren
    }
    override func visitPost(_ node: CatchClauseSyntax) { closeBranch() }

    override func visit(_ node: CodeBlockSyntax) -> SyntaxVisitorContinueKind {
        // The body of an `if` is its then branch and a block after `else` its else branch; the block of a guard,
        // a loop or a `do` is its first branch. A catch clause's block is in the branch the clause opened.
        let parent = node.parent
        if let condition = parent?.as(IfExprSyntax.self) {
            openBranch(of: parent, condition.body.id == node.id ? 0 : 1)
        } else if parent?.is(GuardStmtSyntax.self) == true || parent?.is(ForStmtSyntax.self) == true
                    || parent?.is(WhileStmtSyntax.self) == true || parent?.is(RepeatStmtSyntax.self) == true
                    || parent?.is(DoStmtSyntax.self) == true {
            openBranch(of: parent, 0)
        } else {
            openedBranches.append(false)
        }
        return .visitChildren
    }
    override func visitPost(_ node: CodeBlockSyntax) { closeBranch() }

    // Locals bound by conditions and loops.

    override func visit(_ node: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
        guard let owner = scopes.last(where: { $0.declaration != nil })?.declaration,
              let name = node.pattern.as(IdentifierPatternSyntax.self)?.identifier else { return .visitChildren }
        if let annotation = node.typeAnnotation {
            declarations[owner].localTypes[Self.plain(name)] = annotation.type.trimmedDescription
        } else if let value = node.initializer?.value {
            declarations[owner].localOrigins[Self.plain(name)] = SwiftValueOrigin(value: base(of: value))
        }
        // `if let x` keeps the type `x` has outside.
        return .visitChildren
    }

    override func visit(_ node: ForStmtSyntax) -> SyntaxVisitorContinueKind {
        beginCondition(node, kind: .for, text: "\(node.pattern.trimmedDescription) in \(node.sequence.trimmedDescription)",
                       branches: ["each"])
        guard let owner = scopes.last(where: { $0.declaration != nil })?.declaration,
              let name = node.pattern.as(IdentifierPatternSyntax.self)?.identifier else { return .visitChildren }
        if let annotation = node.typeAnnotation {
            declarations[owner].localTypes[Self.plain(name)] = annotation.type.trimmedDescription
        } else {
            declarations[owner].localOrigins[Self.plain(name)] = SwiftValueOrigin(value: base(of: node.sequence), isElement: true)
        }
        return .visitChildren
    }

    // Bodies that hold only locals.

    override func visit(_ node: AccessorBlockSyntax) -> SyntaxVisitorContinueKind {
        scopes.append(Scope(kind: .body, name: nil, declaration: nil))
        return .visitChildren
    }
    override func visitPost(_ node: AccessorBlockSyntax) { pop() }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        if let event = Self.uiEvent(of: node) {
            // The event belongs to the enclosing type, so calls on `self` inside it resolve as they would in a method.
            let index = record(.event, name: event.name, baseName: event.kind, at: event.token, trivia: Trivia(),
                               container: .some(enclosingType))
            declarations[index].uiEvent = event.kind
            pushFunction(index)
            return .visitChildren
        }
        scopes.append(Scope(kind: .body, name: nil, declaration: nil))
        return .visitChildren
    }

    /// Modifiers whose closure runs on a user action or a view's lifecycle.
    private static let eventModifiers: Set<String> = [
        "onTapGesture", "onLongPressGesture", "onAppear", "onDisappear", "task", "refreshable", "onSubmit", "onChange",
        "onReceive", "onOpenURL", "onHover", "onDelete", "onMove", "onCommit",
        // Navigation: the closure builds the screen that shows.
        "sheet", "fullScreenCover", "popover", "navigationDestination",
    ]

    /// `NavigationLink(destination: Detail())`: the destination is an expression rather than a closure, so the
    /// argument itself is the event. Each argument that opened one is closed in `visitPost`.
    private var navigationArguments: Set<SyntaxIdentifier> = []

    override func visit(_ node: LabeledExprSyntax) -> SyntaxVisitorContinueKind {
        guard node.label?.text == "destination", !node.expression.is(ClosureExprSyntax.self),
              let call = node.parent?.as(LabeledExprListSyntax.self)?.parent?.as(FunctionCallExprSyntax.self),
              let reference = call.calledExpression.as(DeclReferenceExprSyntax.self), reference.baseName.text == "NavigationLink"
        else { return .visitChildren }
        let index = record(.event, name: Self.titled("NavigationLink", call), baseName: "NavigationLink", at: reference.baseName,
                           trivia: Trivia(), container: .some(enclosingType))
        declarations[index].uiEvent = "NavigationLink"
        pushFunction(index)
        navigationArguments.insert(node.id)
        return .visitChildren
    }

    override func visitPost(_ node: LabeledExprSyntax) {
        if navigationArguments.remove(node.id) != nil { pop() }
    }

    /// `Button "Title"` when the call's first argument is a string literal, else the bare kind.
    private static func titled(_ kind: String, _ call: FunctionCallExprSyntax) -> String {
        guard let first = call.arguments.first, first.label == nil, let literal = first.expression.as(StringLiteralExprSyntax.self)
        else { return kind }
        return kind + " \"" + literal.segments.compactMap { $0.as(StringSegmentSyntax.self)?.content.text }.joined() + "\""
    }

    /// The UI event a closure is the action of: `Button("Title") { … }`, `Button(action: { … }) { label }`,
    /// `.onTapGesture { … }`, `.task(perform: { … })`. A `Button`'s label closure is not an event.
    private static func uiEvent(of closure: ClosureExprSyntax) -> (kind: String, name: String, token: TokenSyntax)? {
        let call: FunctionCallExprSyntax
        let label: String?
        if let parent = closure.parent?.as(FunctionCallExprSyntax.self), parent.trailingClosure?.id == closure.id {
            call = parent
            label = nil
        } else if let argument = closure.parent?.as(LabeledExprSyntax.self),
                  let parent = argument.parent?.as(LabeledExprListSyntax.self)?.parent?.as(FunctionCallExprSyntax.self) {
            call = parent
            label = argument.label?.text
        } else {
            return nil
        }
        if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self), reference.baseName.text == "Button" {
            let hasActionArgument = call.arguments.contains { $0.label?.text == "action" && $0.expression.is(ClosureExprSyntax.self) }
            guard label == "action" || (label == nil && !hasActionArgument) else { return nil }
            return ("Button", titled("Button", call), reference.baseName)
        }
        // A link's trailing closure is its destination unless the destination or a value is an argument; then it
        // is the label.
        if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self), reference.baseName.text == "NavigationLink" {
            let hasDestination = call.arguments.contains { $0.label?.text == "destination" || $0.label?.text == "value" }
            guard label == "destination" || (label == nil && !hasDestination) else { return nil }
            return ("NavigationLink", titled("NavigationLink", call), reference.baseName)
        }
        if let member = call.calledExpression.as(MemberAccessExprSyntax.self), eventModifiers.contains(member.declName.baseName.text),
           label == nil || label == "perform" || label == "action" || label == "content" || label == "destination" {
            let name = member.declName.baseName.text
            return (name, name, member.declName.baseName)
        }
        return nil
    }
    override func visitPost(_ node: ClosureExprSyntax) { pop() }

    // Calls, recorded on the innermost function, initializer, deinitializer or subscript.

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let owner = scopes.last(where: { $0.declaration != nil })?.declaration else { return .visitChildren }
        // `os(macOS)` in `#if os(macOS)` is a build condition, not a call.
        var ancestor = node.parent
        while let current = ancestor {
            if let condition = current.as(IfConfigClauseSyntax.self)?.condition,
               condition.position <= node.position, node.endPosition <= condition.endPosition {
                return .skipChildren
            }
            ancestor = current.parent
        }
        var call = makeCall(node)
        call.scope = currentFlowScope(of: owner)
        let evaluation = node.rightParen?.positionAfterSkippingLeadingTrivia ?? node.calledExpression.endPositionBeforeTrailingTrivia
        call.source = FunctionFlow.SourceCall(callee: FunctionFlow.folded(node.calledExpression.trimmedDescription),
                                             evaluation: flowPosition(evaluation), delay: flowDelay(in: node))
        declarations[owner].calls.append(call.name)
        declarations[owner].callSites.append(call)
        return .visitChildren
    }

    private func flowPosition(_ position: AbsolutePosition) -> FunctionFlow.Position {
        let location = converter.location(for: position)
        return FunctionFlow.Position(line: location.line, column: location.column)
    }

    /// The explicit sleep APIs whose duration can be read from a call without evaluating its arguments.
    private func flowDelay(in node: FunctionCallExprSyntax) -> FunctionFlow.SourceCall.Delay? {
        guard let member = node.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "sleep",
              let base = member.base, node.trailingClosure == nil, node.additionalTrailingClosures.isEmpty,
              let argument = node.arguments.first else { return nil }
        let receiver = (base.as(GenericSpecializationExprSyntax.self)?.expression ?? base).trimmedDescription
        let labels = node.arguments.map { $0.label?.text ?? "" }
        let duration: Double?
        var constructor: FunctionFlow.Position?
        switch receiver {
        case "Task", "_Concurrency.Task":
            switch labels {
            case ["nanoseconds"]:
                duration = Self.integerLiteral(argument.expression).map { Double($0) / 1_000_000_000 }
            case ["for"], ["for", "clock"]:
                let parsed = Self.durationLiteral(argument.expression)
                duration = parsed?.seconds
                constructor = parsed.map { flowPosition($0.constructor.positionAfterSkippingLeadingTrivia) }
            default:
                return nil
            }
        case "Thread", "Foundation.Thread":
            guard labels == ["forTimeInterval"] else { return nil }
            duration = Self.numericLiteral(argument.expression)
        default:
            return nil
        }
        let expression = FunctionFlow.folded("\(node.calledExpression.trimmedDescription)(\(node.arguments.trimmedDescription))")
        return FunctionFlow.SourceCall.Delay(expression: expression, seconds: duration, constructor: constructor)
    }

    private static func durationLiteral(_ expression: ExprSyntax) -> (seconds: Double?, constructor: FunctionCallExprSyntax)? {
        guard let call = expression.as(FunctionCallExprSyntax.self), let member = call.calledExpression.as(MemberAccessExprSyntax.self),
              [nil, "Duration", "Swift.Duration"].contains(member.base?.trimmedDescription), call.arguments.count == 1,
              let argument = call.arguments.first, argument.label == nil, call.trailingClosure == nil,
              call.additionalTrailingClosures.isEmpty else { return nil }
        let scale: Double
        switch member.declName.baseName.text {
        case "seconds": scale = 1
        case "milliseconds": scale = 1_000
        case "microseconds": scale = 1_000_000
        case "nanoseconds": scale = 1_000_000_000
        default: return nil
        }
        return (numericLiteral(argument.expression).map { $0 / scale }, call)
    }

    private static func numericLiteral(_ expression: ExprSyntax) -> Double? {
        if let integer = integerLiteral(expression) { return Double(integer) }
        guard let literal = expression.as(FloatLiteralExprSyntax.self),
              let value = Double(literal.literal.text.replacingOccurrences(of: "_", with: "")),
              value.isFinite, value >= 0 else { return nil }
        return value
    }

    private static func integerLiteral(_ expression: ExprSyntax) -> UInt64? {
        guard let literal = expression.as(IntegerLiteralExprSyntax.self) else { return nil }
        let text = literal.literal.text.replacingOccurrences(of: "_", with: "")
        let bases = ["0b": 2, "0o": 8, "0x": 16]
        if let radix = bases[String(text.prefix(2))] { return UInt64(text.dropFirst(2), radix: radix) }
        return UInt64(text)
    }

    /// A call with its receiver; a receiver that is itself a call (`a.b().c()`) is recorded inside it. The chain is
    /// walked with a loop, innermost call first.
    private func makeCall(_ node: FunctionCallExprSyntax) -> SwiftCall {
        var chain = [node]
        while let member = chain[chain.count - 1].calledExpression.as(MemberAccessExprSyntax.self), let base = member.base,
              let inner = Self.unwrapped(base).as(FunctionCallExprSyntax.self) {
            chain.append(inner)
        }
        var built: SwiftCall?
        for call in chain.reversed() { built = shape(of: call, receiver: built) }
        return built!
    }

    /// `x?`, `x!`, `try x`, `await x` → `x`.
    private static func unwrapped(_ expression: ExprSyntax) -> ExprSyntax {
        var current = expression
        while let inner = current.as(OptionalChainingExprSyntax.self)?.expression ?? current.as(ForceUnwrapExprSyntax.self)?.expression
                ?? current.as(TryExprSyntax.self)?.expression ?? current.as(AwaitExprSyntax.self)?.expression {
            current = inner
        }
        return current
    }

    /// One call's name, receiver and labels; `receiver` is the call its called expression is a member of, if any.
    private func shape(of node: FunctionCallExprSyntax, receiver: SwiftCall?) -> SwiftCall {
        var call = SwiftCall(name: "", base: .expression, labels: [], line: 0, column: 0)
        var called = node.calledExpression
        if let generic = called.as(GenericSpecializationExprSyntax.self), generic.expression.is(DeclReferenceExprSyntax.self) {
            called = generic.expression
        }
        if let reference = called.as(DeclReferenceExprSyntax.self) {
            let name = Self.plain(reference.baseName)
            if name == "Self" || name.first?.isUppercase == true {
                call.name = "init"
                call.base = .type(name == "Self" ? enclosingType ?? name : name)
            } else {
                call.name = name
                call.base = .none
            }
        } else if let member = called.as(MemberAccessExprSyntax.self) {
            call.name = Self.plain(member.declName.baseName)
            call.base = receiver.map { .call($0) } ?? base(of: member.base)
        } else {
            call.name = node.calledExpression.trimmedDescription
        }
        call.labels = node.arguments.map { $0.label.map(Self.plain) ?? "_" }
        if node.trailingClosure != nil { call.labels.append("*") }
        call.labels += node.additionalTrailingClosures.map { Self.plain($0.label) }
        let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        call.line = location.line
        call.column = location.column
        return call
    }

    /// The type a literal has when nothing else gives it one.
    private static func literalType(_ expression: ExprSyntax) -> String? {
        if expression.is(StringLiteralExprSyntax.self) { return "String" }
        if expression.is(IntegerLiteralExprSyntax.self) { return "Int" }
        if expression.is(FloatLiteralExprSyntax.self) { return "Double" }
        if expression.is(BooleanLiteralExprSyntax.self) { return "Bool" }
        if expression.is(ArrayExprSyntax.self) { return "Array" }
        if expression.is(DictionaryExprSyntax.self) { return "Dictionary" }
        return nil
    }

    /// The receiver of `base.member(…)`, or a local's value: `self`, `super`, a type written by name (`Graph`,
    /// `Swift.Array`, `Self`), a chain of names (`self.table`, `graph?.nodes`, `Graph.shared`), a literal, another
    /// call, or an expression.
    private func base(of expression: ExprSyntax?) -> SwiftCall.Base {
        guard let written = expression else { return .expression }
        let expression = Self.unwrapped(written)
        if expression.is(SuperExprSyntax.self) { return .superValue }
        if let literal = Self.literalType(expression) { return .value(literal) }
        if let call = expression.as(FunctionCallExprSyntax.self) { return .call(makeCall(call)) }
        if let reference = expression.as(DeclReferenceExprSyntax.self) {
            let name = Self.plain(reference.baseName)
            if name == "self" { return .selfValue }
            if name == "Self" { return enclosingType.map { .type($0) } ?? .expression }
            return name.first?.isUppercase == true ? .type(name) : .path([name])
        }
        // A dotted path of capitalized names is a nested type: `Graph.Node`.
        var parts: [String] = []
        var current: ExprSyntax? = expression
        while let next = current.map(Self.unwrapped) {
            guard let member = next.as(MemberAccessExprSyntax.self) else {
                current = next
                break
            }
            parts.insert(Self.plain(member.declName.baseName), at: 0)
            current = member.base
        }
        guard let root = current?.as(DeclReferenceExprSyntax.self) else { return .expression }
        parts.insert(Self.plain(root.baseName), at: 0)
        let rest = parts.dropFirst()
        if parts.allSatisfy({ $0.first?.isUppercase == true }) { return .type(parts.joined(separator: ".")) }
        if parts[0] == "Self", let enclosingType, rest.allSatisfy({ $0.first?.isUppercase == true }) {
            return .type(([enclosingType] + rest).joined(separator: "."))
        }
        // `a.b.c`, `self.a`, or a type's property: `Graph.shared`, `Self.shared`.
        return rest.allSatisfy({ $0.first?.isUppercase != true }) ? .path(parts) : .expression
    }
}

/// Doc comments (`///` and `/** */`) from a declaration's leading trivia.
enum SwiftDocumentation {
    static func comment(in trivia: Trivia) -> String? {
        let lines = trivia.compactMap { piece -> String? in
            switch piece {
            case let .docLineComment(comment):
                return String(comment.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            case let .docBlockComment(comment):
                return String(comment.dropFirst(3).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                return nil
            }
        }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}
