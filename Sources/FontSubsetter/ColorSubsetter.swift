// FontSubsetter/ColorSubsetter.swift
// `COLR` and `CPAL`: glyphs made of coloured layers and of paint.

import FontCore

struct ColorSubsetter {
    private let at: Int
    private let flatCount: Int, flat: Int, flatLayers: Int
    private let bases: Int, layers: Int, clips: Int, map: Int, store: Int
    /// What the glyphs that stay need of the lists.
    private var usedLayers: Set<Int> = [], colors: Set<Int> = []

    init(_ b: borrowing FontBytes, _ r: Range<Int>) {
        at = r.lowerBound
        let start = r.lowerBound, isNew = b.u16(start) >= 1
        func place(_ field: Int) -> Int { isNew && b.u32(start &+ field) != 0 ? start &+ b.u32(start &+ field) : 0 }
        flatCount = b.u16(at &+ 2); flat = at &+ b.u32(at &+ 4); flatLayers = at &+ b.u32(at &+ 8)
        bases = place(14); layers = place(18); clips = place(22); map = place(26); store = place(30)
    }

    /// Fields of a paint: how many bytes of links, values, and whether the values can vary. Values are 16 bits, or 32 in matrices.
    private struct Shape { var links: Int; var values: Int; var isVariable: Bool }
    private static func shape(_ format: Int) -> Shape? {
        switch format {
        case 2, 3: return Shape(links: 0, values: 1, isVariable: format == 3)
        case 4...7: return Shape(links: 1, values: 6, isVariable: format & 1 == 1)
        case 8, 9: return Shape(links: 1, values: 4, isVariable: format == 9)
        case 14...31:
            let n = [2, 2, 4, 1, 3, 1, 3, 2, 4][(format &- 14) / 2]
            return Shape(links: 1, values: n, isVariable: format & 1 == 1)
        default: return nil
        }
    }
    private static func u24(_ b: borrowing FontBytes, _ p: Int) -> Int { b.u8(p) &<< 16 | b.u16(p &+ 1) }

    private func basePaint(_ b: borrowing FontBytes, _ g: Int) -> Int? {
        guard bases != 0 else { return nil }
        let lo = partitionPoint(b.u32(bases)) { b.u16(bases &+ 4 &+ $0 &* 6) < g }
        return lo < b.u32(bases) && b.u16(bases &+ 4 &+ lo &* 6) == g ? bases &+ b.u32(bases &+ 6 &+ lo &* 6) : nil
    }

    mutating func close(_ b: borrowing FontBytes, _ glyphs: inout Bits) {
        var seen: Set<Int> = [], stack: [Int] = []
        func add(_ g: Int, _ stack: inout [Int]) { if let p = basePaint(b, g) { stack.append(p) } }
        for g in glyphs.elements { add(g, &stack) }
        while let p = stack.popLast() {
            guard seen.insert(p).inserted else { continue }
            let format = b.u8(p)
            switch format {
            case 1:
                for i in 0..<b.u8(p &+ 1) {
                    let l = b.u32(p &+ 2) &+ i
                    if layers != 0, l < b.u32(layers), usedLayers.insert(l).inserted { stack.append(layers &+ b.u32(layers &+ 4 &+ l &* 4)) }
                }
            case 2, 3: colors.insert(b.u16(p &+ 1))
            case 4...9:
                let c = p &+ Self.u24(b, p &+ 1), size = format & 1 == 1 ? 10 : 6
                for i in 0..<b.u16(c &+ 1) { colors.insert(b.u16(c &+ 5 &+ i &* size)) }
            case 10: glyphs.insert(b.u16(p &+ 4)); stack.append(p &+ Self.u24(b, p &+ 1))
            case 11: glyphs.insert(b.u16(p &+ 1)); add(b.u16(p &+ 1), &stack)
            case 12...31: stack.append(p &+ Self.u24(b, p &+ 1))
            case 32: stack.append(p &+ Self.u24(b, p &+ 1)); stack.append(p &+ Self.u24(b, p &+ 5))
            default: break
            }
        }
        // Layers of the simple kind are plain glyphs.
        let bases = glyphs
        for i in 0..<flatCount where bases.contains(b.u16(flat &+ i &* 6)) {
            let first = b.u16(flat &+ i &* 6 &+ 2)
            for k in first..<first &+ b.u16(flat &+ i &* 6 &+ 4) { glyphs.insert(b.u16(flatLayers &+ k &* 4)); colors.insert(b.u16(flatLayers &+ k &* 4 &+ 2)) }
        }
    }

    // MARK: - Writing

    private struct Writer: ~Copyable {
        var graph = TableGraph()
        var rows: VariationRows
        /// Which row belongs to each value that varies.
        var map: [Int?] = []
        var starts: [[Int]: Int] = [:]
        var known: [Int: TableGraph.ID] = [:]
        var colors: [Int: Int]
        var layers: [Int: Int]
    }

    /// Rows for `n` values from `base` on: where they are now, if any still varies, and what to add to the values.
    private func vary(_ b: borrowing FontBytes, _ base: Int, _ n: Int, _ w: inout Writer) -> (base: Int?, shifts: [Int]) {
        if base == 0xFFFF_FFFF || store == 0 { return (nil, Array(repeating: 0, count: n)) }
        var list: [Int?] = [], shifts: [Int] = []
        for i in 0..<n {
            let (outer, inner) = map != 0 ? SubsetJob.entry(b, map, base &+ i) : ((base &+ i) &>> 16, (base &+ i) & 0xFFFF)
            let (index, shift) = w.rows.take(b, outer: outer, inner: inner)
            list.append(index); shifts.append(shift)
        }
        if !list.contains(where: { $0 != nil }) { return (nil, shifts) }
        let key = list.map { $0 ?? -1 }
        if let s = w.starts[key] { return (s, shifts) }
        w.starts[key] = w.map.count
        w.map += list
        return (w.map.count &- n, shifts)
    }

    private func paint(_ b: borrowing FontBytes, _ p: Int, _ glyphs: GlyphMap, _ w: inout Writer, _ depth: Int = 0) -> TableGraph.ID? {
        if let id = w.known[p] { return id }
        guard depth < 64 else { return nil }
        let format = b.u8(p)
        var d = Draft()
        func link(_ field: Int, _ w: inout Writer) -> TableGraph.ID? { paint(b, p &+ Self.u24(b, p &+ field), glyphs, &w, depth &+ 1) }
        switch format {
        case 1: d.u8(1); d.u8(b.u8(p &+ 1)); d.u32(w.layers[b.u32(p &+ 2)] ?? 0)
        case 10: d.u8(10); d.link(link(1, &w), width: 3); d.u16(glyphs[old: b.u16(p &+ 4)] ?? 0)
        case 11: d.u8(11); d.u16(glyphs[old: b.u16(p &+ 1)] ?? 0)
        case 12, 13:
            let t = p &+ Self.u24(b, p &+ 4), v = format == 13 ? vary(b, b.u32(t &+ 24), 6, &w) : (nil, [0, 0, 0, 0, 0, 0])
            var m = Draft()
            for i in 0..<6 { m.u32(b.i32(t &+ i &* 4) &+ v.1[i]) }
            if let base = v.0 { m.u32(base) }
            d.u8(v.0 == nil ? 12 : 13); d.link(link(1, &w), width: 3); d.link(w.graph.add(m), width: 3)
        case 32: d.u8(32); d.link(link(1, &w), width: 3); d.u8(b.u8(p &+ 4)); d.link(link(5, &w), width: 3)
        default:
            guard let s = Self.shape(format) else { return nil }
            var q = p &+ 1 &+ s.links &* 3
            let isGradient = (4...9).contains(format)
            // The colour of a plain fill comes before its opacity.
            if format < 4 { q &+= 2 }
            let v = s.isVariable ? vary(b, b.u32(q &+ s.values &* 2), s.values, &w) : (nil, Array(repeating: 0, count: s.values))
            var stops: [(Int, Int, Int, Int?)] = [], varies = v.0 != nil
            let line = isGradient ? p &+ Self.u24(b, p &+ 1) : 0
            if isGradient {
                let size = s.isVariable ? 10 : 6
                for i in 0..<b.u16(line &+ 1) {
                    let c = line &+ 3 &+ i &* size, x = s.isVariable ? vary(b, b.u32(c &+ 6), 2, &w) : (nil, [0, 0])
                    if x.0 != nil { varies = true }
                    stops.append((b.i16(c) &+ x.1[0], w.colors[b.u16(c &+ 2)] ?? 0xFFFF, b.i16(c &+ 4) &+ x.1[1], x.0))
                }
            }
            d.u8(s.isVariable && !varies ? format &- 1 : format)
            if format < 4 { d.u16(w.colors[b.u16(p &+ 1)] ?? 0xFFFF) }
            else if isGradient {
                var l = Draft()
                l.u8(b.u8(line)); l.u16(stops.count)
                for x in stops { l.u16(x.0); l.u16(x.1); l.u16(x.2); if varies { l.u32(x.3 ?? 0xFFFF_FFFF) } }
                d.link(w.graph.add(l), width: 3)
            } else { d.link(link(1, &w), width: 3) }
            for i in 0..<s.values { d.u16(b.u16(q &+ i &* 2) &+ v.1[i]) }
            if varies { d.u32(v.0 ?? 0xFFFF_FFFF) }
        }
        let id = w.graph.add(d)
        w.known[p] = id
        return id
    }

    /// With `palettes`, only the colours that are used stay.
    func write(_ b: borrowing FontBytes, _ glyphs: GlyphMap, _ limits: AxisLimits, palettes: Range<Int>?, keepsColors: Bool) -> (colr: [UInt8]?, cpal: [UInt8]?) {
        let count = palettes.map { b.u16($0.lowerBound &+ 2) } ?? 0
        let kept = keepsColors ? Array(0..<count) : colors.filter { $0 < count }.sorted()
        var colorNumbers: [Int: Int] = [:], layerNumbers: [Int: Int] = [:]
        for (i, c) in kept.enumerated() { colorNumbers[c] = i }
        let layerList = usedLayers.sorted()
        for (i, l) in layerList.enumerated() { layerNumbers[l] = i }
        var w = Writer(rows: VariationRows(b, store: store, limits), colors: colorNumbers, layers: layerNumbers)

        var records: [(Int, Int, Int)] = [], flatOut = Draft(), n = 0
        for i in 0..<flatCount {
            let p = flat &+ i &* 6
            guard let g = glyphs[old: b.u16(p)] else { continue }
            records.append((g, n, b.u16(p &+ 4)))
            for k in 0..<b.u16(p &+ 4) {
                let l = flatLayers &+ (b.u16(p &+ 2) &+ k) &* 4
                flatOut.u16(glyphs[old: b.u16(l)] ?? 0); flatOut.u16(colorNumbers[b.u16(l &+ 2)] ?? 0xFFFF); n &+= 1
            }
        }
        records.sort { $0.0 < $1.0 }
        var flatBases = Draft()
        for r in records { flatBases.u16(r.0); flatBases.u16(r.1); flatBases.u16(r.2) }

        var paints: [(Int, TableGraph.ID)] = []
        if bases != 0 { for i in 0..<b.fit(b.u32(bases), bases &+ 4, 6) { let p = bases &+ 4 &+ i &* 6; if let g = glyphs[old: b.u16(p)], let id = paint(b, bases &+ b.u32(p &+ 2), glyphs, &w) { paints.append((g, id)) } } }
        if records.isEmpty, paints.isEmpty { return (nil, nil) }
        var head = Draft()
        head.u16(paints.isEmpty ? 0 : 1); head.u16(records.count)
        head.link(records.isEmpty ? nil : w.graph.add(flatBases), width: 4); head.link(records.isEmpty ? nil : w.graph.add(flatOut), width: 4); head.u16(n)
        if !paints.isEmpty {
            paints.sort { $0.0 < $1.0 }
            var list = Draft(), layerOut = Draft(), clip: TableGraph.ID?
            list.u32(paints.count)
            for p in paints { list.u16(p.0); list.link(p.1, width: 4) }
            layerOut.u32(layerList.count)
            for l in layerList { layerOut.link(paint(b, layers &+ b.u32(layers &+ 4 &+ l &* 4), glyphs, &w), width: 4) }
            if clips != 0 {
                var boxes: [(Int, Int, TableGraph.ID)] = [], next = 0
                for i in 0..<b.fit(b.u32(clips &+ 1), clips &+ 5, 7) {
                    let p = clips &+ 5 &+ i &* 7, q = clips &+ Self.u24(b, p &+ 4)
                    var id: TableGraph.ID?
                    guard b.u16(p) >= next, b.u16(p) <= b.u16(p &+ 2) else { continue }
                    next = b.u16(p &+ 2) &+ 1
                    for g in b.u16(p)...b.u16(p &+ 2) {
                        guard let new = glyphs[old: g] else { continue }
                        if id == nil {
                            let v = b.u8(q) == 2 ? vary(b, b.u32(q &+ 9), 4, &w) : (nil, [0, 0, 0, 0])
                            var d = Draft()
                            d.u8(v.0 == nil ? 1 : 2)
                            for k in 0..<4 { d.u16(b.i16(q &+ 1 &+ k &* 2) &+ v.1[k]) }
                            if let base = v.0 { d.u32(base) }
                            id = w.graph.add(d)
                        }
                        boxes.append((new, new, id!))
                    }
                }
                boxes.sort { $0.0 < $1.0 }
                var merged: [(Int, Int, TableGraph.ID)] = []
                for x in boxes { if let l = merged.last, l.2 == x.2, l.1 &+ 1 == x.0 { merged[merged.count &- 1].1 = x.1 } else { merged.append(x) } }
                if !merged.isEmpty {
                    var d = Draft()
                    d.u8(1); d.u32(merged.count)
                    for m in merged { d.u16(m.0); d.u16(m.1); d.link(m.2, width: 3) }
                    clip = w.graph.add(d)
                }
            }
            head.link(w.graph.add(list), width: 4); head.link(layerList.isEmpty ? nil : w.graph.add(layerOut), width: 4); head.link(clip, width: 4)
            head.link(w.map.isEmpty ? nil : w.graph.add(writeIndexMap(w.map)), width: 4)
            head.link(w.rows.write(&w.graph), width: 4)
        }
        let colr = w.graph.pack(head, usesSpaces: false)
        return (colr, palettes.map { Self.palettes(b, $0, kept) })
    }

    private static func palettes(_ b: borrowing FontBytes, _ r: Range<Int>, _ kept: [Int]) -> [UInt8] {
        let at = r.lowerBound, n = b.u16(at &+ 4), colors = at &+ b.u32(at &+ 8), more = at &+ 12 &+ n &* 2, isNew = b.u16(at) >= 1
        var list: [UInt8] = [], places: [[UInt8]: Int] = [:], d = Draft()
        var starts: [Int] = []
        for i in 0..<n {
            var p = Draft()
            for c in kept { let q = colors &+ (b.u16(at &+ 12 &+ i &* 2) &+ c) &* 4; p.copy(b, q..<q &+ 4) }
            if let old = places[p.bytes] { starts.append(old) } else { starts.append(list.count / 4); places[p.bytes] = list.count / 4; list += p.bytes }
        }
        let head = 12 &+ n &* 2 &+ (isNew ? 12 : 0)
        d.u16(isNew ? 1 : 0); d.u16(kept.count); d.u16(n); d.u16(list.count / 4); d.u32(head)
        for s in starts { d.u16(s) }
        var tail = Draft()
        if isNew {
            func place(_ field: Int, _ count: Int, _ write: (inout Draft, Int) -> Void) {
                let o = b.u32(more &+ field)
                if o == 0 { d.u32(0); return }
                d.u32(head &+ list.count &+ tail.count)
                for i in 0..<count { write(&tail, at &+ o &+ i &* (field == 0 ? 4 : 2)) }
            }
            place(0, n) { t, p in t.u32(b.u32(p)) }
            place(4, n) { t, p in t.u16(b.u16(p)) }
            let o = b.u32(more &+ 8)
            if o == 0 { d.u32(0) } else { d.u32(head &+ list.count &+ tail.count); for c in kept { tail.u16(b.u16(at &+ o &+ c &* 2)) } }
        }
        return d.bytes + list + tail.bytes
    }
}
