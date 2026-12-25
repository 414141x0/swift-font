// FontLayout/TextGeometry.swift
// Carets, selections, and finding the text under a point.

import FontCore
import FontParser
import FontPhrases
import FontShaper
import FontUnicode

/// Where to draw an insertion point.
public struct Caret: Equatable, Sendable {
    /// Of zero width; zero height in vertical layouts.
    public var frame: LayoutRect
    public var line: Int
    /// Whether text typed here would run to the left.
    public var isRightToLeft: Bool
    /// How far its top is to the right of its bottom, for slanted text. A wish of the font, which `frame` doesn't follow.
    public var lean: Float = 0
}

public enum TextMovement: UInt8, Sendable {
    /// One character, as a reader sees them.
    case character
    case word
    case sentence
    /// To the end of the line.
    case line
    case paragraph
    /// To the end of the text.
    case document
}

public enum VisualDirection: UInt8, Sendable { case left, right, up, down }

public enum TextDecoration: UInt8, Sendable { case underline, strikethrough, overline }

extension TextLayout {
    /// Characters on a line that can't be told apart by their glyphs, for instance in a ligature.
    struct Cluster {
        var scalars: Range<Int>
        var x: Double
        var width: Float
        var isBackward: Bool
        var glyph: Int?
        var item: Int
        /// How far the caret is from the left and the right of the cluster. Between letters that were moved together or apart,
        /// it stands halfway between the end of the one and the start of the other.
        var left: Float = 0
        var right: Float = 0
    }

    /// Goes over a line's clusters from left to right until `body` returns false.
    func forEachCluster(_ line: TextLine, _ p: Paragraph, _ body: (Cluster) -> Bool) {
        let fragments = fragments(of: line, p)
        // A hyphen at the end of the line stands for the soft hyphen in the text, if there is one.
        let end = line.scalars.upperBound, isSoft = end > 0 && p.text[end &- 1] == 0xAD
        let hyphen = isSoft && fragments.contains { $0.kind == .hyphen } ? end &- 1 : -1
        for f in fragments {
            let isBackward = p.items[f.item].level & 1 == 1
            if f.kind == .hyphen {
                if !body(Cluster(scalars: isSoft ? hyphen..<end : end..<end, x: line.x + f.x, width: f.width, isBackward: isBackward, item: f.item)) { return }
                continue
            }
            if f.glyphs.isEmpty || f.kind == .ellipsis {
                if !body(Cluster(scalars: f.scalars, x: line.x + f.x, width: f.width, isBackward: f.isBackward, item: f.item)) { return }
                continue
            }
            var pen = line.x + f.x, g = f.glyphs.lowerBound, left: Float = 0
            let item = p.items[f.item]
            var before = f.scalars.upperBound
            while g < f.glyphs.upperBound {
                let cluster = p.glyphs.cluster(g), first = g
                var w: Float = 0
                while g < f.glyphs.upperBound, p.glyphs.cluster(g) == cluster { w += advance(p.glyphs[g], on: line); g &+= 1 }
                let start = max(Int(cluster), f.scalars.lowerBound)
                let end = isBackward ? before : g < f.glyphs.upperBound ? p.glyphs.cluster(g) : f.scalars.upperBound
                before = start
                let isLigature = g == first &+ 1
                if start == hyphen { pen += Double(w); continue }
                var right: Float = 0
                if item.gravity == .south, g < f.glyphs.upperBound, w != 0 {
                    // Without what a justified line adds.
                    let added = advance(p.glyphs[first], on: line) - p.glyphs[first].advance
                    let end = p.glyphs[first].along + Float(p.fonts[item.font].shaping.horizontalAdvance(of: p.glyphs[first].id)) * item.scale + added
                    right = (end - w + p.glyphs[g].along) / 2
                    // Letters that hang together aren't kerned.
                    if isBackward, !isLigature || p.glyphs[first].across != 0 || p.glyphs[g].across != 0 || abs(right) > 0.15 * item.scale * p.fonts[item.font].metrics.unitsPerEm { right = 0 }
                }
                if !body(Cluster(scalars: start..<max(start, end), x: pen, width: w, isBackward: isBackward,
                                 glyph: isLigature ? first : nil, item: f.item, left: left, right: right)) { return }
                pen += Double(w); left = right
            }
        }
    }

    /// Distances from the left of a cluster at which its characters begin and end, in reading order.
    func stops(_ c: Cluster, _ p: Paragraph) -> [(scalar: Int, x: Float)] {
        var starts: [Int] = []
        for i in c.scalars where i == c.scalars.lowerBound || p.text.boundary(i).contains(.grapheme) { starts.append(i) }
        starts.append(c.scalars.upperBound)
        let n = starts.count &- 1
        guard n > 0 else { return [(c.scalars.lowerBound, c.isBackward ? c.width + c.right : c.left)] }
        // Within a ligature, ask the font.
        var inner: [Float] = []
        if n > 1, let g = c.glyph {
            let item = p.items[c.item]
            let carets = p.fonts[item.font].shaping.ligatureCarets(of: p.glyphs[g].id, vertical: item.gravity.isAcross)
            let isReversed = item.gravity == .north || item.gravity == .west
            if carets.count == n &- 1 { inner = carets.map { isReversed ? c.width - Float($0) * item.scale : Float($0) * item.scale }.sorted() }
        }
        return starts.enumerated().map { k, scalar in
            let part = c.isBackward ? n &- k : k
            let x = part == 0 ? c.left : part == n ? c.width + c.right : inner.isEmpty ? c.width * Float(part) / Float(n) : inner[part &- 1]
            return (scalar, x)
        }
    }

    /// The last scalar of a line the caret can stand before. White space that hangs over the edge where a line wraps
    /// is out of reach; at the end of a paragraph someone may be typing it.
    private func reach(_ line: TextLine, _ p: Paragraph) -> Int {
        let end = line.scalars.upperBound
        if end >= p.contentEnd { return max(p.contentEnd, line.scalars.lowerBound) }
        return p.text.boundary(end).contains(.mandatoryLine) ? end &- 1 : line.visibleEnd
    }

    func paragraphIndex(at offset: Int) -> Int {
        var lo = 0, hi = paragraphs.count
        while hi &- lo > 1 {
            let mid = (lo &+ hi) / 2
            if paragraphs[mid].start <= offset { lo = mid } else { hi = mid }
        }
        return lo
    }

    /// The line a position is on, or the last one if the text there isn't shown.
    public func line(at position: TextPosition) -> Int {
        var lo = 0, hi = lines.count
        while hi &- lo > 1 {
            let mid = (lo &+ hi) / 2
            if lines[mid].range.lowerBound <= position.offset { lo = mid } else { hi = mid }
        }
        // The end of a wrapped line, rather than the start of the next.
        if position.isUpstream, lo > 0, lines[lo].range.lowerBound == position.offset, lines[lo].paragraph == lines[lo &- 1].paragraph { return lo &- 1 }
        return lo
    }

    /// Where the insertion point is drawn for a position.
    public func caret(at position: TextPosition) -> Caret {
        let index = line(at: position), line = lines[index]
        let p = paragraphs[line.paragraph].whole
        let scalar = min(max(p.scalar(at: min(position.offset, p.range.upperBound)), line.scalars.lowerBound), reach(line, p))
        var x: Double?, backward = line.isRightToLeft, lean: Float = 0
        // Prefer the character after the caret, or the one before it for upstream positions and at the line's end.
        let prefersBefore = position.isUpstream || scalar >= reach(line, p)
        forEachCluster(line, p) { c in
            guard c.scalars.lowerBound <= scalar, scalar <= c.scalars.upperBound, !c.scalars.isEmpty else { return true }
            let isInside = scalar > c.scalars.lowerBound && scalar < c.scalars.upperBound
            let isWanted = isInside || (scalar == c.scalars.upperBound) == prefersBefore
            if x == nil || isWanted {
                var best = c.isBackward ? c.width + c.right : c.left
                for stop in stops(c, p) where stop.scalar <= scalar { best = stop.x }
                x = c.x + Double(best)
                backward = c.isBackward
                let m = p.fonts[p.items[c.item].font]
                lean = m.metrics.caretRun / m.metrics.caretRise + m.shaping.style.slant
            }
            return !isWanted
        }
        let at = x ?? (line.isRightToLeft ? line.end : line.x)
        return Caret(frame: frame(line, at, 0, up: line.ascent, down: line.descent), line: index, isRightToLeft: backward,
                     lean: options.isVertical ? 0 : lean * (line.ascent + line.descent))
    }

    /// Where to scroll to, as little as possible, so that an area can be seen.
    ///
    /// - Parameters:
    ///   - offset: The point of the layout that is in the top left corner now.
    ///   - width: How much can be seen at once.
    ///   - margin: How much to show around the area, where the layout has something there.
    public func scrolled(from offset: LayoutPoint, toShow area: LayoutRect, width: Double, height: Double, margin: Double = 0) -> LayoutPoint {
        // Only what is far enough away needs to know how much there is in all.
        func scroll(_ at: Double, _ from: Double, _ to: Double, _ room: Double, _ all: () -> Double) -> Double {
            // Of what doesn't fit, the beginning.
            let at = min(from, to > at + room ? to - room : at)
            return at <= 0 ? 0 : max(0, min(at, all() - room))
        }
        // The caret after the longest line would otherwise be beyond the edge.
        func longest() -> Double { lines.reduce(max(options.isVertical ? height : width, options.isVertical ? area.maxY : area.maxX)) { max($0, $1.end) } }
        return LayoutPoint(x: scroll(offset.x, area.x - margin, area.maxX + margin, width, { options.isVertical ? self.height : longest() }),
                           y: scroll(offset.y, area.y - margin, area.maxY + margin, height, { options.isVertical ? longest() : self.height }))
    }

    /// The position in the text nearest to a point.
    public func position(atX px: Double, y py: Double) -> TextPosition {
        // Along and across the lines.
        let along = options.isVertical ? py : px, across = !options.isVertical ? py : options.stacksRightward ? px : height - px
        guard !lines.isEmpty else { return TextPosition(0) }
        return position(onLine: min(partitionPoint(lines.count) { across >= lines[$0].bottom }, lines.count &- 1), at: along)
    }

    func position(onLine index: Int, at x: Double) -> TextPosition {
        let line = lines[index], p = paragraphs[line.paragraph].whole
        let last = reach(line, p)
        var best = Double.infinity, scalar = line.scalars.lowerBound, isEnd = false
        forEachCluster(line, p) { c in
            let all = stops(c, p)
            for (k, s) in all.enumerated() {
                if s.scalar > last { continue }
                let d = abs(c.x + Double(s.x) - x)
                if d < best || d == best && c.x + Double(c.width) > x {
                    best = d; scalar = s.scalar
                    isEnd = k == all.count &- 1
                }
            }
            return true
        }
        let isUpstream = isEnd && scalar == line.scalars.upperBound && index &+ 1 < lines.count
        return TextPosition(p.offsets[scalar], isUpstream: isUpstream)
    }

    /// Rectangles that cover a range of text, one or more per line.
    public func selection(_ range: Range<Int>) -> [LayoutRect] {
        stretches(range).map { s in
            let line = lines[s.line]
            return frame(line, s.x, s.width, up: line.ascent, down: line.descent)
        }
    }

    /// Where to draw a line along a range of text. Gaps for descenders are up to whoever draws it.
    public func decoration(_ kind: TextDecoration, _ range: Range<Int>) -> [(line: Int, frame: LayoutRect)] {
        stretches(range).compactMap { s in
            let line = lines[s.line], p = paragraphs[line.paragraph].whole
            // The biggest text on the line decides, so that the line stays in one piece.
            var scale: Float = 0, metrics = FontMetrics?.none, gravity = TextGravity.south
            for f in fragments(of: line, p) where !f.scalars.isEmpty || f.kind == .text {
                let item = p.items[f.item]
                guard p.offsets[f.scalars.lowerBound] < range.upperBound, p.offsets[f.scalars.upperBound] > range.lowerBound else { continue }
                if metrics == nil || item.scale * p.fonts[item.font].metrics.unitsPerEm > scale * metrics!.unitsPerEm { metrics = p.fonts[item.font].metrics; scale = item.scale; gravity = item.gravity }
            }
            guard let m = metrics else { return nil }
            var top: Float
            let thickness: Float
            switch kind {
            case .underline: top = m.underlinePosition; thickness = m.underlineThickness
            case .strikethrough: top = m.strikeoutPosition; thickness = m.strikeoutThickness
            case .overline: top = m.ascender; thickness = m.underlineThickness
            }
            // Turned text reaches further down.
            if !options.isVertical, gravity != .south || p.base.isAcross { top -= (m.ascender + m.descender) / (gravity == .north && !p.base.isAcross ? 1 : 2) }
            return (s.line, frame(line, s.x, s.width, up: top * scale, down: (thickness - top) * scale))
        }
    }

    private func stretches(_ range: Range<Int>) -> [(line: Int, x: Double, width: Double)] {
        var result: [(line: Int, x: Double, width: Double)] = []
        guard !range.isEmpty else { return result }
        for i in line(at: TextPosition(range.lowerBound))..<lines.count {
            let line = lines[i]
            if line.range.lowerBound >= range.upperBound { break }
            let p = paragraphs[line.paragraph].whole
            let a = p.scalar(at: max(range.lowerBound, p.range.lowerBound))
            let b = range.upperBound >= p.range.upperBound ? p.text.count : p.scalar(at: range.upperBound)
            var open: (from: Double, to: Double)?
            func close() {
                if let o = open, o.to > o.from { result.append((i, o.from, o.to - o.from)) }
                open = nil
            }
            forEachCluster(line, p) { c in
                let part = c.scalars.clamped(to: a..<max(a, b))
                guard !part.isEmpty, part.lowerBound < max(line.visibleEnd, line.scalars.lowerBound) else { return true }
                var from = c.left, to = c.width + c.right
                if part != c.scalars {
                    let all = stops(c, p)
                    var first = all[0].x, last = all[all.count &- 1].x
                    for s in all where s.scalar <= part.lowerBound { first = s.x }
                    for s in all.reversed() where s.scalar >= part.upperBound { last = s.x }
                    from = min(first, last); to = max(first, last)
                }
                let a = c.x + Double(from), b = c.x + Double(to)
                if let o = open, abs(o.to - a) < 0.01 { open = (o.from, b) } else { close(); open = (a, b) }
                return true
            }
            close()
        }
        return result
    }

    // MARK: - Moving

    /// The nearest boundary after or before an offset.
    public func offset(_ movement: TextMovement, after offset: Int) -> Int { boundary(movement, from: offset, forward: true) }
    public func offset(_ movement: TextMovement, before offset: Int) -> Int { boundary(movement, from: offset, forward: false) }

    private func boundary(_ movement: TextMovement, from offset: Int, forward: Bool) -> Int {
        var k = paragraphIndex(at: offset)
        let p = paragraphs[k].whole
        switch movement {
        case .line:
            let l = lines[line(at: TextPosition(offset, isUpstream: forward))]
            if !forward { return l.range.lowerBound }
            let p = paragraphs[l.paragraph].whole
            return p.offsets[min(l.scalars.upperBound, p.contentEnd)]
        case .paragraph:
            if forward {
                if offset < p.offsets[p.contentEnd] || k &+ 1 == paragraphs.count { return p.offsets[p.contentEnd] }
                let next = paragraphs[k &+ 1].whole
                return next.offsets[next.contentEnd]
            }
            return offset > p.range.lowerBound || k == 0 ? p.range.lowerBound : paragraphs[k &- 1].range.lowerBound
        case .document: return forward ? paragraphs[paragraphs.count &- 1].range.upperBound : 0
        default: break
        }
        let kind: TextBoundary = movement == .character ? .grapheme : movement == .word ? .word : .sentence
        var i = p.scalar(at: offset)
        if forward {
            while true {
                let q = paragraphs[k].whole, stops = q.stops(kind, options.phrases)
                while i < q.text.count {
                    let from = i
                    i &+= 1
                    // Words end where letters stop; the space before a word belongs to getting there.
                    if stops[i].contains(kind), movement != .word || isWord(q, i, from) { return q.offsets[i] }
                }
                if k &+ 1 == paragraphs.count { return q.range.upperBound }
                k &+= 1; i = 0
                if movement == .character { return paragraphs[k].range.lowerBound }
            }
        }
        while true {
            let q = paragraphs[k].whole, stops = q.stops(kind, options.phrases)
            while i > 0 {
                i &-= 1
                if stops[i].contains(kind), movement != .word || isLetter(q.text[i]) { return q.offsets[i] }
            }
            if k == 0 { return 0 }
            k &-= 1
            i = paragraphs[k].count
        }
    }

    private func isLetter(_ c: UInt32) -> Bool {
        let g = ShapingProperties(c).generalCategory
        return g.isLetter || g.isMark || g == .decimalNumber || ShapingProperties(c).isExtendedPictographic
    }
    private func isWord(_ p: Paragraph, _ end: Int, _ last: Int) -> Bool { isLetter(p.text[last]) }

    /// The word around an offset, as chosen by a double click.
    public func word(at offset: Int) -> Range<Int> {
        let p = paragraphs[paragraphIndex(at: offset)].whole
        guard !p.text.isEmpty else { return p.range }
        let stops = p.stops(.word, options.phrases)
        var a = min(p.scalar(at: offset), p.text.count &- 1), b = a &+ 1
        while a > 0, !stops[a].contains(.word) { a &-= 1 }
        while b < p.text.count, !stops[b].contains(.word) { b &+= 1 }
        return p.offsets[a]..<p.offsets[b]
    }

    /// Moves as an arrow key would: by what is seen, not by the order of the text. `goal` keeps the caret's column over
    /// several moves up or down; pass the same variable each time and reset it to `nil` otherwise.
    public func move(_ position: TextPosition, _ direction: VisualDirection, goal: inout Double?) -> TextPosition {
        let at = caret(at: position)
        let along = options.isVertical ? at.frame.y : at.frame.x
        var step = 0, lineStep = 0
        switch (direction, options.isVertical) {
        case (.left, false), (.up, true): step = -1
        case (.right, false), (.down, true): step = 1
        case (.up, false): lineStep = -1
        case (.down, false): lineStep = 1
        case (.right, true), (.left, true): lineStep = (direction == .left) != options.stacksRightward ? 1 : -1
        }
        if lineStep != 0 {
            let x = goal ?? along
            goal = x
            let l = at.line &+ lineStep
            if l < 0 { return TextPosition(0) }
            if l >= lines.count { return TextPosition(paragraphs[paragraphs.count &- 1].range.upperBound) }
            return self.position(onLine: l, at: x)
        }
        goal = nil
        // The nearest caret stop on that side of the line.
        let line = lines[at.line], p = paragraphs[line.paragraph].whole
        let last = reach(line, p)
        var best: (distance: Double, scalar: Int, isEnd: Bool)?
        forEachCluster(line, p) { c in
            let all = stops(c, p)
            for (k, s) in all.enumerated() {
                if s.scalar > last { continue }
                let d = (c.x + Double(s.x) - along) * Double(step)
                if d > 0.01, d < best?.distance ?? .infinity { best = (d, s.scalar, k == all.count &- 1) }
            }
            return true
        }
        if let best {
            return TextPosition(p.offsets[best.scalar], isUpstream: best.isEnd && best.scalar == line.scalars.upperBound && best.scalar < p.text.count)
        }
        // Off the end of the line: on to the next or the previous one.
        let isForward = (step == 1) != line.isRightToLeft
        if isForward {
            guard at.line &+ 1 < lines.count else { return position }
            return TextPosition(lines[at.line &+ 1].range.lowerBound)
        }
        guard at.line > 0 else { return position }
        let previous = lines[at.line &- 1], q = paragraphs[previous.paragraph].whole
        let end = min(previous.scalars.upperBound, q.contentEnd)
        return TextPosition(q.offsets[end], isUpstream: end < q.contentEnd)
    }
}
