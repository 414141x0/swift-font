import CoreText
import Foundation
import ImageCodecs
import Testing
import FontBuilding
import FontCore
import FontGraphics
import FontParser
import FontShaper
import FontSubsetter

private typealias Tag = FontCore.Tag

private struct Corners: OutlineSink {
    var all: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { all.append(p) }
    mutating func lineTo(_ p: Point2D) { all.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { all += [control, to] }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { all += [c1, c2, to] }
    mutating func close() {}
}

private func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Path { Path(Rect2D(minX: x, minY: y, maxX: x + w, maxY: y + h)) }
private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Rect2D { Rect2D(minX: x, minY: y, maxX: x + w, maxY: y + h) }
private func round(_ x: Float, _ y: Float, _ r: Float) -> Path { var p = Path(); p.addEllipse(center: Point2D(x: x, y: y), rx: r, ry: r); return p }
private func bounds(_ face: FontFace, _ glyph: Int, _ place: [(Tag, Float)] = []) -> [Float] {
    var o = GlyphOutliner(face, coordinates: face.normalizedCoordinates(for: place)), c = Corners()
    o.draw(UInt32(glyph), into: &c)
    let r = c.all.reduce(into: Rect2D.empty) { $0.include($1) }
    return [r.minX, r.minY, r.maxX, r.maxY]
}
private func shape(_ text: String, _ face: FontFace, _ place: [(Tag, Float)] = [], features: String = "", numbers: Bool = false) -> String {
    let whole = ShapingFace(face), font = ShapingFont(whole, coordinates: face.normalizedCoordinates(for: place)), names = GlyphNames(face)
    var b = ShapeBuffer()
    b.addUTF8(Array(text.utf8).span)
    b.guessSegmentProperties()
    b.shape(with: font, features: features.isEmpty ? [] : [FontFeature(stringLiteral: features)])
    var out: [String] = []
    for i in 0..<b.count {
        let g = b.infos[i], p = b.positions[i]
        var t = numbers ? String(g.codepoint) : names[g.codepoint]
        if p.xOffset != 0 || p.yOffset != 0 { t += "@\(p.xOffset),\(p.yOffset)" }
        out.append(t + "+\(p.xAdvance)")
    }
    return out.joined(separator: "|")
}

private struct Numbers {
    let data: [UInt8]
    init(_ face: FontFace) { data = face.data }
    func u16(_ i: Int) -> Int { Int(data[i]) << 8 | Int(data[i + 1]) }
    func i16(_ i: Int) -> Int { Int(Int16(truncatingIfNeeded: u16(i))) }
    func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
}

@Suite struct BuildingTests {
    /// Letters, marks, ligatures and everything else in two weights.
    static func design(_ outlines: FontDesign.Outlines = .trueType()) -> FontDesign {
        var d = FontDesign("Blocks Test", "Medium")
        d.outlines = outlines
        d.axes = [DesignAxis(.wght, "Weight", 100...900, default: 400, map: [100: 100, 400: 400, 600: 500, 900: 900], places: [.init(400, "Regular", linked: 700, isSilent: true), .init(700, "Bold"), .init(850, "Black", range: 800...900)]),
                  DesignAxis(.wdth, "Width", 75...100, default: 100)]
        d.instances = [DesignInstance("Regular", [:], postScriptName: "Blocks-Regular"), DesignInstance("Bold", [.wght: 700], postScriptName: "Blocks-Bold")]
        d.metrics.xHeight = DesignNumber(500, [[.wght: 900]: 540])
        func letter(_ name: String, _ c: String, _ width: Float, _ height: Float, anchors: [String: Point2D] = [:]) -> GlyphDesign {
            let heavy = GlyphShape(advance: width + 100, path: box(20, 0, width + 60, height + 20), anchors: anchors.mapValues { $0 + Point2D(x: 50, y: 20) })
            let light = GlyphShape(advance: width - 40, path: box(60, 0, width - 160, height), anchors: anchors)
            let narrow = GlyphShape(advance: width - 60, path: box(50, 0, width - 160, height), anchors: anchors.mapValues { $0 + Point2D(x: -30, y: 0) })
            return GlyphDesign(name, characters: Array(c.unicodeScalars), GlyphShape(advance: width, path: box(50, 0, width - 100, height), anchors: anchors), others: [[.wght: 900]: heavy, [.wght: 100]: light, [.wdth: 75]: narrow])
        }
        d.glyphs = [
            GlyphDesign("space", characters: [" ", "\u{A0}"], advance: 250),
            letter("A", "AΑ", 600, 700, anchors: ["top": Point2D(x: 300, y: 720)]), letter("V", "V", 600, 700), letter("T", "T", 500, 700),
            letter("f", "f", 300, 700), letter("i", "i", 250, 700, anchors: ["top": Point2D(x: 125, y: 720)]), letter("o", "o", 500, 500, anchors: ["top": Point2D(x: 250, y: 520)]),
            letter("f_i", "", 520, 700, anchors: ["top_1": Point2D(x: 150, y: 720), "top_2": Point2D(x: 390, y: 720)]),
            letter("A.alt", "", 700, 700),
        ]
        var acute = GlyphDesign("acute", characters: ["\u{301}"], advance: 0, anchors: ["_top": Point2D(x: 0, y: 600), "top": Point2D(x: 0, y: 760)]) { $0 = box(-30, 600, 60, 120) }
        acute.others = [[.wght: 900]: GlyphShape(path: box(-60, 600, 120, 120), anchors: ["_top": Point2D(x: 0, y: 600), "top": Point2D(x: 10, y: 760)])]
        d.glyphs.append(acute)
        var ring = GlyphDesign("ring", characters: ["\u{30A}"], advance: 0, anchors: ["_top": Point2D(x: 0, y: 600)]) { $0 = round(0, 680, 70) }
        ring.others = [[.wght: 900]: GlyphShape(path: round(0, 690, 90), anchors: ["_top": Point2D(x: 0, y: 600)])]
        d.glyphs.append(ring)
        d.glyphs.append(GlyphDesign("Aacute", characters: ["Á"], GlyphShape(advance: 600, parts: [GlyphPart("A"), GlyphPart("acute", dx: 300, dy: 120)]), others: [
            [.wght: 900]: GlyphShape(advance: 700, parts: [GlyphPart("A"), GlyphPart("acute", dx: 350, dy: 140)]),
        ]))
        d.glyphs.append(GlyphDesign("mixed", characters: ["*"], GlyphShape(advance: 800, path: round(400, 300, 100), parts: [GlyphPart("ring", .rotation(1).concatenated(.scale(sx: 1.5, sy: 0.5)))])))
        d.kerning = [
            Kerning(["A", "Aacute"], ["V", "T"], DesignNumber(-60, [[.wght: 900]: -100])), Kerning(["A"], ["V"], -80), Kerning(["T"], ["o", "A", "Aacute"], -50), Kerning(["V"], ["o"], -30),
        ]
        d.features = [
            LayoutFeature(.liga, [GlyphLookup(.join([["f", "i"]: "f_i"]), skips: .marks)]),
            LayoutFeature("ss01", .replace(["A": "A.alt"]), name: "Other A"),
            LayoutFeature("aalt", .choose(["A": ["A.alt", "Aacute"]])),
            LayoutFeature("ccmp", .split(["Aacute": ["A", "acute"]]), uses: [.init("grek")]),
            LayoutFeature(.calt, .inContext([ContextRule(before: [["T"]], [["A"]], after: [["T"]], [.init(at: 0, GlyphLookup(.replace(["A": "A.alt"])))])])),
            LayoutFeature(.rvrn, [], variants: [.init([.wght: 700...900], [GlyphLookup(.replace(["o": "T"]))]), .init([.wdth: 75...80], [GlyphLookup(.replace(["i": "V"]))])]),
        ]
        return d
    }

    @Test func `one glyph is a font`() throws {
        var d = FontDesign("Sticks")
        d.glyphs = [GlyphDesign("I", characters: ["I"], advance: 300) { $0 = box(100, 0, 100, 700) }]
        let data = try d.build(), face = try FontFace(data: data)
        #expect(face.glyphCount == 2 && face.name(1) == "Sticks" && face.name(4) == "Sticks" && face.name(6) == "Sticks-Regular" && face.name(5) == "Version 1.000")
        #expect(bounds(face, 1) == [100, 0, 200, 700] && shape("I?", face) == "I+300|.notdef+518")
        #expect(d.glyphNumbers == [".notdef": 0, "I": 1] )
        #expect(try data == d.build())
        let m = FontMetrics(face)
        #expect(m.ascender == 800 && m.capHeight == 680 && m.unitsPerEm == 1000)
    }

    @Test(arguments: [true, false]) func `outlines, rules and names of a variable font`(_ isTrueType: Bool) throws {
        let d = Self.design(isTrueType ? .trueType() : .postScript), face = try FontFace(data: d.build()), n = d.glyphNumbers
        #expect(face.hasTable(isTrueType ? .gvar : .cff2) && face.axes.map { $0.tag } == [.wght, .wdth] && face.namedInstances.count == 2)
        #expect(face.name(face.axes[0].nameID) == "Weight" && face.name(16) == "Blocks Test" && face.name(17) == "Medium" && face.name(1) == "Blocks Test Medium")
        #expect(GlyphNames(face)[UInt32(n["f_i"]!)] == "f_i")
        // At the masters, and between them.
        #expect(bounds(face, n["A"]!) == [50, 0, 550, 700] && bounds(face, n["A"]!, [(.wght, 900)]) == [20, 0, 680, 720] && bounds(face, n["A"]!, [(.wght, 100)]) == [60, 0, 500, 700])
        // 600 is where 500 would be: a fifth of the way.
        #expect(bounds(face, n["A"]!, [(.wght, 600)]).map { $0.rounded() } == [44, 0, 576, 704])
        #expect(bounds(face, n["Aacute"]!) == [50, 0, 550, 840] && bounds(face, n["Aacute"]!, [(.wght, 900)]) == [20, 0, 680, 860])
        let turned = bounds(face, n["mixed"]!)
        #expect(turned[3] == 400 && turned[2] == 500 && turned[0] < 0)
        #expect(FontMetrics(face, coordinates: face.normalizedCoordinates(for: [(.wght, 900)])).xHeight == 540)

        #expect(shape("AVTo", face) == "A+520|V+600|T+450|o+500")
        #expect(shape("AVT", face, [(.wght, 900)]) == "A+620|V+700|T+600" && shape("ÁT", face, [(.wght, 900)]) == "Aacute+600|T+600")
        #expect(shape("fi", face) == "f_i+520" && shape("TAT", face) == "T+500|A.alt+700|T+500")
        #expect(shape("A", face, features: "ss01") == "A.alt+700" && shape("A", face, features: "aalt=2") == "Aacute+600")
        // The rules for a part of the design space, one after the other and both.
        #expect(shape("oi", face, [(.wght, 850)]) == "T+590|i+340" || shape("oi", face, [(.wght, 850)]).hasPrefix("T+"))
        #expect(shape("oi", face, [(.wdth, 75)]) == "o+440|V+540" && shape("oi", face, [(.wght, 900), (.wdth, 75)]).contains("V+"))
        #expect(shape("oi", face) == "o+500|i+250")
        // Marks: on letters, on parts of ligatures, and on each other.
        #expect(shape("o\u{301}", face) == "o+500|acute@-250,-80+0")
        #expect(shape("f\u{30A}i\u{301}", face) == "f_i+520|ring@-370,120+0|acute@-130,120+0")
        #expect(shape("o\u{301}\u{30A}", face) == "o+500|acute@-250,-80+0|ring@-250,80+0")
        #expect(shape("o\u{301}\u{30A}", face, [(.wght, 900)]) == "T+600|acute+0|ring@10,160+0")
    }

    @Test(arguments: [true, false])
    func `letters between masters, and Core Text reads it the same way`(_ isTrueType: Bool) throws {
        let d = Self.design(isTrueType ? .trueType() : .postScript), data = try d.build(), face = try FontFace(data: data)
        for (text, place, expected) in [
            ("AVToÁT", [:], "A+520|V+600|T+450|o+500|Aacute+540|T+500"),
            ("AVToÁT", [Tag.wght: 650], "A+553|V+633|T+483|o+533|Aacute+560|T+533"),
            ("fi\u{301}o\u{301}\u{30A}TAT*", [.wght: 250, .wdth: 80], "f+232|V+502|acute+0|o+432|acute@-206,-80+0|ring@-206,80+0|T+432|A.alt+632|T+432|mixed+800"),
            ("oiA\u{301}", [.wght: 900, .wdth: 75], "T+540|V+640|Aacute+700"), ("oi", [.wght: 800], "T+573|i+323"),
        ] as [(String, [Tag: Float], String)] { #expect(shape(text, face, place.map { ($0.key, $0.value) }) == expected) }
        let descriptor = try #require((CTFontManagerCreateFontDescriptorsFromData(Data(data) as CFData) as? [CTFontDescriptor])?.first), font = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)
        #expect(CTFontCopyFamilyName(font) as String == "Blocks Test" && CTFontGetGlyphCount(font) == d.glyphs.count + 1)
        for (name, n) in d.glyphNumbers where n > 0 && name != "space" {
            let path = try #require(CTFontCreatePathForGlyph(font, CGGlyph(n), nil)), r = path.boundingBoxOfPath
            var o = GlyphOutliner(face), p = Path()
            o.draw(UInt32(n), into: &p)
            let s = Self.exact(p)
            #expect(abs(r.minX - s.minX) < 0.6 && abs(r.maxY - s.maxY) < 0.6 && abs(r.width - s.width) < 1, "\(name) \(r) \(s)")
        }
    }

    /// Lines from top to bottom, in fonts with and without axes.
    @Test(arguments: [true, false], [true, false])
    func `vertical lines`(_ isTrueType: Bool, _ isVariable: Bool) throws {
        var d = FontDesign("Columns")
        d.outlines = isTrueType ? .trueType() : .postScript
        if isVariable { d.axes = [DesignAxis(.wght, "Weight", 400...900, default: 400)] }
        for (name, c, up) in [("a", "a", 900), ("b", "b", 700)] as [(String, Unicode.Scalar, Float)] {
            let heavy = GlyphShape(advance: 700, path: box(50, 0, 600, up - 100), verticalAdvance: up + 60, verticalOrigin: up + 30)
            d.glyphs.append(GlyphDesign(name, characters: [c], GlyphShape(advance: 600, path: box(50, 0, 500, up - 100), verticalAdvance: up, verticalOrigin: up - 20), others: isVariable ? [[.wght: 900]: heavy] : [:]))
        }
        let data = try d.build(), face = try FontFace(data: data)
        for weight in isVariable ? [400, 650, 900] : [400] as [Float] {
            let whole = ShapingFace(face), font = ShapingFont(whole, coordinates: face.normalizedCoordinates(for: [(.wght, weight)])), names = GlyphNames(face)
            var b = ShapeBuffer()
            b.addUTF8(Array("ab".utf8).span); b.guessSegmentProperties(); b.direction = .topToBottom
            b.shape(with: font)
            let ours = (0..<b.count).map { "\(names[b.infos[$0].codepoint])@\(b.positions[$0].xOffset),\(b.positions[$0].yOffset)+\(b.positions[$0].xAdvance),\(b.positions[$0].yAdvance)" }.joined(separator: "|")
            let half = Int((weight - 400) / 10)
            #expect(ours == "a@\(-300 - half),\(-880 - half)+0,\(-900 - half * 6 / 5)|b@\(-300 - half),\(-680 - half)+0,\(-700 - half * 6 / 5)")
            if weight == 400 { #expect(b.positions[0].yAdvance == -900 && b.positions[0].yOffset == -880) }
        }
    }

    private static func exact(_ p: Path) -> CGRect {
        let path = CGMutablePath()
        var sink = CGSink(path: path)
        p.draw(into: &sink)
        return path.boundingBoxOfPath
    }

    private struct CGSink: OutlineSink {
        let path: CGMutablePath
        private func p(_ q: Point2D) -> CGPoint { CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)) }
        mutating func moveTo(_ q: Point2D) { path.move(to: p(q)) }
        mutating func lineTo(_ q: Point2D) { path.addLine(to: p(q)) }
        mutating func quadTo(control: Point2D, to: Point2D) { path.addQuadCurve(to: p(to), control: p(control)) }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { path.addCurve(to: p(to), control1: p(c1), control2: p(c2)) }
        mutating func close() { path.closeSubpath() }
    }

    // MARK: - Other tables

    /// Everything that a font is painted with, as a list of words.
    private struct Words: PaintSink {
        var all: [String] = []
        private func f(_ v: Float) -> String { String(Int((v * 100).rounded())) }
        mutating func push(_ t: AffineTransform2D) { all.append("t" + [t.xx, t.yx, t.xy, t.yy, t.dx, t.dy].map(f).joined(separator: ",")) }
        mutating func popTransform() {}
        mutating func pushClip(_ path: Path, _ rule: FillRule) { let b = path.bounds(); all.append("clip" + [b.minX, b.minY, b.maxX, b.maxY].map { String(Int($0)) }.joined(separator: ",")) }
        mutating func popClip() {}
        mutating func pushBounds(_ box: Rect2D) {}
        mutating func paint(_ paint: Paint) {
            switch paint {
            case .color(let c): all.append("color" + [c.x, c.y, c.z, c.w].map(f).joined(separator: ","))
            case .gradient(let g):
                switch g.shape {
                case .linear(let a, let b): all.append("linear" + [a.x, a.y, b.x, b.y].map { String(Int($0.rounded())) }.joined(separator: ","))
                case .radial(let a, let r, let b, let q): all.append("radial" + [a.x, a.y, r, b.x, b.y, q].map { String(Int($0.rounded())) }.joined(separator: ","))
                case .sweep(let a, let from, let to): all.append("sweep" + [a.x, a.y, from * 180 / .pi, to * 180 / .pi].map { String(Int($0.rounded())) }.joined(separator: ","))
                }
                all += g.stops.map { "stop" + [$0.offset, $0.color.x, $0.color.w].map(f).joined(separator: ",") }
            }
        }
        mutating func pushGroup() { all.append("group") }
        mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) { all.append("\(mode)") }
        mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) { all.append("picture\(image.width)") }
    }
    private func painted(_ design: FontDesign, _ glyph: Int, _ place: [(Tag, Float)] = []) throws -> [String] {
        let face = try FontFace(data: design.build())
        var r = GlyphRenderer(face, coordinates: face.normalizedCoordinates(for: place)), w = Words()
        r.draw(UInt32(glyph), into: &w)
        return w.all
    }

    @Test func `glyphs in colour`() throws {
        var d = FontDesign("Colours")
        let red = ColorRGBA(r: 255, g: 0, b: 0), green = ColorRGBA(r: 0, g: 255, b: 0)
        d.glyphs = [GlyphDesign("a", characters: ["a"], advance: 500) { $0 = box(0, 0, 400, 400) }, GlyphDesign("b", advance: 500) { $0 = box(100, 100, 50, 50) }]
        d.palettes = [[green], [red]]
        d.glyphs[0].color = .layers([.glyph("a", .solid(.color(red))), .glyph("b", .solid(.palette(0))), .glyph("b", .solid(.text))])
        #expect(try painted(d, 1) == ["clip0,0,400,400", "color100,0,0,100", "clip100,100,150,150", "color0,100,0,100", "clip100,100,150,150", "color0,0,0,100"])
        let flat = try FontFace(data: d.build())
        #expect(Numbers(flat).u16(flat.offset(of: .colr)) == 0)

        d.axes = [DesignAxis(.wght, "Weight", 0...100, default: 0)]
        let stops = [ColorStop(0, .palette(0)), ColorStop(DesignNumber(0.5, [[.wght: 100]: 1]), .color(red), opacity: DesignNumber(1, [[.wght: 100]: 0.5]))]
        d.glyphs[0].color = .composite(
            .glyph("a", .linear(DesignPoint(x: 0, y: 0), DesignPoint(x: DesignNumber(100, [[.wght: 100]: 300]), y: 0), stops: stops)), .multiply,
            onto: .layers([.translated(dx: 10, dy: DesignNumber(0, [[.wght: 100]: 20]), .glyph("b", .radial(DesignPoint(x: 1, y: 2), 3, DesignPoint(x: 4, y: 5), 6, stops: stops, extend: .reflect))),
                           .rotated(90, .glyph("b", .sweep(DesignPoint(x: 7, y: 8), from: 0, to: 270, stops: stops))), .scaled(x: 1.5, y: 0.5, around: DesignPoint(x: 100, y: 0), .colorGlyph("b"))]))
        d.glyphs[1].color = .glyph("b", .solid(.palette(0), opacity: 0.25))
        let start = try painted(d, 1), end = try painted(d, 1, [(.wght, 100)]), middle = try painted(d, 1, [(.wght, 50)])
        #expect(start.contains("linear0,0,100,0") && end.contains("linear0,0,300,0") && middle.contains("linear0,0,200,0"))
        #expect(start.contains("stop50,100,100") && end.contains("stop100,100,50") && middle.contains("stop75,100,75"))
        #expect(start.contains("radial1,2,3,4,5,6") && start.contains("sweep7,8,0,270") && start.contains("multiply") && start.contains("color0,100,0,25"))
        #expect(start.contains("t100,0,0,100,1000,0") && end.contains("t100,0,0,100,1000,2000") && start.contains("t0,100,-100,0,0,0") && start.contains("t150,0,0,50,-5000,0"), "\(start)")
    }

    @Test(arguments: [FontDesign.PictureFormat.apple, .google]) func `pictures of glyphs`(_ format: FontDesign.PictureFormat) throws {
        let png = PNG.encode(Bitmap(width: 20, height: 30, pixels: [UInt8](repeating: 255, count: 2400)))
        var d = FontDesign("Pictures")
        d.pictureFormat = format
        for (i, n) in ["a", "b", "c", "d"].enumerated() { d.glyphs.append(GlyphDesign(n, characters: [Unicode.Scalar(UInt8(97 + i))], advance: 1000)) }
        for i in [0, 1, 3] { d.glyphs[i].pictures = [GlyphPicture(size: 32, png: png, left: 2, bottom: -3)] }
        d.glyphs[1].pictures.append(GlyphPicture(size: 64, png: png))
        let face = try FontFace(data: d.build()), strikes = try #require(BitmapStrikes(face))
        let a = try #require(strikes.bitmap(for: 1, ppem: 32, in: face)), b = try #require(strikes.bitmap(for: 2, ppem: 64, in: face))
        #expect(a.width == 20 && a.height == 30 && a.xPPEM == 32 && a.left == 2 && a.top == 27 && face.data[a.data].starts(with: png) && a.data.count - png.count < 4 && b.xPPEM == 64)
        #expect(strikes.bitmap(for: 3, ppem: 32, in: face) == nil && strikes.bitmap(for: 4, ppem: 32, in: face) != nil)
        d.glyphs[0].pictures[0].png = [1, 2, 3]
        #expect(throws: FontDesignError.badPicture("a")) { try d.build() }
    }

    @Test func `formulas, baselines, hints and own tables`() throws {
        var d = Self.design(), m = MathDesign()
        m.constants = [.axisHeight: DesignNumber(250, [[.wght: 900]: 300]), .radicalDegreeBottomRaisePercent: 60, .scriptPercentScaleDown: 80]
        m.italicsCorrections = ["f": 20]; m.topAccents = ["A": 300]; m.tallGlyphs = ["T"]
        m.corners = ["V": .init(bottomRight: .init(heights: [100], values: [-20, -60]))]
        m.vertical = ["i": .init(forms: ["i", "T"], pieces: [.init("i", start: 0, end: 50), .init("T", start: 50, end: 0, isRepeated: true)])]
        d.math = m
        d.baselines = [ScriptBaselines("latn", ["romn": 0, "ideo": DesignNumber(-120, [[.wght: 900]: -140])]), ScriptBaselines("hani", usual: "ideo", ["ideo": -120])]
        var h = HintingDesign()
        h.values = [DesignNumber(80, [[.wght: 900]: 210]), 700]; h.preparation = [0xB0, 0x01, 0x8D]; h.stackDepth = 8
        d.hinting = h
        d.glyphs[1].variants = [("A", "\u{FE00}"), ("V", "\u{FE01}")]
        d.translatedNames = ["de": [.family: "Blöcke"], "zh-tw": [.family: "方塊"], "gsw": [.family: "Chlötz"]]
        d.tables["DEMO"] = try #require(TableWriter { t in t.uint16(1); for v in [7, 9, 7] { t.offset(to: TableWriter { $0.uint32(v) }) }; t.offset(to: nil, .four) }.bytes)
        let face = try FontFace(data: d.build()), b = Numbers(face)
        let math = face.offset(of: .math), constants = math + b.u16(math + 4)
        #expect(MathConstant.allCases.count == 56 && b.i16(constants) == 80 && b.i16(constants + 12) == 250 && b.u16(constants + 14) != 0 && b.i16(constants + 212) == 60)
        let base = face.offset(of: "BASE"), demo = face.offset(of: "DEMO")
        #expect(b.u16(base + 2) == 1 && b.u16(base + 4) == 12 && b.u32(base + 8) != 0)
        #expect(face.range(of: "DEMO")!.count == 20 && b.u32(demo + b.u16(demo + 2)) == 7 && b.u32(demo + b.u16(demo + 4)) == 9 && b.u16(demo + 6) == b.u16(demo + 2))
        #expect(face.hasTable(.cvar) && b.u16(face.offset(of: .cvt) + 2) == 700)
        #expect(face.names.filter { $0.id == 1 }.compactMap { face.text(of: $0) } == ["方塊", "Blöcke", "Blocks Test Medium", "Chlötz"])
        #expect(CharacterMap(face).glyph(for: 0x56, selector: 0xFE01, in: face) == 2 && CharacterMap(face).glyph(for: 0x41, selector: 0xFE00, in: face) == 2)
        // The parts of these tables survive the reader that knows them best.
        let small = try FontSubsetter.subset(face, SubsetRequest(.everything))
        let kept = try FontFace(data: small.data).range(of: .math)
        #expect(kept?.count == face.range(of: .math)?.count)
        // Formulas follow when an axis goes.
        var heavy = SubsetRequest(.everything)
        heavy.axes = [(.wght, .pinned(900))]
        let one = try FontFace(data: FontSubsetter.subset(face, heavy).data), at = one.offset(of: .math)
        #expect(Numbers(one).i16(at + Numbers(one).u16(at + 4) + 12) == 300)
    }

    @Test func `mistakes are told`() {
        func error(_ change: (inout FontDesign) -> Void) -> FontDesignError? {
            var d = Self.design()
            change(&d)
            do throws(FontDesignError) { _ = try d.build(); return nil } catch { return error }
        }
        #expect(error { _ in } == nil)
        #expect(error { $0.glyphs.append($0.glyphs[0]) } == .twoGlyphs("space") && error { $0.glyphs[2].characters.append("A") } == .twoGlyphsFor(65))
        #expect(error { $0.kerning.append(Kerning(["Z"], ["A"], 1)) } == .unknownGlyph("Z") && error { $0.kerning.append(Kerning(["A"], ["V"], 1)) } == .contradiction("A V"))
        #expect(error { $0.glyphs[1].others[[.wght: 900]]!.path = round(0, 0, 10) } == .mastersDiffer("A") && error { $0.glyphs[1].others[[.opsz: 9]] = GlyphShape() } == .unknownAxis(.opsz))
        #expect(error { $0.glyphs[1].others[[.wght: 400]] = $0.glyphs[1].shape } == .sameLocation)
        #expect(error { $0.glyphs[1].shape = GlyphShape(parts: [GlyphPart("Aacute")]); $0.glyphs[1].others = [:] } == .circle("Aacute") || error { $0.glyphs[1].shape = GlyphShape(parts: [GlyphPart("Aacute")]); $0.glyphs[1].others = [:] } == .circle("A"))
    }

    // MARK: - PostScript outlines

    @Test func `stems and common heights`() throws {
        var d = FontDesign("Stems")
        d.outlines = .postScript; d.sharesOutlines = false
        for c in "ABCDEF".unicodeScalars { d.glyphs.append(GlyphDesign(String(c), characters: [c], advance: 300) { $0 = box(100, 0, 100, 700) }) }
        // A bar that is in the way of another one, so that these take turns.
        d.glyphs.append(GlyphDesign("G", characters: ["G"], advance: 600) { $0 = box(50, 0, 100, 700); $0.addRect(rect(200, 100, 300, 60)); $0.addRect(rect(200, 130, 300, 90)) })
        func has(_ bytes: [UInt8], _ d: FontDesign) throws -> Bool {
            let face = try FontFace(data: d.build()), table = Array(face.data[face.range(of: .cff)!])
            return (0..<table.count - bytes.count).contains { i in bytes.indices.allSatisfy { table[i + $0] == bytes[$0] } }
        }
        // 21 -21 700 -20 hstem 100 100 vstem: edges at 0 and 700, and a stem 100 wide.
        let edges: [UInt8] = [160, 118, 249, 80, 119, 1, 239, 239, 3], zones: [UInt8] = [139, 139, 249, 80, 139, 6]
        #expect(try has(edges, d)); #expect(try has(zones, d))
        // Two masks of one byte: hstemhm … hintmask … hintmask.
        #expect(try has([18], d))
        d.fitsOutlines = false
        #expect(try !has(edges, d)); #expect(try !has(zones, d))
    }

    @Test(arguments: [false, true]) func `outlines are the same however they are written`(_ isVariable: Bool) throws {
        var d = isVariable ? Self.design(.postScript) : FontDesign("Plain")
        d.outlines = .postScript
        for i in 0..<200 { d.glyphs.append(GlyphDesign("x\(i)", characters: [Unicode.Scalar(0x4E00 + UInt32(i))!], advance: 900) { $0 = box(Float(i), 0, 80, 700); $0.addRect(rect(Float(i), 300, 500, 70)); $0.addRect(rect(400, Float(i * 3), 90, 50)) }) }
        var plain = d
        plain.sharesOutlines = false; plain.fitsOutlines = false
        let a = try FontFace(data: d.build()), b = try FontFace(data: plain.build()), tag: Tag = isVariable ? Tag("CFF2") : .cff
        #expect(a.range(of: tag)!.count < b.range(of: tag)!.count)
        var drawn = 0
        for place in isVariable ? [Float(0), 0.4, 1] : [0] {
            let c = a.axes.map { _ in F2Dot14(float: place) }
            var x = GlyphOutliner(a, coordinates: c), y = GlyphOutliner(b, coordinates: c)
            for g in 1..<UInt32(a.glyphCount) { var p = Corners(), q = Corners(); x.draw(g, into: &p); y.draw(g, into: &q); #expect(p.all == q.all && p.all.isEmpty == q.all.isEmpty); drawn += p.all.count }
        }
        #expect(drawn > 1000)
    }

    // MARK: - Big and real fonts

    @Test func `more rules than short offsets reach`() throws {
        var d = FontDesign("Many")
        d.outlines = .postScript
        for i in 0..<3000 { d.glyphs.append(GlyphDesign("g\(i)", characters: [Unicode.Scalar(0x4E00 + UInt32(i))!], advance: 1000 + Float(i % 7)) { $0 = box(Float(i % 50), 0, 900, 800) }) }
        func value(_ i: Int, _ k: Int) -> Int { -(i * 61 + k) - 1 }
        for i in 0..<400 { for k in 0..<60 { d.kerning.append(Kerning(["g\(i)"], ["g\(k * 40)"], DesignNumber(Float(value(i, k))))) } }
        for i in 0..<90 { for k in 0..<90 { d.kerning.append(Kerning((0..<10).map { "g\(1000 + i * 10 + $0)" }, (0..<10).map { "g\(2000 + k * 10 + $0)" }, DesignNumber(Float(value(i, k))))) } }
        d.features = [LayoutFeature(.liga, .join(Dictionary(uniqueKeysWithValues: (0..<20_000).map { i in (["g\(i % 2500)", "g\(i / 2500)", "g\(i % 77)"], "g\((i * 31) % 3000)") })))]
        let face = try FontFace(data: d.build()), n = d.glyphNumbers
        func advance(_ a: Int, _ b: Int) -> Int { Int(shape(String(String.UnicodeScalarView([Unicode.Scalar(0x4E00 + UInt32(a))!, Unicode.Scalar(0x4E00 + UInt32(b))!])), face).split(separator: "|")[0].split(separator: "+")[1])! - 1000 - a % 7 }
        #expect(n["g2999"] == 3000 && face.range(of: .gpos)!.count > 65_536 && face.range(of: .gsub)!.count > 65_536)
        for (i, k) in [(0, 0), (399, 59), (123, 45)] { #expect(advance(i, k * 40) == value(i, k)) }
        for (i, k) in [(0, 0), (89, 89), (45, 7)] { #expect(advance(1005 + i * 10, 2003 + k * 10) == value(i, k)) }
        #expect(advance(500, 0) == 0 && shape("\u{4E00}\u{4E00}\u{4E00}", face) == "g0+1000")
    }

    private static let real = ["Fonts/Subset/Roboto-Regular.abc.ttf", "Fonts/Roboto-Regular.ttf", "Fonts/Amiri-Regular.ttf", "Fonts/Subset/SourceSerifVariable-Roman.ttf", "Fonts/Subset/AdobeVFPrototype.otf"]
    @Test(arguments: real) func `a font taken apart and built again`(_ path: String) throws {
        let face = try FontFace(data: Samples.bytes(path))
        for outlines in [FontDesign.Outlines.trueType(), .postScript] {
            var d = FontDesign(face)
            d.outlines = outlines
            let new = try FontFace(data: d.build())
            #expect(new.glyphCount == face.glyphCount && new.unitsPerEm == face.unitsPerEm && FontMetrics(new).ascender == FontMetrics(face).ascender)
            var a = GlyphRenderer(face), b = GlyphRenderer(new), worst: CGFloat = 0
            for g in stride(from: 1, to: face.glyphCount, by: max(1, face.glyphCount / 300)) {
                let x = Self.exact(a.outline(of: UInt32(g))), y = Self.exact(b.outline(of: UInt32(g)))
                #expect(x.isNull == y.isNull)
                if !x.isNull { worst = max(worst, abs(x.minX - y.minX), abs(x.minY - y.minY), abs(x.maxX - y.maxX), abs(x.maxY - y.maxY)) }
            }
            #expect(worst <= 1.5)
            if !face.isVariable { for text in ["AVATAR fi ffl To.", "الحمد لله رب العالمين"] { #expect(shape(text, new, numbers: true) == shape(text, face, numbers: true)) } }
        }
    }

    @Test(arguments: [false, true]) func `parts can be somewhere else in the design space`(isPostScript: Bool) throws {
        func bar(_ length: Float, _ width: Float) -> Path { var p = Path(); p.addRect(Rect2D(minX: 0, minY: 0, maxX: length, maxY: width)); return p }
        var design = FontDesign("Parts")
        if isPostScript { design.outlines = .postScript }
        design.axes = [DesignAxis(.wght, "Weight", 400...800, default: 400), DesignAxis("LONG", "Length", 0...1000, default: 0)]
        design.axes[1].isHidden = true
        design.glyphs = [
            GlyphDesign("bar", GlyphShape(advance: 200, path: bar(100, 40)), others: [
                [.wght: 800]: GlyphShape(advance: 200, path: bar(100, 90)), ["LONG": 1000]: GlyphShape(advance: 200, path: bar(900, 40)), [.wght: 800, "LONG": 1000]: GlyphShape(advance: 200, path: bar(900, 90))]),
            // An own path, one long bar, and one that turns and stretches as the font gets bolder.
            GlyphDesign("corner", characters: ["c"], GlyphShape(advance: 600, path: bar(30, 30), parts: [
                GlyphPart("bar", .translation(dx: 10, dy: 20), at: ["LONG": 500]), GlyphPart("bar", .rotation(.pi / 2), at: ["LONG": 250])]), others: [
                [.wght: 800]: GlyphShape(advance: 640, path: bar(60, 60), parts: [
                    GlyphPart("bar", .translation(dx: 30, dy: 20), at: ["LONG": 500]), GlyphPart("bar", .rotation(.pi).concatenated(.scale(sx: 2, sy: 1.5)), at: ["LONG": 750])])]),
            // Made of a glyph that is such a one, and slanted.
            GlyphDesign("twice", characters: ["t"], GlyphShape(advance: 1200, parts: [GlyphPart("corner"), GlyphPart("corner", AffineTransform2D(xx: 1, yx: 0, xy: 0.25, yy: 1, dx: 600, dy: 0))])),
        ]
        let data = try design.build(), face = try FontFace(data: data)
        #expect(face.hasTable(.varc))
        if let out = ProcessInfo.processInfo.environment["BUILT_OUT"] { try Data(data).write(to: URL(fileURLWithPath: out + (isPostScript ? "/varc.otf" : "/varc.ttf"))) }
        func box(_ g: UInt32, _ weight: Float) -> Rect2D {
            var o = GlyphOutliner(GlyphOutlines(face, coordinates: face.normalizedCoordinates(for: [(.wght, weight)]))), p = Path()
            o.draw(g, into: &p)
            return p.bounds()
        }
        func near(_ a: Rect2D, _ b: Rect2D) -> Bool { abs(a.minX - b.minX) < 1.6 && abs(a.minY - b.minY) < 1.6 && abs(a.maxX - b.maxX) < 1.6 && abs(a.maxY - b.maxY) < 1.6 }
        #expect(near(box(1, 400), Rect2D(minX: 0, minY: 0, maxX: 100, maxY: 40)))
        // Light: the long bar ends at 10 + 500, and the other goes up 300. Bold: at 30 + 500, and left 2 × 700, down 1.5 × 90.
        #expect(near(box(2, 400), Rect2D(minX: -40, minY: 0, maxX: 510, maxY: 300)), "\(box(2, 400))")
        #expect(near(box(2, 800), Rect2D(minX: -1400, minY: -135, maxX: 530, maxY: 110)), "\(box(2, 800))")
        #expect(near(box(3, 400), Rect2D(minX: -40, minY: 0, maxX: 1125, maxY: 300)), "\(box(3, 400))")
        // A static font has the same shapes without the table's help or with it.
        let bold = try FontFace(data: FontSubsetter.subset(face, { var r = SubsetRequest(); r.axes = [(.wght, .pinned(800))]; return r }()).data)
        var o = GlyphOutliner(GlyphOutlines(bold)), p = Path()
        o.draw(2, into: &p)
        #expect(near(p.bounds(), box(2, 800)))
    }

    @Test(arguments: [false, true]) func `parts that are there only somewhere`(isPostScript: Bool) throws {
        var design = FontDesign("Conditions")
        if isPostScript { design.outlines = .postScript }
        design.axes = [DesignAxis(.wght, "Weight", 400...800, default: 400), DesignAxis(.wdth, "Width", 50...150, default: 100)]
        // Bars at 0, 100, 200 and so on tell which parts are there.
        let heavy = PartCondition.axis(.wght, 600...800), narrow = PartCondition.axis(.wdth, 50...99), grown = PartCondition.above(DesignNumber(-50, [[.wght: 800]: 50, [.wdth: 150]: 150]))
        let conditions: [PartCondition?] = [nil, heavy, .not(heavy), .all([heavy, narrow]), .any([heavy, narrow]), grown, .all([.not(.any([heavy, narrow])), .not(grown)])]
        design.glyphs = [GlyphDesign("bar", advance: 50) { $0.addRect(Rect2D(minX: 0, minY: 0, maxX: 50, maxY: 700)) },
                         GlyphDesign("all", characters: ["a"], GlyphShape(advance: 700, parts: conditions.enumerated().map { GlyphPart("bar", dx: Float($0 * 100), dy: 0, if: $1) }))]
        let face = try FontFace(data: design.build())
        func parts(_ face: FontFace, _ place: [(Tag, Float)]) -> [Int] {
            var o = GlyphOutliner(face, coordinates: face.normalizedCoordinates(for: place)), c = Corners()
            o.draw(2, into: &c)
            return Set(c.all.map { Int($0.x) / 100 }).sorted()
        }
        let small = try FontFace(data: FontSubsetter.subset(face, SubsetRequest("a")).data)
        for f in [face, small] {
            #expect(parts(f, []) == [0, 2, 6])
            #expect(parts(f, [(.wght, 800)]) == [0, 1, 4, 5])
            #expect(parts(f, [(.wght, 700), (.wdth, 60)]) == [0, 1, 3, 4, 5])
            #expect(parts(f, [(.wdth, 60)]) == [0, 2, 4])
            #expect(parts(f, [(.wdth, 150)]) == [0, 2, 5])
        }
        // One axis pinned, and both.
        func pinned(_ axes: [(Tag, AxisLimit)]) throws -> FontFace { var r = SubsetRequest(); r.axes = axes; return try FontFace(data: FontSubsetter.subset(face, r).data) }
        #expect(try parts(pinned([(.wght, .pinned(800))]), [(.wdth, 60)]) == [0, 1, 3, 4, 5])
        #expect(try parts(pinned([(.wght, .pinned(400)), (.wdth, .pinned(150))]), []) == [0, 2, 5])
        // Only what is there at the default is in its box.
        #expect(face.data[face.range(of: .head)!].dropFirst(40).prefix(2).elementsEqual([2, 138]))
        design.glyphs[1].shape.parts[0].condition = .axis("NONE", 0...1)
        #expect(throws: FontDesignError.unknownAxis("NONE")) { try design.build() }
    }

    @Test func `rules for justification`() throws {
        var design = FontDesign("Fitted")
        func box(_ w: Float) -> (inout Path) -> Void { { $0.addRect(Rect2D(minX: 0, minY: 0, maxX: w, maxY: 500)) } }
        design.glyphs = [GlyphDesign("a", characters: ["a"], advance: 500, draw: box(400)), GlyphDesign("a.wide", advance: 700, draw: box(600)), GlyphDesign("kashida", characters: ["\u{640}"], advance: 200, draw: box(200))]
        var wide = GlyphLookup(.replace(["a": "a.wide"])), tight = GlyphLookup(.move(["a": GlyphMove(advance: -20)]))
        wide.name = "wide"; tight.name = "tight"
        design.lookups = [wide, tight]
        design.features = [LayoutFeature("wide", [GlyphLookup(.sameAs("wide"))]), LayoutFeature("tigh", [GlyphLookup(.sameAs("tight"))])]
        let step = JustificationStep(shorter: .init(turnsOn: ["tight"], turnsOff: ["wide"], limits: [GlyphLookup(.move(["a": GlyphMove(advance: -50)]))]), longer: .init(turnsOn: ["wide"], turnsOff: ["tight"]))
        design.justification = [ScriptJustification("latn", [step], languages: ["DEU ": [step, JustificationStep()]]), ScriptJustification("arab", extenders: ["kashida"])]
        let data = try design.build(), face = try FontFace(data: data), r = try #require(face.range(of: "JSTF")), b = Array(face.data[r])
        if let out = ProcessInfo.processInfo.environment["BUILT_OUT"] { try Data(data).write(to: URL(fileURLWithPath: out + "/jstf.ttf")) }
        #expect(b[5] == 2 && b[6..<10].elementsEqual("arab".utf8) && b[12..<16].elementsEqual("latn".utf8))
        design.justification[0].steps[0].longer.turnsOn = ["nothing"]
        #expect(throws: FontDesignError.unknownLookup("nothing")) { try design.build() }
    }
}
