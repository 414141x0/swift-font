// FontGraphics/ColorOutlines.swift
// Colour glyphs of the `COLR` table: stacks of plain shapes in version 0, a graph of paints in version 1.

import FontCore
import FontParser

/// Draws `COLR` glyphs at one position in design space.
public struct ColorOutlines: Sendable {
    private let face: FontFace
    private let at: Int
    private let end: Int
    private let variations: ItemVariations?
    private let map: Int
    /// The chosen palette.
    var palette: [RGBA] = []
    /// What the font calls the text's own colour.
    public var foreground: RGBA = [0, 0, 0, 1]

    /// `nil` if the font has no `COLR` table.
    public init?(_ face: FontFace, coordinates: [F2Dot14] = [], palette: [RGBA]? = nil) {
        guard let table = face.range(of: .colr), table.count >= 14 else { return nil }
        self.face = face
        at = table.lowerBound; end = table.upperBound
        let b = FontBytes(face.data.span.bytes, end: end)
        let hasPaints = b.u16(at) >= 1, store = hasPaints ? b.u32(at &+ 30) : 0, deltaMap = hasPaints ? b.u32(at &+ 26) : 0
        variations = store != 0 && coordinates.contains { $0.rawValue != 0 } ? ItemVariations(b, at &+ store, coordinates: coordinates) : nil
        map = deltaMap == 0 ? 0 : at &+ deltaMap
        self.palette = palette ?? Self.palette(of: face, 0)
    }

    /// A palette of the font's, the first if it doesn't have that many.
    static func palette(of face: FontFace, _ index: Int) -> [RGBA] {
        guard let table = face.range(of: .cpal) else { return [] }
        let at = table.lowerBound, b = FontBytes(face.data.span.bytes, end: table.upperBound)
        let n = b.u16(at &+ 2), palettes = b.u16(at &+ 4), first = b.u16(at &+ 12 &+ (index < palettes ? index : 0) &* 2)
        return (0..<n).map { i in
            let e = at &+ b.u32(at &+ 8) &+ (first &+ i) &* 4
            return RGBA(ColorRGBA(r: UInt8(b.u8(e &+ 2)), g: UInt8(b.u8(e &+ 1)), b: UInt8(b.u8(e)), a: UInt8(b.u8(e &+ 3))))
        }
    }

    private func color(_ index: Int, _ alpha: Float) -> RGBA {
        (index == 0xFFFF ? foreground : index < palette.count ? palette[index] : [0, 0, 0, 1]).opacity(min(max(alpha, 0), 1))
    }

    public func contains(_ glyph: UInt32) -> Bool {
        let b = FontBytes(face.data.span.bytes, end: end)
        return paintOffset(b, Int(glyph)) != nil || layers(b, Int(glyph)) != nil
    }

    /// Whether a glyph is painted with gradients, transforms and the like, and isn't just a stack of plain shapes.
    func isPainted(_ glyph: UInt32) -> Bool { paintOffset(FontBytes(face.data.span.bytes, end: end), Int(glyph)) != nil }

    /// Where the root paint of a glyph is.
    private func paintOffset(_ b: borrowing FontBytes, _ glyph: Int) -> Int? {
        guard b.u16(at) >= 1, b.u32(at &+ 14) != 0 else { return nil }
        let list = at &+ b.u32(at &+ 14)
        let i = partitionPoint(b.u32(list)) { b.u16(list &+ 4 &+ $0 &* 6) < glyph }, r = list &+ 4 &+ i &* 6
        return i < b.u32(list) && b.u16(r) == glyph && r &+ 6 <= end ? list &+ b.u32(r &+ 2) : nil
    }

    private func layers(_ b: borrowing FontBytes, _ glyph: Int) -> Range<Int>? {
        let records = at &+ b.u32(at &+ 4), n = b.u16(at &+ 2)
        let i = partitionPoint(n) { b.u16(records &+ $0 &* 6) < glyph }, r = records &+ i &* 6, first = b.u16(r &+ 2)
        return i < n && b.u16(r) == glyph ? first..<min(first &+ b.u16(r &+ 4), max(first, b.u16(at &+ 12))) : nil
    }

    /// Draws a glyph, in font units with y pointing up. `false` if it isn't a colour glyph.
    public func draw<S: PaintSink>(_ glyph: UInt32, with outliner: inout GlyphOutliner, into sink: inout S) -> Bool {
        let b = FontBytes(face.data.span.bytes, end: end)
        if let root = paintOffset(b, Int(glyph)) {
            var walk = Walk()
            walk.glyphs.append(Int(glyph))
            clipped(glyph, &sink) { sink in paint(b, root, &walk, &outliner, &sink) }
            return true
        }
        guard let layers = layers(b, Int(glyph)) else { return false }
        for i in layers {
            let r = at &+ b.u32(at &+ 8) &+ i &* 4
            var path = Path()
            outliner.draw(UInt32(b.u16(r)), into: &path)
            sink.fill(path, .nonZero, .color(color(b.u16(r &+ 2), 1)))
        }
        return true
    }

    private func clipped<S: PaintSink>(_ glyph: UInt32, _ sink: inout S, _ body: (inout S) -> Void) {
        guard let box = clipBox(of: glyph) else { body(&sink); return }
        sink.pushBounds(box)
        body(&sink)
        sink.popClip()
    }

    /// The box that a glyph promises to stay in.
    public func clipBox(of glyph: UInt32) -> Rect2D? {
        let b = FontBytes(face.data.span.bytes, end: end)
        guard b.u16(at) >= 1, b.u32(at &+ 22) != 0 else { return nil }
        let list = at &+ b.u32(at &+ 22)
        let i = partitionPoint(b.u32(list &+ 1)) { b.u16(list &+ 7 &+ $0 &* 7) < Int(glyph) }, clip = list &+ 5 &+ i &* 7
        guard i < b.u32(list &+ 1), Int(glyph) >= b.u16(clip) else { return nil }
        let box = list &+ b.u24(clip &+ 4), v = Fields(self, b, box &+ 1, count: 4, isVariable: b.u8(box) == 2)
        return Rect2D(minX: v.units(b, 0), minY: v.units(b, 1), maxX: v.units(b, 2), maxY: v.units(b, 3))
    }

    // MARK: - Paints

    /// What keeps broken fonts from going on forever.
    private struct Walk { var glyphs: [Int] = []; var depth = 0; var budget = 20_000 }

    /// Numbers that follow each other and may vary.
    private struct Fields {
        let at: Int
        /// The first one's place in the variation data, or -1.
        let base: Int
        let owner: ColorOutlines
        init(_ owner: ColorOutlines, _ b: borrowing FontBytes, _ at: Int, count: Int, isVariable: Bool, width: Int = 2) {
            self.owner = owner; self.at = at
            let index = isVariable && owner.variations != nil ? b.u32(at &+ count &* width) : 0xFFFF_FFFF
            base = index == 0xFFFF_FFFF ? -1 : index
        }
        func delta(_ b: borrowing FontBytes, _ i: Int) -> Float { base < 0 ? 0 : owner.variations?.delta(b, map: owner.map, index: base &+ i) ?? 0 }
        func units(_ b: borrowing FontBytes, _ i: Int) -> Float { Float(b.i16(at &+ i &* 2)) + delta(b, i) }
        func length(_ b: borrowing FontBytes, _ i: Int) -> Float { max(0, Float(b.u16(at &+ i &* 2)) + delta(b, i)) }
        func fraction(_ b: borrowing FontBytes, _ i: Int) -> Float { (Float(b.i16(at &+ i &* 2)) + delta(b, i)) / 16384 }
        func fixed(_ b: borrowing FontBytes, _ i: Int) -> Float { Float((Double(b.i32(at &+ i &* 4)) + Double(delta(b, i))) / 65536) }
    }

    private func u24(_ b: borrowing FontBytes, _ p: Int) -> Int { b.u16(p) &<< 8 | b.u8(p &+ 2) }

    private func colorLine(_ b: borrowing FontBytes, _ p: Int, isVariable: Bool) -> (ColorExtendMode, [GradientStop]) {
        let n = min(b.u16(p &+ 1), 4096), size = isVariable ? 10 : 6
        var stops: [GradientStop] = []
        for i in 0..<n {
            let s = p &+ 3 &+ i &* size
            guard s &+ size <= end else { break }
            // The palette index sits between the two numbers that vary.
            let index = isVariable && variations != nil ? b.u32(s &+ 6) : 0xFFFF_FFFF
            func delta(_ k: Int) -> Float { index == 0xFFFF_FFFF ? 0 : variations?.delta(b, map: map, index: index &+ k) ?? 0 }
            stops.append(GradientStop(offset: (Float(b.i16(s)) + delta(0)) / 16384,
                                      color: color(b.u16(s &+ 2), (Float(b.i16(s &+ 4)) + delta(1)) / 16384)))
        }
        return (ColorExtendMode(rawValue: UInt8(b.u8(p))) ?? .pad, stops)
    }

    /// A paint that fills whatever it is given: one colour or a gradient. `nil` for all the others.
    private func fill(_ b: borrowing FontBytes, _ p: Int) -> Paint?? {
        let format = b.u8(p), isVariable = format & 1 == 1
        switch format {
        case 2, 3:
            let v = Fields(self, b, p &+ 3, count: 1, isVariable: isVariable)
            return .some(.color(color(b.u16(p &+ 1), v.fraction(b, 0))))
        case 4...9:
            let (extend, stops) = colorLine(b, p &+ u24(b, p &+ 1), isVariable: isVariable)
            guard !stops.isEmpty else { return .some(nil) }
            let v = Fields(self, b, p &+ 4, count: format < 8 ? 6 : 4, isVariable: isVariable)
            switch format {
            case 4, 5:
                let p0 = Point2D(x: v.units(b, 0), y: v.units(b, 1)), p1 = Point2D(x: v.units(b, 2), y: v.units(b, 3))
                // Colours run along p0–p1, but lines of one colour are parallel to p0–p2.
                let q = Point2D(x: v.units(b, 4), y: v.units(b, 5)) - p0, d = p1 - p0
                let length = q.x * q.x + q.y * q.y
                guard length > 0, d.x * q.y - d.y * q.x != 0 else { return .some(nil) }
                let k = (d.x * q.x + d.y * q.y) / length
                return .some(.gradient(Gradient(.linear(p0, Point2D(x: p1.x - k * q.x, y: p1.y - k * q.y)), stops: stops, extend: extend)))
            case 6, 7:
                return .some(.gradient(Gradient(.radial(Point2D(x: v.units(b, 0), y: v.units(b, 1)), v.length(b, 2),
                                                        Point2D(x: v.units(b, 3), y: v.units(b, 4)), v.length(b, 5)), stops: stops, extend: extend)))
            default:
                return .some(.gradient(Gradient(.sweep(Point2D(x: v.units(b, 0), y: v.units(b, 1)), from: (v.fraction(b, 2) + 1) * .pi,
                                                       to: (v.fraction(b, 3) + 1) * .pi), stops: stops, extend: extend)))
            }
        default: return nil
        }
    }

    private func paint<S: PaintSink>(_ b: borrowing FontBytes, _ p: Int, _ walk: inout Walk, _ outliner: inout GlyphOutliner, _ sink: inout S) {
        walk.budget &-= 1
        guard walk.budget > 0, walk.depth < 64, p < end else { return }
        walk.depth &+= 1
        defer { walk.depth &-= 1 }
        if let simple = fill(b, p) { if let simple { sink.paint(simple) }; return }

        let format = b.u8(p), isVariable = format & 1 == 1
        func turned(_ a: Float) -> Float { a * .pi }
        var t = AffineTransform2D.identity
        switch format {
        case 1:
            let list = b.u32(at &+ 18)
            guard list != 0 else { return }
            let first = b.u32(p &+ 2), n = b.u32(at &+ list)
            for i in first..<first &+ b.u8(p &+ 1) where i < n { paint(b, at &+ list &+ b.u32(at &+ list &+ 4 &+ i &* 4), &walk, &outliner, &sink) }
            return
        case 10:
            var path = Path()
            outliner.draw(UInt32(b.u16(p &+ 4)), into: &path)
            let child = p &+ u24(b, p &+ 1)
            if let simple = fill(b, child) { if let simple { sink.fill(path, .nonZero, simple) }; return }
            sink.pushClip(path, .nonZero)
            paint(b, child, &walk, &outliner, &sink)
            sink.popClip()
            return
        case 11:
            let g = b.u16(p &+ 1)
            guard !walk.glyphs.contains(g), let root = paintOffset(b, g) else { return }
            walk.glyphs.append(g)
            if let box = clipBox(of: UInt32(g)) { sink.pushBounds(box); paint(b, root, &walk, &outliner, &sink); sink.popClip() }
            else { paint(b, root, &walk, &outliner, &sink) }
            walk.glyphs.removeLast()
            return
        case 32:
            sink.pushGroup()
            paint(b, p &+ u24(b, p &+ 5), &walk, &outliner, &sink)
            sink.pushGroup()
            paint(b, p &+ u24(b, p &+ 1), &walk, &outliner, &sink)
            sink.popGroup(ColorCompositeMode(rawValue: UInt8(b.u8(p &+ 4))) ?? .srcOver, opacity: 1)
            sink.popGroup(.srcOver, opacity: 1)
            return
        case 12, 13:
            let v = Fields(self, b, p &+ u24(b, p &+ 4), count: 6, isVariable: isVariable, width: 4)
            t = AffineTransform2D(xx: v.fixed(b, 0), yx: v.fixed(b, 1), xy: v.fixed(b, 2), yy: v.fixed(b, 3), dx: v.fixed(b, 4), dy: v.fixed(b, 5))
        case 14, 15:
            let v = Fields(self, b, p &+ 4, count: 2, isVariable: isVariable)
            t = .translation(dx: v.units(b, 0), dy: v.units(b, 1))
        case 16, 17:
            let v = Fields(self, b, p &+ 4, count: 2, isVariable: isVariable)
            t = .scale(sx: v.fraction(b, 0), sy: v.fraction(b, 1))
        case 18, 19:
            let v = Fields(self, b, p &+ 4, count: 4, isVariable: isVariable)
            t = AffineTransform2D.scale(sx: v.fraction(b, 0), sy: v.fraction(b, 1)).around(Point2D(x: v.units(b, 2), y: v.units(b, 3)))
        case 20, 21:
            let v = Fields(self, b, p &+ 4, count: 1, isVariable: isVariable)
            t = .scale(sx: v.fraction(b, 0), sy: v.fraction(b, 0))
        case 22, 23:
            let v = Fields(self, b, p &+ 4, count: 3, isVariable: isVariable)
            t = AffineTransform2D.scale(sx: v.fraction(b, 0), sy: v.fraction(b, 0)).around(Point2D(x: v.units(b, 1), y: v.units(b, 2)))
        case 24, 25:
            t = .rotation(turned(Fields(self, b, p &+ 4, count: 1, isVariable: isVariable).fraction(b, 0)))
        case 26, 27:
            let v = Fields(self, b, p &+ 4, count: 3, isVariable: isVariable)
            t = AffineTransform2D.rotation(turned(v.fraction(b, 0))).around(Point2D(x: v.units(b, 1), y: v.units(b, 2)))
        case 28...31:
            let v = Fields(self, b, p &+ 4, count: format < 30 ? 2 : 4, isVariable: isVariable)
            t = AffineTransform2D(xx: 1, yx: FloatMath.tan(turned(v.fraction(b, 1))), xy: -FloatMath.tan(turned(v.fraction(b, 0))), yy: 1, dx: 0, dy: 0)
            if format >= 30 { t = t.around(Point2D(x: v.units(b, 2), y: v.units(b, 3))) }
        default: return
        }
        sink.push(t)
        paint(b, p &+ u24(b, p &+ 1), &walk, &outliner, &sink)
        sink.popTransform()
    }
}

/// Tells how the glyphs of a font are coloured, without drawing them.
public struct GlyphColors: Sendable {
    public enum Kind: Sendable {
        /// Plain shapes on top of each other, each in one colour of the font's palette.
        case layers
        /// Shapes filled with gradients, moved and mixed.
        case paint
        case svg
        /// A picture for each of a few sizes.
        case bitmap
    }
    private let face: FontFace, outlines: ColorOutlines?, documents: SVGGlyphs?, strikes: BitmapStrikes?

    /// `nil` if everything in the font is drawn in the colour of the text.
    public init?(_ face: FontFace) {
        self.face = face
        outlines = ColorOutlines(face, palette: []); documents = SVGGlyphs(face); strikes = BitmapStrikes(face)
        if outlines == nil, documents == nil, strikes == nil { return nil }
    }

    /// `nil` for glyphs without colours of their own.
    public func kind(of glyph: UInt32) -> Kind? {
        if let outlines, outlines.contains(glyph) { return outlines.isPainted(glyph) ? .paint : .layers }
        if let documents, documents.contains(glyph) { return .svg }
        return strikes?.bitmap(for: glyph, in: face) == nil ? nil : .bitmap
    }

    /// How many pixels per em the picture has that is used for a glyph at `ppem`. `nil` if the glyph isn't a picture.
    public func pictureSize(of glyph: UInt32, ppem: Float) -> Int? {
        strikes?.bitmap(for: glyph, ppem: max(1, Int(ppem.rounded(.up))), in: face)?.yPPEM
    }
}
