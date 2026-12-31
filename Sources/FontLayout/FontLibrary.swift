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
    /// Degrees of slant that an axis can produce.
    public var slants: ClosedRange<Float> = 0...0
    public var isItalic = false
    public var isMonospaced = false
    public var hasColor = false
    /// Whether we know how to draw its glyphs.
    public var isDrawable = true
    /// Whether the axes count as Apple's did before OpenType had any, with 1 for regular and for the normal width.
    package private(set) var hasUnitAxes = false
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
            let w = Float(b.u16(os2 &+ 4)), weight = w <= 0 || w > 1000 ? 400 : w < 10 ? w * 100 : w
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
        for a in face.axes where a.minimum <= a.maximum {
            switch a.tag {
            case .wght: weights = weight(onAxis: a.minimum)...weight(onAxis: a.maximum)
            case .wdth: widths = width(onAxis: a.minimum)...width(onAxis: a.maximum)
            case .slnt: slants = a.minimum...a.maximum
            default: break
            }
        }
        hasColor = face.hasTable(.colr) || face.hasTable(.sbix) || face.hasTable(.cbdt) || face.hasTable(.svg)
        isDrawable = hasColor || face.hasTable(.glyf) || face.hasTable(.cff) || face.hasTable(.cff2) || face.hasTable(.hvgl)
        names = known.map { FamilyName($0) }
    }

    // Skia, the one that everybody has, goes from 0.48 for its light to 3.2 for its black.
    package func weight(onAxis v: Float) -> Float { hasUnitAxes ? 400 + (v - 1) * 227 : v }
    package func width(onAxis v: Float) -> Float { hasUnitAxes ? v * 100 : v }
    func axisValue(weight: Float) -> Float { hasUnitAxes ? 1 + (weight - 400) / 227 : weight }
    func axisValue(width: Float) -> Float { hasUnitAxes ? width / 100 : width }
}

extension FontDescription {
    /// Adds everything to `out` in a compact form that `init(_:at:)` reads, to remember fonts without opening them again.
    package func write(_ out: inout [UInt8]) {
        func put(_ text: String) { let n = min(text.utf8.count, 0xFFFF); out.append(UInt8(n &>> 8)); out.append(UInt8(n & 0xFF)); out.append(contentsOf: text.utf8.prefix(n)) }
        put(family); put(fullName); put(postScriptName)
        out.append(UInt8(min(otherFamilies.count, 255)))
        for f in otherFamilies.prefix(255) { put(f) }
        for r in [weights, widths, slants] { for v in [r.lowerBound, r.upperBound] { for s in [24, 16, 8, 0] { out.append(UInt8(truncatingIfNeeded: v.bitPattern &>> UInt32(s))) } } }
        out.append((isItalic ? 1 : 0) | (isMonospaced ? 2 : 0) | (hasColor ? 4 : 0) | (isDrawable ? 8 : 0) | (hasUnitAxes ? 16 : 0))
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
        func range() -> ClosedRange<Float> {
            let lo = Float(bitPattern: UInt32(b.u32(p))), hi = Float(bitPattern: UInt32(b.u32(p &+ 4)))
            p &+= 8
            guard lo <= hi else { isWhole = false; return 0...0 }
            return lo...hi
        }
        weights = range(); widths = range(); slants = range()
        let flags = b.u8(p)
        p &+= 1
        isItalic = flags & 1 != 0; isMonospaced = flags & 2 != 0; hasColor = flags & 4 != 0; isDrawable = flags & 8 != 0; hasUnitAxes = flags & 16 != 0
        guard isWhole, p <= b.count else { return nil }
        names = ([family] + otherFamilies).map { FamilyName($0) }
    }
}

/// How the wanted font should look.
public struct FontQuery: Equatable, Sendable {
    public var weight: Float
    public var width: Float
    public var isItalic: Bool
    /// Whether letters should have serifs, or whatever comes closest to them in other scripts. It only matters for fonts that help out.
    public var isSerif: Bool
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
    /// The first font that can be drawn of each PostScript and full name.
    private var singles: [FamilyName: Int] = [:]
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
        for name in [font.postScriptName, font.fullName] where !name.isEmpty {
            let name = FamilyName(name)
            if singles[name] == nil { singles[name] = index }
        }
    }

    /// The font whose PostScript or full name this is.
    package func index(named name: String) -> Int? { singles[FamilyName(name)] }

    /// Takes a font away. The numbers of the others stay what they are.
    public mutating func remove(_ index: Int) {
        for name in fonts[index].names { families[name]?.removeAll { $0 == index }; if families[name]?.isEmpty == true { families[name] = nil } }
        let names = [fonts[index].postScriptName, fonts[index].fullName].map { FamilyName($0) }
        fonts[index] = FontDescription()
        fonts[index].isDrawable = false
        // Another font may have had the same name all along.
        if names.contains(where: { singles[$0] == index }) {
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

    public func match(among members: [Int], _ query: FontQuery) -> FontMatch? {
        var best: (index: Int, distance: SIMD3<Float>)?
        for i in members {
            let d = Self.distance(fonts[i], query)
            guard let b = best else { best = (i, d); continue }
            if d.x != b.distance.x ? d.x < b.distance.x : d.y != b.distance.y ? d.y < b.distance.y : d.z < b.distance.z { best = (i, d) }
        }
        guard let index = best?.index else { return nil }
        return Self.settings(for: fonts[index], index, query)
    }

    /// How far a font is from what is wanted, in one number.
    func distance(_ m: FontMatch, _ q: FontQuery) -> Float { let d = Self.distance(fonts[m.index], q); return d.x + d.y * 100 + d.z }

    /// Smaller is better, the first component most of all.
    private static func distance(_ f: FontDescription, _ q: FontQuery) -> SIMD3<Float> {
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
        if q.weight >= 400, q.weight <= 500 {
            // Up to 500 first, then lighter, then heavier.
            if f.weights.contains(q.weight) { weight = 0 }
            else if f.weights.lowerBound > q.weight, f.weights.lowerBound <= 500 { weight = f.weights.lowerBound - q.weight }
            else if f.weights.upperBound < q.weight { weight = far + q.weight - f.weights.upperBound }
            else { weight = 2 * far + f.weights.lowerBound - q.weight }
        } else { weight = distance(f.weights, q.weight, prefersLower: q.weight < 400) }
        return SIMD3(width, slant, weight)
    }

    private static func settings(for f: FontDescription, _ index: Int, _ q: FontQuery) -> FontMatch {
        var axes: [FontAxisSetting] = []
        let weight = min(max(q.weight, f.weights.lowerBound), f.weights.upperBound)
        if f.weights.lowerBound < f.weights.upperBound { axes.append(FontAxisSetting(tag: .wght, value: f.axisValue(weight: weight))) }
        if f.widths.lowerBound < f.widths.upperBound {
            axes.append(FontAxisSetting(tag: .wdth, value: f.axisValue(width: min(max(q.width, f.widths.lowerBound), f.widths.upperBound))))
        }
        var style = SyntheticStyle()
        if q.isItalic, !f.isItalic {
            if f.slants.lowerBound < -1 { axes.append(FontAxisSetting(tag: .slnt, value: max(-12, f.slants.lowerBound))) }
            else if !f.hasColor { style.slant = 0.2 }
        }
        // Make up a bold only when what there is clearly isn't.
        if q.weight >= 600, weight < 550, !f.hasColor { style.boldX = 0.02; style.boldY = 0.02 }
        return FontMatch(index: index, axes: axes, style: style)
    }

    /// The best font for a character that the chosen fonts don't have. `coverage` says what characters a font has, and
    /// `preferred` lists families to try before the others.
    public func fallback(
        for request: FallbackRequest, _ query: FontQuery = FontQuery(), preferred: [String] = [],
        coverage: (Int) -> CharacterCoverage
    ) -> FontMatch? {
        func suits(_ i: Int) -> Bool {
            fonts[i].isDrawable && fonts[i].hasColor == request.prefersColor && coverage(i).covers(request.scalars.span)
        }
        for name in preferred {
            let members = (families[FamilyName(name)] ?? []).filter(suits)
            if let m = match(among: members, query) { return m }
        }
        var best: (match: FontMatch, distance: SIMD3<Float>)?
        for i in fonts.indices where !fonts[i].isHidden && suits(i) {
            let d = Self.distance(fonts[i], query)
            if let b = best, d.x + d.y * 100 + d.z >= b.distance.x + b.distance.y * 100 + b.distance.z { continue }
            best = (Self.settings(for: fonts[i], i, query), d)
        }
        if best == nil, request.prefersColor {
            // Better in black and white than not at all.
            let plain = FallbackRequest(scalars: request.scalars, script: request.script, language: request.language, prefersColor: false)
            return fallback(for: plain, query, preferred: preferred, coverage: coverage)
        }
        return best?.match
    }
}
