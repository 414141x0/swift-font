// FontBuilding/ColorWriter.swift
// `COLR`, `CPAL`, `SVG `, `sbix`, `CBDT` and `CBLC`.

import FontCore
import FontParser
import FontSubsetter

private typealias ID = TableGraph.ID

/// How a number is stored.
private enum FieldKind { case whole, fraction, fixed, angle, turn }

private struct PaintDraft: ~Copyable {
    var graph = TableGraph()
    var rows: DesignRows
    /// The row of each number that can vary, or `nil`.
    var map: [Int?] = []
    var layers: [ID] = []
    var palettes: [[ColorRGBA]]
    var own: [ColorRGBA: Int] = [:]

    mutating func number(of c: DesignColor) -> Int {
        switch c {
        case .text: return 0xFFFF
        case .palette(let n): return n
        case .color(let c):
            if let n = own[c] { return n }
            if palettes.isEmpty { palettes = [[]] }
            let n = palettes[0].count
            own[c] = n
            for i in palettes.indices { palettes[i].append(c) }
            return n
        }
    }

    /// Writes numbers. If any varies, what is written has the next higher format, and says where to find how.
    mutating func fields(_ list: [(DesignNumber, FieldKind)], _ d: inout Draft, _ space: inout DesignSpace) throws(FontDesignError) -> Int? {
        var found: [Int?] = []
        for (n, kind) in list {
            // Angles are parts of half a turn. Where a sweep begins and ends counts from one half turn back.
            let scale: Float = switch kind { case .whole: 1; case .fraction: 16384; case .fixed: 65536; case .angle, .turn: 16384 / 180 }
            var (v, row) = try rows.row(n, scale: scale, &space)
            if kind == .turn { v &-= 16384 }
            if kind == .fixed { d.u32(v) } else { d.u16(max(-32768, min(32767, v))) }
            found.append(row)
        }
        if !found.contains(where: { $0 != nil }) { return nil }
        map += found
        return map.count &- found.count
    }
}

extension FontWriter {
    mutating func colors() throws(FontDesignError) {
        let all = glyphs.indices.filter { glyphs[$0].color != nil }
        var p = PaintDraft(rows: DesignRows(axes: design.axes.count), palettes: design.palettes)
        for i in p.palettes.indices.dropFirst() where p.palettes[i].count != p.palettes[0].count { throw .contradiction("palettes") }
        if !all.isEmpty {
            var flat: [(glyph: Int, layers: [(Int, DesignColor)])] = []
            for g in all { if let l = try plain(glyphs[g].color!) { flat.append((g, l)) } }
            var d = Draft()
            if flat.count == all.count {
                // Layers in one colour each, which every program can show.
                var bases = Draft(), layers = Draft(), n = 0
                for f in flat { bases.u16(f.glyph); bases.u16(n); bases.u16(f.layers.count); n &+= f.layers.count; for l in f.layers { layers.u16(l.0); layers.u16(p.number(of: l.1)) } }
                if n > 0xFFFF { throw .tooMuch(.colr) }
                d.u16(0); d.u16(flat.count); d.link(p.graph.add(bases), width: 4); d.link(p.graph.add(layers), width: 4); d.u16(n)
            } else {
                var bases = Draft(), list = Draft()
                bases.u32(all.count)
                for g in all { bases.u16(g); bases.link(try paint(glyphs[g].color!, &p), width: 4) }
                list.u32(p.layers.count)
                for l in p.layers { list.link(l, width: 4) }
                d.u16(1); d.u16(0); d.u32(0); d.u32(0); d.u16(0)
                d.link(p.graph.add(bases), width: 4); d.link(p.layers.isEmpty ? nil : p.graph.add(list), width: 4); d.link(nil, width: 4)
                d.link(p.map.isEmpty ? nil : p.graph.add(writeIndexMap(p.map)), width: 4); d.link(p.rows.write(&p.graph), width: 4)
            }
            guard let bytes = p.graph.pack(d) else { throw .tooMuch(.colr) }
            tables[.colr] = bytes
        }
        if let first = p.palettes.first {
            var d = Draft(), colors = Draft()
            d.u16(0); d.u16(first.count); d.u16(p.palettes.count); d.u16(first.count &* p.palettes.count); d.u32(12 &+ p.palettes.count &* 2)
            for (i, x) in p.palettes.enumerated() { d.u16(i &* first.count); for c in x { colors.u8(Int(c.b)); colors.u8(Int(c.g)); colors.u8(Int(c.r)); colors.u8(Int(c.a)) } }
            if first.count &* p.palettes.count > 0xFFFF { throw .tooMuch(.cpal) }
            tables[.cpal] = d.bytes + colors.bytes
        }
    }

    /// Glyphs in one opaque colour each, if that is all there is.
    private func plain(_ c: ColorDesign) throws(FontDesignError) -> [(Int, DesignColor)]? {
        switch c {
        case .layers(let list):
            var out: [(Int, DesignColor)] = []
            for l in list { guard let x = try plain(l) else { return nil }; out += x }
            return out
        case .glyph(let name, .solid(let color, 1)): return [(try glyph(name), color)]
        default: return nil
        }
    }

    private mutating func paint(_ c: ColorDesign, _ p: inout PaintDraft) throws(FontDesignError) -> ID {
        var d = Draft()
        /// Puts the format in front once it is known, and behind it where varying numbers are described.
        func finish(_ format: Int, _ base: Int?) -> ID {
            d.bytes[0] = UInt8(base == nil ? format : format &+ 1)
            if let base { d.u32(base) }
            return p.graph.add(d)
        }
        d.u8(0)
        switch c {
        case .layers(let list):
            var own: [ID] = []
            // A list is at most 255 long. What is more goes into lists of its own.
            for l in list { own.append(try paint(l, &p)) }
            while own.count > 255 {
                own = stride(from: 0, to: own.count, by: 255).map { i in
                    let part = own[i..<min(i &+ 255, own.count)]
                    var e = Draft()
                    e.u8(1); e.u8(part.count); e.u32(p.layers.count)
                    p.layers += part
                    return p.graph.add(e)
                }
            }
            d.u8(own.count); d.u32(p.layers.count)
            p.layers += own
            return finish(1, nil)
        case .solid(let color, let opacity):
            d.u16(p.number(of: color))
            return finish(2, try p.fields([(opacity, .fraction)], &d, &space))
        case .linear(let a, let b, let c, let stops, let extend):
            var third = DesignPoint(x: 0, y: 0)
            if let c { third = c } else {
                // At a right angle to the line, wherever the design space takes its ends.
                func mix(_ place: (Float, Float, Float, Float) -> Float) -> DesignNumber {
                    let list = [a.x, a.y, b.x, b.y]
                    func at(_ l: DesignLocation) -> Float { let v = list.map { $0.others[l] ?? $0.value }; return place(v[0], v[1], v[2], v[3]) }
                    var out = DesignNumber(at([:]))
                    for n in list { for l in n.others.keys { out.others[l] = at(l) } }
                    return out
                }
                third = DesignPoint(x: mix { ax, ay, _, by in ax - (by - ay) }, y: mix { ax, ay, bx, _ in ay + (bx - ax) })
            }
            return try gradient(4, [(a.x, .whole), (a.y, .whole), (b.x, .whole), (b.y, .whole), (third.x, .whole), (third.y, .whole)], stops, extend, &p)
        case .radial(let a, let r, let b, let q, let stops, let extend):
            return try gradient(6, [(a.x, .whole), (a.y, .whole), (r, .whole), (b.x, .whole), (b.y, .whole), (q, .whole)], stops, extend, &p)
        case .sweep(let a, let from, let to, let stops, let extend):
            return try gradient(8, [(a.x, .whole), (a.y, .whole), (from, .turn), (to, .turn)], stops, extend, &p)
        case .glyph(let name, let fill):
            d.link(try paint(fill, &p), width: 3); d.u16(try glyph(name))
            return finish(10, nil)
        case .colorGlyph(let name):
            let g = try glyph(name)
            if glyphs[g].color == nil { throw .unknownGlyph(name) }
            d.u16(g)
            return finish(11, nil)
        case .translated(let dx, let dy, let inner):
            d.link(try paint(inner, &p), width: 3)
            return finish(14, try p.fields([(dx, .whole), (dy, .whole)], &d, &space))
        case .scaled(let x, let y, let center, let inner):
            d.link(try paint(inner, &p), width: 3)
            let isEven = x == y
            var list = isEven ? [(x, FieldKind.fraction)] : [(x, .fraction), (y, .fraction)]
            if let center { list += [(center.x, .whole), (center.y, .whole)] }
            return finish((isEven ? 20 : 16) &+ (center == nil ? 0 : 2), try p.fields(list, &d, &space))
        case .rotated(let angle, let center, let inner):
            d.link(try paint(inner, &p), width: 3)
            return finish(center == nil ? 24 : 26, try p.fields([(angle, .angle)] + (center.map { [($0.x, .whole), ($0.y, .whole)] } ?? []), &d, &space))
        case .skewed(let x, let y, let center, let inner):
            d.link(try paint(inner, &p), width: 3)
            return finish(center == nil ? 28 : 30, try p.fields([(x, .angle), (y, .angle)] + (center.map { [($0.x, .whole), ($0.y, .whole)] } ?? []), &d, &space))
        case .transformed(let t, let inner):
            var m = Draft()
            _ = try p.fields([t.xx, t.yx, t.xy, t.yy, t.dx, t.dy].map { (DesignNumber($0), .fixed) }, &m, &space)
            d.link(try paint(inner, &p), width: 3); d.link(p.graph.add(m), width: 3)
            return finish(12, nil)
        case .composite(let top, let mode, let bottom):
            d.link(try paint(top, &p), width: 3); d.u8(Int(mode.rawValue)); d.link(try paint(bottom, &p), width: 3)
            return finish(32, nil)
        }
    }

    private mutating func gradient(_ format: Int, _ places: [(DesignNumber, FieldKind)], _ stops: [ColorStop], _ extend: ColorExtendMode, _ p: inout PaintDraft) throws(FontDesignError) -> ID {
        let isVarying = (places.map { $0.0 } + stops.flatMap { [$0.offset, $0.opacity] }).contains { !$0.others.isEmpty }
        var line = Draft(), d = Draft()
        line.u8(Int(extend.rawValue)); line.u16(stops.count)
        for s in stops {
            var a = Draft(), b = Draft()
            // The two numbers of a stop have the palette's between them.
            _ = try p.fields([], &a, &space)
            let base = try p.fields([(s.offset, .fraction), (s.opacity, .fraction)], &b, &space)
            line.bytes += b.bytes[0..<2]; line.u16(p.number(of: s.color)); line.bytes += b.bytes[2...]
            if isVarying { line.u32(base ?? 0xFFFF_FFFF) }
        }
        d.u8(isVarying ? format &+ 1 : format); d.link(p.graph.add(line), width: 3)
        let base = try p.fields(places, &d, &space)
        if isVarying { d.u32(base ?? 0xFFFF_FFFF) }
        return p.graph.add(d)
    }

    // MARK: - Pictures

    mutating func pictures() throws(FontDesignError) {
        let drawn = glyphs.indices.filter { glyphs[$0].svg != nil }
        if !drawn.isEmpty {
            var list = Draft(), documents: [UInt8] = []
            list.u16(drawn.count)
            for g in drawn {
                var text = Array(glyphs[g].svg!.utf8)
                for i in FontDesign.places(of: Array("{id}".utf8), in: text).reversed() { text.replaceSubrange(i..<i &+ 4, with: String(g).utf8) }
                list.u16(g); list.u16(g); list.u32(2 &+ drawn.count &* 12 &+ documents.count); list.u32(text.count)
                documents += text
            }
            var d = Draft()
            d.u16(0); d.u32(10); d.u32(0)
            tables[.svg] = d.bytes + list.bytes + documents
        }
        var sizes: [Int: [(glyph: Int, picture: GlyphPicture, width: Int, height: Int)]] = [:]
        for (g, x) in glyphs.enumerated() {
            for p in x.pictures {
                // Width and height follow the first chunk's name.
                let b = FontBytes(p.png.span.bytes)
                guard p.png.count > 33, b.u32(0) == 0x8950_4E47, b.u32(12) == 0x4948_4452 else { throw .badPicture(x.name) }
                sizes[p.size, default: []].append((g, p, b.u32(16), b.u32(20)))
            }
        }
        if sizes.isEmpty { return }
        let strikes = sizes.sorted { $0.key < $1.key }
        if design.pictureFormat == .apple {
            var d = Draft(), body = Draft()
            d.u16(1); d.u16(1); d.u32(strikes.count)
            for (size, list) in strikes {
                d.u32(8 &+ strikes.count &* 4 &+ body.count)
                var places = Draft(), data = Draft(), next = 0
                let start = 4 &+ (glyphs.count &+ 1) &* 4
                for g in glyphs.indices {
                    places.u32(start &+ data.count)
                    guard next < list.count, list[next].glyph == g else { continue }
                    let p = list[next].picture
                    data.u16(p.left); data.u16(p.bottom); data.u32(0x706E_6720); data.bytes += p.png
                    if data.count & 1 != 0 { data.u8(0) }
                    while next < list.count, list[next].glyph == g { next &+= 1 }
                }
                places.u32(start &+ data.count)
                body.u16(size); body.u16(72); body.bytes += places.bytes; body.bytes += data.bytes
            }
            tables[.sbix] = d.bytes + body.bytes
            return
        }
        var places = Draft(), tail = Draft(), data = Draft()
        places.u32(0x30000); places.u32(strikes.count); data.u32(0x30000)
        for (size, list) in strikes {
            // Neighbours in the order of glyphs share an index.
            var runs: [Range<Int>] = []
            for i in list.indices { if let r = runs.last, list[i].glyph == list[i &- 1].glyph &+ 1 { runs[runs.count &- 1] = r.lowerBound..<i &+ 1 } else { runs.append(i..<i &+ 1) } }
            var heads = Draft(), indexes = Draft()
            let start = 8 &+ strikes.count &* 48 &+ tail.count
            for r in runs {
                heads.u16(list[r.lowerBound].glyph); heads.u16(list[r.upperBound &- 1].glyph); heads.u32(runs.count &* 8 &+ indexes.count)
                let image = data.count
                indexes.u16(1); indexes.u16(17); indexes.u32(image)
                for i in r {
                    let x = list[i]
                    indexes.u32(data.count &- image)
                    if x.width > 255 || x.height > 255 { throw .tooMuch(.cbdt) }
                    data.u8(x.height); data.u8(x.width); data.u8(x.picture.left); data.u8(x.picture.bottom &+ x.height)
                    data.u8(min(255, rounded(Float(advances[x.glyph] &* size) / Float(design.unitsPerEm))))
                    data.u32(x.picture.png.count); data.bytes += x.picture.png
                }
                indexes.u32(data.count &- image)
            }
            places.u32(start); places.u32(heads.count &+ indexes.count); places.u32(runs.count); places.u32(0)
            let scale = Float(size) / Float(design.unitsPerEm), top = rounded(design.metrics.ascender.value * scale), bottom = rounded(design.metrics.descender.value * scale)
            for _ in 0..<2 { places.u8(max(-128, min(127, top))); places.u8(max(-128, min(127, bottom))); places.u8(min(255, list.map { $0.width }.max() ?? 0)); for _ in 0..<9 { places.u8(0) } }
            places.u16(list[0].glyph); places.u16(list[list.count &- 1].glyph); places.u8(min(255, size)); places.u8(min(255, size)); places.u8(32); places.u8(1)
            tail.bytes += heads.bytes; tail.bytes += indexes.bytes
        }
        tables[.cblc] = places.bytes + tail.bytes
        tables[.cbdt] = data.bytes
    }
}
