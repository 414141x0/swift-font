// FontBuilding/OutlineDraft.swift
// Outlines of all masters of a glyph side by side, and turning their cubic curves into quadratic ones.

import FontCore
import FontGraphics
import FontParser
import FontSubsetter

/// The curves of a path as plain numbers, which masters can be compared and mixed by.
struct PathRecorder: OutlineSink {
    enum Kind: UInt8 { case move, line, quad, cubic }
    var kinds: [Kind] = []
    /// Coordinates in turn.
    var values: [Float] = []
    private mutating func add(_ k: Kind, _ p: Point2D...) { kinds.append(k); for p in p { values.append(p.x); values.append(p.y) } }
    mutating func moveTo(_ p: Point2D) {
        // Nothing was drawn from there.
        if kinds.last == .move { kinds.removeLast(); values.removeLast(2) }
        add(.move, p)
    }
    mutating func lineTo(_ p: Point2D) { begin(); add(.line, p) }
    mutating func quadTo(control: Point2D, to: Point2D) { begin(); add(.quad, control, to) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { begin(); add(.cubic, c1, c2, to) }
    mutating func close() { start = nil }
    mutating func finish() { if kinds.last == .move { kinds.removeLast(); values.removeLast(2) } }
    /// Where the contour began, to go on from there if something follows its end without a move.
    private var start: Point2D? = .zero
    private mutating func begin() {
        if kinds.isEmpty { add(.move, .zero) }
        if start == nil {
            // The last contour's first point.
            var i = values.count
            for k in kinds.reversed() { i &-= k == .quad ? 4 : k == .cubic ? 6 : 2; if k == .move { break } }
            if kinds.last != .move { add(.move, Point2D(x: values[i], y: values[i &+ 1])) }
        }
        start = .zero
    }
}

/// A glyph at all its places.
struct GlyphDraft {
    var kinds: [PathRecorder.Kind] = []
    var parts: [Int] = []
    /// The default is not among them, but is the first of `masters`.
    var places: [[Int]] = []
    /// For each master: the coordinates of the path; six numbers for each part; and the advance, vertical advance and vertical origin.
    var masters: [[Float]] = []
    /// For each part the axes that it sets, by number, and for each master where it sets them, part after part, in 2.14.
    var partAxes: [[Int]] = [], partPlaces: [[Float]] = []
    /// When each part is there.
    var partConditions: [PartCondition?] = []
    /// Without its parts.
    var withoutParts: GlyphDraft { GlyphDraft(kinds: kinds, places: places, masters: masters.map { Array($0.prefix(coordinateCount) + $0.suffix(3)) }) }
    var advance: [Float] { masters.map { $0[$0.count &- 3] } }
    var verticalAdvance: [Float] { masters.map { $0[$0.count &- 2] } }
    var verticalOrigin: [Float] { masters.map { $0[$0.count &- 1] } }
    var coordinateCount: Int { masters[0].count &- 3 &- parts.count &* 6 }

    /// A part of a master, or what it is likely to be in between.
    func values(at place: [Int], _ space: inout DesignSpace) -> [Float] {
        if !place.contains(where: { $0 != 0 }) { return masters[0] }
        if let i = places.firstIndex(of: place) { return masters[i &+ 1] }
        return places.isEmpty ? masters[0] : space.model(for: places).value(masters, at: place)
    }
}

extension GlyphDraft {
    /// Where parts set their axes, in the same way.
    func settings(at place: [Int], _ space: inout DesignSpace) -> [Float] { GlyphDraft(places: places, masters: partPlaces).values(at: place, &space) }
}

/// Points of a TrueType contour.
struct QuadraticOutline {
    var masters: [[Point2D]]
    var isOnCurve: [Bool] = []
    var ends: [Int] = []
    /// `glyph` is only a name for what goes wrong.
    init(_ d: GlyphDraft, tolerance: Float) {
        let n = d.masters.count
        masters = Array(repeating: [], count: n)
        var at = 0, first = 0
        func p(_ m: Int, _ i: Int) -> Point2D { Point2D(x: d.masters[m][at &+ i &* 2], y: d.masters[m][at &+ i &* 2 &+ 1]) }
        for k in d.kinds {
            switch k {
            case .move: end(&first); for m in 0..<n { masters[m].append(p(m, 0)) }; isOnCurve.append(true); at &+= 2
            case .line: for m in 0..<n { masters[m].append(p(m, 0)) }; isOnCurve.append(true); at &+= 2
            case .quad: for m in 0..<n { masters[m].append(p(m, 0)); masters[m].append(p(m, 1)) }; isOnCurve += [false, true]; at &+= 4
            case .cubic:
                let curves = (0..<n).map { m in CubicCurve(masters[m][masters[m].count &- 1], p(m, 0), p(m, 1), p(m, 2)) }
                var count = 1
                var all = curves.compactMap { $0.quadratics(1, tolerance) }
                while all.count < n { count &+= 1; all = curves.compactMap { $0.quadratics(count, count < 64 ? tolerance : .infinity) } }
                for m in 0..<n { masters[m] += all[m]; masters[m].append(p(m, 2)) }
                isOnCurve += Array(repeating: false, count: count) + [true]
                at &+= 6
            }
        }
        end(&first)
    }

    private mutating func end(_ first: inout Int) {
        let last = masters[0].count &- 1
        defer { first = masters[0].count; if first > (ends.last ?? -1) &+ 1 { ends.append(first &- 1) } }
        guard last > first else { return }
        // The way back to the start is always there.
        if isOnCurve[last], masters.allSatisfy({ $0[first] == $0[last] }) {
            for m in masters.indices { masters[m].removeLast() }
            isOnCurve.removeLast()
        }
        // Points halfway between two controls go without saying.
        var i = first &+ 1
        while i &+ 1 < isOnCurve.count {
            if isOnCurve[i], !isOnCurve[i &- 1], !isOnCurve[i &+ 1], masters.allSatisfy({ m in
                let c = m[i &- 1].midpoint(to: m[i &+ 1])
                return abs(m[i].x - c.x) < 0.01 && abs(m[i].y - c.y) < 0.01
            }) {
                for m in masters.indices { masters[m].remove(at: i) }
                isOnCurve.remove(at: i)
            } else { i &+= 1 }
        }
    }
}

struct CubicCurve {
    let a, b, c, d: Point2D
    init(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D) { self.a = a; self.b = b; self.c = c; self.d = d }

    /// The controls of `n` quadratic curves in a row, which meet halfway between them. `nil` if they would be too far away.
    func quadratics(_ n: Int, _ tolerance: Float) -> [Point2D]? {
        if n == 1 {
            // Where the tangents cross, or in the middle if they don't.
            let u = b - a, v = d - c, k = u.x * v.y - u.y * v.x
            let q = abs(k) > 1e-6 ? a + u * (((c.x - a.x) * v.y - (c.y - a.y) * v.x) / k) : ((b + c) * 3 - a - d) * 0.25
            return isNear(.zero, a + (q - a) * (2 / 3) - b, d + (q - d) * (2 / 3) - c, .zero, tolerance) ? [q] : nil
        }
        var out: [Point2D] = [], start = a, miss = Point2D.zero
        for i in 0..<n {
            let s = piece(Float(i) / Float(n), Float(i &+ 1) / Float(n))
            let q = out.last ?? s.control(0), next = i &+ 1 < n ? piece(Float(i &+ 1) / Float(n), Float(i &+ 2) / Float(n)).control(Float(i &+ 1) / Float(n &- 1)) : q
            if i == 0 { out.append(q) }
            let end = i &+ 1 < n ? (q + next) * 0.5 : d, newMiss = end - s.d
            if !isNear(miss, start + (q - start) * (2 / 3) - s.b, end + (q - end) * (2 / 3) - s.c, newMiss, tolerance) { return nil }
            if i &+ 1 < n { out.append(next) }
            start = end; miss = newMiss
        }
        return out
    }
    private func control(_ t: Float) -> Point2D {
        let p = a + (b - a) * 1.5, q = d + (c - d) * 1.5
        return p + (q - p) * t
    }
    private func piece(_ s: Float, _ e: Float) -> CubicCurve {
        func at(_ t: Float) -> (Point2D, Point2D) {
            let u = 1 - t, x = a * (u * u * u) + b * (3 * u * u * t), y = c * (3 * u * t * t) + d * (t * t * t)
            let v = (b - a) * (3 * u * u) + (c - b) * (6 * u * t), w = (d - c) * (3 * t * t)
            return (x + y, v + w)
        }
        let (p, v) = at(s), (q, w) = at(e), k = (e - s) / 3
        return CubicCurve(p, p + v * k, q - w * k, q)
    }
    /// Whether a curve with these controls stays within a distance of zero.
    private func isNear(_ a: Point2D, _ b: Point2D, _ c: Point2D, _ d: Point2D, _ tolerance: Float, _ depth: Int = 0) -> Bool {
        func length(_ p: Point2D) -> Float { (p.x * p.x + p.y * p.y).squareRoot() }
        if length(a) > tolerance || length(d) > tolerance { return false }
        if length(b) <= tolerance && length(c) <= tolerance || depth > 12 { return true }
        let mid = (a + (b + c) * 3 + d) * 0.125
        if length(mid) > tolerance { return false }
        let k = (d + c - b - a) * 0.125
        return isNear(a, (a + b) * 0.5, mid - k, mid, tolerance, depth &+ 1) && isNear(mid, mid + k, (c + d) * 0.5, d, tolerance, depth &+ 1)
    }
}
