import Foundation
import IndexStoreDB

/// Finds the Swift package a folder of sources belongs to.
enum SwiftPackageLocator {
    /// The nearest folder at or above `directory` with a `Package.swift`; `nil` when there is none.
    static func packageRoot(containing directory: URL) -> URL? {
        var current = directory.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: current.appendingPathComponent("Package.swift").path) { return current }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path || current.path == "/" { return nil }
            current = parent
        }
    }
}

/// The `swift` executable and the `libIndexStore.dylib` of one toolchain.
struct Toolchain: Equatable, Sendable {
    let swift: String
    let indexStoreLibrary: String
}

/// Finds the active toolchain: the one `DEVELOPER_DIR` names, else the one `xcrun --find swift` reports.
/// `libIndexStore.dylib` is in the toolchain's `usr/lib`, next to `usr/bin/swift`.
struct ToolchainLocator: Sendable {
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var fileExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    /// The path `xcrun --find swift` prints; replaced in tests.
    var findSwift: @Sendable () -> String? = { ToolchainLocator.xcrunFindSwift() }

    func locate() throws -> Toolchain {
        var directories: [String] = []
        if let developer = environment["DEVELOPER_DIR"], !developer.isEmpty {
            directories.append(developer + "/Toolchains/XcodeDefault.xctoolchain/usr")
        }
        if let swift = findSwift() {
            directories.append(URL(fileURLWithPath: swift).deletingLastPathComponent().deletingLastPathComponent().path)
        }
        var foundSwift = false
        for usr in directories {
            let swift = usr + "/bin/swift"
            guard fileExists(swift) else { continue }
            foundSwift = true
            let library = usr + "/lib/libIndexStore.dylib"
            if fileExists(library) { return Toolchain(swift: swift, indexStoreLibrary: library) }
        }
        throw CallIndexUnavailable(foundSwift ? "libIndexStore.dylib was not found in the active toolchain"
                                              : "no Swift toolchain was found")
    }

    static func xcrunFindSwift() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", "swift"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }
}

/// Runs a build tool, stopping it when it takes too long or when the user skips it.
enum BuildProcess {
    enum Failure: Error, Equatable {
        case timedOut
        case couldNotStart(String)
    }

    /// Runs `executable` and returns its exit status. Its output goes to `log` (overwritten), or nowhere.
    /// - Throws: ``Failure/timedOut`` after `timeout` seconds and `CancellationError` once `isCancelled` says so; in
    ///   both cases the process is interrupted, then terminated if it does not stop.
    static func run(executable: String, arguments: [String], log: URL?, timeout: TimeInterval,
                    isCancelled: () -> Bool) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var handle: FileHandle?
        if let log {
            FileManager.default.createFile(atPath: log.path, contents: nil)
            handle = try FileHandle(forWritingTo: log)
        }
        defer { try? handle?.close() }
        process.standardOutput = handle ?? FileHandle.nullDevice
        process.standardError = handle ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.couldNotStart(error.localizedDescription) }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            let cancelled = isCancelled()
            if cancelled || Date() > deadline {
                stop(process)
                if cancelled { throw CancellationError() }
                throw Failure.timedOut
            }
            usleep(50_000)
        }
        return process.terminationStatus
    }

    private static func stop(_ process: Process) {
        process.interrupt()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}

/// Verifies calls with the compiler: builds the Swift package around the sources with indexing (into a scratch
/// folder of its own, never inside the project), opens the index store with IndexStoreDB, and reads every call the
/// compiler resolved. A second run builds incrementally and reuses the database, so it is quick when nothing changed.
struct IndexStoreCallIndexProvider: CallIndexProvider {
    /// Where builds and index databases go, one folder per package.
    var scratchRoot: URL = Self.defaultScratchRoot
    var timeout: TimeInterval = 900
    var toolchain = ToolchainLocator()

    static var defaultScratchRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("GraphViewStudio/CompilerIndex", isDirectory: true)
    }

    /// One build and one database at a time: two analyses of the same package would share both.
    private static let lock = NSLock()

    func callIndex(for request: CallIndexRequest) throws -> CompilerCallIndex {
        guard let found = SwiftPackageLocator.packageRoot(containing: request.sourceDirectory) else {
            throw CallIndexUnavailable("the folder is not inside a Swift package")
        }
        let tools = try toolchain.locate()
        let package = URL(fileURLWithPath: CompilerCallIndex.canonicalPath(found.path), isDirectory: true)
        let scratch = scratchRoot.appendingPathComponent(Self.scratchName(for: package.path), isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        Self.lock.lock()
        defer { Self.lock.unlock() }
        request.progress("Building \(package.lastPathComponent) to verify calls…")
        let log = scratch.appendingPathComponent("build.log")
        let status: Int32
        do {
            status = try BuildProcess.run(
                executable: tools.swift,
                arguments: ["build", "--package-path", package.path, "--scratch-path", scratch.appendingPathComponent("build").path,
                            "--enable-index-store", "-Xswiftc", "-index-include-locals",
                            "-Xswiftc", "-index-ignore-system-modules"],
                log: log, timeout: timeout, isCancelled: request.isCancelled)
        } catch BuildProcess.Failure.timedOut {
            throw CallIndexUnavailable("the build took longer than \(Int(timeout)) s")
        } catch let BuildProcess.Failure.couldNotStart(message) {
            throw CallIndexUnavailable("swift build could not start: \(message)")
        }
        guard status == 0 else { throw CallIndexUnavailable(Self.buildFailure(log: log)) }
        let store = scratch.appendingPathComponent("build/debug/index/store")
        guard FileManager.default.fileExists(atPath: store.path) else { throw CallIndexUnavailable("the build wrote no index") }
        if request.isCancelled() { throw CancellationError() }

        request.progress("Reading the compiler's index…")
        let library: IndexStoreLibrary
        do {
            library = try IndexStoreLibrary(dylibPath: tools.indexStoreLibrary)
        } catch {
            throw CallIndexUnavailable("libIndexStore.dylib could not be loaded")
        }
        let database = scratch.appendingPathComponent("index-db")
        let index: IndexStoreDB
        do {
            index = try Self.open(store: CompilerCallIndex.canonicalPath(store.path), database: database, library: library)
        } catch {
            // A database left by another version of the library: ours to rebuild.
            try? FileManager.default.removeItem(at: database)
            do {
                index = try Self.open(store: CompilerCallIndex.canonicalPath(store.path), database: database, library: library)
            } catch {
                throw CallIndexUnavailable("the index could not be opened")
            }
        }
        return IndexReader(index: index, sourceDirectory: request.sourceDirectory).read()
    }

    private static func open(store: String, database: URL, library: IndexStoreLibrary) throws -> IndexStoreDB {
        let index = try IndexStoreDB(storePath: store, databasePath: database.path, library: library,
                                     waitUntilDoneInitializing: true)
        index.pollForUnitChangesAndWait()
        return index
    }

    /// `the build failed` with the first error the log shows.
    static func buildFailure(log: URL) -> String {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard let line = text.split(separator: "\n").first(where: { $0.contains("error:") }) else { return "the build failed" }
        var message = line.trimmingCharacters(in: .whitespaces)
        if let range = message.range(of: "error:") {
            let file = message[..<range.lowerBound].split(separator: "/").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            message = (file.isEmpty ? "" : file + " ") + message[range.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        if message.count > 120 { message = String(message.prefix(119)) + "…" }
        return "the build failed: \(message)"
    }

    /// `<package name>-<hash of its path>`, so two packages with one name do not share a build.
    static func scratchName(for path: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let name = URL(fileURLWithPath: path).lastPathComponent.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\(name.isEmpty ? "package" : name)-\(String(hash, radix: 16))"
    }
}

/// Reads the calls of the Swift files below a folder out of an open index.
private struct IndexReader {
    let index: IndexStoreDB
    let sourceDirectory: URL

    private static let typeKinds: Set<IndexSymbolKind> = [.struct, .class, .enum, .protocol]

    /// The files the index covers up to date, and every call written in them.
    func read() -> CompilerCallIndex {
        let directory = CompilerCallIndex.canonicalPath(sourceDirectory.path)
        let prefix = directory + "/"
        var files: Set<String> = []
        var definitions: [String: CompilerCallIndex.Definition] = [:]
        /// Accessor → the property or subscript it belongs to.
        var owners: [String: String] = [:]
        /// Implicit initializer → its type.
        var implicitTypes: [String: String] = [:]
        /// Types named at a place, for the name of an initializer from elsewhere.
        var typeReferences: [String: String] = [:]
        var calls: [(caller: String, target: Symbol, path: String, line: Int, column: Int)] = []

        for path in swiftFiles(in: directory) {
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? nil
            guard let unit = index.dateOfLatestUnitFor(filePath: path), let modified, unit >= modified else { continue }
            files.insert(path)
            for occurrence in index.symbolOccurrences(inFilePath: path) {
                let symbol = occurrence.symbol
                let roles = occurrence.roles
                if roles.contains(.definition) {
                    definitions[symbol.usr] = Self.definition(occurrence)
                    for relation in occurrence.relations {
                        if relation.roles.contains(.accessorOf) { owners[symbol.usr] = relation.symbol.usr }
                        if symbol.kind == .constructor, roles.contains(.implicit), relation.roles.contains(.childOf) {
                            implicitTypes[symbol.usr] = relation.symbol.usr
                        }
                    }
                } else if roles.contains(.call), !roles.contains(.implicit),
                          let caller = occurrence.relations.first(where: { $0.roles.contains(.calledBy) }) {
                    calls.append((caller.symbol.usr, symbol, path, occurrence.location.line, occurrence.location.utf8Column))
                } else if roles.contains(.reference), Self.typeKinds.contains(symbol.kind) || symbol.kind == .typealias {
                    typeReferences["\(path):\(occurrence.location.line):\(occurrence.location.utf8Column)"] = symbol.name
                }
            }
        }

        /// Definitions outside the covered files, asked for once each.
        var looked: [String: CompilerCallIndex.Definition?] = [:]
        func definition(of usr: String) -> CompilerCallIndex.Definition? {
            if let known = definitions[usr] { return known }
            if let cached = looked[usr] { return cached }
            var found: CompilerCallIndex.Definition?
            for occurrence in index.occurrences(ofUSR: usr, roles: .definition) {
                found = Self.definition(occurrence)
                for relation in occurrence.relations {
                    if relation.roles.contains(.accessorOf) { owners[usr] = relation.symbol.usr }
                    if occurrence.symbol.kind == .constructor, occurrence.roles.contains(.implicit),
                       relation.roles.contains(.childOf) {
                        implicitTypes[usr] = relation.symbol.usr
                    }
                }
                break
            }
            looked[usr] = found
            return found
        }
        /// An accessor stands for its property or subscript; an implicit initializer for its type.
        func declaration(of usr: String) -> CompilerCallIndex.Definition? {
            guard let found = definition(of: usr) else { return nil }
            if let owner = owners[usr] { return definition(of: owner) }
            if let type = implicitTypes[usr] { return definition(of: type) }
            return found
        }

        let callable: Set<CompilerCallIndex.Kind> = [.function, .initializer, .deinitializer, .subscript]
        var result = CompilerCallIndex(files: files, calls: [], definitions: definitions.compactMap { usr, definition in
            owners[usr] == nil && implicitTypes[usr] == nil && callable.contains(definition.kind) ? definition : nil
        }.sorted { ($0.path, $0.line, $0.column) < ($1.path, $1.line, $1.column) })
        result.calls.reserveCapacity(calls.count)
        for call in calls {
            guard let caller = declaration(of: call.caller) else { continue }
            let target: CompilerCallIndex.Target
            if let found = declaration(of: call.target.usr), found.path.hasPrefix(prefix) {
                target = .project(found)
            } else if call.target.kind == .constructor {
                target = .external(typeReferences["\(call.path):\(call.line):\(call.column)"] ?? "init")
            } else {
                target = .external(CompilerCallIndex.baseName(call.target.name))
            }
            result.calls.append(CompilerCallIndex.Call(caller: caller, target: target, path: call.path, line: call.line,
                                                       column: call.column))
        }
        return result
    }

    private static func definition(_ occurrence: SymbolOccurrence) -> CompilerCallIndex.Definition {
        let symbol = occurrence.symbol
        let kind: CompilerCallIndex.Kind = switch symbol.kind {
        case .struct, .class, .enum, .protocol: .type
        case .function, .instanceMethod, .classMethod, .staticMethod, .conversionFunction: .function
        case .constructor: .initializer
        case .destructor: .deinitializer
        case .instanceProperty, .classProperty, .staticProperty, .variable, .field:
            symbol.name.hasPrefix("subscript(") ? .subscript : .property
        default: .other
        }
        return CompilerCallIndex.Definition(path: occurrence.location.path, line: occurrence.location.line,
                                            column: occurrence.location.utf8Column, name: symbol.name, kind: kind)
    }

    /// Every `.swift` file below `directory`, hidden ones left out, as canonical paths.
    private func swiftFiles(in directory: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: URL(fileURLWithPath: directory, isDirectory: true), includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var files: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append(CompilerCallIndex.canonicalPath(url.path))
        }
        return files.sorted()
    }
}
