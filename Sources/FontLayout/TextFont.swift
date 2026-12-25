// FontLayout/TextFont.swift
// Fonts ready for laying out text, and which of several fonts draws a character.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// A font at a point in its design space, with everything line layout needs to know about it. Share one instance
/// between all the text that uses it; sizes are chosen per piece of text.
public final class TextFont: Sendable {
    /// Unscaled: shaping happens in font units, so one result serves every size.
    public let shaping: ShapingFont
    /// In font units.
    public let metrics: FontMetrics
    /// Whether the font draws in colour, as emoji fonts do.
    public let hasColor: Bool
    /// Whether glyphs are spaced or drawn differently at each size, by the font's own wish.
    public let adaptsToSize: Bool
    /// Whether the font has all letters, digits and signs of ASCII.
    let coversASCII: Bool

    /// `pointSize` matters only to fonts that adapt to it, and then the font is for that size alone.
    public init(_ face: ShapingFace, axes: [(Tag, Float)] = [], style: SyntheticStyle = SyntheticStyle(), pointSize: Float = 0) {
        let position = axes.isEmpty ? [] : face.font.normalizedCoordinates(for: axes)
        shaping = ShapingFont(face, pointSize: pointSize, coordinates: position, style: style)
        metrics = FontMetrics(face.font, coordinates: shaping.coordinates)
        let font = face.font
        adaptsToSize = font.hasTable(.trak) || font.axes.contains { $0.tag == .opsz }
        hasColor = font.hasTable(.colr) || font.hasTable(.sbix) || font.hasTable(.cbdt) || font.hasTable(.svg)
        var coversASCII = true
        for c in UInt32(0x20)..<0x7F where face.glyph(for: c) == 0 { coversASCII = false }
        self.coversASCII = coversASCII
    }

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

    /// Whether the font can draw a whole user-perceived character: every part of it, or parts put together.
    func covers(_ scalars: Span<UInt32>, _ range: Range<Int>) -> Bool {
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
    public init(scalars: [UInt32], script: Script, language: LanguageTag = .none, prefersColor: Bool = false) {
        self.scalars = scalars; self.script = script; self.language = language; self.prefersColor = prefersColor
    }
}

/// Which font draws what, by the numbers a shaper gives to fonts and styles. Texts ask for the same characters again and again, and looking through a system's
/// fonts takes long. So does counting who holds a font, when many threads do.
struct FontAnswers: Sendable {
    /// Said of characters that are drawn with whatever drew the one before.
    static let same = -1
    private struct Answer: BitwiseCopyable { var scalar = UInt32.max, script = Script.common, style: Int16 = 0, font: Int16 = 0 }
    private struct Key: Hashable { var scalars: SIMD4<UInt32>, script: Script, style: Int }
    /// For characters of one scalar, by its last bits.
    private var single: [Answer] = []
    private var others: [Key: Int] = [:]
    private var isEmpty = true

    /// To be called when styles or fonts get other numbers.
    mutating func forget() {
        if isEmpty { return }
        for i in single.indices { single[i].scalar = .max }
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
            return a.scalar == c && a.script == script && a.style == style ? Int(a.font) : nil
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
            single[Int(c & 1023)] = Answer(scalar: c, script: script, style: small, font: Int16(truncatingIfNeeded: font))
        }
    }
}

/// Fonts in order of preference. Each character is drawn with the first that has it.
public struct FontCascade: Sendable {
    public var fonts: [TextFont]
    /// Asked when none of `fonts` has a character, for example to search the system's fonts.
    public var fallback: (@Sendable (FallbackRequest) -> TextFont?)?

    public init(_ fonts: [TextFont], fallback: (@Sendable (FallbackRequest) -> TextFont?)? = nil) {
        precondition(!fonts.isEmpty, "A cascade needs at least one font")
        self.fonts = fonts
        self.fallback = fallback
    }
    public init(_ font: TextFont) { fonts = [font]; fallback = nil }

    func isSame(as other: FontCascade) -> Bool {
        guard fonts.count == other.fonts.count else { return false }
        for i in fonts.indices where fonts[i] !== other.fonts[i] { return false }
        return true
    }

    /// Picks the font for the user-perceived character at `range`. Nothing if it is to be the one that drew what is before.
    func font(
        for scalars: Span<UInt32>, _ range: Range<Int>, script: Script, language: LanguageTag
    ) -> TextFont? {
        let c = scalars[range.lowerBound]
        // The usual case, decided without looking anything up twice.
        if range.count == 1, c < 0x2000, fonts[0].glyph(for: c) != 0 { return fonts[0] }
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
            if let f = fallback(FallbackRequest(scalars: text, script: script, language: language, prefersColor: color)) { return f }
        }
        if let second { return second }
        // Nobody has all of it. A font with the base letter shows the most.
        for f in fonts where f.covers(c) { return f }
        return fonts[0]
    }
}
