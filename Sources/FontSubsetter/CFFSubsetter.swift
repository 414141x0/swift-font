// FontSubsetter/CFFSubsetter.swift
// `CFF ` and `CFF2` tables.

import FontCore
import FontParser

package struct CFFSubsetter {
    private let cff: CFFTable
    private let limits: AxisLimits
    private var plans: [BlendPlan] = []
    private var regions: [[Tent]] = []

    init(_ whole: borrowing FontBytes, _ range: Range<Int>, isCFF2: Bool, _ limits: AxisLimits, coordinates: [F2Dot14]) throws(FontError) {
        guard let table = CFFTable(whole, range, isCFF2: isCFF2) else { throw .damaged }
        cff = table; self.limits = limits
        let b = FontBytes(whole.raw, end: range.upperBound)
        let store = table.variations
        if store != 0 {
            let list = store &+ b.u32(store &+ 2), axes = b.u16(list)
            var numbers: [[Tent]: Int] = [:], rebased: [[(scale: Float, region: Int)]] = []
            for r in 0..<b.fit(b.u16(list &+ 2), list &+ 4, max(1, axes &* 6)) {
                let tents = (0..<axes).map { a -> Tent in
                    let at = list &+ 4 &+ (r &* axes &+ a) &* 6
                    return Tent(Float(b.i16(at)) / 16384, Float(b.i16(at &+ 2)) / 16384, Float(b.i16(at &+ 4)) / 16384)
                }
                rebased.append(limits.rebase(tents).map { p in
                    if p.region.allSatisfy({ $0.isEverywhere }) { return (p.scale, -1) }
                    if let n = numbers[p.region] { return (p.scale, n) }
                    numbers[p.region] = regions.count
                    regions.append(p.region)
                    return (p.scale, regions.count &- 1)
                })
            }
            var columns = 0
            for i in 0..<b.fit(b.u16(store &+ 6), store &+ 8, 4) {
                let data = store &+ b.u32(store &+ 8 &+ i &* 4)
                var plan = BlendPlan(parts: [], count: 0)
                columns &+= b.u16(data &+ 4)
                guard columns <= b.count else { throw .damaged }
                for k in 0..<b.u16(data &+ 4) {
                    let r = b.u16(data &+ 6 &+ k &* 2)
                    plan.parts.append((r < rebased.count ? rebased[r] : []).map { p in
                        if p.region < 0 { return p }
                        if let n = plan.regions.firstIndex(of: p.region) { return (p.scale, n) }
                        plan.regions.append(p.region)
                        return (p.scale, plan.regions.count &- 1)
                    })
                }
                plan.count = plan.regions.count
                plans.append(plan)
            }
        }
        if plans.isEmpty { plans = [BlendPlan(parts: [], count: 0)] }
    }

    /// Adds the letters and accents that old fonts put together by name.
    /// `known` keeps what was found out before: the parts of glyphs, mostly none.
    static func closeAccents(_ b: borrowing FontBytes, _ range: Range<Int>, _ glyphs: inout Bits, _ known: inout (seen: Bits, parts: [Int: [Int]])) {
        for (g, parts) in known.parts where glyphs.contains(g) { for p in parts { glyphs.insert(p) } }
        var new = glyphs
        new.subtract(known.seen)
        if new.isEmpty { return }
        known.seen.formUnion(new)
        guard let c = try? CFFSubsetter(b, range, isCFF2: false, AxisLimits.none, coordinates: []), !c.cff.isCID, c.cff.fonts.count == 1 else { return }
        var w = CharstringRewriter(isCFF2: false, globals: c.cff.globals, keepsHints: true, moves: false, plans: c.plans), names: [Int]?
        for g in new.elements {
            guard let code = c.cff.charstrings.range(b, g) else { continue }
            _ = w.add(b, code, locals: c.cff.fonts[0].subrs, plan: 0)
            guard let a = w.accent else { continue }
            if names == nil { names = c.cff.names(b) }
            for x in [a.0, a.1] { if let id = CFFTable.standardName(x), let n = names!.firstIndex(of: id) { glyphs.insert(n); known.parts[g, default: []].append(n) } }
        }
    }

    // MARK: - Writing


    /// Calls `body` with each operator and where its operands are.
    private static func forEach(_ b: borrowing FontBytes, _ r: Range<Int>, _ body: (_ op: Int, _ operands: Range<Int>) -> Void) {
        var p = r.lowerBound, start = p
        while p < r.upperBound {
            let v = b.u8(p)
            p &+= 1
            switch v {
            case 23: break
            case 0...27:
                let end = p &- 1
                var op = v
                if v == 12 { op = 1200 &+ b.u8(p); p &+= 1 }
                body(op, start..<end)
                start = p
            case 28: p &+= 2
            case 29: p &+= 4
            case 30: while p < r.upperBound { let c = b.u8(p); p &+= 1; if c & 15 == 15 || c &>> 4 == 15 { break } }
            case 247...254: p &+= 1
            default: break
            }
        }
    }

    /// A Private DICT, without where its subroutines are.
    private func privateDict(_ b: borrowing FontBytes, _ f: CFFTable.Font, keepsHints: Bool) -> Draft {
        var d = Draft()
        Self.forEach(b, f.data) { op, r in
            if op == 19 || !keepsHints && op != 20 && op != 21 && op != 22 || op == 22 && limits.isStatic { return }
            if limits.isUntouched || !cff.isCFF2 || op == 22 { d.copy(b, r); CFFWriter.put(op, &d); return }
            let plan = plans[min(f.variation, plans.count &- 1)], k = plan.parts.count
            var stack: [[Float]] = [], p = r.lowerBound
            while p < r.upperBound {
                let v = b.u8(p)
                p &+= 1
                switch v {
                case 28: stack.append([Float(b.i16(p))]); p &+= 2
                case 29: stack.append([Float(b.i32(p))]); p &+= 4
                case 30: stack.append([Self.real(b, &p, r.upperBound)])
                case 32...246: stack.append([Float(v &- 139)])
                case 247...250: stack.append([Float((v &- 247) &* 256 &+ b.u8(p) &+ 108)]); p &+= 1
                case 251...254: stack.append([Float(-(v &- 251) &* 256 &- b.u8(p) &- 108)]); p &+= 1
                case 23:
                    let n = Int(exactly: stack.popLast()?[0] ?? 0) ?? -1, first = stack.count &- n &* (k &+ 1)
                    guard n >= 0, n <= stack.count, first >= 0 else { return }
                    for i in 0..<n { stack[first &+ i] = plan.apply(stack[first &+ i][0], stack[(first &+ n &+ i &* k)..<(first &+ n &+ (i &+ 1) &* k)].map { $0[0] }[...]) }
                    stack.removeLast(n &* k)
                default: break
                }
            }
            // Lists of zones and stems hold steps.
            var steps = StepRounder()
            steps.reset(plan.count &+ 1)
            let isList = (6...9).contains(op) || op == 1212 || op == 1213
            let isWhole = isList || op == 10 || op == 11
            let values = stack.map { v in isList ? (0...plan.count).map { steps.round($0, $0 < v.count ? v[$0] : 0) } : isWhole ? v.map { Float(rounded($0)) } : v }
            func number(_ v: Float) { if v == v.rounded() { CFFWriter.number(Int(v), &d) } else { Self.real(v, &d) } }
            for v in values { number(v[0]) }
            if values.contains(where: { $0.dropFirst().contains { $0 != 0 } }) {
                for v in values { for i in 1...plan.count { number(i < v.count ? v[i] : 0) } }
                CFFWriter.number(values.count, &d); d.u8(23)
            }
            CFFWriter.put(op, &d)
        }
        return d
    }
    private static func real(_ b: borrowing FontBytes, _ p: inout Int, _ end: Int) -> Float {
        var mantissa = 0.0, scale = 1.0, exponent = 0, sign = 1.0, part = 0, expSign = 1
        while p < end {
            let c = b.u8(p); p &+= 1
            for n in [c &>> 4, c & 15] {
                switch n {
                case 0...9:
                    if mantissa > 1e30 || scale > 1e30 { continue }
                    if part == 2 { exponent = min(exponent &* 10 &+ n, 99) } else { mantissa = mantissa * 10 + Double(n); if part == 1 { scale *= 10 } }
                case 10: part = 1
                case 11: part = 2
                case 12: part = 2; expSign = -1
                case 14: sign = -1
                case 15:
                    var v = sign * mantissa / scale
                    for _ in 0..<exponent { v = expSign > 0 ? v * 10 : v / 10 }
                    return v.magnitude < 1e12 ? Float(v) : 0
                default: break
                }
            }
        }
        return 0
    }
    package static func real(_ v: Float, _ d: inout Draft) {
        // Six decimals are more than any value here needs.
        var n = Int((Double(v.magnitude) * 1_000_000).rounded()), digits: [Int] = [], places = 6
        while places > 0, n % 10 == 0 { n /= 10; places &-= 1 }
        while n > 0 || digits.count < places { digits.append(n % 10); n /= 10 }
        var nibbles = v < 0 ? [14] : []
        for (i, x) in digits.reversed().enumerated() { if digits.count &- i == places { nibbles.append(10) }; nibbles.append(x) }
        nibbles.append(15)
        if nibbles.count & 1 != 0 { nibbles.append(15) }
        d.u8(30)
        for i in stride(from: 0, to: nibbles.count, by: 2) { d.u8(nibbles[i] &<< 4 | nibbles[i &+ 1]) }
    }

    func write(_ whole: borrowing FontBytes, _ glyphs: GlyphMap, keepsHints: Bool, keepsNames: Bool, shares: Bool = true) throws(FontError) -> [UInt8] {
        let b = FontBytes(whole.raw, end: whole.count)
        guard !cff.fonts.isEmpty else { throw .damaged }
        // Charstrings, and which font DICTs they need.
        var w = CharstringRewriter(isCFF2: cff.isCFF2, globals: cff.globals, keepsHints: keepsHints, moves: !limits.isUntouched, plans: plans)
        var roots: [TableGraph.ID] = [], fontOf: [Int] = [], newFont: [Int: Int] = [:], used: [Int] = [], hasAccents = false
        for g in glyphs.old {
            var f = g < 0 ? used.first ?? 0 : cff.font(of: Int(g), b)
            if f >= cff.fonts.count { f = 0 }
            if newFont[f] == nil { newFont[f] = used.count; used.append(f) }
            fontOf.append(newFont[f]!)
            guard g >= 0, let code = cff.charstrings.range(b, Int(g)) else { roots.append(w.addEmpty()); continue }
            roots.append(w.add(b, code, locals: cff.fonts[f].subrs, plan: cff.fonts[f].variation))
            if w.accent != nil { hasAccents = true }
        }
        let code = SubroutineLayout(w, roots: roots, fonts: fontOf, fontCount: max(1, used.count), shares: shares)

        // Without names, glyphs are numbered, as in fonts for Chinese and Japanese.
        let writesCID = cff.isCID || !cff.isCFF2 && !keepsNames && !hasAccents
        var stringList: [[UInt8]] = [], stringNumbers: [Int: Int] = [:]
        func string(_ id: Int) -> Int {
            if id < 391 { return id }
            if let n = stringNumbers[id] { return n }
            var d = Draft()
            if let r = cff.strings.range(b, id &- 391) { d.copy(b, r) }
            stringList.append(d.bytes)
            stringNumbers[id] = 390 &+ stringList.count
            return 390 &+ stringList.count
        }
        var head = Draft()
        if writesCID {
            if cff.isCID {
                Self.forEach(b, cff.top) { op, r in
                    guard op == 1230 else { return }
                    var v: [Int] = [], p = r.lowerBound
                    while p < r.upperBound {
                        let c = b.u8(p); p &+= 1
                        switch c {
                        case 28: v.append(b.i16(p)); p &+= 2
                        case 29: v.append(b.i32(p)); p &+= 4
                        case 32...246: v.append(c &- 139)
                        case 247...250: v.append((c &- 247) &* 256 &+ b.u8(p) &+ 108); p &+= 1
                        default: p &+= 1
                        }
                    }
                    if v.count == 3 { CFFWriter.number(string(v[0]), &head); CFFWriter.number(string(v[1]), &head); CFFWriter.number(v[2], &head); CFFWriter.put(1230, &head) }
                }
            } else {
                stringList = [Array("Adobe".utf8), Array("Identity".utf8)]
                CFFWriter.number(391, &head); CFFWriter.number(392, &head); CFFWriter.number(0, &head); CFFWriter.put(1230, &head)
                CFFWriter.number(glyphs.count, &head); CFFWriter.put(1234, &head)
            }
        }
        // What the font is called is in `name`; offsets come below.
        let dropped: Set<Int> = [0, 1, 2, 3, 4, 13, 14, 15, 16, 17, 18, 24, 1200, 1221, 1222, 1223, 1230, 1236, 1237, 1238]
        Self.forEach(b, cff.top) { op, r in if !dropped.contains(op) { head.copy(b, r); CFFWriter.put(op, &head) } }

        var set = Draft()
        if !cff.isCFF2 {
            let all = cff.isCID || !writesCID ? cff.names(b) : []
            let ids = glyphs.old.enumerated().map { i, g in
                all.isEmpty ? i : cff.isCID ? (g < 0 ? (i < all.count ? all[i] : 0) : all[Int(g)]) : g < 0 ? 0 : string(all[Int(g)])
            }
            set.bytes = CFFWriter.charset(ids.dropFirst())
        }
        let hasFonts = writesCID || cff.isCFF2
        var select = Draft()
        if hasFonts, !cff.isCFF2 || used.count > 1 {
            var runs: [(Int, Int)] = []
            for (g, f) in fontOf.enumerated() where runs.last?.1 != f { runs.append((g, f)) }
            if fontOf.count <= runs.count &* 3 &+ 4 { select.u8(0); for f in fontOf { select.u8(f) } }
            else { select.u8(3); select.u16(runs.count); for r in runs { select.u16(r.0); select.u8(r.1) }; select.u16(fontOf.count) }
        }
        var store = Draft()
        if cff.isCFF2, !limits.isStatic, !regions.isEmpty {
            var graph = TableGraph(), list = Draft(), d = Draft()
            list.u16(limits.kept.count); list.u16(regions.count)
            for r in regions { for t in r { for v in [t.start, t.peak, t.end] { list.u16(VariationRegions.fixed(v)) } } }
            d.u16(1); d.link(graph.add(list), width: 4); d.u16(plans.count)
            for p in plans { var e = Draft(); e.u16(0); e.u16(0); e.u16(p.count); for r in p.regions { e.u16(r) }; d.link(graph.add(e), width: 4) }
            let bytes = graph.pack(d, usesSpaces: false) ?? []
            store.u16(bytes.count); store.bytes += bytes
        }

        // Private DICTs end with where their subroutines are: right behind them.
        var privates: [(dict: [UInt8], subrs: [UInt8])] = [], fontDicts: [Draft] = []
        for (i, f) in used.enumerated() {
            var d = privateDict(b, cff.fonts[f], keepsHints: keepsHints)
            var subrs: [UInt8] = []
            if code.locals[i].count > 0 {
                subrs = CFFWriter.index(code.locals[i], wide: cff.isCFF2)
                var size = d.count &+ 2
                while true { var e = Draft(); CFFWriter.number(size, &e); if d.count &+ e.count &+ 1 == size { break }; size &+= 1 }
                CFFWriter.number(size, &d); CFFWriter.put(19, &d)
            }
            privates.append((d.bytes, subrs))
            var e = Draft()
            if cff.isCID || cff.isCFF2 { Self.forEach(b, cff.fonts[f].dict) { op, r in if !dropped.contains(op) { e.copy(b, r); CFFWriter.put(op, &e) } } }
            fontDicts.append(e)
        }

        // Sizes first, then places. Offsets always take five bytes.
        var name = Draft()
        if let r = cff.names.range(b, 0) { name.copy(b, r) }
        let glyphIndex = CFFWriter.index(code.glyphs, wide: cff.isCFF2), globalIndex = CFFWriter.index(code.globals, wide: cff.isCFF2), nameIndex = cff.isCFF2 ? [] : CFFWriter.index([name.bytes], wide: false)
        let stringIndex = cff.isCFF2 ? [] : CFFWriter.index(stringList, wide: false)
        func finish(_ at: (set: Int, select: Int, glyphs: Int, fonts: Int, store: Int, privates: [Int])) -> (top: [UInt8], fonts: [UInt8]) {
            var t = head, list: [[UInt8]] = []
            if !cff.isCFF2 { CFFWriter.offset(at.set, &t); CFFWriter.put(15, &t) }
            if store.count > 0 { CFFWriter.offset(at.store, &t); CFFWriter.put(24, &t) }
            if select.count > 0 { CFFWriter.offset(at.select, &t); CFFWriter.put(1237, &t) }
            CFFWriter.offset(at.glyphs, &t); CFFWriter.put(17, &t)
            for i in used.indices {
                var d = hasFonts ? fontDicts[i] : t
                CFFWriter.number(privates[i].dict.count, &d); CFFWriter.offset(at.privates[i], &d); CFFWriter.put(18, &d)
                if hasFonts { list.append(d.bytes) } else { t = d }
            }
            if hasFonts { CFFWriter.offset(at.fonts, &t); CFFWriter.put(1236, &t) }
            return (cff.isCFF2 ? t.bytes : CFFWriter.index([t.bytes], wide: false), hasFonts ? CFFWriter.index(list, wide: cff.isCFF2) : [])
        }
        let zero = finish((0, 0, 0, 0, 0, Array(repeating: 0, count: used.count)))
        var at = (cff.isCFF2 ? 5 : 4) &+ nameIndex.count &+ zero.top.count &+ stringIndex.count &+ globalIndex.count
        func place(_ n: Int) -> Int { defer { at &+= n }; return at }
        let setAt = place(set.count), storeAt = place(store.count), selectAt = place(select.count), fontsAt = place(zero.fonts.count)
        let privatesAt = privates.map { place($0.dict.count &+ $0.subrs.count) }
        // Glyphs come last, where more can be added.
        let glyphsAt = at
        let final = finish((setAt, selectAt, glyphsAt, fontsAt, storeAt, privatesAt))
        var out = Draft()
        if cff.isCFF2 { out.u8(2); out.u8(0); out.u8(5); out.u16(final.top.count) } else { out.u8(1); out.u8(0); out.u8(4); out.u8(4) }
        out.bytes.reserveCapacity(at &+ glyphIndex.count)
        out.bytes += nameIndex; out.bytes += final.top; out.bytes += stringIndex; out.bytes += globalIndex
        out.bytes += set.bytes; out.bytes += store.bytes; out.bytes += select.bytes; out.bytes += final.fonts
        for p in privates { out.bytes += p.dict; out.bytes += p.subrs }
        out.bytes += glyphIndex
        return out.bytes
    }
}
