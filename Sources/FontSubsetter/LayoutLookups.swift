// FontSubsetter/LayoutLookups.swift
// Finding out what GSUB and GPOS can do with the glyphs there are.

import FontCore
import FontParser

/// A lookup. Its subtables are a part of the table's, extensions already followed.
struct LayoutLookup: Sendable { var type: Int; var flags: Int; var markSet: Int; var subtables: Range<Int> }

/// One of `GSUB` and `GPOS`.
struct LayoutTable: Sendable {
    let at: Int, end: Int
    let isGPOS: Bool
    let lookups: [LayoutLookup], subtables: [Int]

    init(_ b: borrowing FontBytes, _ range: Range<Int>, isGPOS: Bool) {
        at = range.lowerBound; end = range.upperBound; self.isGPOS = isGPOS
        // Subtables that are used over and over could take forever. No font has nearly as many.
        var list: [LayoutLookup] = [], all: [Int] = [], budget = 100_000
        let start = place(b, at, 8), extended = isGPOS ? 9 : 7
        if start > at {
            let count = b.fit(b.u16(start), start &+ 2, 2)
            list.reserveCapacity(count); all.reserveCapacity(count &* 2)
            for i in 0..<count {
                let p = place(b, start, 2 &+ i &* 2), n = min(b.fit(b.u16(p &+ 4), p &+ 6, 2), budget), flags = b.u16(p &+ 2)
                var type = b.u16(p), first = -1
                let begins = all.count
                budget &-= n
                for k in 0..<n {
                    var s = place(b, p, 6 &+ k &* 2)
                    if s == p { continue }
                    if type == extended {
                        guard b.u16(s) == 1 else { continue }
                        // The first says what all of them are.
                        if first < 0 { first = b.u16(s &+ 2) }
                        s &+= b.u32(s &+ 4)
                    }
                    all.append(s)
                }
                if type == extended { type = max(0, first) }
                list.append(LayoutLookup(type: type, flags: flags, markSet: flags & 0x10 != 0 ? b.u16(p &+ 6 &+ n &* 2) : -1, subtables: begins..<all.count))
            }
        }
        lookups = list; subtables = all
    }

    /// Whether other lookups are called by it, and with something in front and behind to look at.
    func contextKind(_ l: LayoutLookup) -> (isContext: Bool, isChained: Bool) {
        isGPOS ? (l.type == 7 || l.type == 8, l.type == 8) : (l.type == 5 || l.type == 6, l.type == 6)
    }
}

/// Small numbers by where something is in the font.
struct PlaceMap: Sendable {
    /// The place and what belongs to it, or -1. Never more than half full.
    private var slots = [(place: Int32, value: Int32)](repeating: (-1, 0), count: 64), count = 0
    @inline(__always) private func slot(_ at: Int32) -> Int {
        var i = Int(truncatingIfNeeded: UInt32(bitPattern: at) &* 0x9E37_79B1 &>> 7) & (slots.count &- 1)
        while slots[i].place != at, slots[i].place != -1 { i = (i &+ 1) & (slots.count &- 1) }
        return i
    }
    subscript(_ at: Int) -> Int32? {
        get { let i = slot(Int32(truncatingIfNeeded: at)); return slots[i].place == -1 ? nil : slots[i].value }
        set {
            guard let newValue else { return }
            let at = Int32(truncatingIfNeeded: at), i = slot(at)
            if slots[i].place == -1 { count &+= 1 }
            slots[i] = (at, newValue)
            if count &* 2 < slots.count { return }
            let old = slots
            slots = [(place: Int32, value: Int32)](repeating: (-1, 0), count: old.count &* 4)
            for s in old where s.place != -1 { slots[slot(s.place)] = s }
        }
    }
}

/// The glyphs of coverage tables and classes, each read once and kept as bits.
struct GlyphSets: Sendable {
    let width: Int, start: Int, end: Int
    private(set) var words: [UInt64] = []
    private var count = 0
    /// Sets known to have glyphs that can come up. Glyphs only ever get more, so this stays true.
    private var live: [Bool] = []
    /// The parts of each set that aren't all 0, as with `Bits`.
    private var used: [UInt64] = []
    private let parts: Parts
    /// The numbers of coverage and class tables, by where they are.
    private var covers = PlaceMap(), classTables = PlaceMap()
    /// The set for each class of each class table, or -1.
    private var classes: [[Int32]] = []

    init(width: Int, _ table: Range<Int>) { self.width = width; start = table.lowerBound; end = table.upperBound; words.reserveCapacity(width &* 64); live.reserveCapacity(64); used.reserveCapacity(64); parts = Parts(width) }

    private mutating func new() -> Int {
        words.append(addingCapacity: width) { $0.append(repeating: 0, count: $0.freeCapacity) }; live.append(false); used.append(0); count &+= 1
        return count &- 1
    }

    /// The set of a coverage table, or `nil` if there is none.
    mutating func cover(_ b: borrowing FontBytes, _ at: Int) -> Int? {
        guard at >= start, at < end else { return nil }
        if let known = covers[at] { return Int(known) }
        let set = new()
        if b.u16(at) == 2 {
            for i in 0..<b.u16(at &+ 2) { let r = at &+ 4 &+ i &* 6; insert(b.u16(r), b.u16(r &+ 2), set) }
        } else if b.u16(at) == 1 {
            var mine: UInt64 = 0
            let base = set &* width, width = width, parts = parts
            var out = words.mutableSpan
            for i in 0..<b.u16(at &+ 2) {
                let g = b.u16(at &+ 4 &+ i &* 2), k = g &>> 6
                if k < width { out[base &+ k] |= 1 &<< UInt64(g & 63); mine |= parts.bit(k) }
            }
            used[set] = mine
        }
        covers[at] = Int32(set)
        return set
    }
    private mutating func insert(_ first: Int, _ last: Int, _ set: Int) {
        guard first <= last, first &>> 6 < width else { return }
        let end = min(last, width &* 64 &- 1), base = set &* width
        used[set] |= parts.bits(first &>> 6, end &>> 6)
        for w in first &>> 6...end &>> 6 {
            var mask = UInt64.max
            if w == first &>> 6 { mask &<<= UInt64(first & 63) }
            if w == end &>> 6 { mask &= UInt64.max &>> UInt64(63 &- end & 63) }
            words[base &+ w] |= mask
        }
    }

    /// A number for a class table, to be used with `set(_:_:)`.
    mutating func classTable(_ b: borrowing FontBytes, _ at: Int) -> Int {
        if let t = classTables[at] { return Int(t) }
        var list: [Int32] = [Int32(new())]
        used[Int(list[0])] = parts.bits(0, max(0, width &- 1))
        for i in 0..<width { words[Int(list[0]) &* width &+ i] = .max }
        func set(_ c: Int, _ s: inout GlyphSets) -> Int {
            while list.count <= c { list.append(-1) }
            if list[c] < 0 { list[c] = Int32(s.new()) }
            return Int(list[c])
        }
        if b.u16(at) == 1 {
            let first = b.u16(at &+ 2)
            for i in 0..<b.u16(at &+ 4) { let c = b.u16(at &+ 6 &+ i &* 2); if c != 0 { insert(first &+ i, first &+ i, set(c, &self)) } }
        } else if b.u16(at) == 2 {
            for i in 0..<b.u16(at &+ 2) { let r = at &+ 4 &+ i &* 6, c = b.u16(r &+ 4); if c != 0 { insert(b.u16(r), b.u16(r &+ 2), set(c, &self)) } }
        }
        // Everything else is in class 0.
        for l in list.dropFirst() where l >= 0 { for i in 0..<width { words[Int(list[0]) &* width &+ i] &= ~words[Int(l) &* width &+ i] } }
        classes.append(list)
        classTables[at] = Int32(classes.count &- 1)
        return classes.count &- 1
    }
    func set(_ table: Int, _ c: Int) -> Int? { c < classes[table].count && classes[table][c] >= 0 ? Int(classes[table][c]) : nil }

    func intersects(_ set: Int, _ o: Bits) -> Bool {
        let base = set &* width, own = words.span, other = o.words.span
        return parts.contains(used[set] & o.used) { own[base &+ $0] & other[$0] != 0 }
    }
    func count(_ set: Int, and o: Bits) -> Int {
        var n = 0
        parts.forEach(used[set] & o.used) { n &+= (words[set &* width &+ $0] & o.words[$0]).nonzeroBitCount }
        return n
    }
    func forEach(_ set: Int, and o: Bits, _ body: (Int) -> Void) {
        parts.forEach(used[set] & o.used) { i in
            var w = words[set &* width &+ i] & o.words[i]
            while w != 0 { body(i &* 64 &+ w.trailingZeroBitCount); w &= w &- 1 }
        }
    }
    /// The set of a coverage table that has been read already.
    func known(_ at: Int) -> Int? {
        covers[at].map { Int($0) }
    }
    /// Whether any of a set can come up, with all that can in `glyphs`.
    @inline(__always)
    mutating func isLive(_ set: Int, _ glyphs: Bits) -> Bool {
        if live[set] { return true }
        live[set] = intersects(set, glyphs)
        return live[set]
    }
    /// Whether what a set has in common with `o` is all in `all`.
    func isSubset(_ set: Int, and o: Bits, of all: Bits) -> Bool {
        let base = set &* width
        return !parts.contains(used[set] & o.used) { words[base &+ $0] & o.words[$0] & ~all.words[$0] != 0 }
    }
    func intersection(_ set: Int, _ o: Bits) -> Bits {
        var out = o
        out.formIntersection(words[set &* width..<(set &+ 1) &* width])
        return out
    }
}

/// Finds all glyphs and lookups that can come up.
struct LayoutClosure: Sendable {
    let table: LayoutTable
    private(set) var glyphs: Bits
    /// Lookups that something calls.
    private(set) var reached: Bits
    /// For each lookup, the glyphs it has been tried with, and how many there were altogether.
    private var tried: [(active: Bits, total: Int)?]
    private var total = 0
    private let isFull: Bool
    private var budget = 200_000
    private(set) var sets: GlyphSets

    init(_ table: LayoutTable, _ glyphs: Bits, glyphCount: Int) {
        self.table = table; self.glyphs = glyphs
        reached = Bits(table.lookups.count)
        tried = Array(repeating: nil, count: table.lookups.count)
        total = glyphs.count
        isFull = total == glyphCount
        sets = GlyphSets(width: glyphs.words.count, table.at..<table.end)
    }

    /// Follows lookups until nothing new turns up.
    mutating func run(_ b: borrowing FontBytes, _ lookups: [Int]) {
        while true {
            let before = total
            for l in lookups { visit(b, l, glyphs, 0) }
            if total == before || budget <= 0 { return }
        }
    }

    private mutating func add(_ g: Int) { if glyphs.insert(g) { total &+= 1 } }

    /// Whether a lookup can add glyphs or call others. If not, it is enough to know that it is reached.
    private func matters(_ index: Int) -> Bool {
        let l = table.lookups[index]
        return table.contextKind(l).isContext || !table.isGPOS && !isFull
    }

    private mutating func visit(_ b: borrowing FontBytes, _ index: Int, _ active: Bits, _ depth: Int) {
        guard index < table.lookups.count, depth < 32, budget > 0 else { return }
        budget &-= 1
        reached.insert(index)
        guard matters(index) else { return }
        if let (old, n) = tried[index], n == total {
            if active.isSubset(of: old) { return }
            var all = old
            all.formUnion(active)
            tried[index] = (all, n)
        } else { tried[index] = (active, total) }
        let lookup = table.lookups[index], kind = table.contextKind(lookup)
        for s in table.subtables[lookup.subtables] {
            if kind.isContext { context(b, s, active, kind.isChained, depth) } else if !table.isGPOS { substitute(b, s, lookup.type, active) }
        }
    }

    /// The glyphs of a coverage table that are in `active`, with their numbers there. `set` is the same table.
    private func hits(_ b: borrowing FontBytes, _ at: Int, _ set: Int, _ active: Bits) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        let few = sets.count(set, and: active)
        out.reserveCapacity(few)
        if isQuickerToSearch(b, at, isCoverage: true, few) {
            sets.forEach(set, and: active) { g in if let i = b.coverage(at, g) { out.append((g, i)) } }
        } else { forEachCovered(b, at) { g, i in if active.contains(g) { out.append((g, i)) } } }
        return out
    }

    private mutating func substitute(_ b: borrowing FontBytes, _ s: Int, _ type: Int, _ active: Bits) {
        guard let cover = sets.cover(b, place(b, s, 2)), sets.intersects(cover, active) else { return }
        for (g, i) in hits(b, place(b, s, 2), cover, active) {
            switch type {
            case 1: if b.u16(s) == 1 { add((g &+ b.i16(s &+ 4)) & 0xFFFF) } else if i < b.u16(s &+ 4) { add(b.u16(s &+ 6 &+ i &* 2)) }
            case 2, 3:
                guard i < b.u16(s &+ 4) else { continue }
                let q = place(b, s, 6 &+ i &* 2)
                for k in 0..<b.u16(q) { add(b.u16(q &+ 2 &+ k &* 2)) }
            case 4:
                guard i < b.u16(s &+ 4) else { continue }
                let q = place(b, s, 6 &+ i &* 2)
                for k in 0..<b.u16(q) {
                    let l = place(b, q, 2 &+ k &* 2)
                    if hasAll(b, l &+ 4, b.u16(l &+ 2) &- 1) { add(b.u16(l)) }
                }
            case 8:
                var p = s &+ 4, fits = true
                for _ in 0..<2 { for k in 0..<b.u16(p) where fits { fits = isLive(b, place(b, s, p &- s &+ 2 &+ k &* 2)) }; p &+= 2 &+ b.u16(p) &* 2 }
                if fits, i < b.u16(p) { add(b.u16(p &+ 2 &+ i &* 2)) }
            default: break
            }
        }
    }

    private func hasAll(_ b: borrowing FontBytes, _ at: Int, _ n: Int) -> Bool {
        for i in 0..<max(0, n) where !glyphs.contains(b.u16(at &+ i &* 2)) { return false }
        return true
    }
    private mutating func isLive(_ b: borrowing FontBytes, _ coverage: Int) -> Bool {
        sets.cover(b, coverage).map { sets.isLive($0, glyphs) } ?? false
    }

    /// Where the parts of a rule are. Those of format 1 and 2 leave out the first glyph or class.
    private struct Rule { var before = 0, beforeCount = 0, input = 0, inputCount = 0, after = 0, afterCount = 0, calls = 0, callCount = 0 }
    private func rule(_ b: borrowing FontBytes, _ at: Int, _ isChained: Bool, given: Int) -> Rule {
        var r = Rule()
        if isChained {
            r.beforeCount = b.u16(at); r.before = at &+ 2
            var p = r.before &+ r.beforeCount &* 2
            r.inputCount = b.u16(p); r.input = p &+ 2 &- given &* 2
            p = r.input &+ max(given, r.inputCount) &* 2
            r.afterCount = b.u16(p); r.after = p &+ 2
            p = r.after &+ r.afterCount &* 2
            r.callCount = b.u16(p); r.calls = p &+ 2
        } else {
            r.inputCount = b.u16(at); r.callCount = b.u16(at &+ 2)
            r.input = at &+ 4 &- given &* 2
            r.calls = r.input &+ max(given, r.inputCount) &* 2
        }
        return r
    }

    private mutating func context(_ b: borrowing FontBytes, _ s: Int, _ active: Bits, _ isChained: Bool, _ depth: Int) {
        switch b.u16(s) {
        case 1:
            guard let cover = sets.cover(b, place(b, s, 2)), sets.intersects(cover, active) else { return }
            for (g, i) in hits(b, place(b, s, 2), cover, active) where i < b.u16(s &+ 4) {
                let set = place(b, s, 6 &+ i &* 2)
                for k in 0..<b.u16(set) {
                    let r = rule(b, place(b, set, 2 &+ k &* 2), isChained, given: 1)
                    guard hasAll(b, r.before, r.beforeCount), hasAll(b, r.input &+ 2, r.inputCount &- 1), hasAll(b, r.after, r.afterCount) else { continue }
                    call(b, r, depth, active) { place, _ in .one(place == 0 ? g : b.u16(r.input &+ place &* 2)) }
                }
            }
        case 2:
            guard let cover = sets.cover(b, place(b, s, 2)), sets.intersects(cover, active) else { return }
            let input = sets.classTable(b, place(b, s, isChained ? 6 : 4))
            let before = isChained ? sets.classTable(b, place(b, s, 4)) : input, after = isChained ? sets.classTable(b, place(b, s, 8)) : input
            let list = s &+ (isChained ? 10 : 6), covered = sets.intersection(cover, active)
            func exists(_ table: Int, _ at: Int, _ n: Int) -> Bool {
                for i in 0..<max(0, n) { guard let x = sets.set(table, b.u16(at &+ i &* 2)), sets.isLive(x, glyphs) else { return false } }
                return true
            }
            for c in 0..<b.u16(list) {
                let set = place(b, s, list &- s &+ 2 &+ c &* 2)
                guard b.u16(set) > 0, let mine = sets.set(input, c), sets.intersects(mine, covered) else { continue }
                for k in 0..<b.u16(set) {
                    let r = rule(b, place(b, set, 2 &+ k &* 2), isChained, given: 1)
                    guard exists(before, r.before, r.beforeCount), exists(input, r.input &+ 2, r.inputCount &- 1), exists(after, r.after, r.afterCount) else { continue }
                    call(b, r, depth, covered) { place, sets in place == 0 ? .first(mine) : .set(sets.set(input, b.u16(r.input &+ place &* 2))!) }
                }
            }
        case 3:
            let r = rule(b, s &+ 2, isChained, given: 0)
            guard r.inputCount > 0, let first = sets.cover(b, place(b, s, r.input &- s)), sets.intersects(first, active) else { return }
            for (at, n) in [(r.before, r.beforeCount), (r.input, r.inputCount), (r.after, r.afterCount)] { for i in 0..<n where !isLive(b, place(b, s, at &- s &+ i &* 2)) { return } }
            call(b, r, depth, active) { at, sets in at == 0 ? .first(first) : .set(sets.cover(b, place(b, s, r.input &- s &+ at &* 2))!) }
        default: break
        }
    }

    /// What can be at a place of a rule: one glyph, those of a set that are also in what the rule starts with, or those
    /// of a set that can come up.
    private enum Choice { case one(Int), first(Int), set(Int) }

    private mutating func call(_ b: borrowing FontBytes, _ r: Rule, _ depth: Int, _ starts: Bits, _ choice: (Int, inout GlyphSets) -> Choice) {
        // Once a lookup has changed something, anything could be there.
        var changed: UInt64 = 0, moved = false
        for i in 0..<r.callCount {
            let place = b.u16(r.calls &+ i &* 4), lookup = b.u16(r.calls &+ i &* 4 &+ 2)
            guard place < r.inputCount, lookup < table.lookups.count else { continue }
            if !matters(lookup) { reached.insert(lookup) } else if moved || place > 63 || changed &>> UInt64(place) & 1 != 0 { visit(b, lookup, glyphs, depth &+ 1) } else {
                let c = choice(place, &sets)
                if !hasTried(lookup, c, starts) {
                    let active: Bits
                    switch c {
                    case .one(let g): var one = Bits(glyphs.words.count &* 64); one.insert(g); active = one
                    case .first(let s): active = sets.intersection(s, starts)
                    case .set(let s): active = sets.intersection(s, glyphs)
                    }
                    visit(b, lookup, active, depth &+ 1)
                }
            }
            if place < 64 { changed |= 1 &<< UInt64(place) }
            let type = table.lookups[lookup].type
            if !table.isGPOS, type != 1, type != 3, type != 8 { moved = true }
        }
    }
    /// Whether a lookup has already been tried with all these glyphs. Most have.
    private func hasTried(_ lookup: Int, _ c: Choice, _ starts: Bits) -> Bool {
        guard let (old, n) = tried[lookup], n == total else { return false }
        switch c {
        case .one(let g): return old.contains(g)
        case .first(let s): return sets.isSubset(s, and: starts, of: old)
        case .set(let s): return sets.isSubset(s, and: glyphs, of: old)
        }
    }
}
