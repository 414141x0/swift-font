// FontSubsetter/LayoutWriter.swift
// Writes GSUB and GPOS lookups anew for the glyphs that are left.

import FontCore
import FontParser

struct LayoutWriter: ~Copyable {
    typealias ID = TableGraph.ID
    let glyphs: GlyphMap
    let isGPOS: Bool
    let keepsHints: Bool
    var graph = TableGraph()
    /// Deltas, which GDEF holds for both tables.
    var variations: VariationRows
    /// The piece that refers to each row of deltas of the source, or -1.
    private var rowPieces: [Int32] = []
    /// What each coverage table and class table has become.
    private var covers = PlaceMap(), classTables: [Int: Classes] = [:]
    /// Where lookups end up, or -1.
    var lookupNumbers: [Int] = []
    /// While that isn't known, contextual lookups are only looked at to see whether anything is left of them.
    var isTrial = true
    /// What finding the glyphs has found out about the source's coverage tables.
    private let sets: GlyphSets?, keptBits: Bits

    init(glyphs: GlyphMap, sets: GlyphSets? = nil, isGPOS: Bool, keepsHints: Bool, variations: VariationRows) {
        self.sets = sets
        var bits = Bits(sets == nil ? 0 : sets!.width &* 64)
        if sets != nil { for g in glyphs.kept { bits.insert(Int(g)) } }
        keptBits = bits
        self.glyphs = glyphs; self.isGPOS = isGPOS; self.keepsHints = keepsHints; self.variations = variations
        rowPieces = [Int32](repeating: -1, count: variations.rowCount)
    }

    private func new(_ g: Int) -> Int? { glyphs[old: g] }

    /// Glyphs that a coverage table lists and that stay, in order of their new numbers.
    private func covered(_ b: borrowing FontBytes, _ at: Int) -> [(glyph: Int, old: Int, index: Int)] {
        var out: [(glyph: Int, old: Int, index: Int)] = [], isSorted = true, last = -1
        if let sets, let set = sets.known(at) {
            // Kept glyphs are in the same order before and after.
            let few = sets.count(set, and: keptBits)
            if few == 0 { return out }
            out.reserveCapacity(few)
            if isQuickerToSearch(b, at, isCoverage: true, few) {
                sets.forEach(set, and: keptBits) { g in if let i = b.coverage(at, g) { out.append((Int(glyphs.new[g]), g, i)) } }
                return out
            }
        }
        if isQuickerToSearch(b, at, isCoverage: true, glyphs.kept.count) {
            // Both are sorted, so each search can start where the last one ended.
            let isList = b.u16(at) == 1, n = b.fit(b.u16(at &+ 2), at &+ 4, isList ? 2 : 6), kept = glyphs.kept.span, new = glyphs.new.span
            var lo = 0
            for k in kept.indices {
                let g = Int(kept[k])
                var step = 1, hi = lo
                func end(_ i: Int) -> Int { isList ? b.u16(at &+ 4 &+ i &* 2) : b.u16(at &+ 6 &+ i &* 6) }
                while hi < n, end(hi) < g { lo = hi &+ 1; hi &+= step; step &*= 2 }
                hi = min(hi, n)
                while lo < hi { let mid = (lo &+ hi) / 2; if end(mid) < g { lo = mid &+ 1 } else { hi = mid } }
                if lo >= n { break }
                if isList { if end(lo) == g { out.append((Int(new[g]), g, lo)) } }
                else { let r = at &+ 4 &+ lo &* 6, first = b.u16(r); if first <= g { out.append((Int(new[g]), g, b.u16(r &+ 4) &+ g &- first)) } }
            }
            return out
        }
        let n = b.u16(at &+ 2), new = glyphs.new.span
        func add(_ g: Int, _ i: Int) {
            guard g < new.count, new[g] >= 0 else { return }
            if Int(new[g]) <= last { isSorted = false }
            last = Int(new[g])
            out.append((last, g, i))
        }
        switch b.u16(at) {
        case 1: for i in 0..<n { add(b.u16(at &+ 4 &+ i &* 2), i) }
        case 2:
            var next = 0
            for i in 0..<n {
                let r = at &+ 4 &+ i &* 6, first = b.u16(r), end = b.u16(r &+ 2), start = b.u16(r &+ 4)
                if first >= next, first <= end { next = end &+ 1; for g in first...end { add(g, start &+ g &- first) } }
            }
        default: break
        }
        return isSorted ? out : out.sorted { $0.glyph < $1.glyph }
    }

    /// Writes one subtable, or returns `nil` if it would do nothing.
    mutating func subtable(_ b: borrowing FontBytes, _ s: Int, _ l: LayoutLookup, _ kind: (isContext: Bool, isChained: Bool)) -> ID? {
        if kind.isContext { return context(b, s, kind.isChained) }
        if isGPOS {
            switch l.type {
            case 1: return singlePosition(b, s)
            case 2: return b.u16(s) == 1 ? pairs(b, s) : classPairs(b, s)
            case 3: return cursive(b, s)
            case 4, 6: return marks(b, s, isLigature: false)
            case 5: return marks(b, s, isLigature: true)
            default: return nil
            }
        }
        switch l.type {
        case 1: return single(b, s)
        case 2, 3: return sequences(b, s)
        case 4: return ligatures(b, s)
        case 8: return reverse(b, s)
        default: return nil
        }
    }

    // MARK: - Substitution

    private mutating func single(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        var pairs: [(Int, Int)] = []
        for c in covered(b, place(b, s, 2)) {
            let to = b.u16(s) == 1 ? (c.old &+ b.i16(s &+ 4)) & 0xFFFF : c.index < b.u16(s &+ 4) ? b.u16(s &+ 6 &+ c.index &* 2) : -1
            if to >= 0, let t = new(to) { pairs.append((c.glyph, t)) }
        }
        guard let first = pairs.first else { return nil }
        let cover = graph.coverage(pairs.count) { pairs[$0].0 }, d = graph.begin(), delta = (first.1 &- first.0) & 0xFFFF
        if pairs.allSatisfy({ ($0.1 &- $0.0) & 0xFFFF == delta }) { graph.u16(1); graph.link(cover); graph.u16(delta) } else {
            graph.u16(2); graph.link(cover); graph.u16(pairs.count)
            for p in pairs { graph.u16(p.1) }
        }
        return graph.end(d)
    }

    /// One glyph to many, and one glyph to one of many.
    private mutating func sequences(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        var list: [(Int, ID)] = []
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 4) {
            let q = place(b, s, 6 &+ c.index &* 2)
            let d = graph.begin()
            graph.u16(0)
            var isWhole = true
            for k in 0..<b.u16(q) { if let g = new(b.u16(q &+ 2 &+ k &* 2)) { graph.u16(g) } else { isWhole = false } }
            if !isWhole, graph.written == 2 { graph.drop(d); continue }
            graph.set16(graph.written / 2 &- 1, at: 0)
            list.append((c.glyph, graph.end(d)))
        }
        return links(1, list)
    }

    /// The common beginning: a format, a coverage table, and an offset for each glyph in it.
    private mutating func links(_ format: Int, _ list: [(Int, ID)]) -> ID? {
        if list.isEmpty { return nil }
        let d = graph.begin()
        graph.u16(format); graph.link(graph.coverage(list.count) { list[$0].0 }); graph.u16(list.count)
        for l in list { graph.link(l.1) }
        return graph.end(d)
    }

    private mutating func ligatures(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        var list: [(Int, ID)] = []
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 4) {
            let q = place(b, s, 6 &+ c.index &* 2)
            // The set stays open while its ligatures are written.
            let set = graph.begin()
            graph.u16(0)
            var n = 0
            each: for k in 0..<b.u16(q) {
                let l = place(b, q, 2 &+ k &* 2)
                // Some fonts have empty offsets here.
                guard l != nowhere, let to = new(b.u16(l)) else { continue }
                let d = graph.begin()
                graph.u16(to); graph.u16(b.u16(l &+ 2))
                for i in 0..<max(0, b.u16(l &+ 2) &- 1) { guard let g = new(b.u16(l &+ 4 &+ i &* 2)) else { graph.drop(d); continue each }; graph.u16(g) }
                graph.link(graph.end(d)); n &+= 1
            }
            if n == 0 { graph.drop(set); continue }
            graph.set16(n, at: 0)
            list.append((c.glyph, graph.end(set)))
        }
        return links(1, list)
    }

    private mutating func reverse(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        var p = s &+ 4, sides: [[ID]] = []
        for _ in 0..<2 {
            var side: [ID] = []
            for k in 0..<b.u16(p) { guard let c = covers(b, s &+ b.u16(p &+ 2 &+ k &* 2)) else { return nil }; side.append(c) }
            sides.append(side)
            p &+= 2 &+ b.u16(p) &* 2
        }
        var pairs: [(Int, Int)] = []
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(p) { if let t = new(b.u16(p &+ 2 &+ c.index &* 2)) { pairs.append((c.glyph, t)) } }
        if pairs.isEmpty { return nil }
        let d = graph.begin()
        graph.u16(1); graph.link(graph.coverage(pairs.count) { pairs[$0].0 })
        for side in sides { graph.u16(side.count); for c in side { graph.link(c) } }
        graph.u16(pairs.count)
        for x in pairs { graph.u16(x.1) }
        return graph.end(d)
    }

    private mutating func covers(_ b: borrowing FontBytes, _ at: Int) -> ID? {
        if let id = covers[at] { return id < 0 ? nil : id }
        let list = covered(b, at), id = list.isEmpty ? nil : graph.coverage(list.count) { list[$0].glyph }
        covers[at] = id ?? -1
        return id
    }

    // MARK: - Context

    /// New numbers for the classes that still have glyphs, or -1. Class 0 is everything else and stays what it is.
    private struct Classes: Sendable { var numbers: [Int32]; var count: Int; var id: ID }
    private mutating func classTable(_ b: borrowing FontBytes, _ at: Int) -> Classes {
        if let c = classTables[at] { return c }
        var pairs: [(glyph: Int, class: Int)] = [], numbers: [Int32] = [0], isSorted = true, count: Int32 = 1
        func add(_ n: Int, _ c: Int) {
            if let l = pairs.last, l.glyph > n { isSorted = false }
            pairs.append((n, c))
            while numbers.count <= c { numbers.append(-1) }
            numbers[c] = 0
        }
        if isQuickerToSearch(b, at, isCoverage: false, glyphs.kept.count) {
            var walk = ClassWalk(b, at)
            for g in glyphs.kept { let c = walk.next(Int(g)); if c != 0 { add(Int(glyphs.new[Int(g)]), c) } }
        } else { forEachClassified(b, at) { g, c in if let n = glyphs[old: g] { add(n, c) } } }
        if !isSorted { pairs.sort { $0.glyph < $1.glyph } }
        for c in numbers.indices.dropFirst() where numbers[c] == 0 { numbers[c] = count; count &+= 1 }
        for i in pairs.indices { pairs[i].class = Int(numbers[pairs[i].class]) }
        let out = Classes(numbers: numbers, count: Int(count), id: graph.classes(pairs.count) { pairs[$0] })
        classTables[at] = out
        return out
    }

    /// Writes a rule of format 1 or 2, which leaves out the first glyph or class. The maps give new numbers.
    private mutating func rule(_ b: borrowing FontBytes, _ at: Int, _ isChained: Bool, _ before: [Int32], _ input: [Int32], _ after: [Int32]) -> ID? {
        let d = graph.begin()
        var p = at
        func put(_ n: Int, _ map: [Int32], _ graph: inout TableGraph) -> Bool {
            for _ in 0..<n { let v = b.u16(p); p &+= 2; guard v < map.count, map[v] >= 0 else { return false }; graph.u16(Int(map[v])) }
            return true
        }
        let calls: Int
        if isChained {
            for side in 0..<3 {
                let n = b.u16(p)
                p &+= 2; graph.u16(n)
                guard put(side == 1 ? max(0, n &- 1) : n, side == 0 ? before : side == 1 ? input : after, &graph) else { graph.drop(d); return nil }
            }
            calls = b.u16(p); p &+= 2
        } else {
            let n = b.u16(p)
            calls = b.u16(p &+ 2); p &+= 4
            graph.u16(n); graph.u16(0)
            guard put(max(0, n &- 1), input, &graph) else { graph.drop(d); return nil }
        }
        if isTrial { graph.drop(d); return 0 }
        let countAt = isChained ? graph.written : 2
        if isChained { graph.u16(0) }
        graph.set16(self.calls(b, p, calls), at: countAt)
        return graph.end(d)
    }
    /// Writes calls of lookups that are left, and returns how many.
    private mutating func calls(_ b: borrowing FontBytes, _ at: Int, _ n: Int) -> Int {
        var count = 0
        for i in 0..<n {
            let l = b.u16(at &+ i &* 4 &+ 2)
            if l < lookupNumbers.count, lookupNumbers[l] >= 0 { graph.u16(b.u16(at &+ i &* 4)); graph.u16(lookupNumbers[l]); count &+= 1 }
        }
        return count
    }

    private mutating func context(_ b: borrowing FontBytes, _ s: Int, _ isChained: Bool) -> ID? {
        func rules(_ q: Int, _ w: inout LayoutWriter, _ before: [Int32], _ input: [Int32], _ after: [Int32]) -> ID? {
            let d = w.graph.begin()
            var n = 0
            w.graph.u16(0)
            for k in 0..<b.u16(q) {
                guard let id = w.rule(b, place(b, q, 2 &+ k &* 2), isChained, before, input, after) else { continue }
                if w.isTrial { w.graph.drop(d); return 0 }
                w.graph.link(id); n &+= 1
            }
            if n == 0 { w.graph.drop(d); return nil }
            w.graph.set16(n, at: 0)
            return w.graph.end(d)
        }
        switch b.u16(s) {
        case 1:
            var list: [(Int, ID)] = []
            for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 4) {
                guard let id = rules(place(b, s, 6 &+ c.index &* 2), &self, glyphs.new, glyphs.new, glyphs.new) else { continue }
                if isTrial { return 0 }
                list.append((c.glyph, id))
            }
            return links(1, list)
        case 2:
            guard let cover = covers(b, place(b, s, 2)) else { return nil }
            let starts = covered(b, place(b, s, 2)), classAt = place(b, s, isChained ? 6 : 4)
            let input = classTable(b, classAt)
            let before = isChained ? classTable(b, place(b, s, 4)) : input, after = isChained ? classTable(b, place(b, s, 8)) : input
            let table = isChained ? 10 : 6, count = b.u16(s &+ table)
            // Rules can only start with classes of covered glyphs.
            var first = [Bool](repeating: false, count: max(1, count))
            var walk = ClassWalk(b, classAt)
            for c in starts { let k = walk.next(c.old); if k < first.count { first[k] = true } }
            var sets = [ID?](repeating: nil, count: input.count), any = false
            for c in 0..<count where first[c] && c < input.numbers.count && input.numbers[c] >= 0 {
                guard let id = rules(place(b, s, table &+ 2 &+ c &* 2), &self, before.numbers, input.numbers, after.numbers) else { continue }
                if isTrial { return 0 }
                sets[Int(input.numbers[c])] = id; any = true
            }
            if !any { return nil }
            while sets.last == .some(nil) { sets.removeLast() }
            let d = graph.begin()
            graph.u16(2); graph.link(cover)
            if isChained { graph.link(before.id); graph.link(input.id); graph.link(after.id) } else { graph.link(input.id) }
            graph.u16(sets.count)
            for x in sets { graph.link(x) }
            return graph.end(d)
        case 3:
            let d = graph.begin()
            var p = 2
            graph.u16(3)
            let sides = isChained ? 3 : 1
            var callCount = 0
            for side in 0..<sides {
                let n = b.u16(s &+ p)
                p &+= 2; graph.u16(n)
                if side == (isChained ? 1 : 0), n == 0 { graph.drop(d); return nil }
                if !isChained { callCount = b.u16(s &+ p); p &+= 2; graph.u16(0) }
                for i in 0..<n { guard let id = covers(b, place(b, s, p &+ i &* 2)) else { graph.drop(d); return nil }; graph.link(id) }
                p &+= n &* 2
            }
            if isTrial { graph.drop(d); return 0 }
            let countAt = isChained ? graph.written : 4
            if isChained { callCount = b.u16(s &+ p); p &+= 2; graph.u16(0) }
            graph.set16(calls(b, s &+ p, callCount), at: countAt)
            return graph.end(d)
        default: return nil
        }
    }

    // MARK: - Positioning

    /// Four numbers, each of which may vary.
    private struct Value: Equatable, BitwiseCopyable {
        var v = SIMD4<Int32>(repeating: 0)
        /// -1 if there is none.
        var devices = SIMD4<Int32>(repeating: -1)
        var format: Int {
            var f = 0
            for i in 0..<4 { if v[i] != 0 { f |= 1 &<< i }; if devices[i] >= 0 { f |= 0x10 &<< i } }
            return f
        }
        func put(_ format: Int, _ d: inout TableGraph) {
            for i in 0..<4 where format &>> i & 1 != 0 { d.u16(Int(v[i])) }
            for i in 0..<4 where format &>> (i &+ 4) & 1 != 0 { d.link(devices[i] < 0 ? nil : devices[i]) }
        }
    }
    private mutating func value(_ b: borrowing FontBytes, _ at: Int, _ format: Int, base: Int) -> Value {
        var x = Value(), p = at
        for i in 0..<4 where format &>> i & 1 != 0 { x.v[i] = Int32(b.i16(p)); p &+= 2 }
        for i in 0..<4 where format &>> (i &+ 4) & 1 != 0 {
            if b.u16(p) != 0 { let (id, shift) = device(b, base &+ b.u16(p)); x.devices[i] = id ?? -1; x.v[i] &+= Int32(shift) }
            p &+= 2
        }
        return x
    }

    /// Corrections for some sizes, which count as hints, or a reference to a row of deltas.
    mutating func device(_ b: borrowing FontBytes, _ at: Int) -> (ID?, Int) {
        let format = b.u16(at &+ 4)
        if format == 0x8000 {
            let outer = b.u16(at), inner = b.u16(at &+ 2), (index, shift) = variations.take(b, outer: outer, inner: inner)
            guard let index, let slot = variations.slot(outer, inner) else { return (nil, shift) }
            if rowPieces[slot] < 0 { let d = graph.begin(); graph.u32(index); graph.u16(0x8000); rowPieces[slot] = graph.end(d) }
            return (rowPieces[slot], shift)
        }
        let n = b.u16(at &+ 2) &- b.u16(at) &+ 1
        guard keepsHints, (1...3).contains(format), n > 0 else { return (nil, 0) }
        let d = graph.begin()
        graph.copy(b, at..<at &+ 6 &+ (n &* (1 &<< format) &+ 15) / 16 &* 2)
        return (graph.end(d), 0)
    }

    private mutating func anchor(_ b: borrowing FontBytes, _ at: Int) -> ID {
        let format = b.u16(at)
        var x = b.i16(at &+ 2), y = b.i16(at &+ 4)
        var links: (ID?, ID?) = (nil, nil)
        if format == 3 {
            if b.u16(at &+ 6) != 0 { let (i, s) = device(b, place(b, at, 6)); links.0 = i; x &+= s }
            if b.u16(at &+ 8) != 0 { let (i, s) = device(b, place(b, at, 8)); links.1 = i; y &+= s }
        }
        let isVaried = links.0 != nil || links.1 != nil, isHinted = format == 2 && keepsHints, d = graph.begin()
        graph.u16(isVaried ? 3 : isHinted ? 2 : 1); graph.u16(x); graph.u16(y)
        if isHinted { graph.u16(b.u16(at &+ 6)) }
        if isVaried { graph.link(links.0); graph.link(links.1) }
        return graph.end(d)
    }

    private mutating func singlePosition(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        let format = b.u16(s &+ 4), size = format.nonzeroBitCount &* 2
        var list: [(Int, Value)] = []
        for c in covered(b, place(b, s, 2)) {
            if b.u16(s) == 1 { list.append((c.glyph, list.first?.1 ?? value(b, s &+ 6, format, base: s))) }
            else if c.index < b.u16(s &+ 6) { list.append((c.glyph, value(b, s &+ 8 &+ c.index &* size, format, base: s))) }
        }
        guard let first = list.first else { return nil }
        let f = list.reduce(0) { $0 | $1.1.format }, isOne = list.allSatisfy { $0.1 == first.1 }
        let d = graph.begin()
        graph.u16(isOne ? 1 : 2); graph.link(graph.coverage(list.count) { list[$0].0 }); graph.u16(f)
        if isOne { first.1.put(f, &graph) } else { graph.u16(list.count); for l in list { l.1.put(f, &graph) } }
        return graph.end(d)
    }

    /// A value for the second glyph changes which glyph is looked at next, even if it is 0.
    private static func secondFormat(_ old: Int, _ new: Int) -> Int { old != 0 && new == 0 ? (old & 0xF == 0 ? 4 : 1 &<< (old & 0xF).trailingZeroBitCount) : new }
    /// Which of the 16-bit numbers at `p` aren't 0, as bits.
    @inline(__always)
    private static func usedFields(_ b: borrowing FontBytes, _ p: Int, _ size: Int) -> Int {
        var used = 0, i = 0
        while i < size { if b.u16(p &+ i) != 0 { used |= 1 &<< (i / 2) }; i &+= 2 }
        return used
    }
    /// The bits of `format` whose numbers are used, the first of them being number `first`.
    private static func part(_ format: Int, _ used: Int, _ first: Int) -> Int {
        var out = 0, k = first
        for i in 0..<4 where format &>> i & 1 != 0 { if used &>> k & 1 != 0 { out |= 1 &<< i }; k &+= 1 }
        return out
    }
    /// Where the numbers that stay are in a record.
    private static func places(_ f1: Int, _ n1: Int, _ f2: Int, _ n2: Int) -> [Int] {
        var out: [Int] = [], at = 0
        for (f, n) in [(f1, n1), (f2, n2)] { for i in 0..<4 where f &>> i & 1 != 0 { if n &>> i & 1 != 0 { out.append(at) }; at &+= 2 } }
        return out
    }

    /// Pairs whose values are plain numbers.
    private mutating func plainPairs(_ b: borrowing FontBytes, _ s: Int, _ f1: Int, _ f2: Int) -> ID? {
        let size = 2 &+ (f1.nonzeroBitCount &+ f2.nonzeroBitCount) &* 2, new = glyphs
        var sets: [(glyph: Int, at: Int, count: Int)] = [], fields = 0
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 8) {
            let q = place(b, s, 10 &+ c.index &* 2)
            var n = 0
            for k in 0..<b.u16(q) {
                let p = q &+ 2 &+ k &* size
                if new[old: b.u16(p)] == nil { continue }
                fields |= Self.usedFields(b, p &+ 2, size &- 2); n &+= 1
            }
            if n > 0 { sets.append((c.glyph, q, n)) }
        }
        if sets.isEmpty { return nil }
        let n1 = Self.part(f1, fields, 0), n2 = Self.secondFormat(f2, Self.part(f2, fields, f1.nonzeroBitCount)), places = Self.places(f1, n1, f2, n2)
        let d = graph.begin()
        graph.u16(1); graph.link(graph.coverage(sets.count) { sets[$0].glyph }); graph.u16(n1); graph.u16(n2); graph.u16(sets.count)
        for set in sets {
            let e = graph.begin()
            graph.u16(set.count)
            graph.append(set.count &* (places.count &+ 1) &* 2) { out in
                func put(_ v: Int) { out.append(UInt8(truncatingIfNeeded: v &>> 8)); out.append(UInt8(truncatingIfNeeded: v)) }
                for k in 0..<b.u16(set.at) {
                    let p = set.at &+ 2 &+ k &* size
                    guard let g = new[old: b.u16(p)] else { continue }
                    put(g)
                    for o in places { put(b.u16(p &+ 2 &+ o)) }
                }
            }
            graph.link(graph.end(e))
        }
        return graph.end(d)
    }

    private mutating func pairs(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        let f1 = b.u16(s &+ 4), f2 = b.u16(s &+ 6), size1 = f1.nonzeroBitCount &* 2, size = 2 &+ size1 &+ f2.nonzeroBitCount &* 2
        if (f1 | f2) & 0xF0 == 0 { return plainPairs(b, s, f1, f2) }
        var sets: [(Int, [(Int, Value, Value)])] = [], n1 = 0, n2 = 0
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 8) {
            let q = place(b, s, 10 &+ c.index &* 2)
            var set: [(Int, Value, Value)] = []
            for k in 0..<b.u16(q) {
                let p = q &+ 2 &+ k &* size
                guard let g = new(b.u16(p)) else { continue }
                let x = value(b, p &+ 2, f1, base: q), y = value(b, p &+ 2 &+ size1, f2, base: q)
                n1 |= x.format; n2 |= y.format
                set.append((g, x, y))
            }
            if !set.isEmpty { sets.append((c.glyph, set)) }
        }
        if sets.isEmpty { return nil }
        n2 = Self.secondFormat(f2, n2)
        let d = graph.begin()
        graph.u16(1); graph.link(graph.coverage(sets.count) { sets[$0].0 }); graph.u16(n1); graph.u16(n2); graph.u16(sets.count)
        for (_, set) in sets {
            let e = graph.begin()
            graph.u16(set.count)
            for p in set { graph.u16(p.0); p.1.put(n1, &graph); p.2.put(n2, &graph) }
            graph.link(graph.end(e))
        }
        return graph.end(d)
    }

    private mutating func classPairs(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        guard b.u16(s) == 2 else { return nil }
        let f1 = b.u16(s &+ 4), f2 = b.u16(s &+ 6), size1 = f1.nonzeroBitCount &* 2, size = size1 &+ f2.nonzeroBitCount &* 2
        let rows = b.u16(s &+ 12), columns = b.u16(s &+ 14)
        let firsts = covered(b, place(b, s, 2))
        if firsts.isEmpty { return nil }
        // Only covered glyphs count for the first class, so its class 0 needn't exist.
        let rowClasses = place(b, s, 8)
        var isUsed = [Bool](repeating: false, count: max(1, rows)), pairs: [(glyph: Int, class: Int)] = []
        pairs.reserveCapacity(firsts.count)
        var walk = ClassWalk(b, rowClasses)
        for f in firsts { let c = walk.next(f.old); pairs.append((f.glyph, c < rows ? c : 0)); isUsed[pairs[pairs.count &- 1].class] = true }
        let used = isUsed.indices.filter { isUsed[$0] }
        var number = [Int](repeating: 0, count: isUsed.count)
        for (i, c) in used.enumerated() { number[c] = i }
        for i in pairs.indices { pairs[i].class = number[pairs[i].class] }
        let first = graph.classes(pairs.count) { pairs[$0] }
        let second = classTable(b, place(b, s, 10))
        let order = second.numbers.indices.filter { second.numbers[$0] >= 0 }
        if (f1 | f2) & 0xF0 == 0 {
            // Plain numbers: see which are ever used, and copy those.
            let cells = b.raw.extracting(droppingFirst: 0), start = s &+ 16
            var fields = 0
            for r in used {
                let row = start &+ r &* columns &* size
                guard row &+ columns &* size <= b.count else { continue }
                if size == 2 { if fields == 0 { for c in order where c < columns && cells.load(fromByteOffset: row &+ c &* 2, as: UInt16.self) != 0 { fields = 1; break } } }
                else { for c in order where c < columns { fields |= Self.usedFields(b, row &+ c &* size, size) } }
            }
            let n1 = Self.part(f1, fields, 0), n2 = Self.secondFormat(f2, Self.part(f2, fields, f1.nonzeroBitCount)), places = Self.places(f1, n1, f2, n2)
            let d = graph.begin()
            graph.u16(2); graph.link(graph.coverage(firsts.count) { firsts[$0].glyph }); graph.u16(n1); graph.u16(n2)
            graph.link(first); graph.link(second.id); graph.u16(used.count); graph.u16(order.count)
            graph.append(used.count &* order.count &* places.count &* 2) { out in
                for r in used { for c in order { for o in places {
                    let v = c < columns ? b.u16(start &+ (r &* columns &+ c) &* size &+ o) : 0
                    out.append(UInt8(truncatingIfNeeded: v &>> 8)); out.append(UInt8(truncatingIfNeeded: v))
                } } }
            }
            return graph.end(d)
        }
        // Where each number and its device are in a record, or -1.
        var kinds: [(bit: Int, number: Int, device: Int)] = [], at = 0
        for (f, first) in [(f1, 0), (f2, 8)] {
            var device = at &+ (f & 0xF).nonzeroBitCount &* 2
            for i in 0..<4 where (f | f &>> 4) &>> i & 1 != 0 {
                kinds.append((first &+ i, f &>> i & 1 != 0 ? at : -1, f &>> (i &+ 4) & 1 != 0 ? device : -1))
                if f &>> i & 1 != 0 { at &+= 2 }
                if f &>> (i &+ 4) & 1 != 0 { device &+= 2 }
            }
            at = device
        }
        let cover = graph.coverage(firsts.count) { firsts[$0].glyph }
        // Mostly the same fields are used as before. If not, that is known after the first try.
        var n1 = f1, n2 = f2
        while true {
            let d = graph.begin()
            graph.u16(2); graph.link(cover); graph.u16(n1); graph.u16(n2)
            graph.link(first); graph.link(second.id); graph.u16(used.count); graph.u16(order.count)
            let new = n1 | n2 &<< 8, record = new.nonzeroBitCount &* 2, body = graph.written
            // Numbers come before devices, each in the order of their bits.
            let places = kinds.map { k in (number: new &>> k.bit & 1 != 0 ? (new & (1 &<< k.bit &- 1)).nonzeroBitCount &* 2 : -1, device: new &>> (k.bit &+ 4) & 1 != 0 ? (new & (1 &<< (k.bit &+ 4) &- 1)).nonzeroBitCount &* 2 : -1) }
            graph.append(used.count &* order.count &* record) { $0.append(repeating: 0, count: $0.freeCapacity) }
            var out = body, fields = 0
            for r in used {
                for c in order {
                    let p = s &+ 16 &+ (r &* columns &+ c) &* size
                    if c < columns {
                        for i in kinds.indices {
                            let k = kinds[i]
                            var v = k.number >= 0 ? b.i16(p &+ k.number) : 0
                            if k.device >= 0 {
                                let o = b.u16(p &+ k.device)
                                if o != 0 {
                                    // What a device adds may bring in a number.
                                    let (id, shift) = device(b, s &+ o)
                                    v &+= shift
                                    if let id { fields |= 16 &<< k.bit; if places[i].device >= 0 { graph.link(id, at: out &+ places[i].device) } }
                                }
                            }
                            if v != 0 { fields |= 1 &<< k.bit; if places[i].number >= 0 { graph.set16(v, at: out &+ places[i].number) } }
                        }
                    }
                    out &+= record
                }
            }
            let u1 = fields & 0xFF, u2 = Self.secondFormat(f2, fields &>> 8)
            if u1 == n1, u2 == n2 { return graph.end(d) }
            graph.drop(d)
            n1 = u1; n2 = u2
        }
    }

    private mutating func cursive(_ b: borrowing FontBytes, _ s: Int) -> ID? {
        var list: [(Int, ID?, ID?)] = []
        for c in covered(b, place(b, s, 2)) where c.index < b.u16(s &+ 4) {
            let p = s &+ 6 &+ c.index &* 4, entry = b.u16(p), exit = b.u16(p &+ 2)
            list.append((c.glyph, entry == 0 ? nil : anchor(b, s &+ entry), exit == 0 ? nil : anchor(b, s &+ exit)))
        }
        if list.isEmpty { return nil }
        let d = graph.begin()
        graph.u16(1); graph.link(graph.coverage(list.count) { list[$0].0 }); graph.u16(list.count)
        for l in list { graph.link(l.1); graph.link(l.2) }
        return graph.end(d)
    }

    /// Marks on bases, on other marks, or on the parts of ligatures.
    private mutating func marks(_ b: borrowing FontBytes, _ s: Int, isLigature: Bool) -> ID? {
        let marks = covered(b, place(b, s, 2)), n = b.u16(s &+ 6)
        let array = place(b, s, 8), baseArray = place(b, s, 10)
        var kept: [(Int, Int, ID)] = []
        for m in marks where m.index < b.u16(array) {
            let p = array &+ 2 &+ m.index &* 4
            if b.u16(p) < n { kept.append((m.glyph, b.u16(p), anchor(b, array &+ b.u16(p &+ 2)))) }
        }
        if kept.isEmpty { return nil }
        let bases = covered(b, place(b, s, 4))
        if bases.isEmpty { return nil }
        var number = [Int](repeating: -1, count: n)
        for k in kept { number[k.1] = 0 }
        let used = number.indices.filter { number[$0] == 0 }
        for (i, c) in used.enumerated() { number[c] = i }
        // Both stay open while what they point to is written.
        let d = graph.begin(), a = graph.begin()
        var cover: [Int] = []
        graph.u16(0)
        func row(_ base: Int, _ p: Int, _ w: inout LayoutWriter) { for c in used { let o = b.u16(p &+ c &* 2); w.graph.link(o == 0 ? nil : w.anchor(b, base &+ o)) } }
        for x in bases where x.index < b.u16(baseArray) {
            if isLigature {
                let q = place(b, baseArray, 2 &+ x.index &* 2), part = graph.begin()
                graph.u16(b.u16(q))
                for k in 0..<b.u16(q) { row(q, q &+ 2 &+ k &* n &* 2, &self) }
                graph.link(graph.end(part)); cover.append(x.glyph)
            } else {
                let r = baseArray &+ 2 &+ x.index &* n &* 2
                if used.contains(where: { b.u16(r &+ $0 &* 2) != 0 }) { row(baseArray, r, &self); cover.append(x.glyph) }
            }
        }
        if cover.isEmpty { graph.drop(a); graph.drop(d); return nil }
        graph.set16(cover.count, at: 0)
        let baseTable = graph.end(a), m = graph.begin()
        graph.u16(kept.count)
        for k in kept { graph.u16(number[k.1]); graph.link(k.2) }
        let markTable = graph.end(m)
        graph.u16(1); graph.link(graph.coverage(kept.count) { kept[$0].0 }); graph.link(graph.coverage(cover.count) { cover[$0] }); graph.u16(used.count)
        graph.link(markTable); graph.link(baseTable)
        return graph.end(d)
    }
}
