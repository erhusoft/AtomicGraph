import Foundation

/// Where a map's calls come from: resolved by the compiler (its index), or estimated from the syntax by
/// ``SwiftCallResolver``. Stored in a map as `callResolution`; maps written before it existed have none.
struct CallResolution: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case compiler, syntax
    }

    var source: Source
    /// Why the compiler did not resolve the calls, or not all of them (`the build failed`, `2 files estimated from
    /// syntax`); `nil` when it resolved every one.
    var note: String?

    init(source: Source, note: String? = nil) {
        self.source = source
        self.note = note
    }

    var title: String { source == .compiler ? "Verified by compiler" : "Estimated from syntax" }

    /// The title and, in parentheses, the note.
    var summary: String { note.map { "\(title) (\($0))" } ?? title }
}

/// The calls the compiler resolved, read from its index, in a form of its own (no IndexStoreDB types), so that
/// mapping them onto the scanner's declarations can be tested with data written by hand.
///
/// Paths are absolute (canonical, symbolic links resolved) as a provider returns them, or map paths
/// (`Sources/<project>/<relative>`) after ``relativized(toSourceDirectory:project:)``.
struct CompilerCallIndex: Equatable, Sendable {
    /// What a definition declares, as far as mapping needs it.
    enum Kind: String, Sendable {
        /// A struct, class, enum, actor or protocol; also the target of a call to a memberwise or implicit initializer.
        case type
        case function, initializer, deinitializer, `subscript`, property, other
    }

    /// Where a declaration is defined: its name's position, as the compiler records it.
    struct Definition: Hashable, Sendable {
        var path: String
        var line: Int
        var column: Int
        /// The compiler's name: `add(_:)`, `init(x:)`, `subscript(_:)`, `Point`.
        var name: String
        var kind: Kind
    }

    enum Target: Hashable, Sendable {
        /// Defined in the project's sources.
        case project(Definition)
        /// Defined elsewhere (the standard library, Foundation, another module): no link. The called name without
        /// labels (`map`), or the type for an initializer (`NSView`).
        case external(String)
    }

    /// One call written in the sources (implicit calls, such as property accessors, are not recorded).
    struct Call: Hashable, Sendable {
        /// The function, initializer, deinitializer, subscript or property the call is written in; a call in an
        /// accessor is made by the property or subscript, a call in a closure by the function around it.
        var caller: Definition
        var target: Target
        var path: String
        var line: Int
        var column: Int
    }

    /// The files the index covers, up to date: calls written in other files are left to the syntax.
    var files: Set<String>
    var calls: [Call]
    /// Every function, initializer, deinitializer and subscript the compiler built in those files, calls or not; a
    /// declaration of the scanner that is none of them is in an `#if` branch the compiler left out.
    var definitions: [Definition]

    init(files: Set<String>, calls: [Call], definitions: [Definition] = []) {
        self.files = files
        self.calls = calls
        self.definitions = definitions
    }

    /// `path` with symbolic links resolved (`/var/…` → `/private/var/…`), as the compiler writes paths; the path
    /// standardized when it does not exist.
    static func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The index with map paths: files below `directory` become `Sources/<project>/<relative path>`. Calls made
    /// outside the folder are dropped, and a target defined outside it is external.
    func relativized(toSourceDirectory directory: String, project: String) -> CompilerCallIndex {
        let prefix = Self.canonicalPath(directory) + "/"
        func relative(_ path: String) -> String? {
            let canonical = path.hasPrefix(prefix) ? path : Self.canonicalPath(path)
            guard canonical.hasPrefix(prefix) else { return nil }
            return "Sources/\(project)/" + canonical.dropFirst(prefix.count)
        }
        func relative(_ definition: Definition) -> Definition? {
            guard let path = relative(definition.path) else { return nil }
            var copy = definition
            copy.path = path
            return copy
        }
        var result = CompilerCallIndex(files: Set(files.compactMap { relative($0) }), calls: [],
                                       definitions: definitions.compactMap { relative($0) })
        result.calls.reserveCapacity(calls.count)
        for call in calls {
            guard let caller = relative(call.caller), let path = relative(call.path) else { continue }
            let target: Target
            switch call.target {
            case let .project(definition):
                target = relative(definition).map(Target.project) ?? .external(Self.baseName(definition.name))
            case .external:
                target = call.target
            }
            result.calls.append(Call(caller: caller, target: target, path: path, line: call.line, column: call.column))
        }
        return result
    }

    /// `add(_:)` → `add`.
    static func baseName(_ name: String) -> String {
        String(name.prefix { $0 != "(" })
    }
}

/// What a ``CallIndexProvider`` is asked for: the calls of the Swift sources in `sourceDirectory`.
struct CallIndexRequest: Sendable {
    var sourceDirectory: URL
    /// Told what the provider is doing (`Building the project…`), from a background thread.
    var progress: @Sendable (String) -> Void = { _ in }
    /// Polled while building; when it returns `true` the build stops and the provider throws `CancellationError`.
    var isCancelled: @Sendable () -> Bool = { false }
}

/// Gives the compiler's calls for a folder of sources, or says why it cannot.
protocol CallIndexProvider: Sendable {
    /// Absolute paths. Throws ``CallIndexUnavailable`` (or `CancellationError`) when there is no index.
    func callIndex(for request: CallIndexRequest) throws -> CompilerCallIndex
}

/// Why calls could not be verified by the compiler, as a short phrase: `the build failed`.
struct CallIndexUnavailable: LocalizedError, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { "Calls cannot be verified by the compiler: \(reason)." }
}

/// Whether to build projects to verify calls with the compiler; on unless the user turns it off.
enum CallVerificationPreference {
    static let key = "GraphViewStudio.verifyCallsWithCompiler"

    static func isEnabled(in preferences: UserDefaults) -> Bool {
        preferences.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, in preferences: UserDefaults) {
        preferences.set(enabled, forKey: key)
    }
}

/// A flag a background compiler step polls, so the user can skip the build from the main thread.
final class CompilerStepControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
