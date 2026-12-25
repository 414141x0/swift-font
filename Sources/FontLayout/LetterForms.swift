// FontLayout/LetterForms.swift
// Text shown in capitals or small letters, small capitals, and room around text.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// Capitals that differ from the usual in size or shape.
public enum Capitals: UInt8, Sendable {
    case normal
    /// Small letters become small capitals.
    case small
    /// Capitals do too.
    case allSmall
    /// Even smaller ones, which few fonts have.
    case petite, allPetite
    /// Capitals become small ones, and small letters stay what they are.
    case unicase
    /// Capitals made for headings set in nothing else.
    case titling

    fileprivate var features: [Tag] {
        switch self {
        case .normal: []
        case .small: ["smcp"]
        case .allSmall: ["smcp", "c2sc"]
        case .petite: ["pcap"]
        case .allPetite: ["pcap", "c2pc"]
        case .unicase: ["unic"]
        case .titling: ["titl"]
        }
    }
}

/// What text can count as for moving about in it.
public enum TextUnit: UInt8, Sendable { case word, sentence }

/// Room around text on its line.
public struct InlinePadding: Equatable, Sendable {
    public var start: Float
    public var end: Float
    /// Above and below, which only matters to boxes drawn around the text.
    public var top: Float
    public var bottom: Float
    public init(start: Float = 0, end: Float = 0, top: Float = 0, bottom: Float = 0) { self.start = start; self.end = end; self.top = top; self.bottom = bottom }
}

extension LanguageTag {
    /// What the language wants when letters change between capital and small.
    public var caseLanguage: CaseLanguage {
        func isIn(_ tags: [String]) -> Bool { tags.contains { isOrRefines(LanguageTag($0)) } }
        return isEmpty ? .other : isIn(["tr", "az"]) ? .turkic : isIn(["el"]) ? .greek : isIn(["lt"]) ? .lithuanian : isIn(["nl"]) ? .dutch : isIn(["hy"]) ? .armenian : .other
    }
}

extension ShapingFace {
    /// Whether the font substitutes glyphs for a feature, in any script.
    func substitutes(for tag: Tag) -> Bool {
        let font = font, start = font.offset(of: .gsub, atLeast: 10)
        let b = font.bytes, list = start &+ b.u16(start &+ 6)
        if start == 0 { return false }
        for i in 0..<min(b.u16(list), 4096) where b.tag(list &+ 2 &+ i &* 6) == tag { return true }
        return false
    }
}

extension Paragraph {
    /// Finds out what to show in place of letters whose style wants others, and makes up small capitals for fonts without.
    mutating func adaptLetters() {
        if styleRuns.isEmpty { styleRuns = [(0, firstStyle)]; styles = [styles[firstStyle]]; styleRuns[0].style = 0 }
        var runs: [(start: Int, style: Int)] = [], words: [Bool] = []
        for (k, r) in styleRuns.enumerated() {
            let range = r.start..<max(r.start, k &+ 1 < styleRuns.count ? styleRuns[k &+ 1].start : contentEnd)
            var style = styles[r.style]
            runs.append(r)
            if style.capitals != .normal {
                let face = style.fonts.fonts[0].shaping.face
                var capitals = style.capitals
                if capitals == .petite, !face.substitutes(for: "pcap") { capitals = .small }
                if capitals == .allPetite, !face.substitutes(for: "pcap") { capitals = .allSmall }
                let isMissing = capitals != .titling && !capitals.features.allSatisfy { face.substitutes(for: $0) }
                style.capitals = .normal
                if !isMissing {
                    style.features = capitals.features.map { FontFeature($0) } + style.features
                    styles[r.style] = style
                } else {
                    // Capitals in a smaller size. Marks go with their letters.
                    styles[r.style] = style
                    var small = style
                    small.size *= 0.8; small.lineSize = style.lineSize ?? style.size
                    small.letterCase = capitals == .unicase ? style.letterCase : .uppercase
                    var number: Int?, wasSmall = false
                    for i in range {
                        let c = text[i]
                        var isSmall = wasSmall
                        if text.boundary(i).contains(.grapheme) {
                            isSmall = style.letterCase != .uppercase && LetterCase.isSmall(c)
                            if capitals == .unicase { isSmall = !isSmall && LetterCase.isCased(c) }
                            if capitals == .allSmall { isSmall = LetterCase.isCased(c) || ShapingProperties(c).generalCategory == .decimalNumber }
                        }
                        if isSmall != wasSmall {
                            if isSmall, number == nil { number = styles.count; styles.append(small) }
                            if runs[runs.count &- 1].start == i { runs.removeLast() }
                            runs.append((i, isSmall ? number! : r.style))
                            wasSmall = isSmall
                        }
                    }
                }
            }
        }
        styleRuns = runs
        var shown = shown, scalars: [UInt32] = []
        for (k, r) in runs.enumerated() {
            guard let to = styles[r.style].letterCase else { continue }
            if scalars.isEmpty { scalars = text.scalars }
            if shown.isEmpty { shown = scalars.map { ScalarTriple($0) } }
            if to == .capitalized, words.isEmpty { words = LetterCase.wordStarts(scalars.span) }
            let end = k &+ 1 < runs.count ? runs[k &+ 1].start : contentEnd
            to.forEach(in: scalars.span, r.start..<max(r.start, end), language: styles[r.style].language.caseLanguage, isWordStart: { words[$0] }) { shown[$0] = $1 }
        }
        self.shown = shown
        if runs.count == 1 { firstStyle = runs[0].style; styleRuns = [] }
    }

    /// Makes room before and after text whose style wants it.
    mutating func addPadding() {
        let runs = styleRuns.isEmpty ? [(start: 0, style: firstStyle)] : styleRuns
        for (k, r) in runs.enumerated() where styles[r.style].padding.start != 0 || styles[r.style].padding.end != 0 {
            let a = r.start, b = min(contentEnd, k &+ 1 < runs.count ? runs[k &+ 1].start : contentEnd), padding = styles[r.style].padding
            if a < b { widen(offsets[a]..<offsets[b], before: padding.start, after: padding.end) }
        }
    }
}
