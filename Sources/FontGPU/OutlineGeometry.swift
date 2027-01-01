// FontGPU/OutlineGeometry.swift
// Outlines in the form that shaders read: parabolas that go only one way, sorted into horizontal bands.

import FontCore
import FontGraphics
import FontParser
import Shaders

/// A glyph as it is on the GPU: 32 bytes. Shaders read the same structs.
struct OutlineHeader: BitwiseCopyable {
    /// The bands, followed by the pieces, which are as large.
    var data = StoredArray<OutlineEncoder.Band>(address: 0, count: 0)
    var bands: UInt16, bandHeight: UInt16
    /// The lower left corner in font units, and how many of them a step of the grid is.
    var low: SIMD2<Float>, step: Float
    /// Its width and height in steps.
    var size: SIMD2<UInt16>

    /// As it is in memory. Of arrays of numbers it is certain that there are no gaps in them.
    typealias Words = InlineArray<8, UInt32>
    var words: Words {
        [UInt32(truncatingIfNeeded: data.address), UInt32(truncatingIfNeeded: data.address &>> 32), data.count, UInt32(bands) | UInt32(bandHeight) &<< 16,
         low.x.bitPattern, low.y.bitPattern, step.bitPattern, UInt32(size.x) | UInt32(size.y) &<< 16]
    }
}

/// Turns outlines into bands of pieces.
///
/// Each piece is a parabola (or line) that never turns around, neither from left to right nor from top to bottom. Its three points are on a grid of up to 65,536 steps
/// whose step is a power of two, so the points of TrueType glyphs stay exactly where they are. That takes 12 bytes, half of what floating-point numbers would.
/// A pixel needs only the bands it touches, and from those only the pieces that aren't left of it: they are sorted by their right ends.
struct OutlineEncoder: OutlineSink {
    struct Piece: BitwiseCopyable {
        var a: SIMD2<UInt16>, b: SIMD2<UInt16>, c: SIMD2<UInt16>
        var words: InlineArray<3, UInt32> { [UInt32(a.x) | UInt32(a.y) &<< 16, UInt32(b.x) | UInt32(b.y) &<< 16, UInt32(c.x) | UInt32(c.y) &<< 16] }
    }
    struct Band: BitwiseCopyable {
        /// Pieces are counted from the glyph's first one.
        var first: UInt32
        var count: UInt16
        /// How far the ink goes, and which part of that is covered, of 65,535.
        var left: UInt16, right: UInt16, density: UInt16
        var words: InlineArray<3, UInt32> { [first, UInt32(count) | UInt32(left) &<< 16, UInt32(right) | UInt32(density) &<< 16] }
    }
    /// More pieces per band mean more work per pixel, more bands mean more memory.
    static var piecesPerBand: Int { 8 }
    static var mostBands: Int { 128 }

    /// Points of the pieces, three each.
    private var curves: [SIMD2<Float>] = []
    private var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
    private var start = SIMD2<Float>.zero, current = SIMD2<Float>.zero
    /// How far the parabolas may be from cubic curves.
    private var tolerance: Float = 0.1

    private(set) var bands: [Band] = []
    private(set) var pieces: [Piece] = []
    private var all: [Piece] = [], order: [UInt32] = [], ends: [UInt32] = []

    mutating func begin(unitsPerEm: Float) {
        curves.removeAll(keepingCapacity: true)
        low = SIMD2(repeating: .infinity); high = -low
        start = .zero; current = .zero
        tolerance = unitsPerEm / 10_000
    }

    mutating func moveTo(_ p: Point2D) { close(); start = SIMD2(p.x, p.y); current = start }
    mutating func lineTo(_ p: Point2D) { let e = SIMD2(p.x, p.y); add(current, (current + e) * 0.5, e); current = e }
    mutating func close() { if current != start { add(current, (current + start) * 0.5, start); current = start } }
    mutating func quadTo(control: Point2D, to: Point2D) { quad(SIMD2(control.x, control.y), SIMD2(to.x, to.y)) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {
        let s = current, a = SIMD2(c1.x, c1.y), b = SIMD2(c2.x, c2.y), e = SIMD2(to.x, to.y)
        // The third difference is what a parabola can't follow. Cut into n parts, each is n³ times closer.
        let k = e - s + (a - b) * 3, far = (k * k).sum().squareRoot() * 0.0481
        var n = 1
        while n < 16, far > tolerance * Float(n &* n &* n) { n &+= 1 }
        let h = 1 / Float(n)
        var from = s, slope = (a - s) * 3
        for i in 1...n {
            let t = Float(i) * h, u = 1 - t
            let to = i == n ? e : s * (u * u * u) + a * (3 * u * u * t) + b * (3 * u * t * t) + e * (t * t * t)
            let next = (a - s) * (3 * u * u) + (b - a) * (6 * u * t) + (e - b) * (3 * t * t)
            quad((from + to) * 0.5 + (slope - next) * (h * 0.25), to)
            from = to; slope = next
        }
    }

    /// Cuts a parabola where it turns around.
    private mutating func quad(_ c: SIMD2<Float>, _ e: SIMD2<Float>) {
        let s = current, first = s - c, bend = first - c + e
        current = e
        var x: Float = 2, y: Float = 2
        if (c.x - s.x) * (e.x - c.x) < 0 { x = first.x / bend.x }
        if (c.y - s.y) * (e.y - c.y) < 0 { y = first.y / bend.y }
        if x > 1, y > 1 { add(s, c, e); return }
        @inline(__always) func point(_ t: Float) -> SIMD2<Float> { s + ((c - s) * 2 + bend * t) * t }
        @inline(__always) func control(_ t: Float, _ u: Float) -> SIMD2<Float> { s + (c - s) * (t + u) + bend * (t * u) }
        let t = min(x, y), u = max(x, y), p = point(t)
        add(s, control(0, t), p)
        if u >= 1 || u <= t { add(p, control(t, 1), e); return }
        let q = point(u)
        add(p, control(t, u), q)
        add(q, control(u, 1), e)
    }
    @inline(__always)
    private mutating func add(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) {
        low.replace(with: a, where: a .< low); high.replace(with: a, where: a .> high)
        low.replace(with: c, where: c .< low); high.replace(with: c, where: c .> high)
        curves.append(a); curves.append(b); curves.append(c)
    }

    /// Fills `bands` and `pieces`. Returns `nil` if there is nothing to see.
    mutating func finish() -> OutlineHeader? {
        close()
        bands.removeAll(keepingCapacity: true); pieces.removeAll(keepingCapacity: true); all.removeAll(keepingCapacity: true)
        let size = high - low
        guard size.x > 0, size.y > 0, size.x < 1e9, size.y < 1e9 else { return nil }
        var step: Float = 1
        while max(size.x, size.y) > 65_000 * step { step *= 2 }
        while max(size.x, size.y) < 32_000 * step, step > 1.0 / 1024 { step *= 0.5 }
        // Whole steps, so that points that were on the grid still are.
        low = (low / step).rounded(.down) * step
        let inverse = 1 / step
        for i in 0..<curves.count / 3 {
            @inline(__always) func at(_ k: Int) -> SIMD2<UInt16> {
                let moved: SIMD2<Float> = (curves[i &* 3 &+ k] - low) * inverse, v = moved.rounded(.toNearestOrAwayFromZero)
                return SIMD2(UInt16(min(max(v.x, 0), 65_535)), UInt16(min(max(v.y, 0), 65_535)))
            }
            let a = at(0), c = at(2)
            // Level lines have no area below them.
            if a.y == c.y { continue }
            // Rounding must not make it turn around.
            var b = at(1)
            b.x = min(max(b.x, min(a.x, c.x)), max(a.x, c.x)); b.y = min(max(b.y, min(a.y, c.y)), max(a.y, c.y))
            all.append(Piece(a: a, b: b, c: c))
        }
        if all.isEmpty { return nil }
        let width = Int(((high.x - low.x) * inverse).rounded(.up)), height = Int(((high.y - low.y) * inverse).rounded(.up))
        let n = min(max((all.count &+ Self.piecesPerBand &- 1) / Self.piecesPerBand, 1), Self.mostBands, height), tall = height / n &+ 1

        // Counting sort by band; most pieces are in one or two.
        ends.removeAll(keepingCapacity: true)
        for _ in 0...n { ends.append(0) }
        @inline(__always) func range(_ p: Piece) -> (Int, Int) { (Int(min(p.a.y, p.c.y)) / tall, (Int(max(p.a.y, p.c.y)) &- 1) / tall) }
        for p in all { let (i, j) = range(p); for k in i...j { ends[k &+ 1] &+= 1 } }
        for k in 0..<n { ends[k &+ 1] &+= ends[k] }
        let total = Int(ends[n])
        order.removeAll(keepingCapacity: true)
        for _ in 0..<total { order.append(0) }
        var filled = InlineArray<128, UInt32>(repeating: 0)
        for (at, p) in all.enumerated() {
            let (i, j) = range(p)
            for k in i...j { order[Int(ends[k] &+ filled[k])] = UInt32(truncatingIfNeeded: at); filled[k] &+= 1 }
        }
        for k in 0..<n {
            let from = Int(ends[k]), to = Int(ends[k &+ 1])
            var left = UInt16.max, right: UInt16 = 0
            for i in from..<to {
                let p = all[Int(order[i])], edge = max(p.a.x, p.c.x)
                left = min(left, p.a.x, p.c.x); right = max(right, edge)
                // Few enough that nothing beats the simplest way to sort.
                pieces.append(p)
                var j = i
                while j > from, max(pieces[j &- 1].a.x, pieces[j &- 1].c.x) < edge { pieces[j] = pieces[j &- 1]; j &-= 1 }
                pieces[j] = p
            }
            if from == to { bands.append(Band(first: UInt32(from), count: 0, left: 0, right: 0, density: 0)); continue }
            let bottom = Float(k &* tall), top = Float(min((k &+ 1) &* tall, height))
            var area: Float = 0
            for i in from..<to { area += Self.area(pieces[i], bottom, top, from: Float(left)) }
            let part = area.magnitude / max((Float(right) - Float(left)) * (top - bottom), 1)
            bands.append(Band(first: UInt32(from), count: UInt16(clamping: to &- from), left: left, right: right, density: UInt16(min(part, 1) * 65_535)))
        }
        return OutlineHeader(bands: UInt16(n), bandHeight: UInt16(clamping: tall), low: low, step: step, size: SIMD2(UInt16(clamping: width), UInt16(clamping: height)))
    }

    /// The area between a piece and the line x = `left`, from `bottom` to `top`. Three lines instead of the parabola are good enough: this is for glyphs of a few pixels.
    private static func area(_ p: Piece, _ bottom: Float, _ top: Float, from left: Float) -> Float {
        let a = SIMD2(Float(p.a.x), Float(p.a.y)), b = SIMD2(Float(p.b.x), Float(p.b.y)), c = SIMD2(Float(p.c.x), Float(p.c.y))
        var sum: Float = 0, from = a
        for i in 1...3 {
            let t = Float(i) / 3, u = 1 - t
            var to = a * (u * u)
            to += b * (2 * u * t); to += c * (t * t)
            let d = to - from
            if d.y != 0 {
                let y0 = min(max(from.y, bottom), top), y1 = min(max(to.y, bottom), top), slope = d.x / d.y
                sum += (y1 - y0) * (from.x + ((y0 + y1) * 0.5 - from.y) * slope - left)
            }
            from = to
        }
        return sum
    }
}
