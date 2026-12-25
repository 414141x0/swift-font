// FontUnicode/LetterCase.swift
// Capital and small letters, with what depends on the language and on neighbours.

import FontCore

/// A way to write letters.
public enum LetterCase: UInt8, Equatable, Hashable, Sendable {
    case uppercase, lowercase
    /// Capitals at the start of words. The rest stays as it is.
    case capitalized
}

/// Up to three characters.
public struct ScalarTriple: Equatable, Hashable, BitwiseCopyable, Sendable {
    private var bits: UInt64
    init(packed: UInt64) { bits = packed }
    public init(_ a: UInt32, _ b: UInt32 = 0, _ c: UInt32 = 0) { bits = UInt64(a) | UInt64(b) &<< 21 | UInt64(c) &<< 42 }
    public static let empty = ScalarTriple(0)
    public var count: Int { bits == 0 ? 0 : bits &>> 21 == 0 ? 1 : bits &>> 42 == 0 ? 2 : 3 }
    public subscript(_ i: Int) -> UInt32 { UInt32(truncatingIfNeeded: bits &>> UInt64(i &* 21) & 0x1FFFFF) }
}

/// Languages that have rules of their own for changing the case of letters.
public enum CaseLanguage: UInt8, Sendable {
    case other
    /// Turkish and Azerbaijani, which have an i with a dot and one without.
    case turkic
    case lithuanian, greek, dutch, armenian
}

extension LetterCase {
    /// What a character becomes by itself, in any language.
    public func map(_ c: UInt32) -> ScalarTriple {
        if c < 0x80 { return ScalarTriple(self == .lowercase ? c &- 0x41 < 26 ? c | 0x20 : c : c &- 0x61 < 26 ? c & ~0x20 : c) }
        let i = partitionPoint(CaseData.fullKeys.count) { CaseData.fullKeys[$0] < c }
        if i < CaseData.fullKeys.count, CaseData.fullKeys[i] == c {
            return ScalarTriple(packed: self == .uppercase ? CaseData.fullUpper[i] : self == .lowercase ? CaseData.fullLower[i] : CaseData.fullTitle[i])
        }
        if self == .capitalized {
            let i = partitionPoint(CaseData.titleKeys.count) { CaseData.titleKeys[$0] < c }
            if i < CaseData.titleKeys.count, CaseData.titleKeys[i] == c { return ScalarTriple(CaseData.titleValues[i]) }
        }
        return ScalarTriple(self == .lowercase ? Self.move(c, CaseData.lower.span) : Self.move(c, CaseData.upper.span))
    }

    private static func move(_ c: UInt32, _ ranges: Span<UInt64>) -> UInt32 {
        let i = partitionPoint(ranges.count) { UInt32(truncatingIfNeeded: ranges[$0] & 0x1FFFFF) <= c } &- 1
        guard i >= 0 else { return c }
        let r = ranges[i], from = c &- UInt32(truncatingIfNeeded: r & 0x1FFFFF), step = UInt32(truncatingIfNeeded: r &>> 33 & 1) &+ 1
        guard from % step == 0, from / step < UInt32(truncatingIfNeeded: r &>> 21 & 0xFFF) else { return c }
        let distance = Int64(bitPattern: r &<< 8) &>> 42
        return UInt32(truncatingIfNeeded: Int64(c) &+ distance)
    }

    /// Whether a character is a capital or small letter.
    public static func isCased(_ c: UInt32) -> Bool {
        let g = ShapingProperties(c).generalCategory
        return g == .lowercaseLetter || g == .uppercaseLetter || g == .titlecaseLetter || c == 0xAA || c == 0xBA || uppercase.map(c)[0] != c || lowercase.map(c)[0] != c
    }
    /// Whether a character is written as a small letter that has a capital.
    public static func isSmall(_ c: UInt32) -> Bool {
        if c < 0x80 { return c &- 0x61 < 26 }
        return uppercase.map(c) != ScalarTriple(c)
    }
    private static func isIgnorable(_ c: UInt32) -> Bool {
        let g = ShapingProperties(c).generalCategory, w = SegmentationProperties(c).wordBreak
        return g == .nonSpacingMark || g == .enclosingMark || g == .format || g == .modifierLetter || g == .modifierSymbol || w == .midLetter || w == .midNumLet || w == .singleQuote
    }

    /// Goes over the characters of part of a text, and what each becomes. Some vanish, others become several.
    ///
    /// The rest of the text is looked at too: a sigma has another form at the end of a word.
    public func forEach(in text: Span<UInt32>, _ range: Range<Int>, language: CaseLanguage = .other, isWordStart: (Int) -> Bool, _ body: (Int, ScalarTriple) -> Void) {
        for i in range {
            let c = text[i]
            switch self {
            case .uppercase: body(i, Self.upper(text, i, c, language))
            case .lowercase: body(i, Self.lower(text, i, c, language))
            case .capitalized:
                if isWordStart(i) {
                    if language == .turkic, c == 0x69 { body(i, ScalarTriple(0x130)) }
                    else if language == .armenian, c == 0x587 { body(i, ScalarTriple(0x535, 0x57E)) }
                    else { body(i, map(c)) }
                } else if language == .dutch, c == 0x6A, i > 0, text[i &- 1] | 0x20 == 0x69, isWordStart(i &- 1) { body(i, ScalarTriple(0x4A)) }
                else { body(i, ScalarTriple(c)) }
            }
        }
    }

    /// The accents on the character at `i`, whether they are parts of it or follow it.
    private static func accents(_ text: Span<UInt32>, _ i: Int, _ body: (UInt32) -> Void) {
        func parts(_ c: UInt32) { if let d = CanonicalMappings.decompose(c), d.second != 0 { parts(d.first); body(d.second) } }
        parts(text[i])
        var k = i &+ 1
        while k < text.count, ShapingProperties(text[k]).combiningClass != 0 { body(text[k]); k &+= 1 }
    }
    private static func base(_ c: UInt32) -> UInt32 { var c = c; while let d = CanonicalMappings.decompose(c) { c = d.first }; return c }

    private static func upper(_ text: Span<UInt32>, _ i: Int, _ c: UInt32, _ language: CaseLanguage) -> ScalarTriple {
        switch language {
        case .turkic where c == 0x69: return ScalarTriple(0x130)
        case .armenian where c == 0x587: return ScalarTriple(0x535, 0x54E)
        case .lithuanian where c == 0x307:
            // The dot is there only to be seen under an accent.
            var k = i &- 1
            while k > 0, ShapingProperties(text[k]).combiningClass != 0, ShapingProperties(text[k]).combiningClass != 230 { k &-= 1 }
            if k >= 0 { let b = base(text[k]); if b == 0x69 || b == 0x6A || b == 0x12F { return .empty } }
        case .greek where c &- 0x300 < 0x100 || c &- 0x1F00 < 0x100: return greek(text, i, c)
        default: break
        }
        return uppercase.map(c)
    }

    /// Capitals have no accents in Greek, except where two vowels would be read as one.
    private static func greek(_ text: Span<UInt32>, _ i: Int, _ c: UInt32) -> ScalarTriple {
        func isAccent(_ m: UInt32) -> Bool { m == 0x300 || m == 0x301 || m == 0x304 || m == 0x306 || m == 0x313 || m == 0x314 || m == 0x342 || m == 0x343 }
        func looks(_ i: Int) -> (isAccented: Bool, hasDots: Bool, hasIota: Bool) {
            var out = (false, false, false)
            accents(text, i) { m in
                if isAccent(m) || m == 0x344 { out.0 = true }
                if m == 0x308 || m == 0x344 { out.1 = true }
                if m == 0x345 { out.2 = true }
            }
            return out
        }
        if isAccent(c) { return .empty }
        if c == 0x344 { return ScalarTriple(0x308) }
        if c == 0x345 { return ScalarTriple(0x399) }
        let b = base(c), own = b == c && ShapingProperties(c).combiningClass != 0
        if own { return ScalarTriple(c) }
        let capital = uppercase.map(b)[0]
        var hasOwnDots = false, hasOwnIota = false, isAccented = false
        func parts(_ c: UInt32) { if let d = CanonicalMappings.decompose(c) { parts(d.first); if d.second == 0x308 { hasOwnDots = true }; if d.second == 0x345 { hasOwnIota = true }; if isAccent(d.second) { isAccented = true } } }
        parts(c)
        // An eta by itself is the word for "or".
        if capital == 0x397, looks(i).isAccented, !hasOwnIota {
            func isLetter(_ i: Int) -> Bool { i >= 0 && i < text.count && (isCased(text[i]) || ShapingProperties(text[i]).isMark && !isAccent(text[i])) }
            var after = i &+ 1
            while after < text.count, isAccent(text[after]) { after &+= 1 }
            if !isLetter(i &- 1), !isLetter(after) { return isAccented ? ScalarTriple(0x389) : ScalarTriple(0x397, 0x301) }
        }
        if hasOwnDots { return ScalarTriple(capital == 0x399 ? 0x3AA : capital == 0x3A5 ? 0x3AB : capital) }
        if capital == 0x399 || capital == 0x3A5, i > 0, !looks(i).hasDots, !isAccented {
            var k = i &- 1
            while k > 0, ShapingProperties(text[k]).combiningClass != 0 { k &-= 1 }
            let before = uppercase.map(base(text[k]))[0], l = looks(k)
            let joins = before == 0x391 || before == 0x395 || before == 0x39F || before == 0x3A5 || before == 0x397
            if joins, l.isAccented, !l.hasDots { return ScalarTriple(capital == 0x399 ? 0x3AA : 0x3AB) }
        }
        return hasOwnIota ? ScalarTriple(capital, 0x399) : ScalarTriple(capital)
    }

    private static func lower(_ text: Span<UInt32>, _ i: Int, _ c: UInt32, _ language: CaseLanguage) -> ScalarTriple {
        if c == 0x3A3 {
            func hasLetter(_ i: Int, _ step: Int) -> Bool {
                var k = i &+ step
                while k >= 0, k < text.count {
                    if !isIgnorable(text[k]) { return isCased(text[k]) }
                    k &+= step
                }
                return false
            }
            return ScalarTriple(hasLetter(i, -1) && !hasLetter(i, 1) ? 0x3C2 : 0x3C3)
        }
        if language == .turkic {
            func hasDot(_ i: Int) -> Bool {
                var k = i &+ 1
                while k < text.count {
                    if text[k] == 0x307 { return true }
                    let c = ShapingProperties(text[k]).combiningClass
                    if c == 0 || c == 230 { return false }
                    k &+= 1
                }
                return false
            }
            if c == 0x130 { return ScalarTriple(0x69) }
            if c == 0x49 { return ScalarTriple(hasDot(i) ? 0x69 : 0x131) }
            if c == 0x307 {
                var k = i &- 1
                while k > 0, ShapingProperties(text[k]).combiningClass != 0, ShapingProperties(text[k]).combiningClass != 230 { k &-= 1 }
                if k >= 0, text[k] == 0x49 { return .empty }
            }
        }
        if language == .lithuanian {
            switch c {
            case 0xCC: return ScalarTriple(0x69, 0x307, 0x300)
            case 0xCD: return ScalarTriple(0x69, 0x307, 0x301)
            case 0x128: return ScalarTriple(0x69, 0x307, 0x303)
            case 0x49, 0x4A, 0x12E:
                var hasAccent = false, k = i &+ 1
                while k < text.count, ShapingProperties(text[k]).combiningClass != 0 { if ShapingProperties(text[k]).combiningClass == 230 { hasAccent = true }; k &+= 1 }
                if hasAccent { return ScalarTriple(c == 0x12E ? 0x12F : c | 0x20, 0x307) }
            default: break
            }
        }
        return lowercase.map(c)
    }

    /// Changes the case of a text.
    public func callAsFunction(_ text: String, language: CaseLanguage = .other) -> String {
        let scalars = text.unicodeScalars.map { $0.value }
        let words = self == .capitalized ? Self.wordStarts(scalars.span) : []
        var out = String.UnicodeScalarView()
        forEach(in: scalars.span, 0..<scalars.count, language: language, isWordStart: { words[$0] }) { _, t in for k in 0..<t.count { if let u = Unicode.Scalar(t[k]) { out.append(u) } } }
        return String(out)
    }

    /// Which characters are the first letters of words.
    public static func wordStarts(_ text: Span<UInt32>) -> [Bool] {
        let words = TextSegmentation.boundaries(in: text, .word)
        var out = Array(repeating: false, count: text.count), isOpen = false
        for i in 0..<text.count {
            if words[i].contains(.word) { isOpen = true }
            let g = ShapingProperties(text[i]).generalCategory
            if isOpen, g.isLetter || g == .decimalNumber || g == .letterNumber || g == .otherNumber { out[i] = true; isOpen = false }
        }
        return out
    }
}
