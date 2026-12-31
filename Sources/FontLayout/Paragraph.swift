// FontLayout/Paragraph.swift
// A shaped paragraph: everything about it that doesn't depend on how wide it is laid out.

import FontCore
import FontParser
import FontPhrases
import FontShaper
import FontUnicode
import SIMDKit

/// A glyph on its line. Distances are in layout units.
struct LayoutGlyph: BitwiseCopyable, Sendable {
    static let space: UInt8 = 1
    /// Justification may add room after this glyph.
    static let expandable: UInt8 = 2
    /// Arabic letters may be moved apart before this glyph's cluster, with a tatweel.
    static let stretchable: UInt8 = 4
    /// The text can't be cut before this glyph's cluster.
    static let bound: UInt8 = 8

    var id: UInt32
    /// First scalar of its cluster, counted from the start of the paragraph.
    var cluster: Int32
    var advance: Float
    /// Offset along the line.
    var along: Float
    /// Offset across the line: up, or to the right in vertical text.
    var across: Float
    var bits: UInt8

    @inline(__always)
    init(id: UInt32, cluster: Int32, advance: Float, along: Float, across: Float, bits: UInt8) {
        self.id = id; self.cluster = cluster; self.advance = advance; self.along = along; self.across = across; self.bits = bits
    }
    /// Turns the shaper's distances into those along and across the line.
    @inline(__always)
    init(_ id: UInt32, _ cluster: Int, _ at: GlyphPosition, _ gravity: TextGravity, _ k: Float) {
        let x = Float(at.xOffset) * k, y = Float(at.yOffset) * k
        self.init(id: id, cluster: Int32(truncatingIfNeeded: cluster), advance: gravity.isAcross ? Float(at.yAdvance) * -k : Float(at.xAdvance) * k, along: x, across: y, bits: 0)
        switch gravity {
        case .south: break
        case .east: along = -y; across = x
        // The pen comes from the right.
        case .north: along = advance - x; across = -y
        case .west: along = advance + y; across = -x
        }
    }
}

/// Text that is shaped together: one font, size, direction and script.
struct TextItem: Sendable {
    enum Kind: UInt8 { case text, tab, box, control }
    private var scalarPlaces: SmallRange, glyphPlaces = SmallRange(0..<0), styleNumber: Int32
    private let fontNumber: Int32
    var script: Script
    var scale: Float
    /// Room a line needs for it.
    var ascent: Float = 0
    var descent: Float = 0
    var kind: Kind
    var gravity: TextGravity
    var level: UInt8
    /// Whether its words don't depend on one another.
    var hasWords = false

    init(kind: Kind, gravity: TextGravity, level: UInt8, script: Script, scalars: Range<Int>, style: Int, scale: Float, font: Int) {
        self.kind = kind; self.gravity = gravity; self.level = level; self.script = script; self.scale = scale
        scalarPlaces = SmallRange(scalars); styleNumber = Int32(truncatingIfNeeded: style); fontNumber = Int32(truncatingIfNeeded: font)
    }
    var scalars: Range<Int> { get { scalarPlaces.range } set { scalarPlaces = SmallRange(newValue) } }
    /// In visual order.
    var glyphs: Range<Int> { get { glyphPlaces.range } set { glyphPlaces = SmallRange(newValue) } }
    var style: Int { get { Int(styleNumber) } set { styleNumber = Int32(truncatingIfNeeded: newValue) } }
    /// All of it but the places, as three numbers of which a text has few different ones.
    var values: (UInt64, UInt64, UInt64) {
        let kinds = UInt64(kind.rawValue) | UInt64(gravity.rawValue) &<< 4 | (hasWords ? 0x80 : 0) | UInt64(level) &<< 8 | UInt64(script.index) &<< 16
        return (kinds | UInt64(descent.bitPattern) &<< 32,
                UInt64(scale.bitPattern) | UInt64(ascent.bitPattern) &<< 32, UInt64(UInt32(bitPattern: styleNumber)) | UInt64(UInt32(bitPattern: fontNumber)) &<< 32)
    }
    init(values v: (UInt64, UInt64, UInt64), _ scalars: Range<Int>, _ glyphs: Range<Int>) {
        func float(_ v: UInt64) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: v)) }
        kind = Kind(rawValue: UInt8(v.0 & 0xF)) ?? .text; gravity = TextGravity(rawValue: UInt8(v.0 &>> 4 & 7)) ?? .south; hasWords = v.0 & 0x80 != 0
        level = UInt8(truncatingIfNeeded: v.0 &>> 8); script = Script(index: UInt8(truncatingIfNeeded: v.0 &>> 16)); descent = float(v.0 &>> 32)
        scale = float(v.1); ascent = float(v.1 &>> 32)
        styleNumber = Int32(truncatingIfNeeded: v.2); fontNumber = Int32(truncatingIfNeeded: v.2 &>> 32)
        scalarPlaces = SmallRange(scalars); glyphPlaces = SmallRange(glyphs)
    }
    /// Number of the font among the paragraph's. A reference here would have to be counted with every copy, and processors
    /// that share a font would be busy with nothing else.
    var font: Int { Int(fontNumber) }
}

/// A position where a line may end.
struct BreakOpportunity: BitwiseCopyable, Sendable {
    enum Kind: UInt8 { case word, hyphen, mandatory, emergency, end }
    private var next: UInt32, rest: UInt32
    init(position: Int, visibleEnd: Int, kind: Kind) {
        next = UInt32(truncatingIfNeeded: position); rest = UInt32(truncatingIfNeeded: visibleEnd) &<< 3 | UInt32(kind.rawValue)
    }
    /// The next line starts here.
    var position: Int { Int(next) }
    /// The line's visible text ends here; the rest is white space.
    var visibleEnd: Int { Int(rest &>> 3) }
    var kind: Kind { Kind(rawValue: UInt8(truncatingIfNeeded: rest & 7)) ?? .end }
    func moved(by n: Int) -> BreakOpportunity { BreakOpportunity(position: position &+ n, visibleEnd: visibleEnd &+ n, kind: kind) }
}

/// Glyphs made for the start or end of a line.
struct Edge: Sendable {
    var scalars: Range<Int>
    var glyphs: Range<Int>
    var width: Double
}

extension TextBoundary {
    /// The text may be cut here without changing glyphs on either side.
    static let cut = TextBoundary(rawValue: 64)
}

/// What the styles of a paragraph are.
struct Looks: Sendable {
    var styles: [TextStyle]
    /// The fonts of the items.
    var fonts: [TextFont]
    let paragraphs: [ParagraphStyle]
    /// Mostly there is only one of them.
    private let firstPlaces: ParagraphPlaces?, otherPlaces: [ParagraphPlaces]
    init(styles: [TextStyle], fonts: [TextFont], paragraphs: [ParagraphStyle]) {
        self.styles = styles; self.fonts = fonts; self.paragraphs = paragraphs
        firstPlaces = paragraphs.first.map { ParagraphPlaces($0) }
        otherPlaces = paragraphs.count > 1 ? paragraphs.dropFirst().map { ParagraphPlaces($0) } : []
    }
    func places(_ i: Int) -> ParagraphPlaces { i == 0 ? firstPlaces! : otherPlaces[i &- 1] }
}

/// What a paragraph's style has to say about where its lines go. Reading this counts no references, so it is quick.
struct ParagraphPlaces: BitwiseCopyable, Sendable {
    let firstIndent, startIndent, endIndent, before, after, groupSpacing, lineSpacing: Float, group: Int
    let alignment: TextAlignment, wrapping: LineWrapping, edges: OpticalEdges, justifiesLastLine, stretchesArabic, isInList, changesHeight: Bool
    init(_ s: ParagraphStyle) {
        firstIndent = s.firstLineIndent; startIndent = s.fullStartIndent; endIndent = s.endIndent
        before = s.spacingBefore; after = s.spacingAfter; groupSpacing = s.groupSpacing; group = s.group
        alignment = s.alignment; wrapping = s.wrapping; edges = s.opticalEdges; justifiesLastLine = s.justifiesLastLine; stretchesArabic = s.stretchesArabic; isInList = s.list != nil
        lineSpacing = max(min(s.lineSpacing, s.maximumLineSpacing), s.minimumLineSpacing); changesHeight = s.lineHeightMultiple > 0 || s.minimumLineHeight > 0 || s.maximumLineHeight > 0
    }
    func end(in width: Float) -> Float { ParagraphStyle.endIndent(endIndent, in: width) }
}

public struct Paragraph: Sendable {
    /// Bytes of the whole text, including the separator at the end.
    public var range: Range<Int> { offsets.start..<offsets[offsets.count] }
    public var style: ParagraphStyle { looks[0].paragraphs[Int(head.paragraphStyle)] }
    var places: ParagraphPlaces { looks[0].places(Int(head.paragraphStyle)) }
    /// Always one, which most paragraphs share.
    var looks: [Looks]

    var head: ParagraphHead
    public internal(set) var isRightToLeft: Bool { get { head.isRightToLeft } set { head.isRightToLeft = newValue } }
    var base: TextGravity { head.base }
    var isJoined: Bool { get { head.isJoined } set { head.isJoined = newValue } }
    /// The style of all of the text, unless there are `styleRuns`.
    var firstStyle: Int { get { Int(head.firstStyle) } set { head.firstStyle = Int32(truncatingIfNeeded: newValue) } }
    /// Scalars before the paragraph separator.
    var contentEnd: Int { get { Int(head.contentEnd) } set { head.contentEnd = Int32(truncatingIfNeeded: newValue) } }

    /// Its scalars, and where they may be parted. Words are found when someone asks.
    var text = PackedText()
    /// Byte offset of each scalar in the whole text, and of the end.
    var offsets: ScalarOffsets

    var items: [TextItem] = []
    /// Glyphs of the items in visual order, followed by lines' ends that had to be shaped anew.
    var glyphs = GlyphRow()
    /// How wide each character is. Empty if that is the advance of the glyph with the same number.
    var widths: [Float] = []
    /// How far the text reaches before every 16th scalar, without the first.
    var sums: [Double] = []
    var opportunities: [BreakOpportunity] = []
    /// At most one.
    var extras: [ParagraphExtras] = []

    init(_ offsets: ScalarOffsets, _ looks: [Looks], style: Int = 0, isRightToLeft: Bool, base: TextGravity) {
        self.init(offsets, looks, ParagraphHead(isRightToLeft: isRightToLeft, base: base, paragraphStyle: Int32(truncatingIfNeeded: style)))
    }
    init(_ offsets: ScalarOffsets, _ looks: [Looks], _ head: ParagraphHead) { self.offsets = offsets; self.looks = looks; self.head = head }
    /// Another part of the same text.
    init(_ offsets: ScalarOffsets, like other: borrowing Paragraph) {
        self.init(offsets, other.looks, style: Int(other.head.paragraphStyle), isRightToLeft: other.isRightToLeft, base: other.base)
    }

    @inline(__always) func isSafe(_ i: Int) -> Bool { text.boundary(i).contains(.cut) }

    func styleIndex(at scalar: Int) -> Int {
        if extras.isEmpty || extras[0].styleRuns.isEmpty { return firstStyle }
        var lo = 0, hi = extras[0].styleRuns.count
        while hi &- lo > 1 {
            let mid = (lo &+ hi) / 2
            if extras[0].styleRuns[mid].start <= scalar { lo = mid } else { hi = mid }
        }
        return extras[0].styleRuns[lo].style
    }

    func itemIndex(at scalar: Int) -> Int {
        var lo = 0, hi = items.count
        while hi &- lo > 1 {
            let mid = (lo &+ hi) / 2
            if items[mid].scalars.lowerBound <= scalar { lo = mid } else { hi = mid }
        }
        return lo
    }

    func scalar(at offset: Int) -> Int { offsets.scalar(at: offset) }

    /// The glyphs of `scalars` among `glyphs`, which belong to one item.
    func glyphs(of scalars: Range<Int>, in range: Range<Int>, isBackward: Bool) -> Range<Int> {
        let a = scalars.lowerBound, b = scalars.upperBound
        // Mostly there is a glyph for each character, so this is where they are.
        if range.upperBound <= glyphs.plain { return scalars.clamped(to: range) }
        if !isBackward, !range.isEmpty {
            let start = range.lowerBound &+ a &- glyphs.cluster(range.lowerBound), end = start &+ scalars.count
            if start >= range.lowerBound, end <= range.upperBound, start < end, glyphs.cluster(start) == a, glyphs.cluster(end &- 1) == b &- 1,
               start == range.lowerBound || glyphs.cluster(start &- 1) < a, end == range.upperBound || glyphs.cluster(end) >= b { return start..<end }
        }
        // Clusters go up in forward text and down in backward text.
        func first(where isPast: (Int) -> Bool) -> Int {
            var lo = range.lowerBound, hi = range.upperBound
            while lo < hi {
                let mid = (lo &+ hi) / 2
                if isPast(glyphs.cluster(mid)) { hi = mid } else { lo = mid &+ 1 }
            }
            return lo
        }
        if isBackward {
            let start = first { $0 < b }
            return start..<max(start, first { $0 < a })
        }
        let start = first { $0 >= a }
        return start..<max(start, first { $0 >= b })
    }

    /// Scalars that vanish at the end of a line.
    static func isTrimmed(_ c: UInt32) -> Bool {
        if c <= 0x20 { return c == 0x20 || c >= 9 && c <= 13 }
        if c < 0x1680 { return c == 0x85 }
        return c == 0x1680 || c >= 0x2000 && c <= 0x200B && c != 0x2007 || c == 0x2028 || c == 0x2029 || c == 0x205F || c == 0x3000
    }

    static func isControl(_ c: UInt32) -> Bool { c < 0x20 || c >= 0x7F && c < 0xA0 || c == 0x2028 || c == 0x2029 }
}

extension Paragraph {
    /// Finds words in languages that don't separate them.
    func refine(_ boundaries: inout [TextBoundary], of scalars: Span<UInt32>, _ kinds: TextBoundary, _ models: PhraseModels) {
        models.refine(&boundaries, in: scalars, kinds, keepingPhrases: style.keepsPhrases) { i in
            let l = styles[styleIndex(at: i)].language
            if l.isEmpty { return nil }
            if l.isOrRefines(LanguageTag("ja")) { return .japanese }
            guard l.isOrRefines(LanguageTag("zh")) else { return nil }
            let isTraditional = l.isOrRefines(LanguageTag("zh-hant")) || l.isOrRefines(LanguageTag("zh-tw")) || l.isOrRefines(LanguageTag("zh-hk"))
            return isTraditional ? .traditionalChinese : .simplifiedChinese
        }
    }

    /// Where words or other units begin and end.
    func stops(_ kind: TextBoundary, _ models: PhraseModels) -> [TextBoundary] {
        if kind == .grapheme { return text.boundaries }
        let scalars = text.scalars, styleRuns = styleRuns
        var out = TextSegmentation.boundaries(in: scalars.span, kind == .word ? [.grapheme, .word] : kind)
        if kind == .word { refine(&out, of: scalars.span, .word, models) }
        for (k, r) in styleRuns.enumerated() {
            guard let unit = styles[r.style].unit, (unit == .word) == (kind == .word) else { continue }
            let end = k &+ 1 < styleRuns.count ? styleRuns[k &+ 1].start : contentEnd
            for i in r.start..<max(r.start, end) { out[i].remove(kind) }
            out[r.start].insert(kind); out[max(r.start, end)].insert(kind)
        }
        return out
    }
}

/// What is asked of a font for every paragraph.
struct FontFacts: Sendable {
    let metrics: FontMetrics, coversASCII: Bool, letters: LetterSize
    private let hasSpace: Bool, hasFixedSpace: Bool
    /// What becomes of a space that stands alone, as soon as there has been one. `nil` inside if that isn't one glyph in its place.
    var loneSpace: (glyph: UInt32, advance: Int32)??
    init(_ font: TextFont) {
        metrics = font.metrics; coversASCII = font.coversASCII; letters = font.letters
        hasSpace = !font.hasColor && font.glyph(for: 0x20) != 0; hasFixedSpace = !font.hasColor && font.glyph(for: 0xA0) != 0
    }
    /// Whether it has a space, or one that doesn't break, that goes with text.
    func hasSpace(_ c: UInt32) -> Bool { c == 0x20 ? hasSpace : hasFixedSpace }
}

/// Shapes text. Keep one around: it reuses its memory and remembers how to shape with fonts it has seen.
public struct TextShaper: ~Copyable, Sendable {
    var buffer = ShapeBuffer()
    var bidi = BidiParagraph()
    var properties: [SegmentationProperties] = []
    var known: [WordShapes] = []
    var segments: [Segment] = []
    var made: [LayoutGlyph] = []
    /// The paragraph being made, before it is packed.
    var scalars: [UInt32] = []
    var boundaries: [TextBoundary] = []
    var found: [WordShapes.Word] = []
    var hangs: [HangKey: GlyphHang] = [:]
    /// Where lines may start in the paragraph being made.
    var lineStarts: [Int32] = []
    /// All fonts of the texts shaped lately.
    var fonts: [TextFont] = []
    /// The styles of the text being shaped, and the number of the first font of each.
    var styles: [TextStyle] = []
    var firstFonts: [Int] = []
    var paragraphStyles: [ParagraphStyle] = []
    /// What paragraphs share.
    var looks: [Looks] = []
    var facts: [FontFacts] = []
    /// Whether to remember what words look like. This changes nothing but speed and takes up to 1 MB per font.
    public var remembersWords = true
    /// How many bytes the words of one font may take. A novel needs about 1 MB, all of a large program's source code 8 MB.
    public var wordMemory = 8 &<< 20

    var answers = FontAnswers()
    /// Where glyphs are gathered.
    var room: [GlyphRow.Cell] = []
    var folder = ParagraphFolder()
    /// From this many bytes on, the paragraphs of a text are folded. In shorter ones, time matters more than memory.
    package var longText = 8192

    /// How many changes needed no paragraph made anew.
    var patches = 0

    public init() {}

    /// Splits text into paragraphs and shapes them.
    public mutating func paragraphs(of text: StyledText, vertical: Bool = false, phrases: PhraseModels = .standard) -> [Paragraph] {
        var options = LayoutOptions()
        options.isVertical = vertical; options.phrases = phrases
        return paragraphs(of: text, in: 0..<text.count, options)
    }

    /// The paragraphs in part of a text, which starts and ends where paragraphs do.
    mutating func paragraphs(of text: StyledText, in part: Range<Int>, _ options: LayoutOptions) -> [Paragraph] {
        var result: [Paragraph] = []
        forEachParagraph(of: text, in: part, options) { p, shaper in
            p.glyphs.cells = p.glyphs.cells.map { $0 }
            result.append(p)
        }
        return result
    }

    /// Makes one paragraph after the other. The memory of its glyphs is used again for the next.
    mutating func forEachParagraph(of text: StyledText, in part: Range<Int>, _ options: LayoutOptions, _ body: (inout Paragraph, inout TextShaper) -> Void) {
        if options.joinsParagraphs { var p = paragraph(of: text, part, in: options.base, joined: true, phrases: options.phrases); body(&p, &self); return }
        var start = part.lowerBound
        let hasOneStyle = prepare(text), hasOneParagraphStyle = paragraphStyles.count == 1, isShared = paragraphStyles.count <= 8
        var own: [Looks] = []
        repeat {
            let next = Self.paragraphEnd(text.utf8.span, from: start)
            let k = hasOneParagraphStyle ? 0 : text.paragraphs.index(at: start)
            if !isShared, own.isEmpty || own[0].paragraphs[0] != paragraphStyles[k] { own = [Looks(styles: styles, fonts: fonts, paragraphs: [paragraphStyles[k]])] }
            var p = Paragraph(ScalarOffsets(start: start, count: next.end &- start), isShared ? looks : own, style: isShared ? k : 0, isRightToLeft: false, base: options.base)
            swap(&room, &p.glyphs.cells)
            p.glyphs.cells.removeAll(keepingCapacity: true)
            fill(&p, text, start..<next.end, contentEnd: next.content, isASCII: next.isASCII, isPlain: next.isASCII && !next.hasControls, hasOneStyle: hasOneStyle, options.phrases)
            body(&p, &self)
            swap(&room, &p.glyphs.cells)
            start = next.end
            // Those that follow share fonts found on the way.
            if looks[0].fonts.count != fonts.count { looks[0].fonts = fonts; own = [] }
            // Text that ends with a separator has an empty paragraph after it, for the caret to go to.
            if start == text.utf8.count, next.end == next.content { break }
        } while start < part.upperBound || start == text.utf8.count
    }

    /// Gets ready for the paragraphs of a text. Returns whether it has only one style.
    mutating func prepare(_ text: borrowing StyledText) -> Bool {
        if fonts.count > 64 { fonts = []; facts = []; known = []; answers.forget() }
        firstFonts.removeAll(keepingCapacity: true)
        answers.forget()
        styles = []
        paragraphStyles = []
        if text.styles.values.count <= 8 {
            styles = text.styles.values
            for i in styles.indices { firstFonts.append(number(of: styles[i].fonts.fonts[0])) }
        }
        paragraphStyles = text.paragraphs.values
        // Threads that lay out parts of the same text would get in each other's way without a copy of their own.
        if text.utf8.count >= longText { styles = styles.map { $0 }; paragraphStyles = paragraphStyles.map { $0 } }
        looks = [Looks(styles: styles, fonts: fonts, paragraphs: paragraphStyles.count <= 8 ? paragraphStyles : [])]
        return text.styles.values.count == 1
    }

    /// Where a paragraph ends, with and without its separator, whether it is all ASCII, and whether there are other
    /// control characters.
    static func paragraphEnd(_ text: Span<UInt8>, from start: Int) -> (end: Int, content: Int, isASCII: Bool, hasControls: Bool) {
        let n = text.count, raw = text.bytes
        var i = start, hasControls = false
        func isASCII(to end: Int) -> Bool { raw.extracting(start..<end).firstByte { $0 .> 0x7F } == nil }
        // Controls, and bytes that could end a separator.
        while let at = raw.firstByte(from: i, where: { ($0 .< 0x20) .| ($0 .== 0x7F) .| ($0 .== 0x85) .| ($0 .== 0xA9) }) {
            i = at
            let c = text[i]
            i &+= 1
            switch c {
            case 0x0A: return (i, i &- 1, isASCII(to: i), hasControls)
            case 0x0D:
                let content = i &- 1
                if i < n, text[i] == 0x0A { i &+= 1 }
                return (i, content, isASCII(to: i), hasControls)
            case 0x85 where i >= start &+ 2 && text[i &- 2] == 0xC2: return (i, i &- 2, false, hasControls)
            case 0xA9 where i >= start &+ 3 && text[i &- 2] == 0x80 && text[i &- 3] == 0xE2: return (i, i &- 3, false, hasControls)
            default: if c < 0x20 || c == 0x7F { hasControls = true }
            }
        }
        return (n, n, isASCII(to: n), hasControls)
    }

    /// Makes a paragraph in place.
    mutating func fill(
        _ p: inout Paragraph, _ text: borrowing StyledText, _ range: Range<Int>, contentEnd: Int, isASCII: Bool, isPlain: Bool, hasOneStyle: Bool, _ phrases: PhraseModels
    ) {
        var offsets = p.offsets
        var scalars: [UInt32] = [], boundaries: [TextBoundary] = [], content = contentEnd &- range.lowerBound
        swap(&scalars, &self.scalars); swap(&boundaries, &self.boundaries)
        scalars.removeAll(keepingCapacity: true); boundaries.removeAll(keepingCapacity: true)
        do {
            let bytes = text.utf8.span
            if isASCII {
                scalars.append(addingCapacity: range.count) { out in for i in range { out.append(UInt32(bytes[i])) } }
            } else {
                scalars.reserveCapacity(range.count)
                content = 0
                var decoder = UTF8Decoder(at: range.lowerBound)
                while decoder.position < range.upperBound {
                    let at = decoder.position
                    // Many such texts are mostly ASCII.
                    if at &+ 16 <= contentEnd, bytes[at] < 0x80, !any(bytes.bytes.load(fromByteOffset: at, as: SIMD16<UInt8>.self) .> 0x7F) {
                        offsets.append(at &- range.lowerBound, of: scalars.count, run: 16)
                        scalars.append(addingCapacity: 16) { out in for i in at..<at &+ 16 { out.append(UInt32(bytes[i])) } }
                        content &+= 16
                        decoder.position &+= 16
                        continue
                    }
                    if at < contentEnd { content &+= 1 }
                    offsets.append(decoder.position &- range.lowerBound, of: scalars.count)
                    guard let c = decoder.next(bytes) else { break }
                    scalars.append(c)
                }
                offsets.append(range.count, of: scalars.count)
                offsets.count = scalars.count
            }
        }
        p.offsets = offsets
        p.contentEnd = content
        var contents: TextSegmentation.Contents = []
        if isPlain { for c in scalars where (c | 0x20) &- 0x61 < 26 { contents = .letters; break } }
        else { contents = TextSegmentation.contents(of: scalars.span) }
        lineStarts.removeAll(keepingCapacity: true)
        let hasDirections = text.hasDirections
        let isSimple = contents.isPlain && !hasDirections && p.style.direction != .rightToLeft && p.style.lineBreaking.wordBreak != .breakAll
        if isSimple {
            TextSegmentation.plainBoundaries(scalars.span, [.grapheme, .line], &boundaries, lineStarts: &lineStarts)
        } else {
            if hasDirections { resolve(scalars, offsets, text, p.style.direction) } else { bidi.resolve(scalars.span, baseDirection: p.style.direction) }
            p.isRightToLeft = bidi.baseLevel & 1 == 1
            TextSegmentation.boundaries(in: scalars.span, [.grapheme, .line], lineBreaking: p.style.lineBreaking,
                                        into: &boundaries, scratch: &properties)
            if bidi.needsReordering { p.levels = bidi.levels }
        }

        // Styles, by scalar.
        var run = hasOneStyle ? 0 : text.styles.index(at: range.lowerBound)
        let hasOne = hasOneStyle || run &+ 1 == text.styles.starts.count || text.styles.starts[run &+ 1] >= range.upperBound
        if hasOne {
            // A short list is shared by all paragraphs.
            if !styles.isEmpty { p.firstStyle = run }
            else { p.styles = [text.styles.values[run]]; firstFonts = [number(of: p.styles[0].fonts.fonts[0])] }
        } else {
            var runs = [(start: 0, style: 0)], values = [text.styles.values[run]]
            var s = 0
            while run &+ 1 < text.styles.starts.count, text.styles.starts[run &+ 1] < range.upperBound {
                run &+= 1
                while s < scalars.count, offsets[s] < text.styles.starts[run] { s &+= 1 }
                if runs[runs.count &- 1].start == s { values[values.count &- 1] = text.styles.values[run] }
                else { runs.append((s, values.count)); values.append(text.styles.values[run]) }
            }
            p.styleRuns = runs; p.styles = values
        }

        if !isSimple {
            p.refine(&boundaries, of: scalars.span, .line, phrases)
            for i in 1..<max(content, 1) where boundaries[i].contains(.line) { lineStarts.append(Int32(truncatingIfNeeded: i)) }
        }
        var hasWhole = false, changesLetters = false, hasPadding = false
        do {
            let styles = p.styles
            for i in styles.indices {
                hasWhole = hasWhole || styles[i].isWhole || styles[i].unit == .word
                changesLetters = changesLetters || styles[i].letterCase != nil || styles[i].capitals != .normal
                hasPadding = hasPadding || styles[i].padding.start != 0 || styles[i].padding.end != 0
            }
        }
        if hasWhole {
            lineStarts.removeAll { i in
                let s = p.styleIndex(at: Int(i))
                return (p.styles[s].isWhole || p.styles[s].unit == .word) && p.styleIndex(at: Int(i) &- 1) == s
            }
        }
        p.text = PackedText(scalars.span, boundaries.span)
        if p.isJoined {
            var shown: [ScalarTriple] = []
            for i in 0..<content where Paragraph.isControl(p.text[i]) && p.text[i] != 9 {
                if shown.isEmpty { shown = scalars.map { ScalarTriple($0) } }
                shown[i] = ScalarTriple(0x20); p.text.remove(.mandatoryLine, at: i &+ 1)
            }
            p.shown = shown
        }
        if changesLetters { p.adaptLetters() }
        if p.fonts.count != fonts.count { p.fonts = fonts }
        if !isSimple || !itemizePlainly(&p, contents) { itemize(&p, scalars, contents) }
        do {
            let styles = p.styles, base = p.base
            for k in p.items.indices {
                let item = p.items[k]
                (p.items[k].ascent, p.items[k].descent) = Paragraph.extent(facts[item.font].metrics, styles[item.style], item.gravity, base: base, scale: item.scale, isBox: item.kind == .box)
            }
        }
        shapeItems(&p, scalars.span)
        findOpportunities(&p, scalars.span)
        swap(&scalars, &self.scalars); swap(&boundaries, &self.boundaries)
        if hasPadding { p.addPadding() }
    }

    // MARK: - Items

    /// Text in one style and in Latin letters is one item, if the font has all of it. Returns whether that is so.
    private func itemizePlainly(_ p: inout Paragraph, _ contents: TextSegmentation.Contents) -> Bool {
        let n = p.contentEnd
        guard n > 0, p.styleRuns.isEmpty, p.shown.isEmpty, p.base == .south, p.styles[p.firstStyle].gravity == nil, !p.styles[p.firstStyle].isWhole else { return false }
        let k = firstFonts[p.firstStyle]
        guard facts[k].coversASCII else { return false }
        if contents.contains(.controls) { for i in 0..<n where p.text[i] < 0x20 { return false } }
        if contents.contains(.beyondASCII) {
            let hasCells = p.styles[p.firstStyle].fonts.cells != nil
            for i in 0..<n where p.text[i] > 0x7E && (p.fonts[k].glyph(for: p.text[i]) == 0 || hasCells && FontCascade.isCell(p.text[i])) { return false }
        }
        p.items = [TextItem(kind: .text, gravity: .south, level: 0, script: contents.contains(.letters) ? .latin : .common, scalars: 0..<n,
                            style: p.firstStyle, scale: p.styles[p.firstStyle].size / facts[k].metrics.unitsPerEm, font: k)]
        return true
    }

    /// Whether the font for a character depends on more than which fonts have it.
    private static func isSpecial(_ c: UInt32) -> Bool {
        let p = ShapingProperties(c)
        return p.isEmoji || p.isDefaultIgnorable || c == 0x20E3 || c == 0xFFFC || Paragraph.isControl(c)
    }

    private mutating func itemize(_ p: inout Paragraph, _ own: [UInt32], _ contents: TextSegmentation.Contents) {
        let n = p.contentEnd
        guard n > 0 else { return }
        var items: [TextItem] = []
        let scripts = ScriptItemizer.runs(in: own.span, contents), shown = p.shown, runs = p.styleRuns, allLevels = p.levels, text = p.text
        let drawn = shown.isEmpty ? own : own.indices.map { shown[$0].count > 0 ? shown[$0][0] : own[$0] }
        let scalars = drawn.span, levels = allLevels.span
        let base = p.base
        var scriptRun = 0, styleRun = 0, i = 0
        var styleIndex = p.styleIndex(at: 0), style = p.styles[styleIndex], first = style.fonts.fonts[0]
        var script = scripts[0].script, scriptEnd = scripts[0].range.upperBound
        var styleEnd = runs.count > 1 ? runs[1].start : n, firstNumber = number(of: first)
        /// The number of the font that drew the character before.
        var current: Int?
        // Whether the numbers of styles mean the same in other paragraphs.
        let isShared = runs.isEmpty && !self.styles.isEmpty
        if !isShared { answers.forget() }
        while i < n {
            while scriptEnd <= i { scriptRun &+= 1; script = scripts[scriptRun].script; scriptEnd = scripts[scriptRun].range.upperBound }
            while styleEnd <= i, styleRun &+ 1 < runs.count {
                styleRun &+= 1
                styleIndex = runs[styleRun].style
                let next = p.styles[styleIndex]
                // A space after text in a font that this style doesn't ask for is one of this style, and as wide as that.
                if next.fonts.fonts[0] !== first { current = nil }
                style = next
                first = style.fonts.fonts[0]; firstNumber = number(of: first)
                styleEnd = styleRun &+ 1 < runs.count ? runs[styleRun &+ 1].start : n
            }
            var level = levels.isEmpty ? 0 : levels[i]
            if (style.gravity ?? base) == .south {
                // As far as nothing changes and the first font has everything, there is only one item. What could be an emoji or can't be seen needs a closer look, though.
                let end = min(scriptEnd, styleEnd, n)
                var e = i
                while e < end {
                    let c = scalars[e]
                    if c &- 0x20 < 0x5F, first.coversASCII {}
                    else if c < 0x300 || c &- 0x2010 < 0x18 { if c < 0x20 || c &- 0x7F <= 0x21 || first.glyph(for: c) == 0 { break } }
                    else if c == 0x200C || c == 0x200D { if e == i { break } }
                    else if first.glyph(for: c) == 0 || Self.isSpecial(c) || style.fonts.cells != nil && FontCascade.isCell(c) { break }
                    if !levels.isEmpty, levels[e] != level { break }
                    e &+= 1
                }
                // The last one could have marks on it.
                while e > i, e < n, !text.boundary(e).contains(.grapheme) { e &-= 1 }
                if e > i {
                    append(.text, i..<e, firstNumber, .south)
                    current = firstNumber
                    i = e
                    continue
                }
            }

            var e = i &+ 1
            while e < n, !text.boundary(e).contains(.grapheme) { e &+= 1 }
            let c = scalars[i]
            var kind = TextItem.Kind.text
            if c == 9 { kind = .tab }
            else if c == 0xFFFC, style.box != nil { kind = .box }
            else if Paragraph.isControl(c) { kind = .control }
            var font = FontAnswers.same
            // Spaces are the first font's, whatever stands around them, so that they are equally wide in all of a text. If it has none, they are as wide as in the text before.
            if kind == .text, e > i &+ 1 || c != 0x20 && c != 0xA0 || first.glyph(for: c) != 0 || !(current.map { facts[$0].hasSpace(c) } ?? false) {
                let number = isShared ? styleIndex : ~styleIndex
                if let known = answers.answer(scalars, i..<e, script, number) { font = known }
                else {
                    if let found = style.fonts.font(for: scalars, i..<e, script: script, language: style.language, size: style.size) { font = self.number(of: found) }
                    answers.keep(font, scalars, i..<e, script, number)
                }
            }
            if font == FontAnswers.same { font = current ?? firstNumber }
            var gravity = TextGravity.south
            if kind == .text, (style.gravity ?? base) != .south {
                gravity = style.gravity(of: c, script, in: base)
                // Marks and joiners alone don't turn text around.
                if let last = items.last, last.kind == .text, ShapingProperties(c).isMark, !style.isHorizontalInVertical { gravity = last.gravity }
                // Text that is turned runs the way its reader expects once the line is turned as well.
                let wanted = style.gravity ?? base
                switch style.orientation == .alongLine && wanted.isAcross ? wanted : gravity {
                case .south: break
                case .north: level &+= 1
                case .east: level = (level &+ 1) & ~1
                case .west: level |= 1
                }
            }
            append(kind, i..<e, font, gravity)
            if kind == .text { current = font }
            i = e

            /// Adds text to the last item if they can be shaped together.
            func append(_ kind: TextItem.Kind, _ range: Range<Int>, _ font: Int, _ gravity: TextGravity) {
                let k = items.count &- 1
                if kind == .text, k >= 0, items[k].kind == .text, items[k].level == level, items[k].script == script,
                   items[k].font == font, items[k].gravity == gravity,
                   items[k].style == styleIndex || p.styles[items[k].style].shapesLike(style) {
                    items[k].scalars = items[k].scalars.lowerBound..<range.upperBound
                    return
                }
                var size = style.size
                if style.fonts.sizing == .matched, font != firstNumber, kind == .text { size = facts[font].letters.size(facts[firstNumber].letters, at: size, script) }
                items.append(TextItem(
                    kind: kind, gravity: gravity, level: level, script: script, scalars: range, style: styleIndex, scale: size / facts[font].metrics.unitsPerEm, font: font))
            }
        }
        p.items = items
        if p.fonts.count != fonts.count { p.fonts = fonts }
    }

    /// The number of a font in the shaper's list.
    private mutating func number(of font: TextFont) -> Int {
        for i in fonts.indices where fonts[i] === font { return i }
        fonts.append(font)
        facts.append(FontFacts(font))
        return fonts.count &- 1
    }

    // MARK: - Shaping

    /// Places a space that stands alone, as between words that another font draws. Returns nil if it isn't one, or the style asks for more.
    private mutating func placeSpace(_ item: TextItem, _ scalars: Span<UInt32>, _ p: inout Paragraph) -> Range<Int>? {
        let i = item.scalars.lowerBound, styles = p.styles
        guard remembersWords, item.scalars.count == 1, scalars[i] == 0x20, item.gravity == .south, p.shown.isEmpty,
              styles[item.style].glyph == nil, styles[item.style].letterSpacing == 0, styles[item.style].features.isEmpty else { return nil }
        if facts[item.font].loneSpace == nil {
            buffer.clear()
            buffer.options = []
            buffer.direction = .leftToRight; buffer.script = .common; buffer.language = .none
            buffer.add(scalar: 0x20, cluster: 0)
            buffer.shape(with: fonts[item.font].shaping)
            var space: (glyph: UInt32, advance: Int32)?
            if buffer.count == 1, buffer.positions[0].xOffset == 0, buffer.positions[0].yOffset == 0 { space = (buffer.infos[0].codepoint, buffer.positions[0].xAdvance) }
            facts[item.font].loneSpace = .some(space)
        }
        guard case .some(.some(let space)) = facts[item.font].loneSpace else { return nil }
        let at = p.glyphs.count
        var place = GlyphPosition()
        place.xAdvance = space.advance
        var g = LayoutGlyph(space.glyph, i, place, .south, item.scale)
        g.bits = LayoutGlyph.space | LayoutGlyph.expandable
        g.advance += styles[item.style].wordSpacing
        p.glyphs.append(g)
        return at..<at &+ 1
    }
    private mutating func shapeItems(_ p: inout Paragraph, _ scalars: Span<UInt32>) {
        let n = p.text.count
        p.glyphs.reserve(n)
        var tabs: [Int] = []
        // Also around the separator, which belongs to no item.
        p.text.insert(.cut, at: 0)
        for i in p.contentEnd...n { p.text.insert(.cut, at: i) }
        for k in p.items.indices {
            let item = p.items[k]
            switch item.kind {
            case .text:
                if let glyphs = placeSpace(item, scalars, &p) { p.items[k].glyphs = glyphs }
                else if let glyphs = shapeWords(item, scalars, &p) { p.items[k].glyphs = glyphs; p.items[k].hasWords = true }
                else { p.items[k].glyphs = shape(item, item.scalars, &p, marksSafety: true) }
            case .tab: tabs.append(item.scalars.lowerBound)
            case .box, .control: break
            }
            p.text.insert(.cut, at: item.scalars.lowerBound)
            p.text.insert(.cut, at: item.scalars.upperBound)
        }
        p.tabs = tabs
        p.addUp()
    }

    /// Shapes part of an item and adds the glyphs to the paragraph's.
    /// - Parameter kept: Only glyphs of this text are added, if that isn't all.
    mutating func shape(_ item: TextItem, _ range: Range<Int>, _ p: inout Paragraph, marksSafety: Bool = false,
                        tatweels: [(position: Int, count: Int)] = [], keeping kept: Range<Int>? = nil) -> Range<Int> {
        let first = p.glyphs.count, style = p.styles[item.style]
        if let glyph = style.glyph { return place(glyph, item, range, &p) }
        if style.isHorizontalInVertical, item.gravity == .east { return shapeAcross(item, range, &p) }
        buffer.clear()
        var i = range.lowerBound
        for (position, count) in tatweels {
            while i < position { add(p, i); i &+= 1 }
            // They belong to the character before them.
            var owner = max(position &- 1, range.lowerBound)
            while owner > range.lowerBound, !p.text.boundary(owner).contains(.grapheme) { owner &-= 1 }
            for _ in 0..<count { buffer.add(scalar: 0x640, cluster: UInt32(truncatingIfNeeded: owner)) }
        }
        while i < range.upperBound { add(p, i); i &+= 1 }
        setContext(p, range)
        buffer.options = []
        if range.lowerBound == 0 { buffer.options.insert(.beginningOfText) }
        if range.upperBound == p.contentEnd { buffer.options.insert(.endOfText) }
        let findsKashidas = p.style.stretchesArabic && item.script == .arabic && item.gravity == .south
        if findsKashidas { buffer.options.insert(.produceSafeToInsertTatweel) }
        let isBackward = item.level & 1 == 1
        // Turned text is shaped as it is read, and then laid out from its other end.
        let gravity = item.gravity, isReversed = gravity == .north || gravity == .west
        buffer.direction = gravity.isAcross ? .topToBottom : isBackward != isReversed ? .rightToLeft : .leftToRight
        buffer.script = item.script
        buffer.language = style.language
        if style.letterSpacing != 0 {
            // Letters pushed apart must not be ligatures, unless the style insists.
            buffer.shape(with: p.fonts[item.font].shaping, features: [FontFeature(.liga, 0), FontFeature(.clig, 0)] + style.features)
        } else {
            buffer.shape(with: p.fonts[item.font].shaping, features: gravity.isAcross && !style.features.contains { $0.tag == .kern && $0.value == 0 } ? [FontFeature(Tag.vkrn)] + style.features : style.features)
        }

        let scale = item.scale, infos = buffer.infos, positions = buffer.positions, count = infos.count
        var k = isReversed ? count &- 1 : 0
        let step = isReversed ? -1 : 1
        while k >= 0, k < count {
            let cluster = Int(infos[k].cluster)
            var isUnsafe = false, isStretchable = false
            let start = p.glyphs.count
            while k >= 0, k < count, Int(infos[k].cluster) == cluster {
                let at = positions[k], id = infos[k].codepoint
                if infos[k].flags.contains(.safeToInsertTatweel) { isStretchable = true }
                if infos[k].flags.contains(.unsafeToBreak) { isUnsafe = true }
                p.glyphs.append(LayoutGlyph(id, cluster, at, gravity, scale))
                k &+= step
            }
            if marksSafety, !isUnsafe { p.text.insert(.cut, at: cluster) }

            let c = p.text[cluster], last = p.glyphs.count &- 1
            if c == 0x20 || c == 0xA0 {
                p.glyphs[last].bits = LayoutGlyph.space | LayoutGlyph.expandable
                p.glyphs[last].advance += style.wordSpacing
            } else if Self.isIdeographic(item.script) { p.glyphs[last].bits = LayoutGlyph.expandable }
            if findsKashidas, isStretchable { p.glyphs[last].bits |= LayoutGlyph.stretchable }
            if style.letterSpacing != 0 {
                let joining = ShapingProperties(c).joiningType
                if joining == .nonJoining || joining == .transparent {
                    if isBackward {
                        // Room goes after the character, which is to its left.
                        p.glyphs[start].along += style.letterSpacing
                        p.glyphs[start].advance += style.letterSpacing
                    } else { p.glyphs[last].advance += style.letterSpacing }
                }
            }
        }
        if let kept, kept != range {
            let all = (first..<p.glyphs.count).map { p.glyphs[$0] }
            p.glyphs.cut(at: first)
            for g in all where kept.contains(Int(g.cluster)) { p.glyphs.append(g) }
        }
        return first..<p.glyphs.count
    }

    @inline(__always)
    private mutating func add(_ p: borrowing Paragraph, _ i: Int) {
        if p.extras.isEmpty || p.extras[0].shown.isEmpty { buffer.add(scalar: p.text[i], cluster: UInt32(truncatingIfNeeded: i)); return }
        let shown = p.extras[0].shown[i]
        for k in 0..<shown.count { buffer.add(scalar: shown[k], cluster: UInt32(truncatingIfNeeded: i)) }
    }

    /// Puts one glyph in place of text.
    private func place(_ glyph: GlyphID, _ item: TextItem, _ range: Range<Int>, _ p: inout Paragraph) -> Range<Int> {
        let font = p.fonts[item.font].shaping, first = p.glyphs.count
        var at = GlyphPosition()
        if item.gravity.isAcross {
            let o = font.verticalOrigin(of: glyph.rawValue)
            at.yAdvance = font.verticalAdvance(of: glyph.rawValue); at.xOffset = -o.x; at.yOffset = -o.y
        } else { at.xAdvance = font.horizontalAdvance(of: glyph.rawValue) }
        p.glyphs.append(LayoutGlyph(glyph.rawValue, range.lowerBound, at, item.gravity, item.scale))
        return first..<p.glyphs.count
    }

    /// Shapes text that runs across a vertical line, in a box as high as the text size.
    private mutating func shapeAcross(_ item: TextItem, _ range: Range<Int>, _ p: inout Paragraph) -> Range<Int> {
        let first = p.glyphs.count, style = p.styles[item.style], font = p.fonts[item.font], m = font.metrics
        // Narrower digits, if the font has them, for text that is too wide.
        for narrow in [Tag?.none, Tag(ascii: range.count == 2 ? "hwid" : range.count == 3 ? "twid" : "qwid")] {
            buffer.clear()
            for i in range { add(p, i) }
            buffer.options = []
            buffer.direction = .leftToRight; buffer.script = item.script; buffer.language = style.language
            buffer.shape(with: font.shaping, features: style.features + (narrow.map { [FontFeature($0)] } ?? []))
            var width: Float = 0
            for g in buffer.positions.indices { width += Float(buffer.positions[g].xAdvance) }
            if narrow == nil, width * item.scale > style.size * 1.1 { continue }
            var pen = width / -2
            let baseline = style.size / 2 + (m.ascender + m.descender) / 2 * item.scale, count = buffer.infos.count
            for g in 0..<count {
                let at = buffer.positions[g]
                p.glyphs.append(LayoutGlyph(id: buffer.infos[g].codepoint, cluster: Int32(truncatingIfNeeded: Int(buffer.infos[g].cluster)),
                                            advance: g == count &- 1 ? style.size : 0, along: baseline - Float(at.yOffset) * item.scale,
                                            across: (pen + Float(at.xOffset)) * item.scale, bits: 0))
                pen += Float(at.xAdvance)
            }
            break
        }
        return first..<p.glyphs.count
    }

    /// Finds the direction of text whose styles have something to say about it.
    private mutating func resolve(_ scalars: [UInt32], _ offsets: ScalarOffsets, _ text: borrowing StyledText, _ base: Direction) {
        var all: [UInt32] = [], places: [Int] = [], open = 0, run = -1, before: [WritingDirection] = []
        for (i, c) in scalars.enumerated() {
            let r = text.styles.index(at: offsets[i])
            if r != run {
                run = r
                let new = text.styles.values[r].directions
                if new != before {
                    for _ in 0..<open { all.append(0x202C) }
                    for d in new { all.append(d == .leftToRight ? 0x202A : d == .rightToLeft ? 0x202B : d == .leftToRightOverride ? 0x202D : 0x202E) }
                    open = new.count
                    before = new
                }
            }
            places.append(all.count)
            all.append(c)
        }
        bidi.resolve(all.span, baseDirection: base)
        bidi.keep(places)
    }

    /// Shows the shaper the text around `range`.
    mutating func setContext(_ p: borrowing Paragraph, _ range: Range<Int>) {
        var before = InlineArray<5, UInt32>(repeating: 0), i = 0
        while i < 5, i < range.lowerBound { before[i] = p.text[range.lowerBound &- 1 &- i]; i &+= 1 }
        let end = min(p.contentEnd, range.upperBound &+ 5)
        buffer.setContext(before: before.span.extracting(0..<i), after: p.text.scalars(range.upperBound..<max(end, range.upperBound)).span)
    }

    /// Scripts written without spaces between words, whose lines are justified between any two characters.
    static func isIdeographic(_ s: Script) -> Bool {
        s == .han || s == .hiragana || s == .katakana || s == .bopomofo || s == .yi
    }

    // MARK: - Opportunities

    private func findOpportunities(_ p: inout Paragraph, _ scalars: Span<UInt32>) {
        let n = p.contentEnd, divides = !p.style.hyphenators.isEmpty
        var found = Opportunities(all: [], last: 0, visible: 0)
        found.all.reserveCapacity(lineStarts.count &+ 1)
        for start in lineStarts where start < n {
            // LS, VT and FF end a line but not the paragraph.
            let i = Int(start), isMandatory = p.text.boundary(i).contains(.mandatoryLine)
            if divides { found.divide(p, before: i, scalars) }
            found.add(i, isMandatory ? .mandatory : scalars[i &- 1] == 0xAD ? .hyphen : .word, scalars, contentEnd: i)
        }
        // White space goes to the line's end only as far as the last break before it.
        if divides { found.divide(p, before: n, scalars) }
        found.add(p.text.count, .end, scalars, contentEnd: n)
        p.opportunities = found.all
    }
    private struct Opportunities {
        var all: [BreakOpportunity], last: Int, visible: Int

        /// `contentEnd` is where the text before it ends, with the white space.
        mutating func add(_ i: Int, _ kind: BreakOpportunity.Kind, _ scalars: Span<UInt32>, contentEnd: Int) {
            var k = contentEnd
            while k > last, Paragraph.isTrimmed(scalars[k &- 1]) { k &-= 1 }
            if k > last { visible = k }
            last = contentEnd
            all.append(BreakOpportunity(position: i, visibleEnd: visible, kind: kind))
        }
        mutating func divide(_ p: borrowing Paragraph, before i: Int, _ scalars: Span<UInt32>) {
            p.forEachDivision(in: last..<i) { add($0, .hyphen, scalars, contentEnd: $0) }
        }
    }
}

extension Paragraph {
    /// How much room a line needs above and below its baseline for text or a box.
    /// - Parameter scale: That of the font, if it isn't as large as the style says.
    static func extent(_ m: FontMetrics, _ style: borrowing TextStyle, _ gravity: TextGravity, base: TextGravity, scale: Float? = nil, isBox: Bool) -> (ascent: Float, descent: Float) {
        let size = style.lineSize ?? style.size, s = style.fonts.sizing == .matched && style.lineSize == nil ? scale ?? size / m.unitsPerEm : size / m.unitsPerEm
        var up = m.ascender * s, down = -m.descender * s, gap = m.lineGap * s
        if isBox, let box = style.box { up = box.ascent; down = box.descent; gap = 0 }
        else if base.isAcross {
            up = gravity.isAcross ? size / 2 : (m.ascender - m.descender) * s / 2
            down = up
        } else if gravity == .north { swap(&up, &down) }
        else if gravity.isAcross { up = (up + down) / 2; down = up }
        switch style.lineHeight {
        case .natural: up += gap / 2; down += gap / 2
        case .multiple(let times): let extra = (times * size - up - down) / 2; up += extra; down += extra
        case .fixed(let h): let extra = (h - up - down) / 2; up += extra; down += extra
        }
        let raised = style.baselineOffset
        return (up + raised, down - raised)
    }
    /// How large an item is. It says how large a unit of its font is, which is exact for the size of its style and for whole sixteenths.
    @inline(__always) func size(of item: TextItem, _ style: borrowing TextStyle) -> Float {
        if style.fonts.sizing == .asStyled { return style.size }
        let size = item.scale * fonts[item.font].metrics.unitsPerEm
        return abs(size - style.size) < 0.01 ? style.size : (size * 16).rounded() / 16
    }
    /// How high a line is that has nothing on it.
    func emptyExtent(at scalar: Int) -> (ascent: Float, descent: Float) {
        let style = styleIndex(at: scalar), room = Self.extent(styles[style].fonts.fonts[0].metrics, styles[style], base.isAcross ? .south : styles[style].gravity ?? base, base: base, isBox: false)
        return (max(0, room.ascent), max(0, room.descent))
    }
}
