// FontText/FontDescriptor.swift
// Descriptions of fonts to look for, and the fonts that fit them.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

/// Where fonts come from. `FontSystem` has one for the fonts that are installed.
public struct FontSource: Sendable {
    public var library: @Sendable () -> FontLibrary
    public var load: @Sendable (FontMatch) -> TextFont?
    public var coverage: @Sendable (Int) -> CharacterCoverage
    /// A font for characters that the chosen ones don't have.
    public var fallback: (@Sendable (FallbackRequest, FontQuery) -> TextFont?)?
    public init(library: @escaping @Sendable () -> FontLibrary, load: @escaping @Sendable (FontMatch) -> TextFont?,
                coverage: @escaping @Sendable (Int) -> CharacterCoverage, fallback: (@Sendable (FallbackRequest, FontQuery) -> TextFont?)? = nil) {
        self.library = library; self.load = load; self.coverage = coverage; self.fallback = fallback
    }

    /// Fonts that are in memory, in order of preference.
    public init(_ fonts: [TextFont]) {
        var library = FontLibrary()
        for f in fonts { library.add(FontDescription(f.shaping.face.font)) }
        let all = library
        self.init(library: { all }, load: { m in
            let f = fonts[m.index]
            if m.axes.isEmpty, m.style == SyntheticStyle() { return f }
            return TextFont(f.shaping.face, axes: m.axes.map { ($0.tag, $0.value) }, style: m.style)
        }, coverage: { CharacterCoverage(fonts[$0].shaping.face) })
    }
}

/// What is wanted of a font, or known about one. Leave out what doesn't matter.
///
///     var d = FontDescriptor(family: "Avenir Next")
///     d.weight = 600
///     let font = Font(d, size: 17, in: .system)
public struct FontDescriptor: Equatable, Sendable {
    /// PostScript name or full name. If there is such a font, nothing else is asked.
    public var name: String?
    public var family: String?
    /// The name of the style in its family, such as "Light Italic".
    public var style: String?
    public var traits: FontTraits = []
    /// From 1 to 1000; 400 is regular.
    public var weight: Float?
    /// In percent of the usual width.
    public var width: Float?
    public var size: Float?
    public var matrix: AffineTransform2D?
    public var variation: [FontAxisSetting] = []
    public var features: [FontFeature] = []
    /// Capitals that text in the font gets unless its attributes say otherwise.
    public var capitals = Capitals.normal
    /// Fonts to try for characters that the font doesn't have, before any others.
    public var cascade: [FontDescriptor] = []
    /// Languages that the font has to have all characters for.
    public var languages: [LanguageTag] = []
    public var characters: CharacterCoverage?
    /// Which font of a source this describes, for descriptors that were found.
    public package(set) var index: Int?

    public init() {}
    public init(name: String, size: Float? = nil) { self.name = name; self.size = size }
    public init(family: String, style: String? = nil, size: Float? = nil) { self.family = family; self.style = style; self.size = size }
    init(_ f: FontDescription, _ index: Int) {
        name = f.postScriptName.isEmpty ? f.fullName : f.postScriptName
        family = f.family
        weight = f.weights.contains(400) ? 400 : f.weights.lowerBound
        width = f.widths.contains(100) ? 100 : f.widths.lowerBound
        if f.isItalic { traits.insert(.italic) }
        if weight! >= 600 { traits.insert(.bold) }
        if width! < 100 { traits.insert(.condensed) }
        if width! > 100 { traits.insert(.expanded) }
        if f.isMonospaced { traits.insert(.monospaced) }
        if f.hasColor { traits.insert(.colorGlyphs) }
        self.index = index
    }

    // Copies with changes, which can be chained.
    public func with(_ change: (inout FontDescriptor) -> Void) -> FontDescriptor { var d = self; change(&d); return d }
    public func withFamily(_ family: String) -> FontDescriptor { with { $0.family = family; $0.name = nil; $0.index = nil } }
    /// `mask` says which traits to change; the others stay as they are.
    public func withTraits(_ traits: FontTraits, mask: FontTraits) -> FontDescriptor {
        with {
            $0.traits = $0.traits.subtracting(mask).union(traits.intersection(mask))
            $0.name = nil; $0.style = nil; $0.index = nil
            if mask.contains(.bold) { $0.weight = traits.contains(.bold) ? 700 : 400 }
            if mask.contains(.condensed) || mask.contains(.expanded) { $0.width = traits.contains(.condensed) ? 75 : traits.contains(.expanded) ? 125 : 100 }
        }
    }
    public func withVariation(_ tag: Tag, _ value: Float) -> FontDescriptor {
        with { $0.variation.removeAll { $0.tag == tag }; $0.variation.append(FontAxisSetting(tag: tag, value: value)) }
    }
    public func withFeature(_ feature: FontFeature) -> FontDescriptor { with { $0.features.removeAll { $0.tag == feature.tag }; $0.features.append(feature) } }

    /// The same for one font of a source, whatever its name.
    package func at(_ index: Int) -> FontDescriptor { with { $0.index = index } }

    public var query: FontQuery {
        FontQuery(weight: weight ?? (traits.contains(.bold) ? 700 : 400), width: width ?? (traits.contains(.condensed) ? 75 : traits.contains(.expanded) ? 125 : 100), isItalic: traits.contains(.italic))
    }

    /// Whether an installed font has everything that is asked for. `mandatory` wants the exact style as well.
    private func accepts(_ f: FontDescription, _ i: Int, _ source: FontSource) -> Bool {
        if !f.isDrawable { return false }
        if let name, !Self.same(f.postScriptName, name), !Self.same(f.fullName, name) { return false }
        if let family, !Self.same(f.family, family), !f.otherFamilies.contains(where: { Self.same($0, family) }) { return false }
        if let style, !Self.same(f.fullName, f.family + " " + style), !(Self.same(style, "Regular") && Self.same(f.fullName, f.family)) { return false }
        if let weight, !f.weights.contains(weight) { return false }
        if let width, !f.widths.contains(width) { return false }
        if traits.contains(.bold), f.weights.upperBound < 600 { return false }
        if traits.contains(.italic), !f.isItalic { return false }
        if traits.contains(.monospaced), !f.isMonospaced { return false }
        if traits.contains(.colorGlyphs), !f.hasColor { return false }
        if characters != nil || !languages.isEmpty {
            let has = source.coverage(i)
            if let characters, !characters.isSubset(of: has) { return false }
            for l in languages { if let c = LanguageCharacters(l), !c.characters.isSubset(of: has) { return false } }
        }
        return true
    }
    private static func same(_ a: String, _ b: String) -> Bool { FamilyName(a) == FamilyName(b) }

    /// Descriptors of all fonts that have everything asked for.
    public func matches(in source: FontSource) -> [FontDescriptor] {
        let library = source.library()
        var out: [FontDescriptor] = []
        for i in library.fonts.indices where accepts(library.fonts[i], i, source) {
            var d = FontDescriptor(library.fonts[i], i)
            d.size = size; d.matrix = matrix; d.variation = variation; d.features = features; d.capitals = capitals; d.cascade = cascade
            out.append(d)
        }
        return out
    }

    /// The font that comes closest, and what to do to it.
    func match(in source: FontSource) -> FontMatch? {
        let library = source.library()
        if let index, index < library.fonts.count, library.fonts[index].isDrawable { return finish(library.match(among: [index], query)) }
        if let name {
            for (i, f) in library.fonts.enumerated() where f.isDrawable && (Self.same(f.postScriptName, name) || Self.same(f.fullName, name)) {
                // The name says it all; asking for a bold version would make one up.
                var m = library.match(among: [i], FontQuery(weight: weight ?? 400, width: width ?? 100, isItalic: f.isItalic || traits.contains(.italic)))
                m?.axes.removeAll { weight == nil && $0.tag == .wght || width == nil && $0.tag == .wdth }
                return finish(m)
            }
            if let m = library.resolve(family: name, query) { return finish(m) }
        }
        if let family {
            if style != nil, let exact = matches(in: source).first?.index { return finish(library.match(among: [exact], query)) }
            if let m = library.resolve(family: family, query) { return finish(m) }
        }
        if name != nil || family != nil { return nil }
        let all = matches(in: source).compactMap { $0.index }
        return finish(library.match(among: all, query))
    }
    private func finish(_ m: FontMatch?) -> FontMatch? {
        guard var m else { return nil }
        for v in variation { m.axes.removeAll { $0.tag == v.tag }; m.axes.append(v) }
        return m
    }
}

extension Font {
    /// The font that comes closest to a description, or `nil` if there is none of that name.
    public init?(_ descriptor: FontDescriptor, size: Float? = nil, matrix: AffineTransform2D? = nil, in source: FontSource) {
        guard let match = descriptor.match(in: source) ?? descriptor.cascade.lazy.compactMap({ $0.match(in: source) }).first, var face = source.load(match) else { return nil }
        let size = size ?? descriptor.size ?? 12, query = descriptor.query
        var d = descriptor
        d.index = match.index
        d.variation = match.axes
        d.name = source.library().fonts[match.index].postScriptName
        if face.adaptsToSize { face = TextFont(face.shaping.face, axes: Font.axes(face.shaping.face, match.axes, size), style: match.style, pointSize: size) }
        let others = descriptor.cascade.compactMap { $0.match(in: source).flatMap(source.load) }
        var fallback: (@Sendable (FallbackRequest) -> TextFont?)?
        if let f = source.fallback { fallback = { f($0, query) } }
        self.init(face, size: size, matrix: matrix ?? descriptor.matrix ?? .identity, descriptor: d, fallbacks: others, fallback: fallback)
    }
    /// A font by its PostScript, full or family name.
    public init?(_ name: String, size: Float, in source: FontSource) { self.init(FontDescriptor(name: name), size: size, in: source) }

    /// A member of the same family with other traits.
    public func withTraits(_ traits: FontTraits, mask: FontTraits, size: Float? = nil, in source: FontSource) -> Font? {
        let mine = self.traits, change = mine.symmetricDifference(traits).intersection(mask)
        if change.isEmpty { return size == nil ? self : withSize(size!) }
        // What isn't to change stays as it is.
        var d = FontDescriptor(family: familyName)
        d.features = features; d.cascade = descriptor.cascade
        d.weight = weight; d.width = width; d.traits = mine.intersection([.italic, .bold, .condensed, .expanded])
        return Font(d.withTraits(traits, mask: change), size: size ?? self.size, matrix: matrix, in: source)
    }
}

/// A set of fonts, given by descriptions of what is in it.
public struct FontCollection: Sendable {
    /// `nil` stands for all fonts.
    public var queries: [FontDescriptor]?
    public var exclusions: [FontDescriptor] = []
    /// Whether to list only one of several fonts with the same name.
    public var removesDuplicates = false
    public let source: FontSource
    public init(_ queries: [FontDescriptor]? = nil, in source: FontSource) { self.queries = queries; self.source = source }

    public func descriptors(family: String? = nil) -> [FontDescriptor] {
        var out: [FontDescriptor] = [], seen: Set<Int> = [], names: Set<FamilyName> = []
        for e in exclusions { for d in e.matches(in: source) { seen.insert(d.index!) } }
        for q in queries ?? [FontDescriptor()] {
            var q = q
            if let family { if let old = q.family, FamilyName(old) != FamilyName(family) { continue }; q.family = family }
            for d in q.matches(in: source) where seen.insert(d.index!).inserted {
                if removesDuplicates, let n = d.name, !names.insert(FamilyName(n)).inserted { continue }
                out.append(d)
            }
        }
        return out
    }
    /// The names of all families, sorted, without the system's hidden ones.
    public var families: [String] {
        var seen: Set<FamilyName> = [], out: [String] = []
        for d in descriptors() { if let f = d.family, !FamilyName(f).isHidden, seen.insert(FamilyName(f)).inserted { out.append(f) } }
        // Compared by bytes, since the language's own order needs more tables than we want to have here.
        return out.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
    }
}
