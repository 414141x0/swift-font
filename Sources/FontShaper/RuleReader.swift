// FontShaper/RuleReader.swift
// GSUB and GPOS as they are in the font.
//
// Indexing all rules takes as long as shaping a few thousand glyphs, and most fonts never see that many. So a face starts out by searching the font's own tables,
// and makes its index when it turns out to be worth it. This is the first half: the same engine runs on both.

import FontCore
import FontParser
import FontUnicode

extension FontBytes {
    /// Number of a glyph in a coverage table plus one, or 0 if it isn't there.
    @inline(__always)
    func covered(_ at: Int, _ glyph: Int) -> Int {
        let n = u16(at &+ 2)
        switch u16(at) {
        case 1:
            let i = partitionPoint(n) { u16(at &+ 4 &+ $0 &* 2) < glyph }
            return i < n && u16(at &+ 4 &+ i &* 2) == glyph ? i &+ 1 : 0
        case 2:
            let r = at &+ 4 &+ partitionPoint(n) { u16(at &+ 6 &+ $0 &* 6) < glyph } &* 6
            return r < at &+ 4 &+ n &* 6 && u16(r) <= glyph ? (u16(r &+ 4) &+ glyph &- u16(r)) & 0xFFFF &+ 1 : 0
        default: return 0
        }
    }
    /// Class of a glyph in a class table.
    func glyphClass(_ at: Int, _ glyph: Int) -> Int {
        switch u16(at) {
        case 1:
            let i = glyph &- u16(at &+ 2)
            return i >= 0 && i < u16(at &+ 4) ? u16(at &+ 6 &+ i &* 2) : 0
        case 2:
            let n = u16(at &+ 2), r = at &+ 4 &+ partitionPoint(n) { u16(at &+ 6 &+ $0 &* 6) < glyph } &* 6
            return r < at &+ 4 &+ n &* 6 && u16(r) <= glyph ? u16(r &+ 4) : 0
        default: return 0
        }
    }
}

/// A set of glyphs that may take others for its own, but never misses one.
struct GlyphDigest: BitwiseCopyable, Sendable {
    private var bits = InlineArray<3, UInt64>(repeating: 0)
    private static var shifts: InlineArray<3, UInt32> { [0, 4, 8] }

    @inline(__always) mutating func insert(_ g: UInt32) { for i in 0..<3 { bits[i] |= 1 &<< UInt64(g &>> Self.shifts[i] & 63) } }
    @inline(__always) mutating func insert(_ r: ClosedRange<UInt32>) {
        for i in 0..<3 {
            let a = r.lowerBound &>> Self.shifts[i], b = r.upperBound &>> Self.shifts[i]
            if b &- a >= 63 { bits[i] = ~0; continue }
            let low: UInt64 = 1 &<< UInt64(a & 63), high: UInt64 = 1 &<< UInt64(b & 63)
            // All bits from one to the other, also when that goes around the end.
            bits[i] |= high &+ (high &- low) &- (high < low ? 1 : 0)
        }
    }
    @inline(__always) func mayHave(_ g: UInt32) -> Bool {
        bits[0] &>> UInt64(g & 63) & bits[1] &>> UInt64(g &>> 4 & 63) & bits[2] &>> UInt64(g &>> 8 & 63) & 1 != 0
    }
    @inline(__always) func mayMeet(_ o: GlyphDigest) -> Bool { bits[0] & o.bits[0] != 0 && bits[1] & o.bits[1] != 0 && bits[2] & o.bits[2] != 0 }
}

/// Where the tables are that shaping searches.
struct RuleSource: BitwiseCopyable, Sendable {
    /// List of lookups.
    var list = 0, lookupCount = 0
    /// Glyph classes, classes of marks, and sets of marks, all in GDEF.
    var classes = 0, attachments = 0, markSets = 0
    var glyphCount = 0

    @inline(never) func props(_ b: borrowing FontBytes, _ glyph: Int) -> UInt16 {
        guard glyph < glyphCount, classes != 0 else { return 0 }
        switch b.glyphClass(classes, glyph) {
        case 1: return GlyphInfo.GProps.base
        case 2: return GlyphInfo.GProps.ligature
        case 3: return GlyphInfo.GProps.mark | (attachments == 0 ? 0 : UInt16(truncatingIfNeeded: b.glyphClass(attachments, glyph) &<< 8))
        default: return 0
        }
    }
    @inline(__always) func lookup(_ b: borrowing FontBytes, _ i: Int) -> Int {
        let rel = i < lookupCount ? b.u16(list &+ 2 &+ i &* 2) : 0
        return rel == 0 ? 0 : list &+ rel
    }
}

/// What the head of a subtable says.
struct SubtableHead {
    /// The subtable with its class tables as they are in the font.
    var subtable: LayoutSubtable
    /// The glyphs it can start at, and how many of them it has something for.
    var coverage: Int
    var limit = 65536

    /// Finds subtable `i` of a lookup, and its type after looking through extensions.
    @inline(__always)
    static func find(_ b: borrowing FontBytes, _ lookup: Int, _ i: Int, gpos: Bool) -> (at: Int, type: Int)? {
        let type = b.u16(lookup), rel = b.u16(lookup &+ 6 &+ i &* 2), at = lookup &+ rel
        if rel == 0 { return nil }
        if type != (gpos ? 9 : 7) { return at < b.count ? (at, type) : nil }
        let inner = at &+ b.u32(at &+ 4)
        return b.u16(at) == 1 && inner < b.count ? (inner, b.u16(at &+ 2)) : nil
    }

    init?(_ b: borrowing FontBytes, _ at: Int, type: Int, gpos: Bool) {
        let format = b.u16(at), o = UInt32(at)
        func u(_ d: Int) -> UInt16 { UInt16(b.u16(at &+ d)) }
        coverage = at &+ b.u16(at &+ 2)
        switch (gpos, type, format) {
        case (false, 1, 1): subtable = LayoutSubtable(kind: .singleDelta, offset: o)
        case (false, 1, 2): subtable = LayoutSubtable(kind: .singleList, offset: o); limit = b.u16(at &+ 4)
        case (false, 2, 1): subtable = LayoutSubtable(kind: .multiple, offset: o)
        case (false, 3, 1): subtable = LayoutSubtable(kind: .alternate, offset: o); limit = b.u16(at &+ 4)
        case (false, 4, 1): subtable = LayoutSubtable(kind: .ligature, offset: o); limit = b.u16(at &+ 4)
        case (false, 8, 1):
            let nBack = b.u16(at &+ 4), look = at &+ 6 &+ nBack &* 2, nLook = b.u16(look), subst = look &+ 2 &+ nLook &* 2
            subtable = LayoutSubtable(kind: .reverseChain, offset: UInt32(subst &+ 2), sets: o, n0: UInt16(nBack), n2: UInt16(nLook))
            limit = b.u16(subst)
        case (true, 1, 1): subtable = LayoutSubtable(kind: .adjust1, offset: o, n0: u(4))
        case (true, 1, 2): subtable = LayoutSubtable(kind: .adjust2, offset: o, n0: u(4)); limit = b.u16(at &+ 6)
        case (true, 2, 1): subtable = LayoutSubtable(kind: .pair1, offset: o, n0: u(4), n1: u(6), n2: u(8))
        case (true, 2, 2):
            subtable = LayoutSubtable(kind: .pair2, offset: UInt32(at &+ 16), sets: o, n0: u(4), n1: u(6), n2: u(12), n3: u(14))
            subtable.a = GlyphMap(classes: b.u16(at &+ 8), of: at); subtable.b = GlyphMap(classes: b.u16(at &+ 10), of: at)
        case (true, 3, 1):
            subtable = LayoutSubtable(kind: .cursive, offset: o, n0: u(4)); subtable.a = GlyphMap(coverage: coverage); limit = b.u16(at &+ 4)
        case (true, 4, 1), (true, 5, 1), (true, 6, 1):
            subtable = LayoutSubtable(kind: type == 4 ? .markBase : type == 5 ? .markLigature : .markMark, offset: o, n0: u(6))
            subtable.a = GlyphMap(coverage: at &+ b.u16(at &+ 4))
        case (false, 5, 1), (true, 7, 1): subtable = LayoutSubtable(kind: .context1, offset: o); limit = b.u16(at &+ 4)
        case (false, 6, 1), (true, 8, 1): subtable = LayoutSubtable(kind: .chain1, offset: o); limit = b.u16(at &+ 4)
        case (false, 5, 2), (true, 7, 2):
            subtable = LayoutSubtable(kind: .context2, offset: o)
            subtable.b = GlyphMap(classes: b.u16(at &+ 4), of: at)
            limit = b.u16(at &+ 6)
        case (false, 6, 2), (true, 8, 2):
            subtable = LayoutSubtable(kind: .chain2, offset: o)
            subtable.a = GlyphMap(classes: b.u16(at &+ 4), of: at); subtable.b = GlyphMap(classes: b.u16(at &+ 6), of: at)
            subtable.c = GlyphMap(classes: b.u16(at &+ 8), of: at)
            limit = b.u16(at &+ 10)
        case (false, 5, 3), (true, 7, 3), (false, 6, 3), (true, 8, 3):
            let isChained = type == (gpos ? 8 : 6), nBack = isChained ? b.u16(at &+ 2) : 0
            let input = isChained ? at &+ 4 &+ nBack &* 2 : at &+ 2, nIn = b.u16(input), first = input &+ (isChained ? 2 : 4)
            let look = first &+ nIn &* 2, nLook = isChained ? b.u16(look) : 0, records = isChained ? look &+ 2 &+ nLook &* 2 : at &+ 4
            guard nIn > 0 else { return nil }
            subtable = LayoutSubtable(kind: isChained ? .chain3 : .context3, offset: UInt32(isChained ? records &+ 2 : look), sets: o,
                                      n0: UInt16(nBack), n1: UInt16(nIn), n2: UInt16(nLook), n3: UInt16(b.u16(records)))
            coverage = at &+ b.u16(first)
        default: return nil
        }
    }

    /// What the engine needs to know about glyph number `c` of the coverage: that number, or the glyph's class. `nil` if there is nothing for it.
    @inline(__always)
    func parameter(_ b: borrowing FontBytes, _ glyph: Int, _ c: Int, classOf: (GlyphMap, Int) -> Int) -> Int? {
        let at = Int(subtable.offset)
        switch subtable.kind {
        case .context1, .chain1: return c < limit && b.u16(at &+ 6 &+ c &* 2) != 0 ? c : nil
        case .context2, .chain2:
            let k = classOf(subtable.b, glyph)
            return k < limit && b.u16(at &+ (subtable.kind == .chain2 ? 12 : 8) &+ k &* 2) != 0 ? k : nil
        case .cursive: return c < limit && b.u16(at &+ 6 &+ c &* 4) != 0 ? c : nil
        case .pair2: return classOf(subtable.a, glyph)
        default: return c < limit ? c : nil
        }
    }
}

extension LayoutSubtable {
    /// Where the glyph sets before, in and after the input are listed, for tables that aren't indexed: format 3 of contexts, and reverse chains.
    @inline(__always) func setLists() -> (before: Int, input: Int, after: Int) {
        let at = Int(sets)
        if kind == .context3 { return (0, at &+ 8, 0) }
        let input = at &+ (kind == .chain3 ? 8 : 6) &+ Int(n0) &* 2
        return kind == .chain3 ? (at &+ 4, input, input &+ Int(n1) &* 2) : (at &+ 6, 0, input &+ 2)
    }
}

/// A lookup of a face without an index, and the glyphs it can start at.
struct LookupStart: BitwiseCopyable, Sendable {
    let lookup: Int
    private(set) var isReverse = false
    private(set) var digest = GlyphDigest()

    init(_ b: borrowing FontBytes, lookup: Int, gpos: Bool) {
        self.lookup = lookup
        guard lookup != 0 else { return }
        for i in 0..<b.fit(b.u16(lookup &+ 4), lookup &+ 6, 2) {
            guard let s = SubtableHead.find(b, lookup, i, gpos: gpos) else { continue }
            if !gpos, s.type == 8 { isReverse = true }
            guard let head = SubtableHead(b, s.at, type: s.type, gpos: gpos) else { continue }
            let at = head.coverage, n = b.u16(at &+ 2)
            switch b.u16(at) {
            case 1: for k in 0..<b.fit(n, at &+ 4, 2) { digest.insert(UInt32(b.u16(at &+ 4 &+ k &* 2))) }
            case 2:
                for k in 0..<b.fit(n, at &+ 4, 6) {
                    let r = at &+ 4 &+ k &* 6, first = UInt32(b.u16(r)), last = UInt32(b.u16(r &+ 2))
                    if first <= last { digest.insert(first...last) }
                }
            default: break
            }
        }
    }
}

extension LayoutView {
    /// Flags of a lookup, as in `LayoutLookup.props`.
    func flags(_ lookup: Int) -> UInt32 {
        let flag = bytes.u16(lookup &+ 2)
        return UInt32(flag) | (flag & 0x10 != 0 ? UInt32(bytes.u16(lookup &+ 6 &+ bytes.u16(lookup &+ 4) &* 2)) &<< 16 : 0)
    }
}

extension ShapeBuffer {
    /// Applies a lookup at the current glyph without an index.
    @inline(never)
    mutating func applyLookup(at lookup: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let glyph = Int(info[idx].codepoint), n = v.bytes.u16(lookup &+ 4), gpos = iter.gpos
        for i in 0..<n where successful {
            patience &-= 1
            guard let s = SubtableHead.find(v.bytes, lookup, i, gpos: gpos), let head = SubtableHead(v.bytes, s.at, type: s.type, gpos: gpos) else { continue }
            let c = v.bytes.covered(head.coverage, glyph)
            if c == 0 { continue }
            guard let p = head.parameter(v.bytes, glyph, c &- 1, classOf: { v.value($0, UInt32($1)) }) else { continue }
            if apply(head.subtable, p, v, font) { return true }
        }
        return false
    }

    /// Applies a lookup to the whole buffer without an index. Returns whether it did: if there are many rules to try, an index is quicker.
    @inline(never)
    mutating func run(_ l: LookupStart, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let lookup = l.lookup, digest = l.digest
        guard len > 0, iter.mask != 0 else { return true }
        charge(len / 16)
        patience &-= len / 8
        iter.setProps(v.flags(lookup))
        let subtables = v.bytes.u16(lookup &+ 4)
        if subtables >= 32 {
            var starts = 0
            for i in 0..<len where mayStart(i, digest, v) { starts &+= 1 }
            if starts &* subtables > patience { patience = -1 }
        }
        if patience < 0 { return false }
        iter.lastBase = -1; iter.lastBaseUntil = 0
        if l.isReverse {
            idx = len &- 1
            while idx >= 0, successful {
                if mayStart(idx, digest, v) { _ = applyLookup(at: lookup, v, font) }
                idx &-= 1
            }
            idx = 0
            return true
        }
        if iter.gpos { idx = 0 } else { clearOutput() }
        while successful {
            var j = idx
            while j < len, !mayStart(j, digest, v) { j &+= 1 }
            if j > idx { if iter.gpos { idx = j } else { nextGlyphs(j &- idx) } }
            if idx >= len || !successful { break }
            if !applyLookup(at: lookup, v, font) { if iter.gpos { idx &+= 1 } else { nextGlyph() } }
            if patience < 0 { isMidway = true; return false }
        }
        if !iter.gpos { sync() }
        return true
    }
    @inline(__always)
    private func mayStart(_ i: Int, _ digest: GlyphDigest, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        let g = info[i]
        return digest.mayHave(g.codepoint) && g.mask & iter.mask != 0 && GlyphFilter.passes(g, iter.props, v)
    }
}
