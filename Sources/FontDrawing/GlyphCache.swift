// FontDrawing/GlyphCache.swift
// Draws each glyph and icon once, and afterwards finds it in an atlas.

import FontCore
import FontGraphics
import FontLayout
import FontParser

/// A rectangle to be drawn with pixels from an atlas.
public struct Sprite: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Coverage from `GlyphCache.masks`, to be filled with `color`.
        case mask
        /// Distances from `GlyphCache.masks`: 128 is on the edge, and a difference of 127 is `range` pixels on the screen.
        case distance(range: Float)
        /// Premultiplied colours from `GlyphCache.colors`. Only the opacity of `color` matters.
        case color
    }
    public var kind: Kind
    public var page: Int
    /// Pixels in the atlas.
    public var source: PixelRect
    /// Pixels on the screen. Whole numbers, except for distances.
    public var frame: Rect2D
    public var color: RGBA
}

public struct GlyphCacheOptions: Equatable, Sendable {
    /// In how many places within a pixel a glyph can be, along the line. 1 puts all on whole pixels.
    public var subpixelSteps = 4
    /// Makes small horizontal text sharper. Not used for distances.
    public var fitting = GlyphFitting.none
    /// Glyphs with more pixels per em are drawn from distances, which look the same at any size.
    public var distancesAbove: Float = .infinity
    /// Pixels per em of the distances.
    public var distanceSize: Float = 48
    /// How far from the edge distances go, in the same pixels.
    public var distanceRange: Float = 6
    public var pageSize = 1024
    public var maximumPages = 4
    public init() {}
}

public struct GlyphCache: ~Copyable {
    /// Coverage and distances, one byte a pixel.
    public private(set) var masks: ImageAtlas
    /// Four bytes a pixel.
    public private(set) var colors: ImageAtlas
    public let options: GlyphCacheOptions
    private var renderers = FontRenderers()
    private var pictures: [Picture] = []
    private var pictureNumbers: [ObjectIdentifier: Int] = [:]
    private var table = SpriteTable(filledWith: Entry(handle: nil, x: 0, y: 0))
    /// Color glyphs that also use the colour of the text, by font and glyph.
    private var usesForeground: [UInt64: Bool] = [:]
    /// How often something had to be drawn.
    public private(set) var misses = 0

    public init(_ options: GlyphCacheOptions = GlyphCacheOptions()) {
        precondition((1...16).contains(options.subpixelSteps) && options.distanceSize > 0 && options.distanceRange > 0)
        self.options = options
        masks = ImageAtlas(width: options.pageSize, height: options.pageSize, channels: 1, maximumPages: options.maximumPages)
        colors = ImageAtlas(width: options.pageSize, height: options.pageSize, channels: 4, maximumPages: options.maximumPages)
    }

    /// Call once per frame. What a frame uses stays until the next one.
    public mutating func nextFrame() { masks.nextFrame(); colors.nextFrame(); renderers.nextFrame() }

    /// The parts of the atlases that have changed since the last call, to be sent to the GPU.
    public mutating func takeChanges(_ body: (_ isColor: Bool, _ page: Int, _ changed: PixelRect) -> Void) {
        for p in 0..<masks.pageCount { if let r = masks.takeChanges(ofPage: p) { body(false, p, r) } }
        for p in 0..<colors.pageCount { if let r = colors.takeChanges(ofPage: p) { body(true, p, r) } }
    }

    // MARK: - Text

    /// Goes over everything there is to draw for a layout whose top left corner is at `origin`, in pixels. `scale` is
    /// how many pixels a unit of the layout has. `color` gets the `tag` of a text's style.
    /// `false` if the atlas is too small for all that is wanted in one frame.
    @discardableResult
    public mutating func forEachSprite(
        of layout: borrowing TextLayout, at origin: LayoutPoint = .zero, scale: Float = 1, color: (Int) -> RGBA, _ body: (Sprite) -> Void
    ) -> Bool {
        var isComplete = true, tag = Int.min, current = RGBA.zero
        layout.forEachGlyph { g in
            if g.tag != tag { tag = g.tag; current = color(tag) }
            switch find(g, at: origin, scale: scale, isVertical: layout.options.isVertical, color: current) {
            case .sprite(let s): body(s)
            case .nothing: break
            case .noRoom: isComplete = false
            }
        }
        return isComplete
    }

    /// A single glyph with its origin at a point of the screen. `nil` if there is nothing to see, or no room for it.
    public mutating func sprite(_ glyph: UInt32, _ font: TextFont, ppem: Float, at point: Point2D, color: RGBA) -> Sprite? {
        if case .sprite(let s) = find(glyph, font, ppem: ppem, at: point, turn: .none, isVertical: false, color: color) { return s }
        return nil
    }

    package enum Found { case sprite(Sprite), nothing, noRoom }

    /// A glyph of a layout that is drawn at `origin`.
    package mutating func find(_ g: PlacedGlyph, at origin: LayoutPoint, scale: Float, isVertical: Bool, color: RGBA) -> Found {
        find(g.glyph.rawValue, g.font, ppem: g.size * scale, at: g.placed(at: origin, scale: scale), turn: g.turn, isVertical: isVertical, color: color)
    }

    private mutating func find(_ glyph: UInt32, _ font: TextFont, ppem: Float, at p: Point2D, turn: QuarterTurn, isVertical: Bool, color: RGBA) -> Found {
        guard ppem > 0, ppem.isFinite, p.x.magnitude < 1e7, p.y.magnitude < 1e7 else { return .nothing }
        let number = renderers.number(of: font), id = UInt64(number) &<< 24 | UInt64(glyph & 0xFF_FFFF)
        let turned = UInt64(turn.rawValue & 1) &<< 6 | UInt64(turn.rawValue &>> 1) &<< 63
        var isColor = false, ink: UInt32 = 0
        if font.hasColor {
            isColor = renderers.with(number) { $0.format(of: glyph) != .outline }
            if isColor, needsForeground(glyph, number, id) { ink = Self.pack(color) }
        }
        if ppem > options.distancesAbove, !isColor {
            let size = options.distanceSize, k = ppem / size, range = options.distanceRange
            let key = SpriteKey(id &<< 8 | 0x80 | turned, UInt64(size.bitPattern) &<< 32)
            return lookUp(key, isColor: false, at: p, scale: k, kind: .distance(range: range * k), color: color) { cache in
                let t = turn.transform(scale: size / cache.renderers.with(number) { $0.unitsPerEm })
                let m = DistanceField.make(cache.renderers.with(number) { $0.outline(of: glyph) }, t, range: range)
                return GlyphImage(rect: m.rect, pixels: .mask(m.pixels))
            }
        }
        // Pictures are resampled anyway, so for them places within a pixel aren't worth the room.
        let steps = Float(isColor ? 1 : options.subpixelSteps)
        // Lines themselves are on whole pixels, which keeps them sharp.
        let x = isVertical ? p.x.rounded() : (p.x * steps).rounded() / steps
        let y = isVertical ? (p.y * steps).rounded() / steps : p.y.rounded()
        let whole = Point2D(x: x.rounded(.down), y: y.rounded(.down)), part = Point2D(x: x - whole.x, y: y - whole.y)
        let phase = UInt64((part.x + part.y) * steps)
        let key = SpriteKey(id &<< 8 | turned | (isVertical ? 0x20 : 0) | phase, UInt64(ppem.bitPattern) &<< 32 | UInt64(ink))
        return lookUp(key, isColor: isColor, at: whole, scale: 1, kind: isColor ? .color : .mask, color: color) { cache in
            let fitting = turn != .none || isVertical ? .none : cache.options.fitting
            return cache.renderers.with(number) {
                $0.fitting = fitting
                if fitting != .none { return $0.image(of: glyph, ppem: ppem, offset: part, foreground: color) }
                return $0.image(of: glyph, turn.transform(scale: ppem / $0.unitsPerEm, dx: part.x, dy: part.y), ppem: ppem, foreground: color)
            }
        }
    }

    private static func pack(_ c: RGBA) -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v = v &<< 8 | UInt32(min(max(c[i], 0), 1) * 255 + 0.5) }
        return v
    }

    private mutating func needsForeground(_ glyph: UInt32, _ number: Int, _ id: UInt64) -> Bool {
        if let known = usesForeground[id] { return known }
        var finder = ForegroundFinder()
        renderers.with(number) { $0.draw(glyph, foreground: ForegroundFinder.marker, into: &finder) }
        usesForeground[id] = finder.isUsed
        return finder.isUsed
    }

    // MARK: - Pictures

    /// An icon that fills a box on the screen as well as its shape lets it.
    public mutating func sprite(_ picture: Picture, in box: Rect2D, color: RGBA) -> Sprite? {
        let scale = min(box.width / picture.width, box.height / picture.height)
        guard scale > 0, scale.isFinite else { return nil }
        let number: Int
        if let n = pictureNumbers[ObjectIdentifier(picture)] { number = n } else {
            number = pictures.count
            pictures.append(picture)
            pictureNumbers[ObjectIdentifier(picture)] = number
        }
        let id = UInt64(0xFF_FFFF) &<< 40 | UInt64(number) &<< 8
        let corner = Point2D(x: box.minX + (box.width - picture.width * scale) / 2, y: box.minY + (box.height - picture.height * scale) / 2)
        let big = max(picture.width, picture.height)
        if let shape = picture.shape, big * scale > options.distancesAbove {
            let size = options.distanceSize / big, k = scale / size, range = options.distanceRange
            let key = SpriteKey(id | 0x80, UInt64(size.bitPattern) &<< 32)
            guard case .sprite(let s) = lookUp(key, isColor: false, at: corner, scale: k, kind: .distance(range: range * k), color: color, draw: { _ in
                let m = DistanceField.make(shape, .scale(sx: size, sy: size), range: range)
                return GlyphImage(rect: m.rect, pixels: .mask(m.pixels))
            }) else { return nil }
            return s
        }
        let isMask = picture.shape != nil, ink = !isMask && picture.usesForeground ? Self.pack(color) : 0
        let key = SpriteKey(id, UInt64(scale.bitPattern) &<< 32 | UInt64(ink)), at = Point2D(x: corner.x.rounded(), y: corner.y.rounded())
        guard case .sprite(let s) = lookUp(key, isColor: !isMask, at: at, scale: 1, kind: isMask ? .mask : .color, color: color, draw: { _ in
            let t = AffineTransform2D.scale(sx: scale, sy: scale)
            if let shape = picture.shape {
                let rect = PixelRect(around: shape.bounds(t))
                guard !rect.isEmpty, rect.width &* rect.height < 1 << 24 else { return .empty }
                var b = CoverageBuilder()
                b.begin(rect)
                shape.draw(into: &b, t)
                return GlyphImage(rect: rect, pixels: .mask(b.finish().pixels))
            }
            let rect = PixelRect(around: Rect2D(minX: 0, minY: 0, maxX: picture.width * scale, maxY: picture.height * scale))
            guard !rect.isEmpty, rect.width &* rect.height < 1 << 24 else { return .empty }
            var canvas = Canvas(rect, transform: t)
            picture.draw(foreground: color, scale: scale, into: &canvas)
            return GlyphImage(rect: rect, pixels: .color(canvas.bitmap().pixels))
        }) else { return nil }
        return s
    }

    // MARK: - Atlas

    private mutating func lookUp(
        _ key: SpriteKey, isColor: Bool, at p: Point2D, scale: Float, kind: Sprite.Kind, color: RGBA, draw: (inout GlyphCache) -> GlyphImage
    ) -> Found {
        func sprite(_ e: Entry, _ place: ImageAtlas.Place) -> Found {
            .sprite(Sprite(kind: kind, page: place.page, source: place.rect,
                           frame: Rect2D(minX: p.x + Float(e.x) * scale, minY: p.y + Float(e.y) * scale, maxX: p.x + (Float(e.x) + Float(place.rect.width)) * scale, maxY: p.y + (Float(e.y) + Float(place.rect.height)) * scale),
                           color: color))
        }
        if let e = table[key] {
            guard let h = e.handle else { return .nothing }
            if let place = isColor ? colors.place(of: h) : masks.place(of: h) { return sprite(e, place) }
        }
        misses &+= 1
        let image = draw(&self)
        var e = Entry(handle: nil, x: Int32(image.rect.x), y: Int32(image.rect.y))
        if table.isFull {
            // Throws out what has lost its place in the atlas.
            var fresh = SpriteTable(capacity: (masks.count &+ colors.count) &* 4, filledWith: Entry(handle: nil, x: 0, y: 0))
            table.forEach { k, old in
                guard let h = old.handle else { fresh[k] = old; return }
                if old.isColor ? colors.contains(h) : masks.contains(h) { fresh[k] = old }
            }
            table = fresh
        }
        if image.rect.isEmpty { table[key] = e; return .nothing }
        let w = image.rect.width, h = image.rect.height
        let handle: ImageAtlas.Handle?
        switch image.pixels {
        case .mask(let pixels) where isColor:
            // A picture that couldn't be drawn, so that the font's plain outline stands in for it.
            var rgba: [UInt8] = []
            rgba.reserveCapacity(pixels.count &* 4)
            for m in pixels { for i in 0..<3 { rgba.append(UInt8(Float(m) * min(max(color[i], 0), 1) + 0.5)) }; rgba.append(m) }
            handle = colors.insert(width: w, height: h, pixels: rgba)
        case .mask(let pixels): handle = masks.insert(width: w, height: h, pixels: pixels)
        case .color(let pixels): handle = colors.insert(width: w, height: h, pixels: pixels)
        }
        guard let handle else { return .noRoom }
        e.handle = handle; e.isColor = isColor
        table[key] = e
        guard let place = isColor ? colors.place(of: handle) : masks.place(of: handle) else { return .noRoom }
        return sprite(e, place)
    }
}

struct SpriteKey: Equatable, BitwiseCopyable, Sendable { var a: UInt64, b: UInt64; init(_ a: UInt64, _ b: UInt64) { self.a = a; self.b = b } }
private struct Entry: BitwiseCopyable, Sendable { var handle: ImageAtlas.Handle?; var x: Int32; var y: Int32; var isColor = false }

/// Finds entries by two numbers. Unlike a dictionary it needs no strong hash, since the keys come from fonts, not strangers.
struct SpriteTable<Entry: BitwiseCopyable & Sendable>: Sendable {
    typealias Key = SpriteKey
    private struct Slot: BitwiseCopyable { var key: Key; var entry: Entry; var isUsed: Bool }
    private var slots: [Slot]
    private(set) var count = 0

    init(capacity: Int = 512, filledWith empty: Entry) {
        var n = 512
        while n < capacity { n &*= 2 }
        slots = Array(repeating: Slot(key: Key(0, 0), entry: empty, isUsed: false), count: n)
    }
    var isFull: Bool { count &* 2 >= slots.count }

    private func slot(_ k: Key) -> Int {
        var h = (k.a ^ k.b &* 0x9E37_79B9_7F4A_7C15) &* 0xD6E8_FEB8_6659_FD93
        h ^= h &>> 32
        var i = Int(truncatingIfNeeded: h) & (slots.count &- 1)
        while slots[i].isUsed, slots[i].key != k { i = (i &+ 1) & (slots.count &- 1) }
        return i
    }
    subscript(k: Key) -> Entry? {
        get { let i = slot(k); return slots[i].isUsed ? slots[i].entry : nil }
        set {
            guard let newValue else { return }
            let i = slot(k)
            if !slots[i].isUsed { count &+= 1 }
            slots[i] = Slot(key: k, entry: newValue, isUsed: true)
        }
    }
    func forEach(_ body: (Key, Entry) -> Void) { for s in slots where s.isUsed { body(s.key, s.entry) } }
}
