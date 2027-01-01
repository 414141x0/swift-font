// FontGPU/OutlineRenderer.swift
// Draws glyphs from their outlines, at any size and angle, without an atlas.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import GPU
import Shaders

/// The glyphs of a frame, each with its place. It stays valid for as long as `OutlineRenderer.generation` stays the same, so what only moves or grows needs no new one.
public struct OutlineBatch: Sendable {
    /// As the shader reads it: 32 bytes.
    ///
    /// From font units to pixels: where x goes and where y goes, and where the origin goes; the glyph; red, green, blue and opacity, multiplied by the opacity.
    typealias Record = InlineArray<8, UInt32>
    private(set) var records: [Record] = []
    public var count: Int { records.count }
    /// The generation of the renderer that this was made with.
    public fileprivate(set) var generation = 0

    public init() {}
    public mutating func removeAll() { records.removeAll(keepingCapacity: true) }
    fileprivate mutating func append(_ r: Record) { records.append(r) }
}

/// Outlines as the shader wants them, on their way to the GPU. It knows nothing of the device, so that going over thousands of glyphs isn't generic code.
struct OutlineStore: ~Copyable {
    private var fonts = FontRenderers()
    /// The number of each glyph's header plus one, for each font. 0 is a glyph that wasn't asked for yet.
    private var numbers: [[UInt32]] = []
    fileprivate var headers: [OutlineHeader.Words] = []
    /// What isn't on the GPU yet: the bands and pieces of glyphs, one after the other.
    fileprivate var waiting: [(glyph: Int, header: OutlineHeader, words: Range<Int>)] = [], words: [InlineArray<3, UInt32>] = []
    private var encoder = OutlineEncoder()
    fileprivate var generation = 0

    /// Numbers for a glyph that has nothing to draw, and for one with colours.
    private static var nothing: UInt32 { .max }
    private static var colored: UInt32 { .max - 1 }

    fileprivate mutating func nextFrame() { fonts.nextFrame { let i = $0 & 0xFFFF; if i < numbers.count { numbers[i] = [] } } }
    fileprivate mutating func removeAll() {
        headers.removeAll(keepingCapacity: true); waiting.removeAll(keepingCapacity: true); words.removeAll(keepingCapacity: true)
        for i in numbers.indices { numbers[i] = [] }
        generation &+= 1
    }

    fileprivate mutating func append(_ glyph: UInt32, _ font: TextFont, _ transform: AffineTransform2D, color: RGBA, to batch: inout OutlineBatch) -> Bool {
        let f = fonts.number(of: font), n = number(glyph, f, font)
        if n == Self.colored { return false }
        if n == Self.nothing { return true }
        let k = 1 / fonts.with(f) { $0.unitsPerEm }
        add(n, SIMD4(transform.xx, transform.yx, transform.xy, transform.yy) * k, SIMD2(transform.dx, transform.dy), Self.pack(color), &batch)
        return true
    }
    fileprivate mutating func append(_ layout: borrowing TextLayout, at origin: LayoutPoint, scale: Float, color: (Int) -> RGBA, to batch: inout OutlineBatch, others: (PlacedGlyph) -> Void) {
        var tag = Int.min, ink: UInt32 = 0, font: TextFont?, number = 0, k: Float = 1
        layout.forEachGlyph { g in
            if g.tag != tag { tag = g.tag; ink = Self.pack(color(tag)) }
            if g.font !== font { font = g.font; number = fonts.number(of: g.font); k = 1 / fonts.with(number) { $0.unitsPerEm } }
            let n = self.number(g.glyph.rawValue, number, g.font)
            if n == Self.colored { others(g); return }
            if n == Self.nothing { return }
            let at = g.placed(at: origin, scale: scale), t = g.turn.transform(scale: g.size * scale * k)
            add(n, SIMD4(t.xx, t.yx, t.xy, t.yy), SIMD2(at.x, at.y), ink, &batch)
        }
    }
    /// A glyph of a layout that is drawn at `origin`. `false` if it has colours.
    mutating func append(_ g: PlacedGlyph, at origin: LayoutPoint, scale: Float, color: RGBA, to batch: inout OutlineBatch) -> Bool {
        let at = g.placed(at: origin, scale: scale)
        return append(g.glyph.rawValue, g.font, g.turn.transform(scale: g.size * scale, dx: at.x, dy: at.y), color: color, to: &batch)
    }

    @inline(__always)
    private func add(_ n: UInt32, _ matrix: SIMD4<Float>, _ origin: SIMD2<Float>, _ color: UInt32, _ batch: inout OutlineBatch) {
        if batch.generation != generation { precondition(batch.count == 0, "the batch has outlines that are gone"); batch.generation = generation }
        batch.append([
            matrix.x.bitPattern, matrix.y.bitPattern, matrix.z.bitPattern, matrix.w.bitPattern, origin.x.bitPattern, origin.y.bitPattern, n &- 1, color])
    }
    @inline(__always)
    private mutating func number(_ glyph: UInt32, _ font: Int, _ f: TextFont) -> UInt32 {
        let i = font & 0xFFFF
        if i < numbers.count, Int(glyph) < numbers[i].count, numbers[i][Int(glyph)] != 0 { return numbers[i][Int(glyph)] }
        return encode(glyph, font, f)
    }

    @inline(never)
    private mutating func encode(_ glyph: UInt32, _ font: Int, _ f: TextFont) -> UInt32 {
        guard glyph < 1 << 24 else { return Self.nothing }
        let i = font & 0xFFFF
        while numbers.count <= i { numbers.append([]) }
        // Glyphs that texts use are often close together, so room is added in steps.
        let need = (Int(glyph) | 255) &+ 1
        if numbers[i].count < need { numbers[i].append(contentsOf: repeatElement(0, count: need &- numbers[i].count)) }
        var n = Self.nothing
        if f.hasColor, fonts.with(font, { $0.format(of: glyph) != .outline }) { n = Self.colored }
        else {
            fonts.with(font) { r in
                encoder.begin(unitsPerEm: r.unitsPerEm)
                r.outline(of: glyph).draw(into: &encoder)
            }
            if let header = encoder.finish() {
                let first = words.count
                for b in encoder.bands { words.append(b.words) }
                for p in encoder.pieces { words.append(p.words) }
                waiting.append((headers.count, header, first..<words.count))
                headers.append(header.words)
                n = UInt32(headers.count)
            }
        }
        numbers[i][Int(glyph)] = n
        return n
    }
    private static func pack(_ c: RGBA) -> UInt32 {
        let a = min(max(c.w, 0), 1), v = SIMD4(c.x * a, c.y * a, c.z * a, a)
        var out: UInt32 = 0
        for i in 0..<4 { out |= UInt32(min(max(v[i], 0), 1) * 255 + 0.5) &<< UInt32(i &* 8) }
        return out
    }
}

/// Keeps outlines on the GPU, where a shader works out how much of each pixel they cover.
///
/// Each glyph is encoded once for all sizes. To scroll, zoom or turn text, change only `camera`. Compared with sprites, pixels take longer and new sizes nothing at all: use it
/// for text that is large, zoomed or animated, and `SpriteRenderer` for the rest. Colour glyphs aren't drawn; they are handed back.
///
/// The winding number is integrated over the pixel, from the left edge of the glyph's box to infinity. This can be done exactly for each piece on its own, with bands in one direction only.
public struct OutlineRenderer<Device: GPUDevice>: ~Copyable {
    private let device: Device, pipeline: GPUPipeline
    var store = OutlineStore()
    private var table: GPUArray<OutlineHeader.Words>?
    /// How many headers the GPU has.
    private var sent = 0
    private var arena = GPUArena(chunk: 256 << 10)
    private let limit: Int

    /// Goes up when outlines had to be thrown away. Batches from before that must be made again.
    public var generation: Int { store.generation }
    /// Memory that the outlines take on the GPU, with those on their way there.
    public var byteCount: Int { arena.byteCount &+ store.words.count &* 12 &+ (table?.byteCount ?? 0) }
    public var glyphCount: Int { store.headers.count }

    /// - Parameters:
    ///   - target: The format of what will be drawn into.
    ///   - memoryLimit: When the outlines take more bytes than this, `trim` starts over.
    public init(_ device: Device, target: GPUPixelFormat = .bgra8, memoryLimit: Int = 32 << 20) throws(GPUError) {
        self.device = device
        limit = memoryLimit
        pipeline = try device.makePipeline(GPUPipelineDescriptor(vertex: OutlineShader.corners, fragment: OutlineShader.pixels, target: target))
    }

    /// Call it between frames. Fonts that aren't used any more are forgotten. If outlines take too much memory they are thrown away, and `generation` goes up.
    public mutating func trim() {
        store.nextFrame()
        if arena.byteCount &+ store.words.count &* 12 <= limit { return }
        arena.removeAll(with: device)
        if let table { device.release(table) }
        table = nil; sent = 0
        store.removeAll()
    }

    /// Adds a glyph. `transform` goes from ems, with y pointing up, to pixels, with y pointing down.
    /// - Returns: `false` if the glyph has colours and must be drawn in another way.
    @discardableResult
    public mutating func append(_ glyph: UInt32, _ font: TextFont, _ transform: AffineTransform2D, color: RGBA, to batch: inout OutlineBatch) -> Bool {
        store.append(glyph, font, transform, color: color, to: &batch)
    }

    /// Adds all glyphs of a layout, except for those with colours: they go to `others`, for instance for `GlyphCache.sprite`.
    public mutating func append(
        _ layout: borrowing TextLayout, at origin: LayoutPoint = .zero, scale: Float = 1, color: (Int) -> RGBA, to batch: inout OutlineBatch, others: (PlacedGlyph) -> Void = { _ in }
    ) { store.append(layout, at: origin, scale: scale, color: color, to: &batch, others: others) }

    /// Everything needed to draw a batch on something `width` by `height` pixels big. Give it to the device with what you submit next.
    /// - Parameter camera: Applied to everything at the end. Scrolling, zooming and turning need nothing else.
    public mutating func command(
        for batch: OutlineBatch, width: Int, height: Int, camera: AffineTransform2D = .identity
    ) throws(GPUError) -> GPUDraw {
        precondition(batch.count == 0 || batch.generation == generation, "the batch has outlines that are gone")
        while let new = store.waiting.last {
            var header = new.header
            header.data = try arena.append(store.words.span.extracting(new.words).bytes, with: device).bound(to: OutlineEncoder.Band.self).stored
            store.headers[new.glyph] = header.words
            store.waiting.removeLast()
        }
        store.words.removeAll(keepingCapacity: true)
        let headers = store.headers
        if sent < headers.count || table == nil {
            if table.map({ $0.count < headers.count }) ?? true {
                let bigger = try device.makeArray(of: OutlineHeader.Words.self, count: max(256, headers.count &* 2))
                if let table { device.release(table) }
                table = bigger; sent = 0
            }
            // No frame reads what is only added now.
            if let table, sent < headers.count { try device.write(headers.span.extracting(sent...), to: table[sent...]) }
            sent = headers.count
        }
        guard let table else { throw .outOfMemory }
        return GPUDraw(pipeline, instanceCount: batch.count, GPUArguments(
            try device.temporary(batch.records.span).bound(to: OutlineShader.Place.self), table.bound(to: OutlineHeader.self),
            SIMD4(camera.xx, camera.yx, camera.xy, camera.yy), SIMD2(camera.dx, camera.dy), SIMD2(Float(width), Float(height))))
    }
}
