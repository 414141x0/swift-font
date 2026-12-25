// FontUnicode/UnicodeProperties.swift
// Property types and the one-load-per-scalar accessors over the generated tables.

import FontCore

/// Text writing direction.
public enum Direction: UInt8, Equatable, Hashable, BitwiseCopyable, Sendable {
    case invalid = 0
    case leftToRight = 4
    case rightToLeft = 5
    case topToBottom = 6
    case bottomToTop = 7

    @inlinable public var isHorizontal: Bool { self == .leftToRight || self == .rightToLeft }
    @inlinable public var isVertical: Bool { self == .topToBottom || self == .bottomToTop }
    @inlinable public var isBackward: Bool { self == .rightToLeft || self == .bottomToTop }
    @inlinable public var isForward: Bool { self == .leftToRight || self == .topToBottom }

    @inlinable public var reversed: Direction {
        switch self {
        case .leftToRight: .rightToLeft
        case .rightToLeft: .leftToRight
        case .topToBottom: .bottomToTop
        case .bottomToTop: .topToBottom
        case .invalid: .invalid
        }
    }
}

/// General_Category. The generator relies on this order.
public enum GeneralCategory: UInt8, Equatable, Hashable, BitwiseCopyable, Sendable {
    case control = 0, format, unassigned, privateUse, surrogate
    case lowercaseLetter, modifierLetter, otherLetter, titlecaseLetter, uppercaseLetter
    case spacingMark, enclosingMark, nonSpacingMark
    case decimalNumber, letterNumber, otherNumber
    case connectPunctuation, dashPunctuation, closePunctuation, finalPunctuation
    case initialPunctuation, otherPunctuation, openPunctuation
    case currencySymbol, modifierSymbol, mathSymbol, otherSymbol
    case lineSeparator, paragraphSeparator, spaceSeparator

    @inlinable public var isMark: Bool { rawValue &- 10 < 3 }
    @inlinable public var isLetter: Bool { rawValue &- 5 < 5 }
}

/// Cursive joining behaviour (Arabic, Syriac, N'Ko, Mongolian, …).
///
/// Syriac *Alaph* and *Dalath Rish* get their own cases because their joining forms depend on the neighbour's
/// joining group, not just its type.
public enum JoiningType: UInt8, Equatable, Hashable, BitwiseCopyable, Sendable {
    case nonJoining = 0, rightJoining, leftJoining, dualJoining, joinCausing, transparent, alaph, dalathRish
}

/// How a character stands in vertical text (UAX #50).
public enum VerticalOrientation: UInt8, Equatable, Hashable, BitwiseCopyable, Sendable {
    case rotated = 0, transformedRotated, transformedUpright, upright
}

/// Everything shaping needs to know about a scalar, packed in one word and fetched with a single trie walk.
@frozen
public struct ShapingProperties: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var bits: UInt64

    @inlinable @inline(__always) public init(bits: UInt64) { self.bits = bits }

    /// Looks the scalar up in the built-in Unicode 18 tables.
    @inlinable @inline(__always) public init(_ scalar: UInt32) { bits = ShapingData.word(scalar) }

    @inlinable @inline(__always) func field(_ shift: UInt64, _ width: UInt64) -> UInt8 {
        UInt8(truncatingIfNeeded: bits &>> shift & (1 &<< width &- 1))
    }
    @inlinable @inline(__always) func flag(_ shift: UInt64) -> Bool { bits &>> shift & 1 != 0 }

    @inlinable public var generalCategory: GeneralCategory {
        GeneralCategory(rawValue: field(0, 5)) ?? .unassigned
    }
    /// General_Category is Mn, Mc or Me.
    @inlinable @inline(__always) public var isMark: Bool { field(0, 5) &- 10 < 3 }
    /// Canonical_Combining_Class.
    @inlinable @inline(__always) public var combiningClass: UInt8 { field(5, 8) }
    /// Combining class permuted into the order OpenType fonts expect marks in (Hebrew, Arabic, Thai, Tibetan…).
    @inlinable @inline(__always) public var shapingCombiningClass: UInt8 { field(13, 8) }
    @inlinable @inline(__always) public var script: Script { Script(index: field(21, 8)) }
    @inlinable @inline(__always) public var joiningType: JoiningType {
        JoiningType(rawValue: field(29, 3)) ?? .nonJoining
    }
    /// Category in the Indic, Khmer and Myanmar syllable grammars.
    @inlinable @inline(__always) public var indicCategory: UInt8 { field(32, 6) }
    @inlinable @inline(__always) public var indicPosition: UInt8 { field(38, 4) }
    /// Category in the Universal Shaping Engine grammar.
    @inlinable @inline(__always) public var useCategory: UInt8 { field(42, 6) }
    /// Hidden by the shaper when unhandled by the font. Narrower than the Unicode property: Hangul fillers show.
    @inlinable @inline(__always) public var isHiddenWhenShaping: Bool { flag(48) }
    @inlinable @inline(__always) public var isDefaultIgnorable: Bool { flag(49) }
    @inlinable @inline(__always) public var hasCanonicalDecomposition: Bool { flag(50) }
    @inlinable @inline(__always) public var hasMirror: Bool { flag(52) }
    @inlinable @inline(__always) public var hasScriptExtensions: Bool { flag(53) }
    @inlinable @inline(__always) public var isExtendedPictographic: Bool { flag(54) }
    @inlinable @inline(__always) public var hasEmojiPresentation: Bool { flag(55) }
    @inlinable @inline(__always) public var isEmoji: Bool { flag(58) }
    @inlinable public var verticalOrientation: VerticalOrientation {
        VerticalOrientation(rawValue: field(56, 2)) ?? .rotated
    }
}

/// Everything the bidi, line, word, sentence and grapheme algorithms need, also one load per scalar.
@frozen
public struct SegmentationProperties: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var bits: UInt32

    @inlinable @inline(__always) public init(bits: UInt32) { self.bits = bits }
    @inlinable @inline(__always) public init(_ scalar: UInt32) { bits = SegmentationData.word(scalar) }

    @inlinable @inline(__always) func field(_ shift: UInt32, _ width: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: bits &>> shift & (1 &<< width &- 1))
    }

    @inlinable @inline(__always) public var bidiClass: BidiClass { BidiClass(rawValue: field(0, 5)) ?? .l }
    @inlinable @inline(__always) public var lineBreak: LineBreakClass { LineBreakClass(rawValue: field(5, 6)) ?? .al }
    @inlinable @inline(__always) public var graphemeBreak: GraphemeBreakClass {
        GraphemeBreakClass(rawValue: field(11, 4)) ?? .other
    }
    /// Indic_Conjunct_Break: 0 none, 1 consonant, 2 extend, 3 linker.
    @inlinable @inline(__always) var conjunctBreak: UInt8 { field(15, 2) }
    @inlinable @inline(__always) public var wordBreak: WordBreakClass {
        WordBreakClass(rawValue: field(17, 5)) ?? .other
    }
    @inlinable @inline(__always) public var sentenceBreak: SentenceBreakClass {
        SentenceBreakClass(rawValue: field(22, 4)) ?? .other
    }
    /// East_Asian_Width is Fullwidth, Wide or Halfwidth.
    @inlinable @inline(__always) public var isEastAsian: Bool { field(26, 3) >= 3 }
    @inlinable @inline(__always) public var isExtendedPictographic: Bool { field(29, 1) != 0 }
    /// Bidi_Paired_Bracket_Type: 0 none, 1 open, 2 close.
    @inlinable @inline(__always) var bracketType: UInt8 { field(30, 2) }
}

/// Canonical composition, decomposition and mirroring.
public enum CanonicalMappings {
    @usableFromInline static let sBase: UInt32 = 0xAC00
    @usableFromInline static let lBase: UInt32 = 0x1100
    @usableFromInline static let vBase: UInt32 = 0x1161
    @usableFromInline static let tBase: UInt32 = 0x11A7

    /// The canonical decomposition of `scalar` into at most two scalars; `second` is 0 for singletons.
    public static func decompose(_ scalar: UInt32) -> (first: UInt32, second: UInt32)? {
        let s = scalar &- sBase
        if s < 11172 {
            let t = s % 28
            return t != 0 ? (scalar &- t, tBase &+ t) : (lBase &+ s / 588, vBase &+ s % 588 / 28)
        }
        let lo = partitionPoint(MappingData.decomposeKeys.count) { MappingData.decomposeKeys[$0] < scalar }
        guard lo < MappingData.decomposeKeys.count, MappingData.decomposeKeys[lo] == scalar else { return nil }
        let v = MappingData.decomposeValues[lo]
        return (UInt32(truncatingIfNeeded: v & 0x1FFFFF), UInt32(truncatingIfNeeded: v &>> 21))
    }

    /// The canonical decomposition of `scalar` as far as it goes, in the order of its parts' classes.
    package static func parts(of scalar: UInt32) -> [UInt32] {
        guard let (a, b) = decompose(scalar) else { return [scalar] }
        return parts(of: a) + (b == 0 ? [] : [b])
    }

    /// The primary composite of `a` followed by `b`, if there is one.
    public static func compose(_ a: UInt32, _ b: UInt32) -> UInt32? {
        let s = a &- sBase
        if s < 11172, s % 28 == 0, b &- tBase &- 1 < 27 { return a &+ (b &- tBase) }
        if a &- lBase < 19, b &- vBase < 21 { return sBase &+ ((a &- lBase) &* 21 &+ (b &- vBase)) &* 28 }
        let key = UInt64(a) &<< 21 | UInt64(b)
        let lo = partitionPoint(MappingData.composeKeys.count) { MappingData.composeKeys[$0] < key }
        guard lo < MappingData.composeKeys.count, MappingData.composeKeys[lo] == key else { return nil }
        return MappingData.composeValues[lo]
    }

    /// Bidi_Mirroring_Glyph, or `scalar` itself.
    public static func mirror(_ scalar: UInt32) -> UInt32 {
        let lo = partitionPoint(MappingData.mirrorKeys.count) { MappingData.mirrorKeys[$0] < scalar }
        guard lo < MappingData.mirrorKeys.count, MappingData.mirrorKeys[lo] == scalar else { return scalar }
        return MappingData.mirrorValues[lo]
    }
}

/// Supplies character data to the shaper.
///
/// `BuiltInUnicodeProvider` is the default and needs no other library. Conform a type of your own to use the
/// platform's tables, or to give private-use characters shaping properties.
public protocol UnicodeProvider: Sendable {
    func shapingProperties(of scalar: UInt32) -> ShapingProperties
    func decompose(_ scalar: UInt32) -> (first: UInt32, second: UInt32)?
    func compose(_ a: UInt32, _ b: UInt32) -> UInt32?
    func mirror(_ scalar: UInt32) -> UInt32
}

/// Unicode 18 data compiled into the library.
public struct BuiltInUnicodeProvider: UnicodeProvider {
    public static let shared = BuiltInUnicodeProvider()
    @inlinable public init() {}
    @inlinable @inline(__always) public func shapingProperties(of scalar: UInt32) -> ShapingProperties { .init(scalar) }
    @inlinable @inline(__always) public func decompose(_ scalar: UInt32) -> (first: UInt32, second: UInt32)? {
        CanonicalMappings.decompose(scalar)
    }
    @inlinable @inline(__always) public func compose(_ a: UInt32, _ b: UInt32) -> UInt32? { CanonicalMappings.compose(a, b) }
    @inlinable @inline(__always) public func mirror(_ scalar: UInt32) -> UInt32 { CanonicalMappings.mirror(scalar) }
}
