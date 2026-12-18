import AppKit

/// The ways the force graph can present the same data.
enum ForceGraphMode: Int, CaseIterable {
    case global
    case local
    case groups
    case threeD
    case history
}

// MARK: - Geometry

enum ForceGraphGeometry {
    /// Andrew's monotone chain; returns the hull counter-clockwise without repeating the first point.
    static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard sorted.count > 2 else { return sorted }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower: [CGPoint] = []
        for point in sorted {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
            lower.append(point)
        }
        var upper: [CGPoint] = []
        for point in sorted.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
            upper.append(point)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// Drops hull vertices closer than `spacing` to the last one kept, so a cluster laid out on a ring (thousands of
    /// nodes on its hull) gives a blob of a few hundred curves. Every dropped vertex lies within `spacing` of the
    /// shorter hull, which the blob's padding (twice that) still covers.
    static func thinned(_ hull: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard hull.count > 8, spacing > 0 else { return hull }
        var kept = [hull[0]]
        for point in hull.dropFirst() where hypot(point.x - kept[kept.count - 1].x, point.y - kept[kept.count - 1].y) >= spacing {
            kept.append(point)
        }
        if kept.count > 3, hypot(kept[kept.count - 1].x - kept[0].x, kept[kept.count - 1].y - kept[0].y) < spacing { kept.removeLast() }
        return kept.count >= 3 ? kept : hull
    }

    /// The points a group's blob outlines: those within 1.8 times the median distance from their centroid (at least
    /// 40 pt), so stragglers pulled away by cross-group links do not stretch it.
    static func blobCore(_ points: [CGPoint]) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        var sumX: CGFloat = 0, sumY: CGFloat = 0
        for point in points {
            sumX += point.x
            sumY += point.y
        }
        let cx = sumX / CGFloat(points.count), cy = sumY / CGFloat(points.count)
        var distances = [CGFloat]()
        distances.reserveCapacity(points.count)
        for point in points { distances.append(hypot(point.x - cx, point.y - cy)) }
        var sorted = distances
        sorted.sort()
        let limit = max(40, sorted[sorted.count / 2] * 1.8)
        var core = [CGPoint]()
        core.reserveCapacity(points.count)
        for index in points.indices where distances[index] <= limit { core.append(points[index]) }
        return core
    }

    /// A path's outline as a polygon: lines as they are, curves cut into chords that stay within `tolerance` of them.
    /// Only the first closed figure is kept (a blob has one).
    static func flattened(_ path: CGPath, tolerance: CGFloat) -> [CGPoint] {
        var polygon: [CGPoint] = []
        var current = CGPoint.zero
        var figures = 0
        // A chord of length l on a curve of radius r strays l² / 8r from it; the control polygon bounds the length,
        // and blob curves bend no tighter than a few points.
        let longestChord: CGFloat = max(0.05, (32 * tolerance).squareRoot())
        func chords(_ controlLength: CGFloat) -> Int {
            let pieces: CGFloat = (controlLength / longestChord).rounded(.up)
            return max(1, min(64, Int(pieces)))
        }
        path.applyWithBlock { (pointer: UnsafePointer<CGPathElement>) -> Void in
            let element = pointer.pointee
            guard figures <= 1 else { return }
            switch element.type {
            case .moveToPoint:
                figures += 1
                guard figures == 1 else { return }
                current = element.points[0]
                polygon.append(current)
            case .addLineToPoint:
                current = element.points[0]
                polygon.append(current)
            case .addQuadCurveToPoint:
                let control = element.points[0], end = element.points[1]
                let pieces = chords(distance(current, control) + distance(control, end))
                for piece in 1...pieces { polygon.append(quadPoint(current, control, end, CGFloat(piece) / CGFloat(pieces))) }
                current = end
            case .addCurveToPoint:
                let c1 = element.points[0], c2 = element.points[1], end = element.points[2]
                let pieces = chords(distance(current, c1) + distance(c1, c2) + distance(c2, end))
                for piece in 1...pieces { polygon.append(cubicPoint(current, c1, c2, end, CGFloat(piece) / CGFloat(pieces))) }
                current = end
            case .closeSubpath:
                break
            @unknown default:
                break
            }
        }
        if polygon.count > 1, polygon[polygon.count - 1] == polygon[0] { polygon.removeLast() }
        return polygon
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x - a.x, b.y - a.y) }

    private static func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ t: CGFloat) -> CGPoint {
        let u: CGFloat = 1 - t
        let a: CGFloat = u * u, b: CGFloat = 2 * u * t, c: CGFloat = t * t
        return CGPoint(x: a * p0.x + b * p1.x + c * p2.x, y: a * p0.y + b * p1.y + c * p2.y)
    }

    private static func cubicPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: CGFloat) -> CGPoint {
        let u: CGFloat = 1 - t
        let a: CGFloat = u * u * u, b: CGFloat = 3 * u * u * t, c: CGFloat = 3 * u * t * t, d: CGFloat = t * t * t
        let x: CGFloat = a * p0.x + b * p1.x + c * p2.x + d * p3.x
        let y: CGFloat = a * p0.y + b * p1.y + c * p2.y + d * p3.y
        return CGPoint(x: x, y: y)
    }

    /// A smooth closed blob around the points: the hull pushed outward by `padding`, rounded with Catmull–Rom curves.
    static func blobPath(around points: [CGPoint], padding: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard !points.isEmpty else { return path }
        let hull = thinned(convexHull(points), spacing: padding / 2)
        let center = CGPoint(x: hull.map(\.x).reduce(0, +) / CGFloat(hull.count), y: hull.map(\.y).reduce(0, +) / CGFloat(hull.count))
        if hull.count < 3 {
            let xs = points.map(\.x), ys = points.map(\.y)
            let rect = CGRect(x: xs.min()! - padding, y: ys.min()! - padding,
                              width: xs.max()! - xs.min()! + padding * 2, height: ys.max()! - ys.min()! + padding * 2)
            path.addRoundedRect(in: rect, cornerWidth: min(rect.width, rect.height) / 2, cornerHeight: min(rect.width, rect.height) / 2)
            return path
        }
        // Push each hull vertex outward and add mid-edge vertices so the curve hugs the cluster.
        var ring: [CGPoint] = []
        for (index, point) in hull.enumerated() {
            let next = hull[(index + 1) % hull.count]
            for vertex in [point, CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2)] {
                let dx = vertex.x - center.x, dy = vertex.y - center.y
                let length = max(1, hypot(dx, dy))
                ring.append(CGPoint(x: vertex.x + dx / length * padding, y: vertex.y + dy / length * padding))
            }
        }
        let count = ring.count
        path.move(to: ring[0])
        for index in 0..<count {
            let p0 = ring[(index - 1 + count) % count], p1 = ring[index]
            let p2 = ring[(index + 1) % count], p3 = ring[(index + 2) % count]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        path.closeSubpath()
        return path
    }
}

// MARK: - 3D

enum ForceGraph3D {
    /// A depth per node: groups start on different depth planes and links pull connected nodes together.
    static func depths(topology: ForceGraphTopology, extent: Double, spread: Double) -> [Double] {
        let count = topology.ids.count
        guard count > 0 else { return [] }
        let amplitude = max(1, extent) * (0.15 + spread * 0.85)
        var depths = (0..<count).map { index -> Double in
            let group = Double(topology.groupIndex[index])
            var hash = UInt64(truncatingIfNeeded: index &* 2_654_435_761) ^ 0x9E37_79B9
            hash = hash &* 0xBF58_476D_1CE4_E5B9
            let jitter = Double(hash % 1000) / 1000 - 0.5
            return (sin(group * 2.399 + 0.7) * 0.8 + jitter * 0.5) * amplitude
        }
        var neighbors = [[Int]](repeating: [], count: count)
        for link in topology.links {
            neighbors[link.source].append(link.target)
            neighbors[link.target].append(link.source)
        }
        for _ in 0..<6 {
            var next = depths
            for index in 0..<count where !neighbors[index].isEmpty {
                let average = neighbors[index].reduce(0) { $0 + depths[$1] } / Double(neighbors[index].count)
                next[index] = depths[index] * 0.6 + average * 0.4
            }
            depths = next
        }
        return depths
    }
}

/// An orbit camera around the graph's center.
struct ForceGraphCamera: Equatable {
    var yaw = 0.6
    var pitch = 0.35

    struct Projection {
        let x: Double
        let y: Double
        let scale: Double
        let depth: Double
    }

    /// Projects a point given relative to the graph center; the result is relative to the screen center, before zoom.
    func project(x: Double, y: Double, z: Double, extent: Double) -> Projection {
        let cy = cos(yaw), sy = sin(yaw)
        let rx = x * cy - z * sy
        let rz = x * sy + z * cy
        let cp = cos(pitch), sp = sin(pitch)
        let ry = y * cp - rz * sp
        let depth = y * sp + rz * cp
        let distance = max(1, extent) * 2.4
        let scale = distance / max(distance * 0.2, distance + depth)
        return Projection(x: rx * scale, y: ry * scale, scale: scale, depth: depth)
    }
}

// MARK: - Timeline

/// When each node appeared, and how to step through it.
struct ForceGraphTimeline: Equatable {
    struct Bucket: Equatable {
        let label: String
        let end: Double
        let added: Int
    }

    let keys: [String: Double]
    let isDate: Bool
    let range: ClosedRange<Double>

    init(keys: [String: Double], isDate: Bool) {
        self.keys = keys
        self.isDate = isDate
        let values = keys.values
        range = (values.min() ?? 0)...(values.max() ?? 0)
    }

    var span: Double { max(range.upperBound - range.lowerBound, 1e-9) }

    func visibleIDs(at time: Double) -> Set<String> {
        Set(keys.filter { $0.value <= time }.map(\.key))
    }

    func newIDs(at time: Double, window: Double) -> Set<String> {
        Set(keys.filter { $0.value <= time && $0.value > time - window }.map(\.key))
    }

    func buckets(maximum: Int = 24) -> [Bucket] {
        guard !keys.isEmpty else { return [] }
        if isDate && span < 86_400 * 2 {
            // Within a day or two: equal time steps labeled with the time of day.
            let formatter = DateFormatter()
            formatter.dateFormat = span < 86_400 ? "HH:mm" : "d MMM HH:mm"
            return equalSteps(maximum: maximum) { _, end in formatter.string(from: Date(timeIntervalSince1970: end)) }
        }
        if isDate {
            let calendar = Calendar(identifier: .gregorian)
            let daily = span < 86_400 * 62
            let formatter = DateFormatter()
            formatter.dateFormat = daily ? "d MMM yyyy" : "MMM yyyy"
            var groups: [Date: (end: Double, count: Int)] = [:]
            for value in keys.values {
                let date = Date(timeIntervalSince1970: value)
                let start = daily ? calendar.startOfDay(for: date)
                    : calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
                let current = groups[start] ?? (value, 0)
                groups[start] = (max(current.end, value), current.count + 1)
            }
            return groups.sorted { $0.key < $1.key }.map {
                Bucket(label: formatter.string(from: $0.key), end: $0.value.end, added: $0.value.count)
            }
        }
        return equalSteps(maximum: maximum) { index, _ in "Step \(index + 1)" }
    }

    private func equalSteps(maximum: Int, label: (Int, Double) -> String) -> [Bucket] {
        let steps = max(1, min(maximum, keys.count))
        let width = span / Double(steps)
        var counts = [Int](repeating: 0, count: steps)
        for value in keys.values {
            counts[min(steps - 1, Int((value - range.lowerBound) / max(width, 1e-9)))] += 1
        }
        return counts.enumerated().map { index, count in
            let end = index == steps - 1 ? range.upperBound : range.lowerBound + width * Double(index + 1)
            return Bucket(label: label(index, end), end: end, added: count)
        }
    }

    func label(for time: Double) -> String {
        guard isDate else { return "Step \(Int((time - range.lowerBound).rounded()) + 1)" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = span < 86_400 * 3 ? .short : .none
        return formatter.string(from: Date(timeIntervalSince1970: time))
    }
}

/// Reads when each mapped source file was last modified, so the history mode can replay how the code grew.
enum MapTimeline {
    static func keys(for map: ProjectMap, mapURL: URL?) -> (keys: [String: Double], isDate: Bool) {
        let files = map.nodes.filter { $0.kind == .file && !$0.path.isEmpty }
        if let root = sourceRoot(for: files.map(\.path), map: map, mapURL: mapURL) {
            var dateByPath: [String: Double] = [:]
            for file in files {
                let url = root.appendingPathComponent(file.path)
                if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    dateByPath[file.path] = date.timeIntervalSince1970
                }
            }
            if let earliest = dateByPath.values.min() {
                var keys: [String: Double] = [:]
                for node in map.nodes { keys[node.id] = dateByPath[node.path] ?? earliest }
                return (keys, true)
            }
        }
        var keys: [String: Double] = [:]
        for (index, node) in map.nodes.enumerated() { keys[node.id] = Double(index) }
        return (keys, false)
    }

    private static func sourceRoot(for paths: [String], map: ProjectMap, mapURL: URL?) -> URL? {
        let probes = Array(paths.prefix(6))
        guard !probes.isEmpty else { return nil }
        var candidates: [URL] = []
        if let source = map.sourceDirectory {
            let url = URL(fileURLWithPath: source, isDirectory: true)
            candidates += [url, url.deletingLastPathComponent(), url.deletingLastPathComponent().deletingLastPathComponent()]
        }
        if let directory = mapURL?.deletingLastPathComponent() {
            candidates.append(directory)
            let children = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                         options: [.skipsHiddenFiles])) ?? []
            candidates += children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
        }
        var best: (url: URL, hits: Int)?
        for candidate in candidates {
            let hits = probes.filter { FileManager.default.fileExists(atPath: candidate.appendingPathComponent($0).path) }.count
            if hits > (best?.hits ?? 0) { best = (candidate, hits) }
        }
        return best?.url
    }
}
