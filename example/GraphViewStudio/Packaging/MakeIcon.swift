// Draws the GraphView Studio app icon: a hub node linked to colored clusters, in the studio's dark theme.
// Usage: swift MakeIcon.swift <output.iconset>
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

struct Node {
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat
    var hex: UInt32
}

let hub = Node(x: 512, y: 500, radius: 62, hex: 0x7C8CFF)
// Four clusters around the hub, each with a lead node and satellites.
let clusters: [(lead: Node, satellites: [Node])] = [
    (Node(x: 300, y: 690, radius: 40, hex: 0x22D3EE),
     [Node(x: 215, y: 760, radius: 20, hex: 0x22D3EE), Node(x: 330, y: 790, radius: 17, hex: 0x22D3EE),
      Node(x: 205, y: 640, radius: 15, hex: 0x22D3EE)]),
    (Node(x: 725, y: 705, radius: 38, hex: 0xA78BFA),
     [Node(x: 815, y: 760, radius: 19, hex: 0xA78BFA), Node(x: 700, y: 805, radius: 15, hex: 0xA78BFA)]),
    (Node(x: 735, y: 305, radius: 42, hex: 0xFB923C),
     [Node(x: 820, y: 360, radius: 18, hex: 0xFB923C), Node(x: 800, y: 225, radius: 21, hex: 0xFB923C),
      Node(x: 680, y: 210, radius: 14, hex: 0xFB923C)]),
    (Node(x: 290, y: 310, radius: 36, hex: 0x4ADE80),
     [Node(x: 200, y: 260, radius: 18, hex: 0x4ADE80), Node(x: 260, y: 205, radius: 14, hex: 0x4ADE80)]),
]
// Links between clusters, besides hub and cluster links.
let crossLinks: [(Node, Node)] = [
    (clusters[0].lead, clusters[1].lead), (clusters[2].lead, clusters[3].lead), (clusters[1].lead, clusters[2].lead),
]

func drawIcon(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let context = graphics.cgContext
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)
    // Work top-down, like the design grid.
    context.translateBy(x: 0, y: 1024)
    context.scaleBy(x: 1, y: -1)
    context.setAllowsAntialiasing(true)
    context.interpolationQuality = .high

    // Body: the macOS icon grid's 824-point rounded square with its drop shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.45))
    context.addPath(bodyPath)
    context.setFillColor(color(0x0D0F13))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(bodyPath)
    context.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let background = CGGradient(colorsSpace: space, colors: [color(0x1D2230), color(0x0B0D11)] as CFArray,
                                locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let halo = CGGradient(colorsSpace: space, colors: [color(0x7C8CFF, 0.30), color(0x7C8CFF, 0)] as CFArray,
                          locations: [0, 1])!
    context.drawRadialGradient(halo, startCenter: CGPoint(x: hub.x, y: hub.y), startRadius: 0,
                               endCenter: CGPoint(x: hub.x, y: hub.y), endRadius: 420, options: [])

    // The canvas dot grid, faint, skipped at small sizes where it turns to noise.
    if size >= 128 {
        context.setFillColor(color(0xFFFFFF, 0.07))
        var y: CGFloat = 132
        while y < 924 {
            var x: CGFloat = 132
            while x < 924 {
                context.fillEllipse(in: CGRect(x: x - 3, y: y - 3, width: 6, height: 6))
                x += 48
            }
            y += 48
        }
    }

    // The graph sits a little inside the body so the group blobs clear its edge.
    context.saveGState()
    context.translateBy(x: 512, y: 512)
    context.scaleBy(x: 0.88, y: 0.88)
    context.translateBy(x: -512, y: -512)

    // Soft group blobs behind each cluster, like the Groups view.
    for cluster in clusters {
        let members = [cluster.lead] + cluster.satellites
        let cx = members.map(\.x).reduce(0, +) / CGFloat(members.count)
        let cy = members.map(\.y).reduce(0, +) / CGFloat(members.count)
        let reach = members.map { hypot($0.x - cx, $0.y - cy) + $0.radius }.max()! + 30
        let blob = CGGradient(colorsSpace: space, colors: [color(cluster.lead.hex, 0.20), color(cluster.lead.hex, 0.03)] as CFArray,
                              locations: [0, 1])!
        context.saveGState()
        context.addEllipse(in: CGRect(x: cx - reach, y: cy - reach, width: reach * 2, height: reach * 2))
        context.clip()
        context.drawRadialGradient(blob, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                   endCenter: CGPoint(x: cx, y: cy), endRadius: reach, options: [])
        context.restoreGState()
        context.addEllipse(in: CGRect(x: cx - reach, y: cy - reach, width: reach * 2, height: reach * 2))
        context.setStrokeColor(color(cluster.lead.hex, 0.35))
        context.setLineWidth(3)
        context.strokePath()
    }

    // Links: gentle curves, colored from their end node.
    func link(_ a: Node, _ b: Node, width: CGFloat, alpha: CGFloat) {
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let dx = b.x - a.x, dy = b.y - a.y
        let bend: CGFloat = 0.12
        let control = CGPoint(x: mid.x - dy * bend, y: mid.y + dx * bend)
        context.move(to: CGPoint(x: a.x, y: a.y))
        context.addQuadCurve(to: CGPoint(x: b.x, y: b.y), control: control)
        context.setStrokeColor(color(b.hex, alpha))
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.strokePath()
    }
    for (a, b) in crossLinks { link(a, b, width: 5, alpha: 0.30) }
    for cluster in clusters {
        for satellite in cluster.satellites { link(cluster.lead, satellite, width: 5, alpha: 0.55) }
        link(hub, cluster.lead, width: 9, alpha: 0.85)
    }

    // Nodes: a glow, a filled disc and a light rim.
    func node(_ n: Node, glow: CGFloat) {
        context.saveGState()
        context.setShadow(offset: .zero, blur: glow, color: color(n.hex, 0.9))
        context.setFillColor(color(n.hex))
        context.fillEllipse(in: CGRect(x: n.x - n.radius, y: n.y - n.radius, width: n.radius * 2, height: n.radius * 2))
        context.restoreGState()
        let inner = n.radius * 0.42
        context.setFillColor(color(0xFFFFFF, 0.35))
        context.fillEllipse(in: CGRect(x: n.x - n.radius * 0.45 - inner / 2, y: n.y - n.radius * 0.45 - inner / 2,
                                       width: inner, height: inner))
    }
    for cluster in clusters {
        for satellite in cluster.satellites { node(satellite, glow: 14) }
        node(cluster.lead, glow: 26)
    }
    // The hub: a selection ring, as the canvas draws the selected node.
    context.setStrokeColor(color(0xFFFFFF, 0.9))
    context.setLineWidth(10)
    let ring = hub.radius + 22
    context.strokeEllipse(in: CGRect(x: hub.x - ring, y: hub.y - ring, width: ring * 2, height: ring * 2))
    node(hub, glow: 50)
    context.restoreGState()

    // A thin top highlight on the body edge.
    context.restoreGState()
    context.addPath(bodyPath)
    context.setStrokeColor(color(0xFFFFFF, 0.10))
    context.setLineWidth(3)
    context.strokePath()
    graphics.flushGraphics()
    return rep
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for factor in scales {
        let name = factor == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        let data = drawIcon(size: points * factor).representation(using: .png, properties: [:])!
        try data.write(to: output.appendingPathComponent(name))
    }
}
