// FontSubsetter/CompositeSubsetter.swift
// Glyphs made of other glyphs: `VARC`, and Apple's `hvgl` with `hvpm`.

import FontCore
import FontParser

/// Keeps the records of `VARC` that are needed, and of all that they refer to only what they use.
struct CompositeSubsetter {
    private let table: VariableComposites
    /// Damaged tables can mention the same bytes over and over.
    private var budget: Int
    private let limit: Int
    /// Rows of the variation store: first those that are used, then their new numbers.
    private var rows: [Int: Int] = [:]
    private var isCounting = true
    private var conditions: [Int: Int] = [:], lists: [Int: Int] = [:]
    /// For a design space that has changed.
    private var moves: ComponentMoves?

    init?(_ b: borrowing FontBytes, _ range: Range<Int>) {
        guard let t = VariableComposites(b, range) else { return nil }
        table = t
        limit = max(1 << 20, range.count &* 8)
        budget = limit
    }

    /// The axes that some part sets, whatever the font is set to.
    static func axes(_ t: VariableComposites, _ b: borrowing FontBytes) -> Set<Int> {
        var out = Set<Int>(), budget = 1 << 20, i = 0
        while budget > 0, t.axisLists.range(b, i) != nil { let list = t.axes(inList: i, b); budget &-= 8 &+ list.count; out.formUnion(list.filter { $0 >= 0 && $0 < 4096 }); i &+= 1 }
        return out
    }

    /// Adds everything that the glyphs are made of.
    mutating func close(_ b: borrowing FontBytes, _ glyphs: inout Bits, count: Int) throws(FontError) {
        var next = glyphs.elements
        while let g = next.popLast() {
            guard let i = table.index(of: g, b), let record = table.records.range(b, i) else { continue }
            var at = record.lowerBound
            while at < record.upperBound, let c = table.fields(b, &at, record.upperBound) {
                try spend(8 &+ c.axisCount / 8)
                if c.glyph < count, glyphs.insert(c.glyph) { next.append(c.glyph) }
            }
        }
        budget = limit
    }

    private mutating func spend(_ n: Int) throws(FontError) {
        budget &-= n
        if budget < 0 { throw .tooComplex }
    }

    mutating func write(_ b: borrowing FontBytes, _ glyphs: GlyphMap, _ limits: AxisLimits) throws(FontError) -> [UInt8]? {
        if !limits.isUntouched { moves = ComponentMoves(table, b, limits) }
        var covered: [Int] = [], records: [Range<Int>] = []
        for g in glyphs.kept {
            guard let i = table.index(of: Int(g), b) else { continue }
            covered.append(Int(glyphs.new[Int(g)]))
            records.append(table.records.range(b, i) ?? 0..<0)
        }
        if covered.isEmpty { return nil }
        // Once to see what is used, and once more when the numbers are known.
        for r in records { _ = try record(b, r, glyphs) }
        for c in conditions.keys { _ = try condition(b, table.condition(c, b), depth: 0) }
        let used = rows.keys.sorted()
        var outer = -1, inner = 0, groups: [(old: Int, rows: [Int])] = []
        for r in used {
            if r &>> 16 != outer { outer = r &>> 16; inner = 0; groups.append((outer, [])) }
            rows[r] = (groups.count &- 1) &<< 16 | inner
            groups[groups.count &- 1].rows.append(r & 0xFFFF)
            inner &+= 1
        }
        let oldConditions = conditions.keys.sorted(), oldLists = lists.keys.sorted()
        for (n, c) in oldConditions.enumerated() { conditions[c] = n }
        for (n, l) in oldLists.enumerated() { lists[l] = n }
        isCounting = false
        moves?.number()

        var parts: [[UInt8]] = [coverage(covered).bytes, moves != nil ? moves!.store() : try store(b, groups), [], [], []]
        if !oldConditions.isEmpty {
            var d = Draft(), bodies: [UInt8] = []
            d.u32(oldConditions.count)
            for c in oldConditions {
                let body = try condition(b, table.condition(c, b), depth: 0)
                d.u32(body.isEmpty ? 0 : 4 &+ oldConditions.count &* 4 &+ bodies.count)
                bodies += body
            }
            parts[2] = d.bytes + bodies
        }
        if !oldLists.isEmpty { parts[3] = CFFWriter.index(oldLists.map { l in moves != nil ? moves!.axisList(l, b) : table.axisLists.range(b, l).map { Self.bytes(b, $0) } ?? [] }, wide: true) }
        var written: [[UInt8]] = []
        for r in records { written.append(try record(b, r, glyphs)) }
        parts[4] = CFFWriter.index(written, wide: true)

        var d = Draft(), at = 24
        d.u16(1); d.u16(0)
        for p in parts { d.u32(p.isEmpty ? 0 : at); at &+= p.count }
        d.bytes.reserveCapacity(at)
        for p in parts { d.bytes += p }
        return d.bytes
    }

    private mutating func row(_ b: borrowing FontBytes, _ v: Int) -> Int {
        if v == 0xFFFF_FFFF { return v }
        if isCounting { if table.hasRow(v, b) { rows[v] = 0 }; return v }
        return rows[v] ?? 0xFFFF_FFFF
    }

    private mutating func record(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap) throws(FontError) -> [UInt8] {
        try spend(r.count)
        var d = Draft(), at = r.lowerBound
        while at < r.upperBound, let c = table.fields(b, &at, r.upperBound) {
            // Nothing is drawn for a glyph that doesn't exist.
            guard let glyph = glyphs[old: c.glyph] else { continue }
            var flags = c.flags & ~(1 << 12), condition: Int?
            // A condition that doesn't exist counts as met.
            if let k = c.condition, table.hasCondition(k, b) {
                if isCounting { conditions[k] = 0 }
                condition = conditions[k]
            } else { flags &= ~(1 << 7) }
            if moves != nil {
                var axisValues: [Int] = [], valueRow: Int?, transformRow: Int?
                if let l = c.axes { (axisValues, valueRow) = try moves!.values(b, table.numbers(in: c.values, b, limit: c.axisCount), row: c.valueRow, list: l, isCounting, &budget) }
                let fields = (c.flags & 0b110_1111_0111_0000).nonzeroBitCount
                var transform = (0..<fields).map { b.i16(c.rest.lowerBound &+ $0 &* 2) }
                (transform, transformRow) = try moves!.values(b, transform, row: c.transformRow, list: nil, isCounting, &budget)
                flags &= ~0b1100
                if valueRow != nil { flags |= 0b100 }
                if transformRow != nil { flags |= 0b1000 }
                CompositeFormat.number(flags, &d)
                d.u16(glyph)
                if let condition { CompositeFormat.number(condition, &d) }
                if let l = c.axes { if isCounting { lists[l] = 0 }; CompositeFormat.number(lists[l] ?? 0, &d); CompositeFormat.pack(axisValues, &d) }
                if let valueRow { CompositeFormat.number(valueRow, &d) }
                if let transformRow { CompositeFormat.number(transformRow, &d) }
                for v in transform { d.u16(v) }
                d.copy(b, c.rest.lowerBound &+ fields &* 2..<c.rest.upperBound)
                continue
            }
            CompositeFormat.number(flags, &d)
            d.u16(glyph)
            if let condition { CompositeFormat.number(condition, &d) }
            if let l = c.axes { if isCounting { lists[l] = 0 }; CompositeFormat.number(lists[l] ?? 0, &d) }
            d.copy(b, c.values)
            if let v = c.valueRow { CompositeFormat.number(row(b, v), &d) }
            if let v = c.transformRow { CompositeFormat.number(row(b, v), &d) }
            d.copy(b, c.rest)
        }
        return d.bytes
    }

    private mutating func condition(_ b: borrowing FontBytes, _ at: Int, depth: Int) throws(FontError) -> [UInt8] {
        try spend(16)
        var d = Draft()
        if at == 0 { return [] }
        let format = b.u16(at)
        switch format {
        case 1 where moves != nil:
            switch moves!.limits.condition(b.u16(at &+ 2), b.i16(at &+ 4), b.i16(at &+ 6)) {
            case .always: return []
            case .never: d.u16(1); d.u16(0); d.u16(1); d.u16(-1)
            case .range(let r): d.u16(1); d.u16(moves!.number(ofAxis: b.u16(at &+ 2))); d.u16(r.lowerBound); d.u16(r.upperBound)
            }
        case 1: d.copy(b, at..<at &+ 8)
        case 2 where moves != nil:
            let (v, r) = try moves!.values(b, [b.i16(at &+ 2)], row: b.u32(at &+ 4), list: nil, isCounting, &budget)
            d.u16(2); d.u16(v[0]); d.u32(r ?? 0xFFFF_FFFF)
        case 2: d.copy(b, at..<at &+ 4); d.u32(row(b, b.u32(at &+ 4)))
        case 3...5 where depth < 15:
            let isList = format != 5, count = isList ? b.u8(at &+ 2) : 1, first = isList ? 3 : 2
            d.u16(format)
            if isList { d.u8(count) }
            var bodies: [UInt8] = []
            for i in 0..<count {
                let p = at &+ first &+ i &* 3, o = b.u8(p) &<< 16 | b.u16(p &+ 1)
                let body = o == 0 ? [] : try condition(b, at &+ o, depth: depth &+ 1)
                d.u24(body.isEmpty ? 0 : first &+ count &* 3 &+ bodies.count)
                bodies += body
            }
            try spend(bodies.count)
            guard bodies.count < 0xFF_0000 else { throw .tooComplex }
            d.bytes += bodies
        // Never met.
        default: d.u16(1); d.u16(0); d.u16(1); d.u16(-1)
        }
        return d.bytes
    }

    private mutating func store(_ b: borrowing FontBytes, _ groups: [(old: Int, rows: [Int])]) throws(FontError) -> [UInt8] {
        if groups.isEmpty { return [] }
        let store = table.store, regions = store &+ b.u32(store &+ 2), regionCount = b.u32(regions)
        var numbers: [Int: Int] = [:], used: [Int] = [], datas: [[UInt8]] = []
        for g in groups {
            let data = store &+ b.u32(store &+ 8 &+ g.old &* 4), columns = b.fit(b.u16(data &+ 1), data &+ 3, 2)
            var d = Draft()
            d.u8(1); d.u16(columns)
            for i in 0..<columns {
                let r = b.u16(data &+ 3 &+ i &* 2)
                if numbers[r] == nil { numbers[r] = used.count; used.append(r) }
                d.u16(numbers[r]!)
            }
            d.u32(7 &+ columns &* 2)
            let list = CFFIndex(b, data &+ b.u32(data &+ 3 &+ columns &* 2), wide: true)
            var rows: [[UInt8]] = []
            for r in g.rows { let bytes = list.range(b, r) ?? 0..<0; try spend(bytes.count); rows.append(Self.bytes(b, bytes)) }
            datas.append(d.bytes + CFFWriter.index(rows, wide: true))
        }
        var list = Draft(), bodies = Draft()
        list.u32(used.count)
        for r in used {
            list.u32(4 &+ used.count &* 4 &+ bodies.count)
            // A region that doesn't exist never applies. Neither does one with an axis that doesn't exist.
            guard r < regionCount else { bodies.u16(1); bodies.u32(6); for v in [0xFFFF, 1, 2, 3] { bodies.u16(v) }; continue }
            let at = regions &+ b.u32(regions &+ 4 &+ r &* 4), axes = b.fit(b.u16(at), at &+ 2, 4)
            try spend(axes &* 12)
            bodies.u16(axes)
            for i in 0..<axes { bodies.u32(2 &+ axes &* 4 &+ i &* 8) }
            for i in 0..<axes { let p = at &+ b.u32(at &+ 2 &+ i &* 4); bodies.copy(b, p..<p &+ 8) }
        }
        var d = Draft(), at = 8 &+ datas.count &* 4
        d.u16(1); d.u32(at); d.u16(datas.count)
        at &+= list.count &+ bodies.count
        for x in datas { d.u32(at); at &+= x.count }
        d.bytes += list.bytes; d.bytes += bodies.bytes
        for x in datas { d.bytes += x }
        return d.bytes
    }

    private static func bytes(_ b: borrowing FontBytes, _ r: Range<Int>) -> [UInt8] { var d = Draft(); d.copy(b, r); return d.bytes }
}

/// How numbers are written in `VARC`.
package enum CompositeFormat {
    /// Numbers in runs that share a size.
    package static func pack(_ values: [Int], _ d: inout Draft) {
        func size(_ v: Int) -> Int { v == 0 ? 0 : Int8(exactly: v) != nil ? 1 : Int16(exactly: v) != nil ? 2 : 4 }
        var i = 0
        while i < values.count {
            let s = size(values[i])
            var n = 1
            while n < 64, i &+ n < values.count, size(values[i &+ n]) == s { n &+= 1 }
            d.u8((s == 0 ? 0x80 : s == 1 ? 0 : s == 2 ? 0x40 : 0xC0) | (n &- 1))
            for k in i..<i &+ n { if s == 1 { d.u8(values[k]) } else if s == 2 { d.u16(values[k]) } else if s == 4 { d.u32(values[k]) } }
            i &+= n
        }
    }

    /// A number of one to five bytes. The first bits say how many.
    package static func number(_ v: Int, _ d: inout Draft) {
        let more = v < 0x80 ? 0 : v < 0x4000 ? 1 : v < 0x20_0000 ? 2 : v < 0x1000_0000 ? 3 : 4
        d.u8(more == 4 ? 0xF0 : (0xFF00 &>> more) & 0xFF | v &>> (more &* 8))
        for k in (0..<more).reversed() { d.u8(v &>> (k &* 8)) }
    }

    /// A store of rows with several numbers for each region. Of `regions` only those that are used are written.
    package static func store(_ groups: [(regions: [Int], rows: [[Int]])], _ regions: [[Tent]]) -> [UInt8] {
        if groups.isEmpty { return [] }
        var numbers = [Int](repeating: -1, count: regions.count), used: [Int] = [], datas: [[UInt8]] = []
        for g in groups {
            var d = Draft()
            d.u8(1); d.u16(g.regions.count)
            for r in g.regions { if numbers[r] < 0 { numbers[r] = used.count; used.append(r) }; d.u16(numbers[r]) }
            d.u32(7 &+ g.regions.count &* 2)
            datas.append(d.bytes + CFFWriter.index(g.rows.map { var x = Draft(); pack($0, &x); return x.bytes }, wide: true))
        }
        var list = Draft(), bodies = Draft()
        list.u32(used.count)
        for r in used {
            list.u32(4 &+ used.count &* 4 &+ bodies.count)
            let axes = regions[r].indices.filter { !regions[r][$0].isEverywhere }
            bodies.u16(axes.count)
            for i in axes.indices { bodies.u32(2 &+ axes.count &* 4 &+ i &* 8) }
            for a in axes { let t = regions[r][a]; bodies.u16(a); for v in [t.start, t.peak, t.end] { bodies.u16(Int((v * 16384).rounded())) } }
        }
        var d = Draft(), at = 8 &+ datas.count &* 4
        d.u16(1); d.u32(at); d.u16(datas.count)
        at &+= list.count &+ bodies.count
        for x in datas { d.u32(at); at &+= x.count }
        d.bytes += list.bytes; d.bytes += bodies.bytes
        for x in datas { d.bytes += x }
        return d.bytes
    }
}

/// What parts of glyphs vary by, in a design space that has changed.
private struct ComponentMoves {
    let limits: AxisLimits
    private let table: VariableComposites
    /// A row of the source. As the values of axes have scales of their own now, there is one for each list of axes that it is used with.
    private struct Use: Hashable { var row: Int, list: Int }
    private struct Row {
        var regions: [Int]; var values: [Int]; var shift: [Double]; var index = -1
        /// Regions for which nothing changes go.
        mutating func dropZeros(_ count: Int) {
            for i in regions.indices.reversed() where values[i &* count..<(i &+ 1) &* count].allSatisfy({ $0 == 0 }) {
                regions.remove(at: i)
                values.removeSubrange(i &* count..<(i &+ 1) &* count)
            }
        }
    }
    private var numbers: [Use: Int] = [:], rows: [Row] = []
    /// What becomes of each region of the source: factors and new regions, or -1 for the default.
    private var parts: [Int: [(scale: Float, region: Int)]] = [:]
    private var regions: [[Tent]] = [], regionNumbers: [[Tent]: Int] = [:]
    private var groups: [(regions: [Int], rows: [Int])] = []
    private var axisNumbers: [Int]

    init(_ table: VariableComposites, _ b: borrowing FontBytes, _ limits: AxisLimits) {
        self.table = table; self.limits = limits
        axisNumbers = Array(repeating: 0, count: limits.axes.count)
        for (n, a) in limits.kept.enumerated() { axisNumbers[a] = n }
    }

    /// Values have up to 32 bits.
    private static func whole(_ v: Double) -> Int { Int(min(max((v + 0.5).rounded(.down), -2_147_483_648), 2_147_483_647)) }

    /// Axes past all others keep their distance.
    func number(ofAxis a: Int) -> Int { a < 0 ? a : a < axisNumbers.count ? axisNumbers[a] : a &- axisNumbers.count &+ limits.kept.count }

    func axisList(_ i: Int, _ b: borrowing FontBytes) -> [UInt8] {
        var d = Draft()
        CompositeFormat.pack(table.axes(inList: i, b).map { number(ofAxis: $0) }, &d)
        return d.bytes
    }

    /// The new values of a part, and the new number of the row that varies them. `list` is there if they are of axes.
    mutating func values(_ b: borrowing FontBytes, _ old: [Int], row: Int?, list: Int?, _ isCounting: Bool, _ budget: inout Int) throws(FontError) -> ([Int], Int?) {
        let axes = list.map { table.axes(inList: $0, b) } ?? []
        func factor(_ k: Int) -> Double { k < axes.count && axes[k] >= 0 && axes[k] < limits.axes.count && limits.axes[axes[k]].factor != 0 ? Double(limits.axes[axes[k]].factor) : 1 }
        var use: Int?
        if let row, row != 0xFFFF_FFFF, !old.isEmpty, table.hasRow(row, b) {
            // Rows can be as long as there are values.
            let key = Use(row: row, list: list ?? -1 &- old.count)
            if let n = numbers[key] { use = n } else if isCounting {
                var r = try move(b, row, count: old.count, &budget)
                r.values.withFactors(old.count) { factor($0) }
                use = rows.count
                numbers[key] = rows.count
                rows.append(Row(regions: r.regions, values: r.values.map { Self.whole($0) }, shift: r.shift))
                rows[rows.count &- 1].dropZeros(old.count)
            }
        }
        var out: [Int] = []
        for k in old.indices {
            var v = Double(old[k]) + (use.map { rows[$0].shift[k] } ?? 0)
            if k < axes.count, factor(k) != 1 || axes[k] >= 0 && axes[k] < limits.axes.count && limits.axes[axes[k]].limit != nil { v = (v - Double(limits.axes[axes[k]].pin.rawValue)) * factor(k) }
            out.append(list == nil ? Int(Int16(clamping: Self.whole(v))) : Self.whole(v))
        }
        return (out, use.flatMap { rows[$0].regions.isEmpty ? nil : max(0, rows[$0].index) })
    }

    private mutating func part(_ b: borrowing FontBytes, _ r: Int) -> [(scale: Float, region: Int)] {
        if let p = parts[r] { return p }
        let list = table.store &+ b.u32(table.store &+ 2)
        var out: [(scale: Float, region: Int)] = []
        if r < b.u32(list) {
            let at = list &+ b.u32(list &+ 4 &+ r &* 4)
            var tents = [Tent](repeating: .everywhere, count: limits.axes.count), isPossible = true
            for i in 0..<b.fit(b.u16(at), at &+ 2, 4) {
                let p = at &+ b.u32(at &+ 2 &+ i &* 4), axis = b.u16(p), t = Tent(Float(b.i16(p &+ 2)) / 16384, Float(b.i16(p &+ 4)) / 16384, Float(b.i16(p &+ 6)) / 16384).checked
                // An axis that nothing sets is always at 0.
                if axis < tents.count { tents[axis] = t } else if !t.isEverywhere { isPossible = false }
            }
            if isPossible {
                for p in limits.rebase(tents) {
                    if p.region.allSatisfy({ $0.isEverywhere }) { out.append((p.scale, -1)); continue }
                    let region = p.region.map { t -> Tent in
                        func q(_ v: Float) -> Float { (v * 16384).rounded() / 16384 }
                        return t.isEverywhere ? .everywhere : Tent(q(t.start), q(t.peak), q(t.end))
                    }
                    if let n = regionNumbers[region] { out.append((p.scale, n)) } else { regionNumbers[region] = regions.count; out.append((p.scale, regions.count)); regions.append(region) }
                }
            }
        }
        parts[r] = out
        return out
    }

    /// Values follow each other region by region.
    private mutating func move(_ b: borrowing FontBytes, _ row: Int, count: Int, _ budget: inout Int) throws(FontError) -> (regions: [Int], values: [Double], shift: [Double]) {
        let data = table.store &+ b.u32(table.store &+ 8 &+ (row &>> 16) &* 4), columns = b.fit(b.u16(data &+ 1), data &+ 3, 2)
        var out: (regions: [Int], values: [Double], shift: [Double]) = ([], [], [Double](repeating: 0, count: count))
        guard let bytes = CFFIndex(b, data &+ b.u32(data &+ 3 &+ columns &* 2), wide: true).range(b, row & 0xFFFF) else { return out }
        budget &-= 16 &+ columns &* count
        if budget < 0 { throw .tooComplex }
        let deltas = table.numbers(in: bytes, b, limit: columns &* count)
        for c in 0..<columns where (c &+ 1) &* count <= deltas.count {
            let source = c &* count
            if deltas[source..<source &+ count].allSatisfy({ $0 == 0 }) { continue }
            for p in part(b, b.u16(data &+ 3 &+ c &* 2)) {
                budget &-= count
                if budget < 0 { throw .tooComplex }
                if p.region < 0 { for k in 0..<count { out.shift[k] += Double(deltas[source &+ k]) * Double(p.scale) }; continue }
                let n: Int
                if let old = out.regions.firstIndex(of: p.region) { n = old } else { n = out.regions.count; out.regions.append(p.region); for _ in 0..<count { out.values.append(0) } }
                for k in 0..<count { out.values[n &* count &+ k] += Double(deltas[source &+ k]) * Double(p.scale) }
            }
        }
        return out
    }

    /// Puts rows for the same regions together.
    mutating func number() {
        var known: [[Int]: Int] = [:]
        for i in rows.indices where !rows[i].regions.isEmpty {
            var g = known[rows[i].regions] ?? -1
            if g < 0 || groups[g].rows.count >= 0xFFFF { g = groups.count; groups.append((rows[i].regions, [])); known[rows[i].regions] = g }
            rows[i].index = g &<< 16 | groups[g].rows.count
            groups[g].rows.append(i)
        }
    }

    func store() -> [UInt8] { CompositeFormat.store(groups.map { g in (g.regions, g.rows.map { rows[$0].values }) }, regions) }
}

extension [Double] {
    fileprivate mutating func withFactors(_ count: Int, _ factor: (Int) -> Double) { for i in indices { self[i] *= factor(i % count) } }
}

/// Keeps the parts of `hvgl` that are needed. What `hvpm` replaces is replaced for good, so that it isn't needed any more.
enum HierarchySubsetter {
    static func write(_ b: borrowing FontBytes, _ table: Range<Int>, mapping: Range<Int>, _ glyphs: GlyphMap, _ limits: AxisLimits) throws(FontError) -> [UInt8] {
        guard let source = HierarchicalGlyphs(b, table, mapping: mapping) else { throw .unsupported }
        // The first parts are the glyphs, the others follow.
        var parts: [Int] = glyphs.old.map { $0 < 0 ? -1 : source.number(of: Int($0), b) ?? -1 }
        var numbers: [Int: Int] = [:]
        /// Whether a glyph gets a part around it that sets the axes to where they are on the old scale.
        func isWrapped(_ p: Int) -> Bool {
            guard !limits.isUntouched, p >= 0, let r = source.bytes(of: p, b), r.count >= 8 else { return false }
            return (0..<min(b.littleU16(r.lowerBound &+ 2), limits.axes.count)).contains { limits.axes[$0].limit != nil || $0 >= limits.kept.count || limits.kept[$0] != $0 }
        }
        for (n, p) in parts.enumerated() where p >= 0 && numbers[p] == nil && !isWrapped(p) { numbers[p] = n }
        var bodies = Draft(), offsets: [Int] = [], budget = max(1 << 20, table.count &* 2), i = 0
        while i < parts.count {
            offsets.append(bodies.count)
            let start = bodies.count
            if i < glyphs.count, isWrapped(parts[i]), let r = source.bytes(of: parts[i], b) {
                let p = parts[i], n = numbers[p] ?? parts.count
                if numbers[p] == nil { numbers[p] = n; parts.append(p) }
                bodies.bytes += wrapper(b, r.lowerBound, part: n, limits).bytes
            } else if parts[i] >= 0, let r = source.bytes(of: parts[i], b), r.count >= 8 {
                budget &-= r.count
                if budget < 0 { throw .tooComplex }
                bodies.copy(b, r)
                if b.littleU16(r.lowerBound) & 1 != 0, r.count >= 36 {
                    let list = b.littleU16(r.lowerBound &+ 24) &* 4
                    for k in 0..<b.littleU16(r.lowerBound &+ 4) {
                        let at = list &+ k &* 8
                        guard at &+ 8 <= r.count else { break }
                        var new = 0xFFFF_FFFF
                        if let p = source.number(of: b.littleU32(r.lowerBound &+ at), b) {
                            if let n = numbers[p] { new = n } else { new = parts.count; numbers[p] = new; parts.append(p) }
                        }
                        bodies.setLittle32(new, at: start &+ at)
                    }
                }
            } else {
                // A shape without curves.
                bodies.u32(0); bodies.u32(0)
            }
            while bodies.count & 7 != 0 { bodies.u8(0) }
            i &+= 1
        }
        offsets.append(bodies.count)
        var d = Draft()
        d.copy(b, table.lowerBound..<table.lowerBound &+ 8)
        for v in [parts.count, 24, glyphs.count, 0] { d.little32(v) }
        let first = (offsets.count &* 4 &+ 7) & ~7
        for o in offsets { d.little32(first &+ o) }
        while d.count & 7 != 0 { d.u8(0) }
        d.bytes += bodies.bytes
        return d.bytes
    }

    /// A part with the new axes that contains just one other, which is at `root` and has the old ones.
    private static func wrapper(_ b: borrowing FontBytes, _ root: Int, part: Int, _ limits: AxisLimits) -> Draft {
        let isComposite = b.littleU16(root) & 1 != 0, own = b.littleU16(root &+ 2), axes = limits.kept.count
        var base: [(row: Int, value: Float)] = [], columns = [[(row: Int, value: Float)]](repeating: [], count: axes &* 2)
        for i in 0..<min(own, limits.axes.count) {
            let a = limits.axes[i], middle = a.limit?.peak ?? 0
            if middle != 0 { base.append((i, middle)) }
            guard let n = limits.kept.firstIndex(of: i), !a.isFlat else { continue }
            var low: Float = -1, high: Float = 1
            if let l = a.limit { (low, high) = a.factor == 0 ? (l.start - middle, l.end - middle) : (-1 / a.factor, 1 / a.factor) }
            if low != 0 { columns[n &* 2].append((i, low)) }
            if high != 0 { columns[n &* 2 &+ 1].append((i, high)) }
        }
        let extremes = columns.reduce(0) { $0 &+ $1.count }
        var d = Draft()
        func pad(_ d: inout Draft) -> Int { while d.count & 3 != 0 { d.u8(0) }; return d.count / 4 }
        for v in [1, axes, 1, (isComposite ? max(1, b.littleU16(root &+ 6)) : 1) &+ 1, axes &+ (isComposite ? max(own, b.littleU16(root &+ 8)) : own),
                  max(axes &* 2, isComposite ? b.littleU16(root &+ 10) : own &* 2), base.count, extremes, 0, 0, 0, 0] { d.little16(v) }
        for _ in 0..<6 { d.u16(0) }
        var places = [d.count / 4]
        d.little32(part); d.little16(0); d.little16(0)
        places.append(pad(&d))
        var n = 0
        for c in columns { d.little16(n); n &+= c.count }
        d.little16(n)
        for x in base { d.little16(x.row) }
        for x in columns.joined() { d.little16(x.row) }
        places.append(pad(&d))
        for x in base { d.little32(Int(x.value.bitPattern)) }
        places.append(d.count / 4)
        for x in columns.joined() { d.little32(Int(x.value.bitPattern)) }
        while d.count & 7 != 0 { d.u8(0) }
        places.append(d.count / 4); places.append(d.count / 4)
        for (i, p) in places.enumerated() { d.bytes[24 &+ i &* 2] = UInt8(truncatingIfNeeded: p); d.bytes[25 &+ i &* 2] = UInt8(truncatingIfNeeded: p &>> 8) }
        return d
    }
}

extension Draft {
    fileprivate mutating func little16(_ v: Int) { u8(v); u8(v &>> 8) }
    fileprivate mutating func little32(_ v: Int) { for k in 0..<4 { u8(v &>> (k &* 8)) } }
    fileprivate mutating func setLittle32(_ v: Int, at i: Int) { for k in 0..<4 { bytes[i &+ k] = UInt8(truncatingIfNeeded: v &>> (k &* 8)) } }
}
