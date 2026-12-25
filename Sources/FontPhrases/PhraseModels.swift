// FontPhrases/PhraseModels.swift
// Refines the boundaries of the Unicode algorithms in languages that don't put spaces between words.

import FontUnicode

/// The languages in which words aren't separated, and the models to find them with. Without a model, Thai breaks only
/// at spaces, and a double click on Japanese selects a single character.
public final class PhraseModels: Sendable, Equatable {
    public enum Language: UInt8, CaseIterable, Sendable { case thai, lao, khmer, burmese, japanese, simplifiedChinese, traditionalChinese }

    private let words: [PhraseModel?], phrases: [PhraseModel?], lists: [WordList?]

    /// `words` are for selecting, and for breaking lines in Southeast Asian scripts. `phrases` are for keeping what
    /// belongs together on a line, in Chinese and Japanese. `lists` are for the same as `words`, where there is no model.
    public init(words: [Language: PhraseModel] = [:], phrases: [Language: PhraseModel] = [:], lists: [WordList] = []) {
        self.words = Language.allCases.map { words[$0] }
        self.phrases = Language.allCases.map { phrases[$0] }
        self.lists = Language.allCases.map { language in lists.last { $0.language == language } }
    }

    /// Everything we have.
    public static let standard = PhraseModels(
        words: [.thai: .thai, .japanese: .japaneseWords, .simplifiedChinese: .simplifiedChinese, .traditionalChinese: .traditionalChinese],
        phrases: [.japanese: .japanesePhrases, .simplifiedChinese: .simplifiedChinese, .traditionalChinese: .traditionalChinese],
        lists: [.lao, .khmer, .burmese])
    /// Only the Unicode algorithms.
    public static let none = PhraseModels()

    public static func == (a: PhraseModels, b: PhraseModels) -> Bool { a === b }

    /// Adds line and word boundaries where the Unicode algorithms can't tell, and takes away those inside words.
    ///
    /// `boundaries` must have been found with `kinds` and `.grapheme`. With `keepingPhrases`, places inside phrases where
    /// a line could be broken become `.phraseInterior` instead. `language` tells the language of Chinese characters at a
    /// position; if it doesn't know, kana in the text mean Japanese, and otherwise they are left alone.
    public func refine(
        _ boundaries: inout [TextBoundary], in scalars: Span<UInt32>, _ kinds: TextBoundary, keepingPhrases: Bool = false,
        language: (Int) -> Language?
    ) {
        let n = scalars.count
        var i = 0, hasKana: Bool?, search = WordList.Search()
        while i < n {
            let c = scalars[i]
            if c < 0xE00 { i &+= 1; continue }
            if let l = Self.unspacedLanguage(c) {
                let start = i
                i &+= 1
                while i < n, Self.unspacedLanguage(scalars[i]) == l || scalars[i] == 0x200C || scalars[i] == 0x200D { i &+= 1 }
                let model = words[Int(l.rawValue)], list = lists[Int(l.rawValue)]
                guard model != nil || list != nil else { continue }
                // The Unicode algorithm takes each character for a word.
                if kinds.contains(.word) { for k in start &+ 1..<i { boundaries[k].remove(.word) } }
                let found = kinds.intersection([.line, .word])
                if let model {
                    forEachBoundary(model, scalars, start..<i) { b in
                        if boundaries[b].contains(.grapheme), !Self.isInsideSyllable(scalars, b) { boundaries[b].formUnion(found) }
                    }
                } else if let list {
                    Self.findWords(list, scalars, start..<i, boundaries.span, &search)
                    for b in search.starts { boundaries[b].formUnion(found) }
                }
            } else if Self.isIdeographicOrKana(c) {
                let start = i
                i &+= 1
                while i < n, Self.isIdeographicOrKana(scalars[i]) || !boundaries[i].contains(.grapheme) { i &+= 1 }
                guard i &- start > 1, kinds.contains(.word) || keepingPhrases && kinds.contains(.line) else { continue }
                if hasKana == nil {
                    hasKana = false
                    for k in 0..<n where scalars[k] &- 0x3041 < 0xBF { hasKana = true; break }
                }
                guard let l = language(start) ?? (hasKana! ? .japanese : nil) else { continue }
                if kinds.contains(.word), let model = words[Int(l.rawValue)] {
                    for k in start &+ 1..<i { boundaries[k].remove(.word) }
                    forEachBoundary(model, scalars, start..<i) { b in if boundaries[b].contains(.grapheme) { boundaries[b].insert(.word) } }
                }
                if keepingPhrases, kinds.contains(.line), let model = phrases[Int(l.rawValue)] {
                    for k in start &+ 1..<i where boundaries[k].contains(.line) && !boundaries[k].contains(.mandatoryLine) {
                        boundaries[k].remove(.line); boundaries[k].insert(.phraseInterior)
                    }
                    forEachBoundary(model, scalars, start..<i) { b in
                        if boundaries[b].contains(.phraseInterior) { boundaries[b].remove(.phraseInterior); boundaries[b].insert(.line) }
                    }
                }
            } else { i &+= 1 }
        }
    }

    /// Boundaries strictly inside a run. Three characters around it are all that a model can see beyond them.
    private func forEachBoundary(_ model: PhraseModel, _ scalars: Span<UInt32>, _ run: Range<Int>, _ body: (Int) -> Void) {
        model.forEachBoundary(in: scalars, max(0, run.lowerBound &- 3)..<min(scalars.count, run.upperBound &+ 3)) {
            if $0 > run.lowerBound, $0 < run.upperBound { body($0) }
        }
    }

    private static func unspacedLanguage(_ c: UInt32) -> Language? {
        // Vowel signs and tone marks of these scripts count as combining marks, not digits and punctuation.
        let kind = SegmentationProperties(c).lineBreak
        guard kind == .sa || kind == .cm else { return nil }
        switch c {
        case 0xE00...0xE7F: return .thai
        case 0xE80...0xEFF: return .lao
        case 0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F: return .burmese
        case 0x1780...0x17FF: return .khmer
        default: return nil
        }
    }

    private static func isIdeographicOrKana(_ c: UInt32) -> Bool {
        c >= 0x3005 && (c <= 0x3007 || c &- 0x3041 < 0xBF && c != 0x30FB || c &- 0x31F0 < 0x10 || c &- 0x3400 < 0x19C0 || c &- 0x4E00 < 0x5200
            || c &- 0xF900 < 0x200 || c &- 0xFF66 < 0x3A || c &- 0x20000 < 0x20000)
    }

    private static func findWords(_ list: WordList, _ scalars: Span<UInt32>, _ run: Range<Int>, _ boundaries: Span<TextBoundary>, _ search: inout WordList.Search) {
        list.find(in: scalars, run, &search) { boundaries[$0].contains(.grapheme) && !isInsideSyllable(scalars, $0) }
    }

    /// Whether a word can't begin at `b` though a user-perceived character does.
    private static func isInsideSyllable(_ scalars: Span<UInt32>, _ b: Int) -> Bool {
        let before = scalars[b &- 1]
        // Thai and Lao vowels written before the consonant they follow; signs that stack the next Khmer or Burmese letter.
        if before &- 0xE40 < 5 || before &- 0xEC0 < 5 || before == 0x17D2 || before == 0x1039 { return true }
        // A Burmese consonant without a vowel ends the syllable before it.
        if scalars[b] &- 0x1000 < 0xA0 {
            var k = b &+ 1
            if k < scalars.count, scalars[k] == 0x1037 { k &+= 1 }
            if k < scalars.count, scalars[k] == 0x103A || scalars[k] == 0x1039 { return true }
        }
        return isAppended(scalars[b])
    }
    /// Signs that can't start a word.
    private static func isAppended(_ c: UInt32) -> Bool {
        switch c {
        case 0xE30, 0xE32, 0xE33, 0xE45, 0xE46, 0xEB0, 0xEB2, 0xEB3, 0xEBD, 0xEC6: true
        default: false
        }
    }
}
