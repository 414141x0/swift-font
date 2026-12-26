// FontLayout/SingleLines.swift
// Lines made one at a time, for those who decide themselves where lines end and where they go.

import FontCore
import FontParser
import FontPhrases
import FontShaper
import FontUnicode

/// What stands for text that is left out.
package enum LineMark: Sendable {
    case text([UInt32])
    /// Room for something that isn't drawn with the line.
    case room(Float)
}

/// Numbers of glyphs that are next to each other on a line, though they needn't be in the paragraph.
package struct GlyphIndices: Sequence, Sendable {
    private var parts: [Range<Int>]
    package private(set) var count: Int
    init(_ r: Range<Int>) { parts = [r]; count = r.count }
    mutating func append(_ o: GlyphIndices) { parts += o.parts; count &+= o.count }
    package var isEmpty: Bool { count == 0 }
    package subscript(_ i: Int) -> Int {
        var i = i
        for p in parts { if i < p.count { return p.lowerBound &+ i }; i &-= p.count }
        preconditionFailure("There is no such glyph.")
    }
    package struct Iterator: IteratorProtocol {
        var parts: [Range<Int>], part = 0, at = 0
        package mutating func next() -> Int? {
            while part < parts.count {
                if at < parts[part].count { defer { at &+= 1 }; return parts[part].lowerBound &+ at }
                part &+= 1; at = 0
            }
            return nil
        }
    }
    package func makeIterator() -> Iterator { Iterator(parts: parts) }
}

/// Neighbouring glyphs of a line in one font and style.
package struct LineRun: Sendable {
    package enum Kind: UInt8, Sendable { case text, tab, box, mark }
    package var kind: Kind
    /// Bytes of the whole text.
    package var text: Range<Int>
    package var tag: Int
    package var font: TextFont
    package var size: Float
    package var baselineOffset: Float
    package var x: Float
    package var width: Float
    package var isRightToLeft: Bool
    package var gravity: TextGravity
    /// Whether glyphs have their middle on the line, as in vertical text.
    package var isCentered: Bool
    package var box: InlineBox?
    /// Glyphs, from left to right, among those of the paragraph.
    package var glyphs: GlyphIndices

    /// Takes in the next run if nothing sets them apart but how they were shaped.
    mutating func join(_ o: LineRun) -> Bool {
        guard kind == .text, o.kind == .text, tag == o.tag, font === o.font, size == o.size, baselineOffset == o.baselineOffset, isRightToLeft == o.isRightToLeft, gravity == o.gravity,
              isRightToLeft ? o.text.upperBound == text.lowerBound : text.upperBound == o.text.lowerBound else { return false }
        text = min(text.lowerBound, o.text.lowerBound)..<max(text.upperBound, o.text.upperBound)
        width += o.width
        glyphs.append(o.glyphs)
        return true
    }
}

/// A glyph of a run. Distances are along the line and up from it.
package struct RunGlyph: BitwiseCopyable, Sendable {
    package var id: UInt32
    package var advance: Float
    package var along: Float
    package var across: Float
    /// Byte offset of its character in the whole text.
    package var text: Int
}

extension TextShaper {
    /// Shapes text as one paragraph, whatever separators it has.
    package mutating func paragraph(of text: StyledText, _ range: Range<Int>, in base: TextGravity = .south, joined: Bool = false, phrases: PhraseModels = .standard) -> Paragraph {
        var isASCII = true, hasControls = false
        for i in range { let c = text.utf8[i]; if c >= 0x80 { isASCII = false }; if c < 0x20 || c == 0x7F { hasControls = true } }
        firstFonts.removeAll(keepingCapacity: true)
        styles = []; paragraphStyles = []; answers.forget()
        if fonts.count > 64 { fonts = []; facts = []; known = [] }
        var p = Paragraph(ScalarOffsets(start: range.lowerBound, count: range.count), [Looks(styles: [], fonts: fonts, paragraphs: [text.paragraphs.values[text.paragraphs.index(at: range.lowerBound)]])], isRightToLeft: false, base: base)
        p.isJoined = joined
        fill(&p, text, range, contentEnd: range.upperBound, isASCII: isASCII, isPlain: isASCII && !hasControls, hasOneStyle: false, phrases)
        return p
    }

    /// Shapes the paragraphs in part of a text, which starts and ends where paragraphs do.
    package mutating func shape(_ text: StyledText, _ range: Range<Int>, vertical: Bool, phrases: PhraseModels = .standard) -> [Paragraph] {
        var options = LayoutOptions()
        options.isVertical = vertical; options.phrases = phrases
        return paragraphs(of: text, in: range, options)
    }

    /// Where a line should end that starts at a byte offset inside a paragraph, and whether that is inside a word.
    package mutating func lineEnd(_ p: inout Paragraph, from offset: Int, width: Float, indent: Float) -> (end: Int, isForced: Bool) {
        let start = p.scalar(at: offset)
        if start >= p.text.count { return (p.range.upperBound, false) }
        let b = nextBreak(&p, from: start, width: Double(width), indent: Double(indent))
        return (p.offsets[b.position], b.kind == .emergency)
    }

    /// The ends of all lines of a paragraph, chosen together if its style wants that.
    package mutating func lineEnds(_ p: inout Paragraph, width: Float) -> [Int] { breaks(&p, width: Double(width)).map { p.offsets[$0.position] } }

    /// Where a line should end if it may end after any character.
    package mutating func clusterEnd(_ p: inout Paragraph, from offset: Int, width: Float, indent: Float) -> Int {
        let start = p.scalar(at: offset), n = p.text.count
        if start >= n { return p.range.upperBound }
        // The next line break that the text itself asks for.
        var last = n, k = Self.firstOpportunity(p, after: start)
        while k < p.opportunities.count { if p.opportunities[k].kind == .mandatory { last = p.opportunities[k].position; break }; k &+= 1 }
        func next(_ i: Int) -> Int { var e = i &+ 1; while e < last, !p.text.boundary(e).contains(.grapheme) { e &+= 1 }; return e }
        func visible(_ i: Int) -> Int { var e = i; while e > start, Paragraph.isTrimmed(p.text[e &- 1]) { e &-= 1 }; return e }
        var best = next(start)
        // Far from the end there is no need for an exact look.
        let limit = p.pen(start) + Double(width) * 0.75 - 32
        if p.tabs.isEmpty { while best < last, p.pen(best) < limit { best = next(best) } }
        while best < last {
            let e = next(best), b = BreakOpportunity(position: e, visibleEnd: visible(e), kind: .emergency)
            if !Paragraph.fits(lineWidth(&p, start, b, indent: Double(indent)), Double(width)) { break }
            best = e
        }
        return p.offsets[best]
    }
}

extension Paragraph {
    /// Makes room around part of a paragraph that no line has been made of.
    package mutating func widen(_ part: Range<Int>, before: Float, after: Float) {
        let a = scalar(at: part.lowerBound), b = scalar(at: part.upperBound)
        guard a < b, a < contentEnd else { return }
        text.insert(.cut, at: a); text.insert(.cut, at: b)
        if !widths.isEmpty { widths[a] += before; widths[b &- 1] += after }
        defer { addUp(from: a) }
        let first = items[itemIndex(at: a)], last = items[itemIndex(at: b &- 1)]
        let head = glyphs(of: a..<min(b, first.scalars.upperBound), in: first.glyphs, isBackward: first.level & 1 == 1)
        let tail = glyphs(of: max(a, last.scalars.lowerBound)..<b, in: last.glyphs, isBackward: last.level & 1 == 1)
        guard !head.isEmpty, !tail.isEmpty else { return }
        if first.level & 1 == 1 { glyphs[head.upperBound &- 1].advance += before } else { glyphs[head.lowerBound].advance += before; glyphs[head.lowerBound].along += before }
        if last.level & 1 == 1 { glyphs[tail.lowerBound].advance += after; glyphs[tail.lowerBound].along += after } else { glyphs[tail.upperBound &- 1].advance += after }
    }

    /// The unbroken width of part of it.
    package func width(of part: Range<Int>) -> Float { Float(reach(scalar(at: part.lowerBound)..<scalar(at: part.upperBound))) }

    /// A paragraph of its own from the text of one line, whose glyphs are in `fragments`.
    fileprivate func part(_ range: Range<Int>, _ fragments: inout [LineFragment]) -> Paragraph {
        let from = range.lowerBound, shift = Int32(truncatingIfNeeded: from)
        var p = Paragraph(offsets.part(range), like: self)
        p.text = text.part(range)
        p.contentEnd = min(max(contentEnd &- from, 0), range.count)
        p.text.insert(.cut, at: 0); p.text.insert(.cut, at: range.count)
        if !levels.isEmpty { p.levels = Array(levels[range]) }
        if !shown.isEmpty { p.shown = Array(shown[range]) }
        p.firstStyle = firstStyle
        if !styleRuns.isEmpty {
            var runs: [(start: Int, style: Int)] = []
            for r in styleRuns where r.start < range.upperBound {
                if r.start <= from { runs = [(0, r.style)] } else { runs.append((r.start &- from, r.style)) }
            }
            p.styleRuns = runs
        }
        p.opportunities = [BreakOpportunity(position: range.count, visibleEnd: range.count, kind: .end)]
        p.widths = Array(repeating: 0, count: range.count)
        // Items with their glyphs in visual order, as they were when they were shaped.
        var newItem: [Int: Int] = [:]
        p.glyphs.reserve(fragments.reduce(0) { $0 &+ $1.glyphs.count })
        var k = items.isEmpty ? 0 : itemIndex(at: from)
        while k < items.count, items[k].scalars.lowerBound < range.upperBound {
            defer { k &+= 1 }
            var item = items[k]
            let s = item.scalars.clamped(to: range)
            if s.isEmpty { continue }
            let first = p.glyphs.count
            for i in fragments.indices where fragments[i].item == k && fragments[i].kind == .text {
                let at = p.glyphs.count
                for k in fragments[i].glyphs {
                    var g = glyphs[k]
                    g.cluster &-= shift
                    p.glyphs.append(g)
                    p.widths[max(Int(g.cluster), 0)] += g.advance
                }
                fragments[i].glyphs = at..<p.glyphs.count
            }
            if item.kind == .box { p.widths[s.lowerBound &- from] = styles[item.style].box?.width ?? 0 }
            if item.kind == .tab { p.tabs.append(s.lowerBound &- from) }
            item.scalars = s.lowerBound &- from..<s.upperBound &- from
            item.glyphs = first..<p.glyphs.count
            newItem[k] = p.items.count
            p.items.append(item)
        }
        for i in fragments.indices {
            if fragments[i].kind == .hyphen || fragments[i].kind == .ellipsis {
                let at = p.glyphs.count
                for k in fragments[i].glyphs { var g = glyphs[k]; g.cluster &-= shift; p.glyphs.append(g) }
                fragments[i].glyphs = at..<p.glyphs.count
            }
            fragments[i].item = newItem[fragments[i].item] ?? 0
            fragments[i].scalars = max(fragments[i].scalars.lowerBound &- from, 0)..<max(fragments[i].scalars.upperBound &- from, 0)
        }
        p.addUp(from: 0)
        return p
    }
}

extension TextLayout {
    /// One line of the text between two byte offsets of a paragraph. It starts at 0 and has its baseline at 0.
    /// - Parameter isOnly: Whether the line will be the only one made of the paragraph.
    package init(line text: Range<Int>, of p: inout Paragraph, indent: Float = 0, width: Float = .infinity, truncation: TextTruncation = .none, mark: LineMark? = nil, isOnly: Bool = false,
                 shaper: inout TextShaper) {
        var options = LayoutOptions()
        options.isVertical = p.base == .east
        options.truncation = truncation
        self.init(empty: options)
        let a = p.scalar(at: text.lowerBound), b = max(a, p.scalar(at: text.upperBound))
        var visible = b
        while visible > a, Paragraph.isTrimmed(p.text[visible &- 1]) { visible &-= 1 }
        let o = partitionPoint(p.opportunities.count) { p.opportunities[$0].position < b }
        let isHyphen = b > a && b < p.contentEnd && (p.text[b &- 1] == 0xAD || p.opportunities[o].position == b && p.opportunities[o].kind == .hyphen)
        addLine(0, &p, a, BreakOpportunity(position: b, visibleEnd: visible, kind: isHyphen ? .hyphen : .word), room: Double(width) - Double(indent), indent: indent,
                truncates: truncation != .none, mark: mark, keepsFragments: true, shaper: &shaper)
        if isOnly || truncation != .none || a == 0 && b == p.text.count && p.starts.isEmpty && p.ends.isEmpty { paragraphs = [FoldedParagraph(p)] }
        else {
            paragraphs = [FoldedParagraph(p.part(a..<b, &fragments))]
            lines[0].move(by: a)
        }
        finishLine()
    }

    /// The same line stretched by `slack`. `nil` if it has no place to stretch at.
    package func stretched(by slack: Float) -> TextLayout? {
        var new = self
        guard new.justify(0, paragraphs[0].whole, by: slack) else { return nil }
        new.finishLine()
        return new
    }

    /// The line's glyphs by font and style, from left to right.
    package func runs() -> [LineRun] {
        var out: [LineRun] = []
        let line = lines[0], p = paragraphs[0].whole
        for f in fragments(of: line, p) {
            let item = p.items.isEmpty ? nil : p.items[f.item]
            guard let item else { continue }
            let kind: LineRun.Kind = switch f.kind { case .text: .text; case .tab: .tab; case .box: .box; case .hyphen, .ellipsis: .mark }
            func add(_ glyphs: Range<Int>, _ scalars: Range<Int>, _ style: Int, _ x: Double, _ width: Float) {
                let s = p.styles[style]
                let run = LineRun(kind: kind, text: p.offsets[scalars.lowerBound]..<p.offsets[min(scalars.upperBound, p.text.count)], tag: s.tag, font: p.fonts[item.font], size: p.size(of: item, s),
                                   baselineOffset: s.baselineOffset, x: Float(x), width: width, isRightToLeft: item.level & 1 == 1, gravity: item.gravity, isCentered: p.base.isAcross,
                                   box: kind == .box ? s.box : nil, glyphs: GlyphIndices(glyphs))
                if out.isEmpty || !out[out.count &- 1].join(run) { out.append(run) }
            }
            if f.kind != .text || p.styleRuns.isEmpty { add(f.glyphs, f.scalars, f.kind == .text ? p.styleIndex(at: f.scalars.lowerBound) : item.style, line.x + f.x, f.width); continue }
            // Text that was shaped together can still differ in colour.
            var g = f.glyphs.lowerBound, x = line.x + f.x
            while g < f.glyphs.upperBound {
                let style = p.styleIndex(at: min(max(p.glyphs.cluster(g), 0), p.text.count &- 1)), first = g, left = x
                var low = p.glyphs.cluster(g), high = low
                while g < f.glyphs.upperBound, p.styleIndex(at: min(max(p.glyphs.cluster(g), 0), p.text.count &- 1)) == style {
                    x += Double(advance(p.glyphs[g], on: line))
                    low = min(low, p.glyphs.cluster(g)); high = max(high, p.glyphs.cluster(g))
                    g &+= 1
                }
                // Up to the next cluster, which is on either side.
                var end = f.scalars.upperBound
                let isBackward = item.level & 1 == 1
                if isBackward, first > f.glyphs.lowerBound { end = p.glyphs.cluster(first &- 1) }
                if !isBackward, g < f.glyphs.upperBound { end = p.glyphs.cluster(g) }
                add(first..<g, max(low, f.scalars.lowerBound)..<max(low, max(end, high &+ 1)), style, left, Float(x - left))
            }
        }
        return out
    }

    @inline(__always)
    package func glyph(_ i: Int) -> RunGlyph {
        let g = paragraphs[0].kept[0].glyphs[i]
        return RunGlyph(id: g.id, advance: advance(g, on: lines[0]), along: g.along, across: g.across, text: paragraphs[0].kept[0].offsets[min(max(Int(g.cluster), 0), paragraphs[0].count)])
    }

    /// Where the visible text of the line ends.
    package var visibleEnd: Int { paragraphs[0].kept[0].offsets[min(lines[0].visibleEnd, paragraphs[0].count)] }
    /// The width of the white space at the end of the line.
    package var trailingWidth: Float { fragments(of: lines[0], paragraphs[0].whole).reduce(0) { $0 + $1.width } - lines[0].width }

    /// Goes over the places where a caret can stand, from left to right.
    package func forEachStop(_ body: (_ x: Float, _ offset: Int, _ isLeading: Bool) -> Void) {
        let p = paragraphs[0].whole
        forEachCluster(lines[0], p) { c in
            let all = stops(c, p)
            // Each character has a leading and a trailing edge.
            var edges: [(Float, Int, Bool)] = []
            for k in 0..<all.count &- 1 {
                edges.append((Float(c.x + Double(all[k].x)), p.offsets[all[k].scalar], true))
                edges.append((Float(c.x + Double(all[k &+ 1].x)), p.offsets[all[k].scalar], false))
            }
            if c.isBackward { edges.reverse() }
            for e in edges { body(e.0, e.1, e.2) }
            return true
        }
    }
}

extension TextLayout {
    /// The character at a byte offset.
    package func scalar(at offset: Int) -> UInt32? { let p = paragraphs[0].kept[0], i = p.scalar(at: offset); return i < p.text.count ? p.text[i] : nil }

    /// The bytes of the line's text.
    package var lineText: [UInt8] {
        var s = ""
        for c in paragraphs[0].kept[0].text.scalars(lines[0].scalars) { s.unicodeScalars.append(Unicode.Scalar(c) ?? "\u{FFFD}") }
        return Array(s.utf8)
    }
}
