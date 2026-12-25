// FontBuilding/StemFinder.swift
// What PostScript fonts tell rasterizers: where the stems of a glyph are, and which heights and thicknesses its letters share.

import FontCore
import FontParser
import FontSubsetter
import FontUnicode

/// A level or upright line, or where a curve has its end in that direction. Coordinates are named by their number in the path, so that they can
/// be looked up in each master.
struct StemEdge {
    var at: Int, value: Float, from: Float, to: Float
    /// Whether ink begins here, going up or to the right.
    var isStart: Bool
    var isRound: Bool
}

/// Two edges with ink between them, or one that stands for itself. The other one is then -1.
struct GlyphStem {
    var low: Int, high: Int, weight: Float = 0
}

/// Some of the stems of a glyph. The highest bit of the first byte is for the first one.
struct StemMask: Equatable {
    var bytes: [UInt8]
    init(_ stems: [Int], of count: Int) {
        bytes = Array(repeating: 0, count: (count &+ 7) / 8)
        for i in stems { bytes[i / 8] |= 0x80 &>> UInt8(i & 7) }
    }
}

/// The stems of a glyph, and which ones count from which part of the path on.
struct StemPlan {
    var level: [GlyphStem] = [], upright: [GlyphStem] = []
    /// Empty if all count everywhere.
    var masks: [(at: Int, bits: StemMask)] = []
    /// Groups with spaces between them that are to stay alike.
    var counters: [StemMask] = []
}

struct StemFinder {
    typealias Kind = PathRecorder.Kind
    let unitsPerEm: Float
    /// The common heights of letters.
    var zones: [(range: ClosedRange<Float>, isTop: Bool)] = []

    init(_ unitsPerEm: Int) { self.unitsPerEm = Float(unitsPerEm) }

    // MARK: - Edges

    /// Level ones, then upright ones. None if this is a picture rather than a letter.
    func edges(_ kinds: [Kind], _ masters: [[Float]]) -> [[StemEdge]] {
        let v = masters[0]
        var area: Float = 0, pieces: [(from: Int, to: Int, at: Int, isRound: Bool)] = [], at = 0, first = 0, last = 0
        func turn(_ a: Int, _ b: Int) { area += v[a] * v[b &+ 1] - v[b] * v[a &+ 1] }
        func close() { if last != first { turn(last, first); pieces.append((last, first, last, false)) } }
        for k in kinds {
            switch k {
            case .move: close(); first = at; last = at; at &+= 2
            case .cubic:
                turn(last, at); turn(at, at &+ 2); turn(at &+ 2, at &+ 4)
                pieces.append((last, at, last, true)); pieces.append((at &+ 2, at &+ 4, at &+ 4, true))
                last = at &+ 4; at &+= 6
            default: turn(last, at); pieces.append((last, at, last, false)); last = at; at &+= 2
            }
        }
        close()
        return [1, 0].map { axis in
            let other = 1 &- axis
            var out: [StemEdge] = []
            for p in pieces where v[p.from &+ axis] == v[p.to &+ axis] && v[p.from &+ other] != v[p.to &+ other] && masters.allSatisfy({ $0[p.from &+ axis] == $0[p.to &+ axis] }) {
                let a = v[p.from &+ other], b = v[p.to &+ other]
                // Ink is on the left of a path that runs against the clock.
                out.append(StemEdge(at: p.at &+ axis, value: v[p.at &+ axis], from: min(a, b), to: max(a, b), isStart: (b > a) == ((area > 0) == (axis == 1)), isRound: p.isRound))
            }
            out.sort { ($0.value, $0.isStart ? 0 : 1, $0.from) < ($1.value, $1.isStart ? 0 : 1, $1.from) }
            var joined: [StemEdge] = []
            for e in out {
                if let l = joined.last, l.value == e.value, l.isStart == e.isStart, e.from <= l.to + 1, isSame(l.at, e.at, masters) {
                    joined[joined.count &- 1].to = max(l.to, e.to); joined[joined.count &- 1].isRound = l.isRound && e.isRound
                } else { joined.append(e) }
            }
            return joined.count > 200 ? [] : joined
        }
    }

    private func isSame(_ a: Int, _ b: Int, _ masters: [[Float]]) -> Bool { a == b || a >= 0 && b >= 0 && masters.allSatisfy { $0[a] == $0[b] } }

    // MARK: - Stems

    /// Pairs of edges that look at each other. `edges` go up.
    func stems(_ edges: [StemEdge], _ masters: [[Float]], isLevel: Bool) -> [GlyphStem] {
        var out: [GlyphStem] = [], isPaired = Array(repeating: false, count: edges.count)
        func add(_ a: Int, _ b: Int) {
            let low = edges[a], high = edges[b], width = high.value - low.value, common = min(low.to, high.to) - max(low.from, high.from)
            guard width <= unitsPerEm * 0.3, common * 4 >= width, masters.allSatisfy({ $0[high.at] > $0[low.at] }) else { return }
            var weight = common * (1 - width / unitsPerEm)
            if isLevel, isShared(low) || isShared(high) { weight *= 2 }
            isPaired[a] = true; isPaired[b] = true
            if let i = out.firstIndex(where: { isSame($0.low, low.at, masters) && isSame($0.high, high.at, masters) }) { out[i].weight += weight } else { out.append(GlyphStem(low: low.at, high: high.at, weight: weight)) }
        }
        for (i, e) in edges.enumerated() {
            if e.isStart {
                var k = i &+ 1
                while k < edges.count, edges[k].isStart || edges[k].value <= e.value || min(edges[k].to, e.to) <= max(edges[k].from, e.from) { k &+= 1 }
                if k < edges.count { add(i, k) }
            } else {
                var k = i &- 1
                while k >= 0, !edges[k].isStart || edges[k].value >= e.value || min(edges[k].to, e.to) <= max(edges[k].from, e.from) { k &-= 1 }
                if k >= 0 { add(k, i) }
            }
        }
        // An edge without a partner matters if it is where many letters end.
        if isLevel {
            for (i, e) in edges.enumerated() where !isPaired[i] && isShared(e) {
                let s = GlyphStem(low: e.isStart ? e.at : -1, high: e.isStart ? -1 : e.at, weight: e.to - e.from)
                if !out.contains(where: { isSame($0.low, s.low, masters) && $0.high == s.high || isSame($0.high, s.high, masters) && $0.low == s.low }) { out.append(s) }
            }
        }
        // The most important ones, of as many as fit on the stack.
        if out.count > 23 { out.sort { $0.weight > $1.weight }; out.removeSubrange(23...) }
        let v = masters[0]
        func place(_ s: GlyphStem) -> (Float, Float) { s.low < 0 ? (v[s.high], v[s.high]) : (v[s.low], s.high < 0 ? v[s.low] : v[s.high]) }
        out.sort { place($0) < place($1) }
        return out
    }
    private func isShared(_ e: StemEdge) -> Bool { zones.contains { $0.isTop != e.isStart && $0.range.contains(e.value) } }

    /// All stems of a glyph. Stems that touch can't count at the same time, so that these change along the path.
    func plan(_ kinds: [Kind], _ masters: [[Float]]) -> StemPlan {
        let edges = edges(kinds, masters), level = stems(edges[0], masters, isLevel: true), all = level + stems(edges[1], masters, isLevel: false)
        if all.isEmpty { return StemPlan() }
        var clashes = [UInt64](repeating: 0, count: all.count)
        for i in all.indices {
            for k in i &+ 1 ..< all.count where (i < level.count) == (k < level.count) {
                let a = all[i], b = all[k]
                func ends(_ s: GlyphStem, _ m: [Float]) -> (Float, Float) { (m[s.low < 0 ? s.high : s.low], m[s.high < 0 ? s.low : s.high]) }
                if masters.contains(where: { m in let x = ends(a, m), y = ends(b, m); return x.0 <= y.1 && y.0 <= x.1 }) { clashes[i] |= 1 &<< UInt64(k); clashes[k] |= 1 &<< UInt64(i) }
            }
        }
        let order = all.indices.sorted { (-all[$0].weight, $0) < (-all[$1].weight, $1) }
        func fill(_ bits: UInt64, _ use: (Int) -> Bool) -> UInt64 {
            var bits = bits
            for i in order where bits & clashes[i] == 0 && use(i) { bits |= 1 &<< UInt64(i) }
            return bits
        }
        func hasClash(_ a: UInt64, _ b: UInt64) -> Bool { all.indices.contains { a >> UInt64($0) & 1 != 0 && clashes[$0] & b != 0 } }

        // As long as what the path touches goes together, nothing changes. If it doesn't, better do that between contours.
        var masks: [(at: Int, bits: UInt64)] = [(0, 0)], recent: UInt64 = 0, move = 0, at = 0
        let v = masters[0]
        if clashes.contains(where: { $0 != 0 }) {
            for (i, k) in kinds.enumerated() {
                let p = at &+ (k == .cubic ? 4 : 0)
                at = p &+ 2
                let own = fill(0) { s in
                    let c = p &+ (s < level.count ? 1 : 0)
                    return [all[s].low, all[s].high].contains { $0 >= 0 && v[$0] == v[c] && isSame($0, c, masters) }
                }
                if k == .move { move = i; recent = 0 }
                let now = masks.count &- 1
                if hasClash(own, masks[now].bits) {
                    if move > masks[now].at, !hasClash(own, recent) {
                        // What this contour asked for so far stays with the earlier ones as well. It does no harm there.
                        masks.append((move, recent | own))
                    } else { masks.append((i, own)) }
                } else { masks[now].bits |= own }
                recent |= own
                if hasClash(recent, recent) { recent = own }
            }
        }
        for i in masks.indices { masks[i].bits = fill(masks[i].bits) { _ in true } }
        // Only what counts somewhere is written.
        let used = masks.reduce(0) { $0 | $1.bits }, kept = all.indices.filter { used >> UInt64($0) & 1 != 0 }
        var out = StemPlan(level: kept.filter { $0 < level.count }.map { all[$0] }, upright: kept.filter { $0 >= level.count }.map { all[$0] })
        if masks.contains(where: { $0.bits != used }) {
            for m in masks {
                let bits = StemMask(kept.indices.filter { m.bits >> UInt64(kept[$0]) & 1 != 0 }, of: kept.count)
                if out.masks.last?.bits != bits { out.masks.append((m.at, bits)) }
            }
        }
        return out
    }
}

extension FontWriter {
    /// What letters have in common, for the `Private` dictionary. Each list is there at every place of `places`, the default first.
    struct FoundStems {
        var places: [[Int]] = []
        /// Pairs of heights: the baseline and what is above, and what is below. Then thicknesses.
        var heights: [[Float]] = [], depths: [[Float]] = [], level: [[Float]] = [], upright: [[Float]] = []
        /// More thicknesses, if they don't vary.
        var levels: [Float] = [], uprights: [Float] = []
        var isIdeographic = false, isBold = false
        /// Only what a designer said.
        var family: (heights: [[Float]], depths: [[Float]]) = ([], []), scale: Float?, shift: Float?, fuzz: Float?
    }

    /// Looks at the letters of the font, and tells `finder` about their heights.
    mutating func studyStems(_ finder: inout StemFinder) throws(FontDesignError) -> FoundStems {
        // The letters that most fonts have, and some of the others.
        var usual: [Int] = [], others: [Int] = [], ideographs = 0
        for (g, d) in glyphs.enumerated() {
            guard let c = d.characters.min() else { continue }
            switch ShapingProperties(c.value).generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .otherLetter, .decimalNumber: break
            default: continue
            }
            if c.value < 0x80 { usual.append(g) } else { others.append(g) }
            if 0x3040...0xA000 ~= c.value || 0xAC00...0xD7AF ~= c.value { ideographs &+= 1 }
        }
        var out = FoundStems()
        out.isIdeographic = ideographs &* 2 > others.count
        if others.count > 200 { others = (0..<200).map { others[$0 &* others.count / 200] } }

        typealias Ref = (draft: Int, at: Int, other: Int)
        var drafts: [GlyphDraft] = [], zones: [(low: Ref, high: Ref, isTop: Bool, votes: Int)] = [], widths: [[(ref: Ref, votes: Int)]] = [[], []]
        for set in [usual, others] {
            var votes: [(value: Float, isRound: Bool, isTop: Bool, ref: Ref)] = [], studied = 0, stems: [[Ref]] = [[], []]
            for g in set {
                let d = try outline(g), (kinds, masters) = Self.cubics(d), edges = finder.edges(kinds, masters)
                guard let bottom = edges[0].first(where: { $0.isStart }), let top = edges[0].last(where: { !$0.isStart }) else { continue }
                let n = drafts.count
                drafts.append(GlyphDraft(places: d.places, masters: masters))
                studied &+= 1
                votes.append((bottom.value, bottom.isRound, false, (n, bottom.at, -1))); votes.append((top.value, top.isRound, true, (n, top.at, -1)))
                for i in 0..<2 { for s in finder.stems(edges[i], masters, isLevel: false) { stems[i].append((n, s.high, s.low)) } }
            }
            votes.sort { $0.value < $1.value }
            let reach = finder.unitsPerEm * 0.025, enough = max(3, studied / 14)
            for isTop in [false, true] {
                var left = votes.filter { $0.isTop == isTop }
                for _ in 0..<8 {
                    var best = 0..<0, j = 0
                    for i in left.indices {
                        while j < left.count, left[j].value - left[i].value <= reach { j &+= 1 }
                        if j &- i > best.count { best = i..<j }
                    }
                    guard best.count >= enough else { break }
                    let flat = left[best].filter { !$0.isRound }, round = left[best].filter { $0.isRound }
                    // Round letters go a little further out.
                    let a = flat.isEmpty ? round[round.count / 2] : flat[flat.count / 2], far = isTop ? round.count &* 4 / 5 : round.count / 5
                    let b = round.isEmpty || (round[far].value > a.value) != isTop ? a : round[far]
                    zones.append((isTop ? a.ref : b.ref, isTop ? b.ref : a.ref, isTop, best.count))
                    left.removeSubrange(best)
                }
            }
            func width(_ r: Ref) -> Float { drafts[r.draft].masters[0][r.at] - drafts[r.draft].masters[0][r.other] }
            for i in 0..<2 where widths[i].isEmpty {
                for r in stems[i].sorted(by: { width($0) < width($1) }) {
                    if let l = widths[i].last, width(l.ref) == width(r) { widths[i][widths[i].count &- 1].votes &+= 1 } else { widths[i].append((r, 1)) }
                }
            }
        }

        // The same letters at all places where one of them is drawn.
        let refs = zones.flatMap { [$0.low, $0.high] } + widths.flatMap { $0.map { $0.ref } }
        out.places = Array(Set(refs.flatMap { drafts[$0.draft].places })).sorted { $0.lexicographicallyPrecedes($1) }
        let all = [design.axes.map { _ in 0 }] + out.places
        var known: [Int: [[Float]]] = [:]
        func values(_ r: Ref) -> [Float] {
            if known[r.draft] == nil { known[r.draft] = all.map { drafts[r.draft].values(at: $0, &space) } }
            return known[r.draft]!.map { Float(rounded($0[r.at] - (r.other < 0 ? 0 : $0[r.other]))) }
        }
        // Zones need room between them, also in all masters. The first one is the baseline.
        var kept: [(low: [Float], high: [Float], isTop: Bool)] = []
        for z in zones.enumerated().sorted(by: { (!$0.element.isTop ? 0 : 1, -$0.element.votes, $0.offset) < (!$1.element.isTop ? 0 : 1, -$1.element.votes, $1.offset) }).map({ $0.element }) {
            let low = values(z.low), high = values(z.high), number = kept.reduce(0) { $0 &+ ($1.isTop == z.isTop ? 1 : 0) }
            guard number < 6, zip(low, high).allSatisfy({ $0 <= $1 }), kept.allSatisfy({ k in
                let isAbove = low[0] > k.high[0]
                return all.indices.allSatisfy { isAbove ? low[$0] > k.high[$0] + 3 : high[$0] < k.low[$0] - 3 }
            }) else { continue }
            if z.isTop, let base = kept.first, low[0] < base.high[0] { continue }
            if !z.isTop, let base = kept.first, low[0] > base.high[0] { continue }
            kept.append((low, high, z.isTop))
        }
        if let base = kept.first, !base.isTop {
            finder.zones = kept.map { ($0.low[0]...$0.high[0], $0.isTop) }
            kept.sort { $0.low[0] < $1.low[0] }
            for i in all.indices {
                func list(_ z: [(low: [Float], high: [Float], isTop: Bool)]) -> [Float] { z.flatMap { [$0.low[i], $0.high[i]] } }
                out.heights.append(list([base] + kept.filter { $0.isTop })); out.depths.append(list(kept.filter { !$0.isTop && $0.low[0] < base.low[0] }))
            }
        }
        for i in 0..<2 {
            guard let most = widths[i].max(by: { $0.votes < $1.votes }) else { continue }
            let own = values(most.ref).map { [$0] }
            if own.contains(where: { $0[0] <= 0 }) { continue }
            var more = widths[i].filter { $0.votes > 2 }.sorted { $0.votes > $1.votes }.prefix(12).map { values($0.ref)[0] }.sorted()
            if !more.contains(own[0][0]) { more = [] }
            if i == 0 { out.level = own; out.levels = more } else { out.upright = own; out.uprights = more }
        }
        return out
    }
}
