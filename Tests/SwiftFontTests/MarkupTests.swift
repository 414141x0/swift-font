// Font descriptions, markup, and what is drawn besides letters.

import Foundation
import Testing
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontText
import FontUnicode

private func face(_ path: String) throws -> TextFont { try TextFont(data: Samples.bytes(path)) }
private func source() throws -> FontSource {
    FontSource(try ["Fonts/Roboto-Regular.ttf", "Fonts/Amiri-Regular.ttf"].map(face))
}

/// Remembers what is filled.
private struct Boxes: PaintSink {
    var boxes: [(box: Rect2D, color: RGBA)] = [], transforms: [AffineTransform2D] = [.identity]
    mutating func push(_ t: AffineTransform2D) { transforms.append(transforms.last!.concatenated(t)) }
    mutating func popTransform() { transforms.removeLast() }
    mutating func pushClip(_ path: Path, _ rule: FillRule) {}
    mutating func popClip() {}
    mutating func paint(_ paint: Paint) {}
    mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) { if case .color(let c) = paint { boxes.append((path.bounds(transforms.last!), c)) } }
    mutating func pushGroup() {}
    mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {}
    mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) {}
}

@Suite("Markup")
struct MarkupTests {
    @Test("Descriptions of fonts", arguments: [
        "Noto Sans,Helvetica Semi-Bold Italic Condensed 12.5", "Sans 10", "Sans", "Normal", "Bold 12", "Futura Bold, 12", "Univers 55,", "Foo Light Small-Caps", "Inter 14 @opsz=20,wght=450 #tnum=1,liga=0",
    ])
    func descriptions(text: String) {
        let d = FontDescriptor(text)
        #expect(d.text == text && FontDescriptor(d.text) == d)
    }
    @Test func descriptionParts() {
        let d = FontDescriptor("Avenir Next , Sans  semibold oblique 12px")
        #expect(d.family == "Avenir Next" && d.cascade.map(\.family) == ["Sans"] && d.weight == 600 && d.traits == [.italic, .bold] && d.size == 12)
        #expect(FontDescriptor("Futura Bold, 12").family == "Futura Bold")
        #expect(FontDescriptor("x #-liga,ss01,cv02=3").features == [FontFeature(.liga, 0), FontFeature("ss01"), FontFeature("cv02", 3)])
    }

    @Test func spans() throws {
        let source = try source(), base = TextAttributes(try #require(Font("Roboto", size: 10, in: source)))
        let markup = "a<b>b</b><span foreground='#f00' size='larger' underline='error' rise='2048'>c<small>d</small></span><span font_desc='Amiri 20' letter_spacing='1024' alpha='50%'>e<span size='50%'>f</span></span><sup>g</sup><span line_height='2' text-transform='uppercase' show='spaces|ignorables'>h</span>"
        let t = try AttributedText(markup: markup, base, in: source)
        #expect(t.string == "abcdefgh")
        func at(_ i: Int) -> TextAttributes { t.attributes(at: i).attributes }
        #expect(at(1).font.weight == 700 && at(0).font.weight == 400)
        #expect(at(2).foregroundColor == [1, 0, 0, 1] && at(2).font.size == 12 && at(2).underline == .wave && at(2).baselineOffset == 2)
        #expect(at(3).font.size == 10 && at(3).baselineOffset == 2)
        #expect(at(4).font.familyName == "Amiri" && at(4).font.size == 20 && at(4).tracking == 1 && at(4).foregroundColor == [0, 0, 0, 0.5])
        #expect(at(5).font.size == 10 && at(6).superscript == 1)
        #expect(at(7).letterCase == .uppercase && at(7).shows == [.spaces, .ignorables])
        let f = at(7).font
        let line = Line(t[7..<8])
        #expect(abs(line.bounds.ascent + line.bounds.descent - 2 * (f.ascent + f.descent + f.leading)) < 0.01)
        // Written and read again it is the same.
        let again = try AttributedText(markup: t.markup, base, in: source)
        #expect(again.markup == t.markup && again.string == t.string)
        for wrong in ["<c>a</c>", "<b x='1'>a</b>", "a<span colour='red'>b</span>", "<span foreground='nocolour'>a</span>", "<b>a</i>"] {
            #expect(throws: MarkupError.self) { try AttributedText(markup: wrong, base, in: source) }
        }
    }

    @Test func mnemonics() throws {
        let source = try source(), base = TextAttributes(try #require(Font("Roboto", size: 10, in: source)))
        let (text, key) = try AttributedText.mnemonic(markup: "Save _<i>As</i> a__b", base, in: source)
        #expect(text.string == "Save As a_b" && key == "A" && text.attributes(at: 5).attributes.underline == .low && text.attributes(at: 6).attributes.underline == nil)
    }

    @Test func colors() {
        #expect(RGBA(css: "#f80") == [1, 136 / 255, 0, 1] && RGBA(css: "RebeccaPurple") == RGBA(css: "#663399") && RGBA(css: "#ffff88880000") == RGBA(css: "#ff8800"))
        #expect(RGBA(css: "rgb(255 0 0 / 50%)") == [1, 0, 0, 0.5] && RGBA(css: "#12") == nil && RGBA(css: "red green") == nil)
    }

    @Test func listsAndLines() throws {
        let source = try source()
        var a = TextAttributes(try #require(Font("Roboto", size: 10, in: source)), color: [0, 0, 1, 1]), p = ParagraphStyle(), painter = TextPainter()
        p.list = ListMarker(.decimal)
        var t = Typesetter(AttributedText("one\ntwo three four five six\nx", a, paragraph: p))
        let second = t.line(4..<13)
        #expect(second.bounds == t.line(4..<12).bounds || second.bounds.width > 0)
        var sink = Boxes()
        second.draw(at: .zero, with: &painter, into: &sink)
        // "2." ends six points before the text.
        let left = sink.boxes.filter { $0.box.maxX <= -5 }
        #expect(left.count == 2 && left.allSatisfy { $0.color == [0, 0, 1, 1] })
        sink = Boxes()
        t.line(13..<17).draw(at: .zero, with: &painter, into: &sink)
        #expect(sink.boxes.allSatisfy { $0.box.minX > -1 })

        // Lines below and above, and marks for spaces.
        a.underline = .wave; a.overline = .single; a.overlineColor = [1, 0, 0, 1]; a.shows = .all
        sink = Boxes()
        Line(AttributedText("a b", a)).draw(at: .zero, with: &painter, into: &sink)
        #expect(sink.boxes.contains { $0.color == [1, 0, 0, 1] && $0.box.maxY < -5 } && sink.boxes.contains { $0.color.w == 0.4 } && sink.boxes.contains { $0.box.minY > 0 && $0.box.maxX - $0.box.minX > 10 })
        a = TextAttributes(a.font); a.showsMissingCharacters = true
        sink = Boxes()
        Line(AttributedText("漢", a)).draw(at: .zero, with: &painter, into: &sink)
        #expect(sink.boxes.count == 5)
    }

    @Test func languages() throws {
        #expect(LanguageTag("ru").scripts.first == .cyrillic && LanguageTag("ja").scripts.contains(.hiragana) && LanguageTag("ja").scripts.last == .han)
        #expect(LanguageTag("de-CH").sampleText.hasPrefix("Zwölf") && LanguageTag("zh-TW").sampleText.contains("權") && LanguageTag("am").sampleText.count == 24)
        for l in ["de", "fr", "pl", "cs", "tr", "vi", "ru", "uk", "bg", "el", "he", "hi", "th", "ka"] {
            let known = try #require(LanguageCharacters(LanguageTag(l))), text = Array(LanguageTag(l).sampleText.unicodeScalars).filter { ![.common, .inherited].contains(ShapingProperties($0.value).script) }
            #expect(text.allSatisfy { known.characters.contains($0.value) || known.characters.contains(LetterCase.lowercase.map($0.value)[0]) }, "\(l)")
        }
        let font = try #require(Font("Roboto", size: 10, in: try source()))
        #expect(4...6 ~= font.characterWidth() && abs(font.digitWidth - 5.6) < 0.1)
    }
}
