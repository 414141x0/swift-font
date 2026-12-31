// FontText/Font.swift
// A font at a size: names, measurements, glyphs and shapes.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode
import Sync

/// What a font is like, in broad strokes.
public struct FontTraits: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let italic = FontTraits(rawValue: 1 << 0), bold = FontTraits(rawValue: 1 << 1)
    public static let expanded = FontTraits(rawValue: 1 << 5), condensed = FontTraits(rawValue: 1 << 6)
    public static let monospaced = FontTraits(rawValue: 1 << 10), vertical = FontTraits(rawValue: 1 << 11)
    public static let optimizedForUI = FontTraits(rawValue: 1 << 12), colorGlyphs = FontTraits(rawValue: 1 << 13), composite = FontTraits(rawValue: 1 << 14)

    /// How the letters are built, which is one of 16 kinds rather than a set.
    public enum Design: UInt32, Sendable {
        case unknown = 0, oldStyleSerifs = 1, transitionalSerifs = 2, modernSerifs = 3, clarendonSerifs = 4, slabSerifs = 5, freeformSerifs = 7
        case sansSerif = 8, ornamental = 9, script = 10, symbolic = 12
    }
    public var design: Design { Design(rawValue: rawValue >> 28) ?? .unknown }
    public init(_ design: Design) { rawValue = design.rawValue << 28 }
}

/// Numbers for how heavy, wide and slanted a font is, from -1 to 1 with 0 for the ordinary, as Core Text counts them.
public enum NormalizedTrait {
    private static let weights: [(Float, Float)] = [(1, -1), (100, -0.8), (200, -0.6), (300, -0.4), (400, 0), (500, 0.23), (600, 0.3), (700, 0.4), (800, 0.56), (900, 0.62), (1000, 1)]
    private static func map(_ v: Float, _ from: (Int) -> Float, _ to: (Int) -> Float) -> Float {
        let n = weights.count
        if v <= from(0) { return to(0) }
        for i in 1..<n where v <= from(i) { return to(i &- 1) + (v - from(i &- 1)) / (from(i) - from(i &- 1)) * (to(i) - to(i &- 1)) }
        return to(n &- 1)
    }
    /// From a weight between 1 and 1000.
    public static func weight(_ v: Float) -> Float { map(v, { weights[$0].0 }, { weights[$0].1 }) }
    public static func weight(fromNormalized v: Float) -> Float { map(v, { weights[$0].1 }, { weights[$0].0 }) }
    /// From a width in percent.
    public static func width(_ v: Float) -> Float { min(max((v - 100) / 125, -1), 1) }
    public static func width(fromNormalized v: Float) -> Float { 100 + v * 125 }
    /// From an angle in degrees, clockwise.
    public static func slant(_ v: Float) -> Float { min(max(v / 30, -1), 1) }
}

/// Texts that a font has about itself. The numbers are those of the `name` table.
public enum FontNameKey: UInt16, CaseIterable, Sendable {
    case copyright = 0, family = 1, subfamily = 2, unique = 3, full = 4, version = 5, postScript = 6, trademark = 7, manufacturer = 8, designer = 9
    case description = 10, vendorURL = 11, designerURL = 12, license = 13, licenseURL = 14, style = 17, sampleText = 19, postScriptCID = 20
}

/// An axis along which a font can vary.
public struct FontAxis: Equatable, Sendable {
    public let tag: Tag
    public let name: String
    public let minimum: Float
    public let maximum: Float
    public let defaultValue: Float
    /// Whether the font asks not to show the axis to people.
    public let isHidden: Bool
}

/// Something about a font's looks that can be turned on or chosen.
public struct FontFeatureChoice: Equatable, Sendable {
    public let tag: Tag
    /// What the font's makers call it, if they gave it a name.
    public let name: String?
}

/// A setting as Apple's `feat` table describes it.
public struct AppleFeature: Equatable, Sendable {
    public struct Selector: Equatable, Sendable {
        public let identifier: Int
        public let name: String
        public let isDefault: Bool
    }
    public let identifier: Int
    public let name: String
    /// Whether only one of the selectors can be on.
    public let isExclusive: Bool
    public let selectors: [Selector]
}

/// A font at a size. Copies are as cheap as those of a reference.
///
///     let font = Font("Helvetica Neue", size: 14, in: .system)
///     font.ascent + font.descent + font.leading
public struct Font: Sendable, Equatable {
    /// Texts carry their fonts around with every piece of them, so all of a font's parts are in one place.
    @usableFromInline final class Parts: Sendable {
        @usableFromInline let face: TextFont, size: Float, matrix: AffineTransform2D, descriptor: FontDescriptor
        let cascade: FontCascade
        let instance = OnceCell<FontInstance?>()
        init(_ f: TextFont, _ s: Float, _ m: AffineTransform2D, _ d: FontDescriptor, _ c: FontCascade) { face = f; size = s; matrix = m; descriptor = d; cascade = c }
    }
    @usableFromInline let parts: Parts

    @inlinable public var face: TextFont { parts.face }
    /// In points.
    @inlinable public var size: Float { parts.size }
    /// Applied to each glyph.
    @inlinable public var matrix: AffineTransform2D { parts.matrix }
    @inlinable public var descriptor: FontDescriptor { parts.descriptor }
    /// The fonts for characters that this one doesn't have.
    var cascade: FontCascade { parts.cascade }
    public var features: [FontFeature] { descriptor.features }

    /// A font from a file's bytes. `FontDescriptor` finds installed ones.
    public init(data: [UInt8], index: Int = 0, size: Float = 12, variation: [FontAxisSetting] = []) throws(FontError) {
        self.init(try ShapingFace(data: data, index: index), size: size, variation: variation)
    }
    public init(_ face: ShapingFace, size: Float = 12, variation: [FontAxisSetting] = []) {
        var d = FontDescriptor()
        d.size = size; d.variation = variation
        self.init(TextFont(face, axes: Self.axes(face, variation, size)), size: size, descriptor: d)
    }
    public init(_ face: TextFont, size: Float, matrix: AffineTransform2D = .identity, descriptor: FontDescriptor = FontDescriptor(), fallbacks: [TextFont] = [],
                fallback: (@Sendable (FallbackRequest) -> TextFont?)? = nil) {
        var d = descriptor
        d.size = size
        if d.variation.isEmpty { d.variation = face.variation.filter { $0.tag != .opsz } }
        parts = Parts(face, size, matrix, d, FontCascade([face] + fallbacks, fallback: fallback))
    }

    /// Adds the axis for the size of the text, which follows the font's size unless it is set.
    static func axes(_ face: ShapingFace, _ variation: [FontAxisSetting], _ size: Float) -> [(Tag, Float)] {
        var all = variation.map { ($0.tag, $0.value) }
        if !all.contains(where: { $0.0 == .opsz }), face.font.axes.contains(where: { $0.tag == .opsz }) { all.append((.opsz, size)) }
        return all
    }

    /// The same font at another size.
    public func withSize(_ size: Float, matrix: AffineTransform2D? = nil) -> Font {
        var d = descriptor
        d.size = size
        var face = face
        // Fonts that adapt to the size are different fonts at each.
        if self.face.adaptsToSize { face = .shared(self.face.shaping.face, axes: Self.axes(self.face.shaping.face, variation, size), style: self.face.shaping.style, pointSize: size) }
        return Font(face, size: size, matrix: matrix ?? self.matrix, descriptor: d, fallbacks: Array(cascade.fonts.dropFirst()), fallback: cascade.fallback)
    }
    /// The same font elsewhere on its axes.
    public func withVariation(_ variation: [FontAxisSetting]) -> Font {
        var d = descriptor
        for v in variation { d.variation.removeAll { $0.tag == v.tag }; d.variation.append(v) }
        let f = TextFont.shared(face.shaping.face, axes: Self.axes(face.shaping.face, d.variation, size), style: face.shaping.style, pointSize: face.adaptsToSize ? size : 0)
        return Font(f, size: size, matrix: matrix, descriptor: d, fallbacks: Array(cascade.fonts.dropFirst()), fallback: cascade.fallback)
    }
    /// The same font with other settings for its features.
    public func withFeatures(_ features: [FontFeature]) -> Font {
        var d = descriptor
        d.features = features
        return Font(face, size: size, matrix: matrix, descriptor: d, fallbacks: Array(cascade.fonts.dropFirst()), fallback: cascade.fallback)
    }

    public static func == (a: Font, b: Font) -> Bool { a.parts === b.parts || a.face === b.face && a.size == b.size && a.matrix == b.matrix && a.features == b.features && a.cascade.fonts.count == b.cascade.fonts.count }

    // MARK: - Measurements

    @inline(__always) var scale: Float { size / face.metrics.unitsPerEm }
    public var unitsPerEm: Int { Int(face.metrics.unitsPerEm) }
    public var ascent: Float { face.metrics.ascender * scale }
    /// Below the baseline; positive.
    public var descent: Float { -face.metrics.descender * scale }
    public var leading: Float { face.metrics.lineGap * scale }
    public var capHeight: Float { face.metrics.capHeight * scale }
    public var xHeight: Float { face.metrics.xHeight * scale }
    /// The top of the underline, relative to the baseline.
    public var underlinePosition: Float { face.metrics.underlinePosition * scale }
    public var underlineThickness: Float { face.metrics.underlineThickness * scale }
    public var glyphCount: Int { face.shaping.face.glyphCount }
    /// In degrees, counterclockwise, so negative for fonts that lean to the right.
    public var slantAngle: Float {
        let made = face.shaping.style.slant != 0 ? -11.31 as Float : 0
        let post = file.offset(of: .post, atLeast: 8)
        return post == 0 ? made : Float(file.bytes.i32(post &+ 4)) / 65536 + made
    }
    /// A box that holds every glyph, in points with y up.
    public var boundingBox: Rect2D {
        let head = file.offset(of: .head, atLeast: 54), b = file.bytes
        func edge(_ i: Int) -> Float { head == 0 ? 0 : Float(b.i16(head &+ 36 &+ i &* 2)) * scale }
        return Rect2D(minX: edge(0), minY: edge(1), maxX: edge(2), maxY: edge(3))
    }
    public var file: FontFace { face.shaping.face.font }

    // MARK: - Names

    // Places on the axes of a variable font have names of their own.
    private var instance: FontInstance? { parts.instance.getOrInitialize { file.instance(at: variation) } }
    public var postScriptName: String { instance?.postScriptName ?? file.name(6) ?? "" }
    public var familyName: String { file.name(16) ?? name(.family) ?? "" }
    public var fullName: String { name(.full) ?? familyName }
    public var displayName: String { fullName }
    public func name(_ key: FontNameKey) -> String? {
        let own: String? = switch key { case .postScript: instance?.postScriptName; case .full: instance?.fullName; case .style, .subfamily: instance?.style; default: nil }
        return own ?? file.name(Int(key.rawValue)) ?? (key == .style ? file.name(2) : nil)
    }

    /// A name in the first of `languages` that the font has it in, or in English.
    public func localizedName(_ key: FontNameKey, languages: [LanguageTag]) -> (name: String, language: LanguageTag)? {
        let names = file.names.filter { $0.id == Int(key.rawValue) && $0.platform == 3 }
        for l in languages {
            for n in names {
                let tag = Self.language(windows: UInt16(truncatingIfNeeded: n.language))
                if !tag.isEmpty, tag.isOrRefines(l) || l.isOrRefines(tag), let s = file.text(of: n), !s.isEmpty { return (s, tag) }
            }
        }
        return name(key).map { ($0, LanguageTag("en")) }
    }
    /// The languages of Windows' numbers that fonts use for their names.
    private static func language(windows id: UInt16) -> LanguageTag {
        let regions: [(UInt16, String)] = [
            (0x0404, "zh-Hant"), (0x0C04, "zh-Hant-HK"), (0x0804, "zh-Hans"), (0x1004, "zh-Hans-SG"), (0x1404, "zh-Hant-MO"), (0x0816, "pt-PT"), (0x0416, "pt-BR"),
            (0x0C0C, "fr-CA"), (0x080A, "es-MX"), (0x0809, "en-GB"),
        ]
        for r in regions where r.0 == id { return LanguageTag(r.1) }
        let languages: [(UInt16, String)] = [
            (0x01, "ar"), (0x02, "bg"), (0x03, "ca"), (0x05, "cs"), (0x06, "da"), (0x07, "de"), (0x08, "el"), (0x09, "en"), (0x0A, "es"), (0x0B, "fi"), (0x0C, "fr"), (0x0D, "he"), (0x0E, "hu"),
            (0x0F, "is"), (0x10, "it"), (0x11, "ja"), (0x12, "ko"), (0x13, "nl"), (0x14, "nb"), (0x15, "pl"), (0x16, "pt"), (0x18, "ro"), (0x19, "ru"), (0x1A, "hr"), (0x1B, "sk"), (0x1D, "sv"),
            (0x1E, "th"), (0x1F, "tr"), (0x20, "ur"), (0x21, "id"), (0x22, "uk"), (0x24, "sl"), (0x25, "et"), (0x26, "lv"), (0x27, "lt"), (0x29, "fa"), (0x2A, "vi"), (0x2D, "eu"), (0x39, "hi"), (0x3E, "ms"),
        ]
        for l in languages where l.0 == id & 0x3FF { return LanguageTag(l.1) }
        return .none
    }

    // MARK: - Style

    public var traits: FontTraits {
        let d = FontDescription(file), b = file.bytes
        var t: FontTraits = []
        if d.isItalic || face.shaping.style.slant != 0 { t.insert(.italic) }
        if weight >= 600 { t.insert(.bold) }
        let w = width
        if w > 100 { t.insert(.expanded) } else if w < 100 { t.insert(.condensed) }
        if d.isMonospaced { t.insert(.monospaced) }
        if face.hasColor { t.insert(.colorGlyphs) }
        let os2 = file.offset(of: .os2, atLeast: 64)
        if os2 != 0, let design = FontTraits.Design(rawValue: UInt32(b.u8(os2 &+ 30))) { t.formUnion(FontTraits(design)) }
        return t
    }
    /// From 1 to 1000; 400 is regular.
    public var weight: Float {
        let d = FontDescription(file)
        for v in variation where v.tag == .wght { return d.weight(onAxis: v.value) }
        let w = d.weights.lowerBound
        return face.shaping.style.boldX > 0 ? max(w, 700) : w
    }
    /// In percent of the usual width.
    public var width: Float {
        let d = FontDescription(file)
        for v in variation where v.tag == .wdth { return d.width(onAxis: v.value) }
        return d.widths.lowerBound
    }

    public var axes: [FontAxis] {
        file.axes.map { FontAxis(tag: $0.tag, name: file.name($0.nameID) ?? $0.tag.string, minimum: $0.minimum, maximum: $0.maximum, defaultValue: $0.defaultValue, isHidden: $0.isHidden) }
    }
    /// Where the font is on its axes, where that isn't the default.
    public var variation: [FontAxisSetting] { descriptor.variation }

    /// OpenType features for any script or language, sorted by tag.
    public var availableFeatures: [FontFeatureChoice] {
        var found: [Tag: String?] = [:]
        let b = file.bytes
        for table in [Tag.gsub, .gpos] {
            let start = file.offset(of: table, atLeast: 10), list = start &+ b.u16(start &+ 6)
            if start == 0 { continue }
            for i in 0..<min(b.u16(list), 4096) {
                let at = list &+ 2 &+ i &* 6, tag = b.tag(at), feature = list &+ b.u16(at &+ 4), more = b.u16(feature)
                if case .some(.some) = found[tag] { continue }
                var name: String?
                // Stylistic sets and character variants can have names.
                let kind = tag.rawValue >> 16
                if more != 0, kind == 0x7373 || kind == 0x6376 { name = file.name(b.u16(feature &+ more &+ 2)) }
                found[tag] = .some(name)
            }
        }
        return found.map { FontFeatureChoice(tag: $0.key, name: $0.value) }.sorted { $0.tag < $1.tag }
    }
    public var appleFeatures: [AppleFeature] {
        guard let r = file.range(of: .feat) else { return [] }
        let b = FontBytes(file.data.span.bytes, end: r.upperBound), at = r.lowerBound
        var out: [AppleFeature] = []
        for i in 0..<min(b.u16(at &+ 4), 1024) {
            let f = at &+ 12 &+ i &* 12, flags = b.u16(f &+ 8), isExclusive = flags & 0x8000 != 0
            var selectors: [AppleFeature.Selector] = []
            let first = isExclusive && flags & 0x4000 != 0 ? flags & 0xFF : 0
            for k in 0..<min(b.u16(f &+ 2), 1024) {
                let s = at &+ b.u32(f &+ 4) &+ k &* 4
                selectors.append(.init(identifier: b.u16(s), name: file.name(b.u16(s &+ 2)) ?? "", isDefault: isExclusive && k == first))
            }
            out.append(AppleFeature(identifier: b.u16(f), name: file.name(b.u16(f &+ 10)) ?? "", isExclusive: isExclusive, selectors: selectors))
        }
        return out
    }

    // MARK: - Characters and tables

    public var characters: CharacterCoverage { CharacterCoverage(face.shaping.face) }
    public var languages: [LanguageTag] { LanguageCharacters.languages(writtenWith: characters) }
    public var tableTags: [Tag] { file.tables.map { $0.tag } }
    public func table(_ tag: Tag) -> [UInt8]? { file.range(of: tag).map { file.part($0) } }

    /// This font, or the one that will be used in its place for a text that it can't show.
    public func font(for text: String, language: LanguageTag = .none) -> Font {
        let scalars = text.unicodeScalars.map { $0.value }
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            i &+= 1
            if face.covers(c) { continue }
            for f in cascade.fonts.dropFirst() where f.covers(c) { return Font(f, size: size, matrix: matrix, descriptor: descriptor) }
            let request = FallbackRequest(scalars: [c], script: scriptOf(c), language: language, prefersColor: ShapingProperties(c).hasEmojiPresentation)
            if let f = cascade.fallback?(request) { return Font(f, size: size, matrix: matrix, descriptor: FontDescriptor(), fallback: cascade.fallback) }
        }
        return self
    }
    /// The font for the beginning of a text, and how many of its scalars that font can show. This is the font itself as long as it has the first character, and
    /// otherwise the one that takes its place, from `source` if there is one. `nil` if no font has the character.
    public func font(forStartOf text: [Unicode.Scalar], language: LanguageTag = .none, in source: FontSource? = nil) -> (font: Font, count: Int)? {
        if text.isEmpty { return (self, 0) }
        let scalars = text.map { $0.value }, starts = TextSegmentation.boundaries(in: scalars.span, .grapheme)
        func end(of i: Int) -> Int { var k = i &+ 1; while k < scalars.count, !starts[k].contains(.grapheme) { k &+= 1 }; return k }
        var fonts = cascade, language = language
        if language.isEmpty { language = descriptor.language }
        if let source {
            var query = descriptor.query
            query.isSerif = face.hasSerifs
            fonts.fallback = nil
            if let f = source.fallback { fonts.fallback = { [query] in f($0, query) } }
        }
        let first = 0..<end(of: 0), script = ScriptItemizer.runs(in: scalars.span).first?.script ?? .common
        // What can't be seen can be in any font.
        let chosen = fonts.font(for: scalars.span, first, script: script, language: language) ?? face
        var count = 0
        while count < scalars.count {
            let next = end(of: count)
            guard chosen.covers(scalars.span, count..<next) else { break }
            count = next
        }
        // A font with only the letter is better than none, if its marks are nowhere.
        if count == 0 { while count < first.upperBound, chosen.covers(scalars[count]) { count &+= 1 } }
        if count == 0 { return nil }
        return (chosen === face ? self : Font(chosen, size: size, matrix: matrix, descriptor: FontDescriptor(), fallback: cascade.fallback), count)
    }
    private func scriptOf(_ c: UInt32) -> Script { ScriptItemizer.runs(in: [c].span).first?.script ?? .common }

    // MARK: - Glyphs

    /// The glyph for a character by itself, without the font's rules for its neighbours. 0 if there is none.
    public func glyph(for scalar: Unicode.Scalar) -> GlyphID { GlyphID(rawValue: face.glyph(for: scalar.value)) }
    public func glyphs(for text: String) -> [GlyphID] { text.unicodeScalars.map { glyph(for: $0) } }
    public func name(of glyph: GlyphID) -> String { GlyphNames(file)[glyph.rawValue] }
    public func glyph(named name: String) -> GlyphID? {
        let names = GlyphNames(file)
        return (0..<UInt32(glyphCount)).first { names[$0] == name }.map { GlyphID(rawValue: $0) }
    }

    /// How far each glyph moves the pen. Text needs shaping, which changes these: use `Line` for it.
    public func advances(of glyphs: [GlyphID], vertical: Bool = false) -> [Float] {
        if !vertical { let k = scale * matrix.xx; return glyphs.map { Float(face.shaping.horizontalAdvance(of: $0.rawValue)) * k } }
        let square = verticalExtent
        return glyphs.map {
            guard let square else { return -Float(face.shaping.verticalAdvance(of: $0.rawValue)) * scale }
            return isBlank($0) ? Float(face.shaping.horizontalAdvance(of: $0.rawValue)) * scale : square.top - square.bottom
        }
    }
    /// How much of a vertical line each glyph takes in a font that says nothing about vertical lines. `nil` if it does.
    private var verticalExtent: (top: Float, bottom: Float)? {
        if file.hasTable(.vmtx) { return nil }
        let at = file.offset(of: .os2, atLeast: 72), top = Float(file.bytes.i16(at &+ 68)) * scale, bottom = Float(file.bytes.i16(at &+ 70)) * scale
        return at != 0 && top > bottom ? (top, bottom) : (ascent, -descent)
    }
    private func isBlank(_ glyph: GlyphID) -> Bool { face.shaping.extents(of: glyph.rawValue).map { $0.width == 0 && $0.height == 0 } ?? true }
    /// Boxes around the ink, with y up.
    public func bounds(of glyphs: [GlyphID]) -> [Rect2D] {
        let low = face.shaping.face.pictureLowering * size
        return glyphs.map {
            guard let e = face.shaping.extents(of: $0.rawValue), e.width != 0 || e.height != 0 else { return .zero }
            let box = Rect2D(minX: Float(e.xBearing) * scale, minY: Float(e.yBearing &+ e.height) * scale - low, maxX: Float(e.xBearing &+ e.width) * scale, maxY: Float(e.yBearing) * scale - low)
            return matrix == .identity ? box : Path(box).bounds(matrix)
        }
    }
    /// From a glyph's origin in horizontal text to that in vertical text.
    public func verticalTranslations(of glyphs: [GlyphID]) -> [Point2D] {
        let square = verticalExtent
        return glyphs.map {
            if let square { return isBlank($0) ? .zero : Point2D(x: Float(face.shaping.horizontalAdvance(of: $0.rawValue)) * -0.5 * scale, y: -square.top) }
            let o = face.shaping.verticalOrigin(of: $0.rawValue)
            return Point2D(x: Float(-o.x) * scale, y: Float(-o.y) * scale)
        }
    }
    /// Where a caret can stand inside a ligature.
    public func ligatureCarets(of glyph: GlyphID) -> [Float] { face.shaping.ligatureCarets(of: glyph.rawValue).map { Float($0) * scale } }

    /// The forms of glyphs for vertical lines. Those without one stay as they are.
    public func verticalForms(of glyphs: [GlyphID]) -> [GlyphID] { face.shaping.face.verticalForms(of: glyphs) }
    /// The glyphs that a setting of a feature can begin to change something at, such as the letters that have a small capital.
    public func glyphs(changedBy feature: FontFeature) -> GlyphSet { face.shaping.face.glyphs(changedBy: feature) }

    // MARK: - Colour

    /// How a glyph is coloured, or `nil` if it is drawn in the colour of the text.
    public func color(of glyph: GlyphID) -> GlyphColors.Kind? { face.hasColor ? GlyphColors(file)?.kind(of: glyph.rawValue) : nil }
    /// All glyphs that have colours of their own.
    public var colorGlyphs: GlyphSet {
        guard face.hasColor, let colors = GlyphColors(file) else { return GlyphSet(glyphCount: glyphCount) }
        return GlyphSet(glyphCount: glyphCount) { colors.kind(of: $0.rawValue) != nil }
    }
    /// Pixels per em of the picture that shows a glyph on a screen with so many pixels per point. `nil` for glyphs that aren't pictures.
    public func pictureSize(of glyph: GlyphID, pixelsPerPoint: Float = 1) -> Int? {
        face.hasColor ? GlyphColors(file)?.pictureSize(of: glyph.rawValue, ppem: size * pixelsPerPoint) : nil
    }

    /// The outline of a glyph in points, with y up. `nil` for glyphs that are pictures or empty.
    public func path(of glyph: GlyphID) -> Path? {
        var outliner = GlyphOutliner(file, coordinates: face.shaping.coordinates), path = Path(), out = Path()
        outliner.draw(glyph.rawValue, into: &path)
        let style = face.shaping.style
        if style.boldX != 0 || style.boldY != 0 { path.embolden(x: style.boldX * face.metrics.unitsPerEm, y: style.boldY * face.metrics.unitsPerEm) }
        path.draw(into: &out, matrix.concatenated(AffineTransform2D(xx: scale, yx: 0, xy: style.slant * scale, yy: scale, dx: 0, dy: 0)))
        return out.isEmpty ? nil : out
    }
}
