// Quick ways to do something must give what the long way gives, checked on random text.

import Foundation
import Testing
import FontCore
@testable import FontLayout
import FontParser
import FontShaper
import FontSystem
@testable import FontUnicode

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ z >> 30) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ z >> 27) &* 0x94D0_49BB_1331_11EB
        return z ^ z >> 31
    }
}


private func cascade() throws -> FontCascade {
    FontCascade(try ["Fonts/Roboto-Regular.ttf", "Fonts/Amiri-Regular.ttf",
                     "Fonts/NotoSansDevanagari-Regular.ttf"].map {
        try TextFont(data: Samples.bytes($0), axes: [])
    })
}

private let pieces = [
    "word", "To", "AVA", "office", "a", "é", "“", "”", "’", "—", "…", "-", "(", ")", ",", ". ", "3.14", "$5", "%", "/", "!", " ", " ", " ", " ", "  ",
    "\n", "\r\n", "\r", "\t", "\u{2028}", "\u{2029}", "\u{85}", "مرحبا", " العالم ", "क्षत्रिय", "किताब ", "e\u{301}", "\u{301}", "\u{200D}", "\u{AD}", "👍", "漢字",
    "\u{A0}", "\u{200B}", "\u{FE0F}", "\u{1}", "\u{7F}",
]

private func text(_ random: inout Random, _ count: Int, plain: Bool = false) -> String {
    (0..<count).map { _ in (plain ? pieces.prefix(26) : pieces[...]).randomElement(using: &random)! }.joined()
}

private func difference(_ a: TextLayout, _ b: TextLayout) -> String? {
    if a.lines.count != b.lines.count { return "\(a.lines.count) and \(b.lines.count) lines" }
    if a.paragraphs.count != b.paragraphs.count { return "\(a.paragraphs.count) and \(b.paragraphs.count) paragraphs" }
    if abs(a.height - b.height) > 0.01 || abs(a.width - b.width) > 0.01 { return "size" }
    for i in a.lines.indices {
        let l = a.lines[i], m = b.lines[i]
        if l.range != m.range || l.paragraph != m.paragraph { return "line \(i) has \(l.range), \(m.range)" }
        if abs(l.x - m.x) > 0.01 || abs(l.width - m.width) > 0.01 || abs(l.baseline - m.baseline) > 0.01 { return "line \(i) is elsewhere" }
        var g: [(UInt32, Double, Double)] = [], h = g, looks: [[Int]] = [], others = looks
        a.forEachGlyph(inLine: i) { g.append(($0.glyph.rawValue, $0.x, $0.y)); looks.append([$0.tag, Int($0.size * 8), $0.textOffset]) }
        b.forEachGlyph(inLine: i) { h.append(($0.glyph.rawValue, $0.x, $0.y)); others.append([$0.tag, Int($0.size * 8), $0.textOffset]) }
        if looks != others { return "styles in line \(i)" }
        if g.count != h.count { return "line \(i) has \(g.count) and \(h.count) glyphs" }
        for k in g.indices where g[k].0 != h[k].0 || abs(g[k].1 - h[k].1) > 0.02 || abs(g[k].2 - h[k].2) > 0.02 { return "glyph \(k) of line \(i)" }
    }
    for p in a.paragraphs.indices where a.paragraphs[p].range != b.paragraphs[p].range { return "range of paragraph \(p)" }
    return nil
}

@Suite("Fast paths")
struct FastPathTests {
    /// Asking what was looked at turns off everything that rules out rules in bulk.
    @Test("Rules ruled out in bulk", arguments: [("Gulzar-Regular.ttf", "fa-thelittleprince"), ("NotoNastaliqUrdu-Regular.ttf", "fa-thelittleprince"), ("NotoSansDuployan-Regular.otf", "duployan"),
                                                ("Amiri-Regular.ttf", "fa-thelittleprince")])
    func rules(_ name: String, _ words: String) throws {
        let font = ShapingFont(ShapingFace(try FontFace(data: Samples.bytes("Fonts/\(name)"))))
        let lines = String(decoding: try Samples.bytes("Texts/\(words).txt"), as: UTF8.self).split(separator: "\n")
        var random = Random(state: 5), glyphs = 0
        for i in 0..<60 {
            // Joiners and marks may be stepped over, so nothing can be known from them.
            var scalars = Array(lines[i < 15 ? i % lines.count : Int.random(in: 0..<lines.count, using: &random)].unicodeScalars.prefix(70))
            if i % 2 == 1 {
                for _ in 0..<scalars.count / 6 {
                    let extra: [Unicode.Scalar] = ["\u{200D}", "\u{200C}", "\u{34F}", "\u{64E}", "\u{651}", " ", "\u{6CC}"]
                    scalars.insert(extra.randomElement(using: &random)!, at: Int.random(in: 0...scalars.count, using: &random))
                }
            }
            let text = String(String.UnicodeScalarView(scalars))
            func shaped(_ options: ShapeBuffer.Options) -> [String] {
                var b = ShapeBuffer()
                b.addUTF8(Array(text.utf8).span)
                b.guessSegmentProperties()
                b.options.insert(options)
                b.shape(with: font)
                var result: [String] = []
                for i in 0..<b.count { let g = b.infos[i], p = b.positions[i]; result.append("\(g.codepoint) \(g.cluster) \(p.xAdvance) \(p.xOffset) \(p.yOffset)") }
                return result
            }
            let quick = shaped([]), slow = shaped(.produceUnsafeToConcat)
            #expect(quick == slow, "\(name): \(text)")
            glyphs += quick.count
        }
        #expect(glyphs > 500)
    }

    @Test("Boundaries and scripts of plain text")
    func plain() {
        var random = Random(state: 1)
        // Every character that counts as plain, and then some that are common.
        var all = (UInt32(0x20)..<0x7F).map { $0 } + [9, 10, 13] + (UInt32(0xC0)..<0x250).filter { $0 != 0xD7 && $0 != 0xF7 }
        all += [0x2013, 0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026]
        let common = Array(" \n\r.,-—“”‘’()[]/$%+0123abc!?:;'\"{}…".unicodeScalars.map(\.value))
        for c in all { #expect(TextSegmentation.contents(of: [c].span).isPlain, "\(String(c, radix: 16))") }
        for c in UInt32(0)..<0x3000 where !all.contains(c) { #expect(!TextSegmentation.contents(of: [c].span).isPlain, "\(String(c, radix: 16))") }
        var bad = 0
        for round in 0..<200_000 where bad < 5 {
            let s = (0..<Int.random(in: 1...10, using: &random)).map { _ in (round % 2 == 0 ? common : all).randomElement(using: &random)! }
            let long = TextSegmentation.boundaries(in: s.span, .all).map { $0.intersection([.grapheme, .line, .mandatoryLine]) }
            let quick = TextSegmentation.boundaries(in: s.span, [.grapheme, .line])
            var scripts = ScriptItemizer.runs(in: s.span), general = ScriptItemizer.allRuns(in: s.span)
            if long != quick || scripts.map(\.range) != general.map(\.range) || scripts.map(\.script) != general.map(\.script) {
                bad += 1
                Issue.record("\(s.map { String($0, radix: 16) }): \(long.map(\.rawValue)), \(quick.map(\.rawValue)), \(scripts), \(general)")
            }
            scripts = []; general = []
        }
    }

    @Test("Remembered words", arguments: [false, true])
    func words(isPlain: Bool) throws {
        let fonts = try cascade()
        var random = Random(state: 2)
        var with = TextShaper(), without = TextShaper()
        without.remembersWords = false
        for _ in 0..<300 {
            let t = text(&random, 60, plain: isPlain), width = Float.random(in: 40...500, using: &random)
            var style = TextStyle(fonts, size: 17)
            if Bool.random(using: &random) { style.wordSpacing = 3 }
            let s = StyledText(t, style)
            let d = difference(TextLayout(s, width: width, shaper: &with), TextLayout(s, width: width, shaper: &without))
            #expect(d == nil, "\(d ?? "") in \(t.debugDescription), width \(width)")
        }
    }

    /// A font works out widths one by one until it has been asked for many, then all at once.
    @Test func `widths at any weight`() throws {
        var kinds: Set<Bool> = []
        for name in [".SF NS", "Skia", "PingFang SC", ".New York"] {
            guard let font = SystemFonts.shared.font(name) else { continue }
            let face = font.shaping.face, count = face.glyphCount
            guard let axis = face.font.axes.first(where: { $0.tag == .wght }) else { continue }
            func made(_ weight: Float) -> TextFont { TextFont(face, axes: [(axis.tag, axis.minimum + (axis.maximum - axis.minimum) * weight)]) }
            kinds.insert(face.font.hasTable(.hvar))
            for weight in [Float(0), 0.37, 1] {
                let many = made(weight)
                for _ in 0...count / 64 { _ = many.shaping.horizontalAdvance(of: 1) }
                var few = made(weight), different = 0, wrong = 0
                let own = made(0.8).shaping
                for g in stride(from: 0, to: count + 3, by: 7) {
                    if g / 7 % 10 == 0 { few = made(weight) }
                    let v = many.shaping.horizontalAdvance(of: UInt32(g))
                    if few.shaping.horizontalAdvance(of: UInt32(g)) != v { wrong += 1 }
                    if own.horizontalAdvance(of: UInt32(g)) != v { different += 1 }
                }
                #expect(wrong == 0, "\(name) at \(weight)")
                #expect(name.hasPrefix("PingFang") || different > 0, "\(name) at \(weight)")
            }
        }
        #expect(kinds == [true, false])
    }

    /// Words between spaces of another font are remembered as well, even of fonts in which words could change each other.
    @Test(arguments: ["Helvetica", ".SF NS", "Georgia", "Times New Roman"]) func `remembered words of other fonts`(_ family: String) throws {
        let fonts = try #require(SystemFonts.shared.cascade([family]))
        let words = "السلام عليكم ورحمة الله وبركاته سلام، لا 한국어 문장은 있습니다 नमस्ते दुनिया क्षि र्को 中文，句子 「門」 かな שָׁלוֹם שלום สวัสดี ภาษาไทยที่ AV To. fi 123 ١٢٣ \u{301}a ـسـ - \u{200D}س".split(separator: " ").map(String.init)
        var random = Random(state: 5), with = TextShaper(), without = TextShaper()
        without.remembersWords = false
        for n in 0..<400 {
            var t = ""
            for _ in 0..<Int.random(in: 1...30, using: &random) { t += words.randomElement(using: &random)!; t += [" ", " ", " ", "  ", "", "\u{A0}", "\n"].randomElement(using: &random)! }
            var style = TextStyle(fonts, size: 17)
            if n % 3 == 0 { style.wordSpacing = 3 }
            if n % 5 == 0 { style.features = [FontFeature(.kern, 0)] }
            if n % 7 == 0 { style.features = [FontFeature(.liga, 0, from: 3, to: 9)] }
            let s = StyledText(t, style), width = Float.random(in: 40...500, using: &random)
            let d = difference(TextLayout(s, width: width, shaper: &with), TextLayout(s, width: width, shaper: &without))
            #expect(d == nil, "\(d ?? "") in \(t.debugDescription), width \(width)")
        }
    }

    @Test("Folded paragraphs")
    func folding() throws {
        let fonts = try cascade()
        var random = Random(state: 4), folding = TextShaper(), plain = TextShaper()
        folding.longText = 0; plain.longText = .max
        for round in 0..<200 {
            var style = ParagraphStyle()
            style.alignment = [.start, .end, .center, .justified].randomElement(using: &random)!
            style.firstLineIndent = Float(round % 3) * 9
            var t = StyledText(text(&random, 120, plain: round % 2 == 0), TextStyle(fonts, size: 15), paragraph: style)
            if round % 5 == 0 { _ = t.restyle(0..<t.count / 2) { $0.size = 21; $0.tag = 3 } }
            var a = TextLayout(t, width: 300, shaper: &folding), b = TextLayout(t, width: 300, shaper: &plain)
            for width in [300, 90, 1000, .infinity, 173.5] as [Float] {
                a.resize(to: width, shaper: &folding); b.resize(to: width, shaper: &plain)
                let d = difference(a, b)
                #expect(d == nil, "\(d ?? "") in round \(round), width \(width), \(String(decoding: t.utf8, as: UTF8.self).debugDescription)")
                if d != nil { return }
            }
        }
    }

    @Test("Layouts follow changes", arguments: [Float(200), .infinity])
    func changes(width: Float) throws {
        let fonts = try cascade()
        var random = Random(state: 3), shaper = TextShaper(), other = TextShaper()
        for round in 0..<60 {
            shaper.longText = round % 2 == 0 ? 0 : .max; other.longText = round % 2 == 0 ? .max : 0
            var style = ParagraphStyle()
            style.alignment = [.start, .end, .center, .justified].randomElement(using: &random)!
            style.spacingBefore = 3; style.spacingAfter = 5; style.firstLineIndent = 7
            if round % 3 == 0 { style.wrapping = .optimal }
            var t = StyledText(text(&random, 80), TextStyle(fonts, size: 16), paragraph: style)
            var options = LayoutOptions()
            if round % 10 == 9 { options.maximumLines = 6; options.truncation = .end }
            var l = TextLayout(t, width: width, options: options, shaper: &shaper)
            var combined: TextChange?
            for step in 0..<25 {
                // Whole characters only.
                func place(_ random: inout Random) -> Int {
                    var i = Int.random(in: 0...t.count, using: &random)
                    while i < t.count, t.utf8[i] & 0xC0 == 0x80 { i -= 1 }
                    return i
                }
                let a = place(&random), b = Bool.random(using: &random) ? a : place(&random)
                let range = min(a, b)..<min(max(a, b), min(a, b) + (max(a, b) - min(a, b)))
                var change: TextChange
                switch Int.random(in: 0..<6, using: &random) {
                case 0: change = t.restyle(range) { $0.size = 25 }
                case 1: change = t.restyleParagraphs(range) { $0.startIndent = 11 }
                default: change = t.replace(range, with: text(&random, Int.random(in: 0...6, using: &random)))
                }
                // Several changes at once.
                if let c = combined { change = c.followed(by: change); combined = nil }
                if step % 5 == 1 { combined = change; continue }
                l.update(to: t, change, shaper: &shaper)
                let d = difference(l, TextLayout(t, width: width, options: options, shaper: &other))
                #expect(d == nil, "\(d ?? "") in round \(round), step \(step), \(change)")
                if d != nil { return }
            }
        }
    }

    /// Text with hardly any paragraph ends, so that changes are inside long paragraphs.
    @Test("Changes inside long paragraphs", arguments: 0..<6, [false, true])
    func longParagraphs(_ kind: Int, isMixed: Bool) throws {
        let fonts = try cascade()
        let latin = ["word", "To", "AVA", "office", "a", "3.14", "$5", "(", ")", ",", ".", "— ", "“so”", "well-known", "http://a.b/c?d=e", "\t"]
        let arabic = ["مرحبا", "العالم", "كتاب", "في", "لا", "١٢٣", "42", "،", "(", ")", "بِسْمِ", "word"]
        let rest = ["漢字", "かな", "क्षत्रिय", "किताब", "e\u{301}", "\u{301}", "\u{200D}", "\u{AD}", "👍🏽", "🇩🇪", "\u{A0}", "\u{200B}", "[", "»"]
        let lists = [latin, arabic, latin + arabic, latin + rest, arabic + rest.prefix(12), latin.prefix(5) + ["שלום", "[", "]"]]
        var random = Random(state: UInt64(100 + kind + (isMixed ? 50 : 0))), shaper = TextShaper(), patched = 0
        func words(_ random: inout Random, _ n: Int) -> String {
            (0..<n).map { _ in lists[kind].randomElement(using: &random)! + (Int.random(in: 0..<8, using: &random) == 0 ? "" : " ") }.joined()
        }
        /// Changes the look of some text, mostly of a word or two.
        func restyle(_ t: inout StyledText, _ random: inout Random) -> TextChange {
            func place(_ i: Int) -> Int { var i = min(i, t.count); while i > 0, i < t.count, t.utf8[i] & 0xC0 == 0x80 { i -= 1 }; return i }
            let at = Int.random(in: 0..<t.count, using: &random), range = place(at)..<place(at + Int.random(in: 1..<([12, 12, 90].randomElement(using: &random)!), using: &random))
            let what = Int.random(in: 0..<10, using: &random)
            return t.restyle(range) {
                switch what {
                case 0..<4: $0.tag = Int.random(in: 0..<4, using: &random)
                case 4: $0.size = [16, 25].randomElement(using: &random)!
                case 5: $0.fonts = FontCascade(Array(fonts.fonts.reversed()))
                case 6: $0.fonts = fonts
                case 7: $0.letterSpacing = 2
                case 8: $0.isUnbreakable.toggle()
                default: $0.baselineOffset = 3
                }
            }
        }
        for round in 0..<10 {
            var style = ParagraphStyle(), options = LayoutOptions()
            if isMixed, round % 4 == 1 { style.keepsPhrases = true }
            if isMixed, round % 4 == 2 { options.maximumLines = 40; options.truncation = .middle }
            style.alignment = [.start, .justified, .end, .center][round % 4]
            style.firstLineIndent = 9; style.stretchesArabic = round % 3 == 0
            if round % 5 == 4 { style.wrapping = [.optimal, .balanced].randomElement(using: &random)! }
            let width: Float = round == 7 ? .infinity : 260
            // Controls that turn text around are rare, and so are separators in long paragraphs.
            let rare = round == 8 ? "\u{202B}" : round == 9 ? "\u{2067}" : ""
            var t = StyledText((round % 2 == 0 ? "" : "Before\n") + words(&random, 400) + rare + words(&random, 300) + (round % 3 == 0 ? "\nAfter it" : ""), TextStyle(fonts, size: 16), paragraph: style)
            if isMixed { for _ in 0..<60 { _ = restyle(&t, &random) } }
            var l = TextLayout(t, width: width, options: options, shaper: &shaper)
            for step in 0..<20 {
                func place(_ i: Int) -> Int {
                    var i = min(max(i, 0), t.count)
                    while i > 0, i < t.count, t.utf8[i] & 0xC0 == 0x80 { i -= 1 }
                    return i
                }
                let at = Int.random(in: 0..<10, using: &random) == 0 ? [0, 8, t.count].randomElement(using: &random)! : Int.random(in: 0...t.count, using: &random)
                let a = place(at), b = place(a + [0, 0, 1, 5, 60].randomElement(using: &random)!)
                let new = [" ", "x", "", "ل", ")", "\n", words(&random, 1), words(&random, 12)].randomElement(using: &random)!
                let change = isMixed && step % 3 == 1 ? restyle(&t, &random) : t.replace(min(a, b)..<max(a, b), with: new)
                shaper.patches = 0
                l.update(to: t, change, shaper: &shaper)
                patched += shaper.patches
                let d = difference(l, TextLayout(t, width: width, options: options, shaper: &shaper))
                #expect(d == nil, "\(d ?? "") in round \(round), step \(step), \(change), “\(new)”")
                if d != nil { break }
            }
        }
        // The quick way must have been taken, or nothing was tested.

        #expect(patched > 60)
    }

    @Test("Layout on several threads")
    func concurrent() throws {
        let fonts = try cascade(), pool = ShaperPool(threads: 5)
        var random = Random(state: 4), shaper = TextShaper()
        for round in 0..<8 {
            var t = StyledText(text(&random, 12_000, plain: round % 2 == 0), TextStyle(fonts, size: 16))
            for k in 0..<(round * 3) { t.restyle(k * 1000..<k * 1000 + 700) { $0.wordSpacing = Float(k) } }
            for width in [Float(300), .infinity] {
                let d = difference(TextLayout(t, width: width, shapers: pool), TextLayout(t, width: width, shaper: &shaper))
                #expect(d == nil, "\(d ?? "") in round \(round)")
            }
        }
    }

    @Test("Other widths, on one thread and several", arguments: [LineWrapping.greedy, .optimal, .balanced], [TextAlignment.start, .justified])
    func widths(_ wrapping: LineWrapping, _ alignment: TextAlignment) throws {
        let fonts = try cascade(), pool = ShaperPool(threads: 5)
        var random = Random(state: 9), shaper = TextShaper()
        var t = StyledText(text(&random, 20_000), TextStyle(fonts, size: 16))
        _ = t.restyleParagraphs(0..<t.count) { $0.wrapping = wrapping; $0.alignment = alignment; $0.firstLineIndent = 12; $0.spacingAfter = 3 }
        for k in 0..<4 { t.restyle(k * 3000..<k * 3000 + 900) { $0.letterSpacing = Float(k) / 2 } }
        var one = TextLayout(t, width: 250, shaper: &shaper), several = one
        for width in [Float(600), 90, 250, .infinity, 400] {
            one.resize(to: width, shaper: &shaper)
            several.resize(to: width, shapers: pool)
            let fresh = TextLayout(t, width: width, shaper: &shaper), d = difference(one, fresh), e = difference(several, fresh)
            #expect(d == nil && e == nil, "\(d ?? "") \(e ?? "") at \(width)")
        }
    }

    @Test("Lines far down are as exact as the first")
    func farDown() throws {
        let font = try cascade(), count = 600_000
        let layout = TextLayout(StyledText(String(repeating: "x\n", count: count) + "last", TextStyle(font, size: 13)), width: 200, shapers: ShaperPool())
        let step = layout.lines[1].baseline - layout.lines[0].baseline, last = layout.lines[count]
        #expect(layout.lines.count == count + 1 && layout.height > 9_000_000)
        #expect(abs(last.baseline - layout.lines[count - 1].baseline - step) < 1e-6)
        #expect(layout.position(atX: 0, y: (last.top + last.bottom) / 2).offset == count * 2)
        let caret = layout.caret(at: TextPosition(count * 2 + 1))
        #expect(caret.line == count && abs(caret.frame.x - layout.caret(at: TextPosition(1)).frame.x) < 5)
        // Its place on a screen that was scrolled there.
        var y: Float?
        layout.forEachGlyph(inLine: count) { y = $0.placed(at: LayoutPoint(x: 0, y: -last.top)).y }
        #expect(y == last.ascent)
    }

    @Test("Text that becomes wide and narrow again")
    func packedText() throws {
        let font = try cascade(), line = "The office of the first flowers, and all of its words. "
        var t = StyledText(String(repeating: line, count: 40), TextStyle(font, size: 16)), shaper = TextShaper()
        var layout = TextLayout(t, width: 300, shaper: &shaper)
        for (at, new) in [(700, "漢字"), (100, "é"), (1400, "👍 مرحبا"), (0, "ü")] {
            var change = t.replace(at..<at, with: new)
            layout.update(to: t, change, shaper: &shaper)
            #expect(difference(layout, TextLayout(t, width: 300, shaper: &shaper)) == nil)
            change = t.replace(at..<at + new.utf8.count, with: "")
            layout.update(to: t, change, shaper: &shaper)
            #expect(difference(layout, TextLayout(t, width: 300, shaper: &shaper)) == nil)
        }
    }
}
