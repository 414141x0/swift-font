// FontText/AttributedText.swift
// Text whose parts have attributes: fonts, colours, spacing, annotations.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

public struct UnderlineStyle: Equatable, Hashable, Sendable {
    public enum Lines: UInt8, Sendable { case single, thick, double }
    public enum Pattern: UInt8, Sendable { case solid, dot, dash, dashDot, dashDotDot
        /// Goes up and down, as under words that are spelled wrong.
        case wave
    }
    public var lines: Lines
    public var pattern: Pattern
    /// Below everything that letters reach down to, so that nothing is in its way.
    public var isLow = false
    public init(_ lines: Lines = .single, _ pattern: Pattern = .solid) { self.lines = lines; self.pattern = pattern }
    public static let single = UnderlineStyle(.single), thick = UnderlineStyle(.thick), double = UnderlineStyle(.double), wave = UnderlineStyle(.single, .wave)
    public static let low = { var u = UnderlineStyle(.single); u.isLow = true; return u }()
}

/// Small text beside other text that says how to read it, as is usual in Japanese and Chinese.
public struct RubyAnnotation: Equatable, Sendable {
    public enum Alignment: UInt8, Sendable {
        case automatic, start, center, end
        /// Room is spread between the characters.
        case distributeLetter
        /// Room is spread between the characters and at both sides.
        case distributeSpace
        case lineEdge
    }
    /// Which neighbours an annotation wider than its text may reach over.
    public enum Overhang: UInt8, Sendable { case automatic, start, end, none }
    public enum Position: UInt8, CaseIterable, Sendable {
        /// Above, or to the right of vertical text.
        case before
        /// Below, or to the left of vertical text.
        case after
        /// To the right of each character, as is usual for Bopomofo.
        case interCharacter
        /// After the text, on the same line.
        case inline
    }
    public var alignment: Alignment
    public var overhang: Overhang
    /// How big the annotation is compared to the text.
    public var sizeFactor: Float
    /// Makes the annotation smaller if it would be wider than the text.
    public var scalesToFit = false
    /// Instead of the text's own font and colour.
    public var font: Font?
    public var color: RGBA?
    private var texts: [String?] = [nil, nil, nil, nil]

    public init(_ text: String, at position: Position = .before, alignment: Alignment = .automatic, overhang: Overhang = .automatic, sizeFactor: Float = 0.5) {
        self.alignment = alignment; self.overhang = overhang; self.sizeFactor = sizeFactor
        self[position] = text
    }
    public subscript(_ position: Position) -> String? {
        get { texts[Int(position.rawValue)] }
        set { texts[Int(position.rawValue)] = newValue }
    }
}

/// Decides how much room U+FFFC, the object replacement character, gets, so that something else can be drawn there.
public struct RunDelegate: Sendable {
    private let measure: @Sendable () -> InlineBox
    /// Yours to use, to recognize what belongs here.
    public let identifier: Int
    /// `measure` is asked each time the text is laid out.
    public init(identifier: Int = 0, measure: @escaping @Sendable () -> InlineBox) { self.identifier = identifier; self.measure = measure }
    public init(_ box: InlineBox, identifier: Int = 0) { self.init(identifier: identifier) { box } }
    public var box: InlineBox { measure() }
}

/// How a stretch of text looks. Everything has a usual value, so set only what matters:
///
///     var a = TextAttributes(font)
///     a.foregroundColor = [1, 0, 0, 1]
///     a.underline = .single
public struct TextAttributes: Sendable {
    public var font: Font
    public var foregroundColor: RGBA?
    public var backgroundColor: RGBA?
    /// Extra room after each character. It keeps letters from forming ligatures.
    public var tracking: Float = 0
    /// Whether pairs of letters move closer together where the font says so.
    public var isKerned = true
    public enum Ligatures: UInt8, Sendable { case none, standard, all }
    public var ligatures = Ligatures.standard
    public var features: [FontFeature] = []
    public var language = LanguageTag.none
    /// Added to each space.
    public var wordSpacing: Float = 0
    public var baselineOffset: Float = 0
    /// 1 for superscript, -1 for subscript.
    public var superscript = 0
    /// In percent of the font size. Negative values fill the letters as well.
    public var strokeWidth: Float = 0
    public var strokeColor: RGBA?
    public var underline: UnderlineStyle?
    public var underlineColor: RGBA?
    /// Whether underlines leave gaps where letters reach below them.
    public var skipsInk = true
    public var overline: UnderlineStyle?
    public var overlineColor: RGBA?
    public var strikethrough: UnderlineStyle?
    public var strikethroughColor: RGBA?
    /// How characters stand in vertical lines.
    public var orientation: TextOrientation = .mixed
    /// Turns characters about on their line. `nil` leaves it to `orientation` in vertical lines.
    public var gravity: TextGravity?
    /// Sets up to this many characters side by side across a vertical line.
    public var horizontalInVertical = 0
    public var directions: [WritingDirection] = []
    /// Shows the text in capital or small letters without changing it.
    public var letterCase: LetterCase?
    /// Capitals of another size or shape. Fonts that have none get them made up.
    public var capitals = Capitals.normal
    /// Whether words divided at the end of a line get a hyphen there.
    public var insertsHyphens = true
    /// Never ends a line inside this text.
    public var isUnbreakable = false
    /// Makes all of this text count as one word or sentence.
    public var unit: TextUnit?
    /// Marks characters that can't be seen otherwise.
    public var shows: InvisibleCharacters = []
    /// Draws a box with the number of each character that no font has.
    public var showsMissingCharacters = false
    /// The room that lines with this text take at least.
    public var lineHeight = LineHeight.natural
    /// Draws this glyph instead of the text.
    public var glyph: GlyphID?
    public var ruby: RubyAnnotation?
    public var delegate: RunDelegate?
    /// Yours to use.
    public var tag = 0

    public init(_ font: Font, color: RGBA? = nil) { self.font = font; foregroundColor = color }

    /// Whether text in both is laid out alike. Says no if that takes long to find out.
    func isAlike(_ o: borrowing TextAttributes) -> Bool {
        font.parts === o.font.parts && tag == o.tag && tracking == o.tracking && isKerned == o.isKerned && ligatures == o.ligatures && features == o.features && language == o.language
            && wordSpacing == o.wordSpacing && baselineOffset == o.baselineOffset && superscript == o.superscript && orientation == o.orientation && gravity == o.gravity
            && horizontalInVertical == 0 && o.horizontalInVertical == 0 && directions.isEmpty && o.directions.isEmpty && letterCase == nil && o.letterCase == nil && capitals == o.capitals
            && insertsHyphens == o.insertsHyphens && isUnbreakable == o.isUnbreakable && unit == nil && o.unit == nil && glyph == o.glyph && ruby == nil && o.ruby == nil && delegate == nil && o.delegate == nil
    }

    /// The size that text is drawn at, and how far it is raised.
    var placement: (size: Float, offset: Float) {
        if superscript == 0 { return (font.size, baselineOffset) }
        let m = font.face.metrics, k = font.size / m.unitsPerEm, isUp = superscript > 0
        var size = font.size, offset = baselineOffset
        for _ in 0..<min(abs(superscript), 3) {
            offset += (isUp ? m.superscriptOffset : -m.subscriptOffset) * k * size / font.size
            size *= (isUp ? m.superscriptSize : m.subscriptSize) / m.unitsPerEm
        }
        return (size, offset)
    }

    func style(_ tag: Int) -> TextStyle {
        let (size, offset) = placement
        var all: [FontFeature] = []
        if ligatures == .none { all.append(FontFeature(.liga, 0)); all.append(FontFeature(.clig, 0)) }
        if ligatures == .all { all.append(FontFeature(Tag("dlig"))) }
        if !isKerned { all.append(FontFeature(.kern, 0)) }
        if all.isEmpty, font.features.isEmpty { all = features } else { all += font.features; all += features }
        var s = TextStyle(font.cascade, size: size, features: all, language: language, letterSpacing: tracking,
                          wordSpacing: wordSpacing, baselineOffset: offset, tag: tag)
        s.glyph = glyph
        s.directions = directions
        s.orientation = orientation; s.gravity = gravity
        s.isHorizontalInVertical = horizontalInVertical > 0
        s.isUnbreakable = ruby != nil || isUnbreakable
        s.letterCase = letterCase; s.capitals = capitals != .normal ? capitals : font.descriptor.capitals
        s.insertsHyphens = insertsHyphens; s.unit = unit
        return s
    }
}

/// Text with attributes. Positions are offsets into its UTF-8 bytes.
///
///     var text = AttributedText("Hello, ", TextAttributes(regular))
///     text.append("world", TextAttributes(bold))
public struct AttributedText: Sendable {
    public private(set) var utf8: [UInt8] = []
    /// Where attributes change.
    private var starts = Self.onlyStart
    private var values: [TextAttributes] = []
    private var paragraphStarts = Self.onlyStart
    private static let onlyStart = [0]
    private var paragraphValues: [ParagraphStyle]

    public init(_ text: String = "", _ attributes: TextAttributes, paragraph: ParagraphStyle = ParagraphStyle()) {
        paragraphValues = [paragraph]; values = [attributes]
        utf8 = Array(text.utf8)
    }

    /// Reads text with attributes written into it, as `StyledText` does.
    public init(markup: String, _ attributes: TextAttributes, paragraph: ParagraphStyle = ParagraphStyle(), _ change: (MarkupElement, inout TextAttributes) -> Void) throws(MarkupError) {
        self.init("", attributes, paragraph: paragraph)
        try MarkupElement.read(markup, attributes, change) { append($0, $1) }
    }

    public var count: Int { utf8.count }
    public var string: String { String(decoding: utf8, as: UTF8.self) }

    public mutating func append(_ text: String, _ attributes: TextAttributes? = nil) {
        if let attributes {
            if starts[starts.count &- 1] == count { values[values.count &- 1] = attributes } else { starts.append(count); values.append(attributes) }
        }
        utf8.append(contentsOf: text.utf8)
    }
    /// Adds room for something that isn't text.
    public mutating func append(_ delegate: RunDelegate) {
        let before = values[values.count &- 1]
        var a = before
        a.delegate = delegate
        append("\u{FFFC}", a)
        starts.append(count); values.append(before)
    }
    public mutating func append(_ other: AttributedText) {
        let base = count
        utf8.append(contentsOf: other.utf8)
        for (i, s) in other.starts.enumerated() {
            if starts[starts.count &- 1] == s &+ base { values[values.count &- 1] = other.values[i] } else { starts.append(s &+ base); values.append(other.values[i]) }
        }
        for (i, s) in other.paragraphStarts.enumerated() {
            if paragraphStarts[paragraphStarts.count &- 1] == s &+ base { paragraphValues[paragraphStarts.count &- 1] = other.paragraphValues[i] }
            else { paragraphStarts.append(s &+ base); paragraphValues.append(other.paragraphValues[i]) }
        }
    }

    private static func index(_ starts: [Int], _ offset: Int) -> Int {
        var lo = 0, hi = starts.count
        while hi &- lo > 1 { let mid = (lo &+ hi) / 2; if starts[mid] <= offset { lo = mid } else { hi = mid } }
        return lo
    }

    func attributeIndex(at offset: Int) -> Int { Self.index(starts, offset) }
    func font(at offset: Int) -> Font { values[Self.index(starts, offset)].font }
    /// How it looks, if that is the same everywhere.
    var onlyLook: (attributes: [TextAttributes], paragraph: ParagraphStyle)? { values.count == 1 && paragraphValues.count == 1 ? (values, paragraphValues[0]) : nil }
    var hasLists: Bool { paragraphValues.contains { $0.list != nil } }
    /// The attributes at a byte offset, and how far they reach.
    public func attributes(at offset: Int) -> (attributes: TextAttributes, range: Range<Int>) {
        let i = Self.index(starts, offset)
        return (values[i], starts[i]..<(i &+ 1 < starts.count ? starts[i &+ 1] : count))
    }
    public func paragraphStyle(at offset: Int) -> ParagraphStyle { paragraphValues[Self.index(paragraphStarts, offset)] }

    private static func update<V>(_ starts: inout [Int], _ values: inout [V], _ range: Range<Int>, end: Int, _ change: (inout V) -> Void) {
        func split(_ at: Int) -> Int {
            let i = index(starts, at)
            if starts[i] == at { return i }
            starts.insert(at, at: i &+ 1); values.insert(values[i], at: i &+ 1)
            return i &+ 1
        }
        guard !range.isEmpty else { return }
        let first = split(range.lowerBound), last = range.upperBound < end ? split(range.upperBound) : starts.count
        for i in first..<last { change(&values[i]) }
    }
    /// Changes how part of the text looks.
    public mutating func update(_ range: Range<Int>, _ change: (inout TextAttributes) -> Void) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        Self.update(&starts, &values, range, end: count, change)
    }
    /// Changes the paragraphs that start in `range`.
    public mutating func updateParagraphs(_ range: Range<Int>, _ change: (inout ParagraphStyle) -> Void) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        Self.update(&paragraphStarts, &paragraphValues, range, end: count, change)
    }

    /// Part of the text with its attributes.
    public subscript(_ range: Range<Int>) -> AttributedText {
        var out = self
        out.utf8 = Array(utf8[range])
        out.starts = []; out.values = []; out.paragraphStarts = []; out.paragraphValues = []
        for i in Self.index(starts, range.lowerBound)..<starts.count where starts[i] < range.upperBound || out.starts.isEmpty { out.starts.append(max(0, starts[i] &- range.lowerBound)); out.values.append(values[i]) }
        for i in Self.index(paragraphStarts, range.lowerBound)..<paragraphStarts.count where paragraphStarts[i] < range.upperBound || out.paragraphStarts.isEmpty {
            out.paragraphStarts.append(max(0, paragraphStarts[i] &- range.lowerBound)); out.paragraphValues.append(paragraphValues[i])
        }
        return out
    }

    /// What layout needs to know, and the attributes that its tags stand for.
    func styled(vertical: Bool = false) -> (text: StyledText, attributes: [TextAttributes], rubies: [(range: Range<Int>, tag: Int)]) {
        var rubies: [(range: Range<Int>, tag: Int)] = []
        var text: StyledText?
        for i in values.indices {
            let range = starts[i]..<(i &+ 1 < starts.count ? starts[i &+ 1] : count)
            var style = values[i].style(i)
            if vertical, values[i].horizontalInVertical > 0 {
                // Only short stretches fit across the line.
                var n = 0
                for k in range where utf8[k] & 0xC0 != 0x80 { n &+= 1 }
                style.isHorizontalInVertical = n <= values[i].horizontalInVertical
            }
            if let d = values[i].delegate { style.box = d.box }
            // The first is for all of the text, until others come.
            if i == 0 { text = StyledText(utf8: utf8, style, paragraphs: paragraphValues) } else { text?.restyle(range) { $0 = style } }
            if values[i].ruby != nil, !range.isEmpty { rubies.append((range, i)) }
        }
        for i in 1..<max(1, paragraphValues.count) {
            text?.restyleParagraphs(paragraphStarts[i]..<(i &+ 1 < paragraphStarts.count ? paragraphStarts[i &+ 1] : count)) { $0 = paragraphValues[i] }
        }
        return (text!, values, rubies)
    }
}
