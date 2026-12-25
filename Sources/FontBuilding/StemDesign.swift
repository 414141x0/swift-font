// FontBuilding/StemDesign.swift
// Where letters are fitted to pixels, said by the designer instead of found out.

import FontCore
import FontParser
import FontSubsetter

/// A stem of a glyph: two edges with ink between them, which are to be as sharp as they can. It may have only one of them.
public struct Stem: Hashable, Sendable {
    public var low: DesignNumber?, high: DesignNumber?
    /// From the lower or left edge to the upper or right one.
    public init(_ low: DesignNumber, _ high: DesignNumber) { self.low = low; self.high = high }
    private init(low: DesignNumber?, high: DesignNumber?) { self.low = low; self.high = high }
    /// An edge with ink above it, such as the foot of an `I`.
    public static func bottom(_ at: DesignNumber) -> Stem { Stem(low: at, high: nil) }
    /// An edge with ink below it.
    public static func top(_ at: DesignNumber) -> Stem { Stem(low: nil, high: at) }
}

/// What a rasterizer should know about the shape of a glyph with PostScript outlines.
///
///     var m = GlyphDesign("m", …)
///     m.hints = GlyphHints(level: [.bottom(0), Stem(420, 480)], upright: [Stem(60, 130), Stem(260, 330), Stem(460, 530)])
///     m.hints?.counters = [[2, 3, 4]]          // the three legs stay evenly apart
public struct GlyphHints: Hashable, Sendable {
    /// Stems that lie, and stems that stand.
    public var level: [Stem], upright: [Stem]
    /// Stems that lie over each other can't count at the same time.
    public struct Change: Hashable, Sendable {
        /// A move, line or curve of the path by its number, from which on this is so. The first is 0.
        public var at: Int
        /// The stems that count, by their numbers in `level` and, going on from there, in `upright`.
        public var stems: Set<Int>
        public init(at: Int, _ stems: Set<Int>) { self.at = at; self.stems = stems }
    }
    /// Empty if all stems count everywhere.
    public var changes: [Change] = []
    /// Groups of stems, by number, with spaces between them that are to stay alike, like those of an `m` or in a complex ideograph. The most important group first.
    public var counters: [Set<Int>] = []
    public init(level: [Stem] = [], upright: [Stem] = [], changes: [Change] = [], counters: [Set<Int>] = []) {
        self.level = level; self.upright = upright; self.changes = changes; self.counters = counters
    }
}

/// Heights and thicknesses that the letters of a font with PostScript outlines share.
public struct SharedStems: Sendable {
    /// From where flat letters end to where round ones do, which go a little further out.
    public struct Zone: Hashable, Sendable {
        public var low: DesignNumber, high: DesignNumber
        public init(_ low: DesignNumber, _ high: DesignNumber) { self.low = low; self.high = high }
    }
    /// The baseline, and the tops of letters above it: up to seven in all.
    public var heights: [Zone]
    /// Where letters end below the baseline: up to five.
    public var depths: [Zone]
    /// The same of the family's regular font. Small sizes of all its fonts are then equally high.
    public var familyHeights: [Zone] = [], familyDepths: [Zone] = []
    /// The usual thickness of stems that lie, and of those that stand.
    public var level: DesignNumber?, upright: DesignNumber?
    /// Other common thicknesses, at most twelve.
    public var levels: [Float] = [], uprights: [Float] = []
    /// Below how many pixels to a unit round letters are as high as flat ones, how far they have to go beyond them to be higher at all, and by how much zones are wider
    /// than they say.
    public var scale: Float?, shift: Float?, fuzz: Float?
    /// Whether thin stems are made bolder at small sizes.
    public var isBold = false
    /// Whether most glyphs are ideographs.
    public var isIdeographic = false
    public init(heights: [Zone], depths: [Zone] = [], level: DesignNumber? = nil, upright: DesignNumber? = nil) { self.heights = heights; self.depths = depths; self.level = level; self.upright = upright }
}

extension FontWriter {
    /// A number at each of some places. The first is that at the default.
    private mutating func values(_ n: DesignNumber, at places: [[Int]]) throws(FontDesignError) -> [Float] {
        let first = Float(rounded(n.value))
        if n.others.isEmpty { return Array(repeating: first, count: places.count &+ 1) }
        let others = try space.sorted(n.others), model = space.model(for: others.map { $0.place }), all = [[n.value]] + others.map { [$0.value] }
        return [first] + places.map { Float(rounded(model.value(all, at: $0)[0])) }
    }

    /// The stems that the designer gave for a glyph. Their edges go behind the coordinates of its path.
    mutating func plan(_ h: GlyphHints, _ glyph: String, _ places: [[Int]], _ points: inout [[Float]]) throws(FontDesignError) -> StemPlan {
        let all = h.level + h.upright, isGiven = { (s: Set<Int>) in s.allSatisfy { all.indices.contains($0) } }
        guard all.count <= 96, all.allSatisfy({ $0.low != nil || $0.high != nil }), h.changes.allSatisfy({ isGiven($0.stems) }), h.counters.allSatisfy(isGiven) else { throw .badHints(glyph) }
        var stems: [GlyphStem] = []
        func add(_ n: DesignNumber?) throws(FontDesignError) -> Int {
            guard let n else { return -1 }
            for (m, v) in try values(n, at: places).enumerated() { points[m].append(v) }
            return points[0].count &- 1
        }
        for s in all { stems.append(GlyphStem(low: try add(s.low), high: try add(s.high))) }
        let v = points[0]
        func place(_ i: Int) -> (Float, Float) { let s = stems[i]; return s.low < 0 ? (v[s.high] - 20, v[s.high]) : s.high < 0 ? (v[s.low], v[s.low] + 21) : (v[s.low], v[s.high]) }
        let level = h.level.indices.sorted { place($0) < place($1) }, upright = (h.level.count..<all.count).sorted { place($0) < place($1) }, order = level + upright
        func bits(_ s: Set<Int>) -> StemMask { StemMask(order.indices.filter { s.contains(order[$0]) }, of: order.count) }
        var out = StemPlan(level: level.map { stems[$0] }, upright: upright.map { stems[$0] })
        for c in h.changes.sorted(by: { $0.at < $1.at }) {
            if out.masks.isEmpty, c.at > 0 { out.masks.append((0, bits(Set(all.indices)))) }
            out.masks.append((c.at, bits(c.stems)))
        }
        out.counters = h.counters.map(bits)
        return out
    }

    /// What the designer said about all letters, at all places where some of it changes.
    mutating func shared(_ s: SharedStems, _ finder: inout StemFinder) throws(FontDesignError) -> FoundStems {
        var out = FoundStems()
        let zones = [s.heights, s.depths, s.familyHeights, s.familyDepths]
        guard s.heights.count <= 7, s.depths.count <= 5, s.familyHeights.count <= 7, s.familyDepths.count <= 5, s.levels.count <= 12, s.uprights.count <= 12 else { throw .tooMuch(.cff) }
        var places = Set<[Int]>()
        for n in zones.flatMap({ $0.flatMap { [$0.low, $0.high] } }) + [s.level, s.upright].compactMap({ $0 }) { for p in try space.sorted(n.others) { places.insert(p.place) } }
        out.places = places.sorted { $0.lexicographicallyPrecedes($1) }
        func lists(_ n: [DesignNumber]) throws(FontDesignError) -> [[Float]] {
            var all = [[Float]](repeating: [], count: out.places.count &+ 1)
            for n in n { for (i, v) in try values(n, at: out.places).enumerated() { all[i].append(v) } }
            return all
        }
        func sorted(_ z: [SharedStems.Zone]) -> [DesignNumber] { z.sorted { $0.low.value < $1.low.value }.flatMap { [$0.low, $0.high] } }
        out.heights = try lists(sorted(s.heights)); out.depths = try lists(sorted(s.depths))
        out.family = (try lists(sorted(s.familyHeights)), try lists(sorted(s.familyDepths)))
        if let n = s.level { out.level = try lists([n]) }
        if let n = s.upright { out.upright = try lists([n]) }
        out.levels = s.levels.sorted(); out.uprights = s.uprights.sorted()
        out.scale = s.scale; out.shift = s.shift; out.fuzz = s.fuzz; out.isBold = s.isBold; out.isIdeographic = s.isIdeographic
        let base = s.heights.min { $0.low.value < $1.low.value }
        finder.zones = s.heights.map { ($0.low.value...max($0.low.value, $0.high.value), $0 != base) } + s.depths.map { ($0.low.value...max($0.low.value, $0.high.value), false) }
        return out
    }
}
