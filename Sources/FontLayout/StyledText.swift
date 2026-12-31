// FontLayout/StyledText.swift
// Text and how it should look.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// The distance from one baseline to the next.
public enum LineHeight: Equatable, Sendable {
    /// What the fonts recommend.
    case natural
    /// A multiple of the text size.
    case multiple(Float)
    case fixed(Float)
}

/// Room for something in the text that isn't text, such as an image.
public struct InlineBox: Equatable, Sendable {
    public var width: Float
    public var ascent: Float
    public var descent: Float
    public init(width: Float, ascent: Float, descent: Float = 0) {
        self.width = width; self.ascent = ascent; self.descent = descent
    }
}

public struct TextStyle: Sendable {
    public var fonts: FontCascade
    public var size: Float
    public var features: [FontFeature]
    /// BCP 47, e.g. `ja` or `sr-Latn`. Picks regional letter shapes.
    public var language: LanguageTag
    /// Added after each character, except in joined scripts.
    public var letterSpacing: Float
    /// Added to each space.
    public var wordSpacing: Float
    /// Raises text above the baseline.
    public var baselineOffset: Float
    public var lineHeight: LineHeight
    /// Draws all text of this style with this one glyph.
    public var glyph: GlyphID?
    /// Makes text run in directions that its characters don't ask for, the outermost first.
    public var directions: [WritingDirection] = []
    /// How characters stand in vertical lines.
    public var orientation: TextOrientation = .mixed
    /// Turns characters about on their line, whichever way that runs. `nil` leaves it to the layout and `orientation`.
    public var gravity: TextGravity?
    /// Sets a few characters side by side across a vertical line, as is usual for numbers of two digits.
    public var isHorizontalInVertical = false
    /// Never ends a line inside this text.
    public var isUnbreakable = false
    /// Shows the text in capital or small letters. The text itself, and all positions in it, stay as they are.
    public var letterCase: LetterCase?
    /// Capitals of another size or shape. Fonts that have none get them made up.
    public var capitals = Capitals.normal
    /// Whether words divided at the end of a line get a hyphen there.
    public var insertsHyphens = true
    /// Makes all of this text count as one word or sentence, for moving about in it and for selecting.
    public var unit: TextUnit?
    /// Room around the text. Only that before and after it moves other text.
    public var padding = InlinePadding()
    /// Yours to use, for instance as an index into a list of colours. Text that differs only here is shaped as one.
    public var tag: Int
    package var box: InlineBox?
    /// The size that lines are made for, if letters are smaller.
    var lineSize: Float?

    public init(
        _ fonts: FontCascade, size: Float = 16, features: [FontFeature] = [], language: LanguageTag = .none,
        letterSpacing: Float = 0, wordSpacing: Float = 0, baselineOffset: Float = 0, lineHeight: LineHeight = .natural,
        tag: Int = 0
    ) {
        self.fonts = fonts; self.size = size; self.features = features; self.language = language
        self.letterSpacing = letterSpacing; self.wordSpacing = wordSpacing; self.baselineOffset = baselineOffset
        self.lineHeight = lineHeight; self.tag = tag
    }
    public init(_ font: TextFont, size: Float = 16, tag: Int = 0) { self.init(FontCascade(font), size: size, tag: tag) }

    /// Whether text in this style stays apart from what is around it.
    var isWhole: Bool { glyph != nil || isHorizontalInVertical || isUnbreakable }

    /// Whether letters may join and kern across the border between two styles.
    func shapesLike(_ other: TextStyle) -> Bool { !isWhole && !other.isWhole && box == nil && other.box == nil && padding == other.padding && isAlike(other) }
    func isSame(as other: TextStyle) -> Bool {
        tag == other.tag && box == other.box && glyph == other.glyph && isHorizontalInVertical == other.isHorizontalInVertical && isUnbreakable == other.isUnbreakable && insertsHyphens == other.insertsHyphens
            && unit == other.unit && padding == other.padding && isAlike(other)
    }
    private func isAlike(_ other: TextStyle) -> Bool {
        size == other.size && fonts.isSame(as: other.fonts) && letterSpacing == other.letterSpacing && wordSpacing == other.wordSpacing && baselineOffset == other.baselineOffset
            && lineHeight == other.lineHeight && language == other.language && orientation == other.orientation && gravity == other.gravity && features == other.features && directions == other.directions
            && letterCase == other.letterCase && capitals == other.capitals && lineSize == other.lineSize
    }
}

/// What to do about the direction of a stretch of text, regardless of what it is in.
public enum WritingDirection: UInt8, Sendable {
    /// Text is set apart as if it were a paragraph of that direction.
    case leftToRight, rightToLeft
    /// All of its characters run in that direction, whatever they are.
    case leftToRightOverride, rightToLeftOverride
}

public enum TextAlignment: UInt8, Sendable, BitwiseCopyable {
    /// Where lines start: left in left-to-right paragraphs.
    case start, end
    case left, right, center
    /// Both sides even, except for the last line.
    case justified
}

public struct TabStop: Equatable, Sendable {
    public enum Alignment: UInt8, Sendable { case start, end, center, decimal }
    /// From the start of the line.
    public var position: Float
    public var alignment: Alignment
    /// The character that decimal tabs line up at. By default it is whatever is usual: a point, a comma or the Arabic one.
    public var decimalPoint: Unicode.Scalar?
    public init(at position: Float, _ alignment: Alignment = .start) { self.position = position; self.alignment = alignment }
}

/// How characters stand in vertical lines.
public enum TextOrientation: UInt8, Sendable {
    /// Each script the way it usually does: Chinese upright, Latin on its side.
    case mixed
    /// All of them.
    case upright
    /// None of them: horizontal text, turned as a whole.
    case sideways
    /// Like `mixed`, but turned text always runs down the line, for which Arabic and Hebrew stand the other way round.
    case alongLine
}

/// The side of its line that the foot of a character is on, for a reader to whom the line runs to the right.
///
/// Characters with their foot in the east stand upright once the line has been turned to run down, and those with their
/// foot in the west once it has been turned to run up.
public enum TextGravity: UInt8, Sendable, BitwiseCopyable {
    case south, west, north, east
    /// Whether characters stand one on top of another.
    var isAcross: Bool { self == .east || self == .west }
}

/// How a glyph is turned about its origin, seen with y pointing down.
public enum QuarterTurn: UInt8, Sendable {
    case none, clockwise, half, counterclockwise
    package init(_ gravity: TextGravity, vertical: Bool) { self = Self(rawValue: (gravity.rawValue &+ (vertical ? 1 : 0)) & 3)! }

    /// Takes a glyph, with y up, to where it is drawn, with y down.
    public func transform(scale k: Float = 1, dx: Float = 0, dy: Float = 0) -> AffineTransform2D {
        switch self {
        case .none: AffineTransform2D(xx: k, yx: 0, xy: 0, yy: -k, dx: dx, dy: dy)
        case .clockwise: AffineTransform2D(xx: 0, yx: k, xy: k, yy: 0, dx: dx, dy: dy)
        case .half: AffineTransform2D(xx: -k, yx: 0, xy: 0, yy: k, dx: dx, dy: dy)
        case .counterclockwise: AffineTransform2D(xx: 0, yx: -k, xy: -k, yy: 0, dx: dx, dy: dy)
        }
    }
}

extension TextStyle {
    /// Which way a character stands in lines that by themselves have it with its foot in `base`.
    func gravity(of c: UInt32, _ script: Script, in base: TextGravity) -> TextGravity {
        let wanted = gravity ?? base
        guard wanted.isAcross, !isHorizontalInVertical, orientation != .upright else { return wanted }
        if orientation == .sideways { return .south }
        if ShapingProperties(c).verticalOrientation != .rotated { return wanted }
        let turns: Bool
        if orientation == .alongLine { turns = script.horizontalDirection == .rightToLeft }
        else {
            switch script {
            case .bopomofo, .han, .hangul, .hiragana, .katakana, .mongolian, .yi, .samaritan: turns = false
            case .ogham: turns = true
            default: return .south
            }
        }
        return (wanted == .east) != turns ? .south : .north
    }
}

public enum LineWrapping: UInt8, Sendable, BitwiseCopyable {
    /// Fills each line before starting the next.
    case greedy
    /// Looks at the whole paragraph to make lines as even as possible.
    case optimal
    /// Makes all lines about the same length, which suits headings.
    case balanced
    /// Fills lines up to the last character that fits, without regard to words.
    case characters
    /// Only where the text itself says so.
    case none
}

public struct ParagraphStyle: Equatable, Sendable {
    public var alignment: TextAlignment = .start
    /// `.invalid` takes the direction from the first letter that has one.
    public var direction: Direction = .invalid
    public var wrapping: LineWrapping = .greedy
    public var lineBreaking = LineBreakOptions()
    /// Breaks Chinese and Japanese lines between phrases rather than anywhere, as suits headings and short texts.
    public var keepsPhrases = false
    /// What stands a little outside of the lines, so that their ends look straight. It suits headings most. Lines are broken as if nothing did.
    public var opticalEdges: OpticalEdges = []
    /// Divide words at the ends of lines, each by the first of these for its language. Text that doesn't say what language it is
    /// in goes by the first of all. Soft hyphens work without.
    public var hyphenators: [Hyphenator] = []
    /// Fills justified Arabic lines by making the connections between letters longer (kashida) before the spaces wider.
    /// It suits typefaces in the Naskh and Kufi styles, not those in Nastaliq.
    public var stretchesArabic = false
    /// Breaks words that don't fit on a line by themselves.
    public var breaksLongWords = true
    public var firstLineIndent: Float = 0
    public var startIndent: Float = 0
    /// From where lines end. A negative value is counted from where they start, and so says how far they may reach.
    public var endIndent: Float = 0
    /// Makes the paragraph an item of a list, with a bullet or a number before it.
    public var list: ListMarker?
    /// Paragraphs with the same number that follow each other belong together: only `groupSpacing` is between them. 0 is no group.
    public var group = 0
    public var groupSpacing: Float = 0
    /// Whether justified paragraphs make their last line as wide as the others.
    public var justifiesLastLine = false
    /// Makes lines this many times as high as they would be; 0 leaves them alone.
    public var lineHeightMultiple: Float = 0
    public var minimumLineHeight: Float = 0
    /// 0 means no limit.
    public var maximumLineHeight: Float = 0
    /// Added below each line.
    public var lineSpacing: Float = 0
    /// Limits for the space between lines, `lineSpacing` included.
    public var minimumLineSpacing: Float = 0
    public var maximumLineSpacing: Float = .infinity
    /// What to leave out where text doesn't fit. `TextLayout` has an option of its own for this.
    public var truncation = TextTruncation.none
    public var spacingBefore: Float = 0
    public var spacingAfter: Float = 0
    /// Sorted by position. Beyond the last, stops repeat every `tabInterval`.
    public var tabStops: [TabStop] = []
    public var tabInterval: Float = 48
    public init() {}
    /// What becomes of a line's height. Limits take from both sides, the multiple adds above.
    package func lineHeight(_ ascent: Float, _ descent: Float, inWholePoints: Bool = false) -> (ascent: Float, descent: Float) {
        var up = ascent, height = ascent + descent
        if lineHeightMultiple > 0 { up += (lineHeightMultiple - 1) * height; height *= lineHeightMultiple }
        var wanted = max(height, minimumLineHeight)
        if maximumLineHeight > 0 { wanted = min(wanted, maximumLineHeight) }
        let half = (wanted - height) / 2
        up += inWholePoints ? (half - 0.5).rounded(.up) : half
        return (up, wanted - up)
    }
    /// The distance from where lines start, with room for the marker of a list.
    package var fullStartIndent: Float { startIndent + (list?.indentation ?? 0) }
    /// The distance from where lines of a given width end.
    package func endIndent(in width: Float) -> Float { Self.endIndent(endIndent, in: width) }
    static func endIndent(_ indent: Float, in width: Float) -> Float { indent >= 0 ? indent : max(0, width + indent) }
    public init(_ alignment: TextAlignment, wrapping: LineWrapping = .greedy) { self.alignment = alignment; self.wrapping = wrapping }
}

/// Values that each hold from one position to the next.
private let onlyStart = [0]
struct Runs<Value: Sendable>: Sendable {
    /// Sorted; the first starts at 0. Most texts share the one that says no more than that.
    private(set) var starts = onlyStart
    private(set) var values: [Value]

    init(_ v: Value) { values = [v] }
    /// The first of some values, without a copy if there are no others.
    init(firstOf all: [Value]) { values = all.count == 1 ? all : [all[0]] }

    func index(at position: Int) -> Int {
        var lo = 0, hi = starts.count
        while hi &- lo > 1 {
            let mid = (lo &+ hi) / 2
            if starts[mid] <= position { lo = mid } else { hi = mid }
        }
        return lo
    }

    mutating func append(_ v: Value, at start: Int) {
        if starts[starts.count &- 1] == start { values[values.count &- 1] = v } else { starts.append(start); values.append(v) }
    }

    /// Makes sure that a run starts at `position`.
    private mutating func split(at position: Int) -> Int {
        let i = index(at: position)
        if starts[i] == position { return i }
        starts.insert(position, at: i &+ 1)
        values.insert(values[i], at: i &+ 1)
        return i &+ 1
    }

    mutating func update(_ range: Range<Int>, end: Int, _ change: (inout Value) -> Void) {
        guard !range.isEmpty else { return }
        let first = split(at: range.lowerBound)
        let last = range.upperBound < end ? split(at: range.upperBound) : starts.count
        for i in first..<last { change(&values[i]) }
    }

    /// Changes the value for what may come after the end.
    mutating func updateEnd(_ end: Int, _ change: (inout Value) -> Void) { change(&values[split(at: end)]) }

    /// Follows a replacement in the text. New text looks like what it replaces, or like what comes before it. Paragraphs keep their
    /// looks when text is added at their start, and also when the last of them loses all of its text.
    mutating func replace(_ range: Range<Int>, count: Int, end: Int, areParagraphs: Bool = false) {
        let growth = count &- range.count
        if range.lowerBound == 0, range.upperBound == end { starts = [0]; values = [values[0]]; return }
        if !range.isEmpty {
            let own = index(at: range.lowerBound), isInside = starts[own] < range.lowerBound, next = own &+ 1 < starts.count ? starts[own &+ 1] : end
            if range.upperBound <= next, count > 0 || isInside || range.upperBound < next || areParagraphs && next == end {
                // Within one run, which stays one.
                for i in own &+ 1..<max(starts.count, own &+ 1) { starts[i] &+= growth }
                return
            }
            let first = split(at: range.lowerBound)
            let last = range.upperBound < end ? split(at: range.upperBound) : starts.count
            if areParagraphs, !isInside, last == starts.count { starts.removeSubrange(first &+ 1..<last); values.removeSubrange(first &+ 1..<last); return }
            if count == 0, first > 0 || last < starts.count {
                starts.removeSubrange(first..<last); values.removeSubrange(first..<last)
                for i in first..<starts.count { starts[i] &+= growth }
            } else {
                starts.removeSubrange(first &+ 1..<last); values.removeSubrange(first &+ 1..<last)
                for i in (first &+ 1)..<starts.count { starts[i] &+= growth }
                // The new text looks like what is before it.
                if isInside { starts.remove(at: first); values.remove(at: first) }
            }
        } else {
            for i in starts.indices where (areParagraphs ? starts[i] > range.lowerBound : starts[i] >= range.lowerBound && starts[i] > 0) { starts[i] &+= growth }
        }
        if starts.isEmpty || starts[0] != 0 { starts[0] = 0 }
    }

    /// Gives values to a range, those that `other` has from its start on. Neighbours that are the same become one run.
    mutating func set(_ range: Range<Int>, to other: Runs, end: Int, isSame: (Value, Value) -> Bool) {
        guard !range.isEmpty else { return }
        let first = split(at: range.lowerBound), last = range.upperBound < end ? split(at: range.upperBound) : starts.count
        let n = other.index(at: range.count &- 1) &+ 1
        starts.replaceSubrange(first..<last, with: other.starts[..<n].map { $0 &+ range.lowerBound })
        values.replaceSubrange(first..<last, with: other.values[..<n])
        for i in stride(from: min(first &+ n, starts.count &- 1), to: max(first, 1) &- 1, by: -1) where isSame(values[i], values[i &- 1]) {
            starts.remove(at: i); values.remove(at: i)
        }
    }

    subscript(range: Range<Int>) -> Runs {
        let a = index(at: range.lowerBound), b = max(a, index(at: max(range.lowerBound, range.upperBound &- 1)))
        var out = self
        out.starts = starts[a...b].map { max(0, $0 &- range.lowerBound) }
        out.values = Array(values[a...b])
        return out
    }
}

/// What was changed in a text, for layouts to follow.
public struct TextChange: Equatable, Hashable, Sendable {
    /// Where, in bytes of the text before the change.
    public var range: Range<Int>
    /// How many bytes there are now instead.
    public var count: Int
    public init(_ range: Range<Int>, count: Int) { self.range = range; self.count = count }

    /// This change and a later one as one.
    public func followed(by next: TextChange) -> TextChange {
        let growth = count &- range.count, end = range.lowerBound &+ count
        let first = min(range.lowerBound, next.range.lowerBound)
        // The end of both, in the text between them.
        let last = max(end, next.range.upperBound)
        return TextChange(first..<last &- growth, count: last &- first &+ next.count &- next.range.count)
    }
}

/// UTF-8 text whose parts have styles. Positions are byte offsets.
public struct StyledText: Sendable {
    public private(set) var utf8: [UInt8]
    var styles: Runs<TextStyle>
    var paragraphs: Runs<ParagraphStyle>
    /// Whether any style has ever had directions.
    private(set) var hasDirections: Bool

    public init(_ text: String = "", _ style: TextStyle, paragraph: ParagraphStyle = ParagraphStyle()) {
        utf8 = Array(text.utf8)
        styles = Runs(style)
        paragraphs = Runs(paragraph)
        hasDirections = !style.directions.isEmpty
    }

    /// All of it looks like the first of `paragraphs`.
    package init(utf8: [UInt8], _ style: TextStyle, paragraphs all: [ParagraphStyle]) {
        self.utf8 = utf8
        styles = Runs(style); paragraphs = Runs(firstOf: all)
        hasDirections = !style.directions.isEmpty
    }

    public var count: Int { utf8.count }
    /// Another text that looks the same.
    package mutating func setText(_ new: [UInt8]) { precondition(styles.values.count == 1 && paragraphs.values.count == 1); utf8 = new }

    /// Adds text, looking like the text before it unless it brings its own style.
    public mutating func append(_ text: String, _ style: TextStyle? = nil) {
        if let style {
            styles.append(style, at: utf8.count)
            if !style.directions.isEmpty { hasDirections = true }
        } else { endBox() }
        utf8.append(contentsOf: text.utf8)
    }

    /// Adds room for something that isn't text.
    public mutating func append(_ box: InlineBox) {
        var style = styles.values[styles.values.count &- 1]
        style.box = box
        styles.append(style, at: utf8.count)
        utf8.append(contentsOf: [0xEF, 0xBF, 0xBC]) // U+FFFC
    }

    private mutating func endBox() {
        var last = styles.values[styles.values.count &- 1]
        if last.box != nil { last.box = nil; styles.append(last, at: utf8.count) }
    }

    public func style(at offset: Int) -> TextStyle { styles.values[styles.index(at: offset)] }

    /// Changes how part of the text looks.
    @discardableResult
    public mutating func restyle(_ range: Range<Int>, _ change: (inout TextStyle) -> Void) -> TextChange {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        styles.update(range, end: count) {
            change(&$0)
            if !$0.directions.isEmpty { hasDirections = true }
        }
        return TextChange(range, count: range.count)
    }

    /// Whether there is an empty paragraph at the end, after a line break or because there is no text at all.
    var hasEmptyEnd: Bool {
        guard let c = utf8.last else { return true }
        let n = count
        return c == 0x0A || c == 0x0D || n > 1 && c == 0x85 && utf8[n &- 2] == 0xC2 || n > 2 && c == 0xA9 && utf8[n &- 2] == 0x80 && utf8[n &- 3] == 0xE2
    }

    /// Changes the paragraphs that start in `range`. An empty range at the end stands for the empty paragraph there.
    @discardableResult
    public mutating func restyleParagraphs(_ range: Range<Int>, _ change: (inout ParagraphStyle) -> Void) -> TextChange {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        if range.isEmpty, hasEmptyEnd, range.lowerBound == count { paragraphs.updateEnd(count, change) } else { paragraphs.update(range, end: count, change) }
        return TextChange(range, count: range.count)
    }

    /// Replaces text. The new text looks like the first of what it replaces.
    @discardableResult
    public mutating func replace(_ range: Range<Int>, with text: String) -> TextChange {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        let bytes = Array(text.utf8)
        styles.replace(range, count: bytes.count, end: count)
        paragraphs.replace(range, count: bytes.count, end: count, areParagraphs: true)
        utf8.replaceSubrange(range, with: bytes)
        return TextChange(range, count: bytes.count)
    }

    /// Replaces text by text with its own looks.
    @discardableResult
    public mutating func replace(_ range: Range<Int>, with other: StyledText) -> TextChange {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        styles.replace(range, count: other.count, end: count)
        paragraphs.replace(range, count: other.count, end: count, areParagraphs: true)
        utf8.replaceSubrange(range, with: other.utf8)
        let new = range.lowerBound..<range.lowerBound &+ other.count
        styles.set(new, to: other.styles, end: count) { $0.isSame(as: $1) }
        paragraphs.set(new, to: other.paragraphs, end: count, isSame: ==)
        hasDirections = hasDirections || other.hasDirections
        return TextChange(range, count: other.count)
    }

    /// Part of the text, with its looks.
    public subscript(range: Range<Int>) -> StyledText {
        var out = self
        out.utf8 = Array(utf8[range])
        out.styles = styles[range]
        out.paragraphs = paragraphs[range]
        return out
    }

    /// The text without its looks.
    public var string: String { string(0..<count) }
    /// Part of the text without its looks.
    public func string(_ range: Range<Int>) -> String { String(decoding: utf8[range], as: UTF8.self) }
}
