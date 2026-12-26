// The examples in the documentation, with nothing but the one import that they ask for.

import ImageCodecs
import SwiftFont
import Testing

@Suite("Examples")
struct ExampleTests {
    let font: Font
    init() throws { font = try #require(Font("Helvetica Neue", size: 48)) }

    @Test func shaping() throws {
        let run = font.shape("Hello, AV!")
        #expect(run.glyphs.count == 10 && run.direction == .leftToRight && run.script == .latin)
        // Kerning is on, unless told otherwise.
        #expect(run.advance.x < font.shape("Hello, AV!", features: ["-kern"]).advance.x)
        // The same as a line of text says.
        let line = Line(AttributedText("Hello, AV!", TextAttributes(font)))
        #expect(abs(line.bounds.width - run.advance.x) < 0.01)
        #expect(!font.path(of: run).isEmpty)
        #expect(try #require(Font("Geeza Pro", size: 20)).shape("مرحبا").direction == .rightToLeft)

        var buffer = ShapeBuffer()
        #expect(font.shape("Hello, AV!", with: &buffer) == run && font.shape("Hello, AV!", with: &buffer) == run)
    }

    @Test func partsOfText() throws {
        let arial = try #require(Font("Arial", size: 20)), text = Array("😀بيه".utf16)
        let whole = arial.shape("بيه"), last = arial.shape(utf16: text, range: 4..<5)
        // Letters join those outside of the range.
        #expect(last.glyphs.map(\.textOffset) == [4] && last.glyphs.first?.id == whole.glyphs.first?.id)
        #expect(arial.shape("ه").glyphs.first?.id != last.glyphs.first?.id)
        #expect(font.shape(utf16: Array("a😀b".utf16)).glyphs.map(\.textOffset) == [0, 1, 3])
    }

    @Test func features() {
        #expect(FontFeature(parsing: "-liga") == FontFeature(.liga, 0))
        #expect(FontFeature(parsing: "aalt=2") == FontFeature("aalt", 2))
        #expect(FontFeature(parsing: " 'ss01' on ") == FontFeature("ss01"))
        #expect(FontFeature(parsing: "kern[3:5]=0") == FontFeature(.kern, 0, from: 3, to: 5))
        #expect(FontFeature(parsing: "kern[3]") == FontFeature(.kern, 1, from: 3, to: 4))
        #expect(FontFeature(parsing: "kern[:5] off") == FontFeature(.kern, 0, from: 0, to: 5))
        for bad in ["", "-", "toolong", "liga=", "liga=x", "kern[3", "'ss01", "kern=99999999999"] { #expect(FontFeature(parsing: bad) == nil, "\(bad)") }
    }

    @Test func variations() throws {
        let system = try #require(Font(FontDescriptor(family: "Skia"), size: 20)), axis = try #require(system.axes.first { $0.tag == .wght })
        let bold = system.withVariation([.wght: axis.maximum])
        // Its axis isn't in the usual numbers, but regular is regular.
        #expect(system.variation.allSatisfy { $0.value == 1 } && system.weight == 400 && system.width == 100)
        #expect(bold.shape("Weight").advance.x > system.shape("Weight").advance.x)
    }

    @Test func glyphs() throws {
        let start = "fi".unicodeScalars.map { font.glyph(for: $0).rawValue }
        let all = try FontSubsetter.glyphs(of: font.file, reachableFrom: start)
        #expect(Set(start).isSubset(of: all))
        for features in [[], ["dlig", "smcp"]] as [[FontFeature]] { #expect(font.shape("fi", features: features).glyphs.allSatisfy { all.contains($0.id.rawValue) }) }
    }

    @Test func drawing() throws {
        var text = StyledText("Hello, ", TextStyle(font.withSize(32)))
        text.append("world", TextStyle(font.withSize(40)))
        let layout = TextLayout(text, width: 300)
        var bitmap = Bitmap(width: 300, height: Int(layout.height.rounded(.up)), filledWith: [1, 1, 1, 1])
        var cache = GlyphCache()
        bitmap.draw(layout, with: &cache)
        #expect(bitmap.pixels.contains { $0 < 128 })
        #expect(PNG.encode(bitmap).count > 100)
    }

    @Test func editing() {
        var editor = TextEditor(StyledText("Hello", TextStyle(font.withSize(16))), width: 300)
        editor.move(.document, forward: true)
        editor.insert(", world")
        editor.move(.word, forward: false, extending: true)
        #expect(editor.selectedText.string == "world")
        editor.insert("you")
        #expect(editor.text.string == "Hello, you")
        editor.undo()
        #expect(editor.text.string == "Hello, world")
    }

    @Test func markup() throws {
        let change: (MarkupElement, inout TextStyle) -> Void = { e, style in
            if e.name == "b" { style.size *= 2 }
            if let id = e["id"] { style.tag = Int(id) ?? -1 }
        }
        let style = TextStyle(font.withSize(10))
        let text = try StyledText(markup: "a <b>b<c id='3'>c</c>d</b>&lt;&#x4E16;<br/>e", style, change)
        #expect(text.string == "a bcd<世e")
        #expect([0, 2, 3, 4, 5, 9].map { text.style(at: $0).size } == [10, 20, 20, 20, 10, 10])
        #expect([2, 3, 4].map { text.style(at: $0).tag } == [0, 3, 0])
        for (bad, offset) in [("<b>a", 4), ("a</b>", 1), ("<b>a</c>", 4), ("a & b", 2), ("<b", 0), ("< b>", 1), ("<b x>", 4), ("<b x='", 0), ("&#xD800;", 0)] {
            #expect(throws: MarkupError(offset: offset), "\(bad)") { try StyledText(markup: bad, style, change) }
        }
    }
}
