// FontShaper/LayoutProgram.swift
// GSUB and GPOS, indexed once per face so that shaping never searches a coverage or class table.
//
// Rules, ligatures and value records are still read from the font itself. What is precomputed is the part that every
// glyph hits: which subtables of a lookup can start at this glyph (exactly, not by Bloom filter), what class a glyph
// has, and whether it is in a set.

import FontCore
import FontParser
import FontUnicode
import SIMDKit

/// Glyph → small integer, split in pages of 32 glyphs. Absent pages read as 0.
struct GlyphMap: BitwiseCopyable, Sendable {
    var base: UInt32 = 0
    var firstPage: UInt16 = 0
    var pageCount: UInt16 = 0

    init() {}
    init(base: UInt32, firstPage: UInt16, pageCount: UInt16) { self.base = base; self.firstPage = firstPage; self.pageCount = pageCount }
    /// Tables that are still to be searched have no pages. `base` is where they are, and `firstPage` tells which kind it is.
    init(classes rel: Int, of table: Int) { base = rel == 0 ? 0 : UInt32(truncatingIfNeeded: table &+ rel) }
    init(coverage at: Int) { base = UInt32(truncatingIfNeeded: at); firstPage = 1 }
}

/// A set of glyphs as a bitmap covering just the words it needs.
struct GlyphBits: BitwiseCopyable, Sendable {
    var base: UInt32 = 0
    var firstWord: UInt16 = 0
    var wordCount: UInt16 = 0
}

struct LayoutLookup: BitwiseCopyable, Sendable {
    /// Lookup flag, with the mark filtering set in the high half.
    var props: UInt32 = 0
    var firstSubtable: UInt32 = 0
    /// Glyph → candidate subtables. 0: none. Top bit set: the only one, inline. Otherwise: 1 + index of a list.
    var dispatch = GlyphMap()
    var isReverse = false
    var isEmpty = true
    /// Whether the lookup only acts where one of the glyphs it lists as `second` follows.
    var needsSecond = false
    /// Number of its `RuleFilter` plus one, or 0.
    var filter: UInt32 = 0
    /// Whether the lookup does nothing but kern pairs.
    var isPairs = false
}

/// The lookups a glyph matters to, by index modulo 64.
struct LookupBits: BitwiseCopyable, Sendable {
    /// Lookups that can start at the glyph.
    var first: UInt64 = 0
    /// Lookups that can match with the glyph in second place.
    var second: UInt64 = 0

    @inline(__always) static func |= (a: inout LookupBits, b: LookupBits) { a.first |= b.first; a.second |= b.second }
}

struct LayoutSubtable: BitwiseCopyable, Sendable {
    enum Kind: UInt8 {
        case singleDelta, singleList, multiple, alternate, ligature, reverseChain
        case context1, context2, context3, chain1, chain2, chain3
        case adjust1, adjust2, pair1, pair2, cursive, markBase, markLigature, markMark
    }
    var kind: Kind
    var offset: UInt32
    /// First entry in `setRefs` for the coverage-based contexts, in `ruleSets` for the others.
    var sets: UInt32 = 0
    var n0: UInt16 = 0
    var n1: UInt16 = 0
    var n2: UInt16 = 0
    var n3: UInt16 = 0
    var a = GlyphMap()
    var b = GlyphMap()
    var c = GlyphMap()
}

/// What 16 rules in a row need around the current glyph, one byte each for the glyph before it and the next three.
///
/// Fonts for Nastaliq have thousands of rules that start with the same glyph. Nearly all of them can be ruled out like this, 16 at a time, without reading them.
/// Different glyphs can have the same print, so rules that pass still have to be checked.
struct RulePrints: BitwiseCopyable, Sendable {
    var before = SIMD16<UInt8>(), first = SIMD16<UInt8>(), second = SIMD16<UInt8>(), third = SIMD16<UInt8>()

    /// Sets with fewer rules have no prints.
    static var fewest: Int { 5 }
    /// 0 stands for "anything". Input and context can have different classes, so they must not be mixed up.
    @inline(__always) static func input(_ v: Int) -> UInt8 { UInt8(truncatingIfNeeded: v) | 0x80 }
    @inline(__always) static func context(_ v: Int) -> UInt8 { UInt8(truncatingIfNeeded: UInt32(truncatingIfNeeded: v) % 127 &+ 1) }
}

/// The prints of the glyphs that are there: before the current one, and the next three.
struct Surroundings {
    var input = SIMD4<UInt8>(), context = SIMD4<UInt8>()
    /// All bits are set where a rule can match either way.
    var open = SIMD4<UInt8>()

    @inline(__always)
    private func fits(_ p: SIMD16<UInt8>, _ i: Int) -> ByteMask {
        (p .== input[i]) .| (p .== context[i]) .| (p .== 0) .| (SIMD16(repeating: open[i]) .== 255)
    }
    /// One bit for each rule that may match.
    @inline(__always)
    func candidates(_ p: RulePrints) -> Int {
        Int((fits(p.before, 0) .& fits(p.first, 1) .& fits(p.second, 2) .& fits(p.third, 3)).bits)
    }
}

extension UniqueArray {
    @inline(__always) mutating func append(repeating value: Element, count: Int) { append(addingCount: count) { $0.append(repeating: value, count: count) } }
}

struct LayoutProgram: ~Copyable, Sendable {
    var lookups = UniqueArray<LayoutLookup>()
    /// Where GPOS lookups start in `lookups`.
    var gposBase = 0
    var subtables = UniqueArray<LayoutSubtable>()
    /// Last-in-list flag (1 bit), subtable (15), coverage index or class (16).
    var candidates = UniqueArray<UInt32>()
    var dispatchIndex = UniqueArray<UInt32>()
    var dispatchPages = UniqueArray<UInt32>()
    var classIndex = UniqueArray<UInt32>()
    var classPages = UniqueArray<UInt16>()
    /// Where the prints of each rule set start, plus one. 0: it has none.
    var ruleSets = UniqueArray<UInt32>()
    var rulePrints = UniqueArray<RulePrints>()
    var filters = UniqueArray<RuleFilter>()
    var places = UniqueArray<RulePlace>()
    var filterRows = UniqueArray<SIMD4<UInt64>>()
    var setRefs = UniqueArray<GlyphBits>()
    var setWords = UniqueArray<UInt64>()
    /// Per glyph.
    var gsubBits = UniqueArray<LookupBits>()
    var gposBits = UniqueArray<LookupBits>()
    var markSets = UniqueArray<GlyphBits>()

    var gsubCount: Int { gposBase }
    var gposCount: Int { lookups.count &- gposBase }
}

/// Offset → already compiled map, open addressing.
struct OffsetCache {
    var keys: [UInt32]
    var values: [UInt32]
    var used = 0
    init() { keys = Array(repeating: 0, count: 256); values = Array(repeating: 0, count: 256) }

    @inline(__always) func slot(_ key: UInt32) -> Int {
        var i = Int(key &* 0x9E37_79B1 &>> 7) & (keys.count &- 1)
        while keys[i] != 0 && keys[i] != key { i = (i &+ 1) & (keys.count &- 1) }
        return i
    }
    func find(_ key: UInt32) -> Int? { let s = slot(key); return keys[s] == key ? Int(values[s]) : nil }
    mutating func insert(_ key: UInt32, _ value: Int) {
        if used &* 2 >= keys.count {
            let old = keys, oldValues = values
            keys = Array(repeating: 0, count: old.count &* 2)
            values = Array(repeating: 0, count: old.count &* 2)
            for i in 0..<old.count where old[i] != 0 { let s = slot(old[i]); keys[s] = old[i]; values[s] = oldValues[i] }
        }
        let s = slot(key)
        if keys[s] == 0 { used &+= 1 }
        keys[s] = key
        values[s] = UInt32(truncatingIfNeeded: value)
    }
}

/// A set of class numbers. Few fonts have more than 256 classes.
private struct GlyphClassSet {
    private var words = InlineArray<4, UInt64>(repeating: 0)
    private var others: [Int] = []
    private(set) var isEmpty = true
    func has(_ c: Int) -> Bool { c < 256 ? words[c &>> 6] &>> UInt64(c & 63) & 1 != 0 : others.contains(c) }
    mutating func insert(_ c: Int) {
        isEmpty = false
        if c < 256 { words[c &>> 6] |= 1 &<< UInt64(c & 63) } else if !others.contains(c) { others.append(c) }
    }
}

struct LayoutCompiler: ~Copyable {
    var program = LayoutProgram()
    private var mapCache = OffsetCache()
    private var maps: [GlyphMap] = []
    private var bitsCache = OffsetCache()

    // Scratch for the map being built.
    private var pageOf = UniqueArray<UInt32>()
    private var minPage = 2048
    private var maxPage = -1
    // Scratch for dispatch: per glyph, a list of candidates.
    private var head = UniqueArray<UInt32>()
    private var nodes = UniqueArray<(next: UInt32, value: UInt32)>()
    private var touched = UniqueArray<UInt16>()
    // The lookup being compiled.
    private var lookupBit: UInt64 = 0
    private var isGPOS = false
    private var needsSecond = false
    /// Pieces of a table can be used any number of times, so that a small broken font could keep us busy for hours and fill
    /// the memory. What doesn't fit into this is left out. Noto Nastaliq Urdu needs 8 steps per byte, all other fonts
    /// seen at most 1.3.
    private var budget: Int
    /// The same for what only saves time.
    private var extraBudget: Int
    /// Scratch for `makeFilter`.
    var classOf: [UInt16] = []

    /// Takes `n` steps, if there are as many left.
    @inline(__always)
    mutating func spend(_ n: Int) -> Bool { budget &-= n; return budget >= 0 }

    @inline(__always)
    mutating func spendExtra(_ n: Int) -> Bool { extraBudget &-= n; return extraBudget >= 0 }

    init(glyphCount: Int, fileSize: Int) {
        budget = 2_000_000 &+ 16 &* fileSize
        extraBudget = 500_000 &+ 4 &* fileSize
        program.classPages.append(repeating: 0, count: 32)
        program.dispatchPages.append(repeating: 0, count: 32)
        program.gsubBits.append(repeating: LookupBits(), count: glyphCount)
        program.gposBits.append(repeating: LookupBits(), count: glyphCount)
        pageOf.append(repeating: 0, count: 2048)
        head.append(repeating: 0, count: 65536)
    }
    consuming func finish() -> LayoutProgram { program }

    /// Substitutions may pass through glyph numbers the font doesn't have, so the lists can outgrow the glyph count.
    @inline(__always)
    static func mark(_ list: inout [LookupBits], _ g: Int, _ bits: LookupBits) {
        if g >= list.count { list.append(contentsOf: repeatElement(LookupBits(), count: g &+ 1 &- list.count)) }
        list[g] |= bits
    }
    @inline(__always)
    private static func mark(_ list: inout UniqueArray<LookupBits>, _ g: Int, _ bits: LookupBits) {
        if g >= list.count { list.append(repeating: LookupBits(), count: g &+ 1 &- list.count) }
        list[g] |= bits
    }

    /// Notes that the lookup being compiled can match with `g` in second place.
    @inline(__always)
    private mutating func addSecond(_ g: Int) {
        let bits = LookupBits(second: lookupBit)
        if isGPOS { Self.mark(&program.gposBits, g, bits) } else { Self.mark(&program.gsubBits, g, bits) }
    }
    private mutating func addSeconds(_ s: GlyphBits) {
        for w in 0..<Int(s.wordCount) {
            var bits = program.setWords[Int(s.base) &+ w]
            while bits != 0 {
                addSecond((Int(s.firstWord) &+ w) &* 64 &+ bits.trailingZeroBitCount)
                bits &= bits &- 1
            }
        }
    }
    /// Adds the glyphs whose class in the table at `at` is in `classes`. Class 0 is everything else, so it ends the filtering.
    private mutating func addSeconds(_ b: borrowing FontBytes, classes: GlyphClassSet, in at: Int) {
        if classes.has(0) { needsSecond = false; return }
        if !classes.isEmpty { Self.forEachClass(b, at) { g, c in if classes.has(c) { addSecond(g) } } }
    }

    // MARK: Coverage and class tables

    /// Calls `body(glyph, coverageIndex)`.
    @inline(__always)
    private static func forEachCovered(_ b: borrowing FontBytes, _ at: Int, _ body: (Int, Int) -> Void) {
        let n = b.u16(at &+ 2)
        switch b.u16(at) {
        case 1:
            for i in 0..<n where at &+ 4 &+ i &* 2 &+ 2 <= b.count { body(b.u16(at &+ 4 &+ i &* 2), i) }
        case 2:
            // Ranges that overlap can't have more glyphs than there are, all together.
            var left = 65536
            for i in 0..<n where left > 0 {
                let r = at &+ 4 &+ i &* 6
                guard r &+ 6 <= b.count else { break }
                let first = b.u16(r), last = b.u16(r &+ 2), start = b.u16(r &+ 4)
                left &-= max(0, last &- first &+ 1)
                if first <= last { for g in first...last { body(g, (start &+ g &- first) & 0xFFFF) } }
            }
        default: break
        }
    }

    @inline(__always)
    static func forEachClass(_ b: borrowing FontBytes, _ at: Int, _ body: (Int, Int) -> Void) {
        switch b.u16(at) {
        case 1:
            let first = b.u16(at &+ 2), n = b.u16(at &+ 4)
            for i in 0..<n where first &+ i < 65536 {
                let c = b.u16(at &+ 6 &+ i &* 2)
                if c != 0 { body(first &+ i, c) }
            }
        case 2:
            let n = b.u16(at &+ 2)
            var left = 65536
            for i in 0..<n where left > 0 {
                let r = at &+ 4 &+ i &* 6
                guard r &+ 6 <= b.count else { break }
                let first = b.u16(r), last = b.u16(r &+ 2), c = b.u16(r &+ 4)
                left &-= max(0, last &- first &+ 1)
                if c != 0, first <= last { for g in first...last { body(g, c) } }
            }
        default: break
        }
    }

    mutating func setClass(_ g: Int, _ v: Int) {
        let p = g &>> 5
        if pageOf[p] == 0 {
            pageOf[p] = UInt32(program.classPages.count)
            _ = spend(32)
            program.classPages.append(repeating: 0, count: 32)
            minPage = min(minPage, p); maxPage = max(maxPage, p)
        }
        program.classPages[Int(pageOf[p]) &+ (g & 31)] = UInt16(truncatingIfNeeded: v)
    }

    mutating func finishMap() -> GlyphMap {
        guard maxPage >= minPage else { return GlyphMap() }
        let m = GlyphMap(base: UInt32(program.classIndex.count), firstPage: UInt16(minPage), pageCount: UInt16(maxPage &- minPage &+ 1))
        _ = spend(maxPage &- minPage)
        for p in minPage...maxPage { program.classIndex.append(pageOf[p]); pageOf[p] = 0 }
        minPage = 2048; maxPage = -1
        return m
    }

    /// Class of every glyph.
    mutating func classMap(_ b: borrowing FontBytes, _ at: Int) -> GlyphMap {
        cachedMap(b, at) { me, b in Self.forEachClass(b, at) { me.setClass($0, $1) } }
    }

    /// Coverage index of every glyph, plus one.
    mutating func coverageMap(_ b: borrowing FontBytes, _ at: Int) -> GlyphMap {
        cachedMap(b, at) { me, b in Self.forEachCovered(b, at) { me.setClass($0, $1 &+ 1) } }
    }
    private mutating func cachedMap(_ b: borrowing FontBytes, _ at: Int, _ fill: (inout Self, borrowing FontBytes) -> Void) -> GlyphMap {
        if at == 0 || at >= b.count || !spend(64) { return GlyphMap() }
        if let i = mapCache.find(UInt32(at)) { return maps[i] }
        fill(&self, b)
        let m = finishMap()
        mapCache.insert(UInt32(at), maps.count)
        maps.append(m)
        return m
    }

    /// Index in `setRefs` of the glyph set at `at`.
    mutating func bits(_ b: borrowing FontBytes, _ at: Int) -> GlyphBits {
        if at == 0 || at >= b.count { return GlyphBits() }
        if let i = bitsCache.find(UInt32(at)) {
            let w = program.setWords[i]
            return GlyphBits(base: UInt32(i &+ 1), firstWord: UInt16(truncatingIfNeeded: w), wordCount: UInt16(truncatingIfNeeded: w &>> 16))
        }
        guard spend(1024) else { return GlyphBits() }
        var lo = 65536, hi = -1
        Self.forEachCovered(b, at) { g, _ in lo = min(lo, g); hi = max(hi, g) }
        let header = program.setWords.count
        let first = hi < 0 ? 0 : lo &>> 6, n = hi < 0 ? 0 : hi &>> 6 &- first &+ 1
        program.setWords.append(UInt64(first) | UInt64(n) &<< 16)
        program.setWords.append(repeating: 0, count: n)
        Self.forEachCovered(b, at) { g, _ in
            program.setWords[header &+ 1 &+ g &>> 6 &- first] |= 1 &<< UInt64(g & 63)
        }
        bitsCache.insert(UInt32(at), header)
        return GlyphBits(base: UInt32(header &+ 1), firstWord: UInt16(first), wordCount: UInt16(n))
    }

    mutating func addMarkSet(_ b: borrowing FontBytes, at rel: Int, of base: Int) {
        let s = rel == 0 ? GlyphBits() : bits(b, base &+ rel)
        program.markSets.append(s)
    }

    // MARK: Dispatch

    private mutating func addCandidate(_ g: Int, subtable: Int, param: Int) {
        guard spend(1) else { return }
        let value = UInt32(subtable & 0x7FFF) &<< 16 | UInt32(param & 0xFFFF)
        nodes.append((next: head[g], value: value))
        if head[g] == 0 { touched.append(UInt16(g)) }
        head[g] = UInt32(nodes.count)
    }

    /// Subtables were visited last to first, so each glyph's list is already in order.
    private mutating func finishDispatch() -> GlyphMap {
        if touched.isEmpty { return GlyphMap() }
        for t in 0..<touched.count {
            let g = Int(touched[t]), p = g &>> 5
            if pageOf[p] == 0 {
                pageOf[p] = UInt32(program.dispatchPages.count)
                _ = spend(32)
                program.dispatchPages.append(repeating: 0, count: 32)
                minPage = min(minPage, p); maxPage = max(maxPage, p)
            }
            var node = nodes[Int(head[g]) &- 1]
            head[g] = 0
            let entry: UInt32
            if node.next == 0 {
                entry = 1 &<< 31 | node.value
            } else {
                entry = UInt32(program.candidates.count &+ 1)
                while node.next != 0 { program.candidates.append(node.value); node = nodes[Int(node.next) &- 1] }
                program.candidates.append(node.value | 1 &<< 31)
            }
            program.dispatchPages[Int(pageOf[p]) &+ (g & 31)] = entry
            let bits = LookupBits(first: lookupBit)
            if isGPOS { Self.mark(&program.gposBits, g, bits) } else { Self.mark(&program.gsubBits, g, bits) }
        }
        let m = GlyphMap(base: UInt32(program.dispatchIndex.count), firstPage: UInt16(minPage), pageCount: UInt16(maxPage &- minPage &+ 1))
        _ = spend(maxPage &- minPage)
        for p in minPage...maxPage { program.dispatchIndex.append(pageOf[p]); pageOf[p] = 0 }
        minPage = 2048; maxPage = -1
        touched.removeAll()
        nodes.removeAll()
        return m
    }

    // MARK: Tables

    mutating func compileTable(_ b: borrowing FontBytes, at table: Int, gpos: Bool) {
        if gpos { program.gposBase = program.lookups.count }
        guard table != 0 else { return }
        let listOffset = b.u16(table &+ 8)
        guard listOffset != 0 else { return }
        let list = table &+ listOffset
        for i in 0..<b.u16(list) {
            let rel = b.u16(list &+ 2 &+ i &* 2)
            program.lookups.append(rel == 0 || budget < 0 ? LayoutLookup() : compileLookup(b, at: list &+ rel, index: i, gpos: gpos))
        }
    }

    private mutating func compileLookup(_ b: borrowing FontBytes, at lookup: Int, index: Int, gpos: Bool) -> LayoutLookup {
        let flag = b.u16(lookup &+ 2), n = b.u16(lookup &+ 4)
        var result = LayoutLookup()
        result.props = UInt32(flag)
        if flag & 0x10 != 0 { result.props |= UInt32(b.u16(lookup &+ 6 &+ n &* 2)) &<< 16 }
        result.firstSubtable = UInt32(program.subtables.count)
        lookupBit = 1 &<< UInt64(index & 63); isGPOS = gpos; needsSecond = true

        var compiled: [LayoutSubtable] = []
        compiled.reserveCapacity(n)
        var i = n
        while i > 0 {
            i &-= 1
            // Broken ones keep their place, since the numbers of the others count them.
            guard spend(64), let t = SubtableHead.find(b, lookup, i, gpos: gpos) else { compiled.append(LayoutSubtable(kind: .context3, offset: 0)); continue }
            if !gpos && t.type == 8 { result.isReverse = true }
            compiled.append(SubtableHead(b, t.at, type: t.type, gpos: gpos).map { compile($0, i, b, at: t.at) } ?? LayoutSubtable(kind: .context3, offset: 0))
        }
        result.isPairs = gpos && !compiled.isEmpty
        for s in compiled.reversed() {
            program.subtables.append(s)
            if s.kind != .pair1, s.kind != .pair2 { result.isPairs = false }
        }
        result.dispatch = finishDispatch()
        result.needsSecond = needsSecond
        result.filter = makeFilter(result, Int(result.firstSubtable)..<program.subtables.count)
        result.isEmpty = result.dispatch.pageCount == 0
        return result
    }

    /// The same table, with the kind of map that takes no searching.
    private mutating func spreadOut(_ m: GlyphMap, _ b: borrowing FontBytes) -> GlyphMap {
        m.firstPage == 1 ? coverageMap(b, Int(m.base)) : classMap(b, Int(m.base))
    }

    /// Notes which glyphs subtable `i` of a lookup can start at, and which can be second.
    private mutating func compile(_ h: SubtableHead, _ i: Int, _ b: borrowing FontBytes, at: Int) -> LayoutSubtable {
        var head = h
        head.subtable.a = spreadOut(h.subtable.a, b); head.subtable.b = spreadOut(h.subtable.b, b); head.subtable.c = spreadOut(h.subtable.c, b)
        Self.forEachCovered(b, h.coverage) { g, c in
            if let p = head.parameter(b, g, c, classOf: { program.lookup($0, $1) }) { addCandidate(g, subtable: i, param: p) }
        }
        var s = head.subtable
        switch s.kind {
        case .ligature:
            // Once a lookup needs no second glyph, it doesn't matter which others there are.
            for k in 0..<h.limit where needsSecond {
                let set = at &+ b.u16(at &+ 6 &+ k &* 2)
                if !spend(b.u16(set)) { needsSecond = false }
                for j in 0..<b.u16(set) where needsSecond {
                    let ligature = set &+ b.u16(set &+ 2 &+ j &* 2)
                    if b.u16(ligature &+ 2) > 1 { addSecond(b.u16(ligature &+ 4)) } else { needsSecond = false }
                }
            }
        case .reverseChain:
            needsSecond = false
            let lists = s.setLists()
            s.sets = appendSets(b, at, first: lists.before, count: Int(s.n0))
            _ = appendSets(b, at, first: lists.after, count: Int(s.n2))
        case .context1, .chain1:
            for k in 0..<h.limit { addSeconds(b, rules: at &+ b.u16(at &+ 6 &+ k &* 2), chained: s.kind == .chain1) }
            s.sets = prints(b, at, sets: at &+ 6, count: h.limit, chained: s.kind == .chain1)
        case .context2, .chain2:
            let chained = s.kind == .chain2, sets = at &+ (chained ? 12 : 8)
            var classes = GlyphClassSet(), ahead = GlyphClassSet()
            for k in 0..<h.limit where b.u16(sets &+ k &* 2) != 0 {
                forEachSecond(b, rules: at &+ b.u16(sets &+ k &* 2), chained: chained) { _, c, isAfter in if isAfter { ahead.insert(c) } else { classes.insert(c) } }
            }
            if needsSecond { addSeconds(b, classes: classes, in: Int(h.subtable.b.base)) }
            if needsSecond, chained { addSeconds(b, classes: ahead, in: Int(h.subtable.c.base)) }
            s.sets = prints(b, at, sets: sets, count: h.limit, chained: chained)
        case .context3, .chain3:
            let lists = s.setLists(), nBack = Int(s.n0), nIn = Int(s.n1), nLook = Int(s.n2)
            s.sets = appendSets(b, at, first: lists.before, count: nBack)
            _ = appendSets(b, at, first: lists.input, count: nIn &- 1)
            _ = appendSets(b, at, first: lists.after, count: nLook)
            // The next glyph is in the next input set, or in the first one after the input.
            if nIn > 1 || nLook > 0 { addSeconds(program.setRefs[Int(s.sets) &+ nBack]) } else { needsSecond = false }
        case .pair1:
            let stride = 2 &+ (Int(s.n0 & 0xFF).nonzeroBitCount &+ Int(s.n1 & 0xFF).nonzeroBitCount) &* 2
            for k in 0..<Int(s.n2) where needsSecond {
                let set = at &+ b.u16(at &+ 10 &+ k &* 2)
                if !spend(b.u16(set)) { needsSecond = false }
                for j in 0..<b.u16(set) { addSecond(b.u16(set &+ 2 &+ j &* stride)) }
            }
        case .pair2:
            // Glyphs of class 0 usually have no values. Then a pair with one is a pair without effect.
            let size = (Int(s.n0 & 0xFF).nonzeroBitCount &+ Int(s.n1 & 0xFF).nonzeroBitCount) &* 2
            if s.n1 != 0 || size == 0 { needsSecond = false }
            for r in 0..<Int(s.n2) where needsSecond {
                if !spend(size) { needsSecond = false }
                for k in 0..<size / 2 where b.u16(at &+ 16 &+ r &* Int(s.n3) &* size &+ k &* 2) != 0 { needsSecond = false }
            }
            if needsSecond, h.subtable.b.base != 0 { Self.forEachClass(b, Int(h.subtable.b.base)) { g, _ in addSecond(g) } }
        default: needsSecond = false
        }
        return s
    }

    private mutating func appendSets(_ b: borrowing FontBytes, _ base: Int, first: Int, count: Int) -> UInt32 {
        let start = UInt32(program.setRefs.count)
        // Reading past the end is no way out: the sets have to be there.
        if !spend(count) { for _ in 0..<count { program.setRefs.append(GlyphBits()) }; return start }
        for k in 0..<count {
            let rel = b.u16(first &+ k &* 2)
            program.setRefs.append(rel == 0 ? GlyphBits() : bits(b, base &+ rel))
        }
        return start
    }

    /// Takes the prints of all large rule sets of a subtable. Returns where they are in `ruleSets`.
    private mutating func prints(_ b: borrowing FontBytes, _ base: Int, sets: Int, count: Int, chained: Bool) -> UInt32 {
        let start = UInt32(program.ruleSets.count)
        let isWorthIt = spendExtra(count)
        for k in 0..<count {
            let rel = b.u16(sets &+ k &* 2), set = base &+ rel, n = rel == 0 ? 0 : b.u16(set)
            guard isWorthIt, n >= RulePrints.fewest, spendExtra(n) else { program.ruleSets.append(0); continue }
            program.ruleSets.append(UInt32(program.rulePrints.count &+ 1))
            var p = RulePrints()
            for i in 0..<n {
                let rule = set &+ b.u16(set &+ 2 &+ i &* 2), lane = i & 15
                let nBack = chained ? b.u16(rule) : 0, inAt = chained ? rule &+ 2 &+ nBack &* 2 : rule
                let nIn = max(1, b.u16(inAt)) &- 1, list = chained ? inAt &+ 2 : inAt &+ 4
                let look = list &+ nIn &* 2, nLook = chained ? b.u16(look) : 0
                func next(_ j: Int) -> UInt8 {
                    if j < nIn { return RulePrints.input(b.u16(list &+ j &* 2)) }
                    return j &- nIn < nLook ? RulePrints.context(b.u16(look &+ 2 &+ (j &- nIn) &* 2)) : 0
                }
                p.before[lane] = nBack > 0 ? RulePrints.context(b.u16(rule &+ 2)) : 0
                p.first[lane] = next(0); p.second[lane] = next(1); p.third[lane] = next(2)
                if lane == 15 || i == n &- 1 { program.rulePrints.append(p); p = RulePrints() }
            }
        }
        return start
    }

    /// Tells `body` the second glyph of each rule, or its class, and whether it comes after the input.
    @inline(__always)
    private mutating func forEachSecond(_ b: borrowing FontBytes, rules set: Int, chained: Bool, _ body: (inout Self, Int, Bool) -> Void) {
        guard needsSecond, spend(b.u16(set)) else { needsSecond = false; return }
        for i in 0..<b.u16(set) {
            var r = set &+ b.u16(set &+ 2 &+ i &* 2)
            if chained { r &+= 2 &+ b.u16(r) &* 2 }
            if b.u16(r) > 1 { body(&self, b.u16(chained ? r &+ 2 : r &+ 4), false) }
            else if chained, b.u16(r &+ 2) > 0 { body(&self, b.u16(r &+ 4), true) } else { needsSecond = false; return }
        }
    }
    private mutating func addSeconds(_ b: borrowing FontBytes, rules set: Int, chained: Bool) {
        forEachSecond(b, rules: set, chained: chained) { me, g, _ in me.addSecond(g) }
    }
}

extension LayoutProgram {
    /// Slow path used only while compiling.
    func lookup(_ m: GlyphMap, _ g: Int) -> Int {
        let p = g &>> 5 &- Int(m.firstPage)
        guard p >= 0, p < Int(m.pageCount) else { return 0 }
        return Int(classPages[Int(classIndex[Int(m.base) &+ p]) &+ (g & 31)])
    }
}
