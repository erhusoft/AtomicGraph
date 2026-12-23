// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  TypeBridge.swift
//  Created by erhusoft on 2026-12-13.

import CAtomicGraph

/// Comparison mode values used by the C ABI (`0..3`).
public enum ComparisonMode: UInt32, Sendable {
    /// Compares the raw bytes of stored values.
    case bitwise = 0
    /// Uses language equality for non-POD values and byte equality for POD values.
    case indirect = 1
    /// Uses language equality except for POD values, which use byte equality.
    case equatableUnlessPOD = 2
    /// Uses language equality when available, otherwise byte equality.
    case equatableAlways = 3

    var cMode: atg_compare_mode_t {
        atg_compare_mode_t(rawValue: .init(rawValue))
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

private func equalBoxed<T: Equatable>(_: T.Type, lhs: UnsafeRawPointer, rhs: UnsafeRawPointer) -> Bool {
    lhs.assumingMemoryBound(to: T.self).pointee == rhs.assumingMemoryBound(to: T.self).pointee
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
        let equal: atg_equal_fn? = !isPOD || T.self is any Equatable.Type ? { lhs, rhs, rawCtx in
            guard let lhs, let rhs, let rawCtx else { return false }
            return Unmanaged<TypeBox>.fromOpaque(rawCtx).takeUnretainedValue().isEqual(lhs, rhs)
        } : nil

        var desc = atg_type_desc_t(
            struct_size: UInt32(MemoryLayout<atg_type_desc_t>.size),
            size: MemoryLayout<T>.size,
            align: MemoryLayout<T>.alignment,
            // A type with its own equality compares by bytes the first time, as `compareValues` does.
            flags: (isPOD ? UInt32(ATG_TYPE_FLAG_POD) : UInt32(ATG_TYPE_FLAG_NONE))
                | (T.self is any Equatable.Type ? UInt32(ATG_TYPE_FLAG_PUBLISH_AFTER_FIRST_COMPARE) : 0),
            name: nil,
            copy_init: copyInit,
            destroy: destroy,
            equal: equal,
            type_ctx: box,
            destroy_ctx: { rawCtx in
                guard let rawCtx else { return }
                Unmanaged<TypeBox>.fromOpaque(rawCtx).release()
            },
            move_init: moveInit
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
    let isEqual: (UnsafeRawPointer, UnsafeRawPointer) -> Bool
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
        if let eqType = T.self as? any Equatable.Type {
            self.isEqual = { lhs, rhs in
                func cmp<E: Equatable>(_ t: E.Type) -> Bool {
                    equalBoxed(t, lhs: lhs, rhs: rhs)
                }
                return _openExistential(eqType, do: cmp)
            }
        } else {
            self.isEqual = { ContentEquality.areEqual(T.self, $0, $1) }
        }
    }
}
