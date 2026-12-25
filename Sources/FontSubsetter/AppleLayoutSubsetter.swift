// FontSubsetter/AppleLayoutSubsetter.swift
// Apple's own layout tables: state machines that substitute (`morx`), kern (`kerx`, `kern` version 1) and attach (`ankr`).
//
// A machine is walked with the glyphs that are left, to see what it can still do. Then it is written again with only the
// classes, states and entries that came up. Classes that make no difference to it any more become one.

import FontCore

// MARK: - Lookup tables

/// New numbers of glyphs. Machines may also pass each other notes in the shape of glyphs that no font has, which stay as they are.
private struct AppleGlyphs {
    static let all = 0xFFFF
    let map: GlyphMap, count: Int
    subscript(old g: Int) -> Int? { g < count ? map[old: g] : g < Self.all ? g : nil }
}

private enum AppleLookup {
    /// Calls `body(glyph, value)` for every glyph that is listed.
    static func forEach(_ b: borrowing FontBytes, _ at: Int, wide: Bool = false, glyphCount: Int, _ body: (Int, Int) -> Void) {
        let size = wide ? 4 : 2, format = b.u16(at)
        func read(_ p: Int) -> Int { wide ? b.u32(p) : b.u16(p) }
        func give(_ g: Int, _ v: Int) { if g < AppleGlyphs.all { body(g, v) } }
        switch format {
        case 0: for g in 0..<b.fit(glyphCount, at &+ 2, size) { give(g, read(at &+ 2 &+ g &* size)) }
        case 2, 4, 6:
            let unit = b.u16(at &+ 2)
            if unit < (format == 6 ? 2 &+ size : format == 4 ? 6 : 4 &+ size) { return }
            var budget = 1 << 18
            for i in 0..<b.fit(b.u16(at &+ 4), at &+ 12, unit) {
                let u = at &+ 12 &+ i &* unit, last = b.u16(u)
                if format == 6 { if last != 0xFFFF { give(last, read(u &+ 2)) }; continue }
                let first = b.u16(u &+ 2)
                if first > last || first == 0xFFFF { continue }
                budget &-= last &- first &+ 1
                if budget < 0 { return }
                for g in first...last { give(g, format == 2 ? read(u &+ 4) : read(at &+ b.u16(u &+ 4) &+ (g &- first) &* size)) }
            }
        case 8: for i in 0..<b.fit(b.u16(at &+ 4), at &+ 6, size) { give(b.u16(at &+ 2) &+ i, read(at &+ 6 &+ i &* size)) }
        case 10:
            let width = b.u16(at &+ 2)
            guard width >= 1, width <= 4 else { return }
            for i in 0..<b.fit(b.u16(at &+ 6), at &+ 8, width) {
                var v = 0
                for k in 0..<width { v = v &<< 8 | b.u8(at &+ 8 &+ i &* width &+ k) }
                give(b.u16(at &+ 4) &+ i, v)
            }
        default: break
        }
    }

    /// Writes values for glyphs in order, in the shortest form. `rest` is what a glyph that isn't listed may get instead.
    static func write(_ list: [(glyph: Int, value: Int)], wide: Bool = false, rest: ((Int) -> Int)?) -> Draft {
        let size = wide ? 4 : 2
        var d = Draft(), runs: [(first: Int, last: Int, value: Int)] = []
        func value(_ v: Int, _ d: inout Draft) { if wide { d.u32(v) } else { d.u16(v) } }
        for x in list { if let r = runs.last, r.last &+ 1 == x.glyph, r.value == x.value { runs[runs.count &- 1].last = x.glyph } else { runs.append((x.glyph, x.glyph, x.value)) } }
        let first = list.first?.glyph ?? 0, span = list.isEmpty ? 0 : list[list.count &- 1].glyph &- first &+ 1
        let segments = 12 &+ (runs.count &+ 1) &* (4 &+ size), single = 12 &+ (list.count &+ 1) &* (2 &+ size)
        if rest != nil || span == list.count, 6 &+ span &* size <= min(segments, single) {
            d.u16(8); d.u16(first); d.u16(span)
            var k = 0
            for g in first..<first &+ span { if list[k].glyph == g { value(list[k].value, &d); k &+= 1 } else { value(rest!(g), &d) } }
        } else {
            let isSingle = single < segments, unit = (isSingle ? 2 : 4) &+ size, n = isSingle ? list.count : runs.count
            let log = n == 0 ? 0 : Int.bitWidth &- 1 &- n.leadingZeroBitCount, search = n == 0 ? 0 : unit &<< log
            d.u16(isSingle ? 6 : 2); d.u16(unit); d.u16(n); d.u16(search); d.u16(log); d.u16(n &* unit &- search)
            if isSingle { for x in list { d.u16(x.glyph); value(x.value, &d) } } else { for r in runs { d.u16(r.last); d.u16(r.first); value(r.value, &d) } }
            for _ in 0..<unit { d.u8(0xFF) }
        }
        while d.count & 3 != 0 { d.u8(0) }
        return d
    }
}

// MARK: - State machines

/// A state machine with 32-bit offsets, and what can happen in it.
private struct StateMachine: Sendable {
    struct Entry: Hashable, Sendable { var state: Int, flags: Int, a: Int, b: Int }
    let body: Int, end: Int, classCount: Int
    private let states: Int, entries: Int, entrySize: Int
    /// The class of each glyph; 1 for those that aren't listed.
    private(set) var classes: [UInt16]

    init?(_ b: borrowing FontBytes, body: Int, end: Int, entrySize: Int, glyphCount: Int) {
        self.body = body; self.end = end; self.entrySize = entrySize
        classCount = b.u32(body)
        states = body &+ b.u32(body &+ 8); entries = body &+ b.u32(body &+ 12)
        guard classCount >= 4, classCount <= 0xFFFF, states < end, entries < end else { return nil }
        var all = [UInt16](repeating: 1, count: AppleGlyphs.all)
        let n = classCount
        AppleLookup.forEach(b, body &+ b.u32(body &+ 4), glyphCount: glyphCount) { g, c in all[g] = c < n ? UInt16(c) : 1 }
        classes = all
    }

    func entry(_ b: borrowing FontBytes, _ state: Int, _ c: Int) -> Entry {
        let at = entries &+ b.u16(states &+ (state &* classCount &+ c) &* 2) &* entrySize
        return Entry(state: b.u16(at), flags: b.u16(at &+ 2), a: entrySize > 4 ? b.u16(at &+ 4) : 0, b: entrySize > 6 ? b.u16(at &+ 6) : 0)
    }

    /// Classes that can come up: the first four stand for the end of text and the like.
    func live(_ glyphs: Bits) -> [Int] {
        var used = Bits(classCount)
        for c in 0..<4 { used.insert(c) }
        for g in glyphs.elements where g < classes.count { used.insert(Int(classes[g])) }
        return used.elements
    }

    /// Calls `body` for each state that can be reached and each class that can come up.
    func walk(_ b: borrowing FontBytes, _ live: [Int], _ budget: inout Int, _ body: (Int, Int, Entry) -> Void) throws(FontError) -> [Int] {
        var order = [0, 1], known = Bits(0x10000), k = 0
        known.insert(0); known.insert(1)
        while k < order.count {
            budget &-= live.count
            if budget < 0 { throw .tooComplex }
            for c in live {
                let e = entry(b, order[k], c)
                if known.insert(e.state) { order.append(e.state) }
                body(order[k], c, e)
            }
            k &+= 1
        }
        return order
    }

    /// The machine as it is with only some glyphs left. `change` gives an entry its new numbers, once `state` is right.
    /// `tail` is how much of the subtable's own follows the header. Returns `nil` if nothing ever acts.
    func write(_ b: borrowing FontBytes, _ glyphs: Bits, _ map: AppleGlyphs, tail: Int, _ budget: inout Int, acts: (Entry) -> Bool, _ change: (inout Entry) -> Void) throws(FontError) -> Draft? {
        let live = live(glyphs)
        var isUseful = false
        let order = try walk(b, live, &budget) { _, _, e in if acts(e) { isUseful = true } }
        if !isUseful { return nil }
        var number = [Int: Int](), found: [Entry: Int] = [:], list: [Entry] = [], known: [Entry: Int] = [:]
        for (n, s) in order.enumerated() { number[s] = n }
        // Column by column, to see which are the same.
        var columns: [[Int]] = []
        for c in live {
            columns.append(order.map { s in
                let e = entry(b, s, c)
                if let n = known[e] { return n }
                var new = e
                new.state = number[e.state] ?? 0
                change(&new)
                let n: Int
                if let old = found[new] { n = old } else { n = list.count; found[new] = n; list.append(new) }
                known[e] = n
                return n
            })
        }
        var newClass = [Int](repeating: 1, count: classCount), same: [[Int]: Int] = [:], kept: [Int] = []
        for (i, c) in live.enumerated() {
            if c < 4 { newClass[c] = c; kept.append(i); if c == 1 { same[columns[i]] = 1 } } else if let old = same[columns[i]] { newClass[c] = old } else {
                newClass[c] = kept.count; same[columns[i]] = kept.count; kept.append(i)
            }
        }
        var pairs: [(glyph: Int, value: Int)] = []
        for g in glyphs.elements where g < classes.count { if let n = map[old: g], newClass[Int(classes[g])] != 1 { pairs.append((n, newClass[Int(classes[g])])) } }
        let lookup = AppleLookup.write(pairs, rest: { _ in 1 })
        var d = Draft()
        let start = 16 &+ tail, stateAt = start &+ lookup.count, entryAt = (stateAt &+ order.count &* kept.count &* 2 &+ 3) & ~3
        d.u32(kept.count); d.u32(start); d.u32(stateAt); d.u32(entryAt)
        for _ in 0..<tail { d.u8(0) }
        d.bytes += lookup.bytes
        for s in order.indices { for i in kept { d.u16(columns[i][s]) } }
        while d.count < entryAt { d.u8(0) }
        for e in list { d.u16(e.state); d.u16(e.flags); if entrySize > 4 { d.u16(e.a) }; if entrySize > 6 { d.u16(e.b) } }
        while d.count & 3 != 0 { d.u8(0) }
        return d
    }
}

// MARK: - Substitution

/// `morx`.
struct AppleSubstitutions {
    private struct Subtable { var coverage: Int, features: Int, body: Int, end: Int, kind: Int; var machine: StateMachine? }
    private struct Chain { var flags: Int, features: Range<Int>; var subtables: [Subtable] = [] }
    private var chains: [Chain] = []
    private let glyphCount: Int
    /// The glyphs that these substitutions can come across. Others that are kept for other reasons don't matter to them.
    private var glyphs: Bits
    /// Those that the font has.
    func add(to all: inout Bits) { for g in glyphs.elements where g < glyphCount { all.insert(g) } }
    private var budget = 40_000_000

    init?(_ b: borrowing FontBytes, _ r: Range<Int>, glyphCount: Int, _ glyphs: Bits) {
        self.glyphCount = glyphCount
        self.glyphs = Bits(AppleGlyphs.all)
        self.glyphs.formUnion(glyphs)
        guard r.count >= 8, b.u16(r.lowerBound) >= 2 else { return nil }
        var at = r.lowerBound &+ 8, total = 0
        for _ in 0..<min(b.u32(r.lowerBound &+ 4), 1024) where at &+ 16 <= r.upperBound {
            let length = b.u32(at &+ 4), features = b.u32(at &+ 8), first = at &+ 16
            if length < 16 || features > (r.upperBound &- first) / 12 { break }
            var chain = Chain(flags: b.u32(at), features: first..<first &+ features &* 12), s = chain.features.upperBound
            for _ in 0..<min(b.u32(at &+ 12), 4096) where s &+ 12 <= r.upperBound && total < 1024 {
                let size = b.u32(s), coverage = b.u32(s &+ 4), kind = coverage & 0xFF, end = min(s &+ size, r.upperBound)
                if size < 12 { break }
                var t = Subtable(coverage: coverage, features: b.u32(s &+ 8), body: s &+ 12, end: end, kind: kind)
                if kind != 4 { t.machine = StateMachine(b, body: t.body, end: end, entrySize: kind == 0 ? 4 : kind == 2 ? 6 : 8, glyphCount: glyphCount) }
                if kind == 4 || t.machine != nil && [0, 1, 2, 5].contains(kind) { chain.subtables.append(t) }
                total &+= 1
                s &+= size
            }
            chains.append(chain)
            at &+= length
        }
    }

    /// Adds everything that glyphs can turn into.
    mutating func close(_ b: borrowing FontBytes) throws(FontError) {
        while true {
            let before = glyphs.count
            for c in chains { for t in c.subtables { try close(b, t) } }
            if glyphs.count == before { return }
        }
    }

    private mutating func add(_ g: Int) { if g < AppleGlyphs.all { glyphs.insert(g) } }

    private mutating func close(_ b: borrowing FontBytes, _ t: Subtable) throws(FontError) {
        budget &-= 8192
        if budget < 0 { throw .tooComplex }
        switch t.kind {
        case 4: substitute(b, t.body, classes: nil, nil)
        case 1:
            // Tables for the marked glyph, and for the one at hand with the classes that it can have.
            guard let m = t.machine else { return }
            var marked = Set<Int>(), current: [Int: Set<Int>] = [:]
            _ = try m.walk(b, m.live(glyphs), &budget) { _, c, e in
                if e.a != 0xFFFF { marked.insert(e.a) }
                if e.b != 0xFFFF { current[e.b, default: []].insert(c) }
            }
            let list = t.body &+ b.u32(t.body &+ 16)
            for i in marked.sorted() { substitute(b, list &+ b.u32(list &+ i &* 4), classes: nil, m) }
            for (i, c) in current.sorted(by: { $0.key < $1.key }) where !marked.contains(i) {
                // At the end of the text, the glyph at hand is the last one, whatever it is.
                substitute(b, list &+ b.u32(list &+ i &* 4), classes: c.contains(0) ? nil : c, m)
            }
        case 5:
            guard let m = t.machine else { return }
            let list = t.body &+ b.u32(t.body &+ 16)
            var found: [Int] = []
            _ = try m.walk(b, m.live(glyphs), &budget) { _, _, e in
                for (i, n) in Self.insertions(e, list, t.end) { for k in 0..<n { found.append(b.u16(list &+ (i &+ k) &* 2)) } }
            }
            for g in found { add(g) }
        case 2:
            guard let m = t.machine else { return }
            var l = Ligatures(m, glyphs, glyphCount)
            try l.walk(b, &budget)
            for g in l.results.values { add(g) }
        default: break
        }
    }

    /// Where an entry inserts glyphs from, and how many: at the glyph at hand, then at the marked one.
    private static func insertions(_ e: StateMachine.Entry, _ list: Int, _ end: Int) -> [(Int, Int)] {
        [(e.a, e.flags &>> 5 & 31), (e.b, e.flags & 31)].map { i, n in (i, i == 0xFFFF || list &+ (i &+ n) &* 2 > end ? 0 : n) }
    }

    private mutating func substitute(_ b: borrowing FontBytes, _ at: Int, classes: Set<Int>?, _ m: StateMachine?) {
        let old = glyphs
        var found: [Int] = []
        AppleLookup.forEach(b, at, glyphCount: glyphCount) { g, v in
            if old.contains(g), classes == nil || classes!.contains(Int(m!.classes[g])) { found.append(v) }
        }
        budget &-= found.count
        for g in found { add(g) }
    }

    mutating func write(_ b: borrowing FontBytes, _ new: GlyphMap) throws(FontError) -> [UInt8] {
        let map = AppleGlyphs(map: new, count: glyphCount)
        var out = Draft(), n = 0
        for c in chains {
            var body = Draft(), count = 0
            for t in c.subtables {
                guard var d = try write(b, t, map) else { continue }
                while d.count & 3 != 0 { d.u8(0) }
                body.u32(d.count &+ 12); body.u32(t.coverage); body.u32(t.features)
                body.bytes += d.bytes
                count &+= 1
            }
            if count == 0 { continue }
            out.u32(c.flags); out.u32(16 &+ c.features.count &+ body.count); out.u32(c.features.count / 12); out.u32(count)
            out.copy(b, c.features)
            out.bytes += body.bytes
            n &+= 1
        }
        // Even without anything in it, the table tells shapers which way to go.
        var d = Draft()
        d.u16(2); d.u16(0); d.u32(n)
        return d.bytes + out.bytes
    }

    private func lookup(_ b: borrowing FontBytes, _ at: Int, _ map: AppleGlyphs) -> Draft? {
        var values = [Int](repeating: -1, count: AppleGlyphs.all)
        AppleLookup.forEach(b, at, glyphCount: glyphCount) { g, v in if values[g] < 0 { values[g] = v } }
        var list: [(glyph: Int, value: Int)] = []
        for g in glyphs.elements where values[g] >= 0 && values[g] != g {
            guard let new = map[old: g] else { continue }
            // Nothing takes the place of a glyph that is to go.
            if let v = values[g] == 0xFFFF ? 0xFFFF : map[old: values[g]] { list.append((new, v)) }
        }
        return list.isEmpty ? nil : AppleLookup.write(list, rest: { $0 })
    }

    private mutating func write(_ b: borrowing FontBytes, _ t: Subtable, _ map: AppleGlyphs) throws(FontError) -> Draft? {
        switch t.kind {
        case 4: return lookup(b, t.body, map)
        case 0: return try t.machine!.write(b, glyphs, map, tail: 0, &budget, acts: { $0.flags & 0xF != 0 }) { _ in }
        case 1:
            let list = t.body &+ b.u32(t.body &+ 16)
            var used = Set<Int>()
            _ = try t.machine!.walk(b, t.machine!.live(glyphs), &budget) { _, _, e in used.insert(e.a); used.insert(e.b) }
            var tables: [[UInt8]] = [], number: [Int: Int] = [:], places: [[UInt8]: Int] = [:]
            for i in used.sorted() where i != 0xFFFF {
                guard let d = lookup(b, list &+ b.u32(list &+ i &* 4), map) else { continue }
                if let old = places[d.bytes] { number[i] = old } else { places[d.bytes] = tables.count; number[i] = tables.count; tables.append(d.bytes) }
            }
            guard var d = try t.machine!.write(b, glyphs, map, tail: 4, &budget, acts: { number[$0.a] != nil || number[$0.b] != nil }, { e in
                e.a = number[e.a] ?? 0xFFFF; e.b = number[e.b] ?? 0xFFFF
            }) else { return nil }
            d.set32(d.count, at: 16)
            var at = tables.count &* 4
            for x in tables { d.u32(at); at &+= x.count }
            for x in tables { d.bytes += x }
            return d
        case 5:
            let list = t.body &+ b.u32(t.body &+ 16)
            var sequences = Draft(), number: [[Int]: Int] = [:]
            guard var d = try t.machine!.write(b, glyphs, map, tail: 4, &budget, acts: { e in Self.insertions(e, list, t.end).contains { $0.1 > 0 } }, { e in
                let places = Self.insertions(e, list, t.end).map { i, n -> Int in
                    if n == 0 { return 0xFFFF }
                    let glyphs = (0..<n).map { k in let g = b.u16(list &+ (i &+ k) &* 2); return map[old: g] ?? (g == 0xFFFF ? g : 0) }
                    if let old = number[glyphs] { return old }
                    let at = sequences.count / 2
                    for g in glyphs { sequences.u16(g) }
                    number[glyphs] = at
                    return at
                }
                if places[0] == 0xFFFF { e.flags &= ~0x3E0 }
                if places[1] == 0xFFFF { e.flags &= ~0x1F }
                e.a = places[0]; e.b = places[1]
            }) else { return nil }
            d.set32(d.count, at: 16)
            d.bytes += sequences.bytes
            return d
        case 2:
            var l = Ligatures(t.machine!, glyphs, glyphCount)
            try l.walk(b, &budget)
            return try l.write(b, map, &budget)
        default: return nil
        }
    }
}

/// What a machine that forms ligatures can form.
private struct Ligatures {
    private let machine: StateMachine, glyphs: Bits, glyphCount: Int
    private let actions: Int, components: Int, ligatures: Int
    /// Glyphs by the number of the ligature.
    private(set) var results: [Int: Int] = [:]
    /// For each offset that actions add to glyphs, the glyphs that they add it to.
    private var uses: [Int: Bits] = [:]
    /// Sets of glyphs that are waiting to be put together, by number. The first are those of the classes.
    private var sets: [[Int]] = [], numbers: [[Int]: Int] = [:]
    private var classSet: [Int: Int] = [:]

    init(_ m: StateMachine, _ glyphs: Bits, _ glyphCount: Int) {
        machine = m; self.glyphs = glyphs; self.glyphCount = glyphCount
        actions = 0; components = 0; ligatures = 0
    }

    private init(_ m: StateMachine, _ glyphs: Bits, _ glyphCount: Int, _ places: (Int, Int, Int)) {
        machine = m; self.glyphs = glyphs; self.glyphCount = glyphCount
        (actions, components, ligatures) = places
    }

    /// `held` is the class of a glyph that the machine stays at, or -1 if there may be any. `isMarked` says whether that glyph
    /// is what was put on the stack last, as it can't be there twice.
    private struct Place: Hashable { var state: Int, stack: [Int], held = -1, isMarked = false }

    mutating func walk(_ b: borrowing FontBytes, _ budget: inout Int) throws(FontError) {
        self = Ligatures(machine, glyphs, glyphCount, (machine.body &+ b.u32(machine.body &+ 16), machine.body &+ b.u32(machine.body &+ 20), machine.body &+ b.u32(machine.body &+ 24)))
        let live = machine.live(glyphs)
        var byClass: [Int: [Int]] = [:]
        for g in glyphs.elements where g < machine.classes.count { byClass[Int(machine.classes[g]), default: []].append(g) }
        for c in live { classSet[c] = number(byClass[c] ?? []) }
        // Entries that lead somewhere, for each state.
        var steps: [Int: [(class: Int, set: Int, entry: StateMachine.Entry)]] = [:]
        _ = try machine.walk(b, live, &budget) { s, c, e in
            if e.state > 1 || e.flags & 0xA000 != 0 { steps[s, default: []].append((c, classSet[c]!, e)) }
        }
        // How much of the stack can matter in each state. In most machines that is nothing in the first, which keeps this small.
        var need: [Int: Int] = [:], isChanging = true
        while isChanging {
            isChanging = false
            for (s, list) in steps {
                var n = need[s] ?? 0
                for x in list {
                    var k = need[x.entry.state] ?? 0
                    if x.entry.flags & 0x2000 != 0 {
                        var pops = 1
                        while pops < 16, b.u32(actions &+ (x.entry.a &+ pops &- 1) &* 4) & 0x8000_0000 == 0 { pops &+= 1 }
                        k = max(pops, pops &+ k &- 1)
                    }
                    n = max(n, min(16, k &- (x.entry.flags &>> 15 & 1)))
                }
                if n != need[s] ?? 0 { need[s] = n; isChanging = true }
                budget &-= list.count
            }
            if budget < 0 { throw .tooComplex }
        }
        var next = [Place(state: 0, stack: []), Place(state: 1, stack: [])], known = Set(next), isPrecise = true
        // Most machines are trees. In others, any glyph may be in any place.
        var left = 2_000_000
        while let p = next.popLast() {
            for x in steps[p.state] ?? [] {
                left &-= 1
                if p.held >= 0, p.held != x.class { continue }
                var stack = p.stack
                let marks = x.entry.flags & 0x8000 != 0, stays = x.entry.flags & 0x4000 != 0, acts = x.entry.flags & 0x2000 != 0
                if marks {
                    if p.isMarked, !stack.isEmpty { stack.removeLast() }
                    stack.append(x.set)
                }
                let height = stack.count
                if acts { act(b, x.entry.a, &stack, &left) }
                if left < 0 { isPrecise = false; break }
                let isMarked = stays && (marks || p.isMarked) && stack.count == height
                let keeps = (need[x.entry.state] ?? 0) &+ (isMarked ? 1 : 0)
                if keeps == 0, x.entry.state <= 1 { continue }
                if stack.count > keeps { stack.removeFirst(stack.count &- keeps) }
                let q = Place(state: x.entry.state, stack: stack, held: stays && !acts ? x.class : -1, isMarked: isMarked && !stack.isEmpty)
                if known.insert(q).inserted { next.append(q) }
            }
            if !isPrecise { break }
        }
        budget &-= 2_000_000 &- max(0, left)
        if !isPrecise {
            var starts = Set<Int>()
            for list in steps.values { for x in list where x.entry.flags & 0x2000 != 0 { starts.insert(x.entry.a) } }
            let all = number(glyphs.elements)
            left = 8_000_000
            for a in starts.sorted() { var stack = [Int](repeating: all, count: 16); act(b, a, &stack, &left) }
            budget &-= 8_000_000 &- max(0, left)
            if left < 0 { throw .tooComplex }
        }
        if budget < 0 { throw .tooComplex }
    }

    private mutating func number(_ set: [Int]) -> Int {
        if let n = numbers[set] { return n }
        numbers[set] = sets.count
        sets.append(set)
        return sets.count &- 1
    }

    private static func offset(_ action: Int) -> Int { let o = action & 0x3FFF_FFFF; return o & 0x2000_0000 != 0 ? o &- 0x4000_0000 : o }

    /// Takes glyphs off the stack, adds up the numbers they stand for, and puts a ligature in their place.
    private mutating func act(_ b: borrowing FontBytes, _ first: Int, _ stack: inout [Int], _ left: inout Int) {
        var at = actions &+ first &* 4, sums: Set<Int> = [0], after: [Int] = [], top = stack.count
        while true {
            if top == 0 { stack = []; return }
            top &-= 1
            guard at &+ 4 <= machine.end else { break }
            let action = b.u32(at), offset = Self.offset(action)
            var next = Set<Int>()
            var used = uses[offset] ?? Bits(AppleGlyphs.all)
            for g in sets[stack[top]] {
                let c = components &+ (g &+ offset) &* 2
                used.insert(g)
                guard g &+ offset >= 0, c &+ 2 <= machine.end else { continue }
                left &-= sums.count
                if left < 0 { return }
                for s in sums { next.insert(s &+ b.u16(c)) }
            }
            uses[offset] = used
            sums = next
            if action & 0xC000_0000 != 0 {
                var made: [Int] = []
                for s in sums { let l = ligatures &+ s &* 2; if l &+ 2 <= machine.end { let g = b.u16(l); results[s] = g; if g < AppleGlyphs.all { made.append(g) } } }
                after = [number(Array(Set(made)).sorted())]
            }
            at &+= 4
            if action & 0x8000_0000 != 0 || sums.isEmpty { break }
        }
        stack.removeSubrange(top...)
        stack += after
    }

    mutating func write(_ b: borrowing FontBytes, _ map: AppleGlyphs, _ budget: inout Int) throws(FontError) -> Draft? {
        guard let last = results.keys.max() else { return nil }
        // Each offset gets a stretch of its own for the glyphs that it is used with.
        var values = Draft(), offsets: [Int: Int] = [:]
        for (o, used) in uses.sorted(by: { $0.key < $1.key }) {
            let list = used.elements.compactMap { g in map[old: g].map { ($0, g) } }
            guard let first = list.first?.0, let end = list.last?.0 else { continue }
            let base = values.count / 2
            offsets[o] = base &- first
            for _ in 0...end &- first { values.u16(0) }
            for (new, old) in list {
                // Numbers past the end of the table keep a ligature from forming, so they have to stay past its end.
                let c = components &+ (old &+ o) &* 2, isInside = old &+ o >= 0 && c &+ 2 <= machine.end
                values.set16(isInside ? b.u16(c) : 0xFFFF, at: (base &+ new &- first) &* 2)
            }
        }
        var lists = Draft(), number: [[Int]: Int] = [:]
        let actions = actions, end = machine.end
        guard var d = try machine.write(b, glyphs, map, tail: 12, &budget, acts: { $0.flags & 0x2000 != 0 }, { e in
            guard e.flags & 0x2000 != 0 else { e.a = 0; return }
            var list: [Int] = [], at = actions &+ e.a &* 4
            while list.count < 64, at &+ 4 <= end {
                let action = b.u32(at)
                list.append(action & 0xC000_0000 | (offsets[Self.offset(action)] ?? 0) & 0x3FFF_FFFF)
                at &+= 4
                if action & 0x8000_0000 != 0 { break }
            }
            if let old = number[list] { e.a = old } else { e.a = lists.count / 4; number[list] = e.a; for x in list { lists.u32(x) } }
        }) else { return nil }
        // What an action list says must stay before the end of the subtable, or none of it counts.
        d.set32(d.count, at: 16); d.bytes += lists.bytes
        d.set32(d.count, at: 20); d.bytes += values.bytes
        d.set32(d.count, at: 24)
        for i in 0...last { let g = results[i] ?? 0; d.u16(g == 0xFFFF ? g : map[old: g] ?? 0) }
        return d
    }
}

// MARK: - Kerning

enum AppleKerning {
    /// `kerx`. `usesAnchors` says whether `ankr` is needed.
    static func write(_ b: borrowing FontBytes, _ r: Range<Int>, _ new: GlyphMap, glyphCount: Int) throws(FontError) -> (data: [UInt8], usesAnchors: Bool) {
        var out = Draft(), n = 0, usesAnchors = false, budget = 40_000_000, glyphs = Bits(glyphCount), map = AppleGlyphs(map: new, count: glyphCount)
        for g in new.kept { glyphs.insert(Int(g)) }
        var s = r.lowerBound &+ 8
        for _ in 0..<min(b.u32(r.lowerBound &+ 4), 1024) where s &+ 12 <= r.upperBound {
            let size = b.u32(s), coverage = b.u32(s &+ 4), tuples = b.u32(s &+ 8), body = s &+ 12, end = min(s &+ size, r.upperBound)
            if size < 12 { break }
            budget &-= glyphCount / 8 &+ 64
            if budget < 0 { throw .tooComplex }
            // Values that vary with some axis are kept as they are at its default.
            func value(_ v: Int) -> Int { tuples == 0 ? v : b.i16(s &+ v) }
            var format = coverage & 0xFF, d: Draft?
            switch format {
            case 0:
                var pairs: [(Int, Int)] = []
                for i in 0..<b.fit(b.u32(body), body &+ 16, 6) {
                    let p = body &+ 16 &+ i &* 6
                    if let x = map[old: b.u16(p)], let y = map[old: b.u16(p &+ 2)] { pairs.append((x &<< 16 | y, value(b.i16(p &+ 4)))) }
                }
                if !pairs.isEmpty {
                    var x = Draft()
                    let log = Int.bitWidth &- 1 &- pairs.count.leadingZeroBitCount, search = 6 &<< log
                    x.u32(pairs.count); x.u32(search); x.u32(log); x.u32(pairs.count &* 6 &- search)
                    for p in pairs { x.u32(p.0); x.u16(p.1) }
                    d = x
                }
            case 1:
                guard let m = StateMachine(b, body: body, end: end, entrySize: 6, glyphCount: glyphCount) else { break }
                let values = body &+ b.u32(body &+ 16), stride = max(1, tuples) &* 2
                var lists = Draft(), number: [[Int]: Int] = [:]
                d = try m.write(b, glyphs, map, tail: 4, &budget, acts: { $0.a != 0xFFFF }) { e in
                    if e.a == 0xFFFF { return }
                    var list: [Int] = [], at = values &+ e.a &* 2
                    while list.count < 256, at &+ stride <= end { let v = b.i16(at); if v == -1 { break }; list.append(v); at &+= stride }
                    list.append(-1)
                    if let old = number[list] { e.a = old } else { e.a = lists.count / 2; number[list] = e.a; for v in list { lists.u16(v) } }
                }
                if let n = d?.count { d!.set32(n, at: 16); d!.bytes += lists.bytes }
            case 4:
                guard let m = StateMachine(b, body: body, end: end, entrySize: 6, glyphCount: glyphCount) else { break }
                let flags = b.u32(body &+ 16), type = flags &>> 30, data = body &+ flags & 0xFF_FFFF, each = type == 2 ? 8 : 4
                var lists = Draft(), number: [[Int]: Int] = [:]
                d = try m.write(b, glyphs, map, tail: 4, &budget, acts: { $0.a != 0xFFFF }) { e in
                    if e.a == 0xFFFF { return }
                    let at = data &+ e.a &* each
                    if at &+ each > end { e.a = 0xFFFF; return }
                    let list = (0..<each / 2).map { b.u16(at &+ $0 &* 2) }
                    if let old = number[list] { e.a = old } else { e.a = lists.count / each; number[list] = e.a; for v in list { lists.u16(v) } }
                }
                if d != nil {
                    if d!.count > 0xFF_FFFF { d = nil; break }
                    let n = d!.count
                    d!.set32(flags & ~0xFF_FFFF | n, at: 16)
                    d!.bytes += lists.bytes
                    if type == 1 { usesAnchors = true }
                }
            case 2, 6:
                let isIndex = format == 6, isLong = isIndex && b.u32(body) & 1 != 0, size = isLong ? 4 : 2
                let left = s &+ b.u32(body &+ (isIndex ? 8 : 4)), right = s &+ b.u32(body &+ (isIndex ? 12 : 8)), array = s &+ b.u32(body &+ (isIndex ? 16 : 12)), vector = s &+ b.u32(body &+ 20)
                (d, format) = try matrix(b, left, right, wide: isLong, new, glyphCount, &budget) { i in
                    let at = isIndex ? array &+ i &* size : array &+ i & ~1
                    if at &+ size > b.count { return 0 }
                    let v = isLong ? b.i32(at) : b.i16(at)
                    return tuples == 0 ? v : isIndex ? b.i16(vector &+ v) : b.i16(s &+ v)
                }
            default: break
            }
            if var d {
                while d.count & 3 != 0 { d.u8(0) }
                out.u32(d.count &+ 12); out.u32(coverage & ~0xFF | format); out.u32(0)
                out.bytes += d.bytes
                n &+= 1
            }
            s &+= size
        }
        var d = Draft()
        d.u16(2); d.u16(0); d.u32(n)
        return (d.bytes + out.bytes, usesAnchors)
    }

    /// Kerning by classes for the first and second glyph, with those that are the same put together.
    private static func matrix(
        _ b: borrowing FontBytes, _ left: Int, _ right: Int, wide: Bool, _ map: GlyphMap, _ glyphCount: Int, _ budget: inout Int, _ value: (Int) -> Int
    ) throws(FontError) -> (Draft?, Int) {
        func classes(_ at: Int) -> (list: [Int], of: [(glyph: Int, value: Int)]) {
            var all = [Int](repeating: 0, count: glyphCount), number = [0: 0], list = [0], of: [(glyph: Int, value: Int)] = []
            AppleLookup.forEach(b, at, wide: wide, glyphCount: glyphCount) { g, v in if g < glyphCount { all[g] = v } }
            for g in map.kept where all[Int(g)] != 0 {
                let v = all[Int(g)]
                if number[v] == nil { number[v] = list.count; list.append(v) }
                of.append((Int(map.new[Int(g)]), number[v]!))
            }
            return (list, of)
        }
        var rows = classes(left), columns = classes(right)
        budget &-= rows.list.count &* columns.list.count
        if budget < 0 { throw .tooComplex }
        /// Puts lines that are the same together. The first, for glyphs that aren't listed, stays the first.
        func merge(_ x: inout (list: [Int], of: [(glyph: Int, value: Int)]), _ line: (Int) -> [Int]) {
            var known: [[Int]: Int] = [:], new: [Int] = [], list: [Int] = []
            for v in x.list { let l = line(v); if let n = known[l] { new.append(n) } else { known[l] = list.count; new.append(list.count); list.append(v) } }
            x.list = list
            x.of = x.of.compactMap { new[$0.value] == 0 ? nil : ($0.glyph, new[$0.value]) }
        }
        merge(&rows) { r in columns.list.map { value(r &+ $0) } }
        merge(&columns) { c in rows.list.map { value($0 &+ c) } }
        let values = rows.list.flatMap { r in columns.list.map { value(r &+ $0) } }, width = columns.list.count
        if values.allSatisfy({ $0 == 0 }) { return (nil, 2) }
        let isShort = values.count &* 2 <= 0xFFFF && values.allSatisfy { Int16(exactly: $0) != nil }, unit = isShort ? 2 : 1
        let l = AppleLookup.write(rows.of.map { ($0.glyph, $0.value &* width &* unit) }, wide: !isShort, rest: { _ in 0 })
        let r = AppleLookup.write(columns.of.map { ($0.glyph, $0.value &* unit) }, wide: !isShort, rest: { _ in 0 })
        var d = Draft()
        if isShort { d.u32(width &* 2); d.u32(28); d.u32(28 &+ l.count); d.u32(28 &+ l.count &+ r.count) }
        else { d.u32(1); d.u16(rows.list.count); d.u16(width); d.u32(36); d.u32(36 &+ l.count); d.u32(36 &+ l.count &+ r.count); d.u32(0) }
        d.bytes += l.bytes; d.bytes += r.bytes
        for v in values { if isShort { d.u16(v) } else { d.u32(v) } }
        return (d, isShort ? 2 : 6)
    }

    /// `ankr`: points for attaching.
    static func anchors(_ b: borrowing FontBytes, _ r: Range<Int>, _ map: GlyphMap, glyphCount: Int) -> [UInt8]? {
        let data = r.lowerBound &+ b.u32(r.lowerBound &+ 8)
        var points = Draft(), places: [[UInt8]: Int] = [:], places2 = [Int](repeating: -1, count: glyphCount), list: [(glyph: Int, value: Int)] = []
        AppleLookup.forEach(b, r.lowerBound &+ b.u32(r.lowerBound &+ 4), glyphCount: glyphCount) { g, v in if g < glyphCount { places2[g] = v } }
        for g in map.kept where places2[Int(g)] >= 0 {
            let p = data &+ places2[Int(g)], n = b.fit(b.u32(p), p &+ 4, 4)
            var d = Draft()
            d.u32(n); d.copy(b, p &+ 4..<p &+ 4 &+ n &* 4)
            if let old = places[d.bytes] { list.append((Int(map.new[Int(g)]), old)); continue }
            guard points.count <= 0xFFFF else { continue }
            places[d.bytes] = points.count
            list.append((Int(map.new[Int(g)]), points.count))
            points.bytes += d.bytes
        }
        if list.isEmpty { return nil }
        let lookup = AppleLookup.write(list, rest: nil)
        var d = Draft()
        d.u32(0); d.u32(12); d.u32(12 &+ lookup.count)
        return d.bytes + lookup.bytes + points.bytes
    }

    /// `kern` version 1. Its subtables keep their form, as offsets in them have only 16 bits.
    static func writeOld(_ b: borrowing FontBytes, _ r: Range<Int>, _ map: GlyphMap) -> [UInt8]? {
        var p = r.lowerBound &+ 8, out = Draft(), count = 0
        for _ in 0..<min(b.u32(r.lowerBound &+ 4), 1024) where p &+ 8 <= r.upperBound {
            let size = b.u32(p), format = b.u8(p &+ 5), end = p &+ size
            if size < 16 || end > r.upperBound { break }
            defer { p = end }
            var d = Draft(), isUseful = false
            /// Glyphs keep their order, so what is left of a class table always fits where the old one was.
            func classes(_ at: Int, wide: Bool, _ d: inout Draft) {
                let first = b.u16(at), n = b.fit(b.u16(at &+ 2), at &+ 4, wide ? 2 : 1), unit = wide ? 2 : 1, place = at &- p
                guard at &+ 4 &+ n &* unit <= end else { return }
                var list: [(Int, Int)] = []
                for i in 0..<n {
                    let v = wide ? b.u16(at &+ 4 &+ i &* 2) : b.u8(at &+ 4 &+ i)
                    if let g = map[old: first &+ i], v != (wide ? 0 : 1) { list.append((g, v)) }
                }
                let start = list.first?.0 ?? 0, span = list.isEmpty ? 0 : list[list.count &- 1].0 &- start &+ 1
                d.set16(start, at: place); d.set16(span, at: place &+ 2)
                for i in 0..<span &* unit { d.bytes[place &+ 4 &+ i] = wide ? 0 : 1 }
                for (g, v) in list { if wide { d.set16(v, at: place &+ 4 &+ (g &- start) &* 2) } else { d.bytes[place &+ 4 &+ g &- start] = UInt8(v) } }
                if !list.isEmpty { isUseful = true }
            }
            switch format {
            case 0:
                d.copy(b, p..<p &+ 8)
                var pairs: [(Int, Int)] = []
                for i in 0..<min(b.u16(p &+ 8), (size &- 16) / 6) {
                    let q = p &+ 16 &+ i &* 6
                    if let x = map[old: b.u16(q)], let y = map[old: b.u16(q &+ 2)] { pairs.append((x &<< 16 | y, b.i16(q &+ 4))) }
                }
                isUseful = !pairs.isEmpty
                let log = pairs.isEmpty ? 0 : Int.bitWidth &- 1 &- pairs.count.leadingZeroBitCount, search = 6 &<< log
                d.u16(pairs.count); d.u16(search); d.u16(log); d.u16(pairs.count &* 6 &- search)
                for x in pairs { d.u32(x.0); d.u16(x.1) }
            case 1: d.copy(b, p..<end); classes(p &+ 8 &+ b.u16(p &+ 10), wide: false, &d)
            case 2:
                d.copy(b, p..<end)
                // Glyphs that aren't listed count as in the first class of either side.
                classes(p &+ b.u16(p &+ 10), wide: true, &d)
                let hasLeft = isUseful
                isUseful = false
                if b.u16(p &+ 12) != b.u16(p &+ 10) { classes(p &+ b.u16(p &+ 12), wide: true, &d) } else { isUseful = hasLeft }
                isUseful = isUseful || hasLeft
            case 3:
                let glyphs = b.u16(p &+ 8), values = b.u8(p &+ 10) &* 2, matrix = b.u8(p &+ 11) &* b.u8(p &+ 12), lists = p &+ 14 &+ values
                guard lists &+ glyphs &* 2 &+ matrix <= end else { continue }
                d.copy(b, p..<p &+ 8)
                let n = map.old.lastIndex { $0 >= 0 && Int($0) < glyphs }.map { $0 &+ 1 } ?? 0
                d.u16(n); d.copy(b, p &+ 10..<lists)
                for side in 0..<2 { for i in 0..<n { d.u8(map.old[i] < 0 ? 0 : b.u8(lists &+ side &* glyphs &+ Int(map.old[i]))) } }
                d.copy(b, lists &+ glyphs &* 2..<lists &+ glyphs &* 2 &+ matrix)
                isUseful = n > 0
            default: continue
            }
            if !isUseful {
                // Marks are treated in another way in fonts with machines, even if those do nothing.
                if format != 1 { continue }
                d = Draft()
                d.copy(b, p..<p &+ 8)
                for v in [4, 10, 14, 22, 26, 0, 0, 0, 0, 0, 0, 14, 0, 0] { d.u16(v) }
            }
            // Whether there is room for a value decides whether it counts, so machines keep their length.
            while format != 1, d.count & 3 != 0 { d.u8(0) }
            d.set32(d.count, at: 0)
            out.bytes += d.bytes; count &+= 1
        }
        if count == 0 { return nil }
        var d = Draft()
        d.u32(0x10000); d.u32(count)
        return d.bytes + out.bytes
    }

    /// The names that `feat` mentions.
    static func names(_ b: borrowing FontBytes, _ r: Range<Int>) -> [Int] {
        var out: [Int] = []
        for i in 0..<b.fit(b.u16(r.lowerBound &+ 4), r.lowerBound &+ 12, 12) {
            let p = r.lowerBound &+ 12 &+ i &* 12, list = r.lowerBound &+ b.u32(p &+ 4)
            out.append(b.u16(p &+ 10))
            for k in 0..<min(b.fit(b.u16(p &+ 2), list, 4), 1024) { out.append(b.u16(list &+ k &* 4 &+ 2)) }
        }
        return out
    }
}
