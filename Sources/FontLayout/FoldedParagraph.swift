// FontLayout/FoldedParagraph.swift
// What a layout keeps of a paragraph. A long text has hundreds of thousands of them, of which a reader sees a page. So they are folded: each is a few bytes per
// character, and is unfolded when somebody looks at it. Finding new lines needs only the places where they may end, which are kept apart.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// A place where a line may end, seen from the one before. Lengths are in 8192ths, which adds up to less than a thousandth on a line.
struct BreakMark: BitwiseCopyable, Sendable {
    static let unit = 8192.0
    let word: UInt64
    @inline(__always) init(_ word: UInt64) { self.word = word }

    /// Nothing if it is out of the ordinary.
    init?(visible: Double, trailing: Double, scalars: Int, bytes: Int, white: Int, kind: BreakOpportunity.Kind, isSafe: Bool) {
        let v = (visible * Self.unit).rounded(), t = (trailing * Self.unit).rounded(), k = kind == .word ? 0 : kind == .mandatory ? 1 : kind == .end ? 2 : 3
        guard v >= 0, v < 0x40_0000, t >= 0, t < 0x10_0000, 0...127 ~= scalars, 0...511 ~= bytes, 0...min(7, scalars) ~= white, k < 3 else { return nil }
        word = UInt64(v) | UInt64(t) &<< 22 | UInt64(scalars) &<< 42 | UInt64(bytes) &<< 49 | UInt64(white) &<< 58 | UInt64(k) &<< 61 | (isSafe ? 1 &<< 63 : 0)
    }
    @inline(__always) private func bits(_ from: UInt64, _ count: UInt64) -> Int { Int(truncatingIfNeeded: word &>> from & (1 &<< count &- 1)) }
    /// The width of the text since the last place, and of the white space at its end.
    @inline(__always) var visible: Int { bits(0, 22) }
    @inline(__always) var trailing: Int { bits(22, 20) }
    @inline(__always) var scalars: Int { bits(42, 7) }
    @inline(__always) var bytes: Int { bits(49, 9) }
    /// How many of the scalars are white space at the end.
    @inline(__always) var white: Int { bits(58, 3) }
    /// Whether the text goes on after it.
    @inline(__always) var isWord: Bool { bits(61, 2) == 0 }
    var kind: BreakOpportunity.Kind { bits(61, 2) == 0 ? .word : bits(61, 2) == 1 ? .mandatory : .end }
    /// Whether glyphs on both sides stay as they are when a line ends here.
    @inline(__always) var isSafe: Bool { word &>> 63 == 1 }
}

/// What a paragraph is apart from its text.
struct ParagraphHead: BitwiseCopyable, Sendable {
    var isRightToLeft: Bool
    /// How characters stand on its lines if nothing else is said. Those of vertical lines stand upright.
    let base: TextGravity
    /// Whether separators in it are taken for spaces.
    var isJoined = false
    let paragraphStyle: Int32
    /// The style of all of the text, unless there are runs of styles.
    var firstStyle: Int32 = 0
    /// Scalars before the paragraph separator.
    var contentEnd: Int32 = 0
}

/// A paragraph of a layout.
public struct FoldedParagraph: Sendable {
    /// Where it starts in the whole text.
    var start: Int
    private var bytes: Int32, scalars: Int32
    private var head: ParagraphHead
    private(set) var hasBoxes = false
    private var markCount: Int32 = 0, leadingTabs: Int32 = 0
    /// How high all of its lines are, if they are alike. Otherwise the first is negative.
    private var ascent: Float = -1, descent: Float = 0
    var looks: [Looks]
    /// The marks for finding lines, if that takes no more than adding up. Then come items, text and glyphs, as numbers of `values`.
    private var data: [UInt8] = []
    /// Shared with other paragraphs.
    fileprivate var values: [UInt64] = []
    var extras: [ParagraphExtras] = []
    /// The paragraph itself, if it is too long to be unfolded for a line.
    private(set) var kept: [Paragraph] = []

    /// Longer ones aren't folded.
    static let longest = 4096

    /// Bytes of the whole text, including the separator at the end.
    public var range: Range<Int> { start..<start &+ Int(bytes) }
    public var style: ParagraphStyle { looks[0].paragraphs[Int(head.paragraphStyle)] }
    public var isRightToLeft: Bool { head.isRightToLeft }
    var places: ParagraphPlaces { looks[0].places(Int(head.paragraphStyle)) }
    var count: Int { Int(scalars) }
    var contentEnd: Int { Int(head.contentEnd) }
    /// The style of its first character.
    var firstLook: TextStyle { looks[0].styles[extras.isEmpty || extras[0].styleRuns.isEmpty ? Int(head.firstStyle) : extras[0].styleRuns[0].style] }
    var marker: PlacedMarker? {
        get { extras.isEmpty ? nil : extras[0].marker }
        set { if extras.isEmpty { extras.append(ParagraphExtras()) }; extras[0].marker = newValue }
    }

    /// Keeps a paragraph as it is.
    /// - Parameter isLast: Whether nobody else will use the memory of its glyphs, which goes to the next paragraph otherwise.
    init(_ p: consuming Paragraph, isLast: Bool = false) {
        self.init(outside: p)
        p.extras = []
        if !isLast { p.glyphs.cells = p.glyphs.cells.map { $0 } }
        kept = [p]
    }

    /// Everything but the paragraph itself.
    private init(outside p: borrowing Paragraph) {
        start = p.offsets.start; bytes = Int32(truncatingIfNeeded: p.range.count); scalars = Int32(truncatingIfNeeded: p.text.count)
        head = p.head; looks = p.looks; extras = p.extras
        hasBoxes = p.items.contains { $0.kind == .box }
    }

    /// All of it.
    package var whole: Paragraph {
        var p: Paragraph
        if kept.isEmpty {
            p = Paragraph(ScalarOffsets(start: start, count: count), looks, head)
            p.extras = extras
            unfold(&p)
        } else {
            p = kept[0]
            p.offsets.start = start; p.extras = extras
        }
        return p
    }
    /// Lets `body` look at all of it, without a copy if it is there as it is.
    func withWhole<Result>(_ body: (borrowing Paragraph) -> Result) -> Result {
        if !kept.isEmpty, extras.isEmpty, kept[0].offsets.start == start { return body(kept.span[0]) }
        return body(whole)
    }
    /// Takes it out, so that there is only one of it.
    mutating func take() -> Paragraph {
        if kept.isEmpty { return whole }
        var p = Paragraph(ScalarOffsets(start: 0, count: 0), [], head)
        swap(&p, &kept[0]); swap(&p.extras, &extras)
        p.offsets.start = start
        kept = []
        return p
    }
}

// MARK: - Folding

/// Folds paragraphs. The scalars of a text, its glyphs with their widths and so on take few different values, so each is written once for many paragraphs,
/// and these have its number.
struct ParagraphFolder: Sendable {
    /// Numbers take one byte up to here, and then two.
    fileprivate static let short: UInt64 = 208, most = 208 &+ 48 &* 256
    /// The number of a value, plus one, by its hash.
    private var slots: [UInt16] = []
    private(set) var values: [UInt64] = []
    fileprivate var out: [UInt8] = []

    /// Whether a paragraph of that many glyphs may have more values than there are numbers left. Then those before must get theirs.
    func isFull(for p: Paragraph) -> Bool { values.count &+ 2 &* Self.values(of: p) > Self.most }
    /// The most values a paragraph can add.
    fileprivate static func values(of p: Paragraph) -> Int { p.text.count &+ 1 &+ p.glyphs.count &+ p.glyphs.shifts.count &+ p.items.count &* 3 }

    fileprivate mutating func start() {
        if slots.isEmpty { slots = [UInt16](repeating: 0, count: 16384) }
        out.removeAll(keepingCapacity: true)
    }
    /// Gives paragraphs that were folded one after the other what they share.
    mutating func finish(_ count: Int, _ paragraph: (Int, [UInt64]) -> Void) {
        if values.isEmpty { return }
        let all = values.map { $0 }
        for i in 0..<count { paragraph(i, all) }
        values.removeAll(keepingCapacity: true)
        for i in slots.indices { slots[i] = 0 }
    }

    fileprivate mutating func add(_ v: UInt64) {
        var at = Int(truncatingIfNeeded: (v &* 0x9E37_79B9_7F4A_7C15) &>> 50)
        while slots[at] != 0, values[Int(slots[at]) &- 1] != v { at = (at &+ 1) & 16383 }
        if slots[at] == 0 { values.append(v); slots[at] = UInt16(truncatingIfNeeded: values.count) }
        let n = UInt64(slots[at] &- 1)
        if n < Self.short { out.append(UInt8(truncatingIfNeeded: n)) }
        else { out.append(UInt8(truncatingIfNeeded: Self.short &+ (n &- Self.short) &>> 8)); out.append(UInt8(truncatingIfNeeded: n &- Self.short)) }
    }
    fileprivate mutating func add(count n: Int) {
        var n = UInt(bitPattern: n)
        while n > 0x7F { out.append(UInt8(truncatingIfNeeded: n) | 0x80); n &>>= 7 }
        out.append(UInt8(truncatingIfNeeded: n))
    }
    fileprivate mutating func add(raw v: UInt64, _ size: Int = 8) { for k in 0..<size { out.append(UInt8(truncatingIfNeeded: v &>> UInt64(k &* 8))) } }
}

/// Reads what a `ParagraphFolder` wrote.
private struct FoldReader: ~Escapable {
    private let bytes: Span<UInt8>, values: Span<UInt64>
    private var at: Int
    @_lifetime(copy bytes, copy values)
    init(_ bytes: Span<UInt8>, _ values: Span<UInt64>, from at: Int) { self.bytes = bytes; self.values = values; self.at = at }

    @inline(__always) mutating func byte() -> UInt8 { at &+= 1; return bytes[at &- 1] }
    @inline(__always) mutating func value() -> UInt64 {
        let b = UInt64(byte())
        return values[Int(b < ParagraphFolder.short ? b : ParagraphFolder.short &+ (b &- ParagraphFolder.short) &<< 8 &+ UInt64(byte()))]
    }
    mutating func count() -> Int {
        var n: UInt = 0, shift: UInt = 0
        while true { let b = byte(); n |= UInt(b & 0x7F) &<< shift; if b < 0x80 { return Int(bitPattern: n) }; shift &+= 7 }
    }
    /// The next item, after one that ends with `scalar` and `glyph`.
    mutating func item(_ scalar: inout Int, _ glyph: inout Int) -> TextItem {
        let item = TextItem(values: (value(), value(), value()), scalar..<scalar &+ count(), glyph..<glyph &+ count())
        scalar = item.scalars.upperBound; glyph = item.glyphs.upperBound
        return item
    }
}

extension FoldedParagraph {
    /// Folds a paragraph, or keeps it if it is long, was made of damaged text or is unusual in other ways. It can't be unfolded until the folder has finished.
    init(folding p: Paragraph, with folder: inout ParagraphFolder) {
        self.init(outside: p)
        let n = p.text.count
        var length = 0, isInOrder = n <= Self.longest && p.glyphs.count <= 2 &* Self.longest, at = 0, g = 0
        if isInOrder { for i in 0..<n { length &+= Self.length(p.text[i]) } }
        for item in p.items {
            isInOrder = isInOrder && item.scalars.lowerBound == at && (item.kind != .text || item.glyphs.lowerBound == g)
            at = item.scalars.upperBound
            if item.kind == .text { g = item.glyphs.upperBound }
        }
        guard isInOrder, length == Int(bytes), folder.values.count &+ ParagraphFolder.values(of: p) <= ParagraphFolder.most else { self = FoldedParagraph(p); return }

        folder.start()
        findMarks(p, &folder)
        if !extras.isEmpty {
            // They are found again.
            extras[0].tabs = []
            if extras[0].isEmpty { extras = [] }
        }
        if markCount == 0 {
            if extras.isEmpty { extras.append(ParagraphExtras()) }
            extras[0].opportunities = p.opportunities.map { $0 }
        }
        folder.add(count: p.items.count)
        for item in p.items {
            let (a, b, c) = item.values
            folder.add(a); folder.add(b); folder.add(c)
            folder.add(count: item.scalars.count); folder.add(count: item.glyphs.count)
        }
        folder.add(count: p.text.isWide ? 1 : 0)
        let units = p.text.units.span
        if p.text.isWide { for i in 0...n { folder.add(UInt64(units[i &* 2]) | UInt64(units[i &* 2 &+ 1]) &<< 16) } }
        else { for i in 0...n { folder.add(UInt64(units[i])) } }
        let row = p.glyphs, cells = row.cells.span, clusters = row.clusters.span, shifts = row.shifts.span
        folder.add(count: cells.count); folder.add(count: clusters.count); folder.add(count: shifts.count)
        for i in 0..<cells.count { folder.add(UInt64(cells[i].word) | UInt64(cells[i].advance.bitPattern) &<< 32) }
        var last: Int32 = 0
        for i in 0..<clusters.count {
            // Mostly the next one, or the one before.
            let by = clusters[i] &- last
            if by > -128, by < 128 { folder.out.append(UInt8(truncatingIfNeeded: by)) } else { folder.out.append(0x80); folder.add(raw: UInt64(UInt32(bitPattern: by)), 4) }
            last = clusters[i]
        }
        for i in 0..<shifts.count { folder.add(UInt64(shifts[i].along.bitPattern) | UInt64(shifts[i].across.bitPattern) &<< 32) }
        data = folder.out.map { $0 }
    }
    /// Folds one paragraph by itself, or keeps it.
    init(_ p: Paragraph, folds: Bool, with folder: inout ParagraphFolder) {
        if !folds { self.init(p); return }
        var made = FoldedParagraph(folding: p, with: &folder)
        folder.finish(1) { made.values = $1 }
        self = made
    }
    /// Gives paragraphs what they share.
    static func finish(_ all: inout [FoldedParagraph], from first: Int, _ folder: inout ParagraphFolder) {
        folder.finish(all.count &- first) { if all[first &+ $0].kept.isEmpty { all[first &+ $0].values = $1 } }
    }

    /// Bytes of a scalar in UTF-8.
    @inline(__always) private static func length(_ c: UInt32) -> Int { c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x1_0000 ? 3 : 4 }

    private func unfold(_ p: inout Paragraph) {
        let n = count
        var from = FoldReader(data.span, values.span, from: Int(markCount) &* 8)
        let itemCount = from.count()
        var scalar = 0, glyph = 0, tabs: [Int] = []
        p.items.reserveCapacity(itemCount)
        for _ in 0..<itemCount {
            let item = from.item(&scalar, &glyph)
            if item.kind == .tab { tabs.append(item.scalars.lowerBound) }
            p.items.append(item)
        }
        p.tabs = tabs
        let isWide = from.count() == 1
        var units: [UInt16] = []
        units.append(addingCapacity: isWide ? n &* 2 &+ 2 : n &+ 1) { out in
            for _ in 0...n { let v = from.value(); out.append(UInt16(truncatingIfNeeded: v)); if isWide { out.append(UInt16(truncatingIfNeeded: v &>> 16)) } }
        }
        p.text = PackedText(units: units, isWide: isWide)
        if Int(bytes) != n {
            var at = 0
            p.offsets.reserve(n &+ 1)
            for i in 0..<n { p.offsets.append(at, of: i); at &+= Self.length(p.text[i]) }
            p.offsets.append(at, of: n)
        }

        let glyphs = from.count(), clusters = from.count(), shifts = from.count()
        var row = GlyphRow()
        row.cells.append(addingCapacity: glyphs) { out in
            for _ in 0..<glyphs { let v = from.value(); out.append(GlyphRow.Cell(word: UInt32(truncatingIfNeeded: v), advance: Float(bitPattern: UInt32(truncatingIfNeeded: v &>> 32)))) }
        }
        row.even = Int32(truncatingIfNeeded: glyphs &- clusters)
        if clusters > 0 {
            row.clusters.reserveCapacity(clusters)
            var last: Int32 = 0
            for _ in 0..<clusters {
                let b = from.byte()
                if b != 0x80 { last &+= Int32(Int8(bitPattern: b)) } else { var by: UInt32 = 0; for k in 0..<4 { by |= UInt32(from.byte()) &<< UInt32(k &* 8) }; last &+= Int32(bitPattern: by) }
                row.clusters.append(last)
            }
        }
        if shifts > 0 {
            row.shifts.reserveCapacity(shifts)
            var g = 0
            for _ in 0..<shifts {
                let v = from.value()
                while row.cells[g].word & GlyphRow.shifted == 0 { g &+= 1 }
                row.shifts.append(GlyphRow.Shift(glyph: Int32(truncatingIfNeeded: g), along: Float(bitPattern: UInt32(truncatingIfNeeded: v)), across: Float(bitPattern: UInt32(truncatingIfNeeded: v &>> 32))))
                g &+= 1
            }
        }
        p.glyphs = row
        p.addUp()
        if markCount == 0 { p.opportunities = p.extras[0].opportunities; p.extras[0].opportunities = [] }
        else {
            var at = 0
            let marks = data.span.bytes
            p.opportunities = (0..<Int(markCount)).map { BreakMark(marks.load(fromByteOffset: $0 &* 8, as: UInt64.self)) }
                .map { m in at &+= m.scalars; return BreakOpportunity(position: at, visibleEnd: at &- m.white, kind: m.kind) }
        }
    }

    /// Writes down how far it is from one place where a line may end to the next, if that is all there is to know.
    private mutating func findMarks(_ p: Paragraph, _ folder: inout ParagraphFolder) {
        // Tabs at the start are as wide as they are, whatever line comes of it.
        var tabs = 0
        for item in p.items {
            if item.kind == .tab, item.scalars.lowerBound == tabs, item.scalars.count == 1 { tabs &+= 1 } else if item.kind != .text { return }
        }
        if tabs > 0, !p.style.tabStops.isEmpty || tabs == p.text.count { return }
        var none: [Float] = []
        func reach(_ i: Int) -> Double { tabs == 0 ? p.pen(i) : p.measure(0..<i, indent: Double(p.places.firstIndent), tabWidths: &none) }
        var last = 0, pen = 0.0, offset = p.offsets.start
        for o in p.opportunities {
            let at = o.position, visible = max(o.visibleEnd, 0), seen = reach(visible), end = reach(at), next = p.offsets[at]
            guard visible >= last, let mark = BreakMark(visible: seen - pen, trailing: end - seen, scalars: at &- last, bytes: next &- offset, white: at &- visible, kind: o.kind, isSafe: p.isSafe(at)) else {
                folder.out.removeAll(keepingCapacity: true)
                return
            }
            folder.add(raw: mark.word)
            last = at; pen = end; offset = next
        }
        markCount = Int32(truncatingIfNeeded: p.opportunities.count); leadingTabs = Int32(truncatingIfNeeded: tabs)
        if let first = p.items.first {
            if p.items.allSatisfy({ $0.ascent == first.ascent && $0.descent == first.descent }) { ascent = max(0, first.ascent); descent = max(0, first.descent) }
        } else {
            let size = p.emptyExtent(at: 0)
            ascent = size.ascent; descent = size.descent
        }
    }
}

// MARK: - Lines

extension FoldedParagraph {
    /// Adds the lines of the paragraph, `room` wide, by adding up widths. Returns whether that was possible: where glyphs change at the end of a line or a word has
    /// to be broken, it isn't, and no lines are added.
    /// - Parameter values: What the folder has, if it hasn't finished.
    func addLines(_ index: Int, room: Double, to lines: inout [TextLine], fragments: Int, values: [UInt64]? = nil) -> Bool {
        let markCount = Int(markCount)
        if markCount == 0 { return false }
        let places = places
        guard !places.stretchesArabic, places.wrapping == .greedy || places.wrapping == .none else { return false }
        let marks = data.span.bytes, first = lines.count, isUnbounded = places.wrapping == .none || room == .infinity
        // Reshaping at the line's ends changes little. How much is little is said in `nextBreak`.
        var slack = 0
        if !isUnbounded {
            var size: Float = 0
            if extras.isEmpty { size = looks[0].styles[Int(head.firstStyle)].size } else { for s in looks[0].styles { size = max(size, s.size) } }
            slack = Int(max(room * 0.125, 2 * Double(size)) * BreakMark.unit)
        }
        var k = 0, start = 0, offset = self.start
        // How high its parts are, if not all are alike, and where each ends.
        var heights: [(end: Int, ascent: Float, descent: Float)] = [], h = 0
        if ascent < 0 {
            let values = values ?? self.values
            var from = FoldReader(data.span, values.span, from: markCount &* 8), scalar = 0, glyph = 0
            for _ in 0..<from.count() { let item = from.item(&scalar, &glyph); heights.append((scalar, item.ascent, item.descent)) }
        }
        repeat {
            // As in `fits`.
            let limit = isUnbounded ? Int.max &>> 1 : Int((max(-1e6, min(1e6, room - (k == 0 ? Double(places.firstIndent) : 0))) + 0.015625) * BreakMark.unit)
            var pen = 0, scalar = start, byte = offset, best = (width: -1, scalar: 0, white: 0, byte: 0, isSafe: true)
            while k < markCount {
                let m = BreakMark(marks.load(fromByteOffset: k &* 8, as: UInt64.self)), w = pen &+ m.visible
                if w > limit &- 16 {
                    if w > limit &+ 16, m.isSafe { break }
                    lines.removeSubrange(first...)
                    return false
                }
                if !m.isSafe, w > limit &- slack { lines.removeSubrange(first...); return false }
                pen = w &+ m.trailing; scalar &+= m.scalars; byte &+= m.bytes
                best = (w, scalar, m.white, byte, m.isSafe)
                k &+= 1
                if !m.isWord { break }
            }
            guard best.width >= 0, best.isSafe, start > 0 || leadingTabs == 0 || k > leadingTabs else { lines.removeSubrange(first...); return false }
            var up = ascent, down = descent
            if up < 0 {
                // From everything on the line.
                up = 0
                while h < heights.count &- 1, heights[h].end <= start { h &+= 1 }
                for i in h..<heights.count where i == h || heights[i &- 1].end < scalar { up = max(up, heights[i].ascent); down = max(down, heights[i].descent) }
            }
            if places.changesHeight { (up, down) = style.lineHeight(up, down) }
            lines.append(TextLine(range: offset..<byte, paragraph: index, isRightToLeft: head.isRightToLeft, isTruncated: false, width: Float(Double(best.width) / BreakMark.unit),
                                  ascent: up, descent: down + places.lineSpacing, scalars: start..<scalar, visibleEnd: scalar &- best.white, fragments: fragments..<fragments))
            start = scalar; offset = byte
        } while k < markCount
        return true
    }
}
