// FontGPU/OutlineRenderer.swift
// Draws glyphs from their outlines, at any size and angle, without an atlas.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import GPU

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
    private let pipeline: GPUPipeline
    var store = OutlineStore()
    private var table: GPUBuffer?
    /// How many headers the GPU has.
    private var sent = 0
    private var arena = GPUArena(chunk: 256 << 10)
    private var frames: GPUFrameBuffer
    private let limit: Int

    /// Goes up when outlines had to be thrown away. Batches from before that must be made again.
    public var generation: Int { store.generation }
    /// Memory that the outlines take on the GPU, with those on their way there.
    public var byteCount: Int { arena.byteCount &+ store.words.count &* 12 &+ (table?.byteCount ?? 0) }
    public var glyphCount: Int { store.headers.count }

    /// - Parameters:
    ///   - target: The format of what will be drawn into.
    ///   - framesInFlight: How many frames the GPU may be behind.
    ///   - memoryLimit: When the outlines take more bytes than this, `trim` starts over.
    public init(_ device: inout Device, target: GPUPixelFormat = .bgra8, framesInFlight: Int = 3, memoryLimit: Int = 32 << 20) throws(GPUError) {
        frames = GPUFrameBuffer(framesInFlight: framesInFlight)
        limit = memoryLimit
        pipeline = try device.makePipeline(GPUPipelineDescriptor(source: OutlineShader.metal, vertex: "outline_vertex", fragment: "outline_fragment", target: target))
    }

    /// Call it between frames. Fonts that aren't used any more are forgotten. If outlines take too much memory they are thrown away, and `generation` goes up.
    public mutating func trim() {
        store.nextFrame()
        if arena.byteCount &+ store.words.count &* 12 <= limit { return }
        for b in arena.takeAll() { frames.retire(b) }
        if let table { frames.retire(table) }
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

    /// Everything needed to draw a batch on something `width` by `height` pixels big. Give it to the device.
    /// - Parameter camera: Applied to everything at the end. Scrolling, zooming and turning need nothing else.
    public mutating func command(
        for batch: OutlineBatch, width: Int, height: Int, camera: AffineTransform2D = .identity, with device: inout Device
    ) throws(GPUError) -> GPUDraw {
        precondition(batch.count == 0 || batch.generation == generation, "the batch has outlines that are gone")
        while let new = store.waiting.last {
            var header = new.header
            header.data = try arena.append(store.words.span.extracting(new.words).bytes, with: &device).rawValue
            store.headers[new.glyph] = header.words
            store.waiting.removeLast()
        }
        store.words.removeAll(keepingCapacity: true)
        let headers = store.headers
        let places = try frames.next(batch.records.span.bytes, with: &device), size = 32
        if sent < headers.count || table == nil {
            if table.map({ $0.byteCount < headers.count &* size }) ?? true {
                let bigger = try device.makeBuffer(byteCount: max(256, headers.count &* 2) &* size)
                if let table { frames.retire(table) }
                table = bigger; sent = 0
            }
            // No frame reads what is only added now.
            if let table, sent < headers.count { try device.write(headers.span.extracting(sent...).bytes, to: table, at: sent &* size) }
            sent = headers.count
        }
        var arguments = GPUArguments()
        arguments.append(places.address)
        arguments.append(table?.address ?? GPUAddress(rawValue: 0))
        arguments.append(SIMD4(camera.xx, camera.yx, camera.xy, camera.yy))
        arguments.append(SIMD2(camera.dx, camera.dy))
        arguments.append(SIMD2(Float(width), Float(height)))
        var buffers = arena.buffers
        buffers.append(places)
        if let table { buffers.append(table) }
        return GPUDraw(pipeline, instanceCount: batch.count, arguments: arguments, buffers: buffers)
    }
}

enum OutlineShader {
    /// Outlines are found by their addresses, so there is nothing to bind.
    static let metal: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct Band { uint first; ushort count, left, right, density; };
    struct Piece { packed_ushort2 a, b, c; };
    struct Glyph {
        const device Band* bands;   // the pieces come right behind them
        float2 low;                 // font units
        float step;
        ushort2 size;               // steps
        ushort count, tall;         // bands, and steps in each
        uint unused;
    };
    struct Place { float4 matrix; float2 origin; uint glyph; uint color; };
    struct Arguments {
        const device Place* places;
        const device Glyph* glyphs;
        float4 camera;
        float2 shift, size;
    };
    struct Corner {
        float4 position [[position]];
        float2 at;                  // steps from the lower left corner of the glyph
        half4 color [[flat]];
        float2 pixel [[flat]];      // how many steps a pixel is wide and high
        uint glyph [[flat]];
    };

    vertex Corner outline_vertex(uint v [[vertex_id]], uint i [[instance_id]], constant Arguments& a [[buffer(0)]]) {
        const device Place& p = a.places[i];
        const device Glyph& g = a.glyphs[p.glyph];
        float2x2 camera = float2x2(a.camera.xy, a.camera.zw);
        float2x2 m = camera * float2x2(p.matrix.xy, p.matrix.zw) * g.step;
        float2 origin = camera * p.origin + a.shift;
        // Back from pixels to steps. For a turned glyph the pixel is turned instead, which changes next to nothing.
        float d = m[0].x * m[1].y - m[1].x * m[0].y;
        float2x2 back = abs(d) > 1e-30 ? float2x2(m[1].y, -m[0].y, -m[1].x, m[0].x) * (1 / d) : float2x2(0);
        float2 row0 = float2(back[0].x, back[1].x), row1 = float2(back[0].y, back[1].y);
        // Pixels that are touched only a little count as well.
        float2 pad = 0.625 * float2(abs(row0.x) + abs(row0.y), abs(row1.x) + abs(row1.y));
        float2 at = mix(-pad, float2(g.size) + pad, float2(v & 1, v >> 1));
        float2 place = m * (at + g.low / g.step) + origin;
        Corner c;
        c.position = float4(place.x / a.size.x * 2 - 1, 1 - place.y / a.size.y * 2, 0, 1);
        if (d == 0) { c.position = float4(2, 2, 0, 1); }
        c.at = at;
        c.color = half4(unpack_unorm4x8_to_float(p.color));
        c.pixel = float2(length(row0), length(row1));
        c.glyph = p.glyph;
        return c;
    }

    /// The area left of a piece and inside the box from (-half.x, low) to (half.x, high), with a sign for the direction.
    static float area(float2 q1, float2 q2, float2 q3, float low, float high, float wide) {
        float2 b = q2 - q1, a = q3 - q2 - b;
        bool2 up = q3 >= q1;
        // The times at which it gets to the bottom and top (or the other way round) and to the left and right.
        // It never turns around, so the slope there has the sign it has everywhere, and nothing cancels out.
        float4 v = float4(up.y ? low : high, up.y ? high : low, up.x ? -wide : wide, up.x ? wide : -wide) - q1.yyxx;
        float4 bb = b.yyxx, aa = a.yyxx, sign = select(float4(-1), float4(1), up.yyxx);
        float4 t = saturate(v * sign / max(abs(bb) + sqrt(max(bb * bb + aa * v, 0)), 1e-20));
        float t0 = t.x, t1 = max(t.y, t0), left = clamp(t.z, t0, t1), right = clamp(t.w, left, t1);
        // Between the sides: the integral of (x + wide) dy, which is a cubic polynomial around the middle.
        float m = (left + right) * 0.5, h = (right - left) * 0.5;
        float2 slope = 2 * (a * m + b);
        float x = (a.x * m + 2 * b.x) * m + q1.x + wide;
        float sum = 2 * h * (x * slope.y + h * h * (1.0 / 3) * (a.x * slope.y + 2 * a.y * slope.x));
        // To the right of the box the full width counts.
        float r0 = up.x ? right : t0, r1 = up.x ? t1 : left;
        return sum + 2 * wide * (r1 - r0) * (a.y * (r0 + r1) + 2 * b.y);
    }

    fragment half4 outline_fragment(Corner c [[stage_in]], constant Arguments& a [[buffer(0)]]) {
        const device Glyph& g = a.glyphs[c.glyph];
        const device Band* bands = g.bands;
        int count = g.count;
        float tall = g.tall;
        float2 wide = c.pixel * 0.5;
        int first = clamp(int((c.at.y - wide.y) / tall), 0, count - 1), last = clamp(int((c.at.y + wide.y) / tall), 0, count - 1);
        float sum = 0;
        if (all(c.pixel > float2(g.size))) {
            // The whole glyph is less than a pixel: averages are enough.
            for (int k = first; k <= last; k++) {
                Band b = bands[k];
                float high = max(min(c.at.y + wide.y, (k + 1) * tall) - max(c.at.y - wide.y, k * tall), 0.0);
                sum += high * max(min(c.at.x + wide.x, float(b.right)) - max(c.at.x - wide.x, float(b.left)), 0.0) * b.density * (1.0 / 65535);
            }
        } else {
            const device Piece* pieces = reinterpret_cast<const device Piece*>(bands + count);
            for (int k = first; k <= last; k++) {
                Band b = bands[k];
                float low = max(-wide.y, k * tall - c.at.y), high = min(wide.y, (k + 1) * tall - c.at.y);
                if (high <= low) { continue; }
                const device Piece* p = pieces + b.first;
                const device Piece* end = p + b.count;
                for (; p < end; p++) {
                    float2 q1 = float2(ushort2(p->a)) - c.at, q3 = float2(ushort2(p->c)) - c.at;
                    if (max(q1.x, q3.x) <= -wide.x) { break; }
                    float y1 = clamp(q1.y, low, high), y3 = clamp(q3.y, low, high);
                    if (y1 == y3) { continue; }
                    if (min(q1.x, q3.x) >= wide.x) { sum += (y3 - y1) * c.pixel.x; continue; }
                    sum += area(q1, float2(ushort2(p->b)) - c.at, q3, low, high, wide.x);
                }
            }
        }
        return c.color * half(min(abs(sum) / (c.pixel.x * c.pixel.y), 1.0));
    }
    """
}
