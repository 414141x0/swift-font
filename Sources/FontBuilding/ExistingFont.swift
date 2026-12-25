// FontBuilding/ExistingFont.swift
// Starting from a font that is there already.

import FontCore
import FontGraphics
import FontParser

extension FontDesign {
    /// What another font looks like at one place of its design space: its glyphs, characters, names and heights.
    ///
    /// Its rules for ligatures, kerning and so on stay as they are, unless `features`, `kerning` or anchors take their place. They count
    /// glyphs, so new ones have to be at the end.
    public init(_ face: FontFace, at place: DesignLocation = [:]) {
        let coordinates = face.normalizedCoordinates(for: place.map { ($0.key, $0.value) }), found = FontMetrics(face, coordinates: coordinates), b = face.bytes
        self.init(face.name(16) ?? face.name(1) ?? "", face.name(17) ?? face.name(2) ?? "Regular", unitsPerEm: face.unitsPerEm)
        for id in [0, 7, 8, 9, 10, 11, 12, 13, 14, 19] { if let t = face.name(id) { names[NameKind(rawValue: id)] = t } }
        metrics.ascender = DesignNumber(found.ascender); metrics.descender = DesignNumber(-abs(found.descender)); metrics.lineGap = DesignNumber(found.lineGap)
        metrics.xHeight = DesignNumber(found.xHeight); metrics.capHeight = DesignNumber(found.capHeight)
        metrics.underlinePosition = DesignNumber(found.underlinePosition); metrics.underlineThickness = DesignNumber(found.underlineThickness)
        metrics.strikeoutPosition = DesignNumber(found.strikeoutPosition); metrics.strikeoutThickness = DesignNumber(found.strikeoutThickness)
        isMonospaced = found.isFixedPitch
        let os2 = face.offset(of: .os2, atLeast: 64), post = face.offset(of: .post, atLeast: 32), head = face.offset(of: .head, atLeast: 54)
        if os2 > 0 { weight = b.u16(os2 &+ 4); width = b.u16(os2 &+ 6); isItalic = b.u16(os2 &+ 62) & 1 != 0; vendor = b.tag(os2 &+ 58) }
        if post > 0 { metrics.italicAngle = Float(b.i32(post &+ 4)) / 65536 }
        if head > 0 { version = Float(b.i32(head &+ 4)) / 65536; dates = (b.u32(head &+ 20) &<< 32 | b.u32(head &+ 24), b.u32(head &+ 28) &<< 32 | b.u32(head &+ 32)) }
        if let w = place[.wght] { weight = Int(w) }
        if face.hasTable(.cff) || face.hasTable(.cff2) { outlines = .postScript }

        let called = GlyphNames(face), count = face.glyphCount
        var characters = [[Unicode.Scalar]](repeating: [], count: count), taken = Set<String>(), outliner = GlyphOutliner(face, coordinates: coordinates)
        CharacterMap(face, findsSymbols: false).forEach { c, g in if Int(g) < count, let s = Unicode.Scalar(c) { characters[Int(g)].append(s) } }
        for g in 0..<count {
            var path = Path(), name = g == 0 ? ".notdef" : called[UInt32(g)]
            outliner.draw(UInt32(g), into: &path)
            // Some fonts have two glyphs of the same name.
            while !taken.insert(name).inserted { name += ".\(g)" }
            glyphs.append(GlyphDesign(name, characters: characters[g].sorted { $0.value < $1.value }, GlyphShape(advance: outliner.metrics[1].x - outliner.metrics[0].x, path: path)))
        }
        // Rules that change with the design space can't be taken over by a font that has none.
        if !face.isVariable {
            for t in [Tag.gsub, .gpos, .gdef, .base, .math, .kern] { if let r = face.range(of: t) { var d: [UInt8] = []; d.append(b, r); takenOver[t] = d } }
        }
    }
}
