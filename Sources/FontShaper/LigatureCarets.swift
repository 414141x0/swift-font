// FontShaper/LigatureCarets.swift
// Where carets go inside ligatures, from GDEF.

import FontCore
import FontParser
import FontUnicode

extension ShapingFont {
    /// Caret positions inside a ligature, one between each two components, along the line in output units.
    /// Empty when the font has none; divide the advance evenly then.
    public func ligatureCarets(of glyph: UInt32, vertical: Bool = false) -> [Int32] {
        guard face.gdef != 0 else { return [] }
        let data = face.font.data
        let b = FontBytes(data.span.bytes)
        guard b.u16(face.gdef &+ 8) != 0 else { return [] }
        let list = face.gdef &+ b.u16(face.gdef &+ 8)
        guard let index = b.coverage(list &+ b.u16(list), Int(glyph)), index < b.u16(list &+ 2) else { return [] }
        let entry = list &+ b.u16(list &+ 4 &+ index &* 2)
        var result: [Int32] = []
        for i in 0..<min(b.u16(entry), 64) {
            let caret = entry &+ b.u16(entry &+ 2 &+ i &* 2)
            switch b.u16(caret) {
            case 1, 3:
                var v = vertical ? scaleY(b.i16(caret &+ 2)) : scaleX(b.i16(caret &+ 2))
                if b.u16(caret) == 3, !regionScalars.isEmpty {
                    let device = caret &+ b.u16(caret &+ 4)
                    if b.u16(device &+ 4) == 0x8000 {
                        let d = ItemVariations.delta(b, store: face.layoutVariations, scalars: regionScalars.span,
                                                     outer: b.u16(device), inner: b.u16(device &+ 2))
                        v &+= units(vertical ? scaleY(d) : scaleX(d))
                    }
                }
                result.append(v)
            case 2:
                var outliner = GlyphOutliner(outlines)
                let point = b.u16(caret &+ 2)
                guard outliner.load(glyph), point < outliner.points.count else { continue }
                let p = outliner.points[point]
                result.append(units(vertical ? scaleY(p.y) : scaleX(p.x)))
            default: break
            }
        }
        return result
    }
}
