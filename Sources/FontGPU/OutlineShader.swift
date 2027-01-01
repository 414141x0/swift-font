// FontGPU/OutlineShader.swift
// How much of each pixel the outline of a glyph covers.

import ShaderDialect
import Shaders

/// The winding number is integrated over the pixel, from the left edge of the glyph's box to infinity. This can be done exactly for each piece on its own, with bands in one direction only.
enum OutlineShader {
    /// An `OutlineBatch.Record`: from font units to pixels, where the origin goes, the number of the glyph, and its colour.
    struct Place: BitwiseCopyable { var matrix: SIMD4<Float>, origin: SIMD2<Float>, glyph: UInt32, color: UInt32 }
    struct Arguments {
        let places: Reads<Place>, glyphs: Reads<OutlineHeader>, camera: float4, shift, size: float2
        init(_ p: some ShaderInputs) { places = p.reads(of: Place.self); glyphs = p.reads(of: OutlineHeader.self); camera = p.value(); shift = p.value(); size = p.value() }
    }
    struct Corner: Varyings {
        /// Steps from the lower left corner of the glyph.
        var at = float2()
        var color = half4()
        /// How many steps a pixel is wide and high.
        var pixel = float2()
        var glyph = uint()
        mutating func visit(_ v: inout VaryingVisitor) { v.straight(&at); v.flat(&color); v.flat(&pixel); v.flat(&glyph) }
    }
    static let corners = Shader.vertex("outline_corners") { corner($0, Arguments($0)) }
    static let pixels = Shader.fragment("outline_pixels", of: Corner.self) { p, c in c.color * half(min(abs(area(c, Arguments(p).glyphs[c.glyph])) / (c.pixel.x * c.pixel.y), 1)) }

    @OnGPU private static func corner(_ v: VertexInputs, _ a: Arguments) -> (float4, Corner) {
        let p = a.places[v.instance], number = p.glyph, g = a.glyphs[number], step = g.step, size = float2(g.size), camera = a.camera, matrix = p.matrix, origin = p.origin
        // Where a step to the right and one up lead, in pixels.
        func seen(_ v: float2) -> float2 { camera.xy * v.x + camera.zw * v.y }
        let x = seen(matrix.xy) * step, y = seen(matrix.zw) * step
        // Back from pixels to steps. For a turned glyph the pixel is turned instead, which changes next to nothing.
        let d = x.x * y.y - y.x * x.y, back = abs(d) > 1e-30 ? float4(y.y, -y.x, -x.y, x.x) / d : float4(), row0 = back.xy, row1 = back.zw
        // Pixels that are touched only a little count as well.
        let pad = 0.625 * float2(abs(row0.x) + abs(row0.y), abs(row1.x) + abs(row1.y))
        let at = mix(-pad, size + pad, float2(float(v.vertex & 1), float(v.vertex >> 1))), from = at + g.low / step
        let place = x * from.x + y * from.y + seen(origin) + a.shift, on = float4(place.x / a.size.x * 2 - 1, 1 - place.y / a.size.y * 2, 0, 1)
        return (d == 0 ? float4(2, 2, 0, 1) : on, Corner(at: at, color: half4(unpackUnorm(p.color)), pixel: float2(length(row0), length(row1)), glyph: number))
    }

    /// The area of the glyph inside of a pixel.
    @OnGPU private static func area(_ c: Corner, _ g: Element<OutlineHeader>) -> float {
        let count = uint(g.bands), tall = float(g.bandHeight), wide = c.pixel * 0.5, bands = g.data, low = c.at - wide, high = c.at + wide
        let first = min(uint(max(low.y / tall, 0)), count - 1), last = min(uint(max(high.y / tall, 0)), count - 1)
        var sum = float(0)
        if all(c.pixel > float2(g.size)) {
            // The whole glyph is less than a pixel: averages are enough.
            for k in first...last {
                let b = bands[k], rows = max(min(high.y, float(k + 1) * tall) - max(low.y, float(k) * tall), 0)
                sum += rows * max(min(high.x, float(b.right)) - max(low.x, float(b.left)), 0) * float(b.density) * (1.0 / 65535)
            }
        } else {
            let pieces = bands.bound(to: OutlineEncoder.Piece.self).from(count)
            for k in first...last {
                let b = bands[k], start = b.first, bottom = max(-wide.y, float(k) * tall - c.at.y), top = min(wide.y, float(k + 1) * tall - c.at.y)
                if top <= bottom { continue }
                for i in start..<start + uint(b.count) {
                    let p = pieces[i], q1 = float2(p.a) - c.at, q3 = float2(p.c) - c.at
                    // They are sorted by where they end on the right.
                    if max(q1.x, q3.x) <= -wide.x { break }
                    let y1 = clamp(q1.y, bottom, top), y3 = clamp(q3.y, bottom, top)
                    if y1 == y3 { continue }
                    if min(q1.x, q3.x) >= wide.x { sum += (y3 - y1) * c.pixel.x } else { sum += area(q1, float2(p.b) - c.at, q3, bottom, top, wide.x) }
                }
            }
        }
        return sum
    }

    /// The area left of a piece and inside the box from (-wide, low) to (wide, high), with a sign for the direction.
    private static func area(_ q1: float2, _ q2: float2, _ q3: float2, _ low: float, _ high: float, _ wide: float) -> float {
        let b = q2 - q1, a = q3 - q2 - b, isRight = q3.x >= q1.x, isUp = q3.y >= q1.y
        // The times at which it gets to the bottom and top (or the other way round) and to the left and right.
        // It never turns around, so the slope there has the sign it has everywhere, and nothing cancels out.
        let ends = float4(select(isUp, low, high), select(isUp, high, low), select(isRight, -wide, wide), select(isRight, wide, -wide))
        let v = ends - q1[1, 1, 0, 0], bb = b[1, 1, 0, 0], aa = a[1, 1, 0, 0], up = select(isUp, float(1), -1), right = select(isRight, float(1), -1)
        let t = saturate(v * float4(up, up, right, right) / max(abs(bb) + sqrt(max(bb * bb + aa * v, 0)), 1e-20))
        let t0 = t.x, t1 = max(t.y, t0), from = clamp(t.z, t0, t1), to = clamp(t.w, from, t1)
        // Between the sides: the integral of (x + wide) dy, which is a cubic polynomial around the middle.
        let m = (from + to) * 0.5, h = (to - from) * 0.5, slope = 2 * (a * m + b), x = (a.x * m + 2 * b.x) * m + q1.x + wide
        let bend = h * h * (1.0 / 3) * (a.x * slope.y + 2 * a.y * slope.x), sum = 2 * h * (x * slope.y + bend)
        // To the right of the box the full width counts.
        let r0 = select(isRight, to, t0), r1 = select(isRight, t1, from)
        return sum + 2 * wide * (r1 - r0) * (a.y * (r0 + r1) + 2 * b.y)
    }
}
