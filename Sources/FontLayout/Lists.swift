// FontLayout/Lists.swift
// Bullets and numbers before paragraphs.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// How the numbers of a list are written. The kinds are those of CSS.
///
///     CounterStyle.lowerRoman.text(14) // xiv
public struct CounterStyle: Equatable, Hashable, Sendable {
    public enum System: UInt8, Sendable {
        /// The symbols over and over again: bullets.
        case cyclic
        /// Each symbol once; other numbers are decimal.
        case fixed
        /// Each symbol once, then doubled, then tripled: *, †, ‡, **, ††, ‡‡.
        case symbolic
        /// a, b, …, z, aa, ab.
        case alphabetic
        /// Digits, starting with the one for zero.
        case numeric
        /// Symbols that add up, as in Roman numbers.
        case additive
        /// Digits with names for tens, hundreds and thousands between them, as in Chinese.
        case named
    }
    public var system: System
    public var symbols: [String]
    /// What each symbol stands for in additive numbers, the greatest first.
    public var weights: [Int] = []
    /// Shorter numbers get zeros before them.
    public var minimumDigits = 1

    public init(_ system: System, _ symbols: [String], weights: [Int] = [], minimumDigits: Int = 1) {
        self.system = system; self.symbols = symbols; self.weights = weights; self.minimumDigits = minimumDigits
    }
    private init(_ system: System, letters: String) { self.init(system, letters.unicodeScalars.map { String(Character($0)) }) }
    /// The ten digits from `zero` on.
    private init(zero: UInt32, minimumDigits: Int = 1) { self.init(.numeric, (0..<10).map { String(Character(Unicode.Scalar(zero &+ $0) ?? "0")) }, minimumDigits: minimumDigits) }
    private init(_ parts: [(Int, String)]) { self.init(.additive, parts.map { $0.1 }, weights: parts.map { $0.0 }) }

    public static func bullet(_ symbol: String) -> CounterStyle { CounterStyle(.cyclic, [symbol]) }
    public static let disc = bullet("•"), circle = bullet("◦"), square = bullet("▪"), dash = bullet("–")
    /// Nothing at all: a further paragraph of the item before.
    public static let none = CounterStyle(.cyclic, [])

    public static let decimal = CounterStyle(zero: 0x30), decimalLeadingZero = CounterStyle(zero: 0x30, minimumDigits: 2)
    public static let arabicIndic = CounterStyle(zero: 0x660), persian = CounterStyle(zero: 0x6F0), devanagari = CounterStyle(zero: 0x966), bengali = CounterStyle(zero: 0x9E6)
    public static let gurmukhi = CounterStyle(zero: 0xA66), gujarati = CounterStyle(zero: 0xAE6), oriya = CounterStyle(zero: 0xB66), tamil = CounterStyle(zero: 0xBE6)
    public static let telugu = CounterStyle(zero: 0xC66), kannada = CounterStyle(zero: 0xCE6), malayalam = CounterStyle(zero: 0xD66), thai = CounterStyle(zero: 0xE50)
    public static let lao = CounterStyle(zero: 0xED0), tibetan = CounterStyle(zero: 0xF20), myanmar = CounterStyle(zero: 0x1040), khmer = CounterStyle(zero: 0x17E0)
    public static let mongolian = CounterStyle(zero: 0x1810), cjkDecimal = CounterStyle(.numeric, letters: "〇一二三四五六七八九")

    public static let lowerLatin = CounterStyle(.alphabetic, letters: "abcdefghijklmnopqrstuvwxyz"), upperLatin = CounterStyle(.alphabetic, letters: "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    public static let lowerGreek = CounterStyle(.alphabetic, letters: "αβγδεζηθικλμνξοπρστυφχψω")
    public static let hiragana = CounterStyle(.alphabetic, letters: "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわゐゑをん")
    public static let katakana = CounterStyle(.alphabetic, letters: "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヰヱヲン")
    public static let cjkEarthlyBranch = CounterStyle(.fixed, letters: "子丑寅卯辰巳午未申酉戌亥"), cjkHeavenlyStem = CounterStyle(.fixed, letters: "甲乙丙丁戊己庚辛壬癸")
    public static let circledDecimal = CounterStyle(.fixed, letters: "①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳")
    public static let footnote = CounterStyle(.symbolic, letters: "*†‡§")

    public static let upperRoman = CounterStyle([(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")])
    public static let lowerRoman = CounterStyle(.additive, upperRoman.symbols.map { LetterCase.lowercase($0) }, weights: upperRoman.weights)
    /// 15 and 16 aren't written as one would expect, because that would spell a name of God.
    public static let hebrew = CounterStyle([(400, "ת"), (300, "ש"), (200, "ר"), (100, "ק"), (90, "צ"), (80, "פ"), (70, "ע"), (60, "ס"), (50, "נ"), (40, "מ"), (30, "ל"), (20, "כ"),
                                             (19, "יט"), (18, "יח"), (17, "יז"), (16, "טז"), (15, "טו"), (10, "י"), (9, "ט"), (8, "ח"), (7, "ז"), (6, "ו"), (5, "ה"), (4, "ד"), (3, "ג"), (2, "ב"), (1, "א")])
    public static let armenian = letters(from: 0x531, 36), georgian = CounterStyle(zip([10000, 9000, 8000, 7000, 6000, 5000, 4000, 3000, 2000, 1000, 900, 800, 700, 600, 500, 400, 300, 200, 100, 90,
        80, 70, 60, 50, 40, 30, 20, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1], "ჵჰჯჴხჭწძცჩშყღქფჳტსრჟპოჲნმლკითჱზვედგბა".unicodeScalars.map { String(Character($0)) }).map { ($0, $1) })
    public static let chinese = CounterStyle(.named, letters: "零一二三四五六七八九十百千"), japanese = CounterStyle(.named, letters: "〇一二三四五六七八九十百千")

    /// Letters that stand for 1 to 9, 10 to 90, 100 to 900 and so on.
    private static func letters(from first: UInt32, _ count: Int) -> CounterStyle {
        var parts: [(Int, String)] = [], unit = 1
        for i in 0..<count { parts.append((unit &* (i % 9 &+ 1), String(Character(Unicode.Scalar(first &+ UInt32(i)) ?? " ")))); if i % 9 == 8 { unit &*= 10 } }
        return CounterStyle(parts.reversed())
    }

    /// Whether what it writes says which number it is.
    public var isOrdered: Bool { system != .cyclic }

    /// A number as it is written. Numbers that the style has no way to write are decimal.
    public func text(_ n: Int) -> String {
        guard !symbols.isEmpty else { return "" }
        let k = symbols.count
        switch system {
        case .cyclic: return symbols[((n &- 1) % k + k) % k]
        case .fixed: if 1...k ~= n { return symbols[n &- 1] }
        case .symbolic: if n > 0, n <= 1000 { return String(repeating: symbols[(n &- 1) % k], count: (n &- 1) / k &+ 1) }
        case .alphabetic:
            if n > 0, k > 1 {
                var out: [String] = [], n = n
                while n > 0 { n &-= 1; out.append(symbols[n % k]); n /= k }
                return joined(out)
            }
        case .numeric:
            guard k > 1 else { break }
            var out: [String] = [], left = n.magnitude
            repeat { out.append(symbols[Int(left % UInt(k))]); left /= UInt(k) } while left > 0
            while out.count < minimumDigits { out.append(symbols[0]) }
            return (n < 0 ? "-" : "") + joined(out)
        case .additive:
            var out = "", left = n
            if n > 0, n < 100_000 { for (w, s) in zip(weights, symbols) where w > 0 { while left >= w { out += s; left &-= w } } }
            if n > 0, left == 0, !out.isEmpty { return out }
        case .named:
            guard 0..<10_000 ~= n, k >= 13 else { break }
            if n == 0 { return symbols[0] }
            var out = "", left = n, unit = 1000, isGap = false
            for name in [12, 11, 10, 0] {
                let d = left / unit
                left %= unit; unit /= 10
                if d == 0 { isGap = !out.isEmpty; continue }
                // Chinese says that there are no hundreds or tens in between; Japanese leaves out ones.
                let isJapanese = symbols[0] == "〇"
                if isGap, !isJapanese { out += symbols[0] }
                isGap = false
                if !(d == 1 && name != 0 && (isJapanese || name == 10 && n < 20)) { out += symbols[d] }
                if name != 0 { out += symbols[name] }
            }
            return out
        }
        return Self.decimal.text(n)
    }
    private func joined(_ parts: [String]) -> String { var s = ""; for p in parts.reversed() { s += p }; return s }
}

/// Makes a paragraph an item of a list. Neighbouring items are counted by themselves.
///
///     paragraph.list = ListMarker(.decimal)
///     paragraph.list = ListMarker(.lowerLatin, level: 1, suffix: ")")
///
/// The bullet or number stands to the side of the paragraph and isn't part of the text.
public struct ListMarker: Equatable, Sendable {
    public var counter: CounterStyle
    /// 0 for the outermost list. An item further in starts to count again after one further out.
    public var level: Int
    /// Tells lists apart that follow each other at the same level.
    public var identifier = 0
    /// The number of the first item.
    public var start = 1
    public var prefix: String
    public var suffix: String
    /// Writes the numbers of the items around it as well, as in 2.1.3.
    public var showsParents = false
    /// How much further in each level is.
    public var indent: Float
    /// Between the marker and the text.
    public var spacing: Float
    /// Whether the marker is at the left of its room rather than next to the text.
    public var isAtStart = false
    /// The `tag` of the marker, if it isn't that of the text.
    public var tag: Int?

    /// Numbers get a dot after them, unless you say otherwise.
    public init(_ counter: CounterStyle = .disc, level: Int = 0, prefix: String = "", suffix: String? = nil, indent: Float = 28, spacing: Float = 6) {
        self.counter = counter; self.level = level; self.prefix = prefix; self.suffix = suffix ?? (counter.isOrdered ? "." : ""); self.indent = indent; self.spacing = spacing
    }
    /// The usual bullet for a level: a disc, a circle, then squares.
    public static func bullet(level: Int = 0) -> ListMarker { ListMarker(level <= 0 ? .disc : level == 1 ? .circle : .square, level: level) }

    package var indentation: Float { indent * Float(max(0, level) &+ 1) }
}

/// Counts the items of lists, paragraph by paragraph.
package struct ListCounter {
    private var open: [(identifier: Int, number: Int, text: String)] = []
    package init() {}

    /// What stands before the next paragraph. `nil` if that isn't in a list, and nothing if it goes on with an item.
    package mutating func next(_ m: ListMarker?) -> String? {
        guard let m else { open = []; return nil }
        if m.counter.symbols.isEmpty { return "" }
        let level = min(max(m.level, 0), 100)
        if open.count > level &+ 1 { open.removeSubrange((level &+ 1)...) }
        while open.count <= level { open.append((m.identifier, m.start &- 1, "")) }
        if open[level].identifier != m.identifier { open[level] = (m.identifier, m.start &- 1, "") }
        open[level].number &+= 1
        open[level].text = m.counter.text(open[level].number)
        var text = open[level].text
        if m.showsParents { for k in (0..<level).reversed() where !open[k].text.isEmpty { text = open[k].text + "." + text } }
        return m.prefix + text + m.suffix
    }
}

/// A marker ready to be drawn.
struct PlacedMarker: Sendable {
    var text: String
    var style: TextStyle
    var layout: TextLayout
}

extension TextStyle {
    /// How a marker looks before text in this style.
    package func forMarker(_ m: ListMarker, _ text: String) -> (style: TextStyle, text: String) {
        var s = self
        s.glyph = nil; s.box = nil; s.letterCase = nil; s.capitals = .normal; s.unit = nil; s.padding = InlinePadding(); s.letterSpacing = 0
        s.isHorizontalInVertical = false; s.directions = []; s.baselineOffset = 0
        if let tag = m.tag { s.tag = tag }
        // Every font has the usual bullet, but not every one the others.
        let isMissing = s.fonts.fallback == nil && text.unicodeScalars.contains { c in !s.fonts.fonts.contains { $0.covers(c.value) } }
        return (s, isMissing && !m.counter.isOrdered ? "•" : text)
    }
}

extension TextLayout {
    /// Makes the markers of all lists. Those that are as they were are kept.
    mutating func makeMarkers(shaper: inout TextShaper) {
        var counter = ListCounter()
        for i in paragraphs.indices {
            guard let text = counter.next(paragraphs[i].style.list), let marker = paragraphs[i].style.list, !text.isEmpty else {
                if paragraphs[i].marker != nil { paragraphs[i].marker = nil }
                continue
            }
            let (style, shown) = paragraphs[i].firstLook.forMarker(marker, text)
            if let old = paragraphs[i].marker, old.text == shown, old.style.isSame(as: style) { continue }
            var line = ParagraphStyle(), options = LayoutOptions()
            line.direction = paragraphs[i].isRightToLeft ? .rightToLeft : .leftToRight
            options.isVertical = self.options.isVertical
            paragraphs[i].marker = PlacedMarker(text: shown, style: style, layout: TextLayout(StyledText(shown, style, paragraph: line), options: options, shaper: &shaper))
        }
    }

    /// Where the marker of a paragraph starts on its first line.
    func markerStart(_ line: TextLine, _ marker: PlacedMarker) -> Double {
        let style = paragraphs[line.paragraph].style, m = style.list ?? ListMarker(), edge = style.fullStartIndent + style.firstLineIndent
        let from = m.isAtStart ? edge - m.indent : edge - m.spacing - marker.layout.width
        return Double(line.isRightToLeft ? (available == .infinity ? width : available) - from - marker.layout.width : from)
    }

    /// The bullets and numbers of lists, with the index of their paragraph and the room they take.
    public func markers() -> [(paragraph: Int, text: String, frame: LayoutRect)] {
        var out: [(paragraph: Int, text: String, frame: LayoutRect)] = []
        for line in lines where line.scalars.lowerBound == 0 {
            guard let m = paragraphs[line.paragraph].marker else { continue }
            out.append((line.paragraph, m.text, frame(line, markerStart(line, m), Double(m.layout.width), up: line.ascent, down: line.descent)))
        }
        return out
    }
}
