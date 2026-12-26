// What makes text look right: sizes of other fonts, straight edges, and lines that meet.

import Testing
import FontBuilding
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser

private func font(_ name: String) throws -> TextFont { try TextFont(data: Samples.bytes("Fonts/" + name)) }

@Suite("How text looks")
struct LookTests {
    /// The size at which each character is drawn.
    private func sizes(_ text: String, _ cascade: FontCascade, _ size: Float = 20) -> [Float] {
        var out: [Float] = []
        TextLayout(StyledText(text, TextStyle(cascade, size: size))).forEachGlyph { out.append($0.size) }
        return out
    }

    @Test("Letters of another font are as high as those of the first")
    func matchedLetters() throws {
        let lato = try font("Lato-Regular.ttf"), roboto = try font("Roboto-Regular.ttf")
        var both = FontCascade([lato, roboto])
        // Lato has no Vietnamese ự here or no Cyrillic: whichever it lacks comes from Roboto.
        let text = "xж"
        try #require(lato.glyph(for: 0x436) == 0 && roboto.glyph(for: 0x436) != 0)
        #expect(sizes(text, both) == [20, 20])
        both.sizing = .matched
        let s = sizes(text, both), wanted = 20 * (lato.metrics.xHeight / lato.metrics.unitsPerEm) / (roboto.metrics.xHeight / roboto.metrics.unitsPerEm)
        #expect(s[0] == 20)
        #expect(abs(s[1] - wanted) <= 1.0 / 16 && s[1] != 20)
        // Their widths and heights follow.
        let mixed = TextLayout(StyledText("ж", TextStyle(both, size: 20))), alone = TextLayout(StyledText("ж", TextStyle(roboto, size: s[1])))
        #expect(abs(mixed.width - alone.width) < 0.01)
        #expect(abs(mixed.height - alone.height) < 0.01)
    }

    @Test("Ideographs next to code are not wider than two letters")
    func matchedIdeographs() throws {
        let code = try font("JetBrainsMono-Bold.ttf"), japanese = try font("NotoSansJP-Light.otf")
        var both = FontCascade([code, japanese])
        both.sizing = .matched
        let s = sizes("a水", both), cell = Float(code.shaping.horizontalAdvance(of: code.glyph(for: 0x30))) / code.metrics.unitsPerEm * 20
        #expect(s[0] == 20)
        #expect(s[1] > 20 && s[1] <= 2 * cell + 0.1)
        #expect((s[1] * 16).rounded() == s[1] * 16)
    }

    @Test("A space after code in running text is as wide as any other")
    func spaceAfterCode() throws {
        let lato = try font("Lato-Regular.ttf"), code = try font("JetBrainsMono-Bold.ttf")
        var t = StyledText("a x a", TextStyle(FontCascade(lato), size: 20))
        t.restyle(2..<3) { $0 = TextStyle(FontCascade(code), size: 20) }
        let l = TextLayout(t)
        #expect(l.selection(1..<2)[0].width == l.selection(3..<4)[0].width)
    }

    @Test("Edges are straight to the eye")
    func opticalEdges() throws {
        let roboto = try font("Roboto-Regular.ttf")
        func start(_ text: String, _ edges: OpticalEdges, _ alignment: TextAlignment = .start) -> Double {
            var p = ParagraphStyle(alignment)
            p.opticalEdges = edges
            return TextLayout(StyledText(text, TextStyle(roboto, size: 100), paragraph: p), width: 1000).lines[0].x
        }
        #expect(start("H", []) == 0)
        // An upright stem begins at the edge.
        var outliner = GlyphOutliner(roboto.shaping.face.font)
        let stem = outliner.bounds(of: roboto.glyph(for: 0x48))
        let ink = try #require(stem).xMin * 100 / roboto.metrics.unitsPerEm
        #expect(abs(start("H", .letters) + Double(ink)) < 0.2)
        // Round and pointed ones reach beyond it, by not much.
        for c in ["O", "T", "V"] {
            let bounds = outliner.bounds(of: roboto.glyph(for: c.unicodeScalars.first!.value))
            let beyond = -start(c, .letters) - Double(try #require(bounds).xMin * 100 / roboto.metrics.unitsPerEm)
            #expect(beyond > 0.3 && beyond < 3, "\(c) \(beyond)")
        }
        // Quotes stand outside, and a full stop doesn't pull a line aside.
        #expect(start("“H”", .punctuation) < -20)
        #expect(start("“H”", .letters) == 0)
        let middle = start("Hello", .all, .center), stop = start("Hello.", .all, .center)
        #expect(abs(middle - stop) < 0.6)
        #expect(start("Hello", [], .center) - start("Hello.", [], .center) > 5)
        // From right to left, it is the other side.
        let amiri = try font("Amiri-Regular.ttf")
        var p = ParagraphStyle(); p.opticalEdges = .all
        let l = TextLayout(StyledText("سلام.", TextStyle(amiri, size: 100), paragraph: p), width: 1000).lines[0]
        #expect(l.end > 1000)
    }

    @Test("Lines and blocks fill their cells")
    func cells() throws {
        let cell = LetterCell(width: 600, ascent: 1000, descent: 400, stroke: 80)
        let bytes = try FontDesign.cells(cell).build(), own = try TextFont(data: bytes), code = try font("JetBrainsMono-Bold.ttf")
        for c in Array(UInt32(0x2500)...0x259F) + Array(0x2800...0x28FF) { #expect(own.glyph(for: c) != 0, "\(String(c, radix: 16))") }
        var cascade = FontCascade(code)
        cascade.cells = own
        // They come before those of the first font, also in a line of only them.
        for text in ["a│b", "┌──┐"] {
            var fonts: [Bool] = []
            TextLayout(StyledText(text, TextStyle(cascade, size: 20))).forEachGlyph { fonts.append($0.font === own) }
            #expect(fonts == text.unicodeScalars.map { $0.value > 0x2000 })
        }
        // Two lines of them have no gap from top to bottom, and none from side to side.
        let text = "┃┃\n┃┃\n━━", layout = TextLayout(StyledText(text, TextStyle(own, size: 40)))
        var cache = GlyphCache(), bitmap = Bitmap(width: Int(layout.width), height: Int(layout.height), filledWith: [1, 1, 1, 1])
        bitmap.draw(layout, with: &cache)
        func dark(_ x: Int, _ y: Int) -> Bool { bitmap.pixels[(y &* bitmap.width &+ x) &* 4] < 40 }
        #expect(bitmap.width == 48 && bitmap.height == 168)
        for y in 0..<112 { #expect(dark(12, y) && dark(36, y), "\(y)") }
        for x in 0..<48 { #expect(dark(x, 140), "\(x)") }
        #expect(!dark(24, 50))
    }
}
