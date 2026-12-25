// FontShaper/RuleFilter.swift
// Lookups where a glyph has many subtables to try, each with sets of glyphs for the places around it.
//
// Fonts that are made from classes can have thousands of such subtables, yet only a few different sets. So the question is turned around: for each place, a glyph
// has a row of bits that tells which subtables it suits. All rows together tell which subtables match, 256 at a time.

import FontCore

struct RuleFilter: BitwiseCopyable, Sendable {
    /// First of its `places`: the current glyph, then those before it, then those after it, nearest first.
    var first: UInt32
    var before: UInt8, after: UInt8
    /// How long each row is, in vectors.
    var blocks: UInt16

    /// Shorter lists are tried one by one.
    static var fewest: Int { 5 }
    /// How many glyphs are looked at in each direction.
    static var reach: Int { 4 }
}
struct RulePlace: BitwiseCopyable, Sendable {
    /// Row of each glyph. Row 0 is for those that are in no set, and for the ends of the text.
    var map: GlyphMap
    var rows: UInt32
}

/// The rows of one place while they are being made.
private struct RowBuilder {
    typealias Row = SIMD4<UInt64>
    let blocks: Int
    var rows: [Row] = []
    init(blocks: Int) { self.blocks = blocks }
    var count: Int { rows.count / blocks }

    mutating func add() { for _ in 0..<blocks { rows.append(Row()) } }
    mutating func set(_ row: Int, _ i: Int) { rows[row &* blocks &+ i &>> 8][i &>> 6 & 3] |= 1 &<< UInt64(i & 63) }
}

extension LayoutCompiler {
    /// Makes the filter of a lookup if one would help. Returns its number plus one, or 0.
    mutating func makeFilter(_ l: LayoutLookup, _ subtables: Range<Int>) -> UInt32 {
        guard subtables.count >= RuleFilter.fewest else { return 0 }
        // The current glyph: what the dispatch lists say, in the same order.
        let blocks = (subtables.count &+ 255) / 256
        var current = RowBuilder(blocks: blocks), numbers: [(glyph: Int, row: Int)] = [], longest = 0
        var known = OffsetCache()
        current.add()
        for p in 0..<Int(l.dispatch.pageCount) {
            let page = Int(program.dispatchIndex[Int(l.dispatch.base) &+ p])
            if page == 0 { continue }
            for k in 0..<32 {
                let entry = program.dispatchPages[page &+ k]
                if entry == 0 || entry &>> 31 != 0 { continue }
                guard spendExtra(4 &* blocks) else { return 0 }
                let row = current.count
                current.add()
                var i = Int(entry) &- 1, last = -1
                while true {
                    let e = program.candidates[i], s = Int(e &>> 16 & 0x7FFF)
                    // Broken tables can list a glyph twice. Then the place in the list can't be found from the bits.
                    if s <= last { return 0 }
                    last = s
                    current.set(row, s)
                    i &+= 1
                    if e &>> 31 != 0 { break }
                }
                longest = max(longest, i &- Int(entry) &+ 1)
                guard spendExtra((i &- Int(entry)) / 16) else { return 0 }
                // Glyphs with the same list share a row.
                var hash: UInt64 = 0
                for b in 0..<blocks { for x in 0..<4 { hash = (hash ^ current.rows[row &* blocks &+ b][x]) &* 0x9E37_79B9_7F4A_7C15; hash ^= hash &>> 29 } }
                let key = UInt32(truncatingIfNeeded: hash) | 1
                var number = row
                if let r = known.find(key) {
                    if (0..<blocks).allSatisfy({ current.rows[r &* blocks &+ $0] == current.rows[row &* blocks &+ $0] }) {
                        number = r
                        current.rows.removeLast(blocks)
                    }
                } else { known.insert(key, row) }
                numbers.append((glyph: (Int(l.dispatch.firstPage) &+ p) &* 32 &+ k, row: number))
            }
        }
        guard longest >= RuleFilter.fewest, current.count <= 65536 else { return 0 }

        var places = [RulePlace](), before = 0, after = 0, rows = current.rows
        for (g, r) in numbers { setClass(g, r) }
        let start = program.filterRows.count
        places.append(RulePlace(map: finishMap(), rows: UInt32(start)))
        for i in 0..<RuleFilter.reach {
            guard let r = place(subtables, blocks, { Self.sets($0).before }, i) else { break }
            places.append(RulePlace(map: r.map, rows: UInt32(start &+ rows.count))); rows.append(contentsOf: r.rows); before &+= 1
        }
        for i in 0..<RuleFilter.reach {
            guard let r = place(subtables, blocks, { Self.sets($0).after }, i) else { break }
            places.append(RulePlace(map: r.map, rows: UInt32(start &+ rows.count))); rows.append(contentsOf: r.rows); after &+= 1
        }
        if before &+ after == 0 { return 0 }
        program.filterRows.append(copying: rows)
        program.filters.append(RuleFilter(first: UInt32(program.places.count), before: UInt8(before), after: UInt8(after), blocks: UInt16(blocks)))
        program.places.append(copying: places)
        return UInt32(program.filters.count)
    }

    /// Where the sets of a subtable are in `setRefs`, nearest first.
    private static func sets(_ s: LayoutSubtable) -> (before: Range<Int>, after: Range<Int>) {
        let first = Int(s.sets), n0 = Int(s.n0), n1 = max(1, Int(s.n1)) &- 1, n2 = Int(s.n2)
        switch s.kind {
        case .context3: return (0..<0, first..<first &+ n1)
        case .chain3: return (first..<first &+ n0, first &+ n0..<first &+ n0 &+ n1 &+ n2)
        case .reverseChain: return (first..<first &+ n0, first &+ n0..<first &+ n0 &+ n2)
        default: return (0..<0, 0..<0)
        }
    }

    /// Rows for the glyph that is `distance` away, or nil if no subtable asks for it.
    private mutating func place(_ subtables: Range<Int>, _ blocks: Int, _ side: (LayoutSubtable) -> Range<Int>, _ distance: Int) -> (map: GlyphMap, rows: [SIMD4<UInt64>])? {
        // The different sets, and which subtables have them.
        var sets: [GlyphBits] = [], users = RowBuilder(blocks: blocks), rows = users, known = OffsetCache()
        rows.add()
        for (i, k) in subtables.enumerated() {
            let r = side(program.subtables[k])
            guard distance < r.count else { rows.set(0, i); continue }
            let s = program.setRefs[r.lowerBound &+ distance]
            if s.wordCount == 0 { continue }
            var n = sets.count
            if let old = known.find(s.base &+ 1) { n = old } else {
                guard spendExtra(4 &* blocks) else { return nil }
                known.insert(s.base &+ 1, n); sets.append(s); users.add()
            }
            users.set(n, i)
        }
        if sets.isEmpty { return nil }
        // Splits the glyphs into classes that are in the same sets. Class 0 is in none.
        if classOf.isEmpty { classOf = [UInt16](repeating: 0, count: 65536) }
        var seen: [Int] = [], splitBy = [-1], splitTo = [0], isFine = true
        for (n, s) in sets.enumerated() where isFine {
            for w in 0..<Int(s.wordCount) where isFine {
                var bits = program.setWords[Int(s.base) &+ w]
                isFine = spendExtra(1 &+ bits.nonzeroBitCount / 4)
                while bits != 0, isFine {
                    let g = (Int(s.firstWord) &+ w) &* 64 &+ bits.trailingZeroBitCount
                    bits &= bits &- 1
                    let c = Int(classOf[g])
                    if c == 0 { seen.append(g) }
                    if splitBy[c] != n {
                        guard rows.count < 65535, spendExtra(4 &* blocks) else { isFine = false; break }
                        splitBy[c] = n; splitTo[c] = rows.count
                        for b in 0..<blocks { rows.rows.append(rows.rows[c &* blocks &+ b] | users.rows[n &* blocks &+ b]) }
                        splitBy.append(-1); splitTo.append(0)
                    }
                    classOf[g] = UInt16(splitTo[c])
                }
            }
        }
        // Splitting leaves classes behind that have no glyphs any more.
        var final = [Int](repeating: 0, count: rows.count), kept = Array(rows.rows[0..<blocks])
        for g in seen {
            let c = Int(classOf[g])
            classOf[g] = 0
            if c == 0 || !isFine { continue }
            if final[c] == 0 {
                final[c] = kept.count / blocks
                kept.append(contentsOf: rows.rows[c &* blocks..<(c &+ 1) &* blocks])
            }
            setClass(g, final[c])
        }
        return isFine ? (finishMap(), kept) : nil
    }
}

extension ShapeBuffer {
    /// Tries the subtables that match, first to last. `list` is where the glyph's candidates start.
    @inline(never)
    mutating func applyFiltered(_ l: LayoutLookup, _ list: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let f = v.filters[Int(l.filter) &- 1], blocks = Int(f.blocks)
        var rows = InlineArray<9, Int>(repeating: 0), count = 1
        let own = v.places[Int(f.first)], ownRow = Int(own.rows) &+ v.value(own.map, info[idx].codepoint) &* blocks
        rows[0] = ownRow
        let syllable = iter.perSyllable ? info[idx].syllable : 0
        // As with `Surroundings`: past the end there is row 0, and past a glyph that may be stepped over nothing is known.
        var at = idx
        for i in 0..<Int(f.after) {
            let p = v.places[Int(f.first) &+ 1 &+ Int(f.before) &+ i]
            var row = 0
            if at >= 0 { at = next(at, EveryGlyph(), 0, context: true, syllable: syllable, v) }
            if at >= 0 {
                if iter.context.skips(info[at], v) != .no { break }
                row = v.value(p.map, info[at].codepoint)
            }
            rows[count] = Int(p.rows) &+ row &* blocks; count &+= 1
        }
        at = backtrackLen
        for i in 0..<Int(f.before) {
            let p = v.places[Int(f.first) &+ 1 &+ i]
            var row = 0
            if at >= 0 { at = previous(at, EveryGlyph(), 0, context: true, syllable: syllable, v) }
            if at >= 0 {
                let g = outInfo(at)
                if iter.context.skips(g, v) != .no { break }
                row = v.value(p.map, g.codepoint)
            }
            rows[count] = Int(p.rows) &+ row &* blocks; count &+= 1
        }
        for b in 0..<blocks {
            var all = v.filterRows[ownRow &+ b]
            for r in 1..<max(1, count) { all &= v.filterRows[rows[r] &+ b] }
            if all == .zero { continue }
            for w in 0..<4 {
                var bits = all[w]
                while bits != 0 {
                    let bit = UInt64(bits.trailingZeroBitCount)
                    bits &= bits &- 1
                    // The list has one entry for each bit of the glyph's own row.
                    var rank = (v.filterRows[ownRow &+ b][w] & (1 &<< bit &- 1)).nonzeroBitCount
                    for x in 0..<w { rank &+= v.filterRows[ownRow &+ b][x].nonzeroBitCount }
                    for y in 0..<b { let r = v.filterRows[ownRow &+ y]; rank &+= r[0].nonzeroBitCount &+ r[1].nonzeroBitCount &+ r[2].nonzeroBitCount &+ r[3].nonzeroBitCount }
                    let e = v.candidates[list &+ rank]
                    if apply(v.subtables[Int(l.firstSubtable) &+ Int(e &>> 16 & 0x7FFF)], Int(e & 0xFFFF), v, font) { return true }
                    if !successful { return false }
                }
            }
        }
        return false
    }
}
