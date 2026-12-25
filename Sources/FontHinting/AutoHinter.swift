// FontHinting/AutoHinter.swift
// Fits glyphs of any font to rows of pixels, without the font's help.
//
// Only heights change, for smooth text whose horizontal positions are free. What belongs on a row is found by looking at
// the font: the heights where many letters of a script begin or end, and the thickness of horizontal strokes. A glyph is
// then fitted with one increasing function of the height, made of straight pieces, which can't bend or tear an outline.

import FontCore
import FontParser
import FontUnicode

/// Fits the glyphs of a font at one design-space position, at any size. Looking at the letters of a script happens when its first glyph is wanted.
public struct AutoHinter: ~Copyable {
    /// A height where letters begin or end.
    struct Zone: Equatable {
        var flat: Float
        /// Where round letters go, a little further out.
        var round: Float
        var isTop: Bool
    }
    struct ScriptShape {
        var zones: [Zone] = []
        /// How thick horizontal strokes usually are. 0 if there are none.
        var stroke: Float = 0
        /// The height of most lowercase letters, or 0.
        var xHeight: Float = 0

        /// How much taller or lower letters get so that lowercase ones fill whole rows. Text is easier to read with rather too tall than too small letters.
        func stretch(scale: Float, unitsPerEm: Float) -> Float {
            let h = xHeight * scale
            guard h > 2 else { return 1 }
            let k = (h + (h < 8 ? 0.2 : 0.1)).rounded() / h
            return abs(k - 1) * unitsPerEm * scale < 1.5 ? k : 1
        }
    }

    public let face: FontFace
    public let unitsPerEm: Float
    private var outliner: GlyphOutliner
    private var tracer = StrokeFinder()
    private var fitter = HeightFitter()
    private var shapes: [ScriptShape?] = Array(repeating: nil, count: 256)
    /// The script of each glyph that has a character of its own, and letters of each script to look at.
    private var glyphScripts: [UInt8] = []
    private var letters: [[(glyph: UInt32, isLowercase: Bool)]] = []
    private var mainScript = 0

    public init(_ face: FontFace, coordinates: [F2Dot14] = []) {
        self.face = face
        unitsPerEm = Float(face.unitsPerEm)
        outliner = GlyphOutliner(face, coordinates: coordinates)
        sortGlyphs()
    }

    /// Draws a glyph in pixels, with y pointing up. Returns false if there is nothing to draw.
    @discardableResult
    public mutating func draw<S: OutlineSink>(_ glyph: UInt32, ppem: Float, into sink: inout S) -> Bool {
        guard ppem > 0, ppem.isFinite else { return false }
        let script = Int(glyph) < glyphScripts.count && glyphScripts[Int(glyph)] > 2 ? Int(glyphScripts[Int(glyph)]) : mainScript
        if shapes[script] == nil { shapes[script] = study(script) }
        tracer.begin()
        outliner.draw(glyph, into: &tracer)
        guard !tracer.verbs.isEmpty, let shape = shapes[script] else { return false }
        tracer.findEdges(tolerance: unitsPerEm * 0.01)
        let scale = ppem / unitsPerEm, heightScale = scale * shape.stretch(scale: scale, unitsPerEm: unitsPerEm)
        fitter.fit(tracer.edges, lowest: tracer.lowest, highest: tracer.highest, shape, scale: heightScale, unitsPerEm: unitsPerEm)
        tracer.replay(scale: scale, heightScale: heightScale, fitter.anchors, into: &sink)
        return true
    }

    // MARK: - Studying the font

    private mutating func sortGlyphs() {
        letters = Array(repeating: [], count: 256)
        let count = outliner.source.glyphCount
        glyphScripts = Array(repeating: 0, count: count)
        var counts = [Int](repeating: 0, count: 256), digits: [(glyph: UInt32, isLowercase: Bool)] = []
        CharacterMap(face, findsSymbols: false).forEach { c, g in
            let p = ShapingProperties(c), s = Int(p.script.index)
            if 0x30...0x39 ~= c { digits.append((g, false)) }
            guard s > 2, s < 255, Int(g) < count else { return }
            glyphScripts[Int(g)] = UInt8(s)
            counts[s] &+= 1
            switch p.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .otherLetter: letters[s].append((g, p.generalCategory == .lowercaseLetter))
            default: break
            }
        }
        for s in 3..<255 where counts[s] > 0 {
            if counts[s] > counts[mainScript] { mainScript = s }
            // The first letters of a script are its most important ones.
            let l = letters[s]
            if l.count > 120 { letters[s] = Array(l.prefix(80)) + stride(from: 80, to: l.count, by: max(1, (l.count &- 80) / 40)).map { l[$0] } }
            letters[s] += digits
        }
    }

    private mutating func study(_ script: Int) -> ScriptShape {
        var votes: [(y: Float, isRound: Bool, isTop: Bool, isLowercase: Bool)] = [], strokes: [Float] = []
        var studied = 0
        for letter in letters[script] {
            tracer.begin()
            outliner.draw(letter.glyph, into: &tracer)
            tracer.findEdges(tolerance: unitsPerEm * 0.01)
            var top: StrokeFinder.Edge?, bottom: StrokeFinder.Edge?
            for e in tracer.edges {
                if e.isTop, e.y > top?.y ?? -.infinity { top = e }
                if !e.isTop, e.y < bottom?.y ?? .infinity { bottom = e }
            }
            guard let top, let bottom else { continue }
            studied &+= 1
            votes.append((top.y, top.isRound, true, letter.isLowercase)); votes.append((bottom.y, bottom.isRound, false, letter.isLowercase))
            for (i, e) in tracer.edges.enumerated() where e.isTop {
                if let k = HeightFitter.partner(of: i, in: tracer.edges, limit: unitsPerEm * 0.3) { strokes.append(e.y - tracer.edges[k].y) }
            }
        }
        var shape = ScriptShape()
        if strokes.count >= 3 { strokes.sort(); shape.stroke = strokes[strokes.count / 2] }
        votes.sort { $0.y < $1.y }
        let reach = unitsPerEm * 0.03, enough = max(3, studied / 12)
        var mostVotes = 0
        for isTop in [false, true] {
            var left = votes.filter { $0.isTop == isTop }
            while shape.zones.count < 12 {
                // The heights within reach of each other that most letters have.
                var best = 0..<0, j = 0
                for i in 0..<left.count {
                    j = max(j, i)
                    while j < left.count, left[j].y - left[i].y <= reach { j &+= 1 }
                    if j &- i > best.count { best = i..<j }
                }
                guard best.count >= enough else { break }
                let flats = left[best].filter { !$0.isRound }.map { $0.y }, rounds = left[best].filter { $0.isRound }.map { $0.y }
                let flat = flats.isEmpty ? rounds[rounds.count / 2] : flats[flats.count / 2]
                let round = rounds.isEmpty ? flat : rounds[rounds.count / 2]
                shape.zones.append(Zone(flat: flat, round: isTop ? max(flat, round) : min(flat, round), isTop: isTop))
                let weight = left[best].reduce(0) { $0 &+ ($1.isLowercase ? 1000 : 1) }
                if isTop, weight >= 1000, weight > mostVotes { mostVotes = weight; shape.xHeight = flat }
                left.removeSubrange(best)
            }
        }
        return shape
    }
}

/// Remembers an outline, and finds the horizontal parts of it.
struct StrokeFinder: OutlineSink {
    /// A horizontal line, or the top or bottom of a curve.
    struct Edge: Equatable {
        var y: Float
        var x0: Float
        var x1: Float
        /// Whether the inside is below it.
        var isTop: Bool
        var isRound: Bool
    }
    enum Verb: UInt8 { case move, line, quad, cubic, close }

    private(set) var verbs: [Verb] = []
    private var points: [Point2D] = []
    private(set) var edges: [Edge] = []
    private var area: Float = 0
    /// Of all points on the outline.
    private(set) var lowest: Float = .infinity, highest: Float = -.infinity
    private var start = Point2D.zero, last = Point2D.zero

    mutating func begin() {
        verbs.removeAll(keepingCapacity: true); points.removeAll(keepingCapacity: true); edges.removeAll(keepingCapacity: true)
        area = 0; start = .zero; last = .zero
        lowest = .infinity; highest = -.infinity
    }

    private mutating func add(_ v: Verb, _ p: Point2D) {
        verbs.append(v)
        points.append(p)
        lowest = min(lowest, p.y); highest = max(highest, p.y)
        area += last.x * p.y - last.y * p.x
        last = p
    }
    mutating func moveTo(_ p: Point2D) { last = p; start = p; add(.move, p) }
    mutating func lineTo(_ p: Point2D) { add(.line, p) }
    mutating func quadTo(control: Point2D, to: Point2D) { points.append(control); add(.quad, to) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { points.append(c1); points.append(c2); add(.cubic, to) }
    mutating func close() {
        verbs.append(.close)
        area += last.x * start.y - last.y * start.x
        last = start
    }

    /// `tolerance` is how much lower than its top a curve may be to still count as part of it.
    mutating func findEdges(tolerance: Float) {
        edges.removeAll(keepingCapacity: true)
        // Counterclockwise outlines have their inside on the left.
        let isTopToRight = area < 0
        var k = 0, from = Point2D.zero, first = Point2D.zero
        for v in verbs {
            switch v {
            case .move: from = points[k]; first = from; k &+= 1
            case .line: addLine(from, points[k], isTopToRight, tolerance); from = points[k]; k &+= 1
            case .quad:
                let c = points[k], to = points[k &+ 1]
                addCurve(from, from + (c - from) * (2 / 3), to + (c - to) * (2 / 3), to, isTopToRight, tolerance)
                from = to; k &+= 2
            case .cubic:
                addCurve(from, points[k], points[k &+ 1], points[k &+ 2], isTopToRight, tolerance)
                from = points[k &+ 2]; k &+= 3
            case .close: addLine(from, first, isTopToRight, tolerance); from = first
            }
        }
        edges.sort { $0.y < $1.y }
    }

    private mutating func addLine(_ a: Point2D, _ b: Point2D, _ isTopToRight: Bool, _ tolerance: Float) {
        let dx = b.x - a.x, dy = b.y - a.y
        guard abs(dx) > tolerance, abs(dy) < abs(dx) * 0.07, abs(dy) < tolerance * 2 else { return }
        edges.append(Edge(y: (a.y + b.y) / 2, x0: min(a.x, b.x), x1: max(a.x, b.x), isTop: (dx > 0) == isTopToRight, isRound: false))
    }

    private mutating func addCurve(_ p: Point2D, _ c1: Point2D, _ c2: Point2D, _ q: Point2D, _ isTopToRight: Bool, _ tolerance: Float) {
        // The height's derivative is 3(a + 2bt + ct²).
        let a = c1.y - p.y, b = c2.y - 2 * c1.y + p.y, c = q.y - 3 * c2.y + 3 * c1.y - p.y
        let size = abs(a) + abs(b) + abs(c)
        guard size > 1e-6 else { addLine(p, q, isTopToRight, tolerance); return }
        func point(_ t: Float) -> Point2D {
            let u = 1 - t
            return p * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + q * (t * t * t)
        }
        func look(_ root: Float) {
            guard root > -0.02, root < 1.02 else { return }
            let t = min(max(root, 0), 1), bend = abs(6 * (b + c * t))
            guard bend > 1e-3 * size else { return }
            let reach = (2 * tolerance / bend).squareRoot()
            let from = point(max(0, t - reach)), to = point(min(1, t + reach)), dx = to.x - from.x
            guard abs(dx) > tolerance else { return }
            edges.append(Edge(y: point(t).y, x0: min(from.x, to.x), x1: max(from.x, to.x), isTop: (dx > 0) == isTopToRight, isRound: true))
        }
        if abs(c) < 1e-4 * size {
            if abs(b) > 1e-6 * size { look(-a / (2 * b)) }
        } else {
            let d = b * b - a * c
            guard d >= 0 else { return }
            let s = d.squareRoot()
            look((-b + s) / c); look((-b - s) / c)
        }
    }

    /// Draws what was remembered at another size, with heights changed as `anchors` say.
    func replay<S: OutlineSink>(scale: Float, heightScale: Float, _ anchors: [HeightFitter.Anchor], into sink: inout S) {
        func fit(_ p: Point2D) -> Point2D { Point2D(x: p.x * scale, y: HeightFitter.apply(anchors, p.y, heightScale)) }
        var k = 0
        for v in verbs {
            switch v {
            case .move: sink.moveTo(fit(points[k])); k &+= 1
            case .line: sink.lineTo(fit(points[k])); k &+= 1
            case .quad: sink.quadTo(control: fit(points[k]), to: fit(points[k &+ 1])); k &+= 2
            case .cubic: sink.cubicTo(c1: fit(points[k]), c2: fit(points[k &+ 1]), to: fit(points[k &+ 2])); k &+= 3
            case .close: sink.close()
            }
        }
    }
}

/// Decides which heights of a glyph go where.
struct HeightFitter {
    /// A height in the font, and where it goes in pixels.
    struct Anchor: Equatable {
        var y: Float
        var to: Float
        /// Whether the inside is below it.
        var isTop: Bool
    }

    private(set) var anchors: [Anchor] = []
    private var strokes: [Stroke] = []

    /// The height of `y` in pixels.
    static func apply(_ anchors: [Anchor], _ y: Float, _ scale: Float) -> Float {
        guard let first = anchors.first, let last = anchors.last else { return y * scale }
        if y <= first.y { return first.to + (y - first.y) * scale }
        if y >= last.y { return last.to + (y - last.y) * scale }
        var k = 1
        while anchors[k].y < y { k &+= 1 }
        let a = anchors[k &- 1], b = anchors[k]
        return a.to + (y - a.y) * (b.to - a.to) / (b.y - a.y)
    }

    /// The other side of the stroke that has edge `i`, if there is one no more than `limit` away.
    static func partner(of i: Int, in edges: [StrokeFinder.Edge], limit: Float) -> Int? {
        let e = edges[i]
        var k = i
        while true {
            k = e.isTop ? k &- 1 : k &+ 1
            guard edges.indices.contains(k), abs(edges[k].y - e.y) <= limit else { return nil }
            let o = edges[k]
            guard o.isTop != e.isTop, o.y != e.y else { continue }
            let shared = min(e.x1, o.x1) - max(e.x0, o.x0)
            if shared > 0.3 * min(e.x1 - e.x0, o.x1 - o.x0) { return k }
        }
    }

    /// How thick a stroke should be, in pixels: nearly whole numbers, so that its edges are sharp, but thin strokes stay light.
    static func thickness(_ w: Float, usual: Float) -> Float {
        let w = abs(w - usual) < 0.6 ? usual : w
        if w < 1 { return max(w, 0.7) }
        if w >= 3 { return w.rounded() }
        let whole = w.rounded(.down), part = w - whole
        return whole + (part < 0.15 ? part : part < 0.5 ? 0.15 : part < 0.85 ? 0.85 : part)
    }

    mutating func fit(_ edges: [StrokeFinder.Edge], lowest: Float, highest: Float, _ shape: AutoHinter.ScriptShape, scale: Float, unitsPerEm: Float) {
        anchors.removeAll(keepingCapacity: true)
        let usual = shape.stroke * scale, limit = min(unitsPerEm * 0.025, 0.5 / scale)

        // Anything much thicker isn't a stroke but a stem, seen from its end.
        let thickest = shape.stroke > 0 ? min(max(shape.stroke * 2, unitsPerEm * 0.07), unitsPerEm * 0.3) : unitsPerEm * 0.3

        // Edges at heights that many letters share.
        for (i, e) in edges.enumerated() {
            var best: Float?, nearest = limit
            for z in shape.zones where z.isTop == e.isTop {
                let d = e.y >= min(z.flat, z.round) && e.y <= max(z.flat, z.round) ? 0 : min(abs(e.y - z.flat), abs(e.y - z.round))
                guard d < nearest || best == nil && d <= nearest else { continue }
                nearest = d
                let flat = z.flat * scale, fitted = flat.rounded()
                let over = abs(z.round - z.flat) * scale, isOver = abs(e.y - z.round) < abs(e.y - z.flat)
                let extra: Float = !isOver || over < 0.5 ? 0 : over < 0.75 ? 0.5 : over.rounded()
                best = fitted + (z.isTop ? extra : -extra)
            }
            // Common heights are only roughly the same, so an edge may be too far from where its zone goes.
            guard let best, abs(best - e.y * scale) < 0.75 else { continue }
            add(Anchor(y: e.y, to: best, isTop: e.isTop), scale)
            // The other side of the stroke.
            if let k = Self.partner(of: i, in: edges, limit: thickest), !isInZone(edges[k], shape, limit) {
                let w = Self.thickness(abs(edges[k].y - e.y) * scale, usual: usual)
                add(Anchor(y: edges[k].y, to: best + (e.isTop ? -w : w), isTop: !e.isTop), scale)
            }
        }

        // What sticks out a little further than the rest of a glyph would only leave a shadow on the next row.
        if let first = anchors.first, first.y > lowest, (first.y - lowest) * scale < 0.5, isZone(first.y, edges, shape, limit) {
            anchors.insert(Anchor(y: lowest, to: first.to, isTop: false), at: 0)
        }
        if let last = anchors.last, last.y < highest, (highest - last.y) * scale < 0.5, isZone(last.y, edges, shape, limit) {
            anchors.append(Anchor(y: highest, to: last.to, isTop: true))
        }

        // Strokes in between.
        strokes.removeAll(keepingCapacity: true)
        for (i, e) in edges.enumerated() where !e.isTop && !isAnchored(e.y, scale) {
            guard let k = Self.partner(of: i, in: edges, limit: thickest), Self.partner(of: k, in: edges, limit: thickest) == i,
                  !isAnchored(edges[k].y, scale), (strokes.last?.y1 ?? -.infinity) < e.y - 0.25 / scale else { continue }
            var s = Stroke(y0: e.y, y1: edges[k].y)
            s.width = Self.thickness((s.y1 - s.y0) * scale, usual: usual)
            let center = Self.apply(anchors, (s.y0 + s.y1) / 2, scale), low = center - s.width / 2
            // Three rows for a thin stroke to be in the middle of; or three for the lower edge of a thicker one, and three for its upper edge.
            let middle = s.width <= 1 ? center.rounded(.down) + (1 - s.width) / 2 : low.rounded(), top = (low + s.width).rounded() - s.width
            s.places = [middle, middle - 1, middle + 1, top, top - 1, top + 1]
            s.wanted = low
            strokes.append(s)
        }
        placeStrokes(scale)
    }

    /// A horizontal stroke that isn't at a common height.
    private struct Stroke {
        var y0: Float, y1: Float
        /// In pixels: how thick it will be, and where its lower edge would be without rows of pixels.
        var width: Float = 0, wanted: Float = 0
        /// Where its lower edge may go.
        var places = InlineArray<6, Float>(repeating: 0)
        /// The least cost of all strokes up to this one if it's in each of these places, and where the one before is then.
        var costs = InlineArray<6, Float>(repeating: .infinity)
        var before = InlineArray<6, Int8>(repeating: 0)
    }

    /// Puts all strokes on rows so that together they move as little as possible, and gaps between them stay open. If that can't be done, they stay where they are.
    private mutating func placeStrokes(_ scale: Float) {
        guard let last = strokes.indices.last else { return }
        /// What it costs to change a gap from `old` to `new`.
        func cost(_ new: Float, _ old: Float, isOpen: Bool = true) -> Float {
            if new < (isOpen ? min(old * 0.6, 0.9) : 0) { return .infinity }
            return (new - old) * (new - old)
        }
        for i in strokes.indices {
            let s = strokes[i]
            let below = anchors.last { $0.y < s.y0 }, above = anchors.first { $0.y > s.y1 }
            for k in 0..<(s.width <= 1 ? 3 : 6) {
                let bottom = s.places[k], shift = bottom - s.wanted
                var c = abs(shift) > 1.1 ? .infinity : shift * shift
                if let above, i == last || strokes[i &+ 1].y0 > above.y { c += cost(above.to - bottom - s.width, (above.y - s.y1) * scale, isOpen: !above.isTop) }
                if i > 0, below == nil || strokes[i &- 1].y1 > below!.y {
                    let p = strokes[i &- 1], gap = (s.y0 - p.y1) * scale
                    var least = Float.infinity
                    for j in 0..<6 where p.costs[j] < least {
                        let t = p.costs[j] + cost(bottom - p.places[j] - p.width, gap)
                        if t < least { least = t; strokes[i].before[k] = Int8(j) }
                    }
                    c += least
                } else {
                    if let below { c += cost(bottom - below.to, (s.y0 - below.y) * scale, isOpen: below.isTop) }
                    if i > 0 {
                        let p = strokes[i &- 1].costs
                        var j = 0
                        for m in 1..<6 where p[m] < p[j] { j = m }
                        strokes[i].before[k] = Int8(j)
                        c += p[j]
                    }
                }
                strokes[i].costs[k] = c
            }
        }
        var k = 0
        for m in 1..<6 where strokes[last].costs[m] < strokes[last].costs[k] { k = m }
        guard strokes[last].costs[k] < .infinity else { return }
        for i in strokes.indices.reversed() {
            let s = strokes[i], bottom = s.places[k]
            add(Anchor(y: s.y0, to: bottom, isTop: false), scale)
            add(Anchor(y: s.y1, to: bottom + s.width, isTop: true), scale)
            k = Int(s.before[k])
        }
    }

    private func isZone(_ y: Float, _ edges: [StrokeFinder.Edge], _ shape: AutoHinter.ScriptShape, _ limit: Float) -> Bool {
        edges.contains { $0.y == y && isInZone($0, shape, limit) }
    }
    private func isInZone(_ e: StrokeFinder.Edge, _ shape: AutoHinter.ScriptShape, _ limit: Float) -> Bool {
        shape.zones.contains { $0.isTop == e.isTop && e.y >= min($0.flat, $0.round) - limit && e.y <= max($0.flat, $0.round) + limit }
    }
    private func isAnchored(_ y: Float, _ scale: Float) -> Bool { anchors.contains { abs($0.y - y) * scale < 0.25 } }

    /// Adds an anchor unless there's one at that height, or it would turn something upside down.
    private mutating func add(_ a: Anchor, _ scale: Float) {
        var k = anchors.count
        while k > 0, anchors[k &- 1].y > a.y { k &-= 1 }
        if k > 0, (a.y - anchors[k &- 1].y) * scale < 0.25 || a.to <= anchors[k &- 1].to { return }
        if k < anchors.count, (anchors[k].y - a.y) * scale < 0.25 || a.to >= anchors[k].to { return }
        anchors.insert(a, at: k)
    }
}
