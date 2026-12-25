// FontBuilding/CompositeWriter.swift
// `VARC`: glyphs made of others that are each somewhere else in the design space.

import FontCore
import FontParser
import FontSubsetter

/// What moves, turns, stretches and slants a part, in the units of the table.
private struct PartPlace {
    static let bits = [4, 5, 6, 8, 9, 13], usual: [Float] = [0, 0, 0, 1024, 1024, 0]
    /// Across, up, the angle, both sizes and the slant.
    var values: [Float]

    /// `near` is the angle in another master, so that a part turns the short way between them.
    init(_ t: ArraySlice<Float>, near: Float?) {
        let s = t.startIndex, (xx, yx, xy, yy) = (t[s], t[s &+ 1], t[s &+ 2], t[s &+ 3]), length = (xx * xx + yx * yx).squareRoot()
        var angle: Float, slant: Float = 0, height: Float
        if length > 0 {
            angle = FloatMath.atan2(yx, xx)
            let c = xx / length, s = yx / length
            height = yy * c - xy * s
            slant = -FloatMath.atan2((xy * c + yy * s) / length, 1)
        } else { angle = FloatMath.atan2(-xy, yy); height = (xy * xy + yy * yy).squareRoot() }
        angle = angle / .pi * 4096
        if let near { while angle - near > 4096 { angle -= 8192 }; while near - angle > 4096 { angle += 8192 } }
        values = [t[s &+ 4], t[s &+ 5], angle, length * 1024, height * 1024, slant / .pi * 4096].map { $0.rounded() }
    }
}

extension FontWriter {
    /// Whether something is so at the default.
    func holds(_ c: PartCondition) throws(FontDesignError) -> Bool {
        switch c {
        case .axis(let tag, let range):
            guard let a = design.axes.first(where: { $0.tag == tag }) else { throw .unknownAxis(tag) }
            return range.contains(a.defaultValue)
        case .above(let n): return n.value > 0
        case .all(let list): for c in list { if !(try holds(c)) { return false } }; return true
        case .any(let list): for c in list { if try holds(c) { return true } }; return false
        case .not(let c): return !(try holds(c))
        }
    }

    mutating func composites() throws(FontDesignError) -> [UInt8]? {
        guard isComposite.contains(true) else { return nil }
        var regions: [[Tent]] = [], groups: [(regions: [Int], rows: [[Int]])] = [], lists: [[Int]] = [], records: [[UInt8]] = []

        /// Writes what some numbers are in the default, and returns the row of what changes them, if anything does.
        func row(_ masters: [[Float]], _ model: VariationModel?) -> Int? {
            guard let model else { return nil }
            var used: [Int] = [], values: [Int] = []
            for (r, d) in zip(model.regions, model.deltas(masters)) where d.contains(where: { $0 != 0 }) {
                if let n = regions.firstIndex(of: r) { used.append(n) } else { used.append(regions.count); regions.append(r) }
                values += d.map { Int($0) }
            }
            if used.isEmpty { return nil }
            let g = groups.firstIndex { $0.regions == used && $0.rows.count < 0xFFFF } ?? groups.count
            if g == groups.count { groups.append((used, [])) }
            if let known = groups[g].rows.firstIndex(of: values) { return g &<< 16 | known }
            groups[g].rows.append(values)
            return g &<< 16 | groups[g].rows.count &- 1
        }

        /// The number of a condition in the list of all.
        var conditions: [[UInt8]] = []
        func condition(_ c: PartCondition, depth: Int = 0) throws(FontDesignError) -> [UInt8] {
            var out = Draft()
            func list(_ format: Int, _ parts: [PartCondition]) throws(FontDesignError) {
                if parts.count > 255 || depth > 12 { throw .tooMuch(.varc) }
                out.u16(format)
                if format != 5 { out.u8(parts.count) }
                var bodies: [UInt8] = []
                for p in parts { out.u24((format == 5 ? 2 : 3) &+ parts.count &* 3 &+ bodies.count); bodies += try condition(p, depth: depth &+ 1) }
                if bodies.count > 0xFF_0000 { throw .tooMuch(.varc) }
                out.bytes += bodies
            }
            switch c {
            case .axis(let tag, let range):
                let low = try space.place([tag: range.lowerBound]), high = try space.place([tag: range.upperBound]), a = design.axes.firstIndex { $0.tag == tag } ?? 0
                for v in [1, a, low[a], high[a]] { out.u16(v) }
            case .above(let n):
                let others = try space.sorted(n.others), value = rounded(n.value)
                if Int16(exactly: value) == nil { throw .tooMuch(.varc) }
                let model = others.isEmpty ? nil : space.model(for: others.map { $0.place })
                out.u16(2); out.u16(value); out.u32(row([[Float(value)]] + others.map { [Float(rounded($0.value))] }, model) ?? 0xFFFF_FFFF)
            case .all(let p): try list(3, p)
            case .any(let p): try list(4, p)
            case .not(let p): try list(5, [p])
            }
            return out.bytes
        }

        let all = isComposite.indices.filter { isComposite[$0] }
        for g in all {
            let d = drafts[g], n = d.coordinateCount, model = d.places.isEmpty ? nil : space.model(for: d.places)
            var out = Draft(), at = 0
            // The glyph's own path comes first.
            if !d.kinds.isEmpty { CompositeFormat.number(0, &out); out.u16(g) }
            for (i, p) in d.parts.enumerated() {
                var flags = 0, list = 0, places: [[Float]] = [], when = 0
                let axes = d.partAxes[i]
                for m in d.masters { places.append(PartPlace(m[(n &+ i &* 6)...], near: places.first?[2]).values) }
                if let c = d.partConditions[i] {
                    let bytes = try condition(c)
                    flags |= 0x80
                    when = conditions.firstIndex(of: bytes) ?? conditions.count
                    if when == conditions.count { conditions.append(bytes) }
                }
                if !axes.isEmpty {
                    flags |= 2
                    list = lists.firstIndex(of: axes) ?? lists.count
                    if list == lists.count { lists.append(axes) }
                }
                let settings = d.partPlaces.map { Array($0[at..<at &+ axes.count]) }
                at &+= axes.count
                let axisRow = axes.isEmpty ? nil : row(settings, model)
                if axisRow != nil { flags |= 4 }
                // Only what isn't as usual somewhere. Without a height of its own, a part is as high as it is wide.
                let isEven = places.allSatisfy { $0[3] == $0[4] }
                let kept = PartPlace.usual.indices.filter { k in k == 4 ? !isEven : places.contains { $0[k] != PartPlace.usual[k] } || k == 3 && !isEven }
                for k in kept { flags |= 1 &<< PartPlace.bits[k] }
                let placeRow = kept.isEmpty ? nil : row(places.map { p in kept.map { p[$0] } }, model)
                if placeRow != nil { flags |= 8 }
                CompositeFormat.number(flags, &out); out.u16(p)
                if flags & 0x80 != 0 { CompositeFormat.number(when, &out) }
                if !axes.isEmpty { CompositeFormat.number(list, &out); CompositeFormat.pack(settings[0].map { Int($0) }, &out) }
                if let axisRow { CompositeFormat.number(axisRow, &out) }
                if let placeRow { CompositeFormat.number(placeRow, &out) }
                for k in kept { if Int16(exactly: places[0][k]) == nil { throw .tooMuch(.varc) }; out.u16(Int(places[0][k])) }
            }
            records.append(out.bytes)
        }
        var tests = Draft(), start = 4 &+ conditions.count &* 4
        if !conditions.isEmpty { tests.u32(conditions.count); for c in conditions { tests.u32(start); start &+= c.count }; for c in conditions { tests.bytes += c } }
        let parts = [coverage(all).bytes, CompositeFormat.store(groups, regions), tests.bytes,
                     lists.isEmpty ? [] : CFFWriter.index(lists.map { var d = Draft(); CompositeFormat.pack($0, &d); return d.bytes }, wide: true), CFFWriter.index(records, wide: true)]
        var d = Draft(), at = 24
        d.u32(0x10000)
        for p in parts { d.u32(p.isEmpty ? 0 : at); at &+= p.count }
        for p in parts { d.bytes += p }
        return d.bytes
    }
}
