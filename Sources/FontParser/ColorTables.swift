// FontParser/ColorTables.swift

import FontCore

extension FontFace {
    /// The box a `COLR` glyph promises to stay in, at a design-space position.
    public func colorBounds(of glyph: UInt32, coordinates: [F2Dot14] = []) -> OutlineBounds? {
        guard let table = range(of: .colr) else { return nil }
        let at = table.lowerBound, b = FontBytes(data.span.bytes, end: table.upperBound)
        guard b.u16(at) >= 1, b.u32(at &+ 22) != 0 else { return nil }
        let list = at &+ b.u32(at &+ 22)
        let i = partitionPoint(b.u32(list &+ 1)) { b.u16(list &+ 7 &+ $0 &* 7) < Int(glyph) }, clip = list &+ 5 &+ i &* 7
        guard i < b.u32(list &+ 1), Int(glyph) >= b.u16(clip) else { return nil }
        let box = list &+ (b.u16(clip &+ 4) &<< 8 | b.u8(clip &+ 6))
        var edges = InlineArray<4, Float> { Float(b.i16(box &+ 1 &+ $0 &* 2)) }
        if b.u8(box) == 2, !coordinates.isEmpty, b.u32(at &+ 30) != 0 {
            let store = ItemVariations(b, at &+ b.u32(at &+ 30), coordinates: coordinates)
            let map = b.u32(at &+ 26), base = b.u32(box &+ 9)
            if base != 0xFFFF_FFFF {
                for i in 0..<4 { edges[i] += store.delta(b, map: map == 0 ? 0 : at &+ map, index: base &+ i) }
            }
        }
        var bounds = OutlineBounds()
        bounds.add(Point2D(x: edges[0], y: edges[1])); bounds.add(Point2D(x: edges[2], y: edges[3]))
        return bounds
    }
}

