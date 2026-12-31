// FontLayout/TextLayout.swift
// Text laid out in lines. Coordinates start at the top left and grow right and down; vertical text runs down, with
// lines following each other from right to left.

import FontCore
import FontParser
import FontPhrases
import FontShaper
import FontUnicode

public enum TextTruncation: UInt8, Sendable {
    /// Text beyond the last line is just not shown.
    case none
    case start, middle, end
}

public struct LayoutOptions: Equatable, Sendable {
    /// Lines run down and follow each other from right to left.
    public var isVertical = false
    /// Vertical lines follow each other from left to right, as in Mongolian.
    public var stacksRightward = false
    /// How characters stand on lines that aren't vertical, for a drawing that turns the whole layout: `.west` for lines that will run up,
    /// for instance.
    public var gravity = TextGravity.south
    /// 0 means no limit.
    public var maximumLines = 0
    /// Lines that would reach further down are left out, except for the first. 0 means no limit.
    public var maximumHeight: Float = 0
    /// Takes line breaks in the text for spaces, so that there is only one paragraph.
    public var joinsParagraphs = false
    /// What to leave out when there are too many lines.
    public var truncation: TextTruncation = .none
    /// How to find words in languages that don't separate them.
    public var phrases = PhraseModels.standard
    public init() {}
    var base: TextGravity { isVertical ? .east : gravity }
    package var isLimited: Bool { maximumLines > 0 || maximumHeight > 0 }
}

/// A place in a layout. A long text is millions of points high, where a `Float` could no longer tell one half of a point from the other.
public struct LayoutPoint: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init(_ p: Point2D) { self.init(x: Double(p.x), y: Double(p.y)) }
    public static let zero = LayoutPoint(x: 0, y: 0)
    /// Where it is on something that is drawn on, with the layout's corner at `origin` there and `scale` pixels to a point.
    @inline(__always) public func placed(at origin: LayoutPoint, scale: Float = 1) -> Point2D { Point2D(x: Float(origin.x + x * Double(scale)), y: Float(origin.y + y * Double(scale))) }
}

public struct LayoutRect: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    /// Where it is on something that is drawn on, with the layout's corner at `origin` there and `scale` pixels to a point.
    public func placed(at origin: LayoutPoint = .zero, scale: Float = 1) -> Rect2D {
        let a = LayoutPoint(x: x, y: y).placed(at: origin, scale: scale), b = LayoutPoint(x: maxX, y: maxY).placed(at: origin, scale: scale)
        return Rect2D(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y)
    }
}

/// A stretch of a line whose glyphs lie next to each other in memory and on the line.
struct LineFragment: Sendable {
    enum Kind: UInt8 { case text, tab, box, hyphen, ellipsis }
    /// From the left end of the line's visible text.
    var x = 0.0
    var width: Float
    private var itemNumber: Int32, scalarPlaces: SmallRange, glyphPlaces: SmallRange
    var kind: Kind
    var level: UInt8
    init(kind: Kind, level: UInt8, item: Int, scalars: Range<Int>, glyphs: Range<Int>, width: Float) {
        self.kind = kind; self.level = level; self.width = width
        itemNumber = Int32(truncatingIfNeeded: item); scalarPlaces = SmallRange(scalars); glyphPlaces = SmallRange(glyphs)
    }
    var item: Int { get { Int(itemNumber) } set { itemNumber = Int32(truncatingIfNeeded: newValue) } }
    var scalars: Range<Int> { get { scalarPlaces.range } set { scalarPlaces = SmallRange(newValue) } }
    var glyphs: Range<Int> { get { glyphPlaces.range } set { glyphPlaces = SmallRange(newValue) } }
    var isBackward: Bool { level & 1 == 1 }
}

public struct TextLine: Sendable {
    private var start: Int, length: Int32, paragraphNumber: Int32
    /// Left end of the visible text; its top end in vertical layouts.
    public internal(set) var x = 0.0
    /// Distance of the baseline from the top; in vertical layouts, of the centre line from the right.
    public internal(set) var baseline = 0.0
    /// Length of the visible text.
    public internal(set) var width: Float
    /// Room the line takes above and below its baseline.
    public let ascent: Float
    public let descent: Float
    /// The width before the line was justified.
    let naturalWidth: Float
    /// Added after each expandable glyph.
    var expansion: Float = 0
    private var expandable = SmallRange(0..<0), scalarPlaces: SmallRange, fragmentPlaces: SmallRange, visible: Int32
    public let isRightToLeft: Bool
    /// Whether text was left out here.
    public let isTruncated: Bool

    init(range: Range<Int>, paragraph: Int, isRightToLeft: Bool, isTruncated: Bool, width: Float, ascent: Float, descent: Float, scalars: Range<Int>, visibleEnd: Int, fragments: Range<Int>) {
        start = range.lowerBound; length = Int32(truncatingIfNeeded: range.count); paragraphNumber = Int32(truncatingIfNeeded: paragraph)
        self.width = width; self.ascent = ascent; self.descent = descent; naturalWidth = width
        scalarPlaces = SmallRange(scalars); fragmentPlaces = SmallRange(fragments); visible = Int32(truncatingIfNeeded: visibleEnd)
        self.isRightToLeft = isRightToLeft; self.isTruncated = isTruncated
    }

    /// Bytes of the text that belong to this line, with the white space and separators at its end.
    public internal(set) var range: Range<Int> { get { start..<start &+ Int(length) } set { start = newValue.lowerBound; length = Int32(truncatingIfNeeded: newValue.count) } }
    /// Index into the layout's paragraphs.
    public internal(set) var paragraph: Int { get { Int(paragraphNumber) } set { paragraphNumber = Int32(truncatingIfNeeded: newValue) } }
    public var top: Double { baseline - Double(ascent) }
    public var bottom: Double { baseline + Double(descent) }
    /// Right end of the visible text.
    public var end: Double { x + Double(width) }

    var scalars: Range<Int> { scalarPlaces.range }
    var visibleEnd: Int { Int(visible) }
    var fragments: Range<Int> { get { fragmentPlaces.range } set { fragmentPlaces = SmallRange(newValue) } }
    var expands: Range<Int> { get { expandable.range } set { expandable = SmallRange(newValue) } }
    /// Follows a change of the text before it.
    mutating func move(bytes: Int, paragraphs: Int = 0, fragments n: Int) { start &+= bytes; paragraph &+= paragraphs; fragments = fragments.lowerBound &+ n..<fragments.upperBound &+ n }
    /// Follows when the paragraph loses scalars at its start.
    mutating func move(by n: Int) { scalarPlaces = SmallRange(scalars.lowerBound &- n..<scalars.upperBound &- n); visible &-= Int32(truncatingIfNeeded: n); expands = expands.lowerBound &- n..<expands.upperBound &- n }
}

/// A glyph with its place in the layout.
public struct PlacedGlyph: Sendable {
    public let glyph: GlyphID
    public let font: TextFont
    public let size: Float
    /// Where to put the glyph's origin.
    public let x: Double
    public let y: Double
    /// How to turn the glyph about its origin: a quarter clockwise for Latin in vertical text.
    public let turn: QuarterTurn
    /// Whether it belongs to the bullet or number of a list rather than to the text.
    public let isMarker: Bool
    /// The `tag` of the style the text has here.
    public let tag: Int
    /// Byte offset of the character the glyph stands for.
    public let textOffset: Int
    /// Where its origin is on something that is drawn on, with the layout's corner at `origin` there and `scale` pixels to a point.
    @inline(__always) public func placed(at origin: LayoutPoint, scale: Float = 1) -> Point2D { LayoutPoint(x: x, y: y).placed(at: origin, scale: scale) }
}

/// A place between two characters. At a line break it could be the end of one line or the start of the next.
public struct TextPosition: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var offset: Int
    /// Whether it belongs with the text before it.
    public var isUpstream: Bool
    public init(_ offset: Int, isUpstream: Bool = false) { self.offset = offset; self.isUpstream = isUpstream }
}

public struct TextLayout: Sendable {
    public internal(set) var paragraphs: [FoldedParagraph]
    public internal(set) var lines: [TextLine] = []
    /// Size of all lines together. Alignment happens within the width asked for.
    public private(set) var width: Float = 0
    public private(set) var height = 0.0
    public let options: LayoutOptions
    /// Whether some text didn't fit into the allowed number of lines.
    public private(set) var isTruncated = false
    /// Those that can't be found again from the paragraph alone. See `fragments(of:_:)`.
    var fragments: [LineFragment] = []
    /// The width asked for.
    private(set) var available: Float = .infinity
    /// How many lines there will be for each byte, while they are found.
    private var expected = 0.0
    /// The lines that `patch` made.
    var changedLines = 0..<0
    /// Whether a paragraph was ever in a list.
    private var hasLists = false

    public init(_ text: StyledText, width: Float = .infinity, options: LayoutOptions = LayoutOptions()) {
        var shaper = TextShaper()
        self.init(text, width: width, options: options, shaper: &shaper)
    }

    /// Lays out text with a shaper you keep, which is faster when there is a lot of text.
    public init(_ text: StyledText, width: Float = .infinity, options: LayoutOptions = LayoutOptions(), shaper: inout TextShaper) {
        self.options = options
        paragraphs = []
        available = width
        addParagraphs(of: text, in: 0..<text.count, shaper: &shaper)
        if options.isLimited { resizeAll(to: width, shaper: &shaper) } else { arrange(0..<lines.count, shaper: &shaper) }
    }

    /// The least width at which no word has to be broken, and the width with no line breaks but the text's own.
    public mutating func naturalWidths(shaper: inout TextShaper) -> (minimum: Float, maximum: Float) {
        var least = 0.0, most = 0.0
        for i in paragraphs.indices {
            let indents = Double(paragraphs[i].style.fullStartIndent + max(0, paragraphs[i].style.endIndent))
            let first = Double(paragraphs[i].style.firstLineIndent)
            var start = 0, lineStart = 0, p = paragraphs[i].whole
            for o in p.opportunities {
                least = max(least, shaper.lineWidth(&p, start, o, indent: 0) + indents + (start == 0 ? first : 0))
                start = o.position
                if o.kind == .mandatory || o.kind == .end {
                    most = max(most, shaper.lineWidth(&p, lineStart, o, indent: 0) + indents + (lineStart == 0 ? first : 0))
                    lineStart = o.position
                }
            }
        }
        return (Float(least), Float(most))
    }

    // MARK: - Lines

    /// Finds new lines for another width. The text isn't shaped again.
    public mutating func resize(to available: Float, shaper: inout TextShaper) {
        if options.isLimited { resizeAll(to: available, shaper: &shaper) }
        else { resize(to: available, parts: 1, least: 1, shaper: &shaper) { [$0.newLines($1[0], shaper: &$2)] } }
    }

    /// Lines of some paragraphs, and those paragraphs that remember more than before.
    package struct NewLines: Sendable {
        package init() {}
        fileprivate var lines: [TextLine] = [], fragments: [LineFragment] = [], changed: [(index: Int, paragraph: FoldedParagraph)] = []
        /// How high they are together, with the space before them, and how wide.
        fileprivate var height = 0.0, width: Float = 0, isAligned = false
    }

    /// Finds new lines in up to `count` parts at once. `work` calls `newLines` for each range of paragraphs.
    package mutating func resize(to width: Float, parts count: Int, least: Int, shaper: inout TextShaper, _ work: (TextLayout, [Range<Int>], inout TextShaper) -> [NewLines]) {
        // Memory that is there already is used again. For the parts there is a guess, so that they don't grow bit by bit.
        expected = Double(lines.count) * min(4, max(1, available.isFinite ? Double(available / max(width, 1)) : 1)) / Double(max(paragraphs[paragraphs.count &- 1].range.upperBound, 1))
        available = width
        lines.removeAll(keepingCapacity: true); fragments.removeAll(keepingCapacity: true)
        let bytes = paragraphs[paragraphs.count &- 1].range.upperBound, share = bytes / max(1, min(count, bytes / least)) &+ 1
        var ranges: [Range<Int>] = [], start = 0
        while start < paragraphs.count {
            let end = max(start &+ 1, partitionPoint(paragraphs.count) { paragraphs[$0].start < (ranges.count &+ 1) &* share })
            ranges.append(start..<end)
            start = end
        }
        var parts = work(self, ranges, &shaper)
        height = 0; self.width = 0; isTruncated = false
        lines.reserveCapacity(parts.reduce(0) { $0 &+ $1.lines.count })
        for i in parts.indices {
            for (k, p) in parts[i].changed { paragraphs[k] = p }
            let first = lines.count, by = fragments.count, below = height
            let new = parts[i].lines
            lines.append(addingCapacity: new.count) { out in for k in 0..<new.count { var line = new[k]; line.baseline += below; line.move(bytes: 0, fragments: by); out.append(line) } }
            fragments.append(contentsOf: parts[i].fragments)
            height += parts[i].height; self.width = max(self.width, parts[i].width)
            if !parts[i].isAligned, width != .infinity { align(first..<lines.count, in: width, isBounded: true, shaper: &shaper) }
            parts[i] = NewLines()
        }
        if width == .infinity { align(0..<lines.count, in: self.width, isBounded: false, shaper: &shaper) }
    }

    /// Finds the lines of some paragraphs. Their places are counted from the end of the paragraph before.
    package func newLines(_ range: Range<Int>, shaper: inout TextShaper) -> NewLines {
        var new = TextLayout(empty: options), changed: [(index: Int, paragraph: FoldedParagraph)] = []
        new.available = available
        new.lines.reserveCapacity(Int(Double(paragraphs[range.upperBound &- 1].range.upperBound &- paragraphs[range.lowerBound].start) * expected * 1.06) &+ 16)
        for i in range where !paragraphs[i].addLines(i, room: room(paragraphs[i].places), to: &new.lines, fragments: new.fragments.count) {
            var p = paragraphs[i].whole
            if new.addLines(i, &p, shaper: &shaper) { changed.append((i, FoldedParagraph(p, folds: isLong(shaper), with: &shaper.folder))) }
        }
        var part = NewLines(), y = 0.0, last = -1
        for i in new.lines.indices {
            let k = new.lines[i].paragraph
            if k != last { y += space(before: k); last = k }
            new.lines[i].baseline = y + Double(new.lines[i].ascent)
            y = new.lines[i].bottom
        }
        new.paragraphs = paragraphs
        part.width = new.reach(of: 0..<new.lines.count)
        // Longer connections are new glyphs, and only one thread can add them.
        if available != .infinity, !range.contains(where: { paragraphs[$0].places.stretchesArabic }) {
            for (k, p) in changed { new.paragraphs[k] = p }
            new.align(0..<new.lines.count, in: available, isBounded: true, shaper: &shaper)
            part.isAligned = true
        }
        part.lines = new.lines; part.fragments = new.fragments; part.changed = changed; part.height = y
        return part
    }

    /// The room between the indents, but for that of the first line.
    @inline(__always) private func room(_ style: ParagraphPlaces) -> Double { Double(available) - Double(style.startIndent + style.end(in: available)) }

    /// Shapes part of a text and, unless there is a limit to them, finds its lines.
    private mutating func addParagraphs(of text: StyledText, in part: Range<Int>, shaper: inout TextShaper) {
        // Room for all, so that it isn't found bit by bit.
        var ends = 1
        do { let bytes = text.utf8.span; for i in part where bytes[i] == 10 { ends &+= 1 } }
        paragraphs.reserveCapacity(ends)
        let size = text.styles.values[0].size
        lines.reserveCapacity(ends &+ (available > size ? Int(Float(part.count) * 0.5 * size / min(available, 1e9)) : 0))
        let folds = text.count >= shaper.longText
        var first = paragraphs.count
        shaper.forEachParagraph(of: text, in: part, options) { p, shaper in
            if !folds {
                if !options.isLimited { _ = addLines(paragraphs.count, &p, shaper: &shaper) }
                paragraphs.append(FoldedParagraph(p))
                return
            }
            if shaper.folder.isFull(for: p) { FoldedParagraph.finish(&paragraphs, from: first, &shaper.folder); first = paragraphs.count }
            var folded = FoldedParagraph(folding: p, with: &shaper.folder)
            let i = paragraphs.count
            if !options.isLimited, !folded.addLines(i, room: room(folded.places), to: &lines, fragments: fragments.count, values: shaper.folder.values), addLines(i, &p, shaper: &shaper) {
                folded = FoldedParagraph(folding: p, with: &shaper.folder)
            }
            paragraphs.append(folded)
        }
        FoldedParagraph.finish(&paragraphs, from: first, &shaper.folder)
    }

    /// Whether paragraphs are folded.
    func isLong(_ shaper: borrowing TextShaper) -> Bool { (paragraphs.last?.range.upperBound ?? 0) >= shaper.longText }

    /// Adds the lines of a paragraph by looking at its glyphs. Returns whether it has new ones.
    private mutating func addLines(_ i: Int, _ p: inout Paragraph, shaper: inout TextShaper) -> Bool {
        // Glyphs of lines that are gone pile up.
        var used = 0
        for item in p.items { used = max(used, item.glyphs.upperBound) }
        if p.glyphs.count > 2 &* used &+ 256 { p.glyphs.cut(at: used); p.starts = [:]; p.ends = [:]; p.hyphens = [:] }
        let known = p.glyphs.count, room = room(p.places)
        var start = 0
        for b in shaper.breaks(&p, width: room) {
            let indent = start == 0 ? p.places.firstIndent : 0
            addLine(i, &p, start, b, room: room - Double(indent), indent: indent, truncates: false, shaper: &shaper)
            start = b.position
        }
        return p.glyphs.count != known
    }

    /// Which lines there are depends on all before them.
    private mutating func resizeAll(to available: Float, shaper: inout TextShaper) {
        self.available = available
        lines.removeAll(keepingCapacity: true)
        fragments.removeAll(keepingCapacity: true)
        addLines(options.maximumLines, shaper: &shaper)
        arrange(0..<lines.count, shaper: &shaper)
        let most = Double(options.maximumHeight) + 0.015625
        if options.maximumHeight > 0, height > most {
            let fitting = partitionPoint(lines.count) { lines[$0].bottom <= most }
            if fitting < lines.count, lines.count > 1 {
                lines.removeAll(keepingCapacity: true)
                fragments.removeAll(keepingCapacity: true)
                addLines(max(1, fitting), shaper: &shaper)
                arrange(0..<lines.count, shaper: &shaper)
            }
        }
    }

    /// Breaks paragraphs into at most `limit` lines, whose places aren't known yet.
    private mutating func addLines(_ limit: Int, shaper: inout TextShaper) {
        isTruncated = false
        let limit = limit > 0 ? limit : .max
        for i in paragraphs.indices where !isTruncated {
            var p = paragraphs[i].take()
            let room = room(p.places), breaks = shaper.breaks(&p, width: room, atLeast: limit == .max ? .max : limit &- lines.count &+ 1)
            var start = 0
            for (k, b) in breaks.enumerated() {
                let isLast = lines.count &+ 1 == limit && (k &+ 1 < breaks.count || i &+ 1 < paragraphs.count), indent = k == 0 ? p.places.firstIndent : 0
                addLine(i, &p, start, b, room: room - Double(indent), indent: indent, truncates: isLast && options.truncation != .none, shaper: &shaper)
                start = b.position
                if isLast { isTruncated = true; break }
            }
            paragraphs[i] = FoldedParagraph(p, folds: isLong(shaper), with: &shaper.folder)
        }
    }

    /// Gives all lines their places. Only those in `new` are to be aligned, unless they depend on one another.
    private mutating func arrange(_ new: Range<Int>, instead gone: Float? = nil, shaper: inout TextShaper) {
        for i in new where !hasLists { hasLists = paragraphs[lines[i].paragraph].places.isInList }
        if hasLists { makeMarkers(shaper: &shaper) }
        // After a change, lines before it stay where they are, and so do those after it once one of them does.
        let isChange = gone != nil, first = isChange ? new.lowerBound : 0, before = width
        var y = first > 0 ? lines[first &- 1].bottom : 0, last = first > 0 ? lines[first &- 1].paragraph : -1, isSettled = false
        for i in first..<lines.count {
            let k = lines[i].paragraph
            if k != last { y += space(before: k); last = k }
            if isChange, i >= new.upperBound, lines[i].baseline == y + Double(lines[i].ascent) { isSettled = true; break }
            lines[i].baseline = y + Double(lines[i].ascent)
            y = lines[i].bottom
        }
        if !isSettled {
            // Space that belongs before a paragraph that isn't shown.
            if last >= 0, last &+ 1 < paragraphs.count { y += Double(paragraphs[last].places.after) }
            height = y
        }
        let widest = reach(of: isChange ? new : 0..<lines.count)
        // The widest line of all may be one of those that are gone.
        width = gone.map { widest >= width ? widest : $0 < width ? width : reach(of: 0..<lines.count) } ?? widest
        let isBounded = available != .infinity
        align(isBounded || isChange && width == before ? new : 0..<lines.count, in: isBounded ? available : width, isBounded: isBounded, shaper: &shaper)
    }

    /// The space between a paragraph and the one before.
    private func space(before k: Int) -> Double {
        if k == 0 { return 0 }
        let new = paragraphs[k].places, old = paragraphs[k &- 1].places
        return new.group != 0 && new.group == old.group ? Double(new.groupSpacing) : Double(old.after) + Double(new.before)
    }

    /// How far lines reach, with their indents.
    func reach(of some: Range<Int>) -> Float {
        var widest: Float = 0, last = -1, indents: Float = 0, first: Float = 0
        for i in some {
            let k = lines[i].paragraph
            if k != last { last = k; let p = paragraphs[k].places; indents = p.startIndent + max(0, p.endIndent); first = p.firstIndent }
            widest = max(widest, lines[i].naturalWidth + indents + (lines[i].scalars.lowerBound == 0 ? first : 0))
        }
        return widest
    }

    // MARK: - Changes

    /// Follows a change of the text, which has already been made. Only the paragraphs it touches are laid out again, so that
    /// typing into a long text is as fast as typing into a short one. The result is the same as that of laying out everything.
    public mutating func update(to text: StyledText, _ change: TextChange, shaper: inout TextShaper) {
        let growth = change.count &- change.range.count, old = paragraphs[paragraphs.count &- 1].range.upperBound
        precondition(change.range.lowerBound >= 0 && change.range.upperBound <= old && text.count == old &+ growth, "The change isn't the one made to the text.")
        // Which lines there are depends on all before them, but there are few.
        let isLimited = options.isLimited
        let touched = paragraphIndex(at: change.range.lowerBound)
        let before = isLimited ? 0 : reach(of: lineIndex(ofParagraph: touched)..<lineIndex(ofParagraph: paragraphIndex(at: change.range.upperBound) &+ 1))
        if patch(text, change, shaper: &shaper) {
            if isLimited { resize(to: available, shaper: &shaper) } else { arrange(changedLines, instead: before, shaper: &shaper) }
            return
        }
        // At the start of a paragraph, the separator before it could become another one.
        var first = paragraphIndex(at: change.range.lowerBound)
        if first > 0, paragraphs[first].range.lowerBound == change.range.lowerBound { first &-= 1 }
        var last = paragraphIndex(at: change.range.upperBound)
        // A separator at the very end has an empty paragraph after it, which comes with the one before.
        if paragraphs[last].range.upperBound == old { last = paragraphs.count &- 1 }
        let start = paragraphs[first].range.lowerBound, end = paragraphs[last].range.upperBound &+ growth
        if isLimited {
            for i in last &+ 1..<paragraphs.count { paragraphs[i].start &+= growth }
            var part = TextLayout(empty: options)
            part.addParagraphs(of: text, in: start..<end, shaper: &shaper)
            paragraphs.replaceSubrange(first...last, with: part.paragraphs)
            resize(to: available, shaper: &shaper)
            return
        }
        let part = TextLayout(part: start..<end, of: text, width: available, options: options, shaper: &shaper)

        let firstLine = lineIndex(ofParagraph: first), endLine = lineIndex(ofParagraph: last &+ 1), gone = reach(of: firstLine..<endLine)
        let fragmentsBefore = lines[firstLine].fragments.lowerBound
        let oldFragments = fragmentsBefore..<lines[endLine &- 1].fragments.upperBound
        for i in endLine..<lines.count {
            lines[i].move(bytes: growth, paragraphs: part.paragraphs.count &- (last &- first &+ 1), fragments: part.fragments.count &- oldFragments.count)
        }
        for i in last &+ 1..<paragraphs.count { paragraphs[i].start &+= growth }
        fragments.replaceSubrange(oldFragments, with: part.fragments)
        paragraphs.replaceSubrange(first...last, with: part.paragraphs)
        lines.replaceSubrange(firstLine..<endLine, with: part.lines)
        let new = firstLine..<firstLine &+ part.lines.count
        for i in new { lines[i].move(bytes: 0, paragraphs: first, fragments: fragmentsBefore) }
        arrange(new, instead: gone, shaper: &shaper)
    }

    /// The first line of a paragraph, or the number of lines after the last.
    func lineIndex(ofParagraph k: Int) -> Int {
        return partitionPoint(lines.count) { lines[$0].paragraph < k }
    }

    init(empty options: LayoutOptions) { self.options = options; paragraphs = [] }
    /// Puts the only line where it belongs.
    mutating func finishLine() {
        lines[0].paragraph = 0
        lines[0].baseline = Double(lines[0].ascent)
        width = lines[0].width
        height = Double(lines[0].ascent) + Double(lines[0].descent)
    }

    /// Lines of the paragraphs in part of a text, which starts and ends where paragraphs do. They have no places yet.
    package init(part: Range<Int>, of text: StyledText, width: Float, options: LayoutOptions, shaper: inout TextShaper) {
        self.options = options
        available = width
        paragraphs = []
        addParagraphs(of: text, in: part, shaper: &shaper)
    }

    /// Puts together parts that follow one another. Each of them is gone as soon as it isn't needed.
    package init(joining parts: inout [TextLayout], shaper: inout TextShaper) {
        self.init(empty: parts[0].options)
        available = parts[0].available
        paragraphs.reserveCapacity(parts.reduce(0) { $0 &+ $1.paragraphs.count })
        lines.reserveCapacity(parts.reduce(0) { $0 &+ $1.lines.count })
        fragments.reserveCapacity(parts.reduce(0) { $0 &+ $1.fragments.count })
        for k in parts.indices {
            var part = TextLayout(empty: options)
            swap(&part, &parts[k])
            addLines(part.lines, part.fragments, paragraphs: paragraphs.count)
            paragraphs.append(contentsOf: part.paragraphs)
        }
        arrange(0..<lines.count, shaper: &shaper)
    }

    /// Adds lines of another layout, with their fragments. Numbers of paragraphs grow by `n`.
    private mutating func addLines(_ new: [TextLine], _ parts: [LineFragment], paragraphs n: Int) {
        let first = lines.count, by = fragments.count
        fragments.append(contentsOf: parts)
        lines.append(contentsOf: new)
        if n != 0 || by != 0 { for i in first..<lines.count { lines[i].move(bytes: 0, paragraphs: n, fragments: by) } }
    }

    mutating func addLine(
        _ index: Int, _ p: inout Paragraph, _ start: Int, _ b: BreakOpportunity, room: Double, indent: Float, truncates: Bool,
        mark: LineMark? = nil, keepsFragments: Bool = false, shaper: inout TextShaper
    ) {
        let first = fragments.count
        let visibleEnd = max(start, b.visibleEnd)
        let base: UInt8 = p.isRightToLeft ? 1 : 0
        var end = b.position
        if truncates {
            end = p.text.count
            addTruncated(&p, start, room: room, indent: Double(indent), base: base, mark: mark, shaper: &shaper)
        } else {
            let edges = shaper.edges(&p, start, b.position)
            p.addFragments(start..<b.position, visibleEnd: visibleEnd, indent: Double(indent), base: base, edges: edges, to: &fragments)
            if b.kind == .hyphen {
                let h = shaper.hyphen(&p, at: b.position), k = p.itemIndex(at: b.position &- 1)
                fragments.append(LineFragment(kind: .hyphen, level: p.items[k].level, item: k, scalars: h.scalars, glyphs: h.glyphs,
                                              width: Float(h.width)))
            }
        }

        // Heights, from everything on the line.
        var ascent: Float = 0, descent: Float = 0, highest: UInt8 = 0
        for i in first..<fragments.count {
            let k = fragments[i].item
            ascent = max(ascent, p.items[k].ascent); descent = max(descent, p.items[k].descent)
            highest = max(highest, fragments[i].level)
        }
        if fragments.count == first { (ascent, descent) = p.emptyExtent(at: start) }

        let style = p.style
        if style.lineHeightMultiple > 0 || style.minimumLineHeight > 0 || style.maximumLineHeight > 0 {
            (ascent, descent) = style.lineHeight(ascent, descent)
        }
        descent += max(min(style.lineSpacing, style.maximumLineSpacing), style.minimumLineSpacing)

        // Right-to-left stretches turn around; then everything gets its place.
        if highest > 0 { LineFragment.reorder(&fragments, from: first) }
        var width: Float = 0, trailing: Float = 0, last = visibleEnd
        if truncates { last = end; while last > start, p.text[last &- 1] == 10 || p.text[last &- 1] == 13 || Paragraph.isTrimmed(p.text[last &- 1]) { last &-= 1 } }
        for i in first..<fragments.count {
            let w = fragments[i].width
            if fragments[i].kind == .hyphen || fragments[i].kind == .ellipsis || fragments[i].scalars.lowerBound < last { width += w }
            else { trailing += w }
        }
        LineFragment.place(&fragments, from: first, at: p.isRightToLeft ? -Double(trailing) : 0)
        // Most can be found again when somebody looks at the line.
        if !keepsFragments, !truncates, b.kind != .hyphen, !p.places.stretchesArabic, p.isSafe(start), p.isSafe(b.position) { fragments.removeSubrange(first...) }

        lines.append(TextLine(
            range: p.offsets[start]..<p.offsets[end], paragraph: index, isRightToLeft: p.isRightToLeft, isTruncated: truncates,
            width: width, ascent: ascent, descent: descent, scalars: start..<end, visibleEnd: truncates ? end : visibleEnd, fragments: first..<fragments.count))
    }

    /// Adds the rest of a paragraph to a line, leaving out what doesn't fit.
    private mutating func addTruncated(
        _ p: inout Paragraph, _ start: Int, room: Double, indent: Double, base: UInt8, mark own: LineMark?, shaper: inout TextShaper
    ) {
        let all = p.text.count
        var last = p.contentEnd
        for i in start..<max(start, p.contentEnd) where Paragraph.isControl(p.text[i]) && p.text[i] != 9 { last = i; break }
        guard last > start else {
            if !p.items.isEmpty { addEllipsis(&p, at: start, base: base, shaper: &shaper) }
            return
        }
        let text = p.text
        func visible(_ range: Range<Int>) -> Int {
            var e = range.upperBound
            while e > range.lowerBound, Paragraph.isTrimmed(text[e &- 1]) { e &-= 1 }
            return e
        }
        let k = p.itemIndex(at: start), item = p.items[k]
        let mark: Edge
        switch own {
        case .room(let width): mark = Edge(scalars: start..<start, glyphs: p.glyphs.count..<p.glyphs.count, width: Double(width))
        case .text(let text): mark = shaper.marker(&p, item, text, at: start)
        case nil: mark = shaper.marker(&p, item, p.fonts[item.font].glyph(for: 0x2026) != 0 ? [0x2026] : [0x2E, 0x2E, 0x2E], at: start)
        }
        let budget = room - mark.width

        /// The end of the longest text from `start` that fits.
        func head(_ limit: Double, _ p: inout Paragraph, _ shaper: inout TextShaper) -> Int {
            var best = start, i = start
            while i < last {
                i &+= 1
                while i < last, !p.text.boundary(i).contains(.grapheme) { i &+= 1 }
                let e = visible(start..<i), b = BreakOpportunity(position: i, visibleEnd: e, kind: .emergency)
                if Paragraph.fits(shaper.lineWidth(&p, start, b, indent: indent), limit) { best = i }
                // A letter at the end can be wider than when it joins the next one.
                else if p.pen(e) - p.pen(start) > limit || !p.tabs.isEmpty { break }
            }
            return best
        }
        /// The start of the longest text up to the end that fits.
        func tail(_ limit: Double, from: Int, _ p: inout Paragraph, _ shaper: inout TextShaper) -> Int {
            var best = last, i = last
            let b = BreakOpportunity(position: last, visibleEnd: visible(start..<last), kind: .emergency)
            while i > from {
                i &-= 1
                while i > from, !p.text.boundary(i).contains(.grapheme) { i &-= 1 }
                if Paragraph.fits(shaper.lineWidth(&p, i, b, indent: 0), limit) { best = i }
                else if p.pen(max(i, b.visibleEnd)) - p.pen(i) > limit || !p.tabs.isEmpty { break }
            }
            while best < last, Paragraph.isTrimmed(p.text[best]) { best &+= 1 }
            return best
        }

        var h = start, t = last
        switch options.truncation {
        case .none, .end:
            h = head(budget, &p, &shaper)
        case .start:
            t = tail(budget, from: start, &p, &shaper)
        case .middle:
            h = head(budget / 2, &p, &shaper)
            let b = BreakOpportunity(position: h, visibleEnd: visible(start..<h), kind: .emergency)
            let used = h > start ? shaper.lineWidth(&p, start, b, indent: indent) : 0
            t = tail(budget - used, from: h, &p, &shaper)
        }
        h = visible(start..<h)
        if h > start { let edges = shaper.edges(&p, start, h); p.addFragments(start..<h, visibleEnd: h, indent: indent, base: base, edges: edges, to: &fragments) }
        fragments.append(LineFragment(kind: .ellipsis, level: base, item: p.itemIndex(at: max(start, h &- 1)), scalars: h..<(t < last ? t : all),
                                      glyphs: mark.glyphs, width: Float(mark.width)))
        if t < last { let edges = shaper.edges(&p, t, last); p.addFragments(t..<last, visibleEnd: visible(t..<last), indent: 0, base: base, edges: edges, to: &fragments) }
    }

    private mutating func addEllipsis(_ p: inout Paragraph, at position: Int, base: UInt8, shaper: inout TextShaper) {
        let k = p.itemIndex(at: position)
        let mark = shaper.marker(&p, p.items[k], [0x2026], at: position)
        fragments.append(LineFragment(kind: .ellipsis, level: base, item: k, scalars: position..<p.text.count, glyphs: mark.glyphs,
                                      width: Float(mark.width)))
    }

    // MARK: - Alignment

    private mutating func align(_ range: Range<Int>, in container: Float, isBounded: Bool, shaper: inout TextShaper) {
        var p = Paragraph(ScalarOffsets(start: 0, count: 0), [], isRightToLeft: false, base: .south), known = -1
        for i in range {
            let line = lines[i], style = paragraphs[line.paragraph].places
            let indent = line.scalars.lowerBound == 0 ? style.firstIndent : 0
            let room = container - style.startIndent - style.end(in: container) - indent
            var slack = room - line.width
            var alignment = style.alignment, hang: Float = 0
            if !style.edges.isEmpty, !options.isVertical {
                if known != line.paragraph { p = paragraphs[line.paragraph].whole; known = line.paragraph }
                let h = p.hang(of: line, fragments(of: line, p), style.edges, &shaper)
                hang = h.left; slack += h.left + h.right
            }
            if alignment == .justified {
                // Lines the text itself ends stay as they are.
                let position = line.scalars.upperBound
                if isBounded, !line.isTruncated, slack > 0 {
                    if known != line.paragraph { p = paragraphs[line.paragraph].whole; known = line.paragraph }
                    if position < p.contentEnd && !p.text.boundary(position).contains(.mandatoryLine) || style.justifiesLastLine {
                        if style.stretchesArabic {
                            slack -= stretchArabic(i, by: slack, shaper: &shaper)
                            p = paragraphs[line.paragraph].whole
                        }
                        if justify(i, p, by: slack) { slack = 0 }
                    }
                }
                alignment = .start
            }
            let isRight = line.isRightToLeft
            let left = (isRight ? style.end(in: container) : style.startIndent + indent) - hang
            let x: Float = switch alignment {
            case .left: left
            case .right: left + slack
            case .center: left + slack / 2
            case .end: isRight ? left : left + slack
            case .start, .justified: isRight ? left + slack : left
            }
            lines[i].x = Double(x)
        }
    }

    /// Spreads `slack` over the line's spaces. Returns false when there is no place for it.
    mutating func justify(_ i: Int, _ p: Paragraph, by slack: Float) -> Bool {
        let line = lines[i], fragments = fragments(of: line, p)
        // Text before a tab must stay where the tab stop expects it.
        var from = line.scalars.lowerBound, last = -1
        for f in fragments where f.kind == .tab && f.scalars.lowerBound < line.visibleEnd { from = max(from, f.scalars.upperBound) }
        for f in fragments where f.kind != .tab {
            for g in f.glyphs where p.glyphs.cluster(g) < line.visibleEnd { last = max(last, p.glyphs.cluster(g)) }
            if f.kind == .box, f.scalars.lowerBound < line.visibleEnd { last = max(last, f.scalars.lowerBound) }
        }
        let places = fragments.reduce(0) { $0 &+ p.expandable($1, in: from..<max(from, last)) }
        guard places > 0 else { return false }
        lines[i].width += slack
        lines[i].expansion = slack / Float(places)
        lines[i].expands = from..<max(from, last)
        return true
    }

    /// The stretches of a line from left to right. `p` is the line's paragraph.
    func fragments(of line: TextLine, _ p: borrowing Paragraph) -> [LineFragment] {
        var out = Array(fragments[line.fragments])
        if out.isEmpty {
            // As in `addLine`.
            let start = line.scalars.lowerBound, base: UInt8 = p.isRightToLeft ? 1 : 0
            p.addFragments(line.scalars, visibleEnd: line.visibleEnd, indent: start == 0 ? Double(p.places.firstIndent) : 0, base: base, edges: (nil, nil), to: &out)
            if base > 0 || !p.extras.isEmpty { LineFragment.reorder(&out, from: 0) }
            var trailing: Float = 0
            if p.isRightToLeft { for f in out where f.scalars.lowerBound >= line.visibleEnd { trailing += f.width } }
            LineFragment.place(&out, from: 0, at: p.isRightToLeft ? -Double(trailing) : 0)
        }
        if line.expansion != 0 {
            var moved: Float = 0
            for i in out.indices {
                let more = Float(p.expandable(out[i], in: line.expands)) * line.expansion
                out[i].x += Double(moved); out[i].width += more
                moved += more
            }
        }
        return out
    }

    // MARK: - Glyphs

    /// The advance of a glyph on its line, stretched if the line is justified.
    @inline(__always)
    func advance(_ g: LayoutGlyph, on line: TextLine) -> Float {
        line.expansion != 0 && g.bits & LayoutGlyph.expandable != 0 && line.expands.contains(Int(g.cluster))
            ? g.advance + line.expansion : g.advance
    }

    /// The lines that can be seen in part of the layout, found without looking at the others.
    ///
    /// Letters can reach a little beyond their lines, so take in some room on each side.
    public func lines(in area: LayoutRect) -> Range<Int> {
        let from = !options.isVertical ? area.y : options.stacksRightward ? area.x : height - area.maxX
        let to = from + (options.isVertical ? area.width : area.height)
        let first = partitionPoint(lines.count) { lines[$0].bottom < from }
        return first..<max(first, partitionPoint(lines.count) { lines[$0].top <= to })
    }

    /// Goes over the glyphs to draw, line by line and from left to right.
    public func forEachGlyph(_ body: (PlacedGlyph) -> Void) { forEachGlyph(inLines: 0..<lines.count, body) }
    public func forEachGlyph(inLine index: Int, _ body: (PlacedGlyph) -> Void) { forEachGlyph(inLines: index..<index &+ 1, body) }
    /// Goes over the glyphs of some lines. This is faster than asking for one line after the other.
    public func forEachGlyph(inLines range: Range<Int>, _ body: (PlacedGlyph) -> Void) {
        var i = range.lowerBound
        while i < range.upperBound {
            let k = lines[i].paragraph, p = paragraphs[k].whole
            while i < range.upperBound, lines[i].paragraph == k { forEachGlyph(lines[i], p, body); i &+= 1 }
        }
    }

    private func forEachGlyph(_ line: TextLine, _ p: Paragraph, _ body: (PlacedGlyph) -> Void) {
        if line.scalars.lowerBound == 0, let m = p.marker {
            // On the same baseline.
            let own = m.layout, first = own.lines[0], start = markerStart(line, m), offset = p.offsets.start
            let dx = options.isVertical ? across(line) - own.across(first) : start, dy = options.isVertical ? start : line.baseline - first.baseline
            own.forEachGlyph(inLine: 0) { g in
                body(PlacedGlyph(glyph: g.glyph, font: g.font, size: g.size, x: g.x + dx, y: g.y + dy, turn: g.turn, isMarker: true, tag: g.tag, textOffset: offset))
            }
        }
        let center = across(line)
        for f in fragments(of: line, p) {
            if f.glyphs.isEmpty { continue }
            let item = p.items[f.item]
            let style = p.styles[item.style]
            var pen = line.x + f.x
            let turn = QuarterTurn(item.gravity, vertical: options.isVertical)
            let font = p.fonts[item.font], m = font.metrics, size = p.size(of: item, style)
            // On a centre line, letters sit so that it goes through their middle.
            let half = p.base.isAcross && !item.gravity.isAcross ? (m.ascender + m.descender) * item.scale / 2 : 0
            let raised = style.baselineOffset + (item.gravity == .north ? half : -half)
            let last = p.text.count &- 1
            for g in f.glyphs {
                let glyph = p.glyphs[g]
                let cluster = min(Int(glyph.cluster), max(last, 0))
                let tag = p.styles[p.styleIndex(at: cluster)].tag
                let along = pen + Double(glyph.along), up = Double(raised + glyph.across)
                let x = options.isVertical ? center + up : along, y = options.isVertical ? along : line.baseline - up
                body(PlacedGlyph(glyph: GlyphID(rawValue: glyph.id), font: font, size: size, x: x, y: y, turn: turn, isMarker: false,
                                 tag: tag, textOffset: p.offsets[cluster]))
                pen += Double(advance(glyph, on: line))
            }
        }
    }

    /// Where the inline boxes ended up, with the byte offsets they were added at.
    public func boxes() -> [(offset: Int, frame: LayoutRect)] {
        var result: [(offset: Int, frame: LayoutRect)] = []
        for line in lines {
            if !paragraphs[line.paragraph].hasBoxes { continue }
            let p = paragraphs[line.paragraph].whole
            for f in fragments(of: line, p) where f.kind == .box {
                let style = p.styles[p.items[f.item].style]
                guard let box = style.box else { continue }
                result.append((p.offsets[f.scalars.lowerBound],
                               frame(line, line.x + f.x, Double(f.width), up: box.ascent + style.baselineOffset, down: box.descent - style.baselineOffset)))
            }
        }
        return result
    }

    /// How far the centre of a vertical line is from the left.
    func across(_ line: TextLine) -> Double { options.stacksRightward ? line.top + Double(line.descent) : height - line.baseline }

    /// A rectangle along a line, turned if the layout is vertical.
    func frame(_ line: TextLine, _ x: Double, _ width: Double, up: Float, down: Float) -> LayoutRect {
        let up = Double(up), down = Double(down)
        return options.isVertical
            ? LayoutRect(x: across(line) - down, y: x, width: up + down, height: width)
            : LayoutRect(x: x, y: line.baseline - up, width: width, height: up + down)
    }
}
