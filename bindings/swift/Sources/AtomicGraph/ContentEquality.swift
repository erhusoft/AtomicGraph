// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  ContentEquality.swift
//  Created by erhusoft on 2026-12-22.

import Foundation

/// An object that only holds a value, and is as good as another one with an equal value.
///
/// Objects are compared by identity otherwise.
public protocol ComparedByContent: AnyObject {
    /// What is compared in place of the object. `nil` while it holds nothing yet, which is as good as anything: such an
    /// object is to take the place of the one before it.
    var comparedContent: Any? { get }
}

/// Whether two values can stand for each other: equal, when they have an `==`, or holding the same.
///
/// It is what decides whether a rule that ran again changed anything.
public func haveSameContent<Value>(_ lhs: Value, _ rhs: Value) -> Bool {
    withUnsafePointer(to: lhs) { lhs in
        withUnsafePointer(to: rhs) { rhs in ContentEquality.areEqual(Value.self, lhs, rhs) }
    }
}

/// Compares values by what they hold, as the native graph does with the layout of their type: each stored property with
/// its own `==` when it has one, objects by identity, and closures by their function and what they captured. The bytes
/// between the properties count for nothing.
///
/// What cannot be looked into counts as different unless its bytes are the same.
enum ContentEquality {
    /// How far a comparison goes.
    struct Reach {
        /// Whether to look also where the native graph does not, and so to find as good what it takes for a change: the
        /// elements of an array without an `==`, an error or a value of a parameterized protocol, and the closures that a
        /// closure captured.
        var isWide: Bool
        /// Whether a type that is compared for the first time is described at once. Otherwise that time its bytes count.
        var isAtOnce: Bool

        /// What decides whether a value of a graph changed.
        static let graph = Reach(isWide: true, isAtOnce: ContentShape.areDescribedAtOnce)
    }

    static func areEqual<T>(_ type: T.Type, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer,
                            mode: ComparisonMode = .equatableUnlessPOD,
                            reach: Reach = Reach(isWide: true, isAtOnce: true)) -> Bool {
        guard let shape = ContentShape.described(type, mode, atOnce: reach.isAtOnce) else {
            return memcmp(lhs, rhs, MemoryLayout<T>.size) == 0
        }
        return areEqual(shape, lhs, rhs, reach)
    }

    /// Whether two values have the same in some of their bytes: each property that is all in them by its own `==` when it
    /// has one, as in the whole, and what is there of the others by its bytes.
    static func areEqual(_ shape: ContentShape, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, in range: Range<Int>,
                         _ reach: Reach) -> Bool {
        if range.contains(0..<shape.size) { return areEqual(shape, lhs, rhs, reach) }
        guard case .fields(let fields) = shape.kind else {
            return memcmp(lhs + range.lowerBound, rhs + range.lowerBound, range.count) == 0
        }
        return fields.allSatisfy { field in
            let part = (field.offset..<field.offset + field.size).clamped(to: range)
            guard !part.isEmpty else { return true }
            if part.count == field.size {
                return areEqual(field.shape, lhs + field.offset, rhs + field.offset, reach)
            }
            return memcmp(lhs + part.lowerBound, rhs + part.lowerBound, part.count) == 0
        }
    }

    static func areEqual(_ shape: ContentShape, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer,
                         _ reach: Reach) -> Bool {
        if shape.isDecidedByBytes, memcmp(lhs, rhs, shape.size) == 0 { return true }
        switch shape.kind {
        case .bytes: return false
        case .equatable(let isEqual): return isEqual(lhs, rhs)
        default: break
        }
        // Values nest as deep as the views do, so they wait here and not in the native stack.
        var pending: [(ContentShape, UnsafeRawPointer, UnsafeRawPointer)] = []
        pending.reserveCapacity(24)
        pending.append((shape, lhs, rhs))
        // Copies taken out of existentials and enums, alive while they are looked at.
        var copies: [AnyObject] = []

        /// Compares what two existentials hold, also when that is inside of another existential.
        func add(_ lhs: Any, _ rhs: Any, _ mode: ComparisonMode) -> Bool {
            func open<T>(_: T.Type) -> Bool {
                guard let lhs = lhs as? T, let rhs = rhs as? T else { return false }
                let copy = Copies(lhs, rhs)
                guard let shape = ContentShape.described(T.self, mode, atOnce: reach.isAtOnce) else {
                    return memcmp(copy.lhs, copy.rhs, MemoryLayout<T>.size) == 0
                }
                copies.append(copy)
                pending.append((shape, copy.lhs, copy.rhs))
                return true
            }
            let type = type(of: lhs)
            return type == Swift.type(of: rhs) && _openExistential(type, do: open)
        }

        while let (shape, lhs, rhs) = pending.popLast() {
            let areSame = memcmp(lhs, rhs, shape.size) == 0
            if areSame, shape.isDecidedByBytes { continue }
            switch shape.kind {
            case .bytes:
                return false
            case .equatable(let isEqual):
                guard isEqual(lhs, rhs) else { return false }
            case .fields(let fields):
                // One at a time in its place, as most are done with here and need no copy of what describes them.
                for index in fields.indices where !(areSame && fields[index].isDecidedByBytes) {
                    let (lhs, rhs) = (lhs + fields[index].offset, rhs + fields[index].offset)
                    if fields[index].isDecidedByBytes, memcmp(lhs, rhs, fields[index].size) == 0 { continue }
                    if fields[index].isBytes { return false }
                    if let isEqual = fields[index].isEqual {
                        guard isEqual(lhs, rhs) else { return false }
                    } else {
                        pending.append((fields[index].shape, lhs, rhs))
                    }
                }
            case .optional(let isNil, let wrapped):
                switch (isNil(lhs), isNil(rhs)) {
                case (true, true): continue
                case (false, false): pending.append((wrapped, lhs, rhs))
                default: return false
                }
            case .array(let elements):
                guard reach.isWide,
                      let (element, stride, count, first, second) = elements(lhs, rhs) else { return false }
                for index in 0..<count {
                    pending.append((element, first + index * stride, second + index * stride))
                }
            case .cases(let cases):
                let (first, second) = (cases.tag(of: lhs), cases.tag(of: rhs))
                guard first == second else { return false }
                // One without a value is all in its tag.
                guard first < cases.payloads.count else { continue }
                if cases.payloads.count == 1 {
                    // The only value of an enum is where the enum is.
                    pending.append((cases.payloads[0], lhs, rhs))
                } else {
                    let payload = Payloads(cases, lhs, rhs)
                    copies.append(payload)
                    pending.append((cases.payloads[first], payload.lhs, payload.rhs))
                }
            case .existential(let load, let isPlain):
                if shape.hasPlaceForValue,
                   ContentShape.haveSameBytes(insideOf: lhs, rhs, shape.mode, atOnce: reach.isAtOnce) { continue }
                guard shape.mode != .bitwise, reach.isWide || isPlain,
                      add(load(lhs), load(rhs), shape.mode) else { return false }
            case .payload(let load):
                guard let first = Mirror(reflecting: load(lhs)).children.first,
                      let second = Mirror(reflecting: load(rhs)).children.first,
                      first.label == second.label, add(first.value, second.value, shape.mode) else { return false }
            case .content(let load):
                guard let first = load(lhs), let second = load(rhs) else { continue }
                guard add(first, second, shape.mode) else { return false }
            case .closure:
                guard lhs.load(as: UInt.self) == rhs.load(as: UInt.self) else { return false }
                let word = MemoryLayout<UInt>.size
                guard let first = lhs.load(fromByteOffset: word, as: UnsafeRawPointer?.self),
                      let second = rhs.load(fromByteOffset: word, as: UnsafeRawPointer?.self) else { return false }
                if first == second { continue }
                guard let captures = ClosureCaptures.fields(of: first, and: second, shape.mode, atOnce: reach.isAtOnce)
                else { return false }
                for field in captures {
                    let (first, second) = (first + field.offset, second + field.offset)
                    if case .closure = field.shape.kind, !reach.isWide {
                        guard memcmp(first, second, field.shape.size) == 0 else { return false }
                    } else {
                        pending.append((field.shape, first, second))
                    }
                }
            }
        }
        return true
    }

    /// Two values of the same type kept in memory.
    private final class Copies<T> {
        private let values = UnsafeMutablePointer<T>.allocate(capacity: 2)
        var lhs: UnsafeRawPointer { UnsafeRawPointer(values) }
        var rhs: UnsafeRawPointer { UnsafeRawPointer(values + 1) }

        init(_ lhs: T, _ rhs: T) {
            values.initialize(to: lhs)
            (values + 1).initialize(to: rhs)
        }

        deinit {
            values.deinitialize(count: 2)
            values.deallocate()
        }
    }
}

/// The values inside of two enums, whose place may keep part of the tag. They are not owned: the enums keep them.
private final class Payloads {
    let lhs: UnsafeRawPointer
    let rhs: UnsafeRawPointer

    init(_ cases: EnumCases, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer) {
        let stride = max(1, cases.stride)
        let values = UnsafeMutableRawPointer.allocate(byteCount: 2 * stride, alignment: cases.alignment)
        values.copyMemory(from: lhs, byteCount: cases.size)
        (values + stride).copyMemory(from: rhs, byteCount: cases.size)
        cases.project(values)
        cases.project(values + stride)
        self.lhs = UnsafeRawPointer(values)
        self.rhs = UnsafeRawPointer(values + stride)
    }

    deinit { UnsafeMutableRawPointer(mutating: lhs).deallocate() }
}

/// The cases of an enum, as the runtime describes them. `Mirror` finds the same, and copies the value and looks for its
/// type by name each time.
struct EnumCases {
    /// How the value of each case is compared, for those that have one: their tags come first.
    let payloads: [ContentShape]
    let size: Int
    let stride: Int
    let alignment: Int
    private let type: UnsafeRawPointer
    private let getTag: @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UInt32
    private let projectValue: @convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void

    func tag(of value: UnsafeRawPointer) -> Int { Int(getTag(value, type)) }

    /// Leaves in the place of an enum the value of its case.
    func project(_ value: UnsafeMutableRawPointer) { projectValue(value, type) }

    /// `nil` for the enums that cannot be described this way.
    init?<T>(_: T.Type, _ mode: ComparisonMode) {
        #if canImport(Darwin) && !arch(arm64e)
        let word = MemoryLayout<UInt>.size
        type = unsafeBitCast(T.self as Any.Type, to: UnsafeRawPointer.self)
        size = MemoryLayout<T>.size
        stride = MemoryLayout<T>.stride
        alignment = MemoryLayout<T>.alignment
        // The witnesses of the type, before its metadata: eight functions, the size, the stride and the flags, and then
        // those of an enum.
        guard let witnesses = type.load(fromByteOffset: -word, as: UnsafeRawPointer?.self) else { return nil }
        let isNotBitwiseTakable: UInt32 = 0x0010_0000, hasEnumWitnesses: UInt32 = 0x0020_0000
        let flags = witnesses.load(fromByteOffset: 10 * word, as: UInt32.self)
        guard flags & isNotBitwiseTakable == 0, flags & hasEnumWitnesses != 0,
              let getTag = witnesses.load(fromByteOffset: 11 * word, as: UnsafeRawPointer?.self),
              let project = witnesses.load(fromByteOffset: 12 * word, as: UnsafeRawPointer?.self),
              // A type keeps its description after its kind, and then its generic arguments.
              let description = type.load(fromByteOffset: word, as: UnsafeRawPointer?.self) else { return nil }
        self.getTag = unsafeBitCast(getTag, to: (@convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> UInt32).self)
        projectValue = unsafeBitCast(
            project, to: (@convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void).self)
        let count = Int(description.load(fromByteOffset: 20, as: UInt32.self) & 0xFF_FFFF)
        let toFields = Int(description.load(fromByteOffset: 16, as: Int32.self))
        guard toFields != 0 else { return nil }
        let fields = description + 16 + toFields
        guard Int(fields.load(fromByteOffset: 12, as: UInt32.self)) >= count else { return nil }
        var payloads: [ContentShape] = []
        for index in 0..<count {
            let record = fields + 16 + 12 * index
            let toName = Int(record.load(fromByteOffset: 4, as: Int32.self))
            let isIndirect = record.load(as: UInt32.self) & 1 != 0
            guard !isIndirect, toName != 0 else { return nil }
            let name = record + 4 + toName
            guard let payload = _getTypeByMangledNameInContext(
                name.assumingMemoryBound(to: UInt8.self), UInt(MangledName.length(of: name)),
                genericContext: description, genericArguments: type + 2 * word) else { return nil }
            payloads.append(.of(payload, mode))
        }
        self.payloads = payloads
        #else
        return nil
        #endif
    }
}

/// How the values of a type are compared in one mode.
final class ContentShape: @unchecked Sendable {
    struct Field {
        let offset: Int
        let shape: ContentShape
        // Of the shape, at hand.
        let size: Int
        let isDecidedByBytes: Bool
        let isBytes: Bool
        let isEqual: ((UnsafeRawPointer, UnsafeRawPointer) -> Bool)?

        init(offset: Int, shape: ContentShape) {
            self.offset = offset
            self.shape = shape
            size = shape.size
            isDecidedByBytes = shape.isDecidedByBytes
            // One that is not done yet is that of an array of what this is a field of.
            if case .bytes = shape.kind { isBytes = shape.isDone } else { isBytes = false }
            if case .equatable(let isEqual) = shape.kind { self.isEqual = isEqual } else { isEqual = nil }
        }
    }

    enum Kind {
        /// Different bytes are different values.
        case bytes
        case equatable((UnsafeRawPointer, UnsafeRawPointer) -> Bool)
        case fields([Field])
        case optional(isNil: (UnsafeRawPointer) -> Bool, wrapped: ContentShape)
        /// The shape of the elements, their stride, their count and where both arrays have them. `nil` when the arrays
        /// have different counts.
        case array((UnsafeRawPointer, UnsafeRawPointer)
            -> (ContentShape, stride: Int, count: Int, UnsafeRawPointer, UnsafeRawPointer)?)
        /// Whether it is a plain one, which the native graph also looks into, and not an error or of a parameterized
        /// protocol.
        case existential((UnsafeRawPointer) -> Any, isPlain: Bool)
        case cases(EnumCases)
        /// An enum, looked into by reflection.
        case payload((UnsafeRawPointer) -> Any)
        /// What an object holds. `nil` while it holds nothing.
        case content((UnsafeRawPointer) -> Any?)
        case closure
    }

    let size: Int
    let mode: ComparisonMode
    private(set) var kind: Kind
    /// Whether `kind` is known. A type may have others inside that have it again.
    private(set) var isDone = true
    /// Whether this is an existential with a place for a value of any type.
    private(set) var hasPlaceForValue = false
    /// Whether two values with the same bytes are the same without looking further. An `==` may say that a value is not
    /// equal to itself, as that of a number that is not one.
    private(set) var isDecidedByBytes = true

    private init(size: Int, mode: ComparisonMode, kind: Kind) {
        self.size = size
        self.mode = mode
        self.kind = kind
    }

    private struct Key: Hashable {
        let type: ObjectIdentifier
        let mode: ComparisonMode
    }

    private static let lock = NSRecursiveLock()
    private nonisolated(unsafe) static var known: [Key: ContentShape] = [:]

    /// Whether no value of a graph is ever compared by its bytes for being the first of its type.
    ///
    /// The native graph describes a type away from its own thread, and compares by bytes until it is done, so there the
    /// first values of a type that differ only in where they keep the same make their readers run once in a program.
    /// `AG_ASYNC_LAYOUTS=0` makes it wait instead, as `ATG_ASYNC_LAYOUTS=0` does here.
    static let areDescribedAtOnce = getenv("ATG_ASYNC_LAYOUTS").map { String(cString: $0) == "0" } ?? false

    static func closure(_ mode: ComparisonMode) -> ContentShape {
        ContentShape(size: 2 * MemoryLayout<UInt>.size, mode: mode, kind: .closure)
    }

    /// `nil` when nobody had asked for it or for a type that has it: from then on it is described.
    static func described(_ type: Any.Type, _ mode: ComparisonMode, atOnce: Bool) -> ContentShape? {
        lock.lock()
        defer { lock.unlock() }
        if let shape = known[Key(type: ObjectIdentifier(type), mode: mode)] { return shape }
        let shape = of(type, mode)
        return atOnce ? shape : nil
    }

    static func of(_ type: Any.Type, _ mode: ComparisonMode) -> ContentShape {
        lock.lock()
        defer { lock.unlock() }
        if let shape = known[Key(type: ObjectIdentifier(type), mode: mode)] { return shape }
        func open<T>(_ type: T.Type) -> ContentShape { make(type, mode) }
        return _openExistential(type, do: open)
    }

    private static func make<T>(_ type: T.Type, _ mode: ComparisonMode) -> ContentShape {
        let shape = ContentShape(size: MemoryLayout<T>.size, mode: mode, kind: .bytes)
        known[Key(type: ObjectIdentifier(type), mode: mode)] = shape
        shape.isDone = false
        shape.kind = kind(of: type, mode)
        shape.isDone = true
        if case .existential = shape.kind { shape.hasPlaceForValue = hasPlaceForValue(type) }
        shape.isDecidedByBytes = switch shape.kind {
        // The same storage or box is the same value, whatever it has.
        case .bytes, .array, .payload, .content, .closure: true
        case .equatable: type is any ArrayValue.Type || equalWithTheSameBytes.contains(ObjectIdentifier(type))
        case .fields(let fields): fields.allSatisfy(\.isDecidedByBytes)
        case .optional(_, let wrapped): wrapped.isDecidedByBytes
        case .cases(let cases): cases.payloads.allSatisfy(\.isDecidedByBytes)
        case .existential: !shape.hasPlaceForValue
        }
        return shape
    }

    /// Whether an existential has a place for a value and then its type. That of an error or of a class only has an object
    /// and what it does. One of a parameterized protocol is not asked, and counts as those.
    private static func hasPlaceForValue(_ existential: Any.Type) -> Bool {
        guard metadataKind(existential) == .existential else { return false }
        // Its flags are after its kind: whether it takes values of any type, and which of the protocols known to the
        // runtime it is.
        let flags = unsafeBitCast(existential, to: UnsafeRawPointer.self)
            .load(fromByteOffset: MemoryLayout<UInt>.size, as: UInt32.self)
        return flags & 0x8000_0000 != 0 && flags & 0x3F00_0000 == 0
    }

    /// Whether two existentials with a place for a value have the same one, as far as the bytes can tell. What is left
    /// over of that place may have anything.
    static func haveSameBytes(insideOf lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, _ mode: ComparisonMode,
                              atOnce: Bool) -> Bool {
        let place = 3 * MemoryLayout<UInt>.size
        let type = lhs.load(fromByteOffset: place, as: Any.Type.self)
        guard type == rhs.load(fromByteOffset: place, as: Any.Type.self) else { return false }
        func size<T>(of _: T.Type) -> Int { MemoryLayout<T>.size }
        let size = _openExistential(type, do: size)
        // A bigger value is in a box of its own, and the place has where that is.
        if size > place { return lhs.load(as: UInt.self) == rhs.load(as: UInt.self) }
        // A type that nobody asked for is still to be described by who looks into the value.
        guard memcmp(lhs, rhs, size) == 0, let shape = atOnce ? of(type, mode) : alreadyDescribed(type, mode) else {
            return false
        }
        return shape.isDecidedByBytes
    }

    private static func alreadyDescribed(_ type: Any.Type, _ mode: ComparisonMode) -> ContentShape? {
        lock.lock()
        defer { lock.unlock() }
        return known[Key(type: ObjectIdentifier(type), mode: mode)]
    }

    /// Whose `==` is that of their bytes.
    private static let equalByBytes: Set<ObjectIdentifier> = Set(([
        Int.self, Int8.self, Int16.self, Int32.self, Int64.self, UInt.self, UInt8.self, UInt16.self, UInt32.self,
        UInt64.self, Bool.self, ObjectIdentifier.self, UnsafeRawPointer.self, UnsafeMutableRawPointer.self,
        OpaquePointer.self
    ] as [Any.Type]).map { ObjectIdentifier($0) })

    /// Whose `==` finds a value equal to itself.
    private static let equalWithTheSameBytes: Set<ObjectIdentifier> = Set(([
        String.self, Substring.self, Character.self, AttributedString.self, URL.self, Data.self, UUID.self
    ] as [Any.Type]).map { ObjectIdentifier($0) })

    private static func kind<T>(of type: T.Type, _ mode: ComparisonMode) -> Kind {
        if MemoryLayout<T>.size == 0 || equalByBytes.contains(ObjectIdentifier(type)) { return .bytes }
        let metadataKind = metadataKind(type)
        // An object of Objective-C is itself, whatever it takes for equal.
        if mode == .equatableAlways || mode == .equatableUnlessPOD && !_isPOD(type),
           !(metadataKind == .objectType && type is NSObject.Type), let equatable = type as? any Equatable.Type {
            return equality(of: equatable)
        }
        if let optional = type as? any OptionalValue.Type { return optional.contentKind(mode) }
        let hasEquality = mode == .equatableUnlessPOD || mode == .equatableAlways
        if let array = type as? any ArrayValue.Type { return hasEquality ? array.contentKind(mode) : .bytes }
        switch metadataKind {
        case .structure, .tuple:
            return fields(of: type, mode)
        case .enumeration:
            if let cases = EnumCases(type, mode) { return cases.payloads.isEmpty ? .bytes : .cases(cases) }
            // The values that are in a box of their own are only followed there.
            if _isPOD(type) || mode == .bitwise { return .bytes }
            return .payload { $0.assumingMemoryBound(to: T.self).pointee }
        case .existential, .extendedExistential:
            // One that only takes objects may hold one compared by its content.
            return .existential({ $0.assumingMemoryBound(to: T.self).pointee },
                                isPlain: metadataKind == .existential && type != (any Error).self)
        case .function:
            return hasEquality && MemoryLayout<T>.size == 2 * MemoryLayout<UInt>.size ? .closure : .bytes
        case .objectType:
            guard hasEquality, let object = type as? any ComparedByContent.Type else { return .bytes }
            return content(of: object)
        case .other:
            return .bytes
        }
    }

    /// Whether a type is that of an object of any class that does something, with nothing else.
    fileprivate static func isObjectExistential<T>(_ type: T.Type) -> Bool {
        MemoryLayout<T>.size == MemoryLayout<UInt>.size
            && [.existential, .extendedExistential].contains(metadataKind(type))
    }

    private static func content<C: ComparedByContent>(of _: C.Type) -> Kind {
        .content { $0.assumingMemoryBound(to: C.self).pointee.comparedContent }
    }

    private static func equality<E: Equatable>(of _: E.Type) -> Kind {
        .equatable { $0.assumingMemoryBound(to: E.self).pointee == $1.assumingMemoryBound(to: E.self).pointee }
    }

    /// The stored properties of a structure or the elements of a tuple, with those of the structures among them in their
    /// place, and those that go by their bytes and are next to each other as one.
    private static func fields<T>(of type: T.Type, _ mode: ComparisonMode) -> Kind {
        let size = MemoryLayout<T>.size
        // Swift does not tell of everything that a structure of C has.
        guard let stored = fields(of: type), !stored.isEmpty, !_typeName(type, qualified: true).hasPrefix("__C.") else {
            return .bytes
        }
        var fields: [Field] = []
        func add(_ field: Field) {
            if let last = fields.last, field.isBytes, last.isBytes, last.offset + last.size == field.offset {
                fields[fields.count - 1] = bytes(at: last.offset, last.size + field.size)
            } else if field.size > 0 {
                fields.append(field)
            }
        }
        func bytes(at offset: Int, _ size: Int) -> Field {
            Field(offset: offset, shape: ContentShape(size: size, mode: mode, kind: .bytes))
        }
        for (index, field) in stored.enumerated() {
            let end = index + 1 < stored.count ? stored[index + 1].offset : size
            if !field.isStrong {
                // A weak or unowned reference is not stored as its type is.
                add(bytes(at: field.offset, MemoryLayout<UInt>.size))
            } else if field.type == Void.self {
                // The runtime also says so of a type that it cannot find.
                add(bytes(at: field.offset, end - field.offset))
            } else {
                let shape = of(field.type, mode)
                if case .fields(let inner) = shape.kind {
                    for one in inner { add(Field(offset: field.offset + one.offset, shape: one.shape)) }
                } else {
                    add(Field(offset: field.offset, shape: shape))
                }
            }
        }
        if fields.count == 1, fields[0].isBytes, fields[0].size == size { return .bytes }
        return .fields(fields)
    }

    // MARK: - The runtime's description of a type

    private enum MetadataKind {
        case objectType, structure, enumeration, tuple, function, existential, extendedExistential, other
    }

    private static func metadataKind(_ type: Any.Type) -> MetadataKind {
        switch getMetadataKind(type) {
        case 0x200: .structure
        case 0x201: .enumeration
        case 0x301: .tuple
        case 0x302: .function
        case 0x303: .existential
        case 0x307: .extendedExistential
        // Classes made by Swift are 0, and those of Objective-C the address of their class.
        case 0, 0x305, 0x800...: .objectType
        default: .other
        }
    }

    static func fields(of type: Any.Type) -> [StoredField]? {
        switch metadataKind(type) {
        case .structure, .tuple:
            return (0..<childCount(type)).map { index in
                var field = FieldMetadata()
                let child = childMetadata(type, index: index, fieldMetadata: &field)
                field.free?(field.name)
                return StoredField(offset: childOffset(type, index: index), type: child, isStrong: field.isStrong)
            }
        case .function, .objectType:
            return []
        default:
            return nil
        }
    }
}

/// A stored property of a structure or an element of a tuple.
public struct StoredField {
    /// Where it starts, in bytes from the start of the whole.
    public let offset: Int
    public let type: Any.Type
    /// Whether it is stored as a value of its type, which weak and unowned references are not.
    public let isStrong: Bool
}

/// The stored properties of a structure or the elements of a tuple, in order; none for a function or a reference to an
/// object, and `nil` for the types whose contents depend on the value, such as enums.
///
/// `Mirror` finds the same, but copies every value each time. The fields of a type can be kept, as they never change.
public func storedFields(of type: Any.Type) -> [StoredField]? { ContentShape.fields(of: type) }

/// `_FieldReflectionMetadata` of the standard library.
private struct FieldMetadata {
    var name: UnsafePointer<CChar>?
    var free: (@convention(c) (UnsafePointer<CChar>?) -> Void)?
    var isStrong = false
    var isVar = false
}

// The entry points of the runtime behind `Mirror`, which only gives copies of the values.
@_silgen_name("swift_getMetadataKind")
private func getMetadataKind(_: Any.Type) -> UInt
@_silgen_name("swift_reflectionMirror_recursiveCount")
private func childCount(_: Any.Type) -> Int
@_silgen_name("swift_reflectionMirror_recursiveChildOffset")
private func childOffset(_: Any.Type, index: Int) -> Int
@_silgen_name("swift_reflectionMirror_recursiveChildMetadata")
private func childMetadata(_: Any.Type, index: Int, fieldMetadata: UnsafeMutablePointer<FieldMetadata>) -> Any.Type

// MARK: - Optionals and arrays

private protocol OptionalValue {
    static func contentKind(_ mode: ComparisonMode) -> ContentShape.Kind
}

extension Optional: OptionalValue {
    fileprivate static func contentKind(_ mode: ComparisonMode) -> ContentShape.Kind {
        // The value of `some` is where the optional is.
        .optional(isNil: { $0.assumingMemoryBound(to: Self.self).pointee == nil }, wrapped: .of(Wrapped.self, mode))
    }
}

private protocol ArrayValue {
    static func contentKind(_ mode: ComparisonMode) -> ContentShape.Kind
}

extension Array: ArrayValue {
    /// Longer arrays that are not the same one count as different: looking at them could cost more than it saves.
    private static var longest: Int { 256 }

    fileprivate static func contentKind(_ mode: ComparisonMode) -> ContentShape.Kind {
        let element = ContentShape.of(Element.self, mode)
        // One that comes from Objective-C may not have its elements together. Those are objects.
        if Element.self is AnyObject.Type || ContentShape.isObjectExistential(Element.self) { return .bytes }
        return .array { lhs, rhs in
            // Both arrays stay where they are, and keep their elements in place while they are compared.
            let first = lhs.assumingMemoryBound(to: Self.self).pointee
            let second = rhs.assumingMemoryBound(to: Self.self).pointee
            guard first.count == second.count, first.count <= longest else { return nil }
            guard !first.isEmpty else { return (element, 0, 0, lhs, rhs) }
            return first.withUnsafeBufferPointer { first in
                second.withUnsafeBufferPointer { second in
                    (element, MemoryLayout<Element>.stride, first.count,
                     UnsafeRawPointer(first.baseAddress!), UnsafeRawPointer(second.baseAddress!))
                }
            }
        }
    }
}

// MARK: - Closures

/// What the closures made at one place of the code capture, as the compiler describes it for reflection.
private enum ClosureCaptures {
    /// `MetadataKind::HeapLocalVariable`.
    private static let contextKind: UInt = 0x400

    private static let lock = NSLock()
    /// By the metadata of the context, which is a constant of the program. Without fields when it cannot be read.
    private nonisolated(unsafe) static var known: [Key: [ContentShape.Field]?] = [:]

    private struct Key: Hashable {
        let metadata: UnsafeRawPointer
        let mode: ComparisonMode
    }

    /// Where two contexts of the same closure keep their captures. `nil` also when nobody had asked for them.
    static func fields(of first: UnsafeRawPointer, and second: UnsafeRawPointer, _ mode: ComparisonMode,
                       atOnce: Bool) -> [ContentShape.Field]? {
        let metadata = first.load(as: UnsafeRawPointer.self)
        // A closure that only captures an object has the object as its context.
        guard metadata == second.load(as: UnsafeRawPointer.self) else { return nil }
        let key = Key(metadata: metadata, mode: mode)
        lock.lock()
        if let fields = known[key] {
            lock.unlock()
            return fields
        }
        lock.unlock()
        let fields = read(metadata, mode)
        lock.lock()
        known[key] = .some(fields)
        lock.unlock()
        return atOnce ? fields : nil
    }

    private static func read(_ metadata: UnsafeRawPointer, _ mode: ComparisonMode) -> [ContentShape.Field]? {
        guard metadata.load(as: UInt.self) == contextKind else { return nil }
        let word = MemoryLayout<UInt>.size
        var offset = Int(metadata.load(fromByteOffset: word, as: UInt32.self))
        guard offset > 0, let description = metadata.load(fromByteOffset: 2 * word, as: UnsafeRawPointer?.self)
        else { return nil }
        let count = Int(description.load(as: UInt32.self))
        // With generic parameters, the types depend on others kept in the context.
        guard description.load(fromByteOffset: 4, as: UInt32.self) == 0,
              description.load(fromByteOffset: 8, as: UInt32.self) == 0 else { return nil }
        var fields: [ContentShape.Field] = []
        for index in 0..<count {
            let record = description + 12 + 4 * index
            let name = record + Int(record.load(as: Int32.self))
            guard let (shape, alignment) = capture(name, mode) else { return nil }
            offset = (offset + alignment - 1) & ~(alignment - 1)
            fields.append(.init(offset: offset, shape: shape))
            offset += shape.size
        }
        return fields
    }

    /// How a capture with a type of this mangled name is compared, and its alignment.
    private static func capture(_ name: UnsafeRawPointer, _ mode: ComparisonMode) -> (shape: ContentShape, alignment: Int)? {
        let length = MangledName.length(of: name)
        let characters = name.assumingMemoryBound(to: UInt8.self)
        if let type = _getTypeByMangledNameInContext(
            characters, UInt(length), genericContext: nil, genericArguments: nil) {
            func alignment<T>(_: T.Type) -> Int { MemoryLayout<T>.alignment }
            return (.of(type, mode), _openExistential(type, do: alignment))
        }
        // The runtime has no type for another closure as it is called: its name ends in `I`, `e` for one that can be
        // kept, `g` for the context it is called with, and how it takes its arguments. A capital after that is the
        // convention of another language, or of a method.
        let end = UnsafeBufferPointer(start: characters, count: length)
        guard end.last == UInt8(ascii: "_"), let start = end.lastIndex(of: UInt8(ascii: "I")),
              end[start...].starts(with: "Ieg".utf8), start + 3 < length,
              !"BCJKMWz".utf8.contains(end[start + 3]) else { return nil }
        return (.closure(mode), MemoryLayout<UInt>.alignment)
    }
}

/// The name the compiler gives to a type.
private enum MangledName {
    /// Its bytes: some characters are followed by an address.
    static func length(of name: UnsafeRawPointer) -> Int {
        var end = 0
        while true {
            switch name.load(fromByteOffset: end, as: UInt8.self) {
            case 0: return end
            case 0x01...0x17: end += 1 + 4
            case 0x18...0x1F: end += 1 + MemoryLayout<UInt>.size
            default: end += 1
            }
        }
    }
}
