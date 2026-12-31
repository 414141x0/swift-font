// FontLayout/ParagraphStorage.swift
// What paragraphs keep of every character, in as few bytes as it takes. A long text has millions of characters and hundreds of thousands of paragraphs, of which
// a reader sees a page.

import FontCore
import FontShaper
import FontUnicode

/// A range in half the room. Nothing within a paragraph or a layout is counted in more than 32 bits.
struct SmallRange: BitwiseCopyable, Sendable {
    var low: Int32, high: Int32
    @inline(__always) init(_ r: Range<Int>) { low = Int32(truncatingIfNeeded: r.lowerBound); high = Int32(truncatingIfNeeded: r.upperBound) }
    @inline(__always) var range: Range<Int> { Int(low)..<Int(max(low, high)) }
}

/// The scalars of a paragraph, and where characters, lines and glyphs may be parted. Two bytes for each scalar if it is all Latin-1, four if not.
struct PackedText: Sendable {
    /// A scalar with its boundaries above. In a wide text two units, the lower half first.
    var units: [UInt16] = []
    private(set) var isWide = false
    /// Without the end, which has boundaries but no scalar.
    var count: Int { (isWide ? units.count / 2 : units.count) &- 1 }
    var isEmpty: Bool { count <= 0 }

    /// `boundaries` has one more.
    init(_ scalars: Span<UInt32>, _ boundaries: Span<TextBoundary>) {
        let n = scalars.count
        var all: UInt32 = 0
        for i in 0..<n { all |= scalars[i] }
        isWide = all >= 0x100
        let isWide = isWide
        units.append(addingCapacity: isWide ? n &* 2 &+ 2 : n &+ 1) { out in
            for i in 0...n {
                let c = i < n ? scalars[i] : 0, b = UInt16(boundaries[i].rawValue) &<< 8
                if isWide { out.append(UInt16(truncatingIfNeeded: c)); out.append(UInt16(truncatingIfNeeded: c &>> 16) | b) } else { out.append(UInt16(truncatingIfNeeded: c) | b) }
            }
        }
    }
    init(units: [UInt16] = [], isWide: Bool = false) { self.units = units; self.isWide = isWide }

    @inline(__always) subscript(_ i: Int) -> UInt32 { isWide ? UInt32(units[i &* 2]) | UInt32(units[i &* 2 &+ 1] & 0xFF) &<< 16 : UInt32(units[i] & 0xFF) }
    @inline(__always) func boundary(_ i: Int) -> TextBoundary { TextBoundary(rawValue: UInt8(truncatingIfNeeded: units[isWide ? i &* 2 &+ 1 : i] &>> 8)) }
    @inline(__always) mutating func insert(_ b: TextBoundary, at i: Int) { units[isWide ? i &* 2 &+ 1 : i] |= UInt16(b.rawValue) &<< 8 }
    @inline(__always) mutating func remove(_ b: TextBoundary, at i: Int) { units[isWide ? i &* 2 &+ 1 : i] &= ~(UInt16(b.rawValue) &<< 8) }

    func scalars(_ range: Range<Int>) -> [UInt32] { range.map { self[$0] } }
    var scalars: [UInt32] { isEmpty ? [] : scalars(0..<count) }
    var boundaries: [TextBoundary] { (0...count).map { boundary($0) } }

    private func places(_ range: Range<Int>) -> Range<Int> { isWide ? range.lowerBound &* 2..<range.upperBound &* 2 : range }
    private mutating func widen() {
        if isWide { return }
        var new: [UInt16] = []
        new.reserveCapacity(units.count &* 2)
        for u in units { new.append(u & 0xFF); new.append(u & 0xFF00) }
        units = new; isWide = true
    }

    /// Part of it. What comes after is taken for its end.
    func part(_ range: Range<Int>) -> PackedText {
        var out = PackedText()
        out.isWide = isWide
        out.units = Array(units[places(range.lowerBound..<range.upperBound &+ 1)])
        let end = out.places(range.count..<range.count &+ 1)
        if isWide { out.units[end.lowerBound] = 0 }
        out.units[end.upperBound &- 1] &= 0xFF00
        return out
    }
    /// Puts part of another text in the place of some of this.
    mutating func replace(_ range: Range<Int>, with other: PackedText, _ part: Range<Int>) {
        var other = other
        if isWide != other.isWide { widen(); other = other.part(part); other.widen(); units.replaceSubrange(places(range), with: other.units.dropLast(2)); return }
        units.replaceSubrange(places(range), with: other.units[places(part)])
    }
}

/// Byte offsets of the scalars of a paragraph.
struct ScalarOffsets: Sendable {
    /// Where the paragraph starts in the whole text.
    var start: Int
    private var number: Int32
    /// Empty if each scalar is one byte. Otherwise 68 bytes for every 64 scalars, and the end: the offset of the first from `start`, and how far each is from that.
    private var steps: [UInt8] = []
    /// The number of scalars.
    var count: Int { get { Int(number) } set { number = Int32(truncatingIfNeeded: newValue) } }

    init(start: Int, count: Int) { self.start = start; number = Int32(truncatingIfNeeded: count) }

    @inline(__always) private func corner(_ at: Int) -> Int { Int(steps[at]) | Int(steps[at &+ 1]) &<< 8 | Int(steps[at &+ 2]) &<< 16 | Int(steps[at &+ 3]) &<< 24 }
    @inline(__always) subscript(_ i: Int) -> Int {
        if steps.isEmpty { return start &+ i }
        let at = (i &>> 6) &* 68
        return start &+ corner(at) &+ Int(steps[at &+ 4 &+ i & 63])
    }

    /// Takes the offset of scalar *i*, the next one, or of the end.
    @inline(__always)
    mutating func append(_ offset: Int, of i: Int) {
        if i & 63 == 0 { for k in 0..<4 { steps.append(UInt8(truncatingIfNeeded: offset &>> (k &* 8))) } }
        steps.append(UInt8(truncatingIfNeeded: offset &- corner((i &>> 6) &* 68)))
    }
    /// Takes the offsets of `n` scalars of one byte each.
    mutating func append(_ offset: Int, of i: Int, run n: Int) {
        var k = 0
        while k < n {
            append(offset &+ k, of: i &+ k)
            let by = steps[steps.count &- 1], more = min(n &- k, 64 &- (i &+ k) & 63) &- 1
            if more > 0 { steps.append(addingCapacity: more) { out in for j in 1...more { out.append(by &+ UInt8(truncatingIfNeeded: j)) } } }
            k &+= more &+ 1
        }
    }
    mutating func reserve(_ n: Int) { steps.reserveCapacity(n &+ (n / 64 &+ 1) &* 4) }
    /// Puts offsets of others in the place of some. Those that follow are `growth` further on.
    mutating func replace(_ range: Range<Int>, with other: ScalarOffsets, _ part: Range<Int>, growth: Int) {
        if steps.isEmpty, other.steps.isEmpty { count &+= part.count &- range.count; return }
        let old = self, first = old.steps.isEmpty ? 0 : range.lowerBound & ~63, more = part.count &- range.count, end = old.count &+ more &+ 1
        steps = []
        reserve(end)
        steps.append(contentsOf: old.steps[..<((first &>> 6) &* 68)])
        for i in first..<range.lowerBound { append(old[i] &- start, of: i) }
        for (k, i) in part.enumerated() { append(other[i] &- start, of: range.lowerBound &+ k) }
        count = old.count &+ more
        // Whole stretches of the rest move together: between two corners, old or new, everything does by the same.
        var i = range.upperBound &+ more
        while i < end {
            let from = i &- more
            append(old[from] &- start &+ growth, of: i)
            i &+= 1
            let n = min(end &- i, (64 &- i & 63) & 63, (64 &- (from &+ 1) & 63) & 63)
            if n > 0 {
                let by = steps[steps.count &- 1]
                if old.steps.isEmpty { for k in 1...n { steps.append(by &+ UInt8(truncatingIfNeeded: k)) } }
                else {
                    let at = (from &>> 6) &* 68 &+ 4 &+ from & 63, less = by &- old.steps[at], source = old.steps.span
                    steps.append(addingCapacity: n) { out in for k in 1...n { out.append(source[at &+ k] &+ less) } }
                }
                i &+= n
            }
        }
    }
    func part(_ range: Range<Int>) -> ScalarOffsets {
        var out = ScalarOffsets(start: self[range.lowerBound], count: range.count)
        if !steps.isEmpty { out.reserve(range.count &+ 1); for i in 0...range.count { out.append(self[range.lowerBound &+ i] &- out.start, of: i) } }
        return out
    }

    /// The scalar at a byte offset; offsets inside a character round down.
    func scalar(at offset: Int) -> Int {
        if steps.isEmpty { return min(max(offset &- start, 0), count) }
        return max(0, partitionPoint(count &+ 1) { self[$0] <= offset } &- 1)
    }
}

/// The glyphs of a paragraph, in 8 bytes each for most text: as long as every character has one and nothing is moved.
struct GlyphRow: Sendable {
    struct Cell: BitwiseCopyable, Sendable {
        /// The glyph, with the bits above.
        var word: UInt32
        var advance: Float
    }
    struct Shift: BitwiseCopyable, Sendable { var glyph: Int32, along: Float, across: Float }
    /// Among the bits: there is a shift.
    static let shifted: UInt32 = 0x8000_0000

    var cells: [Cell] = []
    /// Up to here, the cluster of each glyph is its number. `clusters` has those that follow.
    var plain: Int { Int(even) }
    var even: Int32 = 0
    var clusters: [Int32] = []
    /// By glyph.
    var shifts: [Shift] = []

    var count: Int { cells.count }
    @inline(__always) func advance(_ i: Int) -> Float { cells[i].advance }
    @inline(__always) func cluster(_ i: Int) -> Int { i < plain ? i : Int(clusters[i &- plain]) }

    subscript(_ i: Int) -> LayoutGlyph {
        @inline(__always) get {
            let c = cells[i]
            var g = LayoutGlyph(id: c.word & 0xFF_FFFF, cluster: Int32(truncatingIfNeeded: cluster(i)), advance: c.advance, along: 0, across: 0, bits: UInt8(truncatingIfNeeded: c.word &>> 24) & 0x7F)
            if c.word & Self.shifted != 0 { let s = shifts[shift(i)]; g.along = s.along; g.across = s.across }
            return g
        }
        set {
            let had = cells[i].word & Self.shifted != 0, has = newValue.along != 0 || newValue.across != 0
            cells[i] = Cell(word: newValue.id & 0xFF_FFFF | UInt32(newValue.bits) &<< 24 | (has ? Self.shifted : 0), advance: newValue.advance)
            if cluster(i) != Int(newValue.cluster) { spell(from: i); clusters[i &- plain] = newValue.cluster }
            if had || has {
                let k = shift(i), new = Shift(glyph: Int32(truncatingIfNeeded: i), along: newValue.along, across: newValue.across)
                if had, has { shifts[k] = new } else if has { shifts.insert(new, at: k) } else { shifts.remove(at: k) }
            }
        }
    }
    /// Where the shift of a glyph is, or would be.
    private func shift(_ i: Int) -> Int { partitionPoint(shifts.count) { Int(shifts[$0].glyph) < i } }
    /// Writes down the clusters from a glyph on.
    private mutating func spell(from i: Int) {
        guard i < plain else { return }
        clusters.insert(contentsOf: (i..<plain).lazy.map { Int32(truncatingIfNeeded: $0) }, at: 0)
        even = Int32(truncatingIfNeeded: i)
    }

    mutating func reserve(_ n: Int) { cells.reserveCapacity(n) }
    @inline(__always)
    mutating func append(_ g: LayoutGlyph) {
        let has = g.along != 0 || g.across != 0, i = cells.count
        cells.append(Cell(word: g.id & 0xFF_FFFF | UInt32(g.bits) &<< 24 | (has ? Self.shifted : 0), advance: g.advance))
        if clusters.isEmpty, Int(g.cluster) == i { even &+= 1 } else { clusters.append(g.cluster) }
        if has { shifts.append(Shift(glyph: Int32(truncatingIfNeeded: i), along: g.along, across: g.across)) }
    }
    /// Drops all from a glyph on.
    mutating func cut(at i: Int) {
        guard i < count else { return }
        cells.removeSubrange(i...)
        if i <= plain { even = Int32(truncatingIfNeeded: i); clusters = [] } else { clusters.removeSubrange((i &- plain)...) }
        if !shifts.isEmpty { shifts.removeSubrange(shift(i)...) }
    }

    /// Puts other glyphs in the place of some. From `start` on, those of characters from `limit` on, which weren't replaced, belong to characters `growth` further on.
    mutating func replace(_ range: Range<Int>, with new: [LayoutGlyph], from start: Int, limit: Int, growth: Int) {
        let more = new.count &- range.count
        // Mostly there still is one for each character.
        var isPlain = more == growth && plain >= range.upperBound && range.upperBound >= limit && start >= range.lowerBound
        for i in new.indices where isPlain && Int(new[i].cluster) != range.lowerBound &+ i { isPlain = false }
        if !isPlain { spell(from: min(start, range.lowerBound)) }
        cells.replaceSubrange(range, with: new.lazy.map { Cell(word: $0.id & 0xFF_FFFF | UInt32($0.bits) &<< 24 | ($0.along != 0 || $0.across != 0 ? Self.shifted : 0), advance: $0.advance) })
        if !shifts.isEmpty || new.contains(where: { $0.along != 0 || $0.across != 0 }) {
            let a = shift(range.lowerBound), b = shift(range.upperBound)
            var added: [Shift] = []
            for (i, g) in new.enumerated() where g.along != 0 || g.across != 0 { added.append(Shift(glyph: Int32(truncatingIfNeeded: range.lowerBound &+ i), along: g.along, across: g.across)) }
            if more != 0 { for i in b..<shifts.count { shifts[i].glyph &+= Int32(truncatingIfNeeded: more) } }
            shifts.replaceSubrange(a..<b, with: added)
        }
        let limit = Int32(truncatingIfNeeded: limit), by = Int32(truncatingIfNeeded: growth), after = range.lowerBound &+ new.count
        if isPlain { even &+= by }
        else { clusters.replaceSubrange(range.lowerBound &- plain..<range.upperBound &- plain, with: new.lazy.map { $0.cluster }) }
        if growth != 0 {
            let plain = plain
            var c = clusters.mutableSpan
            for i in 0..<c.count where (i &+ plain < range.lowerBound ? i &+ plain >= start : i &+ plain >= after) && c[i] >= limit { c[i] &+= by }
        }
        // What was out of step may no longer be.
        var k = 0
        while k < clusters.count, Int(clusters[k]) == plain &+ k { k &+= 1 }
        if k > 0 { clusters.removeSubrange(..<k); even &+= Int32(truncatingIfNeeded: k) }
    }
}

/// What few paragraphs have.
struct ParagraphExtras: Sendable {
    /// Empty if all are 0.
    var levels: [UInt8] = []
    /// Where styles start, and their index in `styles`. Empty if there is but one, which is `firstStyle`.
    var styleRuns: [(start: Int, style: Int)] = []
    /// What is shown instead of each scalar. Empty if they all are what they are.
    var shown: [ScalarTriple] = []
    /// What stands before the first line of an item in a list. At most one.
    private var markers: [PlacedMarker] = []
    var marker: PlacedMarker? { get { markers.first } set { markers = newValue.map { [$0] } ?? [] } }
    var tabs: [Int] = []
    /// Text beside line breaks that looks different because of the break, by the position of the break.
    var starts: [Int: Edge] = [:]
    var ends: [Int: Edge] = [:]
    /// Hyphens for the ends of lines, by item.
    var hyphens: [Int: Edge] = [:]
    /// Where lines may end, while the paragraph is folded and finding out takes more than adding up.
    var opportunities: [BreakOpportunity] = []

    var isEmpty: Bool {
        levels.isEmpty && styleRuns.isEmpty && shown.isEmpty && markers.isEmpty && tabs.isEmpty && starts.isEmpty && ends.isEmpty && hyphens.isEmpty && opportunities.isEmpty
    }
}

extension Paragraph {
    var styles: [TextStyle] { get { looks[0].styles } set { looks[0].styles = newValue } }
    var fonts: [TextFont] { get { looks[0].fonts } set { looks[0].fonts = newValue } }

    /// Changes them in place.
    mutating func extend<R>(_ body: (inout ParagraphExtras) -> R) -> R {
        if extras.isEmpty { extras.append(ParagraphExtras()) }
        return body(&extras[0])
    }
    var levels: [UInt8] { get { extras.isEmpty ? [] : extras[0].levels } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.levels = newValue } } } }
    var styleRuns: [(start: Int, style: Int)] { get { extras.isEmpty ? [] : extras[0].styleRuns } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.styleRuns = newValue } } } }
    var shown: [ScalarTriple] { get { extras.isEmpty ? [] : extras[0].shown } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.shown = newValue } } } }
    var tabs: [Int] { get { extras.isEmpty ? [] : extras[0].tabs } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.tabs = newValue } } } }
    var marker: PlacedMarker? { get { extras.isEmpty ? nil : extras[0].marker } set { if !extras.isEmpty || newValue != nil { extend { $0.marker = newValue } } } }
    var starts: [Int: Edge] { get { extras.isEmpty ? [:] : extras[0].starts } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.starts = newValue } } } }
    var ends: [Int: Edge] { get { extras.isEmpty ? [:] : extras[0].ends } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.ends = newValue } } } }
    var hyphens: [Int: Edge] { get { extras.isEmpty ? [:] : extras[0].hyphens } set { if !extras.isEmpty || !newValue.isEmpty { extend { $0.hyphens = newValue } } } }

    var hasTabs: Bool { !extras.isEmpty && !extras[0].tabs.isEmpty }

    // MARK: - How far text reaches

    /// How far the text before scalar *i* reaches, had it no line breaks.
    ///
    /// The sum up to every 16th scalar is kept. Adding `Float`s as `Double`s loses nothing, so it doesn't matter how a sum is divided.
    @inline(__always)
    func pen(_ i: Int) -> Double {
        let k = i &>> 4
        var x = k > 0 ? sums[k &- 1] : 0, at = k &<< 4
        if widths.isEmpty { let end = min(i, contentEnd); while at < end { x += Double(glyphs.advance(at)); at &+= 1 } }
        else { while at < i { x += Double(widths[at]); at &+= 1 } }
        return x
    }
    /// The last scalar that text of a given width reaches, if it reaches scalar *i*.
    func scalar(before limit: Double, from i: Int) -> Int {
        var k = i &>> 4
        while k < sums.count, sums[k] < limit { k &+= 1 }
        var at = max(i, k &<< 4), x = pen(at)
        while at < text.count {
            x += Double(widths.isEmpty ? at < contentEnd ? glyphs.advance(at) : 0 : widths[at])
            if x >= limit { break }
            at &+= 1
        }
        return at
    }
    /// The width of the text in a range.
    @inline(__always) func reach(_ r: Range<Int>) -> Double { pen(r.upperBound) - pen(r.lowerBound) }

    /// Whether each character has one glyph, which has its width.
    private var isOneToOne: Bool {
        var end = 0
        for i in items where i.kind == .text { end = max(end, i.glyphs.upperBound) }
        return end == contentEnd && glyphs.plain >= contentEnd
    }
    /// Finds the widths of all characters.
    mutating func addUp() {
        widths = []
        if !isOneToOne {
            var w = [Float](repeating: 0, count: text.count)
            for i in items {
                if i.kind == .text { for g in i.glyphs { w[glyphs.cluster(g)] += glyphs.advance(g) } }
                else if i.kind == .box { w[i.scalars.lowerBound] = styles[i.style].box?.width ?? 0 }
            }
            widths = w
        }
        addUp(from: 0)
    }
    /// Follows a change of the widths from a scalar on.
    mutating func addUp(from i: Int) {
        var k = i &>> 4, x = k > 0 ? sums[k &- 1] : 0
        let n = text.count &>> 4
        if k < sums.count { sums.removeSubrange(k...) }
        guard k < n else { return }
        sums.reserveCapacity(n)
        while k < n {
            let at = k &<< 4
            if widths.isEmpty { for g in at..<max(at, min(at &+ 16, contentEnd)) { x += Double(glyphs.advance(g)) } }
            else { for i in at..<at &+ 16 { x += Double(widths[i]) } }
            sums.append(x)
            k &+= 1
        }
    }
    /// Takes the widths of `part` of another paragraph for those in `core`, once everything else has been changed.
    mutating func replaceWidths(_ core: Range<Int>, with w: Paragraph, _ part: Range<Int>) {
        if isOneToOne { widths = [] }
        else if widths.isEmpty { addUp(); return }
        else { widths.replaceSubrange(core, with: part.lazy.map { w.widths.isEmpty ? $0 < w.contentEnd ? w.glyphs.advance($0) : 0 : w.widths[$0] }) }
        addUp(from: core.lowerBound)
    }
}
