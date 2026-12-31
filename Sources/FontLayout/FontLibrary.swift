// FontLayout/FontLibrary.swift
// Picks fonts by family and style, and finds one that has a given character.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// A family name, compared without regard to ASCII case.
public struct FamilyName: Hashable, Sendable {
    private let folded: [UInt8]
    public init(_ name: String) { folded = name.utf8.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 } }
    /// Names with a leading dot are the system's own business.
    public var isHidden: Bool { folded.first == 0x2E }
}

/// What to know about a font to decide whether to use it.
public struct FontDescription: Sendable {
    public var family = ""
    /// The family's name in other languages, and the names of the larger family it is part of.
    public var otherFamilies: [String] = []
    public var fullName = ""
    public var postScriptName = ""
    /// 400 is regular and 700 bold. A variable font has all from the lowest to the highest.
    public var weights: ClosedRange<Float> = 400...400
    /// In percent of the normal width.
    public var widths: ClosedRange<Float> = 100...100
    /// How heavy and wide a variable font is as long as nothing is said about its axes. The same as `weights` and `widths` for others.
    public private(set) var ownWeight: Float = 400, ownWidth: Float = 100
    /// Degrees of slant that an axis can produce.
    public var slants: ClosedRange<Float> = 0...0
    public var isItalic = false
    public var isMonospaced = false
    public var hasColor = false
    /// Whether we know how to draw its glyphs.
    public var isDrawable = true
    /// Whether the axes count as Apple's did before OpenType had any, with 1 for regular and for the normal width.
    package private(set) var hasUnitAxes = false
    private var scale = WeightScale()
    /// Of a variable font, the places on its axes that have names. Fonts that are the system's own business keep theirs to themselves.
    public private(set) var instances: [FontInstance] = []
    private(set) var names: [FamilyName] = []
    /// Hidden from lists, or gone.
    var isHidden: Bool { names.first?.isHidden ?? true }

    fileprivate init() {}

    public init(_ face: FontFace) {
        family = face.name(16) ?? face.name(1) ?? ""
        fullName = face.name(4) ?? family
        postScriptName = face.name(6) ?? ""
        var known = [family]
        for n in face.names where n.id == 1 || n.id == 16 || n.id == 21 {
            if let s = face.text(of: n), !s.isEmpty, !known.contains(s) { known.append(s) }
        }
        otherFamilies = Array(known.dropFirst())
        let b = face.bytes, os2 = face.offset(of: .os2, atLeast: 64), head = face.offset(of: .head, atLeast: 54), post = face.offset(of: .post, atLeast: 16)
        if os2 != 0 {
            let w = Float(b.u16(os2 &+ 4)), number = w <= 0 || w > 1000 ? 400 : w < 10 ? w * 100 : w
            let weight = face.isVariable ? number : Self.weights[postScriptName] ?? Self.weight(ofStyle: face.name(17) ?? face.name(2) ?? "", number) ?? number
            weights = weight...weight
            let steps: InlineArray<9, Float> = [50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200]
            let class_ = b.u16(os2 &+ 6)
            if 1...9 ~= class_ { widths = steps[class_ &- 1]...steps[class_ &- 1] }
            isItalic = b.u16(os2 &+ 62) & 0x201 != 0
        } else if head != 0 {
            if b.u16(head &+ 44) & 1 != 0 { weights = 700...700 }
            isItalic = b.u16(head &+ 44) & 2 != 0
        }
        isMonospaced = post != 0 && b.u32(post &+ 12) != 0
        hasUnitAxes = face.axes.contains { ($0.tag == .wght || $0.tag == .wdth) && $0.defaultValue == 1 && $0.maximum < 10 }
        names = known.map { FamilyName($0) }
        var named = face.instances
        if !hasUnitAxes, let a = face.axes.first(where: { $0.tag == .wght }), a.minimum <= a.maximum { scale = WeightScale(named, a.minimum...a.maximum) }
        let varies = (weight: face.axes.contains { $0.tag == .wght }, width: face.axes.contains { $0.tag == .wdth })
        for i in named.indices {
            named[i].weight = varies.weight ? weight(onAxis: named[i].weight) : weights.lowerBound
            named[i].width = varies.width ? width(onAxis: named[i].width) : widths.lowerBound
        }
        if !isHidden, postScriptName.utf8.first != 0x2E { instances = named }
        ownWeight = weights.lowerBound; ownWidth = widths.lowerBound
        for a in face.axes where a.minimum <= a.maximum {
            switch a.tag {
            case .wght: weights = weight(onAxis: a.minimum)...weight(onAxis: a.maximum); ownWeight = weight(onAxis: a.defaultValue)
            case .wdth: widths = width(onAxis: a.minimum)...width(onAxis: a.maximum); ownWidth = width(onAxis: a.defaultValue)
            case .slnt: slants = a.minimum...a.maximum
            default: break
            }
        }
        hasColor = face.hasTable(.colr) || face.hasTable(.sbix) || face.hasTable(.cbdt) || face.hasTable(.svg)
        isDrawable = hasColor || face.hasTable(.glyf) || face.hasTable(.cff) || face.hasTable(.cff2) || face.hasTable(.hvgl)
    }

    /// Families without a regular of that name, in which another one is the regular.
    private static let weights: [String: Float] = ["STHeitiSC-Light": 400, "STHeitiTC-Light": 400, "STHeitiSC-Medium": 700, "STHeitiTC-Medium": 700, "HiraMaruProN-W4": 400,
                                                    ".HiraKakuInterface-W3": 350, ".HiraKakuInterface-W4": 400, ".HiraKakuInterface-W5": 500,
                                                    ".AppleSDGothicNeoI-ExtraBold": 750, ".AppleSDGothicNeoI-Heavy": 800]
    /// What the name of a style says about its weight. Many old fonts have the same number for their bold as for their regular, and to some a heavy is more than a
    /// black. `nil` where the number is the better guide.
    private static func weight(ofStyle name: String, _ number: Float) -> Float? {
        let s = String(decoding: name.utf8.filter { $0 != 0x20 && $0 != 0x2D }.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }, as: UTF8.self)
        // Hiragino's weights, whose regular is W3.
        if s.utf8.count == 2, s.utf8.first == 0x77, let n = s.utf8.last, 0x32...0x38 ~= n { return Float(n &- 0x32) * 100 + 300 }
        let words: [(String, Float, ClosedRange<Float>)] = [
            ("ultralight", 100, 201...1000), ("extrabold", 800, 1...1000), ("ultrabold", 800, 1...1000), ("semibold", 600, 1...1000), ("demibold", 600, 1...1000), ("bold", 700, 1...1000),
            ("heavy", 850, 1...1000), ("black", 900, 750...1000), ("medium", 500, 1...1000), ("regular", 400, 300...599), ("light", 300, 301...1000),
        ]
        for (word, weight, doubtful) in words where s.hasSuffix(word) || s.hasSuffix(word + "italic") || s.hasSuffix(word + "oblique") || s.hasSuffix(word + "inclined") {
            // "Semi Light" and the like are lights of another kind.
            return doubtful.contains(number) && (word != "light" || s.hasPrefix("light")) ? weight : nil
        }
        return nil
    }
    // Skia, the one that everybody has, goes from 0.48 for its light to 3.2 for its black.
    package func weight(onAxis v: Float) -> Float { hasUnitAxes ? 400 + (v - 1) * 227 : scale.weight(v) }
    package func width(onAxis v: Float) -> Float { hasUnitAxes ? v * 100 : v }
    func axisValue(weight: Float) -> Float { hasUnitAxes ? 1 + (weight - 400) / 227 : scale.axis(weight) }
    func axisValue(width: Float) -> Float { hasUnitAxes ? width / 100 : width }
}

extension FontDescription {
    /// Adds everything to `out` in a compact form that `init(_:at:)` reads, to remember fonts without opening them again.
    package func write(_ out: inout [UInt8]) {
        func put(_ text: String) { let n = min(text.utf8.count, 0xFFFF); out.append(UInt8(n &>> 8)); out.append(UInt8(n & 0xFF)); out.append(contentsOf: text.utf8.prefix(n)) }
        put(family); put(fullName); put(postScriptName)
        out.append(UInt8(min(otherFamilies.count, 255)))
        for f in otherFamilies.prefix(255) { put(f) }
        func put(_ v: UInt32) { for s in [24, 16, 8, 0] as [UInt32] { out.append(UInt8(truncatingIfNeeded: v &>> s)) } }
        func put(_ v: Float) { put(v.bitPattern) }
        for r in [weights, widths, slants] { put(r.lowerBound); put(r.upperBound) }
        put(ownWeight); put(ownWidth)
        out.append((isItalic ? 1 : 0) | (isMonospaced ? 2 : 0) | (hasColor ? 4 : 0) | (isDrawable ? 8 : 0) | (hasUnitAxes ? 16 : 0))
        out.append(UInt8(scale.stops.count))
        for s in scale.stops { put(s.x); put(s.y) }
        let few = instances.prefix(0xFFFF)
        out.append(UInt8(few.count &>> 8)); out.append(UInt8(few.count & 0xFF))
        for i in few {
            put(i.style); put(i.postScriptName); put(i.fullName); put(i.weight); put(i.width)
            out.append(UInt8(min(i.axes.count, 255)))
            for a in i.axes.prefix(255) { put(a.tag.rawValue); put(a.value) }
        }
    }
    /// `nil` if the bytes end too early or make no sense.
    package init?(_ b: FontBytes, at p: inout Int) {
        var isWhole = true
        func text() -> String {
            let n = b.u16(p)
            guard p &+ 2 &+ n <= b.count else { isWhole = false; return "" }
            var bytes: [UInt8] = []
            for i in 0..<n { bytes.append(UInt8(b.u8(p &+ 2 &+ i))) }
            p &+= 2 &+ n
            return String(decoding: bytes, as: UTF8.self)
        }
        family = text(); fullName = text(); postScriptName = text()
        let others = b.u8(p)
        p &+= 1
        for _ in 0..<others where isWhole { otherFamilies.append(text()) }
        func word() -> UInt32 { p &+= 4; return UInt32(b.u32(p &- 4)) }
        func number() -> Float { Float(bitPattern: word()) }
        func range() -> ClosedRange<Float> {
            let lo = number(), hi = number()
            guard lo <= hi else { isWhole = false; return 0...0 }
            return lo...hi
        }
        weights = range(); widths = range(); slants = range()
        ownWeight = number(); ownWidth = number()
        let flags = b.u8(p)
        p &+= 1
        isItalic = flags & 1 != 0; isMonospaced = flags & 2 != 0; hasColor = flags & 4 != 0; isDrawable = flags & 8 != 0; hasUnitAxes = flags & 16 != 0
        p &+= 1
        scale = WeightScale((0..<b.u8(p &- 1)).map { _ in let x = number(); return SIMD2(x, number()) })
        p &+= 2
        for _ in 0..<b.u16(p &- 2) where isWhole && p < b.count {
            var i = FontInstance(style: text(), postScriptName: text(), fullName: text(), axes: [])
            i.weight = number(); i.width = number()
            p &+= 1
            for _ in 0..<b.u8(p &- 1) { let tag = Tag(word()); i.axes.append(FontAxisSetting(tag: tag, value: number())) }
            instances.append(i)
        }
        guard isWhole, p <= b.count else { return nil }
        names = ([family] + otherFamilies).map { FamilyName($0) }
    }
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

/// How the wanted font should look.
public struct FontQuery: Equatable, Sendable {
    public var weight: Float
    public var width: Float
    public var isItalic: Bool
    /// Whether letters should have serifs, or whatever comes closest to them in other scripts. It only matters for fonts that help out.
    public var isSerif: Bool
    /// Whether the text is in the font of the system's interface. Fonts that help out then don't make lines higher, and some of them are made for small sizes and
    /// others for large ones.
    public var isInterface = false
    public init(weight: Float = 400, width: Float = 100, isItalic: Bool = false, isSerif: Bool = false) {
        self.weight = weight; self.width = width; self.isItalic = isItalic; self.isSerif = isSerif
    }
}

/// A font out of a library, and what to do to it so that it looks as wanted.
public struct FontMatch: Equatable, Sendable {
    public var index: Int
    public var axes: [FontAxisSetting]
    public var style: SyntheticStyle
}

public struct FontAxisSetting: Equatable, Sendable {
    public var tag: Tag
    public var value: Float
    public init(tag: Tag, value: Float) { self.tag = tag; self.value = value }
}

/// Descriptions of fonts, searchable by family. Where the fonts come from is up to you.
public struct FontLibrary: Sendable {
    public private(set) var fonts: [FontDescription] = []
    private var families: [FamilyName: [Int]] = [:]
    private struct Single { var font: Int, instance: Int? }
    /// The first font that can be drawn of each PostScript and full name.
    private var singles: [FamilyName: Single] = [:]
    /// What to use for families that aren't there, before trying families that are known to be similar.
    private(set) var substitutes: [FamilyName: [String]] = [:]

    public init() {}

    @discardableResult
    public mutating func add(_ font: FontDescription) -> Int {
        let index = fonts.count
        fonts.append(font)
        for name in font.names { families[name, default: []].append(index) }
        note(index)
        return index
    }
    private mutating func note(_ index: Int) {
        let font = fonts[index]
        guard font.isDrawable else { return }
        func note(_ name: String, _ instance: Int?) {
            if name.isEmpty { return }
            let name = FamilyName(name)
            if singles[name] == nil { singles[name] = Single(font: index, instance: instance) }
        }
        note(font.postScriptName, nil)
        // Whoever says no more than the family means its regular, which needn't be what the font is by itself.
        if font.instances.isEmpty || FamilyName(font.fullName) != FamilyName(font.family) { note(font.fullName, nil) }
        for (i, f) in font.instances.enumerated() { note(f.postScriptName, i); note(f.fullName, i) }
    }

    /// The font whose PostScript or full name this is, and which of its instances if it is the name of one.
    package func named(_ name: String) -> (index: Int, instance: FontInstance?)? {
        guard let s = singles[FamilyName(name)] else { return nil }
        return (s.font, s.instance.map { fonts[s.font].instances[$0] })
    }
    /// The PostScript name of a font as `match` found it.
    public func postScriptName(of m: FontMatch) -> String {
        let f = fonts[m.index]
        func value(_ tag: Tag, _ usual: Float) -> Float { m.axes.first { $0.tag == tag }?.value ?? usual }
        if f.instances.isEmpty || m.axes.isEmpty { return f.postScriptName }
        let weight = f.weight(onAxis: value(.wght, 400)), width = f.width(onAxis: value(.wdth, 100))
        return f.instances.first { abs($0.weight - weight) < 0.01 && abs($0.width - width) < 0.01 }?.postScriptName ?? f.postScriptName
    }

    /// Takes a font away. The numbers of the others stay what they are.
    public mutating func remove(_ index: Int) {
        for name in fonts[index].names { families[name]?.removeAll { $0 == index }; if families[name]?.isEmpty == true { families[name] = nil } }
        let hadNames = singles.values.contains { $0.font == index }
        fonts[index] = FontDescription()
        fonts[index].isDrawable = false
        // Another font may have had the same name all along.
        if hadNames {
            singles = [:]
            for i in fonts.indices { note(i) }
        }
    }

    /// Sets which families to use in place of one that isn't there, best first.
    public mutating func substitute(_ family: String, with others: [String]) { substitutes[FamilyName(family)] = others }

    public func contains(family: String) -> Bool { families[FamilyName(family)] != nil }

    /// The font of a family that is closest to `query`, chosen as CSS prescribes: width first, then slant, then weight.
    public func match(family: String, _ query: FontQuery = FontQuery()) -> FontMatch? {
        guard let members = families[FamilyName(family)] else { return nil }
        return match(among: members, query)
    }

    public func match(among members: [Int], _ query: FontQuery) -> FontMatch? { match(among: members, query, helpsOut: false) }
    private func match(among members: [Int], _ query: FontQuery, helpsOut: Bool) -> FontMatch? {
        var best: (index: Int, distance: SIMD3<Float>)?
        for i in members {
            let d = Self.distance(fonts[i], query, helpsOut: helpsOut)
            guard let b = best else { best = (i, d); continue }
            if d.x != b.distance.x ? d.x < b.distance.x : d.y != b.distance.y ? d.y < b.distance.y : d.z < b.distance.z { best = (i, d) }
        }
        guard let index = best?.index else { return nil }
        return Self.settings(for: fonts[index], index, query, helpsOut: helpsOut)
    }
    /// How heavy a font is as `match` found it.
    package func weight(of m: FontMatch) -> Float {
        let f = fonts[m.index]
        return m.axes.first { $0.tag == .wght }.map { f.weight(onAxis: $0.value) } ?? f.ownWeight
    }

    /// How far a font is from what is wanted, in one number.
    func distance(_ m: FontMatch, _ q: FontQuery) -> Float { let d = Self.distance(fonts[m.index], q); return d.x + d.y * 100 + d.z }

    /// Smaller is better, the first component most of all.
    ///
    /// Fonts that help out are to look like the text around them, so theirs is the nearest weight, whether lighter or heavier.
    private static func distance(_ f: FontDescription, _ q: FontQuery, helpsOut: Bool = false) -> SIMD3<Float> {
        // Off in the wrong direction counts as further than anything in the right one.
        let far: Float = 10_000
        func distance(_ range: ClosedRange<Float>, _ wanted: Float, prefersLower: Bool) -> Float {
            if range.contains(wanted) { return 0 }
            return range.upperBound < wanted ? wanted - range.upperBound + (prefersLower ? 0 : far)
                                             : range.lowerBound - wanted + (prefersLower ? far : 0)
        }
        let width = distance(f.widths, q.width, prefersLower: q.width <= 100)
        let slant: Float = f.isItalic == q.isItalic ? 0 : q.isItalic && f.slants.lowerBound < -1 ? 1 : 2
        var weight: Float
        if helpsOut { weight = abs(NormalizedTrait.weight(min(max(q.weight, f.weights.lowerBound), f.weights.upperBound)) - NormalizedTrait.weight(q.weight)) }
        else if q.weight >= 400, q.weight <= 500 {
            // Up to 500 first, then lighter, then heavier.
            if f.weights.contains(q.weight) { weight = 0 }
            else if f.weights.lowerBound > q.weight, f.weights.lowerBound <= 500 { weight = f.weights.lowerBound - q.weight }
            else if f.weights.upperBound < q.weight { weight = far + q.weight - f.weights.upperBound }
            else { weight = 2 * far + f.weights.lowerBound - q.weight }
        } else { weight = distance(f.weights, q.weight, prefersLower: q.weight < 400) }
        return SIMD3(width, slant, weight)
    }

    private static func settings(for f: FontDescription, _ index: Int, _ q: FontQuery, helpsOut: Bool = false) -> FontMatch {
        var axes: [FontAxisSetting] = []
        let weight = min(max(q.weight, f.weights.lowerBound), f.weights.upperBound)
        if f.weights.lowerBound < f.weights.upperBound { axes.append(FontAxisSetting(tag: .wght, value: f.axisValue(weight: weight))) }
        if f.widths.lowerBound < f.widths.upperBound {
            axes.append(FontAxisSetting(tag: .wdth, value: f.axisValue(width: min(max(q.width, f.widths.lowerBound), f.widths.upperBound))))
        }
        var style = SyntheticStyle()
        if q.isItalic, !f.isItalic {
            if f.slants.lowerBound < -1 { axes.append(FontAxisSetting(tag: .slnt, value: max(-12, f.slants.lowerBound))) }
            // Many scripts know nothing like it, so nobody slants fonts that help out.
            else if !f.hasColor, !helpsOut { style.slant = 0.2 }
        }
        // Make up a bold only when what there is clearly isn't.
        if q.weight >= 600, weight < 550, !f.hasColor { style.boldX = 0.02; style.boldY = 0.02 }
        return FontMatch(index: index, axes: axes, style: style)
    }

    /// The best font for a character that the chosen fonts don't have. `coverage` says what characters a font has, and
    /// `preferred` lists families, or fonts by name, to try before the others.
    public func fallback(
        for request: FallbackRequest, _ query: FontQuery = FontQuery(), preferred: [String] = [],
        coverage: (Int) -> CharacterCoverage
    ) -> FontMatch? {
        func suits(_ i: Int) -> Bool {
            fonts[i].isDrawable && fonts[i].hasColor == request.prefersColor && coverage(i).covers(request.scalars.span)
        }
        for name in preferred {
            let members = (families[FamilyName(name)] ?? named(name).map { [$0.index] } ?? []).filter(suits)
            if let m = match(among: members, query, helpsOut: true) { return m }
        }
        var best: (match: FontMatch, distance: SIMD3<Float>)?
        for i in fonts.indices where !fonts[i].isHidden && suits(i) {
            let d = Self.distance(fonts[i], query, helpsOut: true)
            if let b = best, d.x + d.y * 100 + d.z >= b.distance.x + b.distance.y * 100 + b.distance.z { continue }
            best = (Self.settings(for: fonts[i], i, query, helpsOut: true), d)
        }
        if best == nil, request.prefersColor {
            // Better in black and white than not at all.
            let plain = FallbackRequest(scalars: request.scalars, script: request.script, language: request.language, prefersColor: false, size: request.size)
            return fallback(for: plain, query, preferred: preferred, coverage: coverage)
        }
        return best?.match
    }
}
