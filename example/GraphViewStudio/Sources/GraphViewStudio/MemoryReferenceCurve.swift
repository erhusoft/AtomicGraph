import CoreGraphics

/// A memory reference flattened with an explicit subdivision stack and a device-pixel error tolerance.
struct MemoryReferenceCurve {
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint

    var bounds: CGRect {
        [control1, control2, end].reduce(CGRect(origin: start, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    var midpoint: CGPoint {
        CGPoint(x: (start.x + 3 * control1.x + 3 * control2.x + end.x) / 8,
                y: (start.y + 3 * control1.y + 3 * control2.y + end.y) / 8)
    }

    func flattened(tolerance: CGFloat) -> [CGPoint] {
        struct Pending { let a: CGPoint; let b: CGPoint; let c: CGPoint; let d: CGPoint; let depth: Int }
        var stack = [Pending(a: start, b: control1, c: control2, d: end, depth: 0)]
        var points = [start]
        let tolerance = max(0.01, tolerance)
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        while let curve = stack.popLast() {
            let dx = curve.d.x - curve.a.x, dy = curve.d.y - curve.a.y
            let length = hypot(dx, dy)
            let flat: Bool
            if length > 1e-9 {
                let first = abs((curve.b.x - curve.a.x) * dy - (curve.b.y - curve.a.y) * dx) / length
                let second = abs((curve.c.x - curve.a.x) * dy - (curve.c.y - curve.a.y) * dx) / length
                let along1 = ((curve.b.x - curve.a.x) * dx + (curve.b.y - curve.a.y) * dy) / (length * length)
                let along2 = ((curve.c.x - curve.a.x) * dx + (curve.c.y - curve.a.y) * dy) / (length * length)
                flat = max(first, second) <= tolerance && along1 >= 0 && along1 <= 1 && along2 >= 0 && along2 <= 1
            } else {
                flat = max(hypot(curve.b.x - curve.a.x, curve.b.y - curve.a.y),
                           hypot(curve.c.x - curve.a.x, curve.c.y - curve.a.y)) <= tolerance
            }
            if flat || curve.depth >= 12 { points.append(curve.d); continue }
            let ab = middle(curve.a, curve.b), bc = middle(curve.b, curve.c), cd = middle(curve.c, curve.d)
            let abc = middle(ab, bc), bcd = middle(bc, cd), center = middle(abc, bcd)
            stack.append(Pending(a: center, b: bcd, c: cd, d: curve.d, depth: curve.depth + 1))
            stack.append(Pending(a: curve.a, b: ab, c: abc, d: center, depth: curve.depth + 1))
        }
        return points
    }
}
