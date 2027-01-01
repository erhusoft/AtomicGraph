// SPDX-License-Identifier: Apache-2.0
//  AtomicGraph
//  ThreadLocal.swift

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// A pointer of each thread, kept where the system keeps them: a key of pthreads, or a slot of fiber storage on Windows,
/// which Foundation's `threadDictionary` costs hundreds of times as much as to read. With `holdsObjects`, the pointer is
/// that of a retained object, released when the thread ends.
struct ThreadLocalPointer: @unchecked Sendable {
    #if os(Windows)
    private let index: DWORD

    init(holdsObjects: Bool = false) {
        index = FlsAlloc(holdsObjects ? { pointer in
            guard let pointer else { return }
            Unmanaged<AnyObject>.fromOpaque(pointer).release()
        } : nil)
        precondition(index != FLS_OUT_OF_INDEXES, "AtomicGraph: no thread slots left")
    }

    var value: UnsafeMutableRawPointer? {
        get { FlsGetValue(index) }
        nonmutating set { FlsSetValue(index, newValue) }
    }
    #else
    private let key: pthread_key_t

    init(holdsObjects: Bool = false) {
        var key = pthread_key_t()
        let release: (@convention(c) (UnsafeMutableRawPointer) -> Void)? = holdsObjects ? { pointer in
            Unmanaged<AnyObject>.fromOpaque(pointer).release()
        } : nil
        guard pthread_key_create(&key, release) == 0 else { preconditionFailure("AtomicGraph: no thread keys left") }
        self.key = key
    }

    var value: UnsafeMutableRawPointer? {
        get { pthread_getspecific(key) }
        nonmutating set { pthread_setspecific(key, newValue) }
    }
    #endif
}
