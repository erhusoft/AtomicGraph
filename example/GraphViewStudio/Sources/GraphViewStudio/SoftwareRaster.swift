import AppKit
import simd

/// A node image for ``SoftwareRaster``: premultiplied 8-bit pixels (memory order RGBA) in `colorSpace` (sRGB by
/// default), rows from the top of the image as Core Graphics rendered it, plus the same pixels as a `CGImage` for drawing
/// it with Core Graphics.
final class RasterSprite: @unchecked Sendable {
    let width: Int
    let height: Int
    let pixels: UnsafeMutablePointer<UInt32>
    let colorSpace: CGColorSpace
    private(set) var image: CGImage!

    /// Renders `draw` into a new sprite of `width × height` pixels; the context is unscaled, with its origin at the
    /// bottom left like any Core Graphics bitmap.
    init?(width: Int, height: Int, colorSpace: CGColorSpace = SoftwareRaster.sRGB, draw: (CGContext) -> Void) {
        guard width > 0, height > 0 else { return nil }
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        pixels = .allocate(capacity: width * height)
        pixels.initialize(repeating: 0, count: width * height)
        guard let context = CGContext(data: pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        image = context.makeImage()
        guard image != nil else { return nil }
    }

    deinit { pixels.deallocate() }
}

/// Thin anti-aliased line segments and pre-rendered sprites, rasterized in software into one premultiplied RGBA image
/// and drawn with a single call.
///
/// Core Graphics strokes a few thousand long, overlapping hairlines very slowly: it builds a coverage mask per path and
/// blends it over the path's whole bounding box, about 17 µs a link at 2× (a 16,700-link map took 100–300 ms a frame);
/// and it blends ten thousand node images at a few nanoseconds a pixel on one thread. Here every link costs only the
/// pixels it touches: each column (or row) along its major axis gets the area of the line's cross-section that falls
/// in each pixel, blended source-over in premultiplied 8-bit like Core Graphics does; sprites are copied on whole
/// pixels. The image is split into horizontal bands rasterized in parallel; every band walks the lines and then the
/// sprites in order and writes only its own rows, so the result does not depend on the number of threads.
///
/// Colors are packed and blended in sRGB, as they always were. Give ``colorSpace`` the destination's
/// (``drawingSpace(of:)``): when that space is sRGB's tone curve with other primaries (Display P3), each band converts
/// its own finished pixels to it in parallel (``SoftwareRasterConversion``) and Core Graphics copies the image as is;
/// that conversion, done by Core Graphics on one thread, cost more than rasterizing. Any other space gets an sRGB image
/// that Core Graphics converts.
///
/// Filled polygons are added in view points with ``addFill(_:color:)``, lines with ``add(_:_:style:)``, sprites with
/// ``addSprite(_:centeredAt:)``; all fills are drawn before all lines, and all lines before all sprites. ``draw(in:cache:)`` blends the result into a flipped view's context.
struct SoftwareRaster {
    /// How one group of links is drawn.
    struct Style: Equatable {
        /// Premultiplied 8-bit color, packed R | G << 8 | B << 16 | A << 24 (memory order RGBA).
        var color: UInt32
        /// Stroke width in device pixels.
        var width: Float
        /// Dash pattern in device pixels (on, off), or `nil` for a solid line.
        var dash: (on: Float, off: Float)?

        static func == (lhs: Style, rhs: Style) -> Bool {
            lhs.color == rhs.color && lhs.width == rhs.width && lhs.dash?.on == rhs.dash?.on && lhs.dash?.off == rhs.dash?.off
        }
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// The area drawn into, in view points, and the device pixels per point.
    let bounds: CGRect
    let scale: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int
    /// The space of the destination the image is made for; colors are blended in sRGB and sprites are sRGB.
    let colorSpace: CGColorSpace
    private(set) var styles: [Style] = []
    /// x0, y0, x1, y1 per segment, in device pixels from the top left of ``bounds``.
    private(set) var coordinates: [Float] = []
    private(set) var styleOf: [Int32] = []
    /// The sprites stamped, kept alive with the raster, and where: sprite index, left and top device pixel.
    private(set) var sprites: [RasterSprite] = []
    private var spriteIndex: [ObjectIdentifier: Int32] = [:]
    private(set) var stamps: [Int32] = []
    /// The filled polygons: their vertices (x, y in device pixels), and per polygon its first vertex, its vertex count,
    /// its packed color and its bounds (min x, min y, max x, max y).
    private(set) var fillPoints: [Float] = []
    private(set) var fillRanges: [Int32] = []
    private(set) var fillColors: [UInt32] = []
    private(set) var fillBounds: [Float] = []

    var segmentCount: Int { styleOf.count }
    var stampCount: Int { stamps.count / 3 }
    var fillCount: Int { fillColors.count }
    var isEmpty: Bool { styleOf.isEmpty && stamps.isEmpty && fillColors.isEmpty }

    /// `scale` is rounded to whole device pixels per point, as sprites are placed on whole pixels.
    init(bounds: CGRect, scale: CGFloat, colorSpace: CGColorSpace = SoftwareRaster.sRGB) {
        self.bounds = bounds
        self.scale = max(1, scale.rounded())
        self.colorSpace = colorSpace
        pixelWidth = max(0, Int((bounds.width * self.scale).rounded(.up)))
        pixelHeight = max(0, Int((bounds.height * self.scale).rounded(.up)))
    }

    /// The destination space of `context` when it is an 8-bit RGB space, else sRGB.
    static func drawingSpace(of context: CGContext) -> CGColorSpace {
        guard let space = context.colorSpace, space.model == .rgb, space.numberOfComponents == 3,
              !CGColorSpaceUsesExtendedRange(space) else { return sRGB }
        return space
    }

    /// The space the image is tagged with: ``colorSpace`` when the bands can convert to it, else sRGB.
    var imageSpace: CGColorSpace { SoftwareRasterConversion.to(colorSpace) == nil ? Self.sRGB : colorSpace }

    /// Registers a style: `width` and `dash` in view points, `color` with its alpha already applied.
    mutating func addStyle(color: NSColor, width: CGFloat, dash: (on: CGFloat, off: CGFloat)? = nil) -> Int {
        let style = Style(color: Self.pack(color), width: Float(width * scale),
                          dash: dash.map { (Float($0.on * scale), Float($0.off * scale)) })
        if let index = styles.firstIndex(of: style) { return index }
        styles.append(style)
        return styles.count - 1
    }

    /// Adds a segment between two points in view coordinates.
    mutating func add(_ a: CGPoint, _ b: CGPoint, style: Int) {
        let x0 = Float((a.x - bounds.minX) * scale), y0 = Float((a.y - bounds.minY) * scale)
        let x1 = Float((b.x - bounds.minX) * scale), y1 = Float((b.y - bounds.minY) * scale)
        guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite else { return }
        coordinates.append(x0)
        coordinates.append(y0)
        coordinates.append(x1)
        coordinates.append(y1)
        styleOf.append(Int32(style))
    }

    /// Fills a closed polygon given in view coordinates (nonzero winding, anti-aliased by the exact area of each pixel
    /// it covers) with `color`, its alpha already applied.
    mutating func addFill(_ polygon: [CGPoint], color: NSColor) {
        guard polygon.count >= 3 else { return }
        let first = fillPoints.count / 2
        var minX = Float.infinity, minY = Float.infinity, maxX = -Float.infinity, maxY = -Float.infinity
        for point in polygon {
            let x = Float((point.x - bounds.minX) * scale), y = Float((point.y - bounds.minY) * scale)
            guard x.isFinite, y.isFinite else {
                fillPoints.removeSubrange((first * 2)...)
                return
            }
            fillPoints.append(x)
            fillPoints.append(y)
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
        guard maxX > 0, maxY > 0, minX < Float(pixelWidth), minY < Float(pixelHeight) else {
            fillPoints.removeSubrange((first * 2)...)
            return
        }
        fillRanges.append(Int32(first))
        fillRanges.append(Int32(polygon.count))
        fillColors.append(Self.pack(color))
        fillBounds += [minX, minY, maxX, maxY]
    }

    /// Stamps a sprite centered on a point in view coordinates, on whole device pixels (as `NodeSpriteCache` drew its
    /// images with Core Graphics). Like a `CGImage` drawn in a flipped view, its first row lands at the bottom. The
    /// sprite's pixels must be in ``colorSpace``.
    mutating func addSprite(_ sprite: RasterSprite, centeredAt point: CGPoint) {
        let left = ((point.x - bounds.minX - CGFloat(sprite.width) / scale / 2) * scale).rounded()
        let top = ((point.y - bounds.minY - CGFloat(sprite.height) / scale / 2) * scale).rounded()
        guard left.isFinite, top.isFinite, left > -CGFloat(sprite.width), top > -CGFloat(sprite.height),
              left < CGFloat(pixelWidth), top < CGFloat(pixelHeight) else { return }
        let index: Int32
        if let known = spriteIndex[ObjectIdentifier(sprite)] {
            index = known
        } else {
            index = Int32(sprites.count)
            sprites.append(sprite)
            spriteIndex[ObjectIdentifier(sprite)] = index
        }
        stamps.append(index)
        stamps.append(Int32(left))
        stamps.append(Int32(top))
    }

    /// A color as premultiplied 8-bit sRGB.
    static func pack(_ color: NSColor) -> UInt32 {
        let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) ?? .gray
        return pack(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent)
    }

    private static func pack(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) -> UInt32 {
        let alpha = max(0, min(1, alpha))
        func channel(_ value: CGFloat) -> UInt32 { UInt32((max(0, min(1, value)) * alpha * 255).rounded()) }
        return channel(red) | channel(green) << 8 | channel(blue) << 16 | UInt32((alpha * 255).rounded()) << 24
    }

    /// Whether `other` would rasterize to exactly the same image: same area, space, styles, segments and stamps of the
    /// same sprite objects.
    func hasSameContent(as other: SoftwareRaster) -> Bool {
        guard bounds == other.bounds, scale == other.scale, pixelWidth == other.pixelWidth, pixelHeight == other.pixelHeight,
              colorSpace == other.colorSpace, styles == other.styles, styleOf == other.styleOf, stamps == other.stamps,
              sprites.count == other.sprites.count, coordinates == other.coordinates, fillColors == other.fillColors,
              fillRanges == other.fillRanges, fillPoints == other.fillPoints else { return false }
        for index in sprites.indices where sprites[index] !== other.sprites[index] { return false }
        return true
    }

    /// Rasterizes the segments; `nil` when there is nothing to draw.
    func makeImage() -> CGImage? {
        guard !isEmpty, pixelWidth > 0, pixelHeight > 0,
              let data = NSMutableData(length: pixelWidth * pixelHeight * 4) else { return nil }
        let pixels = data.mutableBytes.bindMemory(to: UInt32.self, capacity: pixelWidth * pixelHeight)
        let spritePixels = sprites.map { UnsafePointer($0.pixels) }
        // Every style's color at each of the 256 coverage levels, so a pixel costs one multiply instead of two.
        let shades = styles.flatMap { style in (0...255).map { SoftwareRasterJob.multiply(style.color, UInt32($0)) } }
        let spriteSizes = sprites.flatMap { [Int32($0.width), Int32($0.height)] }
        let fillShades = fillColors.flatMap { color in (0...255).map { SoftwareRasterJob.multiply(color, UInt32($0)) } }
        let fills = SoftwareRasterFills(points: fillPoints, ranges: fillRanges, shades: fillShades, bounds: fillBounds)
        let conversion = SoftwareRasterConversion.to(colorSpace)
        coordinates.withUnsafeBufferPointer { coordinates in
        styleOf.withUnsafeBufferPointer { styleOf in
        styles.withUnsafeBufferPointer { styles in
        shades.withUnsafeBufferPointer { shades in
        stamps.withUnsafeBufferPointer { stamps in
        spritePixels.withUnsafeBufferPointer { spritePixels in
        spriteSizes.withUnsafeBufferPointer { spriteSizes in
            let job = SoftwareRasterJob(pixels: pixels, width: pixelWidth, height: pixelHeight,
                                        coordinates: coordinates.baseAddress, styleOf: styleOf.baseAddress,
                                        styles: styles.baseAddress, shades: shades.baseAddress, count: styleOf.count,
                                        stamps: stamps.baseAddress, stampCount: stamps.count / 3,
                                        spritePixels: spritePixels.baseAddress, spriteSizes: spriteSizes.baseAddress, fills: fills,
                                        conversion: conversion)
            // A band is at least 16 rows; small batches are not worth the threads. Four bands per core even out dense
            // and empty bands, and fast and slow cores.
            let bands = styleOf.count + stamps.count / 3 + fillPoints.count / 2 < 400 ? 1
                : max(1, min(ProcessInfo.processInfo.activeProcessorCount * 4, pixelHeight / 16))
            if bands == 1 {
                job.run(rows: 0..<pixelHeight)
            } else {
                let height = pixelHeight
                DispatchQueue.concurrentPerform(iterations: bands) { @Sendable band in
                    job.run(rows: (height * band / bands)..<(height * (band + 1) / bands))
                }
            }
        } } } } } } }
        withExtendedLifetime(fills) {}
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixelWidth * 4,
                       space: conversion == nil ? Self.sRGB : colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Blends the segments into a flipped context, one device pixel per image pixel; with a `cache`, an image whose
    /// content did not change since its last draw is not rasterized again.
    func draw(in context: CGContext, cache: SoftwareRasterCache? = nil) {
        guard let image = cache.map({ $0.image(for: self) }) ?? makeImage() else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: bounds.minX, y: bounds.minY + CGFloat(pixelHeight) / scale)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(pixelWidth) / scale, height: CGFloat(pixelHeight) / scale))
        context.restoreGState()
    }
}

/// The last image of a ``SoftwareRaster`` and what it was made from, so a redraw that adds exactly the same lines and
/// sprites (nothing moved, only something else on screen changed) costs a comparison instead of a rasterization.
final class SoftwareRasterCache {
    private var content: SoftwareRaster?
    private var image: CGImage?
    /// Images rasterized so far, for tests.
    private(set) var renderCount = 0

    func image(for raster: SoftwareRaster) -> CGImage? {
        if let content, content.hasSameContent(as: raster) { return image }
        content = raster
        image = raster.makeImage()
        renderCount += 1
        return image
    }

    /// Forgets the image (for example when the view leaves the screen), releasing its memory.
    func removeAll() {
        content = nil
        image = nil
    }
}

/// Something drawn with Core Graphics into an image of whole device pixels, kept while what it shows (its key) and where
/// it goes do not change: a redraw then blends the image instead of drawing it again. For what costs more to draw than
/// to blend, such as blurred glows and thousands of tiny dots. What changes every frame (a moving layout, a camera that
/// follows it) is drawn directly: the image is made only when the same drawing is asked for twice in a row.
final class CachedDrawing<Key: Equatable> {
    private var key: Key?
    private var rect = CGRect.null
    private var scale: CGFloat = 0
    private var space: CGColorSpace?
    private var image: CGImage?
    /// The last drawing made directly, to cache when it comes again.
    private var missed: (key: Key, rect: CGRect, scale: CGFloat, space: CGColorSpace)?
    /// Images drawn so far, for tests.
    private(set) var renderCount = 0

    /// Draws what `render` draws inside `rect` (view points of a flipped view; `render` gets the same coordinates).
    /// `render` also gets the factor to multiply shadow sizes by: a view's context measures shadows in points, the
    /// image's context in its pixels.
    func draw(in context: CGContext, rect: CGRect, key: Key, render: (CGContext, _ shadowScale: CGFloat) -> Void) {
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a).rounded())
        let minX = (rect.minX * scale).rounded(.down), minY = (rect.minY * scale).rounded(.down)
        let maxX = (rect.maxX * scale).rounded(.up), maxY = (rect.maxY * scale).rounded(.up)
        guard maxX > minX, maxY > minY, (maxX - minX) * (maxY - minY) < 100_000_000 else { return }
        let aligned = CGRect(x: minX / scale, y: minY / scale, width: (maxX - minX) / scale, height: (maxY - minY) / scale)
        let space = SoftwareRaster.drawingSpace(of: context)
        if image == nil || self.key != key || self.rect != aligned || self.scale != scale || self.space != space {
            guard let missed, missed.key == key, missed.rect == aligned, missed.scale == scale, missed.space == space else {
                self.missed = (key, aligned, scale, space)
                image = nil
                self.key = nil
                context.saveGState()
                context.clip(to: aligned)
                render(context, 1)
                context.restoreGState()
                return
            }
            self.missed = nil
            let width = Int(maxX - minX), height = Int(maxY - minY)
            guard let offscreen = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // Flipped, in view points, like the view.
            offscreen.translateBy(x: 0, y: CGFloat(height))
            offscreen.scaleBy(x: scale, y: -scale)
            offscreen.translateBy(x: -aligned.minX, y: -aligned.minY)
            render(offscreen, scale)
            image = offscreen.makeImage()
            self.key = key
            self.rect = aligned
            self.scale = scale
            self.space = space
            renderCount += 1
        }
        guard let image else { return }
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: aligned.minX, y: aligned.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: aligned.size))
        context.restoreGState()
    }

    func removeAll() {
        key = nil
        image = nil
        missed = nil
    }
}

/// sRGB pixels to another RGB space with the sRGB tone curve (Display P3): decode each channel, mix them with the 3×3
/// matrix between the two spaces' primaries, encode again. Built once per space from Core Graphics' own conversion of
/// the primaries, and used only after it gives Core Graphics' answer, within one 8-bit step, for a lattice of colors.
final class SoftwareRasterConversion: @unchecked Sendable {
    /// Linear light of each 8-bit premultiplied sRGB value `c` at alpha `a`, at `a << 8 | c`: the value is
    /// unpremultiplied (rounded, at most 255) and decoded, so a pixel needs no division.
    private let linear: UnsafeMutablePointer<Float>
    /// Row-major: destination channel `row` = Σ matrix[row * 3 + column] × sRGB channel `column`, in linear light.
    private let matrix: (Float, Float, Float, Float, Float, Float, Float, Float, Float)
    /// The 8-bit encoded value of linear light `index / 4096`.
    private let encode: UnsafeMutablePointer<UInt8>

    private init(matrix: [Float]) {
        self.matrix = (matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5], matrix[6], matrix[7], matrix[8])
        var decoded = [Float](repeating: 0, count: 256)
        for value in 0..<256 { decoded[value] = Self.decode(Float(value) / 255) }
        linear = .allocate(capacity: 65536)
        for alpha in 0..<256 {
            for value in 0..<256 {
                let straight = alpha == 0 ? 0 : min(255, (value * 255 + alpha / 2) / alpha)
                linear[alpha << 8 | value] = decoded[straight]
            }
        }
        encode = .allocate(capacity: 4097)
        for index in 0...4096 { encode[index] = UInt8((Self.encode(Float(index) / 4096) * 255).rounded()) }
    }

    deinit {
        linear.deallocate()
        encode.deallocate()
    }

    private static func decode(_ value: Float) -> Float {
        value <= 0.04045 ? value / 12.92 : powf((value + 0.055) / 1.055, 2.4)
    }

    private static func encode(_ value: Float) -> Float {
        value <= 0.0031308 ? value * 12.92 : 1.055 * powf(value, 1 / 2.4) - 0.055
    }

    nonisolated(unsafe) private static var last: (space: CGColorSpace, conversion: SoftwareRasterConversion?)?
    private static let lock = NSLock()

    /// The conversion from sRGB to `space`, or `nil` for sRGB itself and for a space it would not convert to exactly.
    static func to(_ space: CGColorSpace) -> SoftwareRasterConversion? {
        lock.lock()
        defer { lock.unlock() }
        if let last, last.space === space { return last.conversion }
        if let last, last.space == space {
            self.last = (space, last.conversion)
            return last.conversion
        }
        let conversion = space == SoftwareRaster.sRGB ? nil : make(space)
        last = (space, conversion)
        return conversion
    }

    private static func coreGraphics(_ rgb: [CGFloat], to space: CGColorSpace) -> [Float]? {
        guard let color = CGColor(colorSpace: SoftwareRaster.sRGB, components: rgb + [1])?
                .converted(to: space, intent: .relativeColorimetric, options: nil),
              let components = color.components, components.count >= 3 else { return nil }
        return components.prefix(3).map { Float($0) }
    }

    private static func make(_ space: CGColorSpace) -> SoftwareRasterConversion? {
        guard space.model == .rgb, space.numberOfComponents == 3 else { return nil }
        var matrix = [Float](repeating: 0, count: 9)
        for column in 0..<3 {
            var primary: [CGFloat] = [0, 0, 0]
            primary[column] = 1
            guard let converted = coreGraphics(primary, to: space) else { return nil }
            for row in 0..<3 { matrix[row * 3 + column] = decode(converted[row]) }
        }
        let conversion = SoftwareRasterConversion(matrix: matrix)
        let levels: [UInt8] = [0, 9, 40, 90, 128, 170, 215, 255]
        for red in levels {
            for green in levels {
                for blue in levels {
                    guard let expected = coreGraphics([CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255], to: space)
                    else { return nil }
                    var pixel = UInt32(red) | UInt32(green) << 8 | UInt32(blue) << 16 | 0xFF00_0000
                    conversion.convert(&pixel, count: 1)
                    for channel in 0..<3 where abs(Float((pixel >> UInt32(channel * 8)) & 0xFF) - expected[channel] * 255) > 1.01 {
                        return nil
                    }
                }
            }
        }
        return conversion
    }

    /// Converts premultiplied sRGB pixels in place; each color is converted at full alpha, then premultiplied again
    /// (rounded, as `(x × alpha + 127) / 255`). Runs of one color, as in a fill, are converted once.
    func convert(_ pixels: UnsafeMutablePointer<UInt32>, count: Int) {
        let m = matrix
        let linear = linear, encode = encode
        var lastIn: UInt32 = 0, lastOut: UInt32 = 0
        for index in 0..<count {
            let pixel = pixels[index]
            guard pixel > 0x00FF_FFFF else { continue }
            if pixel == lastIn {
                pixels[index] = lastOut
                continue
            }
            let alpha = pixel >> 24
            let row = Int(alpha) << 8
            let r = linear[row | Int(pixel & 0xFF)], g = linear[row | Int((pixel >> 8) & 0xFF)]
            let b = linear[row | Int((pixel >> 16) & 0xFF)]
            var outRed = UInt32(encode[Int(max(0, min(1, m.0 * r + m.1 * g + m.2 * b)) * 4096 + 0.5)])
            var outGreen = UInt32(encode[Int(max(0, min(1, m.3 * r + m.4 * g + m.5 * b)) * 4096 + 0.5)])
            var outBlue = UInt32(encode[Int(max(0, min(1, m.6 * r + m.7 * g + m.8 * b)) * 4096 + 0.5)])
            if alpha < 255 {
                // (x × alpha + 127) / 255 for x × alpha below 65,536, without dividing.
                var t = outRed * alpha + 128
                outRed = (t + t >> 8) >> 8
                t = outGreen * alpha + 128
                outGreen = (t + t >> 8) >> 8
                t = outBlue * alpha + 128
                outBlue = (t + t >> 8) >> 8
            }
            lastIn = pixel
            lastOut = outRed | outGreen << 8 | outBlue << 16 | alpha << 24
            pixels[index] = lastOut
        }
    }
}

/// The polygons of a ``SoftwareRaster`` in buffers the band jobs read from any thread.
private final class SoftwareRasterFills: @unchecked Sendable {
    let points: UnsafeMutableBufferPointer<Float>
    let ranges: UnsafeMutableBufferPointer<Int32>
    let shades: UnsafeMutableBufferPointer<UInt32>
    let bounds: UnsafeMutableBufferPointer<Float>
    var count: Int { ranges.count / 2 }

    init(points: [Float], ranges: [Int32], shades: [UInt32], bounds: [Float]) {
        func copy<T>(_ array: [T]) -> UnsafeMutableBufferPointer<T> {
            let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: array.count)
            _ = buffer.initialize(from: array)
            return buffer
        }
        self.points = copy(points)
        self.ranges = copy(ranges)
        self.shades = copy(shades)
        self.bounds = copy(bounds)
    }

    deinit {
        points.deallocate()
        ranges.deallocate()
        shades.deallocate()
        bounds.deallocate()
    }
}

/// One band of a ``SoftwareRaster``, on raw buffers shared by the worker threads. Reads the segments and sprites; writes only the
/// pixels of its own rows.
private struct SoftwareRasterJob: @unchecked Sendable {
    let pixels: UnsafeMutablePointer<UInt32>
    let width: Int
    let height: Int
    let coordinates: UnsafePointer<Float>?
    let styleOf: UnsafePointer<Int32>?
    let styles: UnsafePointer<SoftwareRaster.Style>?
    /// 256 coverage levels of each style's color.
    let shades: UnsafePointer<UInt32>?
    let count: Int
    let stamps: UnsafePointer<Int32>?
    let stampCount: Int
    let spritePixels: UnsafePointer<UnsafePointer<UInt32>>?
    let spriteSizes: UnsafePointer<Int32>?
    let fills: SoftwareRasterFills
    let conversion: SoftwareRasterConversion?

    func run(rows: Range<Int>) {
        guard !rows.isEmpty else { return }
        if fills.count > 0 { runFills(rows: rows) }
        if let coordinates, let styleOf, let styles, let shades {
            runLines(rows: rows, coordinates: coordinates, styleOf: styleOf, styles: styles, shades: shades)
        }
        if let stamps, let spritePixels, let spriteSizes { runSprites(rows: rows, stamps: stamps, spritePixels: spritePixels, sizes: spriteSizes) }
        conversion?.convert(pixels + rows.lowerBound * width, count: rows.count * width)
    }

    /// Source-over of every polygon over the band's rows, in order. Each polygon's edges add, per pixel, the signed area
    /// they leave to their right (as font rasterizers do); a running sum along each row turns that into the share of the
    /// pixel inside the polygon, so every pixel gets its exact coverage at the cost of the edges plus one pass per row.
    private func runFills(rows: Range<Int>) {
        var buffer: UnsafeMutablePointer<Float>?
        defer { buffer?.deallocate() }
        for fill in 0..<fills.count {
            let minX = fills.bounds[fill * 4], minY = fills.bounds[fill * 4 + 1]
            let maxX = fills.bounds[fill * 4 + 2], maxY = fills.bounds[fill * 4 + 3]
            let top = max(rows.lowerBound, Int(minY.rounded(.down))), bottom = min(rows.upperBound, Int(maxY.rounded(.up)))
            let left = max(0, Int(minX.rounded(.down))), right = min(width, Int(maxX.rounded(.up)))
            guard top < bottom, left < right else { continue }
            // Cells `left..<right`, plus one past the right edge for the last area term.
            let stride = right - left + 2
            if buffer == nil { buffer = .allocate(capacity: rows.count * (width + 2)) }
            guard let accumulation = buffer else { return }
            accumulation.update(repeating: 0, count: (bottom - top) * stride)
            let first = Int(fills.ranges[fill * 2]), count = Int(fills.ranges[fill * 2 + 1])
            let points = fills.points.baseAddress! + first * 2
            for index in 0..<count {
                let next = index + 1 == count ? 0 : index + 1
                accumulateEdge(x0: points[index * 2], y0: points[index * 2 + 1], x1: points[next * 2], y1: points[next * 2 + 1],
                               into: accumulation, stride: stride, left: Float(left), right: Float(right), top: top, bottom: bottom)
            }
            let shades = fills.shades.baseAddress! + fill * 256
            for row in top..<bottom {
                let cells = accumulation + (row - top) * stride
                let destination = pixels + row * width + left
                var sum: Float = 0
                for column in 0..<(right - left) {
                    sum += cells[column]
                    let level = Int(min(1, abs(sum)) * 255 + 0.5)
                    guard level > 0 else { continue }
                    let shade = shades[level]
                    destination[column] = shade &+ Self.multiply(destination[column], 255 - (shade >> 24))
                }
            }
        }
    }

    /// Adds one polygon edge's signed areas to the rows `top..<bottom` of `accumulation`, whose cell 0 is pixel column
    /// `left`. The parts of the edge left of `left` count as a vertical edge on it (they cover the whole row to their
    /// right); the parts right of `right` cover nothing drawn.
    @inline(__always)
    private func accumulateEdge(x0: Float, y0: Float, x1: Float, y1: Float, into accumulation: UnsafeMutablePointer<Float>, stride: Int,
                                left: Float, right: Float, top: Int, bottom: Int) {
        guard y0 != y1 else { return }
        let direction: Float = y0 < y1 ? 1 : -1
        let (ax, ay, bx, by) = y0 < y1 ? (x0, y0, x1, y1) : (x1, y1, x0, y0)
        let firstRow = max(top, Int(ay.rounded(.down))), endRow = min(bottom, Int(by.rounded(.up)))
        guard firstRow < endRow else { return }
        let dxdy = (bx - ax) / (by - ay)
        for row in firstRow..<endRow {
            let rowTop = max(ay, Float(row)), rowBottom = min(by, Float(row + 1))
            guard rowBottom > rowTop else { continue }
            let xTop = ax + (rowTop - ay) * dxdy, xBottom = ax + (rowBottom - ay) * dxdy
            let cells = accumulation + (row - top) * stride
            // Split the piece where it crosses `left` and `right`: left of `left` it becomes vertical on it, right of
            // `right` it is dropped. `2` marks a cut that does not exist.
            let span = xBottom - xTop
            var cutLeft: Float = 2, cutRight: Float = 2
            if (xTop - left) * (xBottom - left) < 0 { cutLeft = (left - xTop) / span }
            if (xTop - right) * (xBottom - right) < 0 { cutRight = (right - xTop) / span }
            let firstCut = min(cutLeft, cutRight), secondCut = max(cutLeft, cutRight)
            let rowHeight = (rowBottom - rowTop) * direction
            func piece(_ from: Float, _ to: Float) {
                guard to > from else { return }
                var startX = xTop + span * from, endX = xTop + span * to
                let middle = (startX + endX) * 0.5
                if middle >= right { return }
                if middle <= left { startX = left; endX = left }
                addArea(from: min(max(startX, left), right) - left, to: min(max(endX, left), right) - left,
                        height: rowHeight * (to - from), into: cells)
            }
            piece(0, min(firstCut, 1))
            if firstCut < 1 { piece(firstCut, min(secondCut, 1)) }
            if secondCut < 1 { piece(secondCut, 1) }
        }
    }

    /// The signed coverage of a piece of edge inside one row, from `x0` to `x1` (cells relative to the row's first),
    /// `height` high: the cells right of it get `height`, the cells it crosses the share right of it.
    @inline(__always)
    private func addArea(from xa: Float, to xb: Float, height d: Float, into cells: UnsafeMutablePointer<Float>) {
        let x0 = min(xa, xb), x1 = max(xa, xb)
        let x0Floor = x0.rounded(.down), x1Ceil = x1.rounded(.up)
        let x0i = Int(x0Floor), x1i = Int(x1Ceil)
        if x1i <= x0i + 1 {
            let middle = 0.5 * (xa + xb) - x0Floor
            cells[x0i] += d - d * middle
            cells[x0i + 1] += d * middle
            return
        }
        let s = 1 / (x1 - x0)
        let x0f = x0 - x0Floor
        let a0 = 0.5 * s * (1 - x0f) * (1 - x0f)
        let x1f = x1 - x1Ceil + 1
        let am = 0.5 * s * x1f * x1f
        cells[x0i] += d * a0
        if x1i == x0i + 2 {
            cells[x0i + 1] += d * (1 - a0 - am)
        } else {
            let a1 = s * (1.5 - x0f)
            cells[x0i + 1] += d * (a1 - a0)
            if x0i + 2 < x1i - 1 {
                for cell in (x0i + 2)..<(x1i - 1) { cells[cell] += d * s }
            }
            let a2 = a1 + Float(x1i - x0i - 3) * s
            cells[x1i - 1] += d * (1 - a2 - am)
        }
        cells[x1i] += d * am
    }

    /// Source-over of every stamp's rows inside the band, its last row at the top (see `addSprite`).
    private func runSprites(rows: Range<Int>, stamps: UnsafePointer<Int32>, spritePixels: UnsafePointer<UnsafePointer<UInt32>>,
                            sizes: UnsafePointer<Int32>) {
        for stamp in 0..<stampCount {
            let sprite = Int(stamps[stamp * 3])
            let left = Int(stamps[stamp * 3 + 1]), top = Int(stamps[stamp * 3 + 2])
            let spriteWidth = Int(sizes[sprite * 2]), spriteHeight = Int(sizes[sprite * 2 + 1])
            let firstRow = max(top, rows.lowerBound), endRow = min(top + spriteHeight, rows.upperBound)
            let firstColumn = max(left, 0), endColumn = min(left + spriteWidth, width)
            guard firstRow < endRow, firstColumn < endColumn else { continue }
            let source = spritePixels[sprite]
            for row in firstRow..<endRow {
                let sourceRow = source + (spriteHeight - 1 - (row - top)) * spriteWidth - left
                let destinationRow = pixels + row * width
                for column in firstColumn..<endColumn {
                    let color = sourceRow[column]
                    let alpha = color >> 24
                    if alpha == 0 { continue }
                    destinationRow[column] = alpha == 255 ? color : color &+ Self.multiply(destinationRow[column], 255 - alpha)
                }
            }
        }
    }

    private func runLines(rows: Range<Int>, coordinates: UnsafePointer<Float>, styleOf: UnsafePointer<Int32>,
                          styles: UnsafePointer<SoftwareRaster.Style>, shades: UnsafePointer<UInt32>) {
        let top = Float(rows.lowerBound), bottom = Float(rows.upperBound)
        for index in 0..<count {
            let style = styles[Int(styleOf[index])]
            let styleShades = shades + Int(styleOf[index]) * 256
            let half = style.width * 0.5 + 1.5
            var x0 = coordinates[index * 4], y0 = coordinates[index * 4 + 1]
            var x1 = coordinates[index * 4 + 2], y1 = coordinates[index * 4 + 3]
            // Reject segments outside the band (with the stroke's reach).
            if max(y0, y1) < top - half || min(y0, y1) > bottom + half { continue }
            if max(x0, x1) < -half || min(x0, x1) > Float(width) + half { continue }
            let dx = x1 - x0, dy = y1 - y0
            let length = (dx * dx + dy * dy).squareRoot()
            guard length > 1e-4 else { continue }
            if abs(dx) >= abs(dy) {
                // x-major: walk columns left to right; `start` is where the dash pattern begins.
                var start: Float = 0
                if x0 > x1 { swap(&x0, &x1); swap(&y0, &y1); start = length }
                runMajor(a0: x0, b0: y0, a1: x1, b1: y1, length: length, dashFromEnd: start > 0, style: style,
                         shades: styleShades, majorLimit: width, minorRange: rows, transposed: false)
            } else {
                var start: Float = 0
                if y0 > y1 { swap(&x0, &x1); swap(&y0, &y1); start = length }
                runMajor(a0: y0, b0: x0, a1: y1, b1: x1, length: length, dashFromEnd: start > 0, style: style,
                         shades: styleShades, majorLimit: height, minorRange: 0..<width, transposed: true, rows: rows)
            }
        }
    }

    /// Walks a segment along its major axis `a` (columns, or rows when `transposed`), spreading the stroke's
    /// cross-section over the minor axis `b`. `a0 <= a1`.
    @inline(__always)
    private func runMajor(a0: Float, b0: Float, a1: Float, b1: Float, length: Float, dashFromEnd: Bool, style: SoftwareRaster.Style,
                          shades: UnsafePointer<UInt32>, majorLimit: Int, minorRange: Range<Int>, transposed: Bool, rows: Range<Int>? = nil) {
        let slope = (b1 - b0) / max(a1 - a0, 1e-6)
        let secant = length / max(a1 - a0, 1e-6)
        // The stroke's extent across the minor axis, and the pixel range it may touch.
        let thickness = min(style.width * secant, style.width * 4 + 2)
        let halfThickness = thickness * 0.5
        var first = Int(max(0, a0.rounded(.down)))
        var last = Int(min(Float(majorLimit - 1), a1.rounded(.down)))
        if transposed, let rows {
            // Rows are the major axis: only this band's rows.
            first = max(first, rows.lowerBound)
            last = min(last, rows.upperBound - 1)
        } else if slope != 0 {
            // Columns whose stroke can reach this band's rows.
            let reach = halfThickness + 1
            let lowA = a0 + (Float(minorRange.lowerBound) - reach - b0) / slope
            let highA = a0 + (Float(minorRange.upperBound) + reach - b0) / slope
            let limit = Float(majorLimit)
            let from = min(max(-1, min(lowA, highA)), limit), to = min(max(-1, max(lowA, highA)), limit)
            first = max(first, Int(from.rounded(.down)))
            last = min(last, Int(to.rounded(.down)))
        } else if b0 + halfThickness + 1 < Float(minorRange.lowerBound) || b0 - halfThickness - 1 > Float(minorRange.upperBound) {
            return
        }
        guard first <= last else { return }
        // A pixel (major, minor) is at `major * majorStride + minor * minorStride`.
        let majorStride = transposed ? width : 1, minorStride = transposed ? 1 : width
        let minorLow = minorRange.lowerBound, minorLast = minorRange.upperBound - 1
        if let dash = style.dash {
            let period = dash.on + dash.off
            for major in first...last {
                let cellStart = Float(major), cellEnd = cellStart + 1
                let from = max(a0, cellStart), to = min(a1, cellEnd)
                let along = to - from
                guard along > 0 else { continue }
                let middle = (from + to) * 0.5
                // Distance along the stroke from its start, against the pattern.
                let travelled = (middle - a0) * secant
                let distance = dashFromEnd ? length - travelled : travelled
                if period > 0 && distance.truncatingRemainder(dividingBy: period) >= dash.on { continue }
                blendColumn(major: major, center: b0 + slope * (middle - a0), halfThickness: halfThickness, weight: along,
                            minorLow: minorLow, minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
            }
            return
        }
        // Cells wholly inside the segment have weight 1 and their middle at `major + 0.5`; only the first and the last
        // cells of a segment are partial.
        let fullFirst = max(first, Int(a0.rounded(.up))), fullEnd = min(last + 1, Int(a1.rounded(.down)))
        if fullFirst >= fullEnd {
            for major in first...last {
                blendPartialCell(major, a0: a0, b0: b0, a1: a1, slope: slope, halfThickness: halfThickness, minorLow: minorLow,
                                 minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
            }
            return
        }
        for major in first..<fullFirst {
            blendPartialCell(major, a0: a0, b0: b0, a1: a1, slope: slope, halfThickness: halfThickness, minorLow: minorLow,
                             minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
        }
        if thickness < 2 {
            // At most three pixels per cell: the cells' arithmetic eight at a time, then their blends.
            var major = fullFirst
            while major + 8 <= fullEnd {
                blendEightCells(major: major, a0: a0, b0: b0, slope: slope, halfThickness: halfThickness, minorLow: minorLow,
                                minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
                major += 8
            }
            while major < fullEnd {
                let cellStart = Float(major)
                let middle = (cellStart + (cellStart + 1)) * 0.5
                blendColumn(major: major, center: b0 + slope * (middle - a0), halfThickness: halfThickness, weight: 1,
                            minorLow: minorLow, minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
                major += 1
            }
        } else {
            for major in fullFirst..<fullEnd {
                let cellStart = Float(major)
                let middle = (cellStart + (cellStart + 1)) * 0.5
                blendColumn(major: major, center: b0 + slope * (middle - a0), halfThickness: halfThickness, weight: 1,
                            minorLow: minorLow, minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
            }
        }
        if fullEnd <= last {
            for major in fullEnd...last {
                blendPartialCell(major, a0: a0, b0: b0, a1: a1, slope: slope, halfThickness: halfThickness, minorLow: minorLow,
                                 minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
            }
        }

    }

    /// A cell only partly inside the segment (its first or last), weighted by the share of it the segment covers.
    @inline(__always)
    private func blendPartialCell(_ major: Int, a0: Float, b0: Float, a1: Float, slope: Float, halfThickness: Float, minorLow: Int,
                                  minorLast: Int, majorStride: Int, minorStride: Int, shades: UnsafePointer<UInt32>) {
        let cellStart = Float(major), cellEnd = cellStart + 1
        let from = max(a0, cellStart), to = min(a1, cellEnd)
        let along = to - from
        guard along > 0 else { return }
        let middle = (from + to) * 0.5
        blendColumn(major: major, center: b0 + slope * (middle - a0), halfThickness: halfThickness, weight: along,
                    minorLow: minorLow, minorLast: minorLast, majorStride: majorStride, minorStride: minorStride, shades: shades)
    }

    /// Blends one cell of a stroke: the pixels across it, each with the share of `[center - half, center + half]` it holds,
    /// times `weight` (the share of the cell along the stroke).
    @inline(__always)
    private func blendColumn(major: Int, center: Float, halfThickness: Float, weight: Float, minorLow: Int, minorLast: Int,
                             majorStride: Int, minorStride: Int, shades: UnsafePointer<UInt32>) {
        let low = center - halfThickness, high = center + halfThickness
        let firstMinor = max(Int(low.rounded(.down)), minorLow)
        let lastMinor = min(Int(high.rounded(.down)), minorLast)
        guard firstMinor <= lastMinor else { return }
        var pixel = pixels + major * majorStride + firstMinor * minorStride
        for minor in firstMinor...lastMinor {
            let covered = min(high, Float(minor + 1)) - max(low, Float(minor))
            let coverage = min(1, covered * weight)
            if coverage > 0.002 {
                let shade = shades[Int(coverage * 255 + 0.5)]
                pixel.pointee = shade &+ Self.multiply(pixel.pointee, 255 - (shade >> 24))
            }
            pixel += minorStride
        }
    }

    /// Eight whole cells from `major` of a stroke thinner than two pixels (so at most three pixels across): the coverage
    /// of every pixel is computed eight lanes at a time, with exactly the arithmetic of ``blendColumn``, then blended.
    @inline(__always)
    private func blendEightCells(major: Int, a0: Float, b0: Float, slope: Float, halfThickness: Float, minorLow: Int, minorLast: Int,
                                 majorStride: Int, minorStride: Int, shades: UnsafePointer<UInt32>) {
        // `simd_min`, `simd_max` and `simd_int` compile to single vector instructions; for these finite values they give
        // what `min`, `max` and `Int(_:)` give one at a time.
        let cellStart = SIMD8<Float>(repeating: Float(major)) + SIMD8<Float>(0, 1, 2, 3, 4, 5, 6, 7)
        let middle = (cellStart + (cellStart + 1)) * 0.5
        let center = SIMD8<Float>(repeating: b0) + SIMD8<Float>(repeating: slope) * (middle - a0)
        let low = center - halfThickness, high = center + halfThickness
        let lowEdge = low.rounded(.down), highEdge = high.rounded(.down)
        // The pixels from `lowEdge`: their covered spans, clamped to 1 like `min(1, covered * 1)`.
        let one = SIMD8<Float>(repeating: 1)
        let covered0 = simd_min(simd_min(high, lowEdge + 1) - simd_max(low, lowEdge), one)
        let covered1 = simd_min(simd_min(high, lowEdge + 2) - simd_max(low, lowEdge + 1), one)
        let covered2 = simd_min(simd_min(high, lowEdge + 3) - simd_max(low, lowEdge + 2), one)
        let level0 = simd_int(covered0 * 255 + 0.5), level1 = simd_int(covered1 * 255 + 0.5), level2 = simd_int(covered2 * 255 + 0.5)
        let firstEdge = simd_int(lowEdge), spans = simd_int(highEdge) &- firstEdge
        for lane in 0..<8 {
            let edge = Int(firstEdge[lane]), span = Int(spans[lane])
            var pixel = pixels + (major + lane) * majorStride + edge * minorStride
            for step in 0...min(2, span) {
                let minor = edge + step
                let covered = step == 0 ? covered0[lane] : (step == 1 ? covered1[lane] : covered2[lane])
                if minor >= minorLow && minor <= minorLast && covered > 0.002 {
                    let level = step == 0 ? level0[lane] : (step == 1 ? level1[lane] : level2[lane])
                    let shade = shades[Int(level)]
                    pixel.pointee = shade &+ Self.multiply(pixel.pointee, 255 - (shade >> 24))
                }
                pixel += minorStride
            }
        }
    }

    /// Each 8-bit channel is divided by 255 with rounding: truncating would darken the many faint, overlapping links
    /// a large map draws.
    /// Each 8-bit channel of `color` times `factor / 255`, rounded.
    @inline(__always)
    static func multiply(_ color: UInt32, _ factor: UInt32) -> UInt32 {
        var rb = (color & 0x00FF_00FF) &* factor &+ 0x0080_0080
        rb = ((rb &+ ((rb >> 8) & 0x00FF_00FF)) >> 8) & 0x00FF_00FF
        var ga = ((color >> 8) & 0x00FF_00FF) &* factor &+ 0x0080_0080
        ga = ((ga &+ ((ga >> 8) & 0x00FF_00FF)) >> 8) & 0x00FF_00FF
        return rb | ga << 8
    }
}
