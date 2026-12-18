import AppKit
import CoreServices

// MARK: - Shortest path

/// Shortest paths over a graph's links, by breadth-first search with an explicit queue.
enum GraphPathFinder {
    struct Path: Equatable, Sendable {
        /// From the start to the end, both included.
        let nodes: [String]
        /// Whether every link is followed from its source to its target; `false` when only a path that ignores
        /// direction exists.
        let followsDirection: Bool

        var hops: Int { nodes.count - 1 }
    }

    /// The shortest path following links' direction or, when there is none, ignoring it. Among paths of the same
    /// length, the one through links listed first wins.
    static func shortestPath(from start: String, to end: String, links: [(from: String, to: String)]) -> Path? {
        if start == end { return Path(nodes: [start], followsDirection: true) }
        var forward: [String: [String]] = [:]
        var both: [String: [String]] = [:]
        for link in links {
            forward[link.from, default: []].append(link.to)
            both[link.from, default: []].append(link.to)
            both[link.to, default: []].append(link.from)
        }
        if let nodes = search(from: start, to: end, neighbors: forward) { return Path(nodes: nodes, followsDirection: true) }
        if let nodes = search(from: start, to: end, neighbors: both) { return Path(nodes: nodes, followsDirection: false) }
        return nil
    }

    private static func search(from start: String, to end: String, neighbors: [String: [String]]) -> [String]? {
        var parent: [String: String] = [start: start]
        var queue = [start]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            for next in neighbors[current] ?? [] where parent[next] == nil {
                parent[next] = current
                if next == end {
                    var nodes = [end]
                    var step = current
                    while step != start {
                        nodes.append(step)
                        step = parent[step]!
                    }
                    nodes.append(start)
                    return nodes.reversed()
                }
                queue.append(next)
            }
        }
        return nil
    }
}

// MARK: - Open in Xcode

/// Opens a source file at a line with `xed`, Xcode's command-line opener.
struct SourceOpener {
    /// Runs `xed` with these arguments; replaced in tests.
    var run: ([String]) -> Void = { arguments in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xed")
        process.arguments = arguments
        try? process.run()
    }

    /// A map path (`Sources/<project>/<relative>`) as a file in the source folder the map was generated from.
    static func fileURL(for path: String, project: String, sourceDirectory: String?) -> URL? {
        guard let sourceDirectory, !path.isEmpty else { return nil }
        let prefix = "Sources/\(project)/"
        let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
        return URL(fileURLWithPath: sourceDirectory, isDirectory: true).appendingPathComponent(relative)
    }

    static func arguments(file: URL, line: Int?) -> [String] {
        (line.map { ["--line", "\($0)"] } ?? []) + [file.path]
    }
}

// MARK: - Incremental analysis

/// Each file's declarations by the text they were scanned from, so a re-analysis parses only what changed.
struct SwiftScanCache: Sendable {
    struct Entry: Sendable {
        let source: String
        let declarations: [SwiftDeclaration]
    }

    struct Run: Equatable, Sendable {
        var parsed: Int
        var reused: Int
    }

    var entries: [String: Entry] = [:]
    /// What the last analysis did.
    var lastRun = Run(parsed: 0, reused: 0)

    var count: Int { entries.count }
}

extension ProjectMap {
    /// `generated` with what was added or changed by hand in this map: positions and appearance of nodes that are
    /// still there, nodes drawn by hand and their connections, other connections drawn by hand, and type styles.
    func updated(with generated: ProjectMap) -> ProjectMap {
        var result = generated
        let previous = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in result.nodes.indices {
            guard let old = previous[result.nodes[index].id] else { continue }
            result.nodes[index].x = old.x
            result.nodes[index].y = old.y
            result.nodes[index].colorHex = old.colorHex
            result.nodes[index].symbolName = old.symbolName
        }
        let generatedIDs = Set(result.nodes.map(\.id))
        let handDrawn = nodes.filter { $0.kind == .custom && $0.path.isEmpty && !generatedIDs.contains($0.id) }
        result.nodes += handDrawn
        let handDrawnIDs = Set(handDrawn.map(\.id))
        let ids = generatedIDs.union(handDrawnIDs)
        let generatedEdges = Set(result.edges)
        for edge in edges where !generatedEdges.contains(edge) && ids.contains(edge.from) && ids.contains(edge.to)
            && (handDrawnIDs.contains(edge.from) || handDrawnIDs.contains(edge.to) || (edge.kind == .connection && edge.type == nil)) {
            result.edges.append(edge)
        }
        let oldNodeTypes = Dictionary(resolvedNodeTypes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var nodeTypes = result.resolvedNodeTypes.map { oldNodeTypes[$0.id] ?? $0 }
        let usedTypes = Set(result.nodes.map(result.nodeType(of:)))
        nodeTypes += resolvedNodeTypes.filter { type in usedTypes.contains(type.id) && !nodeTypes.contains { $0.id == type.id } }
        result.nodeTypes = nodeTypes
        let oldLinkTypes = Dictionary(resolvedLinkTypes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var linkTypes = result.resolvedLinkTypes.map { oldLinkTypes[$0.id] ?? $0 }
        let usedLinks = Set(result.edges.map(result.linkType(of:)))
        linkTypes += resolvedLinkTypes.filter { type in usedLinks.contains(type.id) && !linkTypes.contains { $0.id == type.id } }
        result.linkTypes = linkTypes
        result.editable = editable
        return result
    }
}

// MARK: - Watching sources

/// Reports Swift files created, changed, renamed or deleted under a folder, through FSEvents. The handler runs on
/// the main thread with the changed paths, coalesced over `latency` seconds.
@MainActor
final class SourceWatcher {
    let directory: URL
    private let latency: TimeInterval
    private let handler: ([String]) -> Void
    /// Touched only on the main thread; `nonisolated(unsafe)` so `deinit` can release it.
    nonisolated(unsafe) private var stream: FSEventStreamRef?

    init(directory: URL, latency: TimeInterval = 0.5, handler: @escaping ([String]) -> Void) {
        self.directory = directory
        self.latency = latency
        self.handler = handler
    }

    func start() {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let all = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let swift = Array(all.prefix(count)).filter { $0.hasSuffix(".swift") }
            guard !swift.isEmpty else { return }
            MainActor.assumeIsolated {
                Unmanaged<SourceWatcher>.fromOpaque(info).takeUnretainedValue().handler(swift)
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(nil, callback, &context, [directory.path] as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else { return }
        FSEventStreamSetDispatchQueue(created, .main)
        FSEventStreamStart(created)
        stream = created
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
