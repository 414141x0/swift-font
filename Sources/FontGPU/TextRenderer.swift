// FontGPU/TextRenderer.swift
// Text on the GPU without having to choose how.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import GPU

/// Draws layouts: small text and colour glyphs from atlases, large text from its outlines.
///
///     renderer.begin()
///     renderer.add(layout, at: origin, color: { _ in .black })
///     for draw in try renderer.commands(width: w, height: h, with: &gpu) { try gpu.encode(draw, into: encoder) }
///
/// Everything it does can be done one by one with its parts: `GlyphCache`, `SpriteRenderer` and `OutlineRenderer`.
public struct TextRenderer<Device: GPUDevice>: ~Copyable {
    public private(set) var cache: GlyphCache
    private var sprites: SpriteRenderer<Device>
    private var outlines: OutlineRenderer<Device>
    private var spriteBatch = SpriteBatch(), outlineBatch = OutlineBatch()

    /// Glyphs with more pixels per em than this are drawn from their outlines. 0 while zooming saves making sprites for each size on the way.
    public var outlinesAbove: Float = 48

    public init(_ device: inout Device, options: GlyphCacheOptions = GlyphCacheOptions(), target: GPUPixelFormat = .bgra8, framesInFlight: Int = 3) throws(GPUError) {
        // All or nothing: a struct like this can't be left half made.
        let sprites = try SpriteRenderer(&device, pageSize: options.pageSize, target: target, framesInFlight: framesInFlight)
        let outlines = try OutlineRenderer(&device, target: target, framesInFlight: framesInFlight)
        cache = GlyphCache(options)
        self.sprites = sprites
        self.outlines = outlines
    }

    /// Starts a frame.
    public mutating func begin() {
        spriteBatch.removeAll(); outlineBatch.removeAll()
        cache.nextFrame()
        outlines.trim()
    }

    /// Adds a layout to the frame. `color` gets the `tag` of the text's style. `lines` are those to draw, all if it is `nil`:
    /// of a long text, only those that `TextLayout.lines(in:)` finds.
    public mutating func add(_ layout: borrowing TextLayout, lines: Range<Int>? = nil, at origin: LayoutPoint = .zero, scale: Float = 1, color: (Int) -> RGBA) {
        sort(layout, lines ?? 0..<layout.lines.count, at: origin, scale: scale, color, outlinesAbove, &cache, &spriteBatch, &outlines.store, &outlineBatch)
    }

    /// The draw calls of the frame, for something `width` by `height` pixels big.
    public mutating func commands(width: Int, height: Int, with device: inout Device) throws(GPUError) -> [GPUDraw] {
        try sprites.update(from: &cache, with: &device)
        var draws: [GPUDraw] = []
        if spriteBatch.count > 0 { draws.append(try sprites.command(for: spriteBatch, width: width, height: height, with: &device)) }
        if outlineBatch.count > 0 { draws.append(try outlines.command(for: outlineBatch, width: width, height: height, with: &device)) }
        return draws
    }
}

/// Gives small glyphs to the sprites, and large ones to the outlines. No part of `TextRenderer`, so that it isn't generic.
private func sort(
    _ layout: borrowing TextLayout, _ lines: Range<Int>, at origin: LayoutPoint, scale: Float, _ color: (Int) -> RGBA, _ limit: Float,
    _ cache: inout GlyphCache, _ sprites: inout SpriteBatch, _ store: inout OutlineStore, _ outlines: inout OutlineBatch
) {
    var tag = Int.min, ink = RGBA.zero
    let isVertical = layout.options.isVertical
    layout.forEachGlyph(inLines: lines) { g in
        if g.tag != tag { tag = g.tag; ink = color(tag) }
        if g.size * scale > limit, store.append(g, at: origin, scale: scale, color: ink, to: &outlines) { return }
        switch cache.find(g, at: origin, scale: scale, isVertical: isVertical, color: ink) {
        case .sprite(let s): sprites.append(s)
        case .nothing: break
        // The atlas is full of what this frame needs.
        case .noRoom: _ = store.append(g, at: origin, scale: scale, color: ink, to: &outlines)
        }
    }
}
