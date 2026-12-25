// FontUnicode/Script.swift

import FontCore

/// A Unicode script, stored as a one-byte index into the generated script list.
@frozen
public struct Script: Equatable, Hashable, BitwiseCopyable, Sendable {
    public let index: UInt8

    @inlinable @inline(__always) public init(index: UInt8) { self.index = index }

    /// Finds a script by its ISO 15924 code (`Latn`, `Arab`, …). Unlisted codes give `.unknown`.
    public init(tag: Tag) {
        // `Qaai` and `Qaac` are the pre-standard aliases of Zinh and Copt.
        for i in 0..<Script.count where MappingData.scriptTags[i] == tag.rawValue {
            self = Script(index: UInt8(i)); return
        }
        switch tag.rawValue {
        case 0x5161_6169: self = .inherited
        case 0x5161_6163: self = .coptic
        case 0x5161_6167: self = .zawgyi
        case 0x4172_616E: self = .arabic // Aran
        case 0x4A70_616E, 0x4872_6B74: self = .katakana // Jpan, Hrkt
        case 0x4861_6E73, 0x4861_6E74: self = .han // Hans, Hant
        case 0x4B6F_7265: self = .hangul // Kore
        case 0x5379_7265, 0x5379_726A, 0x5379_726E: self = .syriac // Syre, Syrj, Syrn
        default: self = .unknown
        }
    }

    /// ISO 15924 code.
    public var tag: Tag {
        self == .zawgyi ? Tag(rawValue: 0x5161_6167) : Int(index) < Script.count ? Tag(rawValue: MappingData.scriptTags[Int(index)]) : Tag(rawValue: 0x5A7A_7A7A)
    }

    /// `Qaag`: Myanmar text in the Zawgyi encoding, which is laid out as it is stored. No character has this script; ask
    /// for it when you know that's what the text is.
    public static var zawgyi: Script { Script(index: 255) }

    /// Common and Inherited take their script from the surrounding text.
    @inlinable public var isReal: Bool { index > 2 }

    /// Horizontal direction, or `.invalid` for scripts written both ways (Old Italic, Runic…).
    public var horizontalDirection: Direction {
        switch self {
        case .arabic, .hebrew, .syriac, .thaana, .cypriot, .kharoshthi, .phoenician, .nko, .lydian, .avestan,
             .imperialAramaic, .inscriptionalPahlavi, .inscriptionalParthian, .oldSouthArabian, .oldTurkic,
             .samaritan, .mandaic, .meroiticCursive, .meroiticHieroglyphs, .manichaean, .mendeKikakui, .nabataean,
             .oldNorthArabian, .palmyrene, .psalterPahlavi, .hatran, .adlam, .hanifiRohingya, .oldSogdian, .sogdian,
             .elymaic, .chorasmian, .yezidi, .oldUyghur, .garay, .sidetic:
            return .rightToLeft
        case .oldHungarian, .oldItalic, .runic, .tifinagh:
            return .invalid
        default:
            return .leftToRight
        }
    }

    /// OpenType script tags to try, best first. Unused slots hold `DFLT`.
    public func openTypeTags() -> InlineArray<3, Tag> {
        var tags = InlineArray<3, Tag>(repeating: .dflt)
        var n = 0
        let modern: UInt32 = switch self {
        case .bengali: 0x626E_6732
        case .devanagari: 0x6465_7632
        case .gujarati: 0x676A_7232
        case .gurmukhi: 0x6775_7232
        case .kannada: 0x6B6E_6432
        case .malayalam: 0x6D6C_6D32
        case .oriya: 0x6F72_7932
        case .tamil: 0x746D_6C32
        case .telugu: 0x7465_6C32
        case .myanmar: 0x6D79_6D32
        default: 0
        }
        if modern != 0 {
            // The `xxx3` tags select the Universal Shaping Engine; Myanmar never got one.
            if self != .myanmar { tags[n] = Tag(rawValue: modern | 1); n &+= 1 }
            tags[n] = Tag(rawValue: modern); n &+= 1
        }
        tags[n] = switch self {
        case .common, .inherited, .unknown: .dflt
        case .hiragana: Tag(rawValue: 0x6B61_6E61)
        case .lao: Tag(rawValue: 0x6C61_6F20)
        case .yi: Tag(rawValue: 0x7969_2020)
        case .nko: Tag(rawValue: 0x6E6B_6F20)
        case .vai: Tag(rawValue: 0x7661_6920)
        default: Tag(rawValue: tag.rawValue | 0x2000_0000)
        }
        return tags
    }

    /// Whether `scalar`'s Script_Extensions (or Script) include this script.
    public func contains(_ scalar: UInt32) -> Bool {
        let p = ShapingProperties(scalar)
        guard p.hasScriptExtensions, let slice = ScriptExtensions(scalar) else { return p.script == self }
        return slice.contains(self)
    }
}

/// The set of scripts a character is used with, for characters shared between several.
public struct ScriptExtensions: Equatable, BitwiseCopyable, Sendable {
    let start: UInt16
    public let count: Int

    /// `nil` when the character has no explicit Script_Extensions, i.e. its Script is the whole answer.
    public init?(_ scalar: UInt32) {
        let lo = partitionPoint(MappingData.extensionStarts.count) { MappingData.extensionEnds[$0] < scalar }
        guard lo < MappingData.extensionStarts.count, MappingData.extensionStarts[lo] <= scalar else { return nil }
        let s = MappingData.extensionSlices[lo]
        start = s &>> 5; count = Int(s & 31)
    }

    public subscript(i: Int) -> Script {
        precondition(i >= 0 && i < count)
        return Script(index: MappingData.extensionScripts[Int(start) &+ i])
    }

    public func contains(_ script: Script) -> Bool {
        for i in 0..<count where self[i] == script { return true }
        return false
    }
}
