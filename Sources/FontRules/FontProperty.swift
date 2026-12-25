// FontRules/FontProperty.swift
// What a pattern can say about a font, by the names that rule files have for these things.

import FontCore
import FontUnicode

/// Something to know about a font, such as its family or weight. Rules may make up others.
public struct FontProperty: Hashable, Sendable {
    /// Where it is in `known`, or the number of those if somebody made it up.
    let number: UInt8
    private let ownName: String

    private init(_ number: UInt8) { self.number = number; ownName = "" }

    public init(_ name: String) {
        if let i = Self.known.firstIndex(where: { isSame($0.name, name) }) { number = UInt8(i); ownName = "" } else { number = UInt8(Self.known.count); ownName = name }
    }

    public var name: String { isKnown ? Self.known[Int(number)].name : ownName }
    /// Whether it is one of those that all programs know.
    public var isKnown: Bool { ownName.isEmpty }

    static func < (a: Self, b: Self) -> Bool { a.number != b.number ? a.number < b.number : a.number == known.count && a.ownName.utf8.lexicographicallyPrecedes(b.ownName.utf8) }

    public static let family = Self(0), familyLanguage = Self(1), style = Self(2), styleLanguage = Self(3), fullName = Self(4), fullNameLanguage = Self(5)
    public static let slant = Self(6), weight = Self(7), width = Self(8), size = Self(9), aspect = Self(10), pixelSize = Self(11), spacing = Self(12), foundry = Self(13)
    public static let antialias = Self(14), hintStyle = Self(15), hinting = Self(16), verticalLayout = Self(17), autohint = Self(18), globalAdvance = Self(19)
    public static let file = Self(20), index = Self(21), rasterizer = Self(22), outline = Self(23), scalable = Self(24), dpi = Self(25), rgba = Self(26), scale = Self(27)
    public static let minimalSpace = Self(28), characterWidth = Self(29), characterHeight = Self(30), matrix = Self(31), characters = Self(32), languages = Self(33)
    public static let fontVersion = Self(34), capability = Self(35), format = Self(36), embolden = Self(37), embeddedBitmap = Self(38), decorative = Self(39), lcdFilter = Self(40)
    public static let nameLanguage = Self(41), fontFeatures = Self(42), program = Self(43), hash = Self(44), postScriptName = Self(45), color = Self(46), symbol = Self(47)
    public static let fontVariations = Self(48), variable = Self(49), hasHints = Self(50), order = Self(51), desktop = Self(52), namedInstance = Self(53)
    public static let wrapper = Self(54), genericFamily = Self(55)

    /// What values a property has.
    enum Kind { case any, integer, number, text, flag, matrix, characters, languages, range }
    /// How a value that was asked for is compared with what a font has.
    enum Comparison { case none, equal, number, text, family, postScript, languages, flag, characters, range, size, file }

    /// Those that all programs know. `rank` tells how much a property matters for a match, first the most.
    /// Those that depend on how strongly something was asked for have another rank for what was asked for weakly.
    private struct Known: Sendable {
        var name: String, kind: Kind, comparison = Comparison.none, rank = -1, weakRank = -1
        init(_ name: String, _ kind: Kind, _ comparison: Comparison = .none, _ rank: Int = -1, weak: Int? = nil) {
            self.name = name; self.kind = kind; self.comparison = comparison; self.rank = rank; weakRank = weak ?? rank
        }
    }
    private static let known: [Known] = [
        Known("family", .text, .family, 9, weak: 13), Known("familylang", .text), Known("style", .text, .text, 19), Known("stylelang", .text),
        Known("fullname", .text), Known("fullnamelang", .text), Known("slant", .integer, .number, 20), Known("weight", .range, .range, 21),
        Known("width", .range, .range, 22), Known("size", .range, .size, 17), Known("aspect", .number), Known("pixelsize", .number, .number, 18),
        Known("spacing", .integer, .number, 16), Known("foundry", .text, .text, 7), Known("antialias", .flag, .flag, 25), Known("hintstyle", .integer),
        Known("hinting", .flag), Known("verticallayout", .flag), Known("autohint", .flag), Known("globaladvance", .flag),
        Known("file", .text, .file, 0), Known("index", .integer), Known("rasterizer", .text, .text, 26), Known("outline", .flag, .flag, 27),
        Known("scalable", .flag, .flag, 5), Known("dpi", .number), Known("rgba", .integer), Known("scale", .number),
        Known("minspace", .flag), Known("charwidth", .integer), Known("charheight", .integer), Known("matrix", .matrix),
        Known("charset", .characters, .characters, 8), Known("lang", .languages, .languages, 12), Known("fontversion", .integer, .number, 29), Known("capability", .text),
        Known("fontformat", .text, .text, 2), Known("embolden", .flag), Known("embeddedbitmap", .flag), Known("decorative", .flag, .flag, 24),
        Known("lcdfilter", .integer), Known("namelang", .text), Known("fontfeatures", .text), Known("prgname", .text),
        Known("hash", .text), Known("postscriptname", .text, .postScript, 11, weak: 14), Known("color", .flag, .flag, 6), Known("symbol", .flag, .flag, 15),
        Known("fontvariations", .text), Known("variable", .flag, .flag, 3), Known("fonthashint", .flag, .flag, 23), Known("order", .integer, .number, 28),
        Known("desktop", .text), Known("namedinstance", .flag, .flag, 4), Known("fontwrapper", .text, .text, 1), Known("genericfamily", .integer, .equal, 10),
    ]
    static let rankCount = 30

    var kind: Kind { isKnown ? Self.known[Int(number)].kind : .any }
    var comparison: Comparison { isKnown ? Self.known[Int(number)].comparison : .none }
    var rank: Int { Self.known[Int(number)].rank }
    var weakRank: Int { Self.known[Int(number)].weakRank }

    /// The property that says which languages the values of this one are in.
    var languageProperty: FontProperty? { self == .family || self == .style || self == .fullName ? FontProperty(number + 1) : nil }
    /// The property whose values these are the languages of.
    var namedProperty: FontProperty? { self == .familyLanguage || self == .styleLanguage || self == .fullNameLanguage ? FontProperty(number - 1) : nil }

    func accepts(_ v: PatternValue) -> Bool {
        switch (kind, v) {
        case (.any, _), (_, .none): true
        case (.integer, .number), (.integer, .integer), (.number, .number), (.number, .integer), (.text, .text), (.flag, .flag), (.matrix, .matrix), (.characters, .characters),
             (.languages, .languages), (.languages, .text), (.range, .range), (.range, .number), (.range, .integer): true
        default: false
        }
    }

    // MARK: - Words for numbers

    /// What a word such as `bold` means for this property.
    public func value(named word: String) -> Int? { Self.words.first { $0.property == self && isSame($0.name, word) }?.value }
    /// The word for a number.
    public func word(for value: Int) -> String? { Self.words.first { $0.property == self && $0.value == value }?.name }

    /// What a word means by itself. `normal` is a weight, even though there's a normal width too.
    static func constant(_ word: String) -> (property: FontProperty, value: Int)? { words.first { isSame($0.name, word) }.map { ($0.property, $0.value) } }

    private static let words: [(name: String, property: FontProperty, value: Int)] = {
        var out: [(name: String, property: FontProperty, value: Int)] = []
        func add(_ p: FontProperty, _ all: [(String, Int)]) { for (n, v) in all { out.append((n, p, v)) } }
        add(.weight, [
            ("thin", 0), ("extralight", 40), ("ultralight", 40), ("light", 50), ("demilight", 55), ("semilight", 55), ("book", 75), ("regular", 80), ("normal", 80), ("medium", 100),
            ("demibold", 180), ("semibold", 180), ("bold", 200), ("extrabold", 205), ("ultrabold", 205), ("black", 210), ("heavy", 210), ("extrablack", 215), ("ultrablack", 215),
        ])
        add(.slant, [("roman", 0), ("italic", 100), ("oblique", 110)])
        add(.width, [
            ("ultracondensed", 50), ("extracondensed", 63), ("condensed", 75), ("semicondensed", 87), ("normal", 100), ("semiexpanded", 113), ("expanded", 125), ("extraexpanded", 150),
            ("ultraexpanded", 200),
        ])
        add(.spacing, [("proportional", 0), ("dual", 90), ("mono", 100), ("charcell", 110)])
        add(.rgba, [("unknown", 0), ("rgb", 1), ("bgr", 2), ("vrgb", 3), ("vbgr", 4), ("none", 5)])
        add(.hintStyle, [("hintnone", 0), ("hintslight", 1), ("hintmedium", 2), ("hintfull", 3)])
        for p in [FontProperty.antialias, .hinting, .verticalLayout, .autohint, .globalAdvance, .outline, .scalable, .minimalSpace, .embolden, .embeddedBitmap, .decorative] { add(p, [(p.name, 1)]) }
        add(.lcdFilter, [("lcdnone", 0), ("lcddefault", 1), ("lcdlight", 2), ("lcdlegacy", 3)])
        add(.genericFamily, [
            ("serif", 1), ("sans-serif", 2), ("monospace", 3), ("cursive", 4), ("fantasy", 5), ("system-ui", 6), ("ui-serif", 7), ("ui-sans-serif", 8), ("ui-monospace", 9), ("ui-rounded", 10),
            ("emoji", 11), ("math", 12), ("fangsong", 13),
        ])
        return out
    }()
}

/// Weights are counted from 0 to 215 here, and from 1 to 1000 in OpenType.
public enum RuleWeight {
    private static let steps: [(openType: Double, weight: Double)] = [
        (0, 0), (100, 0), (200, 40), (300, 50), (350, 55), (380, 75), (400, 80), (500, 100), (600, 180), (700, 200), (800, 205), (900, 210), (1000, 215),
    ]
    public static func fromOpenType(_ v: Double) -> Double {
        let v = min(max(v, 0), 1000), i = max(1, steps.firstIndex { v <= $0.openType } ?? 1), a = steps[i - 1], b = steps[i]
        return a.weight + (v - a.openType) * (b.weight - a.weight) / (b.openType - a.openType)
    }
    public static func toOpenType(_ v: Double) -> Double {
        let v = min(max(v, 0), 215), i = max(2, steps.firstIndex { v <= $0.weight } ?? 2), a = steps[i - 1], b = steps[i]
        return a.openType + (v - a.weight) * (b.openType - a.openType) / (b.weight - a.weight)
    }
}

// MARK: - Comparing texts

/// Calls `body` with the small letters of a text, one after the other, until it returns `false`.
private func forEachFolded(_ s: String, skipsBlanks: Bool, _ body: (UInt32) -> Bool) {
    for u in s.unicodeScalars where !(skipsBlanks && u.value == 0x20) {
        if u.value < 0x80 { if !body(u.value &- 0x41 < 26 ? u.value | 0x20 : u.value) { return }; continue }
        let t = LetterCase.lowercase.map(u.value)
        for i in 0..<t.count where !body(t[i]) { return }
    }
}

/// A text without a difference between capital and small letters, and maybe without spaces.
struct FoldedText: Hashable, Sendable {
    let scalars: [UInt32]
    /// Differs for nearly all texts that differ, and is faster to look at.
    private let code: UInt64
    init(_ s: String, skipsBlanks: Bool) {
        var out: [UInt32] = []
        out.reserveCapacity(s.utf8.count)
        forEachFolded(s, skipsBlanks: skipsBlanks) { out.append($0); return true }
        scalars = out
        code = out.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }
    func hash(into h: inout Hasher) { h.combine(code) }
    static func == (a: Self, b: Self) -> Bool { a.code == b.code && a.scalars == b.scalars }
}

/// Whether two texts only differ in capitals, and maybe spaces.
func isSame(_ a: String, _ b: String, skipsBlanks: Bool = false) -> Bool {
    if !skipsBlanks, a.utf8.count == b.utf8.count {
        var isEqual = true, isPlain = true
        for (x, y) in zip(a.utf8, b.utf8) {
            if (x | y) & 0x80 != 0 { isPlain = false; break }
            if x != y, (x &- 0x41 < 26 ? x | 0x20 : x) != (y &- 0x41 < 26 ? y | 0x20 : y) { isEqual = false }
        }
        if isPlain { return isEqual }
    }
    return FoldedText(a, skipsBlanks: skipsBlanks) == FoldedText(b, skipsBlanks: skipsBlanks)
}

func contains(_ text: String, _ part: String) -> Bool {
    let t = FoldedText(text, skipsBlanks: false).scalars, p = FoldedText(part, skipsBlanks: false).scalars
    if p.isEmpty { return true }
    return t.count >= p.count && (0...t.count - p.count).contains { i in p.indices.allSatisfy { t[i &+ $0] == p[$0] } }
}

/// Whether a text fits a pattern with `*` for anything and `?` for any single byte.
func isMatch(_ text: String, glob: String) -> Bool {
    let g = Array(glob.utf8), t = Array(text.utf8)
    var i = 0, k = 0, star = -1, resume = 0
    while k < t.count {
        if i < g.count, g[i] == 0x2A { star = i; i &+= 1; resume = k }
        else if i < g.count, g[i] == 0x3F || g[i] == t[k] { i &+= 1; k &+= 1 }
        else if star >= 0 { i = star &+ 1; resume &+= 1; k = resume }
        else { return false }
    }
    return g[i...].allSatisfy { $0 == 0x2A }
}

// MARK: - Numbers

/// The number that a text starts with, and how many bytes it takes up.
func leadingNumber(_ s: some Collection<UInt8>, isWhole: Bool = false) -> (value: Double, length: Int)? {
    let b = Array(s)
    var i = 0
    while i < b.count, b[i] == 0x20 || 0x09...0x0D ~= b[i] { i &+= 1 }
    let isNegative = i < b.count && b[i] == 0x2D
    if i < b.count, b[i] == 0x2D || b[i] == 0x2B { i &+= 1 }
    var v = 0.0, digits = 0, scale = 0
    func read(_ isFraction: Bool) {
        while i < b.count, 0x30...0x39 ~= b[i] {
            if digits < 18 { v = v * 10 + Double(b[i] &- 0x30); if isFraction { scale &-= 1 } } else if !isFraction { scale &+= 1 }
            digits &+= 1; i &+= 1
        }
    }
    read(false)
    if !isWhole, i < b.count, b[i] == 0x2E { i &+= 1; read(true) }
    if digits == 0 { return nil }
    if !isWhole, i &+ 1 < b.count, b[i] | 0x20 == 0x65 {
        var k = i &+ 1, e = 0
        let isSmall = b[k] == 0x2D
        if b[k] == 0x2D || b[k] == 0x2B { k &+= 1 }
        if k < b.count, 0x30...0x39 ~= b[k] {
            while k < b.count, 0x30...0x39 ~= b[k] { e = min(e &* 10 &+ Int(b[k] &- 0x30), 9999); k &+= 1 }
            scale &+= isSmall ? -e : e
            i = k
        }
    }
    var power = 1.0
    for _ in 0..<min(abs(scale), 400) { power *= 10 }
    v = scale < 0 ? v / power : v * power
    return (isNegative ? -v : v, i)
}

/// A number with up to six digits that matter, as C's `%g` writes it.
func shortText(_ v: Double) -> String {
    if v == 0 { return "0" }
    guard v.isFinite else { return v.isNaN ? "nan" : v < 0 ? "-inf" : "inf" }
    var exponent = 0, m = v.magnitude
    while m >= 10 { m /= 10; exponent += 1 }
    while m < 1 { m *= 10; exponent -= 1 }
    var power = 1.0
    for _ in 0..<abs(5 - exponent) { power *= 10 }
    var n = Int((exponent <= 5 ? v.magnitude * power : v.magnitude / power).rounded(.toNearestOrEven))
    if n >= 1_000_000 { n /= 10; exponent += 1 }
    var digits = Array(String(n).utf8)
    while digits.count > 1, digits.last == 0x30 { digits.removeLast() }
    var out: [UInt8] = v < 0 ? [0x2D] : []
    if -4..<6 ~= exponent {
        if exponent < 0 { out += [0x30, 0x2E] + [UInt8](repeating: 0x30, count: -exponent - 1) + digits } else {
            for i in 0..<max(digits.count, exponent + 1) { if i == exponent + 1 { out.append(0x2E) }; out.append(i < digits.count ? digits[i] : 0x30) }
        }
        return String(decoding: out, as: UTF8.self)
    }
    out.append(digits[0])
    if digits.count > 1 { out.append(0x2E); out += digits[1...] }
    let e = abs(exponent)
    return String(decoding: out, as: UTF8.self) + (exponent < 0 ? "e-" : "e+") + (e < 10 ? "0" : "") + String(e)
}
