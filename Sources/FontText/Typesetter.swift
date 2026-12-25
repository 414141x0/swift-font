// FontText/Typesetter.swift
// Text that has been shaped, from which lines of any width can be made.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

/// Shapes a text once and makes lines of it wherever you want them to end.
///
///     var t = Typesetter(text), start = 0
///     while start < text.count {
///         let end = t.lineBreak(from: start, width: 300)
///         draw(t.line(start..<end))
///         start = end
///     }
public struct Typesetter: ~Copyable {
    public let text: AttributedText
    public let isVertical: Bool
    var paragraphs: [Paragraph]
    let styled: StyledText
    let attributes: [TextAttributes]
    /// Annotated text, and the room made around it.
    private var rubies: [(range: Range<Int>, tag: Int, before: Float, after: Float)] = []
    /// The bullets and numbers of lists. Empty if there are none.
    private var markers: [String?] = []
    var shaper: TextShaper

    public init(_ text: AttributedText, vertical: Bool = false) { self.init(text, vertical: vertical, shaper: TextShaper()) }
    /// Uses a shaper that already knows the fonts. `finish` gives it back.
    public init(_ text: AttributedText, vertical: Bool = false, shaper: consuming TextShaper) {
        self.text = text; isVertical = vertical
        let s = text.styled(vertical: vertical)
        styled = s.text; attributes = s.attributes
        var shaper = shaper
        paragraphs = shaper.shape(s.text, 0..<text.count, vertical: vertical)
        self.shaper = shaper
        if paragraphs.contains(where: { $0.style.list != nil }) {
            var counter = ListCounter()
            markers = paragraphs.map { counter.next($0.style.list) }
        }
        for r in s.rubies { if let ruby = s.attributes[r.tag].ruby {
            let k = paragraphIndex(at: r.range.lowerBound), range = r.range.clamped(to: paragraphs[k].range)
            let room = ruby.padding(for: s.attributes[r.tag], width: paragraphs[k].width(of: range), vertical: vertical)
            if room.before > 0 || room.after > 0 { paragraphs[k].widen(range, before: room.before, after: room.after) }
            rubies.append((range, r.tag, room.before, room.after))
        } }
    }
    public consuming func finish() -> TextShaper { shaper }

    /// The bytes of the paragraph at an offset.
    public func paragraph(at offset: Int) -> Range<Int> { paragraphs[paragraphIndex(at: offset)].range }

    func paragraphIndex(at offset: Int) -> Int {
        var lo = 0, hi = paragraphs.count
        while hi &- lo > 1 { let mid = (lo &+ hi) / 2; if paragraphs[mid].range.lowerBound <= offset { lo = mid } else { hi = mid } }
        return lo
    }

    /// Where a line that starts at `start` should end, so that it holds as many words as fit. Text that ends with the text's
    /// own line break ends there. `offset` is where the line starts, which matters to tabs.
    public mutating func lineBreak(from start: Int, width: Float, offset: Float = 0) -> Int {
        if start >= text.count { return text.count }
        let k = paragraphIndex(at: start)
        return shaper.lineEnd(&paragraphs[k], from: start, width: width, indent: offset).end
    }

    /// Where a line should end if it may end after any character.
    public mutating func clusterBreak(from start: Int, width: Float, offset: Float = 0) -> Int {
        if start >= text.count { return text.count }
        let k = paragraphIndex(at: start)
        return shaper.clusterEnd(&paragraphs[k], from: start, width: width, indent: offset)
    }

    /// A line with the text between two byte offsets.
    public mutating func line(_ range: Range<Int>, offset: Float = 0) -> Line {
        precondition(range.lowerBound >= 0 && range.upperBound <= text.count)
        let k = paragraphIndex(at: range.lowerBound), empty = text.attributes(at: min(range.lowerBound, max(0, text.count &- 1))).attributes.font
        var line: Line
        if range.upperBound <= paragraphs[k].range.upperBound {
            line = Line(TextLayout(line: range, of: &paragraphs[k], indent: offset, shaper: &shaper), attributes, range, empty: empty)
        } else {
            // Text on both sides of a line break of its own.
            var p = shaper.paragraph(of: styled, range, in: isVertical ? .east : .south)
            for r in rubies where r.range.lowerBound >= range.lowerBound && r.range.upperBound <= range.upperBound { p.widen(r.range, before: r.before, after: r.after) }
            line = Line(TextLayout(line: range, of: &p, indent: offset, isOnly: true, shaper: &shaper), attributes, range, empty: empty)
        }
        if !rubies.isEmpty { line.annotate(rubies) }
        mark(&line, k)
        return line
    }

    /// Puts a paragraph's bullet or number before its first line.
    private func mark(_ line: inout Line, _ k: Int) {
        guard !markers.isEmpty, let marker = markers[k], !marker.isEmpty, let list = paragraphs[k].style.list, line.range.lowerBound == paragraphs[k].range.lowerBound else { return }
        let base = line.attributes[layoutTag(k)], look = base.style(0).forMarker(list, marker)
        var a = TextAttributes(base.font, color: base.foregroundColor)
        a.language = base.language; a.features = base.features; a.tag = look.style.tag != 0 ? look.style.tag : base.tag
        let text = Line(AttributedText(look.text, a, paragraph: { var p = ParagraphStyle(); p.direction = line.isRightToLeft ? .rightToLeft : .leftToRight; return p }()), vertical: isVertical)
        let before = list.isAtStart ? list.indent : text.bounds.width + list.spacing
        line.annotations.append(Line.Annotation(line: text, x: line.isRightToLeft ? line.bounds.width + before - text.bounds.width : -before, y: 0, isMarker: true))
    }
    private func layoutTag(_ k: Int) -> Int { text.attributeIndex(at: paragraphs[k].range.lowerBound) }

    /// The rest of the paragraph on one line that is cut to fit.
    mutating func truncatedLine(from start: Int, width: Float, offset: Float, _ how: TextTruncation) -> Line {
        let k = paragraphIndex(at: start), range = start..<paragraphs[k].range.upperBound
        let layout = TextLayout(line: range, of: &paragraphs[k], indent: offset, width: width + offset, truncation: how, shaper: &shaper)
        var line = Line(layout, attributes, range, empty: text.attributes(at: min(start, max(0, text.count &- 1))).attributes.font)
        if !rubies.isEmpty { line.annotate(rubies.filter { $0.range.upperBound <= layout.visibleEnd }) }
        mark(&line, k)
        return line
    }

    mutating func wholeLine() -> Line { line(0..<text.count) }
}
