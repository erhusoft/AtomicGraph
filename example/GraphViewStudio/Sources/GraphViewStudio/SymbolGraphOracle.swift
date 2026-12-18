import Foundation

/// A symbol from the compiler's symbol graph (`swift package dump-symbol-graph`).
struct OracleSymbol: Equatable, Sendable {
    /// The scanner kind it corresponds to; `nil` for kinds the scanner does not report (macros).
    let kind: SwiftDeclaration.Kind?
    let rawKind: String
    /// `Type.member(label:)`, from the symbol's path components.
    let qualifiedName: String
    /// Relative to `Sources/`'s parent (`Sources/Module/File.swift`); `nil` when the compiler gives no location, as it
    /// does for private and fileprivate declarations and for implicit ones.
    let path: String?
    /// 1-based.
    let line: Int?
    let isStatic: Bool
    /// Copied into a type from a protocol extension or synthesized by the compiler; not written in that type.
    let isSynthesized: Bool
}

/// Compares the declaration scanner with the compiler's symbol graph.
enum SymbolGraphOracle {
    enum Reason: String, CaseIterable, Sendable {
        /// The compiler's: protocol extension members copied into conforming types, `!=` from `Equatable`…
        case synthesized
        /// The compiler's: a memberwise or default initializer of a type that declares none.
        case implicitInitializer
        /// The scanner's: the symbol graph is written without extension blocks.
        case extensionBlock
        /// The scanner's: local functions and types are not symbols.
        case local
        /// The scanner's: a declaration in an `#if` branch the compiler did not compile.
        case conditionalBranch
        /// The compiler's: deinitializers are not symbols.
        case deinitializer
    }

    struct Report: Equatable {
        var matched = 0
        /// In the symbol graph, not found by the scanner.
        var missing: [OracleSymbol] = []
        /// Found by the scanner, not in the symbol graph.
        var extra: [SwiftDeclaration] = []
        /// Found by both, one says `static` and the other does not.
        var staticMismatches: [SwiftDeclaration] = []
        /// Differences with a known reason, counted.
        var explained: [Reason: Int] = [:]

        var isClean: Bool { missing.isEmpty && extra.isEmpty && staticMismatches.isEmpty }

        var summary: String {
            "matched \(matched), missing \(missing.count), extra \(extra.count), static \(staticMismatches.count); explained: "
                + Reason.allCases.map { "\($0.rawValue) \(explained[$0, default: 0])" }.joined(separator: ", ")
        }

        /// One line per unexplained difference.
        var details: [String] {
            missing.map { "missing \($0.rawKind) \($0.qualifiedName) \($0.path ?? "(no location)"):\($0.line.map(String.init) ?? "-")" }
                + extra.map { "extra \($0.kind.rawValue) \($0.qualifiedName) \($0.path):\($0.line)" }
                + staticMismatches.map { "static? \($0.kind.rawValue) \($0.qualifiedName) \($0.path):\($0.line)" }
        }
    }

    // MARK: Reading

    private struct File: Decodable {
        struct Symbol: Decodable {
            struct Kind: Decodable { let identifier: String }
            struct Identifier: Decodable { let precise: String }
            struct Location: Decodable {
                struct Position: Decodable { let line: Int }
                let uri: String
                let position: Position
            }
            let kind: Kind
            let identifier: Identifier
            let pathComponents: [String]
            let location: Location?
        }
        struct Relationship: Decodable {
            let kind: String
            let source: String
            let target: String
            let targetFallback: String?
        }
        let symbols: [Symbol]
        var relationships: [Relationship]? = nil
    }

    /// Every `<module>.symbols.json` and `<module>@*.symbols.json` (extensions of other modules' types) in `directory`.
    static func symbols(directory: URL, module: String) throws -> [OracleSymbol] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0 == "\(module).symbols.json" || ($0.hasPrefix("\(module)@") && $0.hasSuffix(".symbols.json"))
        }
        guard !names.isEmpty else {
            throw GraphModelError.invalid("No symbol graph for \(module) in \(directory.path). Run `swift package dump-symbol-graph --minimum-access-level private`.")
        }
        return try names.sorted().flatMap { try symbols(from: Data(contentsOf: directory.appendingPathComponent($0))) }
    }

    static func symbols(from data: Data) throws -> [OracleSymbol] {
        try JSONDecoder().decode(File.self, from: data).symbols.map { symbol in
            let raw = symbol.kind.identifier.hasPrefix("swift.") ? String(symbol.kind.identifier.dropFirst(6)) : symbol.kind.identifier
            var path: String?
            if let uri = symbol.location?.uri {
                let file = (uri.hasPrefix("file://") ? String(uri.dropFirst(7)) : uri).removingPercentEncoding ?? uri
                if let range = file.range(of: "/Sources/", options: .backwards) {
                    path = String(file[file.index(after: range.lowerBound)...])
                } else {
                    path = file
                }
            }
            return OracleSymbol(kind: kind(raw), rawKind: raw, qualifiedName: symbol.pathComponents.joined(separator: "."),
                                path: path, line: symbol.location.map { $0.position.line + 1 },
                                isStatic: raw.hasPrefix("type."), isSynthesized: symbol.identifier.precise.contains("::SYNTHESIZED::"))
        }
    }

    private static func kind(_ raw: String) -> SwiftDeclaration.Kind? {
        switch raw {
        case "class": .class
        case "struct": .struct
        case "enum": .enum
        case "protocol": .protocol
        case "actor": .actor
        case "typealias": .typealias
        case "associatedtype": .associatedtype
        case "enum.case": .case
        case "func", "func.op", "method", "type.method": .function
        case "init": .initializer
        case "deinit": .deinit
        case "subscript", "type.subscript": .subscript
        case "property", "type.property", "var": .property
        default: nil
        }
    }

    // MARK: Comparing

    /// Enum cases are compared without their labels: the compiler writes `diagonal(_:)`, the scanner `diagonal`.
    private static func key(_ kind: SwiftDeclaration.Kind, _ name: String) -> String {
        guard kind == .case, let open = name.lastIndex(of: "("), name.hasSuffix(")"),
              !name[name.index(after: open)...].contains(".") else { return "\(kind.rawValue) \(name)" }
        return "\(kind.rawValue) \(name[..<open])"
    }

    static func compare(declarations: [SwiftDeclaration], oracle: [OracleSymbol]) -> Report {
        var report = Report()
        var candidates: [SwiftDeclaration] = []
        for declaration in declarations {
            if declaration.kind == .extension {
                report.explained[.extensionBlock, default: 0] += 1
            } else if declaration.kind == .deinit {
                report.explained[.deinitializer, default: 0] += 1
            } else if declaration.isLocal {
                report.explained[.local, default: 0] += 1
            } else {
                candidates.append(declaration)
            }
        }
        // Unmatched scanner declarations, by place and by name; matching removes from both.
        var used = [Bool](repeating: false, count: candidates.count)
        var byPlace: [String: [Int]] = [:]
        var byName: [String: [Int]] = [:]
        for (index, declaration) in candidates.enumerated() {
            let name = key(declaration.kind, declaration.qualifiedName)
            byPlace["\(declaration.path):\(declaration.line) \(name)", default: []].append(index)
            byName[name, default: []].append(index)
        }
        func take(_ list: [Int]?) -> Int? { list?.first { !used[$0] } }
        func match(_ symbol: OracleSymbol, _ index: Int) {
            used[index] = true
            report.matched += 1
            if symbol.kind != .case, symbol.rawKind != "func.op", symbol.isStatic != candidates[index].isStatic {
                report.staticMismatches.append(candidates[index])
            }
        }

        // With a location: same file, line and name. Without one: the same name anywhere.
        var unmatched: [OracleSymbol] = []
        let relevant = oracle.filter { symbol in
            if symbol.isSynthesized { report.explained[.synthesized, default: 0] += 1 }
            return !symbol.isSynthesized && symbol.kind != nil
        }
        for symbol in relevant {
            guard let kind = symbol.kind else { continue }
            let name = key(kind, symbol.qualifiedName)
            if let path = symbol.path, let line = symbol.line, let index = take(byPlace["\(path):\(line) \(name)"]) {
                match(symbol, index)
            } else {
                unmatched.append(symbol)
            }
        }
        for symbol in unmatched {
            guard let kind = symbol.kind else { continue }
            if symbol.path == nil, let index = take(byName[key(kind, symbol.qualifiedName)]) {
                match(symbol, index)
            } else if symbol.path == nil, kind == .initializer, isImplicitInitializer(symbol, candidates) {
                report.explained[.implicitInitializer, default: 0] += 1
            } else {
                report.missing.append(symbol)
            }
        }
        for (index, declaration) in candidates.enumerated() where !used[index] {
            if declaration.isConditional {
                report.explained[.conditionalBranch, default: 0] += 1
            } else {
                report.extra.append(declaration)
            }
        }
        return report
    }

    /// An initializer the compiler reports without a location for a type whose own body declares none (initializers
    /// in extensions keep the memberwise one).
    private static func isImplicitInitializer(_ symbol: OracleSymbol, _ declarations: [SwiftDeclaration]) -> Bool {
        guard let dot = symbol.qualifiedName.range(of: ".init", options: .backwards) else { return false }
        let type = String(symbol.qualifiedName[..<dot.lowerBound])
        return !declarations.contains { $0.kind == .initializer && $0.container == type && !$0.isInExtension }
    }
}

/// A `conformsTo` or `inheritsFrom` relationship of the compiler's symbol graph, by qualified names. A target from
/// another module is named without its module (`Swift.Hashable` → `Hashable`).
struct OracleRelation: Equatable, Hashable, Sendable {
    let kind: SwiftRelation.Kind
    let source: String
    let target: String
}

extension SymbolGraphOracle {
    /// Why the compiler reports a relation no inheritance clause writes.
    enum RelationReason: String, CaseIterable, Sendable {
        /// Follows from a written one: `Solid: Shape` and `Shape: Sendable` give `Solid: Sendable`; `OptionSet` brings
        /// `SetAlgebra`, `Hashable` brings `Equatable`.
        case implied
        /// Inferred for every type that qualifies: `Sendable`, `BitwiseCopyable`, `Copyable`, `Escapable`.
        case inferred
        /// An enum's own: `RawRepresentable` for a raw value, `Equatable` and `Hashable` without payloads.
        case automaticEnum
        /// Written in an inactive `#if` branch (scanner side).
        case conditionalBranch
    }

    struct RelationReport: Equatable {
        var matched = 0
        var missing: [OracleRelation] = []
        var extra: [SwiftRelation] = []
        var explained: [RelationReason: Int] = [:]

        var isClean: Bool { missing.isEmpty && extra.isEmpty }

        var summary: String {
            let reasons = RelationReason.allCases.compactMap { reason in explained[reason].map { "\(reason.rawValue) \($0)" } }
            return "matched \(matched), missing \(missing.count), extra \(extra.count); explained: " + reasons.joined(separator: ", ")
        }

        var details: [String] {
            missing.map { "missing \($0.source) \($0.kind.rawValue) \($0.target)" }
                + extra.map { "extra \($0.source) \($0.kind.rawValue) \($0.target) (\($0.path):\($0.line))" }
        }
    }

    static let inferredProtocols: Set<String> = ["Sendable", "SendableMetatype", "BitwiseCopyable", "Copyable", "Escapable"]

    /// What a standard library protocol refines.
    static let standardRefinements: [String: [String]] = [
        "OptionSet": ["SetAlgebra", "RawRepresentable"], "SetAlgebra": ["Equatable", "ExpressibleByArrayLiteral"],
        "Hashable": ["Equatable"], "Comparable": ["Equatable"], "Strideable": ["Comparable"], "Error": ["Sendable"],
        "Sendable": ["SendableMetatype"], "Collection": ["Sequence"], "BidirectionalCollection": ["Collection"],
        "RandomAccessCollection": ["BidirectionalCollection"], "MutableCollection": ["Collection"],
        "RangeReplaceableCollection": ["Collection"],
    ]

    static func relations(directory: URL, module: String) throws -> [OracleRelation] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0 == "\(module).symbols.json" || ($0.hasPrefix("\(module)@") && $0.hasSuffix(".symbols.json"))
        }
        guard !names.isEmpty else { throw GraphModelError.invalid("No symbol graph for \(module) in \(directory.path).") }
        return try relations(from: names.sorted().map { try Data(contentsOf: directory.appendingPathComponent($0)) })
    }

    static func relations(from data: Data) throws -> [OracleRelation] { try relations(from: [data]) }

    /// Several files at once: a relationship may name a symbol another file declares.
    static func relations(from files: [Data]) throws -> [OracleRelation] {
        let decoded = try files.map { try JSONDecoder().decode(File.self, from: $0) }
        var names: [String: String] = [:]
        for file in decoded {
            for symbol in file.symbols { names[symbol.identifier.precise] = symbol.pathComponents.joined(separator: ".") }
        }
        var relations: [OracleRelation] = []
        for relationship in decoded.flatMap({ $0.relationships ?? [] }) {
            let kind: SwiftRelation.Kind
            switch relationship.kind {
            case "conformsTo": kind = .conforms
            case "inheritsFrom": kind = .inherits
            default: continue
            }
            guard let source = names[relationship.source] else { continue }
            let target: String
            if let name = names[relationship.target] {
                target = name
            } else if let fallback = relationship.targetFallback {
                let parts = fallback.split(separator: ".")
                target = parts.count > 1 ? parts.dropFirst().joined(separator: ".") : fallback
            } else {
                continue
            }
            relations.append(OracleRelation(kind: kind, source: source, target: target))
        }
        return relations
    }

    /// Every written relation must be the compiler's, and every relation of the compiler must be written or have a
    /// reason it is not.
    static func compare(relations: [SwiftRelation], enums: [String: SwiftEnumFacts], oracle: [OracleRelation]) -> RelationReport {
        var report = RelationReport()
        let reported = Set(oracle)
        var written = Set<OracleRelation>()
        for relation in relations {
            let key = OracleRelation(kind: relation.kind, source: relation.source, target: relation.target)
            guard written.insert(key).inserted else { continue }
            if reported.contains(key) {
                report.matched += 1
            } else if relation.isConditional {
                report.explained[.conditionalBranch, default: 0] += 1
            } else {
                report.extra.append(relation)
            }
        }
        // What each written relation implies, through the project's protocols, superclasses and the standard library.
        var direct: [String: [String]] = [:]
        for relation in written { direct[relation.source, default: []].append(relation.target) }
        func implied(by source: String) -> Set<String> {
            var seen = Set<String>()
            var queue = direct[source] ?? []
            var head = 0
            while head < queue.count {
                let target = queue[head]
                head += 1
                guard seen.insert(target).inserted else { continue }
                queue += direct[target] ?? []
                queue += standardRefinements[target] ?? []
            }
            return seen
        }
        var closures: [String: Set<String>] = [:]
        for relation in Set(oracle) where !written.contains(relation) {
            let facts = enums[relation.source]
            if closures[relation.source] == nil { closures[relation.source] = implied(by: relation.source) }
            if closures[relation.source]?.contains(relation.target) == true {
                report.explained[.implied, default: 0] += 1
            } else if inferredProtocols.contains(relation.target) {
                report.explained[.inferred, default: 0] += 1
            } else if let facts, relation.target == "RawRepresentable" && facts.hasRawValue
                        || ["Equatable", "Hashable"].contains(relation.target) && (facts.hasRawValue || !facts.hasPayloads) {
                report.explained[.automaticEnum, default: 0] += 1
            } else {
                report.missing.append(relation)
            }
        }
        report.missing.sort { ($0.source, $0.target) < ($1.source, $1.target) }
        report.extra.sort { ($0.path, $0.line, $0.target) < ($1.path, $1.line, $1.target) }
        return report
    }
}
