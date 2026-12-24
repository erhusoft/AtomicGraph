// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  TypeBridge.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph
import Foundation

/// Comparison mode values used by the C ABI (`0..3`).
public enum ComparisonMode: UInt32, Sendable {
    /// Compares the bytes of each stored property.
    case bitwise = 0
    /// Compares the bytes of each stored property and of what an existential or an indirect case has.
    case indirect = 1
    /// Compares what has an `==` with it, except for plain values, and the bytes of the rest.
    case equatableUnlessPOD = 2
    /// Compares what has an `==` with it, plain values too, and the bytes of the rest.
    case equatableAlways = 3

    var cMode: atg_compare_mode_t {
        atg_compare_mode_t(rawValue: .init(rawValue))
    }

    init(_ mode: atg_compare_mode_t) {
        self = ComparisonMode(rawValue: UInt32(mode.rawValue)) ?? .equatableAlways
    }
}

/// Value comparison policy for attributes.
public enum ValuePolicy: Sendable {
    /// Uses the specified comparison mode for propagation cuts.
    case comparison(ComparisonMode)
    /// Uses language equality for non-POD values and byte equality for POD values.
    case viewValue

    var cMode: atg_compare_mode_t {
        switch self {
        case .comparison(let mode): return mode.cMode
        case .viewValue: return ATG_COMPARE_EQUATABLE_UNLESS_POD
        }
    }
}

@inline(__always)
func atgCheck(_ status: atg_status_t, file: StaticString = #file, line: UInt = #line) {
    if status == ATG_OK { return }
    let msg = atg_last_error_message().map { String(cString: $0) } ?? "unknown error"
    preconditionFailure("AtomicGraph error (\(status.rawValue)): \(msg)", file: file, line: line)
}

final class TypeRegistry {
    private var cache: [ObjectIdentifier: atg_type_id_t] = [:]
    /// The types looked up last, each in the place its address gives it: every read of an attribute looks for one.
    private let recent = UnsafeMutablePointer<(type: ObjectIdentifier?, id: atg_type_id_t)>.allocate(capacity: 512)

    init() { recent.initialize(repeating: (nil, 0), count: 512) }

    deinit { recent.deallocate() }

    func typeID<T>(for _: T.Type, in graph: OpaquePointer) -> atg_type_id_t {
        let key = ObjectIdentifier(T.self)
        let bits = UInt(bitPattern: key)
        let place = Int(truncatingIfNeeded: (bits >> 4) ^ (bits >> 13)) & 511
        if recent[place].type == key { return recent[place].id }
        if let existing = cache[key] {
            recent[place] = (key, existing)
            return existing
        }

        let isPOD = _isPOD(T.self)
        let box = Unmanaged.passRetained(TypeBox(T.self)).toOpaque()
        let copyInit: atg_copy_init_fn? = isPOD ? nil : { dst, src, rawCtx in
            guard let dst, let src, let rawCtx else { return }
            Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue().copyInit(dst, src)
        }
        let moveInit: atg_move_init_fn? = isPOD ? nil : { dst, src, rawCtx in
            guard let dst, let src, let rawCtx else { return }
            Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue().moveInit(dst, src)
        }
        let destroy: atg_destroy_value_fn? = isPOD ? nil : { ptr, rawCtx in
            guard let ptr, let rawCtx else { return }
            Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue().destroy(ptr)
        }
        var desc = atg_type_desc_t(
            struct_size: UInt32(MemoryLayout<atg_type_desc_t>.size),
            size: MemoryLayout<T>.size,
            align: MemoryLayout<T>.alignment,
            flags: isPOD ? UInt32(ATG_TYPE_FLAG_POD) : UInt32(ATG_TYPE_FLAG_NONE),
            name: nil,
            copy_init: copyInit,
            destroy: destroy,
            equal: nil,
            type_ctx: box,
            destroy_ctx: { rawCtx in
                guard let rawCtx else { return }
                Unmanaged<TypeBox>.fromOpaque(rawCtx).release()
            },
            move_init: moveInit,
            equal_in_mode: { lhs, rhs, mode, rawCtx in
                guard let lhs, let rhs, let rawCtx else { return false }
                return Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue().isEqual(lhs, rhs, in: mode)
            },
            equal_in_range: { lhs, rhs, offset, size, mode, rawCtx in
                guard let lhs, let rhs, let rawCtx else { return false }
                return Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue()
                    .isEqual(lhs, rhs, range: offset..<offset + size, in: mode)
            }
        )
        var out: atg_type_id_t = 0
        atgCheck(atg_type_register(graph, &desc, &out))
        cache[key] = out
        return out
    }
}

private final class TypeBox {
    let copyInit: (UnsafeMutableRawPointer, UnsafeRawPointer) -> Void
    let moveInit: (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
    let destroy: (UnsafeMutableRawPointer) -> Void
    private let type: Any.Type
    private let size: Int
    /// How the values are compared in each mode, once one has been.
    private var shapes: (ContentShape?, ContentShape?, ContentShape?, ContentShape?)

    init<T>(_ type: T.Type) {
        self.copyInit = { dst, src in
            dst.initializeMemory(as: T.self, from: src.assumingMemoryBound(to: T.self), count: 1)
        }
        self.moveInit = { dst, src in
            dst.moveInitializeMemory(as: T.self, from: src.assumingMemoryBound(to: T.self), count: 1)
        }
        self.destroy = { ptr in
            ptr.assumingMemoryBound(to: T.self).deinitialize(count: 1)
        }
        self.type = type
        size = MemoryLayout<T>.size
    }

    private func knownShape(in mode: atg_compare_mode_t) -> ContentShape? {
        switch mode {
        case ATG_COMPARE_BITWISE: shapes.0
        case ATG_COMPARE_INDIRECT: shapes.1
        case ATG_COMPARE_EQUATABLE_UNLESS_POD: shapes.2
        default: shapes.3
        }
    }

    /// Compares some of the bytes of two values that are not equal. The first time that values of the type are compared
    /// all of it goes by bytes.
    func isEqual(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, range: Range<Int>,
                 in mode: atg_compare_mode_t) -> Bool {
        guard let shape = knownShape(in: mode) else {
            return memcmp(lhs + range.lowerBound, rhs + range.lowerBound, range.count) == 0
        }
        return ContentEquality.areEqual(shape, lhs, rhs, in: range, .graph)
    }

    func isEqual(_ lhs: UnsafeRawPointer, _ rhs: UnsafeRawPointer, in mode: atg_compare_mode_t) -> Bool {
        if let known = knownShape(in: mode) { return ContentEquality.areEqual(known, lhs, rhs, .graph) }
        let isAtOnce = ContentEquality.Reach.graph.isAtOnce
        guard let shape = ContentShape.described(type, ComparisonMode(mode), atOnce: isAtOnce) else {
            return memcmp(lhs, rhs, size) == 0
        }
        switch mode {
        case ATG_COMPARE_BITWISE: shapes.0 = shape
        case ATG_COMPARE_INDIRECT: shapes.1 = shape
        case ATG_COMPARE_EQUATABLE_UNLESS_POD: shapes.2 = shape
        default: shapes.3 = shape
        }
        return ContentEquality.areEqual(shape, lhs, rhs, .graph)
    }
}
