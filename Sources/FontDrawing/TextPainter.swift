// FontDrawing/TextPainter.swift
// Draws laid-out text into anything that can be drawn into: pixels, SVG, PDF.

import FontCore
import FontGraphics
import FontLayout
import FontParser
import SIMDKit

/// Keep one around: it remembers what it has read from each font, and the pixels of small glyphs.
public struct TextPainter: ~Copyable {
    private var renderers = FontRenderers()
    private var masks = GlyphMasks()
    public init() {}
    /// Call it now and then if there are many fonts. Those that haven't been used for a while are forgotten.
    public mutating func nextFrame() { renderers.nextFrame() }

    /// Draws text as shapes, with y pointing down and the layout's top left corner at `origin`. `scale` is how many
    /// pixels a unit will have, if it is pixels at all; it matters only to fonts made of pictures.
    public mutating func draw<S: PaintSink>(
        _ layout: borrowing TextLayout, at origin: LayoutPoint = .zero, scale: Float = 1, color: (Int) -> RGBA = { _ in [0, 0, 0, 1] }, into sink: inout S
    ) {
        layout.forEachGlyph { g in
            let at = g.placed(at: origin)
            draw(g.glyph, of: g.font, g.turn.transform(scale: g.size / g.font.metrics.unitsPerEm, dx: at.x, dy: at.y), ppem: g.size * scale, color: color(g.tag), into: &sink)
        }
    }

    /// Draws one glyph. `transform` takes the font's units, with y up, to where they go, and `ppem` is how big an em will be.
    public mutating func draw<S: PaintSink>(_ glyph: GlyphID, of font: TextFont, _ transform: AffineTransform2D, ppem: Float, color: RGBA, into sink: inout S) {
        let number = renderers.number(of: font)
        if let all = sink.pixelTransform, !font.hasColor || renderers.with(number, { $0.format(of: glyph.rawValue) == .outline }),
           masks.draw(glyph.rawValue, number, &renderers, all.concatenated(transform), color, &sink) { return }
        sink.push(transform)
        renderers.with(number) { $0.draw(glyph.rawValue, foreground: color, ppem: ppem, into: &sink) }
        sink.popTransform()
    }

    /// Draws the line around a glyph. `width` is in the font's units.
    public mutating func stroke<S: PaintSink>(_ glyph: GlyphID, of font: TextFont, _ transform: AffineTransform2D, width: Float, color: RGBA, into sink: inout S) {
        let shape = renderers.with(renderers.number(of: font)) { $0.format(of: glyph.rawValue) == .outline ? $0.outline(of: glyph.rawValue) : Path() }
        if shape.isEmpty { return }
        sink.push(transform)
        sink.fill(shape.stroked(StrokeStyle(width: width, join: .miter)), .nonZero, .color(color))
        sink.popTransform()
    }

    /// Where to draw a line along a range of text. An underline leaves gaps where letters reach below it.
    public mutating func decoration(_ kind: TextDecoration, _ range: Range<Int>, of layout: borrowing TextLayout) -> [LayoutRect] {
        var result: [LayoutRect] = []
        for (line, frame) in layout.decoration(kind, range) {
            guard kind == .underline, !layout.options.isVertical else { result.append(frame); continue }
            // Near the line, a `Float` is enough.
            let corner = LayoutPoint(x: -frame.x, y: -frame.y), room = Float(frame.height), length = Float(frame.width)
            var gaps: [ClosedRange<Float>] = []
            layout.forEachGlyph(inLine: line) { g in
                guard range.contains(g.textOffset) else { return }
                let k = g.size / g.font.metrics.unitsPerEm, n = renderers.number(of: g.font), at = g.placed(at: corner)
                let ink = renderers.with(n) { r -> ClosedRange<Float>? in
                    guard r.format(of: g.glyph.rawValue) == .outline else { return nil }
                    return r.outline(of: g.glyph.rawValue).extent(from: room / -2, to: room * 1.5, g.turn.transform(scale: k, dx: at.x, dy: at.y))
                }
                if let ink { gaps.append(ink.lowerBound - room...ink.upperBound + room) }
            }
            gaps.sort { $0.lowerBound < $1.lowerBound }
            var x: Float = 0
            func add(_ end: Float) { result.append(LayoutRect(x: frame.x + Double(x), y: frame.y, width: Double(end - x), height: frame.height)) }
            for g in gaps {
                // Tiny pieces between two gaps look like dirt.
                if g.lowerBound - x > room { add(g.lowerBound) }
                x = max(x, g.upperBound)
            }
            if length - x > room || gaps.isEmpty { add(length) }
        }
        return result
    }
}

/// Pixels of small glyphs, kept for the next time. Places within a pixel are rounded to quarters.
private struct GlyphMasks: ~Copyable {
    private struct Entry: BitwiseCopyable, Sendable { var start: Int32, x: Int16, y: Int16, width: Int16, height: Int16 }
    private var table = SpriteTable(filledWith: Entry(start: 0, x: 0, y: 0, width: 0, height: 0))
    private var pixels: [UInt8] = []
    /// Sizes and turns that glyphs have been drawn in.
    private var shapes: [SIMD4<Float>] = []
    private var last = 0
    private static var room: Int { 4 << 20 }

    /// `false` if the glyph is too big to be kept.
    mutating func draw<S: PaintSink>(_ glyph: UInt32, _ font: Int, _ renderers: inout FontRenderers, _ t: AffineTransform2D, _ color: RGBA, _ sink: inout S) -> Bool {
        guard t.dx.magnitude < 1e6, t.dy.magnitude < 1e6 else { return false }
        let shape = SIMD4(t.xx, t.yx, t.xy, t.yy)
        if last >= shapes.count || shapes[last] != shape {
            if let i = shapes.firstIndex(of: shape) { last = i } else {
                if shapes.count >= 64 { clear() }
                last = shapes.count
                shapes.append(shape)
            }
        }
        let x = (t.dx * 4).rounded(), y = (t.dy * 4).rounded(), wholeX = (x / 4).rounded(.down), wholeY = (y / 4).rounded(.down)
        let partX = x - wholeX * 4, partY = y - wholeY * 4
        let key = SpriteKey(UInt64(font) &<< 28 | UInt64(glyph & 0xFF_FFFF) &<< 4 | UInt64(partX) &<< 2 | UInt64(partY), UInt64(last))
        let e: Entry
        if let known = table[key] { e = known } else {
            let place = AffineTransform2D(xx: t.xx, yx: t.yx, xy: t.xy, yy: t.yy, dx: partX / 4, dy: partY / 4)
            guard let new = add(key, renderers.with(font) { r in
                // Asked first, since big glyphs would be drawn for nothing.
                let em = r.unitsPerEm * max(abs(t.xx) + abs(t.xy), abs(t.yx) + abs(t.yy))
                return em <= 160 ? r.image(of: glyph, place, ppem: em) : nil
            }) else { return false }
            e = new
        }
        if e.width == 0 { return true }
        let start = Int(e.start), r = PixelRect(x: Int(wholeX) &+ Int(e.x), y: Int(wholeY) &+ Int(e.y), width: Int(e.width), height: Int(e.height))
        sink.fill(pixels.span, from: start, r, color)
        return true
    }

    private mutating func add(_ key: SpriteKey, _ image: GlyphImage?) -> Entry? {
        guard let image, case .mask(let p) = image.pixels, image.rect.width < 1024, image.rect.height < 1024 else { return nil }
        if pixels.count &+ p.count &* 8 > Self.room || table.isFull && pixels.count > Self.room / 2 {
            let shape = shapes[last]
            clear()
            shapes = [shape]
            return add(SpriteKey(key.a, 0), image)
        }
        if table.isFull {
            var more = SpriteTable(capacity: table.count &* 4, filledWith: Entry(start: 0, x: 0, y: 0, width: 0, height: 0))
            table.forEach { more[$0] = $1 }
            table = more
        }
        // Rows of whole blocks are filled fastest.
        let width = image.rect.width, whole = (width &+ 7) & ~7
        let e = Entry(start: Int32(pixels.count), x: Int16(image.rect.x), y: Int16(image.rect.y), width: Int16(whole), height: Int16(image.rect.height))
        for y in 0..<image.rect.height {
            pixels.append(contentsOf: p[y &* width..<(y &+ 1) &* width])
            for _ in width..<whole { pixels.append(0) }
        }
        table[key] = e
        return e
    }
    private mutating func clear() {
        table = SpriteTable(filledWith: Entry(start: 0, x: 0, y: 0, width: 0, height: 0))
        pixels.removeAll(keepingCapacity: true); shapes.removeAll(keepingCapacity: true); last = 0
    }
}

// MARK: - Straight to pixels

extension Bitmap {
    /// A transparent picture, or one of one colour.
    public init(width: Int, height: Int, filledWith c: RGBA = .zero) {
        self.init(width: width, height: height, pixels: [])
        let p = Self.bytes(c)
        pixels.reserveCapacity(width &* height &* 4)
        for _ in 0..<width &* height { pixels.append(p.x); pixels.append(p.y); pixels.append(p.z); pixels.append(p.w) }
    }

    private static func bytes(_ c: RGBA) -> SIMD4<UInt8> {
        RGBA(c.x * c.w, c.y * c.w, c.z * c.w, c.w).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 1)).unitBytes
    }

    /// Draws text whose layout has its top left corner at `origin`, in pixels.
    public mutating func draw(_ layout: borrowing TextLayout, at origin: LayoutPoint = .zero, scale: Float = 1,
                              color: (Int) -> RGBA = { _ in [0, 0, 0, 1] }, with cache: inout GlyphCache) {
        var sprites: [Sprite] = []
        cache.forEachSprite(of: layout, at: origin, scale: scale, color: color) { sprites.append($0) }
        for s in sprites { draw(s, from: cache) }
    }

    /// Draws one sprite. Edges made from distances are one pixel wide.
    public mutating func draw(_ s: Sprite, from cache: borrowing GlyphCache) {
        let full = SIMD4<UInt32>(truncatingIfNeeded: Self.bytes(s.color))
        switch s.kind {
        case .mask:
            let c = cache.masks
            place(s) { bitmap, to, from, n in
                c.withRow(s.page, s.source, from.y, from.x, n) { row in
                    for i in 0..<n where row[i] != 0 { bitmap.blend(full &* UInt32(row[i]), at: to &+ i &* 4) }
                }
            }
        case .color:
            let c = cache.colors, a = full.w
            place(s) { bitmap, to, from, n in
                c.withRow(s.page, s.source, from.y, from.x, n) { row in
                    for i in 0..<n where row[i &* 4 &+ 3] != 0 {
                        bitmap.blend(SIMD4(UInt32(row[i &* 4]), UInt32(row[i &* 4 &+ 1]), UInt32(row[i &* 4 &+ 2]), UInt32(row[i &* 4 &+ 3])) &* a, at: to &+ i &* 4)
                    }
                }
            }
        case .distance(let range):
            let r = PixelRect(around: s.frame)
                .intersection(PixelRect(x: 0, y: 0, width: width, height: height))
            let kx = Float(s.source.width) / s.frame.width, ky = Float(s.source.height) / s.frame.height
            for y in r.y..<r.y &+ r.height {
                for x in r.x..<r.x &+ r.width {
                    let d = cache.masks.sample(s.page, s.source, (Float(x) + 0.5 - s.frame.minX) * kx, (Float(y) + 0.5 - s.frame.minY) * ky)
                    let v = min(max((d - 128) / 127 * range + 0.5, 0), 1)
                    if v > 0 { blend(full &* UInt32(v * 255 + 0.5), at: (y &* width &+ x) &* 4) }
                }
            }
        }
    }

    /// Goes over the rows of a sprite that are inside the picture.
    private mutating func place(_ s: Sprite, _ body: (inout Bitmap, _ to: Int, _ from: (x: Int, y: Int), _ n: Int) -> Void) {
        let at = PixelRect(x: Int(s.frame.minX), y: Int(s.frame.minY), width: s.source.width, height: s.source.height)
        let r = at.intersection(PixelRect(x: 0, y: 0, width: width, height: height))
        if r.isEmpty { return }
        for y in r.y..<r.y &+ r.height { body(&self, (y &* width &+ r.x) &* 4, (r.x &- at.x, y &- at.y), r.width) }
    }

    /// Puts a premultiplied colour, 255 times too big, over a pixel.
    private mutating func blend(_ c: SIMD4<UInt32>, at i: Int) {
        let rest = 65025 &- c.w
        let below = SIMD4(UInt32(pixels[i]), UInt32(pixels[i &+ 1]), UInt32(pixels[i &+ 2]), UInt32(pixels[i &+ 3]))
        // Everything is at most 255 * 65025, and the sum is divided by 65025 with rounding.
        let v = c &* 255 &+ below &* rest &+ 32512
        for k in 0..<4 { pixels[i &+ k] = UInt8(truncatingIfNeeded: v[k] / 65025) }
    }
}

extension ImageAtlas {
    func withRow(_ page: Int, _ r: PixelRect, _ y: Int, _ x: Int, _ n: Int, _ body: (Span<UInt8>) -> Void) {
        let start = ((r.y &+ y) &* width &+ r.x &+ x) &* channels
        withPage(page) { body($0.extracting(start..<start &+ n &* channels)) }
    }

    /// The value at a point of a picture with one channel, between the pixels around it.
    func sample(_ page: Int, _ r: PixelRect, _ x: Float, _ y: Float) -> Float {
        let fx = min(max(x - 0.5, 0), Float(r.width &- 1)), fy = min(max(y - 0.5, 0), Float(r.height &- 1))
        let x0 = Int(fx), y0 = Int(fy), x1 = min(x0 &+ 1, r.width &- 1), y1 = min(y0 &+ 1, r.height &- 1)
        let u = fx - Float(x0), v = fy - Float(y0)
        var result: Float = 0
        withPage(page) { p in
            func at(_ x: Int, _ y: Int) -> Float { Float(p[(r.y &+ y) &* width &+ r.x &+ x]) }
            result = (at(x0, y0) * (1 - u) + at(x1, y0) * u) * (1 - v) + (at(x0, y1) * (1 - u) + at(x1, y1) * u) * v
        }
        return result
    }
}
