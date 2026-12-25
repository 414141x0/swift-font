// Lists, letter case, small capitals, and what else can be asked of a layout.

import Foundation
import Testing
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontUnicode

private func font(_ path: String) throws -> TextFont { try TextFont(data: Samples.bytes(path)) }
private func style(size: Float = 20) throws -> TextStyle {
    TextStyle(FontCascade(try ["Fonts/Roboto-Regular.ttf", "Fonts/Amiri-Regular.ttf"].map(font)), size: size)
}
private struct Glyphs: Equatable { var id: UInt32, x: Double, y: Double, offset: Int }
private func glyphs(_ l: TextLayout) -> [Glyphs] {
    var out: [Glyphs] = []
    l.forEachGlyph { out.append(Glyphs(id: $0.glyph.rawValue, x: $0.x, y: $0.y, offset: $0.textOffset)) }
    return out
}

@Suite("Lists")
struct ListTests {
    private static let numbers: [(CounterStyle, String)] = [
        (.lowerRoman, "14 xiv 1999 mcmxcix 0 0"),
        (.upperLatin, "1 A 26 Z 27 AA 703 AAA"),
        (.decimalLeadingZero, "7 07 112 112 -3 -03"),
        (.hebrew, "15 טו 16 טז 115 קטו 744 תשמד"),
        (.armenian, "1 Ա 1996 ՌՋՂԶ"),
        (.georgian, "2 ბ 1999 ჩშჟთ"),
        (.thai, "120 ๑๒๐"),
        (.chinese, "0 零 10 十 11 十一 20 二十 101 一百零一 110 一百一十 2005 二千零五 1010 一千零一十"),
        (.japanese, "10 十 111 百十一 2005 二千五"),
        (.footnote, "1 * 5 ** 6 ††"),
        (.circledDecimal, "3 ③ 21 21"),
        (.disc, "9 •"),
    ]
    @Test("Numbers in many systems", arguments: 0..<numbers.count)
    func counters(k: Int) {
        let (style, text) = Self.numbers[k], parts = text.split(separator: " ")
        for i in stride(from: 0, to: parts.count, by: 2) { #expect(style.text(Int(parts[i])!) == parts[i + 1]) }
    }

    @Test func numbering() throws {
        var text = StyledText("a\nb\nb1\nb2\nmore of b2\nc\nplain\nnew\nother", try style())
        let lines = [ListMarker(.decimal), ListMarker(.decimal), ListMarker(.lowerLatin, level: 1, suffix: ")"), ListMarker(.lowerLatin, level: 1, suffix: ")"), ListMarker(.none, level: 1), ListMarker(.decimal), nil, ListMarker(.decimal),
                     { var m = ListMarker(.decimal); m.identifier = 1; m.start = 7; return m }()]
        for (k, p) in TextLayout(text).paragraphs.enumerated() { text.restyleParagraphs(p.range) { $0.list = lines[k] } }
        let layout = TextLayout(text, width: 400)
        #expect(layout.markers().map(\.text) == ["1.", "2.", "a)", "b)", "3.", "1.", "7."])
        // The text starts where the levels say, and each marker ends a little before.
        #expect(layout.lines.map(\.x) == [28, 28, 56, 56, 56, 28, 0, 28, 28])
        for m in layout.markers() { #expect(abs(m.frame.maxX + 6 - layout.lines[layout.lines.firstIndex { $0.paragraph == m.paragraph }!].x) < 0.01) }
        var marked = 0
        layout.forEachGlyph { if $0.isMarker { marked += 1 } }
        #expect(marked == 14)
        text.restyleParagraphs(4..<12) { $0.list!.showsParents = true }
        #expect(TextLayout(text).markers()[2].text == "2.a)")
    }

    @Test func rightToLeft() throws {
        var paragraph = ParagraphStyle()
        paragraph.list = ListMarker(.arabicIndic)
        let layout = TextLayout(StyledText("مرحبا\nسلام", try style(), paragraph: paragraph), width: 300), markers = layout.markers()
        #expect(markers.map(\.text) == ["١.", "٢."])
        #expect(markers.allSatisfy { $0.frame.x >= 300 - 28 + 5.99 } && layout.lines[0].end < 300 - 27.9)
    }

    @Test("Edits renumber what follows")
    func editing() throws {
        var e = TextEditor(StyledText("", try style()), width: 300), shaper = TextShaper()
        e.startsLists = true
        func markers(_ e: borrowing TextEditor) -> [String] { e.layout.markers().map(\.text) }
        for c in "3. one\ntwo\nthree" { e.insert(String(c)) }
        #expect(e.text.string == "one\ntwo\nthree" && markers(e) == ["3.", "4.", "5."])
        e.indent(); #expect(markers(e) == ["3.", "4.", "3."])
        e.insert("\n"); e.insert("\n")
        #expect(e.text.string == "one\ntwo\nthree\n" && markers(e) == ["3.", "4.", "3.", "5."])
        e.insert("\n"); #expect(markers(e) == ["3.", "4.", "3."])
        e.selection = TextSelection(TextPosition(4))
        e.delete(); #expect(e.text.string == "one\ntwo\nthree\n" && markers(e) == ["3.", "3."])
        e.undo(); #expect(markers(e) == ["3.", "4.", "3."])
        e.selection = TextSelection(0..<4); e.delete(); #expect(markers(e) == ["3.", "3."])
        #expect(glyphs(e.layout) == glyphs(TextLayout(e.text, width: 300, shaper: &shaper)))
    }
}

@Suite("Letter forms")
struct LetterFormTests {
    private func ids(_ text: String, _ s: TextStyle) -> [UInt32] { glyphs(TextLayout(StyledText(text, s))).map(\.id) }

    @Test func casesAreOnlyShown() throws {
        var s = try style()
        s.letterCase = .uppercase
        let layout = TextLayout(StyledText("Straße ﬁn", s)), plain = try style()
        #expect(glyphs(layout).map(\.id) == ids("STRASSE FIN", plain))
        #expect(abs(layout.width - TextLayout(StyledText("STRASSE FIN", plain)).width) < 0.01)
        // Both S belong to the ß, whose bytes are 4 and 5.
        #expect(glyphs(layout).map(\.offset) == [0, 1, 2, 3, 4, 4, 6, 7, 8, 8, 11])
        #expect(layout.offset(.character, after: 4) == 6)
        s.letterCase = .capitalized
        #expect(ids("hello wide world", s) == ids("Hello Wide World", plain))
        s.letterCase = .uppercase; s.language = LanguageTag("tr")
        #expect(ids("izmir", s) == ids("İZMİR", plain))
    }

    @Test func smallCapitals() throws {
        var s = try style()
        s.capitals = .small
        // Roboto has its own.
        #expect(s.fonts.fonts[0].shaping.face.font.hasTable(.gsub))
        #expect(ids("Abc", s) != ids("Abc", try style()))
        // Amiri has none, so they are made of capitals.
        var plain = TextStyle(s.fonts.fonts[1], size: 20)
        let capitals = ids("ABC", plain)
        plain.capitals = .small
        var sizes: [Float] = []
        let layout = TextLayout(StyledText("Abc", plain))
        layout.forEachGlyph { sizes.append($0.size) }
        #expect(glyphs(layout).map(\.id) == capitals && sizes == [20, 16, 16])
        #expect(layout.height == TextLayout(StyledText("ABC", TextStyle(s.fonts.fonts[1], size: 20))).height)
        plain.capitals = .allSmall
        sizes = []
        TextLayout(StyledText("Abc", plain)).forEachGlyph { sizes.append($0.size) }
        #expect(sizes == [16, 16, 16])
    }

    @Test("Typing into a long paragraph with changed letters gives what laying it out does")
    func editing() throws {
        var plain = try style()
        plain.letterCase = .uppercase
        var small = try style()
        small.capitals = .small
        var words = StyledText("", plain)
        for i in 0..<300 { words.append("straße Word\(i) ", i % 3 == 0 ? small : i % 3 == 1 ? plain : try style()) }
        var shaper = TextShaper(), layout = TextLayout(words, width: 500, shaper: &shaper)
        for at in [900, 1500, 40, 2222] {
            let change = words.replace(at..<at, with: "ßx ")
            layout.update(to: words, change, shaper: &shaper)
            #expect(glyphs(layout) == glyphs(TextLayout(words, width: 500, shaper: &shaper)))
        }
    }
}

@Suite("Around the text")
struct SurroundingsTests {
    @Test func invisibles() throws {
        let layout = TextLayout(StyledText("a b\tc\u{200D}d\r\ne\u{A0}f", try style()))
        #expect(layout.invisibles().map(\.symbol) == ["·", "→", "ZWJ", "↵", "°"])
        #expect(layout.invisibles(.lineBreaks).map(\.textOffset) == [9])
        #expect(abs(layout.invisibles(.spaces)[0].frame.x - layout.caret(at: TextPosition(1)).frame.x) < 0.01)
    }

    @Test func limitsAndGroups() throws {
        var options = LayoutOptions()
        let text = StyledText(String(repeating: "word ", count: 60), try style())
        let all = TextLayout(text, width: 200), lineHeight = Float(all.height) / Float(all.lines.count)
        options.maximumHeight = lineHeight * 3.5; options.truncation = .end
        let cut = TextLayout(text, width: 200, options: options)
        #expect(cut.lines.count == 3 && cut.isTruncated && cut.lines[2].isTruncated)
        options.maximumHeight = 1
        #expect(TextLayout(text, width: 200, options: options).lines.count == 1)
        options.maximumHeight = Float(all.height)
        #expect(!TextLayout(text, width: 200, options: options).isTruncated)

        options = LayoutOptions(); options.joinsParagraphs = true
        let joined = TextLayout(StyledText("one\ntwo\r\nthree", try style()), options: options)
        #expect(joined.lines.count == 1 && joined.paragraphs.count == 1)
        #expect(glyphs(joined).map(\.id) == glyphs(TextLayout(StyledText("one two  three", try style()))).map(\.id))

        var grouped = ParagraphStyle()
        grouped.spacingBefore = 10; grouped.spacingAfter = 10; grouped.group = 1; grouped.groupSpacing = 2
        let boxes = TextLayout(StyledText("a\nb\nc", try style(), paragraph: grouped), width: 100)
        #expect(boxes.groups().count == 1 && boxes.groups()[0].paragraphs == 0..<3 && abs(Float(boxes.height) - 3 * lineHeight - 4) < 0.01)
        #expect(boxes.groups()[0].frame.width == 100)
    }

    @Test func wordsAndPadding() throws {
        var text = StyledText("see New York City now", try style())
        text.restyle(4..<17) { $0.unit = .word; $0.tag = 3 }
        let layout = TextLayout(text, width: 130)
        #expect(layout.word(at: 9) == 4..<17 && layout.offset(.word, after: 4) == 17)
        #expect(layout.lines.map { text.string($0.range) } == ["see ", "New York City ", "now"])
        let caret = layout.caret(at: TextPosition(9))
        #expect(layout.tag(atX: caret.frame.x + 1, y: caret.frame.y + 3) == 3 && layout.tag(atX: 129, y: 3) == nil)
        text.restyle(4..<17) { $0.unit = nil; $0.padding = InlinePadding(start: 5, end: 7, top: 2, bottom: 1) }
        let padded = TextLayout(text), plain = TextLayout(StyledText("see New York City now", try style()))
        #expect(abs(padded.width - plain.width - 12) < 0.01)
        let box = padded.frames(of: 4..<17)[0], bare = plain.selection(4..<17)[0]
        #expect(abs(box.width - bare.width - 12) < 0.05 && box.height == bare.height + 3 && box.y == -2)
    }

    @Test func hyphensAndLastLines() throws {
        var s = try style(), paragraph = ParagraphStyle(.justified)
        s.insertsHyphens = false
        let narrow = TextLayout(StyledText("extra\u{AD}ordinary", s), width: 80)
        s.insertsHyphens = true
        #expect(narrow.lines.count == 2 && glyphs(narrow).count + 1 == glyphs(TextLayout(StyledText("extra\u{AD}ordinary", s), width: 80)).count)
        paragraph.justifiesLastLine = true
        let layout = TextLayout(StyledText("one two", try style(), paragraph: paragraph), width: 300)
        #expect(abs(layout.lines[0].width - 300) < 0.01)
    }

    @Test func mongolianOrder() throws {
        var options = LayoutOptions()
        options.isVertical = true
        let text = StyledText("one\ntwo\nthree", try style()), right = TextLayout(text, options: options)
        options.stacksRightward = true
        let left = TextLayout(text, options: options)
        #expect(left.caret(at: TextPosition(0)).frame.x < left.caret(at: TextPosition(8)).frame.x)
        #expect(right.caret(at: TextPosition(0)).frame.x > right.caret(at: TextPosition(8)).frame.x)
        for l in [left, right] {
            for at in [1, 5, 9] { let c = l.caret(at: TextPosition(at)).frame; #expect(l.position(atX: c.x + c.width / 2, y: c.y).offset == at) }
        }
        var goal: Double?
        #expect(left.move(TextPosition(1), .right, goal: &goal).offset == 5)
    }

    @Test func baselines() throws {
        let s = try style(), small = try style(size: 10)
        #expect(abs(small.aligned(with: s, at: .capitals).baselineOffset - BaselineReference.capitals.height(in: s.fonts.fonts[0], size: 10)) < 0.01)
        let box = InlineBox(width: 10, height: 30, of: s)
        #expect(box.ascent + box.descent == 30 && abs(box.ascent - 15 - BaselineReference.capitalsCenter.height(in: s.fonts.fonts[0], size: 20)) < 0.01)
        let layout = TextLayout(StyledText("H", s)), y = layout.offset(in: 100, .center, edges: .capitals)
        let height = BaselineReference.capitals.height(in: s.fonts.fonts[0], size: 20)
        #expect(abs(y + layout.lines[0].baseline - Double(height) / 2 - 50) < 0.01)
    }

    @Test func missing() throws { #expect(TextLayout(StyledText("ab漢c", try style())).missingCharacters == [2]) }
}
