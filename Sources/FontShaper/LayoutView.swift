// FontShaper/LayoutView.swift
// Everything the layout engine reads while it runs, borrowed from the face for the duration of one pass.

import FontCore
import FontParser
import FontUnicode

/// Whether maps and sets of glyphs are looked up in an index or searched for in the font. As a type, so that neither costs the other anything.
protocol RuleAccess { static var isIndexed: Bool { get } }
enum Indexed: RuleAccess { static var isIndexed: Bool { true } }
enum Searched: RuleAccess { static var isIndexed: Bool { false } }

struct LayoutView<Access: RuleAccess>: ~Escapable, BitwiseCopyable {
    /// The font up to the end of the table being applied.
    private(set) var bytes: FontBytes
    /// The whole font, for the variation store of GDEF.
    let all: FontBytes
    let lookups: Span<LayoutLookup>
    let subtables: Span<LayoutSubtable>
    let candidates: Span<UInt32>
    let dispatchIndex: Span<UInt32>
    let dispatchPages: Span<UInt32>
    let classIndex: Span<UInt32>
    let classPages: Span<UInt16>
    let ruleSets: Span<UInt32>
    let rulePrints: Span<RulePrints>
    let filters: Span<RuleFilter>
    let places: Span<RulePlace>
    let filterRows: Span<SIMD4<UInt64>>
    let setRefs: Span<GlyphBits>
    let setWords: Span<UInt64>
    let markSets: Span<GlyphBits>
    let glyphProps: Span<UInt16>
    /// Which lookups of the table being applied each glyph matters to.
    private(set) var bits: Span<LookupBits>
    private let gposBits: Span<LookupBits>
    private let gposBase: Int, gposCount: Int
    /// Region scalars of the font instance.
    let regions: Span<Float>
    /// First lookup of the table being applied.
    private(set) var base: Int
    private(set) var lookupCount: Int
    /// Where to search instead, for a face without an index.
    private(set) var source: RuleSource
    private(set) var gpos: Bool
    @inline(__always) var isIndexed: Bool { Access.isIndexed }
    let store: Int
    let hasGlyphClasses: Bool

    @_lifetime(borrow data, borrow program, borrow glyphProps, borrow regions) @inline(always)
    init(
        data: borrowing [UInt8], program: borrowing LayoutProgram, glyphProps: borrowing [UInt16], regions: borrowing [Float],
        store: Int = 0, hasGlyphClasses: Bool, gpos: Bool = false, end: Int, searching source: RuleSource? = nil
    ) {
        bytes = FontBytes(data.span.bytes, end: end)
        all = FontBytes(data.span.bytes)
        lookups = program.lookups.span
        subtables = program.subtables.span
        candidates = program.candidates.span
        dispatchIndex = program.dispatchIndex.span
        dispatchPages = program.dispatchPages.span
        classIndex = program.classIndex.span
        classPages = program.classPages.span
        ruleSets = program.ruleSets.span
        rulePrints = program.rulePrints.span
        filters = program.filters.span
        places = program.places.span
        filterRows = program.filterRows.span
        setRefs = program.setRefs.span
        setWords = program.setWords.span
        markSets = program.markSets.span
        self.glyphProps = glyphProps.span
        gposBits = program.gposBits.span
        gposBase = program.gposBase; gposCount = program.gposCount
        bits = gpos ? program.gposBits.span : program.gsubBits.span
        self.regions = regions.span
        base = gpos ? program.gposBase : 0
        lookupCount = source?.lookupCount ?? (gpos ? program.gposCount : program.gsubCount)
        self.source = source ?? RuleSource()
        self.store = store
        self.gpos = gpos
        self.hasGlyphClasses = hasGlyphClasses
    }

    /// One of a face's own tables.
    @_lifetime(borrow data, borrow program, borrow glyphProps, borrow regions) @inline(always)
    init(
        data: borrowing [UInt8], program: borrowing LayoutProgram, glyphProps: borrowing [UInt16], regions: borrowing [Float],
        _ face: ShapingFace, gpos: Bool
    ) {
        self.init(data: data, program: program, glyphProps: glyphProps, regions: regions, store: face.layoutVariations, hasGlyphClasses: face.hasGlyphClasses,
                  gpos: gpos, end: gpos ? face.gposEnd : face.gsubEnd, searching: Access.isIndexed ? nil : face.source(gpos: gpos))
    }

    /// Turns from GSUB to GPOS.
    @_lifetime(self: copy self) @inline(always)
    mutating func goOnToPositioning(_ face: ShapingFace) {
        gpos = true
        bytes = FontBytes(all.raw, end: face.gposEnd)
        bits = gposBits
        base = gposBase
        lookupCount = gposCount
        if !Access.isIndexed { source = face.source(gpos: true); lookupCount = source.lookupCount }
    }

    @inline(__always) func value(_ m: GlyphMap, _ glyph: UInt32) -> Int {
        let p = Int(glyph &>> 5) &- Int(m.firstPage)
        guard p >= 0, p < Int(m.pageCount) else { return isIndexed ? 0 : search(m, glyph) }
        return Int(classPages[Int(classIndex[Int(m.base) &+ p]) &+ Int(glyph & 31)])
    }
    /// Whether a glyph is in the set whose offset from `base` is at `at` in the font.
    @inline(never) func isListed(_ glyph: UInt32, _ at: Int, _ base: Int) -> Bool { bytes.covered(base &+ bytes.u16(at), Int(glyph)) != 0 }
    @inline(never) private func isInFontsMarkSet(_ i: Int, _ glyph: UInt32) -> Bool {
        let rel = source.markSets != 0 && i < all.u16(source.markSets &+ 2) ? all.u32(source.markSets &+ 4 &+ i &* 4) : 0
        return rel != 0 && all.covered(source.markSets &+ rel, Int(glyph)) != 0
    }
    @inline(never) private func search(_ m: GlyphMap, _ glyph: UInt32) -> Int {
        m.base == 0 ? 0 : m.firstPage == 1 ? bytes.covered(Int(m.base), Int(glyph)) : bytes.glyphClass(Int(m.base), Int(glyph))
    }
    @inline(__always) func candidate(_ m: GlyphMap, _ glyph: UInt32) -> UInt32 {
        let p = Int(glyph &>> 5) &- Int(m.firstPage)
        guard p >= 0, p < Int(m.pageCount) else { return 0 }
        return dispatchPages[Int(dispatchIndex[Int(m.base) &+ p]) &+ Int(glyph & 31)]
    }
    @inline(__always) func has(_ s: GlyphBits, _ glyph: UInt32) -> Bool {
        let w = Int(glyph &>> 6) &- Int(s.firstWord)
        guard w >= 0, w < Int(s.wordCount) else { return false }
        return setWords[Int(s.base) &+ w] &>> UInt64(glyph & 63) & 1 != 0
    }
    @inline(__always) func props(_ glyph: UInt32) -> UInt16 {
        Int(glyph) < glyphProps.count ? glyphProps[Int(glyph)] : isIndexed ? 0 : source.props(all, Int(glyph))
    }
    @inline(__always) func isInMarkSet(_ i: Int, _ glyph: UInt32) -> Bool {
        isIndexed ? i < markSets.count && has(markSets[i], glyph) : isInFontsMarkSet(i, glyph)
    }
    @inline(__always) func bits(_ glyph: UInt32) -> LookupBits {
        Int(glyph) < bits.count ? bits[Int(glyph)] : LookupBits()
    }

    /// Delta of a Device or VariationIndex table, in output units.
    func delta(_ device: Int, _ font: borrowing ShapingFont, vertical: Bool) -> Float {
        let format = bytes.u16(device &+ 4)
        if format == 0x8000 {
            let d = ItemVariations.delta(all, store: store, scalars: regions, outer: bytes.u16(device), inner: bytes.u16(device &+ 2))
            return vertical ? font.scaleY(d) : font.scaleX(d)
        }
        guard format >= 1, format <= 3 else { return 0 }
        let ppem = vertical ? font.yPPEM : font.xPPEM
        let first = bytes.u16(device), last = bytes.u16(device &+ 2)
        guard ppem != 0, ppem >= first, ppem <= last else { return 0 }
        let s = ppem &- first, f = format
        let word = bytes.u16(device &+ 6 &+ (s &>> (4 &- f)) &* 2)
        let bits = word &>> (16 &- (((s & (1 &<< (4 &- f) &- 1)) &+ 1) &<< f))
        let mask = 0xFFFF &>> (16 &- (1 &<< f))
        var pixels = bits & mask
        if pixels >= (mask &+ 1) &>> 1 { pixels &-= mask &+ 1 }
        return Float(Int(vertical ? font.yScale : font.xScale) &* pixels / ppem)
    }
}

/// What the glyphs of a sequence must be.
protocol GlyphMatcher {
    static var matchesAny: Bool { get }
    func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool
}
struct AnyGlyph: GlyphMatcher {
    static var matchesAny: Bool { true }
    @inline(__always) func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool { true }
}
/// Unlike `AnyGlyph`, this also stops at glyphs a lookup would step over unless asked for by number, such as joiners.
struct EveryGlyph: GlyphMatcher {
    static var matchesAny: Bool { false }
    @inline(__always) func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool { true }
}
struct GlyphList: GlyphMatcher {
    static var matchesAny: Bool { false }
    let offset: Int
    @inline(__always) func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        v.bytes.u16(offset &+ i &* 2) == Int(glyph)
    }
}
struct ClassList: GlyphMatcher {
    static var matchesAny: Bool { false }
    let offset: Int
    let map: GlyphMap
    @inline(__always) func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        v.bytes.u16(offset &+ i &* 2) == v.value(map, glyph)
    }
}
struct SetList: GlyphMatcher {
    static var matchesAny: Bool { false }
    /// Place in `setRefs`, or where the list is in the font if there is no index.
    let first: Int
    /// What offsets in that list count from.
    var base = 0
    @inline(__always) func matches(_ glyph: UInt32, at i: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        v.isIndexed ? v.has(v.setRefs[first &+ i], glyph) : v.isListed(glyph, first &+ i &* 2, base)
    }
}

/// Which glyphs a lookup sees when it looks for one that matches.
struct GlyphFilter: BitwiseCopyable, Sendable {
    /// Lookup flags and mark filtering set.
    var props: UInt32
    /// Feature bits the glyph needs one of.
    var mask: UInt32
    var skipsZWNJ: Bool
    var skipsZWJ: Bool
    var skipsHidden: Bool

    enum Answer { case no, yes, maybe }

    @inline(__always)
    static func passes(_ g: GlyphInfo, _ props: UInt32, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        let p = UInt32(g.glyphProps)
        if p & props & LookupFlag.ignoreAny != 0 { return false }
        if p & 8 == 0 || props & (LookupFlag.useMarkFilteringSet | LookupFlag.markAttachmentType) == 0 { return true }
        if props & LookupFlag.useMarkFilteringSet != 0 {
            return v.isInMarkSet(Int(props &>> 16), g.codepoint)
        }
        return props & LookupFlag.markAttachmentType == p & LookupFlag.markAttachmentType
    }

    /// `.maybe`: skipped unless the rule asks for this very glyph.
    @inline(__always)
    func skips(_ g: GlyphInfo, _ v: borrowing LayoutView<some RuleAccess>) -> Answer {
        if !Self.passes(g, props, v) { return .yes }
        if g.unicodeProps & GlyphInfo.UProps.ignorable == 0 { return .no }
        return g.isDefaultIgnorable && (skipsZWNJ || !g.isZWNJ) && (skipsZWJ || !g.isZWJ) && (skipsHidden || !g.isHidden) ? .maybe : .no
    }
}

/// State of the lookup being applied.
struct MatchState: BitwiseCopyable, Sendable {
    var gpos = false
    var mask: UInt32 = 0
    var featureStarts: UInt32 = 0
    var props: UInt32 = 0
    /// Props used for input glyphs; mark attachment narrows them.
    var inputProps: UInt32 = 0
    var autoZWNJ = true
    var autoZWJ = true
    var perSyllable = false
    var randomShift: UInt8 = 0xFF
    var nesting = 64
    var lastBase = -1
    var lastBaseUntil = 0

    @inline(__always) var input: GlyphFilter {
        GlyphFilter(props: inputProps, mask: mask, skipsZWNJ: gpos, skipsZWJ: autoZWJ, skipsHidden: gpos)
    }
    @inline(__always) var context: GlyphFilter {
        GlyphFilter(props: props, mask: ~0, skipsZWNJ: gpos || autoZWNJ, skipsZWJ: true, skipsHidden: gpos)
    }

    mutating func setProps(_ p: UInt32) { props = p; inputProps = p }
}
