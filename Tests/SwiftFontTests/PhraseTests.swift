// Words and phrases in languages that don't separate them.

import Foundation
import Testing
@testable import FontLayout
import FontPhrases
import FontShaper
import FontUnicode


@Suite("Phrases")
struct PhraseTests {
    private func split(_ text: String, _ model: PhraseModel) -> [String] {
        let s = text.unicodeScalars.map(\.value)
        var out: [String] = [], start = 0
        func piece(_ r: Range<Int>) { out.append(String(String.UnicodeScalarView(s[r].map { Unicode.Scalar($0)! }))) }
        model.forEachBoundary(in: s.span, 0..<s.count) { piece(start..<$0); start = $0 }
        piece(start..<s.count)
        return out
    }

    @Test("Known sentences")
    func sentences() {
        #expect(split("私はその人を常に先生と呼んでいた。", .japanesePhrases) == ["私は", "その", "人を", "常に", "先生と", "呼んでいた。"])
        #expect(split("今天是晴天。", .simplifiedChinese) == ["今天", "是", "晴天。"])
        #expect(split("今天是晴天。", .traditionalChinese) == ["今天", "是", "晴天。"])
        #expect(split("วันนี้อากาศดี", .thai) == ["วัน", "นี้", "อากาศ", "ดี"])
        #expect(split("", .thai) == [""] && split("a", .thai) == ["a"])
    }

    /// A run's boundaries must not depend on whether the model also sees the rest of the text.
    @Test("Refining a part equals running on all of it")
    func windows() {
        let text = "Hello วันนี้อากาศดีมาก and การทำความพยายามในฐานะอันไม่สมควร!".unicodeScalars.map(\.value)
        let kinds: TextBoundary = [.grapheme, .line]
        var refined = TextSegmentation.boundaries(in: text.span, kinds)
        let before = refined
        PhraseModels.standard.refine(&refined, in: text.span, .line) { _ in nil }
        #expect(refined != before)
        var wanted: Set<Int> = []
        PhraseModel.thai.forEachBoundary(in: text.span, 0..<text.count) { wanted.insert($0) }
        for i in text.indices where i > 0 && refined[i].contains(.line) && !before[i].contains(.line) { #expect(wanted.contains(i)) }
    }

    @Test("A model learns from examples it generalises from")
    func training() throws {
        let folder = try Samples.url("Phrases")
        var sentences: [String] = []
        for f in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            sentences += try String(contentsOf: f, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        var trainer = PhraseTrainer()
        for (i, s) in sentences.enumerated() where i % 10 != 0 { trainer.add(s) }
        let model = trainer.train()
        var right = 0, found = 0, wanted = 0
        for (i, s) in sentences.enumerated() where i % 10 == 0 {
            let parts = s.split(separator: "▁").map { $0.unicodeScalars.count }
            var ends: Set<Int> = [], at = 0
            for p in parts.dropLast() { at += p; ends.insert(at) }
            let text = s.unicodeScalars.filter { $0 != "▁" }.map(\.value)
            wanted += ends.count
            model.forEachBoundary(in: text.span, 0..<text.count) { found += 1; if ends.contains($0) { right += 1 } }
        }
        let precision = Double(right) / Double(found), recall = Double(right) / Double(wanted)
        print("trained on \(sentences.count * 9 / 10) sentences: precision \(precision), recall \(recall)")
        #expect(precision > 0.9 && recall > 0.9)
    }

    private func words(_ text: String) -> [String] {
        let scalars = text.unicodeScalars.map(\.value)
        var b = TextSegmentation.boundaries(in: scalars.span, [.grapheme, .line])
        PhraseModels.standard.refine(&b, in: scalars.span, .line) { _ in nil }
        var out: [String] = [], word = String.UnicodeScalarView()
        for (i, c) in text.unicodeScalars.enumerated() {
            if i > 0, b[i].contains(.line) { out.append(String(word)); word = .init() }
            word.append(c)
        }
        return out + [String(word)]
    }

    @Test("Words of Lao, Khmer and Burmese are found with a dictionary")
    func dictionaries() {
        #expect(words("ဆယ်ရာခိုင်နှုန်းဈေးလျှော့ပေးရင်") == ["ဆယ်", "ရာခိုင်နှုန်း", "ဈေး", "လျှော့ပေး", "ရင်"])
        #expect(words("សូមអរគុណ") == ["សូម", "អរគុណ"])
        #expect(words("ຂ້ອຍເວົ້າພາສາລາວ") == ["ຂ້ອຍ", "ເວົ້າ", "ພາສາ", "ລາວ"])
        // The vowel AM as one character and as two, with the tone mark in between.
        #expect(words("ດື່ມນ້ຳແລ້ວ").count == 3)
        #expect(words("ດື່ມນໍ້າແລ້ວ").count == 3)
        // A joiner in a word doesn't hide it, and one letter is no reason to break.
        #expect(words("សូម\u{200C}អរគុណ").count == 2)
        #expect(words("ក") == ["ក"])
        #expect(words("").count == 1)
    }

    @Test("A word list can be searched on its own")
    func wordList() {
        let text = "សូមអរគុណ".unicodeScalars.map(\.value)
        #expect(WordList.khmer.wordStarts(in: text.span, 0..<text.count) { _ in true } == [3])
        #expect(WordList.lao.wordStarts(in: text.span, 0..<text.count) { _ in true }.isEmpty)
    }
}

#if os(macOS)
import FontSystem

@Suite("Phrases in layout")
struct PhraseLayoutTests {
    private func lines(_ text: String, _ width: Float, _ language: String = "", phrases: Bool = false, models: PhraseModels = .standard) throws -> [String] {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        var style = ParagraphStyle(), options = LayoutOptions()
        style.keepsPhrases = phrases
        options.phrases = models
        let l = TextLayout(StyledText(text, TextStyle(cascade, language: LanguageTag(language)), paragraph: style), width: width, options: options)
        return l.lines.map { String(decoding: Array(text.utf8)[$0.range], as: UTF8.self) }
    }

    @Test("Thai breaks between words")
    func thai() throws {
        let text = "วันนี้อากาศดีมากเราไปเที่ยวทะเลกัน"
        let broken = try lines(text, 100)
        #expect(broken.count > 2 && broken.joined() == text)
        var starts: Set<Int> = [0], at = 0
        let s = text.unicodeScalars.map(\.value)
        PhraseModel.thai.forEachBoundary(in: s.span, 0..<s.count) { starts.insert($0) }
        for l in broken { #expect(starts.contains(at)); at += l.unicodeScalars.count }
    }

    @Test("Japanese keeps phrases on a line if asked to")
    func japanese() throws {
        let text = "私はその人を常に先生と呼んでいた。"
        let plain = try lines(text, 84), kept = try lines(text, 84, phrases: true)
        #expect(plain != kept)
        #expect(kept == ["私はその", "人を常に", "先生と", "呼んで", "いた。"] || kept.allSatisfy { !$0.hasPrefix("の") && !$0.hasPrefix("を") })
        // Too narrow for a phrase: broken inside, but never before a full stop.
        for l in try lines(text, 40, phrases: true) { #expect(!l.hasPrefix("。")) }
        #expect(try lines(text, 84, phrases: true, models: .none) == plain)
    }

    @Test("Words to select")
    func selection() throws {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        func word(_ text: String, at i: Int) -> String {
            let l = TextLayout(StyledText(text, TextStyle(cascade)))
            return String(decoding: Array(text.utf8)[l.word(at: i)], as: UTF8.self)
        }
        #expect(word("明日は東京都に行きます", at: 9) == "東京" || word("明日は東京都に行きます", at: 9) == "東京都")
        #expect(word("วันนี้อากาศดี", at: 18) == "อากาศ")
        #expect(word("plain English", at: 7) == "English")
    }

    @Test("Arabic lines are justified with longer connections")
    func kashida() throws {
        let cascade = FontCascade(try TextFont(data: Samples.bytes("Fonts/Amiri-Regular.ttf")))
        let story = "كان يا ما كان في قديم الزمان ملك له ثلاث بنات جميلات وكانت الصغرى أجملهن جميعا حتى إن الشمس نفسها كانت تتعجب من جمالها"
        var style = ParagraphStyle(.justified)
        func glyphs(_ layout: TextLayout) -> Int {
            var n = 0
            layout.forEachGlyph { _ in n += 1 }
            return n
        }
        let plain = TextLayout(StyledText(story, TextStyle(cascade, size: 20), paragraph: style), width: 260)
        style.stretchesArabic = true
        let long = TextLayout(StyledText(story, TextStyle(cascade, size: 20), paragraph: style), width: 260)
        #expect(plain.lines.map(\.range) == long.lines.map(\.range))
        for line in long.lines.dropLast() { #expect(abs(line.width - 260) < 0.1) }
        #expect(glyphs(long) > glyphs(plain) + 3)
        // The spaces are left with less to fill than the narrowest tatweel, or the letters are as long as they may be.
        #expect(zip(plain.lines, long.lines).allSatisfy { $0.expansion >= $1.expansion })
    }
}
#endif
