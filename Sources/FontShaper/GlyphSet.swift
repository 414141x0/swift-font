// FontShaper/GlyphSet.swift
// Some of a font's glyphs, and which of them its features have something for.

import FontCore
import FontParser
import FontUnicode

/// A set of glyphs, with one bit for each that the font has.
public struct GlyphSet: Hashable, Sendable {
    /// How many glyphs there are in the font.
    public let glyphCount: Int
    private var bits: [UInt64]

    public init(glyphCount: Int) {
        self.glyphCount = max(0, glyphCount)
        bits = Array(repeating: 0, count: (self.glyphCount &+ 63) / 64)
    }
    /// The glyphs that `isMember` is true for.
    public init(glyphCount: Int, where isMember: (GlyphID) -> Bool) {
        self.init(glyphCount: glyphCount)
        for g in 0..<UInt32(self.glyphCount) where isMember(GlyphID(rawValue: g)) { insert(GlyphID(rawValue: g)) }
    }

    public var isEmpty: Bool { bits.allSatisfy { $0 == 0 } }
    public var count: Int { bits.reduce(0) { $0 &+ $1.nonzeroBitCount } }
    public var first: GlyphID? { bits.firstIndex { $0 != 0 }.map { GlyphID(rawValue: UInt32($0 &* 64 &+ bits[$0].trailingZeroBitCount)) } }

    public func contains(_ glyph: GlyphID) -> Bool {
        let g = Int(glyph.rawValue)
        return g < glyphCount && bits[g / 64] &>> UInt64(g & 63) & 1 != 0
    }
    /// Glyphs that the font doesn't have are left out.
    public mutating func insert(_ glyph: GlyphID) {
        let g = Int(glyph.rawValue)
        if g < glyphCount { bits[g / 64] |= 1 &<< UInt64(g & 63) }
    }
    public mutating func formUnion(_ other: GlyphSet) { for i in 0..<min(bits.count, other.bits.count) { bits[i] |= other.bits[i] } }
    public func forEach(_ body: (GlyphID) -> Void) {
        for i in bits.indices {
            var word = bits[i]
            while word != 0 { body(GlyphID(rawValue: UInt32(i &* 64 &+ word.trailingZeroBitCount))); word &= word &- 1 }
        }
    }
}

extension ShapingFace {
    /// The glyphs that a setting of a feature can begin to change something at, in text of any script. For small capitals these are the letters that have one, and
    /// for ligatures the letters that one starts with.
    public func glyphs(changedBy feature: FontFeature) -> GlyphSet {
        var out = GlyphSet(glyphCount: glyphCount)
        let data = font.data, b = FontBytes(data.span.bytes)
        if morx != 0 || mort != 0 {
            let aat = indexed().aat
            for t in aat.subtables(turnedOnBy: feature, b) {
                for g in 0..<glyphCount where aat.starts(t, b, g, glyphCount: glyphCount) { out.insert(GlyphID(rawValue: UInt32(g))) }
            }
        } else if feature.value != 0 {
            for lookup in lookups(of: feature.tag, b) {
                for i in 0..<b.u16(lookup &+ 4) {
                    guard let s = SubtableHead.find(b, lookup, i, gpos: false), let head = SubtableHead(b, s.at, type: s.type, gpos: false) else { continue }
                    LayoutCompiler.forEachCovered(b, head.coverage) { g, _ in out.insert(GlyphID(rawValue: UInt32(g))) }
                }
            }
        }
        return out
    }

    /// The forms that glyphs have in vertical lines, for those that have one; the others stay as they are.
    public func verticalForms(of glyphs: [GlyphID]) -> [GlyphID] {
        let data = font.data, b = FontBytes(data.span.bytes)
        // `vrt2` is `vert` and more: also letters lying on their side.
        let all = lookups(of: Tag("vrt2"), b), rules = all.isEmpty ? lookups(of: .vert, b) : all
        if !rules.isEmpty { return glyphs.map { GlyphID(rawValue: UInt32(rules.reduce(Int($0.rawValue)) { replacement(b, lookup: $1, $0) })) } }
        guard morx != 0 || mort != 0 else { return glyphs }
        let aat = indexed().aat, tables = aat.subtables(turnedOnBy: FontFeature(.vert), b).filter { $0.kind == .noncontextual }
        return glyphs.map { glyph in
            GlyphID(rawValue: UInt32(tables.reduce(Int(glyph.rawValue)) { g, t in
                let v = AATLookup.value(b, t.body, g, size: 2, glyphCount: glyphCount)
                return v == 0 || v >= glyphCount ? g : v
            }))
        }
    }

    /// Where the lookups of a feature start, whatever scripts and languages it is there for, in the order they are applied.
    private func lookups(of tag: Tag, _ b: borrowing FontBytes) -> [Int] {
        let table = LayoutTable(b, at: gsub), source = source(gpos: false)
        guard table.features != 0 else { return [] }
        var numbers: Set<Int> = []
        for i in 0..<b.u16(table.features) where table.featureTag(b, i) == tag {
            let at = table.features &+ b.u16(table.features &+ 6 &+ i &* 6)
            for k in 0..<b.u16(at &+ 2) { numbers.insert(b.u16(at &+ 4 &+ k &* 2)) }
        }
        return numbers.sorted().map { source.lookup(b, $0) }.filter { $0 != 0 }
    }
    /// What a lookup replaces one glyph with, if it does that without looking at others.
    private func replacement(_ b: borrowing FontBytes, lookup: Int, _ glyph: Int) -> Int {
        for i in 0..<b.u16(lookup &+ 4) {
            guard let s = SubtableHead.find(b, lookup, i, gpos: false), let head = SubtableHead(b, s.at, type: s.type, gpos: false) else { continue }
            let c = b.covered(head.coverage, glyph)
            if c == 0 || c > head.limit { continue }
            switch head.subtable.kind {
            case .singleDelta: return (glyph &+ b.u16(s.at &+ 4)) & 0xFFFF
            case .singleList: return b.u16(s.at &+ 4 &+ c &* 2)
            default: continue
            }
        }
        return glyph
    }
}
