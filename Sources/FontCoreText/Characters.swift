// FontCoreText/Characters.swift
// Which font and which glyph a character gets, and which glyphs have colours of their own.

import CG
import FontCore
import FontGraphics
import FontShaper
import FontText
import FontUnicode

private func scalars(_ units: some Collection<UniChar>) -> [Unicode.Scalar] { Array(String(decoding: units, as: UTF16.self).unicodeScalars) }

// MARK: - Other fonts

/// The font for the beginning of a text: `currentFont` as long as it has the characters, and otherwise the one that takes its place. `coveredLength` becomes the number of
/// characters it has from the start on. `nil` if no font has the first one.
public func CTFontCreateForCharactersWithLanguage(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?, _ coveredLength: inout CFIndex) -> CTFont? {
    font(currentFont, characters, length, language, nil, &coveredLength)
}
public func CTFontCreateForCharactersWithLanguage(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?, _: Never? = nil) -> CTFont? {
    var n = 0
    return font(currentFont, characters, length, language, nil, &n)
}
/// The same with a say in where the other font may come from. With no source at all, the answer is `nil` unless `currentFont` has everything.
public func CTFontCreateForCharactersWithLanguageAndOption(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?, _ option: CTFontFallbackOption,
                                                           _ coveredLength: inout CFIndex) -> CTFont? {
    font(currentFont, characters, length, language, option, &coveredLength)
}
public func CTFontCreateForCharactersWithLanguageAndOption(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?, _ option: CTFontFallbackOption,
                                                           _: Never? = nil) -> CTFont? {
    var n = 0
    return font(currentFont, characters, length, language, option, &n)
}
public func CTFontCreateForCharacters(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ coveredLength: inout CFIndex) -> CTFont? {
    font(currentFont, characters, length, nil, nil, &coveredLength)
}
/// What `CTFontCreateForCharactersWithLanguage` finds, described as the font that it really is, even if it is one of the interface.
public func CTFontCreatePhysicalFontDescriptorForCharactersWithLanguage(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?,
                                                                        _ coveredLength: inout CFIndex) -> CTFontDescriptor? {
    font(currentFont, characters, length, language, nil, &coveredLength).map { CTFontCopyFontDescriptor(CTFontCopyPhysicalFont($0) ?? $0) }
}
public func CTFontCreatePhysicalFontDescriptorForCharactersWithLanguage(_ currentFont: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?,
                                                                        _: Never? = nil) -> CTFontDescriptor? {
    var n = 0
    return CTFontCreatePhysicalFontDescriptorForCharactersWithLanguage(currentFont, characters, length, language, &n)
}

private func font(_ current: CTFont, _ characters: [UniChar], _ length: CFIndex, _ language: String?, _ option: CTFontFallbackOption?, _ covered: inout CFIndex) -> CTFont? {
    let text = scalars(characters.prefix(max(0, length)))
    covered = 0
    guard let found = current.font.font(forStartOf: text, language: language.map { LanguageTag($0) } ?? .none, in: option?.source) else { return nil }
    if option == [], found.count < text.count { return nil }
    covered = text[..<found.count].reduce(0) { $0 + UTF16.width($1) }
    return found.font == current.font ? current : CTFont(found.font, FontContext(fallback: option ?? current.context.fallback))
}

// MARK: - Glyphs

/// One glyph for each character of a range of Unicode, 0 for those that the font doesn't have. Always `true`, as in Core Text.
@discardableResult
public func CTFontGetGlyphsForCharacterRange(_ font: CTFont, _ glyphs: inout [CGGlyph], _ range: CFRange) -> Bool {
    font.font.face.shaping.face.withCharacterMap { map in
        for i in 0..<max(0, range.length) {
            let g = UInt32(exactly: range.location + i).map { glyph(map, $0) } ?? 0
            if i < glyphs.count { glyphs[i] = g } else { glyphs.append(g) }
        }
    }
    return true
}
/// Like `CTFontGetGlyphsForCharacters`, with the forms that the font has for vertical lines.
@discardableResult
public func CTFontGetVerticalGlyphsForCharacters(_ font: CTFont, _ characters: [UniChar], _ glyphs: inout [CGGlyph], _ count: CFIndex) -> Bool {
    let hasAll = CTFontGetGlyphsForCharacters(font, characters, &glyphs, count), n = min(max(0, count), characters.count)
    for (i, g) in font.font.verticalForms(of: ids(glyphs, n)).enumerated() { glyphs[i] = CGGlyph(truncatingIfNeeded: g.rawValue) }
    return hasAll
}
/// How far glyphs move the pen when text is drawn at whole pixels: rounded for horizontal lines, and as they are for vertical ones.
public func CTFontGetUnsummedAdvancesForGlyphsAndStyle(_ font: CTFont, _ orientation: CTFontOrientation, _ style: CGFontRenderingStyle, _ glyphs: [CGGlyph], _ advances: inout [CGSize],
                                                        _ count: CFIndex) {
    let isVertical = orientation == .vertical
    for (i, a) in font.font.advances(of: ids(glyphs, count), vertical: isVertical).enumerated() {
        let s = CGSize(width: CGFloat(isVertical ? a : a.rounded()), height: 0)
        if i < advances.count { advances[i] = s } else { advances.append(s) }
    }
}
/// The glyphs that a setting of a feature can begin to change something at. The dictionary is one as in `kCTFontFeatureSettingsAttribute`.
public func CTFontCopyGlyphCoverageForFeature(_ font: CTFont, _ featureDictionary: [String: Any]) -> CFBitVector {
    feature(featureDictionary).map { font.font.glyphs(changedBy: $0) } ?? CFBitVector(glyphCount: font.font.glyphCount)
}

// MARK: - Colour

/// All glyphs that have colours of their own. `nil` if there are none.
public func CTFontCopyColorGlyphCoverage(_ font: CTFont) -> CFBitVector? {
    let all = font.font.colorGlyphs
    return all.isEmpty ? nil : all
}
/// Whether a glyph is a picture, a document or painted with gradients, rather than plain shapes on top of each other.
public func CTFontHasComplexColorFormatForGlyph(_ font: CTFont, _ glyph: CGGlyph) -> Bool {
    font.font.color(of: GlyphID(rawValue: UInt32(glyph))).map { $0 != .layers } ?? false
}
/// How large the picture is, in pixels per em, that a glyph is drawn from on a screen with `contentsScale` pixels per point. 0 for glyphs that aren't pictures.
///
/// Emoji are as large here as the font's size says. Core Text draws Apple's larger below 26 points, and has larger pictures for them.
public func CTFontGetSbixImageSizeForGlyphAndContentsScale(_ font: CTFont, _ glyph: CGGlyph, _ contentsScale: CGFloat) -> CGFloat {
    CGFloat(font.font.pictureSize(of: GlyphID(rawValue: UInt32(glyph)), pixelsPerPoint: Float(contentsScale)) ?? 0)
}
public func CTFontIsAppleColorEmoji(_ font: CTFont) -> Bool { ["AppleColorEmoji", ".AppleColorEmojiUI"].contains(font.font.postScriptName) }
