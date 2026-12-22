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

/// Compares values of types without an `==` of their own by what they hold, as the native graph does with the layout of
/// their type: each stored property with its own `==` when it has one, objects by identity, and closures by their
/// function and what they captured.
///
/// What cannot be looked into, such as the captures of a generic closure, counts as different unless its bytes are the
/// same. `ContentEqualityTests` has the cases.
enum ContentEquality {
    static func areEqual<T>(_ type: T.Type, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer) -> Bool {
        areEqual(ContentShape.of(type), lhs, rhs)
    }

    private static func areEqual(_ shape: ContentShape, _ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer) -> Bool {
        // Values nest as deep as the views do, so they wait here and not in the native stack.
        var pending = [(shape, lhs, rhs)]
        // Copies taken out of existentials and enums, alive while they are looked at.
        var copies: [AnyObject] = []

        /// Compares what two existentials hold, also when that is inside of another existential.
        func add(_ lhs: Any, _ rhs: Any) -> Bool {
            func open<T>(_: T.Type) -> Bool {
                guard let lhs = lhs as? T, let rhs = rhs as? T else { return false }
                let copy = Copies(lhs, rhs)
                copies.append(copy)
                pending.append((ContentShape.of(T.self), copy.lhs, copy.rhs))
                return true
            }
            let type = type(of: lhs)
            return type == Swift.type(of: rhs) && _openExistential(type, do: open)
        }

        while let (shape, lhs, rhs) = pending.popLast() {
            if memcmp(lhs, rhs, shape.size) == 0 { continue }
            switch shape.kind {
            case .bytes:
                return false
            case .equatable(let isEqual):
                guard isEqual(lhs, rhs) else { return false }
            case .fields(let fields):
                for field in fields {
                    pending.append((field.shape, lhs + field.offset, rhs + field.offset))
                }
            case .optional(let isNil, let wrapped):
                switch (isNil(lhs), isNil(rhs)) {
                case (true, true): continue
                case (false, false): pending.append((wrapped, lhs, rhs))
                default: return false
                }
            case .array(let elements):
                guard let (element, stride, count, first, second) = elements(lhs, rhs) else { return false }
                for index in 0..<count {
                    pending.append((element, first + index * stride, second + index * stride))
                }
            case .existential(let load):
                guard add(load(lhs), load(rhs)) else { return false }
            case .payload(let load):
                guard let first = Mirror(reflecting: load(lhs)).children.first,
                      let second = Mirror(reflecting: load(rhs)).children.first,
                      first.label == second.label, add(first.value, second.value) else { return false }
            case .content(let load):
                guard let first = load(lhs).comparedContent, let second = load(rhs).comparedContent else { continue }
                guard add(first, second) else { return false }
            case .closure:
                guard lhs.load(as: UInt.self) == rhs.load(as: UInt.self) else { return false }
                let word = MemoryLayout<UInt>.size
                guard let first = lhs.load(fromByteOffset: word, as: UnsafeRawPointer?.self),
                      let second = rhs.load(fromByteOffset: word, as: UnsafeRawPointer?.self) else { return false }
                if first == second { continue }
                guard let captures = ClosureCaptures.fields(of: first, and: second) else { return false }
                for field in captures {
                    pending.append((field.shape, first + field.offset, second + field.offset))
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

/// How the values of a type are compared.
private final class ContentShape: @unchecked Sendable {
    struct Field {
        let offset: Int
        let shape: ContentShape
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
        case existential((UnsafeRawPointer) -> Any)
        /// An enum, looked into by reflection.
        case payload((UnsafeRawPointer) -> Any)
        case content((UnsafeRawPointer) -> any ComparedByContent)
        case closure
    }

    let size: Int
    private(set) var kind: Kind

    var isExistential: Bool {
        if case .existential = kind { return true }
        return false
    }

    private init(size: Int, kind: Kind) {
        self.size = size
        self.kind = kind
    }

    private static let lock = NSRecursiveLock()
    private nonisolated(unsafe) static var known: [ObjectIdentifier: ContentShape] = [:]

    static let closure = ContentShape(size: 2 * MemoryLayout<UInt>.size, kind: .closure)

    static func of(_ type: Any.Type) -> ContentShape {
        lock.lock()
        defer { lock.unlock() }
        if let shape = known[ObjectIdentifier(type)] { return shape }
        func open<T>(_ type: T.Type) -> ContentShape { make(type) }
        return _openExistential(type, do: open)
    }

    private static func make<T>(_ type: T.Type) -> ContentShape {
        let shape = ContentShape(size: MemoryLayout<T>.size, kind: .bytes)
        known[ObjectIdentifier(type)] = shape
        shape.kind = kind(of: type)
        return shape
    }

    private static func kind<T>(of type: T.Type) -> Kind {
        if _isPOD(type) { return .bytes }
        if let equatable = type as? any Equatable.Type { return equality(of: equatable) }
        if let optional = type as? any OptionalValue.Type { return optional.contentKind }
        if let array = type as? any ArrayValue.Type { return array.contentKind }
        switch metadataKind(type) {
        case .structure, .tuple:
            return .fields((fields(of: type) ?? []).map { field in
                // A weak or unowned reference is not stored as its type is.
                Field(offset: field.offset,
                      shape: field.isStrong ? of(field.type) : ContentShape(size: MemoryLayout<UInt>.size, kind: .bytes))
            })
        case .enumeration:
            return .payload { $0.assumingMemoryBound(to: T.self).pointee }
        case .existential, .extendedExistential:
            // One that only takes objects may hold one compared by its content.
            return .existential { $0.assumingMemoryBound(to: T.self).pointee }
        case .function:
            return MemoryLayout<T>.size == 2 * MemoryLayout<UInt>.size ? .closure : .bytes
        case .objectType where type is any ComparedByContent.Type:
            return .content { $0.assumingMemoryBound(to: T.self).pointee as! any ComparedByContent }
        default:
            return .bytes
        }
    }

    private static func equality<E: Equatable>(of _: E.Type) -> Kind {
        .equatable { $0.assumingMemoryBound(to: E.self).pointee == $1.assumingMemoryBound(to: E.self).pointee }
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
    static var contentKind: ContentShape.Kind { get }
}

extension Optional: OptionalValue {
    fileprivate static var contentKind: ContentShape.Kind {
        // The value of `some` is where the optional is.
        .optional(isNil: { $0.assumingMemoryBound(to: Self.self).pointee == nil }, wrapped: .of(Wrapped.self))
    }
}

private protocol ArrayValue {
    static var contentKind: ContentShape.Kind { get }
}

extension Array: ArrayValue {
    /// Longer arrays that are not the same one count as different: looking at them could cost more than it saves.
    private static var longest: Int { 256 }

    fileprivate static var contentKind: ContentShape.Kind {
        let element = ContentShape.of(Element.self)
        // One that comes from Objective-C may not have its elements together. Those are objects.
        if case .bytes = element.kind, !_isPOD(Element.self) { return .bytes }
        if Element.self is AnyObject.Type || MemoryLayout<Element>.size == MemoryLayout<UInt>.size && element.isExistential {
            return .bytes
        }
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
    private nonisolated(unsafe) static var known: [UnsafeRawPointer: [ContentShape.Field]?] = [:]

    /// Where two contexts of the same closure keep their captures.
    static func fields(of first: UnsafeRawPointer, and second: UnsafeRawPointer) -> [ContentShape.Field]? {
        let metadata = first.load(as: UnsafeRawPointer.self)
        // A closure that only captures an object has the object as its context.
        guard metadata == second.load(as: UnsafeRawPointer.self) else { return nil }
        lock.lock()
        if let fields = known[metadata] {
            lock.unlock()
            return fields
        }
        lock.unlock()
        let fields = read(metadata)
        lock.lock()
        known[metadata] = .some(fields)
        lock.unlock()
        return fields
    }

    private static func read(_ metadata: UnsafeRawPointer) -> [ContentShape.Field]? {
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
            guard let (shape, alignment) = capture(name) else { return nil }
            offset = (offset + alignment - 1) & ~(alignment - 1)
            fields.append(.init(offset: offset, shape: shape))
            offset += shape.size
        }
        return fields
    }

    /// How a capture with a type of this mangled name is compared, and its alignment.
    private static func capture(_ name: UnsafeRawPointer) -> (shape: ContentShape, alignment: Int)? {
        let length = length(ofName: name)
        let characters = name.assumingMemoryBound(to: UInt8.self)
        if let type = _getTypeByMangledNameInContext(
            characters, UInt(length), genericContext: nil, genericArguments: nil) {
            func alignment<T>(_: T.Type) -> Int { MemoryLayout<T>.alignment }
            return (.of(type), _openExistential(type, do: alignment))
        }
        // The runtime has no type for another closure as it is called: its name ends in `I`, `e` for one that can be
        // kept, `g` for the context it is called with, and how it takes its arguments. A capital after that is the
        // convention of another language, or of a method.
        let end = UnsafeBufferPointer(start: characters, count: length)
        guard end.last == UInt8(ascii: "_"), let start = end.lastIndex(of: UInt8(ascii: "I")),
              end[start...].starts(with: "Ieg".utf8), start + 3 < length,
              !"BCJKMWz".utf8.contains(end[start + 3]) else { return nil }
        return (.closure, MemoryLayout<UInt>.alignment)
    }

    /// The bytes of a mangled name, where some characters are followed by an address.
    private static func length(ofName name: UnsafeRawPointer) -> Int {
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
