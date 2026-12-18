import AppKit

/// Complete memory cards in local coordinates: moving a card reuses its text, symbol, badges and shadow.
@MainActor
final class MemoryGraphCardCache {
    struct Key: Equatable {
        let role: MemoryGraphRole
        let dimmed: Bool
        let zoom: CGFloat
        let color: UInt32
    }

    private struct Entry {
        let key: Key
        let scale: CGFloat
        let rect: CGRect
        let sprite: RasterSprite
        var pixels: Int { sprite.width * sprite.height }
    }

    private var entries: [String: Entry] = [:]
    private struct SymbolKey: Hashable {
        let name: String
        let pointSize: CGFloat
        let color: UInt32
        let scale: CGFloat
    }
    private var symbols: [SymbolKey: NSImage] = [:]
    private var symbolPixels = 0
    private(set) var pixelCount = 0
    private(set) var renderCount = 0
    /// At most 64 MiB of RGBA card pixels per view, released when hidden.
    let pixelLimit: Int

    init(pixelLimit: Int = 16_777_216) { self.pixelLimit = pixelLimit }

    /// Shared raster symbols keep the first frame from rendering the same vector glyph for every new card.
    func symbol(named name: String, pointSize: CGFloat, color: NSColor, scale: CGFloat) -> NSImage? {
        let key = SymbolKey(name: name, pointSize: pointSize, color: NodeSpriteCache.colorKey(color), scale: scale)
        if let image = symbols[key] { return image }
        guard let source = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold)) else { return nil }
        let tinted = source.tinted(color)
        let width = max(1, Int((tinted.size.width * scale).rounded(.up)))
        let height = max(1, Int((tinted.size.height * scale).rounded(.up)))
        guard width * height <= 1_048_576,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: SoftwareRaster.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return tinted }
        bitmap.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        tinted.draw(in: CGRect(origin: .zero, size: tinted.size))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.makeImage() else { return tinted }
        let result = NSImage(cgImage: image, size: tinted.size)
        // At most 4 MiB of shared symbol pixels, in addition to the card budget.
        if symbolPixels + width * height > 1_048_576 { symbols.removeAll(); symbolPixels = 0 }
        symbols[key] = result
        symbolPixels += width * height
        return result
    }

    func draw(in context: CGContext, id: String, key: Key, bounds: CGRect, at point: CGPoint,
              render: (CGContext, CGFloat) -> Void) {
        guard let entry = prepare(in: context, id: id, key: key, bounds: bounds, render: render) else {
            drawUncached(in: context, at: point, render: render)
            return
        }
        context.draw(entry.sprite.image, in: entry.rect.offsetBy(dx: point.x, dy: point.y))
    }

    func append(to raster: inout SoftwareRaster, in context: CGContext, id: String, key: Key, bounds: CGRect, at point: CGPoint,
                render: (CGContext, CGFloat) -> Void) {
        guard let entry = prepare(in: context, id: id, key: key, bounds: bounds, render: render) else {
            drawUncached(in: context, at: point, render: render)
            return
        }
        raster.addSprite(entry.sprite, centeredAt: CGPoint(x: point.x + entry.rect.midX, y: point.y + entry.rect.midY))
    }

    private func prepare(in context: CGContext, id: String, key: Key, bounds: CGRect,
                         render: (CGContext, CGFloat) -> Void) -> Entry? {
        let scale = max(1, abs(context.userSpaceToDeviceSpaceTransform.a).rounded())
        let minX = (bounds.minX * scale).rounded(.down), minY = (bounds.minY * scale).rounded(.down)
        let maxX = (bounds.maxX * scale).rounded(.up), maxY = (bounds.maxY * scale).rounded(.up)
        let rect = CGRect(x: minX / scale, y: minY / scale, width: (maxX - minX) / scale, height: (maxY - minY) / scale)
        let entry: Entry
        if let cached = entries[id], cached.key == key, cached.scale == scale, cached.rect == rect {
            entry = cached
        } else {
            guard maxX > minX, maxY > minY, (maxX - minX) * (maxY - minY) <= CGFloat(pixelLimit),
                  let sprite = RasterSprite(width: Int(maxX - minX), height: Int(maxY - minY), draw: { bitmap in
                      // SoftwareRaster stamps a bitmap's last row first, like CGImage in a flipped view.
                      bitmap.scaleBy(x: scale, y: scale)
                      bitmap.translateBy(x: -rect.minX, y: -rect.minY)
                      NSGraphicsContext.saveGraphicsState()
                      NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
                      autoreleasepool { render(bitmap, scale) }
                      NSGraphicsContext.restoreGraphicsState()
                  }) else {
                return nil
            }
            entry = Entry(key: key, scale: scale, rect: rect, sprite: sprite)
            renderCount += 1
            if let previous = entries.removeValue(forKey: id) { pixelCount -= previous.pixels }
            if pixelCount + entry.pixels > pixelLimit { removeAll() }
            entries[id] = entry
            pixelCount += entry.pixels
        }
        return entry
    }

    private func drawUncached(in context: CGContext, at point: CGPoint, render: (CGContext, CGFloat) -> Void) {
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        render(context, 1)
        context.restoreGState()
    }

    func removeAll() {
        entries.removeAll()
        pixelCount = 0
        symbols.removeAll()
        symbolPixels = 0
    }
}
