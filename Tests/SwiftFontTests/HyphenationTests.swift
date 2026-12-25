// Dividing words at the ends of lines.

import Foundation
import Testing
import FontCore
@testable import FontLayout
import FontShaper
import FontSystem

/// Those of Liang's thesis that its example goes through, and a few to make up words from.
private let english = Hyphenator(LanguageTag("en"), patterns: "hy3ph he2n hena4 hen5at 1na n2at 1tio 2io o2n .in1t 1ter 1gu a1b", exceptions: "ta-ble project")

@Suite("Hyphenation")
struct HyphenationTests {
    private func word(_ s: String) -> [UInt32] { s.unicodeScalars.map { $0.value } }

    @Test func patterns() {
        #expect(english.places(in: word("hyphenation")) == [2, 6])
        #expect(english.places(in: word("Hyphenation")) == [2, 6])
        #expect(english.places(in: word("table")) == [2])
        #expect(english.places(in: word("project")) == [])
        #expect(english.places(in: word("INTER")) == [2])
        #expect(english.places(in: word("nation")) == [2])
        #expect(english.places(in: word("ion")) == [])
    }

    @Test func system() throws {
        let h = try #require(Hyphenator.system(for: LanguageTag("en-US")))
        #expect(h.places(in: word("hyphenation")) == [2, 6])
        #expect(h.places(in: word("a")) == [])
        #expect(Hyphenator.system(for: LanguageTag("tlh")) == nil)
    }

    @Test func smallLetters() {
        for c in 0..<UInt32(0x2D00) {
            guard let s = Unicode.Scalar(c) else { continue }
            let l = Hyphenator.lowercase(c)
            if l != c, c != 0x130 { #expect(Array(s.properties.lowercaseMapping.unicodeScalars).map { $0.value } == [l], "\(String(c, radix: 16))") }
        }
        #expect(word("ÀÉŁŽŞÕĐΆΩЖЁІҐԱ").map(Hyphenator.lowercase) == word("àéłžşõđάωжёіґա"))
    }

    @Test("Lines with divided words", arguments: [LineWrapping.greedy, .optimal])
    func lines(wrapping: LineWrapping) throws {
        let font = try TextFont(data: Samples.bytes("Fonts/Roboto-Regular.ttf"))
        var style = ParagraphStyle()
        style.wrapping = wrapping
        style.hyphenators = [english]
        let source = String(repeating: "hyphenation of the internation table ", count: 14)
        var english = TextStyle(font, size: 20)
        english.language = LanguageTag("en-GB")
        var text = StyledText(source, english, paragraph: style), shaper = TextShaper(), divided = 0
        for width in stride(from: Float(60), to: 300, by: 13) {
            let l = TextLayout(text, width: width)
            #expect(l.lines.reduce(0) { $0 + $1.range.count } == source.utf8.count)
            for (i, line) in l.lines.enumerated() {
                #expect(line.width <= width + 0.05)
                let end = line.range.upperBound
                guard end < source.utf8.count, text.utf8[end - 1] != 0x20 else { continue }
                var last: UInt32 = 0
                l.forEachGlyph(inLine: i) { last = UInt32($0.glyph.rawValue) }
                if last == font.glyph(for: 0x2010) || last == font.glyph(for: 0x2D) { divided += 1 }
                // The caret after the last letter is before the hyphen.
                let caret = l.caret(at: TextPosition(end, isUpstream: true))
                #expect(caret.line == i && caret.frame.x < line.x + Double(line.width) - 3)
            }
        }
        #expect(divided > 20)
        // Typing in it gives the same as starting over.
        var l = TextLayout(text, width: 150, shaper: &shaper)
        for (at, new) in [(41, "x"), (3, " "), (200, "nation "), (205, "-"), (0, "Table ")] {
            l.update(to: { text.replace(at..<at, with: new); return text }(), TextChange(at..<at, count: new.utf8.count), shaper: &shaper)
            #expect(l.lines.map { $0.range } == TextLayout(text, width: 150).lines.map { $0.range })
        }
        // Not in a language it isn't for.
        english.language = LanguageTag("de")
        let german = TextLayout(StyledText("hyphenation hyphenation", english, paragraph: style), width: 120)
        #expect(german.lines.count == 2)
    }
}
