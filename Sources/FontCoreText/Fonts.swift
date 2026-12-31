// FontCoreText/Fonts.swift
// Fonts under Core Text's names.

import CG
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontText
import FontUnicode

/// What text without a font is set in.
let defaultFont: CTFont = CTFontCreateWithName("Helvetica", 12)

/// Core Text always has some font to offer, and so do we, as long as one is installed.
private func anyFont(_ size: Float, _ matrix: AffineTransform2D) -> CTFont {
    for name in ["Helvetica", "Helvetica Neue", "Arial", "DejaVu Sans"] { if let f = Font(FontDescriptor(name: name), size: size, matrix: matrix, in: .system) { return CTFont(f) } }
    for i in SystemFonts.shared.library.fonts.indices {
        var d = FontDescriptor()
        d.name = SystemFonts.shared.library.fonts[i].postScriptName
        if let f = Font(d, size: size, matrix: matrix, in: .system) { return CTFont(f) }
    }
    preconditionFailure("There are no fonts on this machine.")
}
private func points(_ size: CGFloat) -> Float { size > 0 ? Float(size) : 12 }
private func matrix(_ m: CGAffineTransform?) -> AffineTransform2D { m.map { AffineTransform2D($0) } ?? .identity }

// MARK: - Making fonts

/// If there is no font of that name, one that looks as usual takes its place.
public func CTFontCreateWithName(_ name: String, _ size: CGFloat, _ m: CGAffineTransform? = nil) -> CTFont {
    if let use = InterfaceUse(name: name) { return CTFontCreateWithFontDescriptor(CTFontDescriptor(use.descriptor, FontContext(use: use)), size, m) }
    return Font(name, size: points(size), in: .system).map { CTFont($0.with(matrix(m))) } ?? anyFont(points(size), matrix(m))
}
public func CTFontCreateWithNameAndOptions(_ name: String, _ size: CGFloat, _ m: CGAffineTransform?, _ options: CTFontOptions) -> CTFont { CTFontCreateWithName(name, size, m) }
public func CTFontCreateWithFontDescriptor(_ descriptor: CTFontDescriptor, _ size: CGFloat, _ m: CGAffineTransform? = nil) -> CTFont {
    let d = descriptor.descriptor, c = descriptor.context, size = size > 0 ? Float(size) : d.size ?? 12
    return Font(d, size: size, matrix: m.map { AffineTransform2D($0) }, in: c.fallback.source).map { CTFont($0, c) } ?? anyFont(size, matrix(m))
}
public func CTFontCreateWithFontDescriptorAndOptions(_ descriptor: CTFontDescriptor, _ size: CGFloat, _ m: CGAffineTransform?, _ options: CTFontOptions) -> CTFont { CTFontCreateWithFontDescriptor(descriptor, size, m) }

extension CTFontFallbackOption {
    var source: FontSource {
        if self == .default { return .system }
        if self == .system || self == .userInstalled { return SystemFonts.shared.source(fallingBackToUserFonts: self == .userInstalled) }
        var source = FontSource.system
        source.fallback = nil
        return source
    }
}

/// Keeps the size if none is given. An ordinary font stays the same whatever style is asked for, unless a font is named; a font of the interface becomes another.
public func CTFontCreateCopyWithAttributes(_ font: CTFont, _ size: CGFloat, _ m: CGAffineTransform?, _ attributes: CTFontDescriptor?) -> CTFont {
    let size = size > 0 ? Float(size) : font.font.size, old = font.font
    guard let attributes else { return CTFont(old.withSize(size, matrix: m.map { AffineTransform2D($0) }), font.context, font.uiType) }
    let new = attributes.descriptor, turn = m.map { AffineTransform2D($0) } ?? new.matrix
    if new.own != nil || new.index != nil || new.name != nil || new.family != nil || new.style != nil {
        return CTFontCreateWithFontDescriptor(new.size == Float(size) ? attributes : CTFontDescriptor(new, attributes.context), CGFloat(size), m)
    }
    var c = font.context
    let isRestyled = c.use != nil && (new.weight != nil || new.width != nil || !new.traits.isEmpty)
    if isRestyled || !new.cascade.isEmpty || !new.language.isEmpty || attributes.context.fallback != .default {
        var d = font.described
        if isRestyled {
            let t = new.query
            d.weight = t.weight; d.width = new.width ?? d.width; d.traits = new.traits
            c.use = c.use?.with(weight: t.weight, isItalic: t.isItalic)
        }
        for v in new.variation { d = d.withVariation(v.tag, v.value) }
        for f in new.features { d = d.withFeature(f) }
        if !new.cascade.isEmpty { d.cascade = new.cascade }
        if !new.language.isEmpty { d.language = new.language }
        if attributes.context.fallback != .default { c.fallback = attributes.context.fallback }
        if let f = Font(d, size: size, matrix: turn, in: c.fallback.source) { return CTFont(f, c) }
    }
    var f = old.withSize(size, matrix: turn)
    if !new.variation.isEmpty { f = f.withVariation(new.variation) }
    if !new.features.isEmpty { f = f.withFeatures(f.features.filter { o in !new.features.contains { $0.tag == o.tag } } + new.features) }
    return CTFont(f, c, font.uiType)
}
public func CTFontCreateCopyWithSymbolicTraits(_ font: CTFont, _ size: CGFloat, _ m: CGAffineTransform?, _ value: CTFontSymbolicTraits, _ mask: CTFontSymbolicTraits) -> CTFont? {
    guard let f = font.font.withTraits(value, mask: mask, size: size > 0 ? Float(size) : nil, in: font.context.fallback.source) else { return nil }
    // Made-up styles aren't members of the family, and neither is one that is only similar.
    let all: CTFontSymbolicTraits = [.italic, .bold, .condensed, .expanded], wanted = font.font.traits.subtracting(mask).union(value.intersection(mask))
    guard f.face.shaping.style == SyntheticStyle(), f.traits.intersection(all) == wanted.intersection(all) else { return nil }
    var c = font.context
    c.use = c.use?.with(weight: f.weight, isItalic: f.traits.contains(.italic))
    return CTFont(m.map { f.with(AffineTransform2D($0)) } ?? f, c)
}
public func CTFontCreateCopyWithFamily(_ font: CTFont, _ size: CGFloat, _ m: CGAffineTransform?, _ family: String) -> CTFont? {
    var d = FontDescriptor(family: family)
    d.weight = font.font.weight; d.width = font.font.width
    if font.font.traits.contains(.italic) { d.traits.insert(.italic) }
    guard SystemFonts.shared.library.contains(family: family) else { return nil }
    return Font(d, size: size > 0 ? Float(size) : font.font.size, matrix: m.map { AffineTransform2D($0) } ?? font.font.matrix, in: .system).map { CTFont($0) }
}
public func CTFontCreateForString(_ current: CTFont, _ string: String, _ range: CFRange) -> CTFont { CTFontCreateForStringWithLanguage(current, string, range, nil) }
public func CTFontCreateForStringWithLanguage(_ current: CTFont, _ string: String, _ range: CFRange, _ language: String?) -> CTFont {
    let units = Array(string.utf16), a = min(max(range.location, 0), units.count), n = min(max(range.length, 0), units.count - a)
    let f = current.font.font(for: String(decoding: units[a..<a + n], as: UTF16.self), language: language.map { LanguageTag($0) } ?? .none)
    return f == current.font ? current : CTFont(f)
}
public func CTFontCreateWithGraphicsFont(_ graphicsFont: CGFont, _ size: CGFloat, _ m: CGAffineTransform?, _ attributes: CTFontDescriptor?) -> CTFont {
    (try? Font(data: graphicsFont.data, size: points(size))).map { CTFont($0.with(matrix(m))) } ?? anyFont(points(size), matrix(m))
}
extension Font {
    func with(_ m: AffineTransform2D) -> Font { m == matrix ? self : withSize(size, matrix: m) }
}

// MARK: - Asking fonts

extension CTFont {
    /// A description that leads back to this very font, wherever it came from.
    var described: FontDescriptor {
        var d = font.descriptor
        d.size = font.size
        if font.matrix != .identity { d.matrix = font.matrix }
        if context.use != nil {
            // Asked for by its use, so that another weight can be another file.
            d.name = nil; d.index = nil; d.family = d.family ?? "system-ui"
            d.weight = font.weight; d.width = font.width; d.traits = font.traits.intersection(.italic)
            d.variation.removeAll { $0.tag == .wght || $0.tag == .wdth }
            return d
        }
        d.name = font.postScriptName
        if d.index == nil, d.own == nil {
            let face = font.face.shaping.face
            if let i = SystemFonts.shared.index(of: face) { d = d.at(i) } else { d.own = OwnFace(face) }
        }
        return d
    }
}
public func CTFontCopyFontDescriptor(_ font: CTFont) -> CTFontDescriptor { CTFontDescriptor(font.described, font.context) }
public func CTFontCopyAttribute(_ font: CTFont, _ attribute: String) -> Any? {
    attribute == kCTFontNameAttribute ? font.font.postScriptName : CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(font), attribute)
}
public func CTFontGetSize(_ font: CTFont) -> CGFloat { CGFloat(font.font.size) }
public func CTFontGetMatrix(_ font: CTFont) -> CGAffineTransform { CGAffineTransform(font.font.matrix) }
public func CTFontGetSymbolicTraits(_ font: CTFont) -> CTFontSymbolicTraits { font.font.traits }
public func CTFontCopyTraits(_ font: CTFont) -> [String: Any] {
    let f = font.font, t = f.traits
    return [kCTFontSymbolicTrait: t.rawValue, kCTFontWeightTrait: Double(NormalizedTrait.weight(f.weight)), kCTFontWidthTrait: Double(NormalizedTrait.width(f.width)),
            kCTFontSlantTrait: Double(slant(f))]
}
/// Half turns, by the slope of the caret.
private func slant(_ f: Font) -> Float {
    let m = f.face.metrics
    // Some fonts that lean don't say how much.
    if m.caretRun == 0 { return f.traits.contains(.italic) ? 0.05 : 0 }
    return FloatMath.atan2(Float(m.caretRun), Float(max(m.caretRise, 1))) / .pi
}
public func CTFontCopyDefaultCascadeListForLanguages(_ font: CTFont, _ languagePrefList: [String]?) -> [CTFontDescriptor]? {
    let languages = languagePrefList.map { $0.map { LanguageTag($0) } } ?? SystemUser.languages
    var seen: Set<Int> = []
    return SystemFonts.shared.fonts(covering: languages, font.font.descriptor.query).fonts.filter { seen.insert($0.index).inserted }.map {
        CTFontDescriptor(FontDescriptor(name: SystemFonts.shared.library.postScriptName(of: $0)))
    }
}

public func CTFontCopyPostScriptName(_ font: CTFont) -> String { font.font.postScriptName }
public func CTFontCopyFamilyName(_ font: CTFont) -> String { font.font.familyName }
public func CTFontCopyFullName(_ font: CTFont) -> String { font.font.fullName }
public func CTFontCopyDisplayName(_ font: CTFont) -> String { font.font.displayName }
private func nameKey(_ k: String) -> FontNameKey? {
    switch k {
    case kCTFontCopyrightNameKey: .copyright
    case kCTFontFamilyNameKey: .family
    case kCTFontSubFamilyNameKey: .subfamily
    case kCTFontUniqueNameKey: .unique
    case kCTFontFullNameKey: .full
    case kCTFontVersionNameKey: .version
    case kCTFontPostScriptNameKey: .postScript
    case kCTFontTrademarkNameKey: .trademark
    case kCTFontManufacturerNameKey: .manufacturer
    case kCTFontDesignerNameKey: .designer
    case kCTFontDescriptionNameKey: .description
    case kCTFontVendorURLNameKey: .vendorURL
    case kCTFontDesignerURLNameKey: .designerURL
    case kCTFontLicenseNameKey: .license
    case kCTFontLicenseURLNameKey: .licenseURL
    case kCTFontSampleTextNameKey: .sampleText
    case kCTFontPostScriptCIDNameKey: .postScriptCID
    default: nil
    }
}
public func CTFontCopyName(_ font: CTFont, _ key: String) -> String? {
    let k = nameKey(key)
    return k == .family ? font.font.familyName : k == .subfamily ? font.font.name(.style) : k.flatMap { font.font.name($0) }
}
/// The name in the language that suits the user best, and which language that is.
public func CTFontCopyLocalizedName(_ font: CTFont, _ key: String, _ actualLanguage: inout String?) -> String? {
    guard let k = nameKey(key), let found = font.font.localizedName(k, languages: SystemUser.languages) else { return nil }
    actualLanguage = found.language.string
    return found.name
}
/// The glyph for a character, or 0. Characters that are blank in every font look like a space where a font doesn't have them.
@inline(__always) func glyph(_ map: borrowing CharacterMap.View, _ c: UInt32) -> CGGlyph {
    let g = map.glyph(c)
    if g != 0 { return CGGlyph(truncatingIfNeeded: g) }
    return switch c {
    case 0x9, 0xA, 0xD, 0xA0, 0x2028, 0x2029: CGGlyph(truncatingIfNeeded: map.glyph(0x20))
    default: 0
    }
}
public func CTFontCopyLocalizedName(_ font: CTFont, _ key: String, _: Never? = nil) -> String? { var l: String?; return CTFontCopyLocalizedName(font, key, &l) }

public func CTFontCopyCharacterSet(_ font: CTFont) -> CFCharacterSet { font.font.characters }
public func CFCharacterSetIsLongCharacterMember(_ set: CFCharacterSet, _ character: UInt32) -> Bool { set.contains(character) }
/// Always Mac Roman, since text is Unicode now.
public func CTFontGetStringEncoding(_ font: CTFont) -> CFStringEncoding { 0 }
public func CTFontCopySupportedLanguages(_ font: CTFont) -> [String] { font.font.languages.map(\.string) }

/// One glyph for each UTF-16 unit; the second of a pair gets 0. Returns whether there were glyphs for all.
@discardableResult
public func CTFontGetGlyphsForCharacters(_ font: CTFont, _ characters: [UniChar], _ glyphs: inout [CGGlyph], _ count: CFIndex) -> Bool {
    let n = min(count, characters.count)
    while glyphs.count < n { glyphs.append(0) }
    var glyphs = glyphs.mutableSpan
    return font.font.face.shaping.face.withCharacterMap { map in
        var all = true, i = 0
        while i < n {
            var c = UInt32(characters[i]), units = 1
            if c & 0xFC00 == 0xD800, i + 1 < n, characters[i + 1] & 0xFC00 == 0xDC00 { c = 0x10000 + (c & 0x3FF) << 10 + UInt32(characters[i + 1] & 0x3FF); units = 2 }
            glyphs[i] = glyph(map, c)
            if glyphs[i] == 0 { all = false }
            if units == 2 { glyphs[i + 1] = 0 }
            i += units
        }
        return all
    }
}

public func CTFontGetAscent(_ font: CTFont) -> CGFloat { CGFloat(font.font.ascent) }
public func CTFontGetDescent(_ font: CTFont) -> CGFloat { CGFloat(font.font.descent) }
public func CTFontGetLeading(_ font: CTFont) -> CGFloat { CGFloat(font.font.leading) }
public func CTFontGetUnitsPerEm(_ font: CTFont) -> UInt32 { UInt32(font.font.unitsPerEm) }
public func CTFontGetGlyphCount(_ font: CTFont) -> CFIndex { font.font.glyphCount }
public func CTFontGetBoundingBox(_ font: CTFont) -> CGRect { CGRect(font.font.boundingBox) }
public func CTFontGetUnderlinePosition(_ font: CTFont) -> CGFloat { CGFloat(font.font.underlinePosition) }
public func CTFontGetUnderlineThickness(_ font: CTFont) -> CGFloat { CGFloat(font.font.underlineThickness) }
public func CTFontGetSlantAngle(_ font: CTFont) -> CGFloat { CGFloat(font.font.slantAngle) }
public func CTFontGetCapHeight(_ font: CTFont) -> CGFloat { CGFloat(font.font.capHeight) }
public func CTFontGetXHeight(_ font: CTFont) -> CGFloat { CGFloat(font.font.xHeight) }

// MARK: - Glyphs

func ids(_ g: [CGGlyph], _ n: Int) -> [GlyphID] { g.prefix(n).map { GlyphID(rawValue: UInt32($0)) } }
public func CTFontGetGlyphWithName(_ font: CTFont, _ glyphName: String) -> CGGlyph { CGGlyph(font.font.glyph(named: glyphName)?.rawValue ?? 0) }
public func CTFontCopyNameForGlyph(_ font: CTFont, _ glyph: CGGlyph) -> String? { Int(glyph) < font.font.glyphCount ? font.font.name(of: GlyphID(rawValue: UInt32(glyph))) : nil }

/// Fills in a box for each glyph and returns one around them all, as if they were in the same place.
@discardableResult
public func CTFontGetBoundingRectsForGlyphs(_ font: CTFont, _ orientation: CTFontOrientation, _ glyphs: [CGGlyph], _ rects: inout [CGRect], _ count: CFIndex) -> CGRect {
    let g = ids(glyphs, count), boxes = font.font.bounds(of: g).map { CGRect($0) }
    var all = CGRect.null
    for (i, b) in boxes.enumerated() {
        var b = b
        if orientation == .vertical { let t = font.font.verticalTranslations(of: [g[i]])[0]; b = b.offsetBy(dx: CGFloat(t.x), dy: CGFloat(t.y)) }
        if i < rects.count { rects[i] = b } else { rects.append(b) }
        if !b.isEmpty { all = all.union(b) }
    }
    return all.isNull ? .zero : all
}
public func CTFontGetBoundingRectsForGlyphs(_ font: CTFont, _ orientation: CTFontOrientation, _ glyphs: [CGGlyph], _: Never?, _ count: CFIndex) -> CGRect { var r: [CGRect] = []; return CTFontGetBoundingRectsForGlyphs(font, orientation, glyphs, &r, count) }
/// As wide as the glyphs' advances and as high as a line.
@discardableResult
public func CTFontGetOpticalBoundsForGlyphs(_ font: CTFont, _ glyphs: [CGGlyph], _ rects: inout [CGRect], _ count: CFIndex, _ options: CFOptionFlags) -> CGRect {
    let f = font.font
    var all = CGRect.null
    for (i, a) in f.advances(of: ids(glyphs, count)).enumerated() {
        let b = CGRect(x: 0, y: CGFloat(-f.descent), width: CGFloat(a), height: CGFloat(f.ascent + f.descent))
        if i < rects.count { rects[i] = b } else { rects.append(b) }
        all = all.union(b)
    }
    return all.isNull ? .zero : all
}
public func CTFontGetOpticalBoundsForGlyphs(_ font: CTFont, _ glyphs: [CGGlyph], _: Never?, _ count: CFIndex, _ options: CFOptionFlags) -> CGRect { var r: [CGRect] = []; return CTFontGetOpticalBoundsForGlyphs(font, glyphs, &r, count, options) }
/// Fills in how far each glyph moves the pen, and returns the sum.
@discardableResult
public func CTFontGetAdvancesForGlyphs(_ font: CTFont, _ orientation: CTFontOrientation, _ glyphs: [CGGlyph], _ advances: inout [CGSize], _ count: CFIndex) -> Double {
    var sum = 0.0
    if orientation != .vertical {
        let f = font.font, n = min(max(0, count), glyphs.count), k = f.size / Float(f.unitsPerEm) * f.matrix.xx
        while advances.count < n { advances.append(.zero) }
        var out = advances.mutableSpan
        f.face.withShaping {
            $0.horizontalAdvances(of: glyphs.span.extracting(first: n)) { i, a in
                let a = Double(Float(a) * k)
                out[i] = CGSize(width: a, height: 0)
                sum += a
            }
        }
        return sum
    }
    for (i, a) in font.font.advances(of: ids(glyphs, count), vertical: true).enumerated() {
        let s = CGSize(width: CGFloat(a), height: 0)
        if i < advances.count { advances[i] = s } else { advances.append(s) }
        sum += Double(a)
    }
    return sum
}
public func CTFontGetAdvancesForGlyphs(_ font: CTFont, _ orientation: CTFontOrientation, _ glyphs: [CGGlyph], _: Never?, _ count: CFIndex) -> Double { var a: [CGSize] = []; return CTFontGetAdvancesForGlyphs(font, orientation, glyphs, &a, count) }
public func CTFontGetVerticalTranslationsForGlyphs(_ font: CTFont, _ glyphs: [CGGlyph], _ translations: inout [CGSize], _ count: CFIndex) {
    for (i, t) in font.font.verticalTranslations(of: ids(glyphs, count)).enumerated() {
        let s = CGSize(width: CGFloat(t.x), height: CGFloat(t.y))
        if i < translations.count { translations[i] = s } else { translations.append(s) }
    }
}
public func CTFontCreatePathForGlyph(_ font: CTFont, _ glyph: CGGlyph, _ m: CGAffineTransform? = nil) -> CGPath? {
    font.font.path(of: GlyphID(rawValue: UInt32(glyph))).map { PathMaker.make($0, matrix(m)) }
}
/// Fills in at most `maxPositions` places inside a ligature where a caret can stand, and returns how many there are.
@discardableResult
public func CTFontGetLigatureCaretPositions(_ font: CTFont, _ glyph: CGGlyph, _ positions: inout [CGFloat], _ maxPositions: CFIndex) -> CFIndex {
    let all = font.font.ligatureCarets(of: GlyphID(rawValue: UInt32(glyph)))
    for (i, v) in all.prefix(max(0, maxPositions)).enumerated() { if i < positions.count { positions[i] = CGFloat(v) } else { positions.append(CGFloat(v)) } }
    return all.count
}
public func CTFontGetLigatureCaretPositions(_ font: CTFont, _ glyph: CGGlyph, _: Never?, _ maxPositions: CFIndex) -> CFIndex { font.font.ligatureCarets(of: GlyphID(rawValue: UInt32(glyph))).count }

/// Draws glyphs in the context's fill colour, each at its own position.
public func CTFontDrawGlyphs(_ font: CTFont, _ glyphs: [CGGlyph], _ positions: [CGPoint], _ count: Int, _ context: CGContext) {
    let k = font.font.size / Float(font.font.unitsPerEm), m = font.font.matrix, tm = context.textMatrix
    context.within(CGAffineTransform(a: tm.a, b: tm.b, c: tm.c, d: tm.d, tx: 0, ty: 0)) {
        let ppem = font.font.size * context.pixelsPerPoint, face = font.font.face
        ContextSink.draw(into: context) { sink in
            painters.withFirstFree { painter in
                painter.nextFrame()
                for i in 0..<min(count, glyphs.count, positions.count) {
                    let t = AffineTransform2D(xx: m.xx * k, yx: m.yx * k, xy: m.xy * k, yy: m.yy * k, dx: m.dx + Float(positions[i].x), dy: m.dy + Float(positions[i].y))
                    painter.draw(GlyphID(rawValue: UInt32(glyphs[i])), of: face, t, ppem: ppem, color: contextColor, into: &sink)
                }
            }
        }
    }
}

// MARK: - Features, axes and tables

public func CTFontCopyVariationAxes(_ font: CTFont) -> [[String: Any]]? { axisDictionaries(font.font) }
func axisDictionaries(_ f: Font) -> [[String: Any]]? {
    let axes = f.axes
    if axes.isEmpty { return nil }
    return axes.map {
        [kCTFontVariationAxisIdentifierKey: $0.tag.rawValue, kCTFontVariationAxisNameKey: $0.name, kCTFontVariationAxisMinimumValueKey: Double($0.minimum),
         kCTFontVariationAxisMaximumValueKey: Double($0.maximum), kCTFontVariationAxisDefaultValueKey: Double($0.defaultValue), kCTFontVariationAxisHiddenKey: $0.isHidden]
    }
}
public func CTFontCopyVariation(_ font: CTFont) -> [UInt32: Any]? {
    if font.font.axes.isEmpty { return nil }
    return variation(font.font.variation.filter { v in font.font.axes.contains { $0.tag == v.tag && $0.defaultValue != v.value } })
}
func variation(_ v: [FontAxisSetting]) -> [UInt32: Any] { Dictionary(v.map { ($0.tag.rawValue, Double($0.value)) }, uniquingKeysWith: { $1 }) }

/// Apple's settings, followed by the font's OpenType features.
public func CTFontCopyFeatures(_ font: CTFont) -> [[String: Any]]? {
    var out: [[String: Any]] = font.font.appleFeatures.map { f in
        var d: [String: Any] = [kCTFontFeatureTypeIdentifierKey: f.identifier, kCTFontFeatureTypeNameKey: f.name, kCTFontFeatureTypeSelectorsKey: f.selectors.map { s in
            var d: [String: Any] = [kCTFontFeatureSelectorIdentifierKey: s.identifier, kCTFontFeatureSelectorNameKey: s.name]
            if s.isDefault { d[kCTFontFeatureSelectorDefaultKey] = true }
            return d
        }]
        if f.isExclusive { d[kCTFontFeatureTypeExclusiveKey] = true }
        return d
    }
    for f in font.font.availableFeatures {
        out.append([kCTFontOpenTypeFeatureTag: f.tag.string, kCTFontFeatureTypeNameKey: f.name ?? f.tag.string,
                    kCTFontFeatureTypeSelectorsKey: [[kCTFontFeatureSelectorNameKey: "Off", kCTFontOpenTypeFeatureValue: 0], [kCTFontFeatureSelectorNameKey: "On", kCTFontOpenTypeFeatureValue: 1]] as [[String: Any]]])
    }
    return out.isEmpty ? nil : out
}
public func CTFontCopyFeatureSettings(_ font: CTFont) -> [[String: Any]]? { font.font.features.isEmpty ? nil : settings(font.font.features) }
func settings(_ f: [FontFeature]) -> [[String: Any]] {
    f.map { $0.tag.rawValue <= 0xFFFF ? [kCTFontFeatureTypeIdentifierKey: Int($0.tag.rawValue), kCTFontFeatureSelectorIdentifierKey: Int($0.value)] : [kCTFontOpenTypeFeatureTag: $0.tag.string, kCTFontOpenTypeFeatureValue: Int($0.value)] }
}
func feature(_ d: [String: Any]) -> FontFeature? {
    if let t = d[kCTFontOpenTypeFeatureTag] as? String, t.utf8.count == 4 { return FontFeature(Tag(ascii: t), UInt32(max(0, number(d[kCTFontOpenTypeFeatureValue]) ?? 1))) }
    guard let t = number(d[kCTFontFeatureTypeIdentifierKey]), let s = number(d[kCTFontFeatureSelectorIdentifierKey]) else { return nil }
    return .apple(type: Int(t), selector: Int(s))
}
public func CTFontCopyGraphicsFont(_ font: CTFont, _: Never? = nil) -> CGFont? {
    // Members of a collection become files of their own.
    let f = font.font.file, isShared = f.data.starts(with: "ttcf".utf8)
    return CGDataProvider(data: isShared ? FontFile.write(f.version, f.tables.map { ($0.tag, Array(f.data[$0.range])) }) : f.data).flatMap { CGFont($0) }
}
public func CTFontCopyAvailableTables(_ font: CTFont, _ options: CTFontTableOptions) -> [CTFontTableTag]? { font.font.tableTags.map(\.rawValue) }
public func CTFontHasTable(_ font: CTFont, _ tag: CTFontTableTag) -> Bool { font.font.file.hasTable(Tag(rawValue: tag)) }
public func CTFontCopyTable(_ font: CTFont, _ table: CTFontTableTag, _ options: CTFontTableOptions) -> [UInt8]? { font.font.table(Tag(rawValue: table)).map { Array($0) } }
public func CTFontGetUIFontType(_ font: CTFont) -> CTFontUIFontType { font.uiType }

/// A picture that can stand in a line of text at any size.
public protocol CTAdaptiveImageProviding {
    /// The picture for a size in points, and where it goes: the offset of its lower left corner from the baseline, and its size.
    func image(forProposedSize proposedSize: CGSize, scaleFactor: CGFloat, imageOffset: inout CGPoint, imageSize: inout CGSize) -> CGImage?
}
public func CTFontGetTypographicBoundsForAdaptiveImageProvider(_ font: CTFont, _ provider: (any CTAdaptiveImageProviding)?) -> CGRect {
    let side = CGFloat(font.font.ascent + font.font.descent)
    return CGRect(x: 0, y: CGFloat(-font.font.descent), width: side, height: side)
}
public func CTFontDrawImageFromAdaptiveImageProviderAtPoint(_ font: CTFont, _ provider: any CTAdaptiveImageProviding, _ point: CGPoint, _ context: CGContext) {
    let box = CTFontGetTypographicBoundsForAdaptiveImageProvider(font, provider)
    var offset = box.origin, size = box.size
    guard let image = provider.image(forProposedSize: box.size, scaleFactor: CGFloat(context.pixelsPerPoint), imageOffset: &offset, imageSize: &size) else { return }
    context.draw(image, in: CGRect(x: point.x + offset.x, y: point.y + offset.y, width: size.width, height: size.height))
}
