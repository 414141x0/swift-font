// Paragraph layout: properties that must hold for any text, checked on text in many scripts.

import Foundation
import Testing
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontUnicode


private func font(_ path: String, axes: [(FontCore.Tag, Float)] = []) throws -> TextFont {
    try TextFont(data: Samples.bytes(path), axes: axes)
}

private struct Fonts {
    let roboto, amiri, devanagari: TextFont
    var all: FontCascade { FontCascade([roboto, amiri, devanagari]) }
    init() throws {
        roboto = try font("Fonts/Roboto-Regular.ttf")
        amiri = try font("Fonts/Amiri-Regular.ttf")
        devanagari = try font("Fonts/NotoSansDevanagari-Regular.ttf")
    }
}

private let samples = [
    "The quick brown fox jumps over the lazy dog. AVAWAY To Ty office affliction.",
    "Hello مرحبا بالعالم world, (العربية) 123 and more نص عربي here.",
    "كان يا ما كان في قديم الزمان ملك له ثلاث بنات، وكانت الصغرى أجملهن.",
    "हिन्दी में लिखा हुआ पाठ क्षत्रिय किताब and English mixed in.",
    "e\u{301}te\u{301} Donaudampf\u{AD}schiffahrts\u{AD}gesellschaft supercalifragilisticexpialidocious",
    "\none\n\n \ntwo\r\n\r\nthree\u{2029}four\u{2028}five\n",
    "   leading and trailing   \t tabs\tand   spaces   ",
    "",
]

@Suite("Text layout")
struct TextLayoutTests {
    private func layout(_ text: String, _ width: Float, _ change: (inout ParagraphStyle) -> Void = { _ in }) throws -> TextLayout {
        var style = ParagraphStyle()
        change(&style)
        return TextLayout(StyledText(text, TextStyle(try Fonts().all, size: 20), paragraph: style), width: width)
    }

    @Test("Lines cover the text and fit the width", arguments: samples)
    func coverage(text: String) throws {
        for wrapping in [LineWrapping.greedy, .optimal, .balanced] {
            for width in stride(from: Float(30), through: 700, by: 47) {
                let l = try layout(text, width) { $0.wrapping = wrapping }
                var end = 0
                for line in l.lines {
                    #expect(line.range.lowerBound == end)
                    end = line.range.upperBound
                    #expect(line.width <= width + 0.05, "\(wrapping) \(width)")
                }
                #expect(end == text.utf8.count)
            }
        }
    }

    /// A line must look exactly as if its text had been shaped by itself.
    @Test("Cut lines equal lines shaped alone", arguments: samples.prefix(5))
    func cuts(text: String) throws {
        let fonts = try Fonts()
        for width in stride(from: Float(25), through: 400, by: 31) {
            let whole = try layout(text, width)
            for i in whole.lines.indices {
                let line = whole.lines[i]
                let part = String(decoding: Array(text.utf8)[line.range], as: UTF8.self)
                // Letters joined across the cut look different alone, on purpose.
                if part.unicodeScalars.contains(where: { ShapingProperties($0.value).joiningType == .dualJoining }), line.range.upperBound < text.utf8.count,
                   !part.hasSuffix(" ") { continue }
                if i > 0, whole.lines[i - 1].range.upperBound > 0, Array(text.utf8)[line.range.lowerBound - 1] != 0x20 { continue }
                if part.hasSuffix("\u{AD}") { continue }
                var style = ParagraphStyle(); style.direction = whole.lines[0].isRightToLeft ? .rightToLeft : .leftToRight
                let alone = TextLayout(StyledText(part, TextStyle(fonts.all, size: 20), paragraph: style))
                #expect(abs(alone.lines[0].width - line.width) < 0.02, "“\(part)” at \(width)")
                var a: [UInt32] = [], b: [UInt32] = []
                whole.forEachGlyph(inLine: i) { a.append($0.glyph.rawValue) }
                alone.forEachGlyph(inLine: 0) { b.append($0.glyph.rawValue) }
                #expect(a == b)
            }
        }
    }

    @Test("Text fits a box of its own size", arguments: samples)
    func naturalSize(text: String) throws {
        var shaper = TextShaper()
        var l = try layout(text, .infinity)
        let natural = l.naturalWidths(shaper: &shaper)
        #expect(abs(natural.maximum - l.width) < 0.01)
        let count = l.lines.count
        l.resize(to: natural.maximum, shaper: &shaper)
        #expect(l.lines.count == count)
        l.resize(to: natural.minimum, shaper: &shaper)
        #expect(l.width <= natural.minimum + 0.05)
    }

    @Test("Carets lead back to where they came from", arguments: samples)
    func carets(text: String) throws {
        for width: Float in [120, 400, .infinity] {
            let l = try layout(text, width)
            for p in l.paragraphs {
                var offset = p.range.lowerBound
                while true {
                    let c = l.caret(at: TextPosition(offset))
                    let found = l.position(atX: c.frame.x, y: c.frame.y + c.frame.height / 2)
                    let back = l.caret(at: found)
                    // Where directions change two places share a spot, so compare the spots.
                    #expect(abs(back.frame.x - c.frame.x) < 0.02 && back.line == c.line, "offset \(offset) of “\(text)” at \(width)")
                    let next = l.offset(.character, after: offset)
                    if next <= offset || next >= p.range.upperBound { break }
                    offset = next
                }
            }
        }
    }

    @Test("Selections add up", arguments: samples)
    func selections(text: String) throws {
        let l = try layout(text, 250)
        let all = l.selection(0..<text.utf8.count).reduce(0) { $0 + $1.width }
        #expect(abs(all - l.lines.reduce(0) { $0 + Double($1.width) }) < 0.1)
        var offset = 0, sum = 0.0
        while true {
            let next = l.offset(.character, after: offset)
            if next <= offset { break }
            sum += l.selection(offset..<next).reduce(0) { $0 + $1.width }
            offset = next
        }
        #expect(abs(sum - all) < 0.2)
    }

    @Test("Arrow keys cross every line from end to end", arguments: samples)
    func arrows(text: String) throws {
        let l = try layout(text, 180)
        for i in l.lines.indices where l.lines[i].width > 0 {
            var goal: Double?
            var at = l.position(atX: -100, y: (l.lines[i].top + l.lines[i].bottom) / 2)
            var x = l.caret(at: at).frame.x, steps = 0
            #expect(abs(x - l.lines[i].x) < 0.02)
            while steps < 500 {
                let next = l.move(at, .right, goal: &goal)
                let c = l.caret(at: next)
                if c.line != i || next == at { break }
                #expect(c.frame.x > x)
                x = c.frame.x; at = next; steps += 1
            }
            // Spaces at the end of a paragraph go on past the visible text.
            let end = l.lines[i].end
            #expect(x > end - 0.02 && (x < end + 0.02 || text.hasSuffix(" ")), "line \(i) of “\(text)”")
        }
    }

    @Test("Right-to-left text is reordered and aligned")
    func bidi() throws {
        let l = try layout("abc אבג def", 500)
        #expect(!l.lines[0].isRightToLeft && l.lines[0].x == 0)
        let r = try layout("مرحبا abc", 500)
        #expect(r.lines[0].isRightToLeft && abs(r.lines[0].end - 500) < 0.01)
        var first: PlacedGlyph?
        r.forEachGlyph { if first == nil { first = $0 } }
        #expect(first?.textOffset == "مرحبا ".utf8.count)
    }

    @Test("Justified lines reach both edges")
    func justification() throws {
        let l = try layout(samples[0] + " " + samples[0], 260) { $0.alignment = .justified }
        for line in l.lines.dropLast() { #expect(line.x == 0 && abs(line.width - 260) < 0.01) }
        let last = try #require(l.lines.last)
        #expect(last.width < 260)
        // The ink agrees with the numbers.
        for i in l.lines.indices.dropLast() {
            var end = 0.0
            l.forEachGlyph(inLine: i) { g in
                if g.font.glyph(for: 0x20) == g.glyph.rawValue { return }
                end = g.x + Double(Float(g.font.shaping.horizontalAdvance(of: g.glyph.rawValue)) * g.size / g.font.metrics.unitsPerEm)
            }
            #expect(abs(end - 260) < 1.5)
        }
    }

    @Test("Better wrapping")
    func wrapping() throws {
        let text = "In olden times when wishing still helped one, there lived a king whose daughters were all beautiful, and the youngest was so beautiful that the sun itself was astonished whenever it shone in her face."
        func raggedness(_ l: TextLayout) -> Float { l.lines.dropLast().reduce(0) { $0 + (300 - $1.width) * (300 - $1.width) } }
        let greedy = try layout(text, 300), best = try layout(text, 300) { $0.wrapping = .optimal }
        #expect(raggedness(best) <= raggedness(greedy))
        let balanced = try layout("A heading that is just a little too long for it", 300) { $0.wrapping = .balanced }
        let plain = try layout("A heading that is just a little too long for it", 300)
        #expect(balanced.lines.count == plain.lines.count)
        #expect(balanced.width < plain.width)
    }

    @Test("Soft hyphens show only where a line ends")
    func hyphens() throws {
        let fonts = try Fonts(), hyphen = fonts.roboto.glyph(for: 0x2010) != 0 ? fonts.roboto.glyph(for: 0x2010) : fonts.roboto.glyph(for: 0x2D)
        func count(_ l: TextLayout) -> Int { var n = 0; l.forEachGlyph { if $0.glyph.rawValue == hyphen { n += 1 } }; return n }
        #expect(try count(layout("Donaudampf\u{AD}schiffahrt", .infinity)) == 0)
        let l = try layout("Donaudampf\u{AD}schiffahrt", 130)
        #expect(l.lines.count == 2 && count(l) == 1)
    }

    @Test("Truncation", arguments: [TextTruncation.start, .middle, .end])
    func truncation(mode: TextTruncation) throws {
        let fonts = try Fonts(), dots = fonts.roboto.glyph(for: 0x2026)
        var options = LayoutOptions()
        options.maximumLines = 1; options.truncation = mode
        for text in [samples[0], samples[1], "word\nanother"] {
            for width: Float in [60, 150, 300] {
                let l = TextLayout(StyledText(text, TextStyle(fonts.all, size: 20)), width: width, options: options)
                #expect(l.isTruncated && l.lines.count == 1 && l.lines[0].width <= width + 0.05)
                var ids: [UInt32] = []
                l.forEachGlyph { ids.append($0.glyph.rawValue) }
                #expect(ids.filter { $0 == dots }.count == 1)
            }
        }
        let short = TextLayout(StyledText("Hi", TextStyle(fonts.all, size: 20)), width: 300, options: options)
        #expect(!short.isTruncated)
    }

    @Test("Tabs")
    func tabs() throws {
        let l = try layout("a\tb\t12.5", 600) { $0.tabStops = [TabStop(at: 100), TabStop(at: 200, .decimal)]; $0.tabInterval = 50 }
        var x: [Int: Double] = [:]
        l.forEachGlyph { x[$0.textOffset] = $0.x }
        #expect(x[2] == 100)
        #expect(abs((x[6] ?? 0) - 200) < 0.01)
        let plain = try layout("a\tb", 600) { $0.tabInterval = 50 }
        plain.forEachGlyph { if $0.textOffset == 2 { #expect($0.x == 50) } }
    }

    @Test("Each character gets the first font that has it")
    func fallback() throws {
        let fonts = try Fonts()
        var used: [ObjectIdentifier] = []
        let l = TextLayout(StyledText("a م क", TextStyle(fonts.all)))
        l.forEachGlyph { if used.last != ObjectIdentifier($0.font) { used.append(ObjectIdentifier($0.font)) } }
        #expect(Set(used) == Set([fonts.roboto, fonts.amiri, fonts.devanagari].map(ObjectIdentifier.init)))
        let cascade = FontCascade([fonts.roboto]) { $0.scalars == [0x915] ? fonts.devanagari : nil }
        var last: TextFont?
        TextLayout(StyledText("aक", TextStyle(cascade))).forEachGlyph { last = $0.font }
        #expect(last === fonts.devanagari)
    }

    @Test("Styles that only differ in tag shape as one")
    func tags() throws {
        let fonts = try Fonts()
        var text = StyledText("AVAV", TextStyle(fonts.roboto, size: 20))
        let plain = TextLayout(text).width
        text.restyle(1..<2) { $0.tag = 7 }
        let l = TextLayout(text)
        var tags: [Int] = []
        l.forEachGlyph { tags.append($0.tag) }
        #expect(tags == [0, 7, 0, 0] && l.width == plain)
        text.restyle(1..<2) { $0.size = 40 }
        #expect(TextLayout(text).height > l.height)
    }

    @Test("Edits keep styles in place")
    func edits() throws {
        let fonts = try Fonts()
        var text = StyledText("hello big world", TextStyle(fonts.roboto, size: 20))
        text.restyle(6..<9) { $0.tag = 1 }
        text.replace(0..<5, with: "goodbye")
        #expect(text.style(at: 7).tag == 0 && text.style(at: 8).tag == 1 && text.style(at: 10).tag == 1 && text.style(at: 11).tag == 0)
        text.replace(8..<11, with: "")
        #expect((0..<text.count).allSatisfy { text.style(at: $0).tag == 0 })
        text.append(InlineBox(width: 30, ascent: 25))
        text.append("after")
        let l = TextLayout(text)
        #expect(l.boxes().count == 1 && l.boxes()[0].frame.width == 30)
        #expect(l.lines[0].ascent >= 25)
    }

    @Test("Vertical text")
    func vertical() throws {
        var options = LayoutOptions(); options.isVertical = true
        let l = TextLayout(StyledText("Latin 漢字", TextStyle(try Fonts().roboto, size: 20)), width: 400, options: options)
        var rotated: [Bool] = [], y = -1.0
        l.forEachGlyph { rotated.append($0.turn == .clockwise); #expect($0.y >= y); y = $0.y }
        #expect(rotated.prefix(5).allSatisfy { $0 } && !rotated.suffix(2).contains(true))
    }

    @Test("Words")
    func words() throws {
        let l = try layout("Hello, big world", .infinity)
        #expect(l.word(at: 8) == 7..<10)
        #expect(l.offset(.word, after: 0) == 5 && l.offset(.word, after: 5) == 10 && l.offset(.word, before: 16) == 11)
    }
}
