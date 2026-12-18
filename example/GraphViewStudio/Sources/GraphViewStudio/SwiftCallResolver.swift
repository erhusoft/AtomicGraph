/// Resolves the calls the scanner records to the declarations they can mean, the way Swift's lookup narrows them:
///
/// - `f()` looks in the enclosing functions' local declarations, then in each enclosing type (its body, its
///   extensions, then the types it conforms to or inherits from), then at the top level; the first scope with a
///   match wins. Inside a type, a static member function sees static members and an instance one instance members.
/// - `self.f()` and `super.f()` look in the enclosing type or its supertypes (static members from a static context);
///   `Type.f()` and `Self.f()` look for static members of that type.
/// - `Type(…)`, `self.init(…)` and `Self.init(…)` call the type's initializers. A project type without a matching
///   initializer resolves to the type itself (memberwise or implicit initializers have no declaration).
/// - A receiver whose type is evident is followed to its instance members: a chain of names (`value.f()`,
///   `self.a.b.f()`, `Type.shared.f()`) through local variables, parameters and properties whose types are written
///   (`let x: T`, `x: T`) or obvious (`let x = T()`, `let x = T.make()`, `guard let x = a.find()`, `for x in
///   a.items` over `[T]`), a literal (`"a".f()`), or the result of a call that resolves to one declaration with a
///   written result type (`make().f()`, `T(…).f()`). Generic parameters stand for their constraint (`<R: Rule>`).
/// - A receiver of a type from outside the project (`[Int]`, `String`, `FileManager.default`) only reaches members
///   the project adds to it in extensions (of the type, or of a standard protocol such as `Collection`).
/// - Any other receiver (`values[0].f()`, `$0.f()`, a name of unknown type) means every member function with that
///   name: instance ones for a named value, any for an expression.
///
/// In every case the arguments' labels must fit the parameters (defaults, variadics and trailing closures count),
/// and among the overloads of one scope that fit, those that leave fewer defaulted parameters out win, as in Swift
/// (`load(from:)` over `load(from:options: = 0)` for `load(from: x)`). Overloads that differ only in parameter types
/// stay ambiguous. A call can resolve to nothing: the standard library, closures stored in properties, enum cases.
///
/// Everything is bounded: a chain of calls is walked with a loop, and a local's value is typed without looking at
/// other locals' values, so no lookup depends on how deep the code nests.
struct SwiftCallResolver {
    /// All files' declarations, with `parent` indices pointing into this array.
    let declarations: [SwiftDeclaration]
    private var children: [Int: [Int]] = [:]
    /// Non-local members by container: the type or extended type.
    private var members: [String: [Int]] = [:]
    private var topLevel: [String: [Int]] = [:]
    /// Top-level variables by name.
    private var globals: [String: Int] = [:]
    /// Non-local member functions by base name, for calls on values.
    private var memberFunctions: [String: [Int]] = [:]
    private var types: [String: Int] = [:]
    /// What each type or extended type conforms to or inherits from, as written.
    private var inherited: [String: [String]] = [:]
    /// The simple names of every type, type alias and associated type the project declares, local ones included.
    private var declaredTypeNames: Set<String> = []

    static let typeKinds: Set<SwiftDeclaration.Kind> = [.struct, .class, .enum, .protocol, .actor]
    private static let functionKinds: Set<SwiftDeclaration.Kind> = [.function, .initializer, .deinit, .subscript]

    /// - Parameter files: each file's declarations as the scanner returns them, with file-local `parent` indices.
    init(files: [[SwiftDeclaration]]) {
        var all: [SwiftDeclaration] = []
        for file in files {
            let offset = all.count
            all += file.map { declaration in
                var declaration = declaration
                declaration.parent = declaration.parent.map { $0 + offset }
                return declaration
            }
        }
        declarations = all
        for (index, declaration) in all.enumerated() {
            if let parent = declaration.parent { children[parent, default: []].append(index) }
            if Self.typeKinds.contains(declaration.kind) || declaration.kind == .typealias || declaration.kind == .associatedtype {
                declaredTypeNames.insert(declaration.name)
            }
            if declaration.kind == .extension {
                inherited[declaration.name, default: []] += declaration.inherited
                continue
            }
            guard !declaration.isLocal else { continue }
            if let container = declaration.container {
                members[container, default: []].append(index)
                if declaration.kind == .function { memberFunctions[declaration.baseName, default: []].append(index) }
            } else if declaration.kind == .function {
                topLevel[declaration.baseName, default: []].append(index)
            } else if declaration.kind == .property, globals[declaration.name] == nil {
                globals[declaration.name] = index
            }
            if Self.typeKinds.contains(declaration.kind), types[declaration.qualifiedName] == nil {
                types[declaration.qualifiedName] = index
                inherited[declaration.qualifiedName, default: []] += declaration.inherited
            }
        }
    }

    /// The declarations `call`, written in the declaration at `caller`, can mean.
    func resolve(_ call: SwiftCall, from caller: Int) -> [Int] {
        resolve(call, from: caller, inferring: true)
    }

    /// Whether `targets` are one declaration: a single one, or the same declaration written once in each clause of
    /// an `#if` block (the compiler builds only one of them).
    func isCertain(_ targets: [Int]) -> Bool {
        guard let first = targets.first else { return false }
        guard targets.count > 1 else { return true }
        let reference = declarations[first]
        guard let block = reference.conditionalBranch?.block else { return false }
        var clauses = Set<Int>()
        for target in targets {
            let declaration = declarations[target]
            guard declaration.qualifiedName == reference.qualifiedName, declaration.kind == reference.kind,
                  declaration.isStatic == reference.isStatic, let branch = declaration.conditionalBranch,
                  branch.block == block, clauses.insert(branch.clause).inserted else { return false }
        }
        return true
    }

    /// - Parameter inferring: whether locals may be typed from their values; off while typing a local's value, so
    ///   that typing never follows one local to another.
    private func resolve(_ call: SwiftCall, from caller: Int, inferring: Bool) -> [Int] {
        switch call.base {
        case .none:
            let isStatic = staticContext(of: caller)
            var innermostType = true
            var current: Int? = caller
            while let index = current {
                let declaration = declarations[index]
                if Self.functionKinds.contains(declaration.kind) {
                    let local = preferred((children[index] ?? []).filter { fits(call, $0) }, call)
                    if !local.isEmpty { return local }
                } else if let type = typeName(of: index) {
                    // An outer type has no `self` here: only its static members can be called without one.
                    let found = memberLookup(call, in: type, isStatic: innermostType ? isStatic : true)
                    if !found.isEmpty { return found }
                    innermostType = false
                }
                current = declaration.parent
            }
            return preferred((topLevel[call.name] ?? []).filter { fits(call, $0) }, call)
        case .selfValue:
            guard let type = enclosingType(of: caller) else { return [] }
            return call.name == "init" ? initializers(call, of: type) : memberLookup(call, in: type, isStatic: staticContext(of: caller))
        case .superValue:
            guard let type = enclosingType(of: caller) else { return [] }
            for parent in supertypes(of: type) {
                let found = call.name == "init" ? initializers(call, of: parent)
                    : memberLookup(call, in: parent, isStatic: staticContext(of: caller))
                if !found.isEmpty { return found }
            }
            return []
        case let .type(name):
            guard let type = resolveType(name, from: enclosingType(of: caller)) else {
                // `B.update()` with `<B: Body>`: a static requirement of the constraint.
                guard call.name != "init", genericConstraint(name, from: caller) != nil,
                      case let .project(bound) = classify(WrittenType(text: name, scope: caller)) else { return [] }
                return memberLookup(call, in: bound, isStatic: true)
            }
            return call.name == "init" ? initializers(call, of: type) : memberLookup(call, in: type, isStatic: true)
        case .path, .value, .call:
            return members(call, of: valueType(call.base, from: caller, inferring: inferring), from: caller)
        case .expression:
            return anyMember(call, isStatic: nil)
        }
    }

    /// The instance members `call` can mean on a value of `receiver`'s type; `nil` when that type is unknown.
    private func members(_ call: SwiftCall, of receiver: WrittenType?, from caller: Int) -> [Int] {
        guard let receiver else { return anyMember(call, isStatic: false) }
        switch classify(receiver) {
        case let .project(type):
            return call.name == "init" ? initializers(call, of: type) : memberLookup(call, in: type, isStatic: false)
        case let .external(name):
            return call.name == "init" ? [] : externalMembers(call, of: name)
        case .unknown:
            return anyMember(call, isStatic: false)
        }
    }

    /// Every member function the call fits, for a receiver of unknown type.
    private func anyMember(_ call: SwiftCall, isStatic: Bool?) -> [Int] {
        // `.init(…)` on an unknown type would match nearly every initializer: no useful answer.
        guard call.name != "init" else { return [] }
        return (memberFunctions[call.name] ?? []).filter { (isStatic == nil || declarations[$0].isStatic == isStatic) && fits(call, $0) }
    }

    /// The members the project adds to a type from elsewhere: in extensions of it (and of what extensions make it
    /// conform to), or else in extensions of a standard protocol.
    private func externalMembers(_ call: SwiftCall, of name: String?) -> [Int] {
        if let name {
            let found = memberLookup(call, in: name, isStatic: false)
            if !found.isEmpty { return found }
        }
        var found: [Int] = []
        for protocolName in Self.knownProtocols.sorted() where types[protocolName] == nil {
            found += (members[protocolName] ?? []).filter { declarations[$0].kind == .function && !declarations[$0].isStatic && fits(call, $0) }
        }
        return found
    }

    // MARK: Types of values

    /// A type as written somewhere, with the declaration it is written in (for `Self`, nested names and generic
    /// parameters).
    private struct WrittenType: Equatable {
        let text: String
        let scope: Int?
        /// A value of some type from outside the project.
        static let external = WrittenType(text: "()", scope: nil)
    }

    private enum Receiver: Equatable {
        /// A type the project declares or extends, by qualified name.
        case project(String)
        /// A type from elsewhere, by name when known.
        case external(String?)
        case unknown
    }

    /// Types from outside the project that a project never declares: a receiver of one of these is not one of ours.
    static let knownExternalTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64", "Double", "Float",
        "Float80", "CGFloat", "Bool", "String", "Substring", "Character", "Array", "Dictionary", "Set", "Optional",
        "Range", "ClosedRange", "ArraySlice", "ContiguousArray", "Data", "URL", "Date", "UUID", "Void", "Never",
        "Any", "AnyObject", "AnyHashable", "ObjectIdentifier", "OpaquePointer", "UnsafePointer", "UnsafeMutablePointer",
        "UnsafeRawPointer", "UnsafeMutableRawPointer", "UnsafeBufferPointer", "UnsafeMutableBufferPointer",
        "UnsafeRawBufferPointer", "UnsafeMutableRawBufferPointer", "Unmanaged", "Error", "Result", "Task",
    ]

    /// What kind of type `written` names: `Table?` and `inout Table` are `Table`, `[T]` an `Array`, a tuple or a
    /// function type something from outside; a generic parameter stands for its constraint.
    private func classify(_ written: WrittenType) -> Receiver {
        var text = written.text.trimmingCharacters(in: .whitespaces)
        var words = text.split(separator: " ").filter {
            !$0.hasPrefix("@") && !["any", "some", "inout", "borrowing", "consuming", "sending", "__owned", "__shared"].contains($0)
        }
        if words.count > 1, text.hasPrefix("(") || text.hasPrefix("[") { words = [Substring(text)] }
        text = words.joined(separator: " ")
        while text.hasSuffix("?") || text.hasSuffix("!") { text.removeLast() }
        if text.hasPrefix("[") { return .external(Self.isDictionary(text) ? "Dictionary" : "Array") }
        if text.isEmpty || text.hasPrefix("(") || text.contains("->") { return .external(nil) }
        var name = String(text.prefix { $0 != "<" })
        if let ampersand = name.firstIndex(of: "&") { name = name[..<ampersand].trimmingCharacters(in: .whitespaces) }
        let context = written.scope.flatMap { enclosingType(of: $0) }
        if name == "Self" { return context.map { .project($0) } ?? .unknown }
        if let constraint = genericConstraint(name, from: written.scope) {
            guard !constraint.isEmpty else { return .unknown }
            let bound = String(constraint.prefix { $0 != "&" && $0 != "<" }).trimmingCharacters(in: .whitespaces)
            if let type = resolveType(bound, from: context) { return .project(type) }
            return Self.knownProtocols.contains(bound) ? .external(bound) : .unknown
        }
        if let type = resolveType(name, from: context) { return .project(type) }
        let simple = name.split(separator: ".").last.map(String.init) ?? name
        if declaredTypeNames.contains(simple) || name.first?.isUppercase != true { return .unknown }
        return .external(name)
    }

    /// `[K: V]` rather than `[T]`: a colon outside any nested brackets.
    private static func isDictionary(_ text: String) -> Bool {
        var depth = 0
        for character in text {
            switch character {
            case "[", "(", "<": depth += 1
            case "]", ")", ">": depth -= 1
            case ":" where depth == 1: return true
            default: break
            }
        }
        return false
    }

    /// The constraint of the generic parameter `name` of the declaration at `scope` or one around it; `""` when it
    /// has none, `nil` when no generic parameter has that name.
    private func genericConstraint(_ name: String, from scope: Int?) -> String? {
        var current = scope
        while let index = current {
            if let constraint = declarations[index].genericParameters[name] { return constraint }
            current = declarations[index].parent
        }
        return nil
    }

    /// The element type of a sequence: `[T]`, `Array<T>`, `Set<T>`; a dictionary's elements are tuples.
    private func elementType(_ written: WrittenType) -> WrittenType? {
        var text = written.text.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("?") || text.hasSuffix("!") { text.removeLast() }
        if text.hasPrefix("["), text.hasSuffix("]") {
            return Self.isDictionary(text) ? .external : WrittenType(text: String(text.dropFirst().dropLast()), scope: written.scope)
        }
        for prefix in ["Array<", "Set<", "ArraySlice<", "ContiguousArray<"] where text.hasPrefix(prefix) && text.hasSuffix(">") {
            return WrittenType(text: String(text.dropFirst(prefix.count).dropLast()), scope: written.scope)
        }
        return nil
    }

    /// The type of a value: a chain of names, a literal, or the result of a chain of calls. `nil` when unknown.
    private func valueType(_ base: SwiftCall.Base, from caller: Int, inferring: Bool) -> WrittenType? {
        switch base {
        case let .path(parts):
            return pathType(parts, from: caller, inferring: inferring)
        case let .value(name):
            return WrittenType(text: name, scope: nil)
        case .selfValue:
            return enclosingType(of: caller).map { WrittenType(text: $0, scope: nil) }
        case let .call(call):
            // Innermost call first; each result is the receiver of the next call out.
            var chain = [call]
            while case let .call(inner) = chain[chain.count - 1].base { chain.append(inner) }
            var type: WrittenType?
            for (position, step) in chain.reversed().enumerated() {
                let targets = position == 0 ? resolve(step, from: caller, inferring: inferring)
                    : members(step, of: type, from: caller)
                if targets.isEmpty, step.name == "init", case let .type(name) = step.base {
                    // `NSView()`: an instance of a type the project does not declare.
                    type = WrittenType(text: name, scope: caller)
                } else {
                    type = resultType(of: targets)
                }
                if type == nil { return nil }
            }
            return type
        case .none, .superValue, .type, .expression:
            return nil
        }
    }

    /// What calling `targets` gives, when they all give the same type.
    private func resultType(of targets: [Int]) -> WrittenType? {
        var result: WrittenType?
        for target in targets {
            let declaration = declarations[target]
            let type: WrittenType
            switch declaration.kind {
            case .initializer:
                guard let container = declaration.container else { return nil }
                type = WrittenType(text: container, scope: nil)
            case .struct, .class, .enum, .actor:
                type = WrittenType(text: declaration.qualifiedName, scope: nil)
            case .function, .subscript:
                type = WrittenType(text: declaration.output ?? "()", scope: target)
            default:
                return nil
            }
            if let result, classify(result) != classify(type) { return nil }
            result = result ?? type
        }
        return result
    }

    /// The type of `a.b.c` seen from `caller`: the first name is `self`, `Self`, a type, or a variable; each next one
    /// a property of the type so far.
    private func pathType(_ parts: [String], from caller: Int, inferring: Bool) -> WrittenType? {
        guard let first = parts.first else { return nil }
        var type: WrittenType?
        switch first {
        case "self", "Self":
            type = enclosingType(of: caller).map { WrittenType(text: $0, scope: nil) }
        case "super":
            type = enclosingType(of: caller).flatMap { supertypes(of: $0).first }.map { WrittenType(text: $0, scope: nil) }
        default:
            type = first.first?.isUppercase == true ? WrittenType(text: first, scope: caller)
                : variableType(first, from: caller, inferring: inferring)
        }
        for name in parts.dropFirst() {
            guard let current = type else { return nil }
            switch classify(current) {
            case let .project(owner):
                type = propertyType(name, in: owner)
            case let .external(owner):
                type = owner.flatMap { propertyType(name, in: $0) } ?? .external
            case .unknown:
                return nil
            }
        }
        return type
    }

    /// A name's type as the code at `caller` sees it: a parameter or local of an enclosing function, a property of an
    /// enclosing type, or a top-level variable.
    private func variableType(_ name: String, from caller: Int, inferring: Bool) -> WrittenType? {
        var current: Int? = caller
        while let index = current {
            let declaration = declarations[index]
            if let written = declaration.localTypes[name] { return WrittenType(text: written, scope: index) }
            if let origin = declaration.localOrigins[name] {
                guard inferring, let value = valueType(origin.value, from: index, inferring: false) else { return nil }
                return origin.isElement ? elementType(value) : value
            }
            if let type = typeName(of: index), let found = propertyType(name, in: type) { return found }
            current = declaration.parent
        }
        return globals[name].flatMap { index in declarations[index].valueType.map { WrittenType(text: $0, scope: index) } }
    }

    /// The type of the property (or enum case) `name` of `type` or its nearest supertype that has it.
    private func propertyType(_ name: String, in type: String) -> WrittenType? {
        for candidate in [type] + supertypes(of: type) {
            for index in members[candidate] ?? [] where declarations[index].name == name {
                switch declarations[index].kind {
                case .property: return declarations[index].valueType.map { WrittenType(text: $0, scope: index) }
                case .case: return WrittenType(text: candidate, scope: nil)
                default: continue
                }
            }
        }
        return nil
    }

    // MARK: Lookup

    /// The type a type or extension declaration stands for.
    private func typeName(of index: Int) -> String? {
        let declaration = declarations[index]
        if declaration.kind == .extension { return declaration.name }
        return Self.typeKinds.contains(declaration.kind) ? declaration.qualifiedName : nil
    }

    private func enclosingType(of index: Int) -> String? {
        var current: Int? = index
        while let next = current {
            if let type = typeName(of: next) { return type }
            current = declarations[next].parent
        }
        return nil
    }

    /// Whether code in the declaration at `index` runs without an instance: inside a static member (or a local
    /// function of one).
    private func staticContext(of index: Int) -> Bool {
        var current: Int? = index
        while let next = current {
            let declaration = declarations[next]
            if let parent = declaration.parent, typeName(of: parent) != nil { return declaration.isStatic }
            current = declaration.parent
        }
        return false
    }

    /// A type name as written, resolved from inside `context` (`Node` inside `Graph` may be `Graph.Node`), if the
    /// project declares or extends it.
    private func resolveType(_ name: String, from context: String?) -> String? {
        var scopes = context.map { $0.split(separator: ".").map(String.init) } ?? []
        while true {
            let candidate = (scopes + [name]).joined(separator: ".")
            if types[candidate] != nil || members[candidate] != nil || inherited[candidate] != nil { return candidate }
            guard !scopes.isEmpty else { return nil }
            scopes.removeLast()
        }
    }

    /// The type's own supertypes and theirs, breadth first, without the type itself.
    private func supertypes(of type: String) -> [String] {
        var order: [String] = []
        var seen: Set<String> = [type]
        var queue = [type]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for written in inherited[current] ?? [] {
                guard let resolved = resolveType(Self.bareType(written), from: current), seen.insert(resolved).inserted else { continue }
                order.append(resolved)
                queue.append(resolved)
            }
        }
        return order
    }

    /// The member functions named by `call` in `type` (its body and extensions) or, failing that, in the nearest
    /// supertype that has them; only static or only instance ones when `isStatic` says which.
    private func memberLookup(_ call: SwiftCall, in type: String, isStatic: Bool?) -> [Int] {
        for candidate in [type] + supertypes(of: type) {
            let found = (members[candidate] ?? []).filter {
                declarations[$0].kind == .function && (isStatic == nil || declarations[$0].isStatic == isStatic) && fits(call, $0)
            }
            if !found.isEmpty { return Self.preferred(found, call, in: declarations) }
        }
        return []
    }

    private func initializers(_ call: SwiftCall, of type: String) -> [Int] {
        let found = (members[type] ?? []).filter { declarations[$0].kind == .initializer && fits(call, $0) }
        if !found.isEmpty { return Self.preferred(found, call, in: declarations) }
        if let declaration = types[type], declarations[declaration].kind != .protocol { return [declaration] }
        return []
    }

    /// A type name as the project declares or extends it, seen from inside `context`.
    func typeLookup(_ name: String, from context: String?) -> String? { resolveType(name, from: context) }

    /// The kind of a type the project declares.
    func projectTypeKind(_ name: String) -> SwiftDeclaration.Kind? { types[name].map { declarations[$0].kind } }

    static func bareTypeName(_ written: String) -> String { bareType(written) }

    /// `Equatable`, `Collection<Int>`, `@unchecked Sendable`, `any P` → the type's name.
    private static func bareType(_ written: String) -> String {
        let words = written.split(separator: " ").filter { !$0.hasPrefix("@") && $0 != "any" && $0 != "some" }
        let name = words.last.map(String.init) ?? written
        return String(name.prefix { $0 != "<" && $0 != "?" })
    }

    // MARK: Arguments

    private func fits(_ call: SwiftCall, _ index: Int) -> Bool {
        let declaration = declarations[index]
        guard declaration.baseName == call.name || (call.name == "init" && declaration.kind == .initializer) else { return false }
        return Self.accepts(declaration.parameters, labels: call.labels)
    }

    private func preferred(_ candidates: [Int], _ call: SwiftCall) -> [Int] { Self.preferred(candidates, call, in: declarations) }

    /// Among overloads of one scope that fit, the ones that leave the fewest defaulted parameters out: Swift ranks
    /// `f(a:)` above `f(a:b: = 0)` for `f(a: 1)`.
    private static func preferred(_ candidates: [Int], _ call: SwiftCall, in declarations: [SwiftDeclaration]) -> [Int] {
        guard candidates.count > 1 else { return candidates }
        let skipped = candidates.map { defaultsLeftOut(declarations[$0].parameters, labels: call.labels) ?? Int.max }
        let fewest = skipped.min() ?? 0
        return zip(candidates, skipped).filter { $0.1 == fewest }.map(\.0)
    }

    /// Whether arguments with these labels (`_` unlabeled, `*` an unlabeled trailing closure) fit the parameters.
    static func accepts(_ parameters: [SwiftParameter], labels: [String]) -> Bool {
        defaultsLeftOut(parameters, labels: labels) != nil
    }

    /// How many defaulted parameters the arguments leave to their default, or `nil` when they do not fit.
    static func defaultsLeftOut(_ parameters: [SwiftParameter], labels: [String]) -> Int? {
        var argument = 0
        var leftOut = 0
        for (index, parameter) in parameters.enumerated() {
            let label = argument < labels.count ? labels[argument] : nil
            if label == parameter.label {
                argument += 1
                if parameter.isVariadic {
                    while argument < labels.count, labels[argument] == "_" { argument += 1 }
                }
                continue
            }
            if label == "*", parameter.takesClosure {
                // A defaulted closure is skipped when a later closure has no default (SE-0286's forward scan).
                let laterRequiredClosure = parameters[(index + 1)...].contains { $0.takesClosure && !$0.hasDefault }
                if !(parameter.hasDefault && laterRequiredClosure) {
                    argument += 1
                    continue
                }
            }
            if parameter.hasDefault {
                leftOut += 1
                continue
            }
            if parameter.isVariadic { continue }
            return nil
        }
        return argument == labels.count ? leftOut : nil
    }
}

/// A conformance or inheritance written in an inheritance clause (`struct A: B`, `extension A: B`).
struct SwiftRelation: Equatable, Sendable {
    enum Kind: String, Sendable {
        /// To a protocol; also a protocol refining another, as the compiler reports it.
        case conforms
        /// A class's superclass.
        case inherits
    }

    let kind: Kind
    /// The qualified name of the type, or of the extended type for an extension.
    let source: String
    /// The project type's qualified name, or the name as written for a type from elsewhere (`Hashable`).
    let target: String
    let isProjectType: Bool
    /// The index, in the resolver's declarations, of the type or extension where it is written.
    let declaration: Int
    let path: String
    let line: Int
    let isConditional: Bool
}

/// What the compiler derives on its own for an enum.
struct SwiftEnumFacts: Equatable, Sendable {
    /// `enum A: UInt8`: the compiler adds `RawRepresentable`, `Equatable` and `Hashable`.
    var hasRawValue = false
    /// A case with associated values stops the automatic `Equatable` and `Hashable`.
    var hasPayloads = false
}

extension SwiftCallResolver {
    /// Raw-value types an enum's first inherited name may be.
    static let rawValueTypes: Set<String> = [
        "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "String", "Character", "Double", "Float", "Float80", "CGFloat", "Bool",
    ]
    /// Standard library protocols a class may list first without it being a superclass.
    static let knownProtocols: Set<String> = [
        "Sendable", "Equatable", "Hashable", "Comparable", "Identifiable", "CustomStringConvertible",
        "CustomDebugStringConvertible", "Encodable", "Decodable", "Codable", "Error", "CaseIterable", "RawRepresentable",
        "OptionSet", "SetAlgebra", "Sequence", "Collection", "IteratorProtocol", "BidirectionalCollection",
        "RandomAccessCollection", "MutableCollection", "RangeReplaceableCollection", "ExpressibleByArrayLiteral",
        "ExpressibleByIntegerLiteral", "ExpressibleByStringLiteral", "CustomReflectable", "BitwiseCopyable",
    ]

    /// Every conformance and inheritance the project writes, one per name in each inheritance clause. A raw value
    /// type (`enum A: UInt8`), `AnyObject` and suppressions (`~Copyable`) are no relation; `Codable` stands for
    /// `Encodable` and `Decodable`. Local types are left out, as the compiler leaves them out of its symbol graph.
    func relations() -> [SwiftRelation] {
        var relations: [SwiftRelation] = []
        for (index, declaration) in declarations.enumerated()
        where (Self.typeKinds.contains(declaration.kind) || declaration.kind == .extension) && !declaration.isLocal {
            let source = declaration.kind == .extension ? declaration.name : declaration.qualifiedName
            for (position, written) in declaration.inherited.enumerated() {
                let bare = Self.bareTypeName(written)
                guard !bare.isEmpty, !bare.hasPrefix("~"), bare != "AnyObject" else { continue }
                let resolved = typeLookup(bare, from: source)
                let targetKind = resolved.flatMap { projectTypeKind($0) }
                if declaration.kind == .enum, position == 0, targetKind == nil, Self.rawValueTypes.contains(bare) { continue }
                let isSuperclass = declaration.kind == .class && position == 0
                    && (targetKind == .class || (targetKind == nil && !Self.knownProtocols.contains(bare)))
                for target in bare == "Codable" && targetKind == nil ? ["Encodable", "Decodable"] : [resolved ?? bare] {
                    relations.append(SwiftRelation(
                        kind: isSuperclass ? .inherits : .conforms, source: source, target: target,
                        isProjectType: targetKind != nil, declaration: index, path: declaration.path, line: declaration.line,
                        isConditional: declaration.isConditional))
                }
            }
        }
        return relations
    }

    /// Raw values and payloads of every enum in the project, by qualified name.
    func enumFacts() -> [String: SwiftEnumFacts] {
        var facts: [String: SwiftEnumFacts] = [:]
        for declaration in declarations where declaration.kind == .enum && !declaration.isLocal {
            let first = declaration.inherited.first.map(Self.bareTypeName)
            facts[declaration.qualifiedName, default: SwiftEnumFacts()].hasRawValue = first.map(Self.rawValueTypes.contains) ?? false
        }
        for declaration in declarations where declaration.kind == .case && !declaration.inputs.isEmpty {
            if let container = declaration.container { facts[container, default: SwiftEnumFacts()].hasPayloads = true }
        }
        return facts
    }
}
