// FontSubsetter/SmallTables.swift
// Characters, axes, names, baselines, and the file around the tables.

import FontCore

package enum CharacterMapWriter {
    /// `map` is sorted by character.
    package static func write(_ map: [(scalar: UInt32, glyph: Int)], selectors: [(selector: Int, base: Int, glyph: Int?)], isSymbol: Bool) -> [UInt8] {
        let short = map.filter { $0.scalar < 0xFFFF }, hasLong = map.contains { $0.scalar > 0xFFFF }
        let four = segments(short), needsTwelve = hasLong || four == nil
        var tables: [(platform: Int, encoding: Int, data: Int)] = [], data: [[UInt8]] = []
        if let four { data.append(four); tables += isSymbol ? [(3, 0, 0)] : [(0, 3, 0), (3, 1, 0)] }
        if needsTwelve { data.append(groups(map)); tables += [(0, 4, data.count &- 1), (3, 10, data.count &- 1)] }
        if !selectors.isEmpty { data.append(sequences(selectors)); tables.append((0, 5, data.count &- 1)) }
        tables.sort { ($0.platform, $0.encoding) < ($1.platform, $1.encoding) }
        var d = Draft(), offsets: [Int] = [], at = 4 &+ tables.count &* 8
        for x in data { offsets.append(at); at &+= x.count }
        d.u16(0); d.u16(tables.count)
        for t in tables { d.u16(t.platform); d.u16(t.encoding); d.u32(offsets[t.data]) }
        for x in data { d.bytes += x }
        return d.bytes
    }

    /// Format 4, or `nil` if there are too many ranges for it.
    private static func segments(_ map: [(scalar: UInt32, glyph: Int)]) -> [UInt8]? {
        // Runs in which characters and glyphs go up together.
        var runs: [(first: Int, last: Int)] = []
        runs.reserveCapacity(min(map.count, 1024))
        for i in map.indices {
            if let r = runs.last, map[i].scalar == map[r.last].scalar &+ 1, map[i].glyph == map[r.last].glyph &+ 1 { runs[runs.count &- 1].last = i } else { runs.append((i, i)) }
        }
        // A range costs 8 bytes, and 2 more for each character if its glyphs are listed. Neighbours may share a listed range.
        // For what comes before each run: the best size, that with a listed range at the end, where that one and the last one start.
        struct Step { var best = 0, listed = 1 &<< 40, start = 0, from = 0, isListed = false }
        var steps: [Step] = [Step()]
        steps.reserveCapacity(runs.count &+ 1)
        for (k, r) in runs.enumerated() {
            let n = (r.last &- r.first &+ 1) &* 2, touches = k > 0 && map[r.first].scalar == map[r.first &- 1].scalar &+ 1
            let old = steps[k], alone = old.best &+ 8, new = alone &+ n, more = touches ? old.listed &+ n : .max
            var s = Step(best: 0, listed: min(more, new), start: more < new ? old.start : k)
            s.isListed = s.listed < alone
            s.best = min(alone, s.listed); s.from = s.isListed ? s.start : k
            steps.append(s)
        }
        var parts: [(first: Int, last: Int, listed: Bool)] = [], k = runs.count, listed = 0
        while k > 0 {
            let s = steps[k], p = (first: runs[s.from].first, last: runs[k &- 1].last, listed: s.isListed)
            parts.append(p); if p.listed { listed &+= p.last &- p.first &+ 1 }
            k = s.from
        }
        parts.reverse()
        let n = parts.count &+ 1, log = n.bitWidth &- 1 &- n.leadingZeroBitCount, search = 2 &<< log, length = 16 &+ (n &* 4 &+ listed) &* 2
        if length > 0xFFFF { return nil }
        var d = [UInt8](repeating: 0, count: length), ends = 14, starts = 16 &+ n &* 2, list = 16 &+ n &* 8
        for (i, v) in [4, length, 0, n &* 2, search, log, n &* 2 &- search].enumerated() { d.set16(v, at: i &* 2) }
        func put(_ end: Int, _ start: Int, _ delta: Int, _ offset: Int) {
            d.set16(end, at: ends); d.set16(start, at: starts); d.set16(delta, at: starts &+ n &* 2); d.set16(offset, at: starts &+ n &* 4)
            ends &+= 2; starts &+= 2
        }
        for p in parts {
            put(Int(map[p.last].scalar), Int(map[p.first].scalar), p.listed ? 0 : map[p.first].glyph &- Int(map[p.first].scalar), p.listed ? list &- starts &- n &* 4 : 0)
            if p.listed { for i in p.first...p.last { d.set16(map[i].glyph, at: list); list &+= 2 } }
        }
        put(0xFFFF, 0xFFFF, 1, 0)
        return d
    }

    private static func groups(_ map: [(scalar: UInt32, glyph: Int)]) -> [UInt8] {
        var list: [(Int, Int, Int)] = []
        for m in map {
            if let l = list.last, Int(m.scalar) == l.1 &+ 1, m.glyph == l.2 &+ l.1 &- l.0 &+ 1 { list[list.count &- 1].1 &+= 1 } else { list.append((Int(m.scalar), Int(m.scalar), m.glyph)) }
        }
        var d = Draft()
        d.u16(12); d.u16(0); d.u32(16 &+ list.count &* 12); d.u32(0); d.u32(list.count)
        for l in list { d.u32(l.0); d.u32(l.1); d.u32(l.2) }
        return d.bytes
    }

    private static func sequences(_ list: [(selector: Int, base: Int, glyph: Int?)]) -> [UInt8] {
        let list = list.sorted { ($0.selector, $0.base) < ($1.selector, $1.base) }
        var graph: [(Int, [UInt8], [UInt8])] = [], i = 0
        while i < list.count {
            let s = list[i].selector
            var usual: [(Int, Int)] = [], others = Draft(), n = 0
            while i < list.count, list[i].selector == s {
                let x = list[i]
                if let g = x.glyph { others.u24(x.base); others.u16(g); n &+= 1 }
                else if let l = usual.last, l.0 &+ l.1 &+ 1 == x.base, l.1 < 255 { usual[usual.count &- 1].1 &+= 1 } else { usual.append((x.base, 0)) }
                i &+= 1
            }
            var a = Draft(), b = Draft()
            if !usual.isEmpty { a.u32(usual.count); for u in usual { a.u24(u.0); a.u8(u.1) } }
            if n > 0 { b.u32(n); b.bytes += others.bytes }
            graph.append((s, a.bytes, b.bytes))
        }
        var d = Draft(), body: [UInt8] = []
        let start = 10 &+ graph.count &* 11
        func place(_ x: [UInt8]) -> Int { if x.isEmpty { return 0 }; defer { body += x }; return start &+ body.count }
        d.u16(14); d.u32(0); d.u32(graph.count)
        for g in graph { d.u24(g.0); d.u32(place(g.1)); d.u32(place(g.2)) }
        d.set32(start &+ body.count, at: 2)
        return d.bytes + body
    }
}

enum AxisTables {
    private static func fixed(_ v: Float) -> Int { Int((Double(v) * 65536).rounded()) }

    static func fvar(_ b: borrowing FontBytes, _ r: Range<Int>, _ limits: AxisLimits) -> (data: [UInt8], names: [Int]) {
        let at = r.lowerBound, axes = at &+ b.u16(at &+ 4), n = b.u16(at &+ 8), size = b.u16(at &+ 10), count = b.u16(at &+ 12), each = b.u16(at &+ 14)
        let kept = limits.kept.filter { $0 < n }, hasNames = each >= n &* 4 &+ 6
        var d = Draft(), names: [Int] = [], instances = Draft(), m = 0
        for i in 0..<count {
            let p = axes &+ n &* size &+ i &* each
            // An instance off the remaining part of the design space can't be shown any more.
            let isInside = limits.axes.indices.allSatisfy { a in
                let v = Float(b.i32(p &+ 4 &+ a &* 4)) / 65536, x = limits.axes[a]
                return !x.isChanged || v >= x.new.x && v <= x.new.z
            }
            if !isInside { continue }
            instances.u16(b.u16(p)); instances.u16(b.u16(p &+ 2))
            for a in kept { instances.u32(b.u32(p &+ 4 &+ a &* 4)) }
            names.append(b.u16(p))
            if hasNames { instances.u16(b.u16(p &+ 4 &+ n &* 4)); names.append(b.u16(p &+ 4 &+ n &* 4)) }
            m &+= 1
        }
        d.u32(0x10000); d.u16(16); d.u16(2); d.u16(kept.count); d.u16(20); d.u16(m); d.u16(kept.count &* 4 &+ (hasNames ? 6 : 4))
        for a in kept {
            let p = axes &+ a &* size, x = limits.axes[a]
            d.u32(b.u32(p))
            if !x.isChanged { d.copy(b, p &+ 4..<p &+ 16) } else { d.u32(fixed(x.new.x)); d.u32(fixed(x.new.y)); d.u32(fixed(x.new.z)) }
            // An axis with only one value may still be there for the glyphs' sake.
            d.u16(b.u16(p &+ 16) | (x.isChanged && x.new.x == x.new.z ? 1 : 0)); d.u16(b.u16(p &+ 18))
            names.append(b.u16(p &+ 18))
        }
        return (d.bytes + instances.bytes, names)
    }

    /// The bends of all axes. `limits` are on the scale that these bends lead to. `store` has what version 2 adds, from its first offset on.
    static func avar(_ b: borrowing FontBytes, _ r: Range<Int>?, _ limits: AxisLimits, second: [UInt8]? = nil) -> [UInt8]? {
        var p = r.map { $0.lowerBound &+ 8 } ?? 0, d = Draft(), isPlain = true
        let count = r.map { b.u16($0.lowerBound &+ 6) } ?? 0
        d.u32(second == nil ? 0x10000 : 0x20000); d.u16(0); d.u16(limits.kept.count)
        for i in limits.axes.indices {
            let n = i < count ? b.u16(p) : 0, first = p &+ 2, x = limits.axes[i]
            if i < count { p = first &+ n &* 4 }
            if x.isPinned { continue }
            var pairs: [(Int, Int)] = []
            func add(_ from: Float, _ to: Float) {
                let user = from < 0 ? x.old.y + from * (x.old.y - x.old.x) : x.old.y + from * (x.old.z - x.old.y)
                if user <= x.new.x || user >= x.new.z || user == x.new.y { return }
                let new = user < x.new.y ? (user - x.new.y) / (x.new.y - x.new.x) : (user - x.new.y) / (x.new.z - x.new.y)
                pairs.append((VariationRegions.fixed(new), VariationRegions.fixed(limits.rescale(to, x))))
            }
            for k in 0..<n {
                let from = b.i16(first &+ k &* 4), to = b.i16(first &+ k &* 4 &+ 2)
                if x.isChanged { add(Float(from) / 16384, Float(to) / 16384) } else { pairs.append((from, to)) }
            }
            if x.isChanged {
                // The old scale has a bend at its default.
                if !(0..<n).contains(where: { b.i16(first &+ $0 &* 4) == 0 }) { add(0, 0) }
                pairs = ([(-16384, -16384), (0, 0), (16384, 16384)] + pairs).sorted { $0.0 < $1.0 }
            }
            if pairs.contains(where: { $0.0 != $0.1 }) { isPlain = false }
            d.u16(pairs.count)
            for q in pairs { d.u16(q.0); d.u16(q.1) }
        }
        guard let second else { return isPlain ? nil : d.bytes }
        d.u32(0); d.u32(d.count &+ 4)
        return d.bytes + second
    }

    static func stat(_ b: borrowing FontBytes, _ r: Range<Int>, _ limits: AxisLimits) -> (data: [UInt8], names: [Int]) {
        let at = r.lowerBound, size = b.u16(at &+ 4), axes = at &+ b.u32(at &+ 8), n = b.fit(b.u16(at &+ 6), axes, max(1, size)), list = at &+ b.u32(at &+ 14), count = b.fit(b.u16(at &+ 12), list, 2)
        // Offsets have 16 bits.
        var room = 0xFFFF
        var names = [b.u16(at &+ 18)], values: [[UInt8]] = []
        for i in 0..<n { names.append(b.u16(axes &+ i &* size &+ 4)) }
        func fits(_ axis: Int, _ value: Int) -> Bool {
            let tag = Tag(rawValue: UInt32(truncatingIfNeeded: b.u32(axes &+ axis &* size))), v = Float(value) / 65536
            guard let x = limits.axes.first(where: { $0.tag == tag }), x.isChanged else { return true }
            return v >= x.new.x && v <= x.new.z
        }
        for i in 0..<count {
            let p = list &+ b.u16(list &+ i &* 2), format = b.u16(p), length: Int
            switch format {
            case 1: length = 12
            case 2: length = 20
            case 3: length = 16
            case 4 where b.u16(p &+ 2) <= limits.axes.count: length = 8 &+ b.u16(p &+ 2) &* 6
            default: continue
            }
            if format == 4 {
                if !(0..<b.u16(p &+ 2)).allSatisfy({ fits(b.u16(p &+ 8 &+ $0 &* 6), b.i32(p &+ 10 &+ $0 &* 6)) }) { continue }
            } else if !fits(b.u16(p &+ 2), b.i32(p &+ 8)) { continue }
            guard p &+ length <= r.upperBound, length &+ 2 <= room else { continue }
            room &-= length &+ 2
            names.append(b.u16(p &+ 6))
            var d = Draft()
            d.copy(b, p..<p &+ length)
            values.append(d.bytes)
        }
        var d = Draft()
        d.u16(1); d.u16(max(1, b.u16(at &+ 2))); d.u16(size); d.u16(n); d.u32(n == 0 ? 0 : 20); d.u16(values.count)
        d.u32(values.isEmpty ? 0 : 20 &+ n &* size); d.u16(b.u16(at &+ 2) == 0 ? 2 : b.u16(at &+ 18))
        d.copy(b, axes..<axes &+ n &* size)
        var o = values.count &* 2
        for v in values { d.u16(o); o &+= v.count }
        for v in values { d.bytes += v }
        return (d.bytes, names)
    }
}

enum NameSubsetter {
    static func write(_ b: borrowing FontBytes, _ r: Range<Int>, all: Bool, also: Set<Int>) -> [UInt8] {
        struct Record { var platform: Int, encoding: Int, language: Int, id: Int; var text: Range<Int> }
        let at = r.lowerBound, storage = at &+ b.u16(at &+ 4)
        // 0 to 6, 16, 17, 21, 22 and 25.
        let essential = 0x263_007F
        var records: [Record] = []
        for i in 0..<b.u16(at &+ 2) {
            let p = at &+ 6 &+ i &* 12, start = storage &+ b.u16(p &+ 10), x = Record(platform: b.u16(p), encoding: b.u16(p &+ 2), language: b.u16(p &+ 4), id: b.u16(p &+ 6), text: start..<start &+ b.u16(p &+ 8))
            guard x.text.upperBound <= r.upperBound else { continue }
            // Names above 255 belong to features, axes and palettes, which may be gone.
            if also.contains(x.id) || (all ? x.id < 256 : x.id < 32 && essential &>> x.id & 1 != 0) { records.append(x) }
        }
        if !all {
            // American English if there is any, in Unicode.
            if records.contains(where: { $0.platform == 3 }) { records = records.filter { $0.platform == 3 } }
            if records.contains(where: { $0.language == 0x409 }) { records = records.filter { x in x.language == 0x409 || !records.contains { $0.id == x.id && $0.language == 0x409 } } }
        } else {
            // Names in languages that a table lists by tag aren't worth that table.
            records = records.filter { $0.language < 0x8000 }
        }
        var d = Draft(), text: [UInt8] = [], places = PlaceMap()
        d.u16(0); d.u16(records.count); d.u16(6 &+ records.count &* 12)
        for x in records {
            let n = x.text.count
            var hash: UInt64 = UInt64(n), place = text.count
            for i in x.text { hash = (hash ^ UInt64(b.u8(i))) &* 0x100_0000_01B3 }
            let key = Int(truncatingIfNeeded: (hash ^ hash &>> 32) & 0x7FFF_FFFF)
            if let old = places[key].map({ Int($0) }), old &+ n <= text.count, (0..<n).allSatisfy({ Int(text[old &+ $0]) == b.u8(x.text.lowerBound &+ $0) }) { place = old } else { places[key] = Int32(place); text.append(b, x.text) }
            d.u16(x.platform); d.u16(x.encoding); d.u16(x.language); d.u16(x.id); d.u16(n); d.u16(place)
        }
        return d.bytes + text
    }
}

/// Where lines of text in different scripts align.
enum BaseSubsetter {
    static func write(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap, _ limits: AxisLimits) -> [UInt8]? {
        typealias ID = TableGraph.ID
        let at = r.lowerBound, store = b.u16(at &+ 2) >= 1 ? b.u32(at &+ 8) : 0
        var w = LayoutWriter(glyphs: glyphs, isGPOS: true, keepsHints: true, variations: VariationRows(b, store: store > 0 ? at &+ store : 0, limits))
        func coordinate(_ p: Int, _ w: inout LayoutWriter) -> ID {
            var d = Draft()
            let v = b.i16(p &+ 2)
            switch b.u16(p) {
            case 2:
                if let g = glyphs[old: b.u16(p &+ 4)] { d.u16(2); d.u16(v); d.u16(g); d.u16(b.u16(p &+ 6)) } else { d.u16(1); d.u16(v) }
            case 3:
                let (id, shift) = b.u16(p &+ 4) == 0 ? (nil, 0) : w.device(b, p &+ b.u16(p &+ 4))
                d.u16(id == nil ? 1 : 3); d.u16(v &+ shift)
                if let id { d.link(id) }
            default: d.u16(1); d.u16(v)
            }
            return w.graph.add(d)
        }
        var budget = 100_000
        func limitsOf(_ p: Int, _ w: inout LayoutWriter) -> ID {
            var d = Draft()
            let n = min(b.fit(b.u16(p &+ 4), p &+ 6, 8), budget)
            budget &-= n &+ 1
            if n < 0 { return w.graph.add(d) }
            func link(_ q: Int, _ d: inout Draft, _ w: inout LayoutWriter) { d.link(b.u16(q) == 0 ? nil : coordinate(p &+ b.u16(q), &w)) }
            link(p, &d, &w); link(p &+ 2, &d, &w)
            d.u16(n)
            for i in 0..<n { let q = p &+ 6 &+ i &* 8; d.u32(b.u32(q)); link(q &+ 4, &d, &w); link(q &+ 6, &d, &w) }
            return w.graph.add(d)
        }
        func axis(_ p: Int, _ w: inout LayoutWriter) -> ID {
            var tags: ID?
            if b.u16(p) != 0 { let q = p &+ b.u16(p); var t = Draft(); t.copy(b, q..<q &+ 2 &+ b.u16(q) &* 4); tags = w.graph.add(t) }
            let list = p &+ b.u16(p &+ 2)
            var scripts = Draft()
            let n = b.fit(b.u16(list), list &+ 2, 6)
            scripts.u16(n)
            for i in 0..<n where budget > 0 {
                let q = list &+ 2 &+ i &* 6, s = list &+ b.u16(q &+ 4)
                var d = Draft(), values: ID?
                if b.u16(s) != 0 {
                    let v = s &+ b.u16(s)
                    var e = Draft()
                    e.u16(b.u16(v)); e.u16(b.u16(v &+ 2))
                    for k in 0..<b.u16(v &+ 2) { e.link(coordinate(v &+ b.u16(v &+ 4 &+ k &* 2), &w)) }
                    values = w.graph.add(e)
                }
                d.link(values); d.link(b.u16(s &+ 2) == 0 ? nil : limitsOf(s &+ b.u16(s &+ 2), &w)); d.u16(b.u16(s &+ 4))
                for k in 0..<b.u16(s &+ 4) where budget > 0 { let l = s &+ 6 &+ k &* 6; d.u32(b.u32(l)); d.link(limitsOf(s &+ b.u16(l &+ 4), &w)) }
                scripts.u32(b.u32(q)); scripts.link(w.graph.add(d))
            }
            var d = Draft()
            d.link(tags); d.link(w.graph.add(scripts))
            return w.graph.add(d)
        }
        let horizontal = b.u16(at &+ 4) == 0 ? nil : axis(at &+ b.u16(at &+ 4), &w), vertical = b.u16(at &+ 6) == 0 ? nil : axis(at &+ b.u16(at &+ 6), &w)
        let rows = w.variations.write(&w.graph)
        var d = Draft()
        d.u16(1); d.u16(rows == nil ? 0 : 1); d.link(horizontal); d.link(vertical)
        if let rows { d.link(rows, width: 4) }
        return w.graph.pack(d)
    }
}

/// Constants for formulas, and the bigger forms of brackets and the like.
enum MathSubsetter {
    /// Adds larger variants and the parts of which even larger ones are built.
    static func close(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: inout Bits) {
        let at = r.lowerBound, v = at &+ b.u16(at &+ 8)
        guard v != at else { return }
        var hasMore = true
        while hasMore {
            hasMore = false
            forEachConstruction(b, v) { _, g, p in
                guard glyphs.contains(g) else { return }
                for i in 0..<b.u16(p &+ 2) { if glyphs.insert(b.u16(p &+ 4 &+ i &* 4)) { hasMore = true } }
                if b.u16(p) != 0 { let a = p &+ b.u16(p); for i in 0..<b.u16(a &+ 4) { if glyphs.insert(b.u16(a &+ 6 &+ i &* 10)) { hasMore = true } } }
            }
        }
    }
    private static func forEachConstruction(_ b: borrowing FontBytes, _ v: Int, _ body: (_ side: Int, _ glyph: Int, _ at: Int) -> Void) {
        let n = b.u16(v &+ 6)
        for (side, field, first, count) in [(0, 2, 0, n), (1, 4, n, b.u16(v &+ 8))] where b.u16(v &+ field) != 0 {
            forEachCovered(b, v &+ b.u16(v &+ field)) { g, i in if i < count { body(side, g, v &+ b.u16(v &+ 10 &+ (first &+ i) &* 2)) } }
        }
    }

    static func write(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap, keepsHints: Bool, _ variations: inout VariationRows) -> [UInt8]? {
        typealias ID = TableGraph.ID
        let at = r.lowerBound
        var w = LayoutWriter(glyphs: glyphs, isGPOS: true, keepsHints: keepsHints, variations: variations)
        defer { variations = w.variations }
        func value(_ p: Int, base: Int, _ d: inout Draft, _ w: inout LayoutWriter) {
            let (id, shift) = b.u16(p &+ 2) == 0 ? (nil, 0) : w.device(b, base &+ b.u16(p &+ 2))
            d.u16(b.i16(p) &+ shift); d.link(id)
        }
        /// Something for each covered glyph.
        func list(_ p: Int, _ w: inout LayoutWriter, _ body: (_ index: Int, _ d: inout Draft, _ w: inout LayoutWriter) -> Void) -> ID? {
            var found: [(Int, Int)] = []
            forEachCovered(b, p &+ b.u16(p)) { g, i in if let n = glyphs[old: g], i < b.u16(p &+ 2) { found.append((n, i)) } }
            if found.isEmpty { return nil }
            found.sort { $0.0 < $1.0 }
            var d = Draft()
            d.link(w.graph.add(coverage(found.map { $0.0 }))); d.u16(found.count)
            for f in found { body(f.1, &d, &w) }
            return w.graph.add(d)
        }
        var constants: ID?
        if b.u16(at &+ 4) != 0 {
            let p = at &+ b.u16(at &+ 4)
            var d = Draft()
            d.copy(b, p..<p &+ 8)
            for i in 0..<51 { value(p &+ 8 &+ i &* 4, base: p, &d, &w) }
            d.u16(b.u16(p &+ 212))
            constants = w.graph.add(d)
        }
        var info: ID?
        if b.u16(at &+ 6) != 0 {
            let p = at &+ b.u16(at &+ 6)
            var links: [ID?] = []
            for k in 0..<2 {
                let q = p &+ b.u16(p &+ k &* 2)
                links.append(q == p ? nil : list(q, &w) { i, d, w in value(q &+ 4 &+ i &* 4, base: q, &d, &w) })
            }
            var shapes: [Int] = []
            if b.u16(p &+ 4) != 0 { forEachCovered(b, p &+ b.u16(p &+ 4)) { g, _ in if let n = glyphs[old: g] { shapes.append(n) } } }
            links.append(shapes.isEmpty ? nil : w.graph.add(coverage(shapes.sorted())))
            let q = p &+ b.u16(p &+ 6)
            links.append(q == p ? nil : list(q, &w) { i, d, w in
                for k in 0..<4 {
                    let o = b.u16(q &+ 4 &+ i &* 8 &+ k &* 2)
                    if o == 0 { d.u16(0); continue }
                    let t = q &+ o, n = b.u16(t)
                    var e = Draft()
                    e.u16(n)
                    for x in 0..<n &* 2 &+ 1 { value(t &+ 2 &+ x &* 4, base: t, &e, &w) }
                    d.link(w.graph.add(e))
                }
            })
            if links.contains(where: { $0 != nil }) { var d = Draft(); for l in links { d.link(l) }; info = w.graph.add(d) }
        }
        var variants: ID?
        if b.u16(at &+ 8) != 0 {
            let v = at &+ b.u16(at &+ 8)
            var sides: [[(Int, Int)]] = [[], []]
            forEachConstruction(b, v) { side, g, p in if let n = glyphs[old: g] { sides[side].append((n, p)) } }
            var d = Draft(), links: [ID] = []
            d.u16(b.u16(v))
            for s in 0..<2 {
                sides[s].sort { $0.0 < $1.0 }
                d.link(sides[s].isEmpty ? nil : w.graph.add(coverage(sides[s].map { $0.0 })))
                for (_, p) in sides[s] {
                    var e = Draft(), assembly: ID?
                    if b.u16(p) != 0 {
                        let a = p &+ b.u16(p)
                        var x = Draft()
                        value(a, base: a, &x, &w)
                        x.u16(b.u16(a &+ 4))
                        for i in 0..<b.u16(a &+ 4) { let q = a &+ 6 &+ i &* 10; x.u16(glyphs[old: b.u16(q)] ?? 0); x.copy(b, q &+ 2..<q &+ 10) }
                        assembly = w.graph.add(x)
                    }
                    e.link(assembly); e.u16(b.u16(p &+ 2))
                    for i in 0..<b.u16(p &+ 2) { e.u16(glyphs[old: b.u16(p &+ 4 &+ i &* 4)] ?? 0); e.u16(b.u16(p &+ 6 &+ i &* 4)) }
                    links.append(w.graph.add(e))
                }
            }
            d.u16(sides[0].count); d.u16(sides[1].count)
            for l in links { d.link(l) }
            if !links.isEmpty { variants = w.graph.add(d) }
        }
        var d = Draft()
        d.u32(0x10000); d.link(constants); d.link(info); d.link(variants)
        return w.graph.pack(d)
    }
}
