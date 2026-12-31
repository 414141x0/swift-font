// FontLayout/TextFont.swift
// Fonts ready for laying out text, and which of several fonts draws a character.

import FontCore
import FontParser
import FontShaper
import FontUnicode
import Sync

/// A font at a point in its design space, with everything line layout needs to know about it. Share one instance
/// between all the text that uses it; sizes are chosen per piece of text.
public final class TextFont: Sendable {
    /// Unscaled: shaping happens in font units, so one result serves every size.
    public let shaping: ShapingFont
    /// Lends it. Other modules copy it otherwise, which counts six references up and down, and there are calls that take less than a microsecond.
    package func withShaping<Result>(_ body: (borrowing ShapingFont) -> Result) -> Result { body(shaping) }
    /// Where it was put on its axes, in their own units. Those of which nothing was said are where the font has them by itself.
    public let variation: [FontAxisSetting]
    /// In font units.
    public let metrics: FontMetrics
    /// Whether the font draws in colour, as emoji fonts do.
    public let hasColor: Bool
    /// Whether glyphs are spaced or drawn differently at each size, by the font's own wish.
    public let adaptsToSize: Bool
    /// How large its letters are, to compare with those of others.
    let letters: LetterSize
    /// Whether the font has all letters, digits and signs of ASCII.
    let coversASCII: Bool
    /// Whether it is one of the old fonts whose lines Core Text sets further apart than they ask for.
    package let needsRoom: Bool

    /// `pointSize` matters only to fonts that adapt to it, and then the font is for that size alone.
    public init(_ face: ShapingFace, axes: [(Tag, Float)] = [], style: SyntheticStyle = SyntheticStyle(), pointSize: Float = 0) {
        let position = axes.isEmpty ? [] : face.font.normalizedCoordinates(for: axes)
        variation = axes.map { FontAxisSetting(tag: $0.0, value: $0.1) }
        shaping = ShapingFont(face, pointSize: pointSize, coordinates: position, style: style)
        let facts = face.layoutFacts.getOrInitialize { Self.facts(face) }
        var metrics = FontMetrics(face.font, coordinates: shaping.coordinates)
        if facts.isForInterface {
            metrics.ascender = metrics.unitsPerEm * 0.96679688; metrics.descender = metrics.unitsPerEm * -0.2109375; metrics.lineGap = 0
        }
        self.metrics = metrics
        needsRoom = facts.needsRoom
        adaptsToSize = face.appliesTracking || facts.hasOpticalSize
        hasColor = facts.hasColor
        coversASCII = facts.coversASCII
        letters = LetterSize(metrics, shaping)
    }

    private static func facts(_ face: ShapingFace) -> ShapingFace.LayoutFacts {
        let font = face.font, name = font.name(6) ?? ""
        var coversASCII = true
        for c in UInt32(0x20)..<0x7F where face.glyph(for: c) == 0 { coversASCII = false }
        // Apple's systems set these next to San Francisco, and lines with them are as high as those without.
        let isForInterface = name.utf8.first == 0x2E && [".PingFangUIText", ".CJKSymbolsFallback", ".HiraKakuInterface", ".HiraginoSansGBInterface"].contains { name.hasPrefix($0) }
        return ShapingFace.LayoutFacts(coversASCII: coversASCII, hasColor: font.hasTable(.colr) || font.hasTable(.sbix) || font.hasTable(.cbdt) || font.hasTable(.svg),
                                       hasOpticalSize: font.axes.contains { $0.tag == .opsz }, needsRoom: needsRoom(name), isForInterface: isForInterface)
    }

    private static func needsRoom(_ name: String) -> Bool {
        for (start, others) in [("Helvetica", "HelveticaNeue"), ("Times-", ""), ("Courier", "CourierNew"), ("Palatino-", ""), ("HoeflerText-", "HoeflerText-Ornaments"), ("Skia-", ""), ("GranthaSangamMN-", "")]
        where name.hasPrefix(start) && (others.isEmpty || !name.hasPrefix(others)) { return true }
        return ["AcademyEngravedLetPlain", "PartyLetPlain", "STSong", "Sathu", "Silom"].contains(name)
    }

    /// The same as `init`, but fonts that were asked for lately are not made again. For those that are another font at each size.
    package static func shared(_ face: ShapingFace, axes: [(Tag, Float)], style: SyntheticStyle, pointSize: Float) -> TextFont {
        var h = Hasher()
        h.combine(ObjectIdentifier(face)); h.combine(pointSize); h.combine(style.boldX); h.combine(style.slant)
        for a in axes { h.combine(a.0.rawValue); h.combine(a.1) }
        let key = h.finalize()
        func isWanted(_ f: TextFont) -> Bool {
            guard f.shaping.face === face, f.shaping.pointSize == pointSize, f.shaping.style == style, f.variation.count == axes.count else { return false }
            for i in axes.indices where f.variation[i].tag != axes[i].0 || f.variation[i].value != axes[i].1 { return false }
            return true
        }
        if let known = recent.withLock({ r in r.keys.firstIndex(of: key).map { r.fonts[$0] } }), isWanted(known) { return known }
        let made = TextFont(face, axes: axes, style: style, pointSize: pointSize)
        recent.withLock { r in
            if r.fonts.count < 64 { r.keys.append(key); r.fonts.append(made); return }
            r.keys[r.oldest] = key; r.fonts[r.oldest] = made
            r.oldest = (r.oldest &+ 1) & 63
        }
        return made
    }
    private struct Recent { var keys: [Int] = [], fonts: [TextFont] = [], oldest = 0 }
    private static let recent = Mutex(Recent())

    public convenience init(data: [UInt8], index: Int = 0, axes: [(Tag, Float)] = []) throws(FontError) {
        self.init(try ShapingFace(data: data, index: index), axes: axes)
    }

    public func glyph(for scalar: UInt32) -> UInt32 { shaping.face.glyph(for: scalar) }

    /// Whether the font can draw a character, by itself or taken apart.
    public func covers(_ scalar: UInt32) -> Bool {
        if glyph(for: scalar) != 0 { return true }
        let p = ShapingProperties(scalar)
        if p.isDefaultIgnorable { return true }
        guard p.hasCanonicalDecomposition, let d = CanonicalMappings.decompose(scalar) else { return false }
        return covers(d.first) && (d.second == 0 || covers(d.second))
    }

    /// Whether its letters have serifs, as far as the font says.
    public var hasSerifs: Bool {
        let font = shaping.face.font, at = font.offset(of: .os2, atLeast: 34), b = font.bytes
        if at == 0 { return false }
        let style = b.u8(at &+ 30)
        return style != 0 ? style <= 5 || style == 7 : b.u8(at &+ 32) == 2 && 2...10 ~= b.u8(at &+ 33)
    }

    /// Whether the font can draw a whole user-perceived character: every part of it, or parts put together.
    package func covers(_ scalars: Span<UInt32>, _ range: Range<Int>) -> Bool {
        var base: UInt32 = 0
        for i in range {
            let c = scalars[i]
            if i > range.lowerBound, let whole = CanonicalMappings.compose(base, c), glyph(for: whole) != 0 {
                base = whole
                continue
            }
            if !covers(c) { return false }
            if !ShapingProperties(c).isMark { base = c }
        }
        return true
    }
}

/// What a font is wanted for, when none of the listed ones will do.
public struct FallbackRequest: Sendable {
    /// One user-perceived character.
    public let scalars: [UInt32]
    public let script: Script
    public let language: LanguageTag
    public let prefersColor: Bool
    /// The size of the text. 0 if nobody knows.
    public let size: Float
    public init(scalars: [UInt32], script: Script, language: LanguageTag = .none, prefersColor: Bool = false, size: Float = 0) {
        self.scalars = scalars; self.script = script; self.language = language; self.prefersColor = prefersColor; self.size = size
    }
    package func with(_ language: LanguageTag) -> FallbackRequest { FallbackRequest(scalars: scalars, script: script, language: language, prefersColor: prefersColor, size: size) }
}

/// Which font draws what, by the numbers a shaper gives to fonts and styles. Texts ask for the same characters again and again, and looking through a system's
/// fonts takes long. So does counting who holds a font, when many threads do.
struct FontAnswers: Sendable {
    /// Said of characters that are drawn with whatever drew the one before.
    static let same = -1
    private struct Answer: BitwiseCopyable { var scalar = UInt32.max, script = Script.common, style: Int16 = 0, font: Int16 = 0, round: UInt16 = 0 }
    private struct Key: Hashable { var scalars: SIMD4<UInt32>, script: Script, style: Int }
    /// For characters of one scalar, by its last bits.
    private var single: [Answer] = []
    private var others: [Key: Int] = [:]
    private var isEmpty = true
    /// Answers of other rounds don't count.
    private var round: UInt16 = 0

    /// To be called when styles or fonts get other numbers.
    mutating func forget() {
        if isEmpty { return }
        round &+= 1
        if round == 0 { for i in single.indices { single[i].scalar = .max } }
        others.removeAll(keepingCapacity: true)
        isEmpty = true
    }
    private static func key(_ scalars: Span<UInt32>, _ range: Range<Int>, _ script: Script, _ style: Int) -> Key {
        var key = Key(scalars: SIMD4(repeating: .max), script: script, style: style)
        for i in range { key.scalars[i &- range.lowerBound] = scalars[i] }
        return key
    }
    @inline(__always)
    func answer(_ scalars: Span<UInt32>, _ range: Range<Int>, _ script: Script, _ style: Int) -> Int? {
        if range.count == 1 {
            if single.isEmpty { return nil }
            let c = scalars[range.lowerBound], a = single[Int(c & 1023)]
            return a.scalar == c && a.round == round && a.script == script && a.style == style ? Int(a.font) : nil
        }
        return range.count <= 4 ? others[Self.key(scalars, range, script, style)] : nil
    }
    mutating func keep(_ font: Int, _ scalars: Span<UInt32>, _ range: Range<Int>, _ script: Script, _ style: Int) {
        guard range.count <= 4, let small = Int16(exactly: style) else { return }
        isEmpty = false
        if range.count > 1 { others[Self.key(scalars, range, script, style)] = font }
        else {
            if single.isEmpty { single = [Answer](repeating: Answer(), count: 1024) }
            let c = scalars[range.lowerBound]
            single[Int(c & 1023)] = Answer(scalar: c, script: script, style: small, font: Int16(truncatingIfNeeded: font), round: round)
        }
    }
}

/// How large the letters of the other fonts are next to those of the first.
public enum FallbackSizing: UInt8, Sendable {
    /// As the style says. Fonts fill the same size differently, so that a word in another font can look too large or too small.
    case asStyled
    /// Small letters are as high as those of the first font, and ideographs as wide: as its own if it has some, and otherwise as wide as the size says, or
    /// about two letters if all of its letters are equally wide.
    case matched
}

/// How large the letters of a font are, as a part of its size. 0 is what it doesn't have.
struct LetterSize: BitwiseCopyable, Sendable {
    /// How high an `x` is, and how wide 水 is.
    private var small: Float = 0, ideograph: Float = 0
    /// How wide ideographs of others are to be, if it has none.
    private var wanted: Float = 1

    init(_ m: FontMetrics, _ font: ShapingFont) {
        let em = m.unitsPerEm
        if font.face.glyph(for: 0x78) != 0 { small = m.xHeight / em }
        let water = font.face.glyph(for: 0x6C34)
        if water != 0 { ideograph = Float(font.horizontalAdvance(of: water)) / em }
        let letter = font.face.glyph(for: 0x30)
        // Not higher than the highest letters with their accents, so that lines don't get higher.
        if m.isFixedPitch, letter != 0 { wanted = min(1.5 * m.capHeight, 2 * Float(font.horizontalAdvance(of: letter))) / em }
    }
    /// The size at which this font goes with another one at `size`. In sixteenths of a point, so that glyphs can be kept.
    func size(_ first: LetterSize, at size: Float, _ script: Script) -> Float {
        let ratio: Float
        switch script {
        case .han, .hiragana, .katakana, .hangul, .bopomofo: ratio = ideograph > 0 ? (first.ideograph > 0 ? first.ideograph : first.wanted) / ideograph : 1
        default: ratio = small > 0 && first.small > 0 ? first.small / small : 1
        }
        // Whatever goes beyond this is a mistake in one of the fonts.
        guard ratio > 0.5, ratio < 2, abs(ratio - 1) > 0.01 else { return size }
        return max((size * ratio * 16).rounded(), 1) / 16
    }
}

/// Fonts in order of preference. Each character is drawn with the first that has it.
public struct FontCascade: Sendable {
    public var fonts: [TextFont]
    public var sizing = FallbackSizing.asStyled
    /// Draws lines, blocks and dots that fill a cell of the first font (U+2500 to 259F and U+2800 to 28FF), before all others. In other fonts they rarely
    /// meet, as each has its own idea of how high a line is.
    public var cells: TextFont?
    /// Asked when none of `fonts` has a character, for example to search the system's fonts.
    public var fallback: (@Sendable (FallbackRequest) -> TextFont?)?

    public init(_ fonts: [TextFont], fallback: (@Sendable (FallbackRequest) -> TextFont?)? = nil) {
        precondition(!fonts.isEmpty, "A cascade needs at least one font")
        self.fonts = fonts
        self.fallback = fallback
    }
    public init(_ font: TextFont) { fonts = [font]; fallback = nil }

    func isSame(as other: FontCascade) -> Bool {
        guard fonts.count == other.fonts.count, sizing == other.sizing, cells === other.cells else { return false }
        for i in fonts.indices where fonts[i] !== other.fonts[i] { return false }
        return true
    }

    @inline(__always) static func isCell(_ c: UInt32) -> Bool { c &- 0x2500 < 0xA0 || c &- 0x2800 < 0x100 }

    /// Picks the font for the user-perceived character at `range`. Nothing if it is to be the one that drew what is before.
    package func font(
        for scalars: Span<UInt32>, _ range: Range<Int>, script: Script, language: LanguageTag, size: Float = 0
    ) -> TextFont? {
        let c = scalars[range.lowerBound]
        // The usual case, decided without looking anything up twice.
        if range.count == 1, c < 0x2000, fonts[0].glyph(for: c) != 0 { return fonts[0] }
        if let cells, range.count == 1, Self.isCell(c), cells.glyph(for: c) != 0 { return cells }
        let p = ShapingProperties(c)
        if range.count == 1, p.generalCategory == .control || p.isDefaultIgnorable { return nil }

        var color = p.hasEmojiPresentation
        for i in range {
            switch scalars[i] {
            case 0xFE0E: color = false
            case 0xFE0F, 0x20E3, 0x1F3FB...0x1F3FF: color = true
            default: break
            }
        }
        var second: TextFont?
        for f in fonts where f.covers(scalars, range) {
            if !p.isEmoji && !color || f.hasColor == color { return f }
            if second == nil { second = f }
        }
        if second == nil || color, let fallback {
            var text: [UInt32] = []
            for i in range { text.append(scalars[i]) }
            if let f = fallback(FallbackRequest(scalars: text, script: script, language: language, prefersColor: color, size: size)) { return f }
        }
        if let second { return second }
        // Nobody has all of it. A font with the base letter shows the most.
        for f in fonts where f.covers(c) { return f }
        return fonts[0]
    }
}
