// FontShaper/WouldSubstitute.swift
// Asks a font whether it has a form for a sequence, without touching a buffer.

import FontCore
import FontParser
import FontUnicode

extension LayoutView {
    /// Whether `lookup` would replace exactly `count` glyphs of `glyphs`. With `alone`, rules that need context don't count.
    func wouldSubstitute(_ lookup: Int, _ glyphs: InlineArray<3, UInt32>, count: Int, alone: Bool) -> Bool {
        guard lookup < lookupCount, count > 0 else { return false }
        let first = glyphs[0]
        if !isIndexed {
            let at = source.lookup(bytes, lookup)
            for i in 0..<bytes.u16(at &+ 4) {
                guard let s = SubtableHead.find(bytes, at, i, gpos: false), let head = SubtableHead(bytes, s.at, type: s.type, gpos: false) else { continue }
                let c = bytes.covered(head.coverage, Int(first))
                if c != 0, let p = head.parameter(bytes, Int(first), c &- 1, classOf: { value($0, UInt32($1)) }),
                   would(head.subtable, p, glyphs, count, alone) { return true }
            }
            return false
        }
        let l = lookups[base &+ lookup]
        let c = candidate(l.dispatch, first)
        if c == 0 { return false }
        let from = Int(l.firstSubtable)
        if c &>> 31 != 0 {
            return would(subtables[from &+ Int(c &>> 16 & 0x7FFF)], Int(c & 0xFFFF), glyphs, count, alone)
        }
        var i = Int(c) &- 1
        while i < candidates.count {
            let e = candidates[i]
            if would(subtables[from &+ Int(e &>> 16 & 0x7FFF)], Int(e & 0xFFFF), glyphs, count, alone) { return true }
            if e &>> 31 != 0 { return false }
            i &+= 1
        }
        return false
    }

    private func matches<M: GlyphMatcher>(_ g: InlineArray<3, UInt32>, _ count: Int, _ m: M) -> Bool {
        for i in 1..<count where !m.matches(g[i], at: i &- 1, self) { return false }
        return true
    }

    private func anyRule(_ set: Int, _ table: Int, _ g: InlineArray<3, UInt32>, _ count: Int, chained: Bool, alone: Bool, _ map: GlyphMap?) -> Bool {
        guard set != table else { return false }
        for i in 0..<bytes.u16(set) {
            var r = set &+ bytes.u16(set &+ 2 &+ i &* 2)
            if r == set { continue }
            var n = bytes.u16(r)
            if chained {
                if alone, n != 0 { continue }
                r &+= 2 &+ n &* 2
                n = bytes.u16(r)
                if alone, n > 0, bytes.u16(r &+ n &* 2) != 0 { continue }
                r &+= 2
            } else { r &+= 4 }
            guard n == count else { continue }
            if let map { if matches(g, count, ClassList(offset: r, map: map)) { return true } }
            else if matches(g, count, GlyphList(offset: r)) { return true }
        }
        return false
    }

    private func would(_ s: LayoutSubtable, _ param: Int, _ g: InlineArray<3, UInt32>, _ count: Int, _ alone: Bool) -> Bool {
        let o = Int(s.offset)
        switch s.kind {
        case .singleDelta, .singleList, .multiple, .alternate, .reverseChain: return count == 1
        case .ligature:
            let set = o &+ bytes.u16(o &+ 6 &+ param &* 2)
            for i in 0..<bytes.u16(set) {
                let lig = set &+ bytes.u16(set &+ 2 &+ i &* 2)
                if bytes.u16(lig &+ 2) == count, matches(g, count, GlyphList(offset: lig &+ 4)) { return true }
            }
            return false
        case .context1: return anyRule(o &+ bytes.u16(o &+ 6 &+ param &* 2), o, g, count, chained: false, alone: alone, nil)
        case .context2: return anyRule(o &+ bytes.u16(o &+ 8 &+ param &* 2), o, g, count, chained: false, alone: alone, s.b)
        case .context3: return Int(s.n1) == count && matches(g, count, SetList(first: isIndexed ? Int(s.sets) : s.setLists().input, base: Int(s.sets)))
        case .chain1: return anyRule(o &+ bytes.u16(o &+ 6 &+ param &* 2), o, g, count, chained: true, alone: alone, nil)
        case .chain2: return anyRule(o &+ bytes.u16(o &+ 12 &+ param &* 2), o, g, count, chained: true, alone: alone, s.b)
        case .chain3:
            if alone, s.n0 != 0 || s.n2 != 0 { return false }
            return Int(s.n1) == count && matches(g, count, SetList(first: isIndexed ? Int(s.sets) &+ Int(s.n0) : s.setLists().input, base: Int(s.sets)))
        default: return false
        }
    }
}
