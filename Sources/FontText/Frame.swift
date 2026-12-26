// FontText/Frame.swift
// Text that fills a shape, line by line.

public import CG
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

public struct FrameOptions: Sendable {
    /// How lines follow each other.
    public enum Progression: UInt8, Sendable {
        case topToBottom
        /// Vertical lines, as in Chinese and Japanese.
        case rightToLeft
        /// Vertical lines, as in Mongolian.
        case leftToRight
    }
    /// A shape that text keeps out of.
    public struct Exclusion: Sendable {
        public var path: Path
        public var rule: FillRule
        /// How far text stays away from it.
        public var margin: Float
        public init(_ path: Path, _ rule: FillRule = .evenOdd, margin: Float = 0) { self.path = path; self.rule = rule; self.margin = margin }
    }
    public var progression = Progression.topToBottom
    public var fillRule = FillRule.evenOdd
    /// How far text stays away from the edge.
    public var margin: Float = 0
    public var exclusions: [Exclusion] = []
    /// What the space between lines is made of.
    public enum LineHeight: UInt8, Sendable {
        /// The fonts' own measurements.
        case exact
        /// Whole points, so that lines are equally sharp and far apart on screens without high resolution.
        case whole
        /// As Core Text does it: whole points, and a fifth more for some old fonts that would look cramped.
        case coreText
    }
    public var lineHeight = LineHeight.exact
    /// 0 means no limit.
    public var maximumLines = 0
    public init() {}
}

/// Lines that fill a shape. Coordinates are those of the shape, with y down.
public struct Frame: Sendable {
    public let path: Path
    public let options: FrameOptions
    public internal(set) var lines: [Line] = []
    /// Where each line starts, on its baseline.
    public internal(set) var origins: [Point2D] = []
    /// How far each line reaches from where the first starts.
    var bottoms: [Float] = []
    /// Bytes of the text that were to go into the frame.
    public let range: Range<Int>
    /// Bytes of the text that found room.
    public internal(set) var visibleRange: Range<Int>

    public func draw<S: PaintSink>(scale: Float = 1, with painter: inout TextPainter, into sink: inout S) {
        for i in lines.indices { lines[i].draw(at: origins[i], scale: scale, with: &painter, into: &sink) }
    }

    /// Draws it into a context in which y points down.
    public func draw(in context: CGContext, with painter: inout TextPainter) {
        let scale = context.pixelsPerPoint
        ContextSink.draw(into: context) { draw(scale: scale, with: &painter, into: &$0) }
    }

    /// The line that holds a byte offset.
    public func line(at offset: Int) -> Int? {
        guard !lines.isEmpty, offset >= visibleRange.lowerBound, offset <= visibleRange.upperBound else { return nil }
        var lo = 0, hi = lines.count
        while hi &- lo > 1 { let mid = (lo &+ hi) / 2; if lines[mid].range.lowerBound <= offset { lo = mid } else { hi = mid } }
        return lo
    }

    /// The position in the text closest to a point.
    public func index(at p: Point2D) -> Int {
        var best = Float.infinity, found = visibleRange.lowerBound
        for i in lines.indices {
            let o = origins[i], b = lines[i].bounds
            let (along, across) = options.progression == .topToBottom ? (p.x - o.x, p.y - o.y) : (p.y - o.y, o.x - p.x)
            let up = options.progression == .topToBottom ? b.ascent : max(b.ascent, b.descent), down = options.progression == .topToBottom ? b.descent : up
            let off = max(-up - across, across - down, 0) * 4 + max(-along, along - b.width, 0)
            if off < best { best = off; found = lines[i].index(at: along) }
        }
        return found
    }

    /// Boxes that cover a range of the text.
    public func selection(_ part: Range<Int>) -> [Rect2D] {
        var out: [Rect2D] = []
        for i in lines.indices where lines[i].range.overlaps(part) {
            let o = origins[i], b = lines[i].bounds
            for s in lines[i].selection(part) {
                out.append(options.progression == .topToBottom ? Rect2D(minX: o.x + s.lowerBound, minY: o.y - b.ascent, maxX: o.x + s.upperBound, maxY: o.y + b.descent)
                                                               : Rect2D(minX: o.x - b.descent, minY: o.y + s.lowerBound, maxX: o.x + b.ascent, maxY: o.y + s.upperBound))
            }
        }
        return out
    }
}

/// The room between the edges of a shape, along lines that go to the right and follow each other down.
struct Region {
    private struct Edge {
        var a: Point2D, b: Point2D, shape: Int

        /// From where to where the edge, drawn with a round pen of radius `m`, goes between two heights.
        func reach(_ m: Float, _ top: Float, _ bottom: Float) -> ClosedRange<Float>? {
            let lowest = min(a.y, b.y), highest = max(a.y, b.y)
            if highest + m <= top || lowest - m >= bottom { return nil }
            let from = max(top, lowest - m), to = min(bottom, highest + m), d = b - a, length = (d.x * d.x + d.y * d.y).squareRoot()
            /// How far it goes at one height, to the right for 1 and to the left for -1.
            func x(_ y: Float, _ side: Float) -> Float {
                var out = -Float.infinity
                for p in [a, b] { let h = y - p.y, r = m * m - h * h; if r >= 0 { out = max(out, p.x * side + r.squareRoot()) } }
                if d.y != 0 {
                    // The side of the stroke that looks there.
                    let s = d.y * side > 0 ? m : -m, t = (y - a.y + s * d.x / length) / d.y
                    if t >= 0, t <= 1 { out = max(out, (a.x + s * d.y / length + d.x * t) * side) }
                }
                return out
            }
            // It goes furthest near one of the ends.
            let (left, right) = a.x < b.x ? (a, b) : (b, a)
            let high = x(min(max(right.y, from), to), 1), low = -x(min(max(left.y, from), to), -1)
            return low <= high ? low...high : nil
        }
    }
    private struct Lines: OutlineSink {
        var edges: [Edge] = [], shape = 0
        private var start = Point2D.zero, last = Point2D.zero
        mutating func add(_ p: Point2D) { if p.y != last.y || p.x != last.x { edges.append(Edge(a: last, b: p, shape: shape)) }; last = p }
        mutating func moveTo(_ p: Point2D) { close(); start = p; last = p }
        mutating func lineTo(_ p: Point2D) { add(p) }
        mutating func quadTo(control c: Point2D, to e: Point2D) {
            let s = last
            for i in 1...16 { let t = Float(i) / 16, u = 1 - t; add(s * (u * u) + c * (2 * t * u) + e * (t * t)) }
        }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to e: Point2D) {
            let s = last
            for i in 1...24 { let t = Float(i) / 24, u = 1 - t; add(s * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + e * (t * t * t)) }
        }
        mutating func close() { if last != start { add(start) } }
    }
    private var edges: [Edge] = []
    private var rules: [FillRule] = []
    private var margins: [Float] = []
    let bounds: Rect2D
    /// For shapes that are just boxes.
    let isBox: Bool

    init(_ path: Path, _ options: FrameOptions, _ transform: AffineTransform2D) {
        var lines = Lines()
        path.draw(into: &lines, transform)
        lines.close()
        var box = Rect2D.empty
        for e in lines.edges { box.include(e.a); box.include(e.b) }
        isBox = options.exclusions.isEmpty && lines.edges.count == 4 && lines.edges.allSatisfy { $0.a.x == $0.b.x || $0.a.y == $0.b.y }
        rules = [options.fillRule]; margins = [options.margin]
        for e in options.exclusions {
            lines.shape = rules.count
            e.path.draw(into: &lines, transform)
            lines.close()
            rules.append(e.rule); margins.append(e.margin)
        }
        edges = lines.edges
        let m = options.margin
        bounds = box.isEmpty ? .zero : Rect2D(minX: box.minX + m, minY: box.minY + m, maxX: box.maxX - m, maxY: box.maxY - m)
    }

    /// Stretches that are free between two heights.
    func spans(_ top: Float, _ bottom: Float) -> [ClosedRange<Float>] {
        if isBox { return bounds.minX < bounds.maxX ? [bounds.minX...bounds.maxX] : [] }
        // Where edges pass there is no room. Between them it is the same everywhere, so looking at one height is enough.
        var blocked: [ClosedRange<Float>] = []
        for e in edges {
            if let b = e.reach(margins[e.shape], top, bottom) { blocked.append(b) }
        }
        blocked.sort { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<Float>] = []
        guard var reach = blocked.first?.upperBound else { return [] }
        let middle = (top + bottom) / 2
        for b in blocked.dropFirst() {
            if b.lowerBound > reach + 0.5, isFree(Point2D(x: (reach + b.lowerBound) / 2, y: middle)) { out.append(reach...b.lowerBound) }
            reach = max(reach, b.upperBound)
        }
        return out
    }

    private func isFree(_ p: Point2D) -> Bool {
        var winding = [Int](repeating: 0, count: rules.count), crossings = winding
        for e in edges where (e.a.y <= p.y) != (e.b.y <= p.y) {
            if e.a.x + (e.b.x - e.a.x) * (p.y - e.a.y) / (e.b.y - e.a.y) > p.x { crossings[e.shape] &+= 1; winding[e.shape] &+= e.a.y < e.b.y ? 1 : -1 }
        }
        for i in rules.indices {
            let isInside = rules[i] == .evenOdd ? crossings[i] & 1 == 1 : winding[i] != 0
            if isInside != (i == 0) { return false }
        }
        return true
    }
}

/// Fills shapes with text. One framesetter can fill several, each starting where the one before ended.
///
///     var setter = Framesetter(text)
///     let frame = setter.frame(in: Path(page))
public struct Framesetter: ~Copyable {
    public package(set) var typesetter: Typesetter
    /// The other way round, if somebody asks for vertical and horizontal frames of the same text.
    public init(_ text: AttributedText, vertical: Bool = false) { typesetter = Typesetter(text, vertical: vertical) }
    public init(_ typesetter: consuming Typesetter) { self.typesetter = typesetter }

    /// Lines that fill `path` with the text from `range`, or as much of it as there is room for.
    public mutating func frame(in path: Path, _ range: Range<Int>? = nil, options: FrameOptions = FrameOptions()) -> Frame {
        let text = typesetter.text, range = range ?? 0..<text.count
        var frame = Frame(path: path, options: options, range: range, visibleRange: range.lowerBound..<range.lowerBound)
        let isVertical = options.progression != .topToBottom
        if isVertical != typesetter.isVertical { typesetter = Typesetter(text, vertical: isVertical) }
        let box = path.bounds()
        // Lines always go right and follow each other down here.
        let turn: AffineTransform2D = switch options.progression {
        case .topToBottom: .identity
        case .rightToLeft: AffineTransform2D(xx: 0, yx: -1, xy: 1, yy: 0, dx: 0, dy: box.maxX)
        case .leftToRight: AffineTransform2D(xx: 0, yx: 1, xy: 1, yy: 0, dx: 0, dy: 0)
        }
        let region = Region(path, options, turn), bottom = region.bounds.maxY + 0.015625
        var y = region.bounds.minY, at = range.lowerBound
        let limit = options.maximumLines > 0 ? options.maximumLines : .max
        /// Ends of lines that were chosen together.
        var planned: [Int] = [], plannedFor = -1
        var isFull = false, after: Float = 0

        while !isFull, at < range.upperBound || at == text.count && at == range.upperBound && Self.endsWithBreak(text) && frame.lines.last?.range != at..<at {
            let k = typesetter.paragraphIndex(at: at), paragraph = typesetter.paragraphs[k].range, style = typesetter.paragraphs[k].style
            let isFirst = at == paragraph.lowerBound, end = min(paragraph.upperBound, range.upperBound)
            if isFirst, !frame.lines.isEmpty { y += after + style.spacingBefore }
            after = 0
            let font = text.attributes(at: min(at, max(0, text.count &- 1))).attributes.font
            var height = isVertical ? font.size : options.lineHeight == .exact ? font.ascent + font.descent : (font.ascent + 0.5).rounded(.down) + (font.descent + 0.5).rounded(.down), tries = 0
            var row: [(line: Line, x: Float, room: Float, isJustified: Bool)] = [], next = at, ascent: Float = 0, descent: Float = 0, leading: Float = 0
            while true {
                row = []; next = at; ascent = 0; descent = 0; leading = 0
                if y + height > bottom { isFull = true; break }
                let spans = region.spans(y, y + height)
                for (i, span) in spans.enumerated() where next < end || i == 0 {
                    let indent = isFirst && row.isEmpty ? style.firstLineIndent : 0
                    let isRight = typesetter.paragraphs[k].isRightToLeft
                    let far = style.endIndent(in: region.bounds.width), left = isRight ? far : style.fullStartIndent + indent, right = isRight ? style.fullStartIndent + indent : far
                    // Indents count from the edges of the shape.
                    let from = i == 0 ? left : 0, to = i == spans.count &- 1 ? right : 0, room = span.upperBound - span.lowerBound - from - to
                    if room <= 0 { continue }
                    // Tabs go to the same places, however far in the line starts.
                    let offset = (isRight ? region.bounds.maxX - span.upperBound : span.lowerBound - region.bounds.minX) + (i == 0 || isRight ? style.fullStartIndent + indent : 0) + (options.lineHeight == .coreText ? options.margin : 0)
                    var line: Line
                    if style.truncation != .none, style.wrapping == .none, typesetter.paragraphs[k].width(of: next..<end) > room {
                        line = typesetter.truncatedLine(from: next, width: room, offset: offset, style.truncation)
                        next = end
                    } else {
                        var stop: Int
                        if region.isBox, style.wrapping == .optimal || style.wrapping == .balanced, at == paragraph.lowerBound || plannedFor == k {
                            if plannedFor != k { planned = typesetter.shaper.lineEnds(&typesetter.paragraphs[k], width: region.bounds.width - style.fullStartIndent - style.endIndent(in: region.bounds.width)); plannedFor = k }
                            stop = planned.first { $0 > next } ?? end
                        } else {
                            let b = typesetter.shaper.lineEnd(&typesetter.paragraphs[k], from: next, width: room, indent: offset)
                            // Words aren't broken where a wider place is near.
                            if b.isForced, options.lineHeight != .coreText, !region.isBox, room < region.bounds.width * 0.5 { continue }
                            stop = b.end
                        }
                        stop = min(stop, end)
                        line = typesetter.line(next..<stop, offset: offset)
                        next = stop
                    }
                    let isLast = next >= paragraph.upperBound || Self.isBreak(text.utf8, before: next)
                    row.append((line, span.lowerBound + from, room, style.alignment == .justified && !isLast && !line.isTruncated))
                    var up = line.bounds.ascent, down = line.bounds.descent, gap = line.bounds.leading
                    if options.lineHeight != .exact {
                        // Annotations come on top of that.
                        let extra = up - line.textBounds.ascent, below = down - line.textBounds.descent
                        (up, down, gap) = line.wholeBounds(widens: options.lineHeight == .coreText)
                        up += extra; down += below
                    }
                    if isVertical { up = max((up + down) / 2, up == line.bounds.ascent && !line.annotations.isEmpty ? up : 0); down = (line.bounds.ascent + line.bounds.descent) / 2 }
                    if style.lineHeightMultiple > 0 || style.minimumLineHeight > 0 || style.maximumLineHeight > 0 { (up, down) = style.lineHeight(up, down, inWholePoints: options.lineHeight != .exact) }
                    gap = max(min(gap + style.lineSpacing, style.maximumLineSpacing), style.minimumLineSpacing)
                    ascent = max(ascent, up); descent = max(descent, down); leading = max(leading, gap)
                }
                if row.isEmpty {
                    // Too narrow here. Look further down.
                    y += options.lineHeight == .coreText ? max(height, 1) : max(height / 4, 1)
                    continue
                }
                if y + ascent + max(descent, isVertical || style.maximumLineHeight > 0 ? 0 : row.reduce(0) { max($0, $1.line.bounds.descent) }) > bottom { isFull = true; break }
                if region.isBox || ascent + descent <= height + 0.01 || tries == 3 { break }
                height = ascent + descent
                tries &+= 1
            }
            if isFull { break }
            for r in row {
                var line = r.line, slack = r.room
                if r.isJustified, let j = line.justified(to: r.room) { line = j }
                let isRight = line.isRightToLeft
                let flush: Float = switch style.alignment {
                case .left: 0
                case .right: 1
                case .center: 0.5
                case .start, .justified: isRight ? 1 : 0
                case .end: isRight ? 0 : 1
                }
                slack = line.penOffset(flush: flush, width: r.room)
                let x = r.x + slack, baseline = y + ascent
                frame.lines.append(line)
                // Core Text wants room for the exact height of the last line.
                let exact = options.lineHeight == .coreText && !isVertical ? { (w: (ascent: Float, descent: Float, leading: Float)) in line.textBounds.descent - w.descent + line.textBounds.leading - w.leading }(line.wholeBounds(widens: true)) : 0
                frame.bottoms.append(y + ascent + descent + exact - region.bounds.minY)
                frame.origins.append(options.progression == .topToBottom ? Point2D(x: x, y: baseline) : options.progression == .rightToLeft ? Point2D(x: box.maxX - baseline, y: x) : Point2D(x: baseline, y: x))
                if frame.lines.count >= limit { isFull = true; next = line.range.upperBound; break }
            }
            y += ascent + descent + leading
            if next >= paragraph.upperBound { after = style.spacingAfter }
            if next == at, at == range.upperBound { break }
            at = next
        }
        frame.visibleRange = range.lowerBound..<max(range.lowerBound, frame.lines.last?.range.upperBound ?? range.lowerBound)

        // Text is left over: say so on the last line, if the style wants that.
        if frame.visibleRange.upperBound < range.upperBound, let last = frame.lines.last, region.isBox {
            let k = typesetter.paragraphIndex(at: last.range.lowerBound), style = typesetter.paragraphs[k].style
            if style.truncation != .none, style.wrapping != .none {
                let isFirst = last.range.lowerBound == typesetter.paragraphs[k].range.lowerBound, indent = isFirst ? style.firstLineIndent : 0
                let room = region.bounds.width - style.fullStartIndent - style.endIndent(in: region.bounds.width) - indent
                let line = typesetter.truncatedLine(from: last.range.lowerBound, width: room, offset: style.fullStartIndent + indent, style.truncation)
                let moved = last.isRightToLeft ? line.penOffset(flush: 1, width: room) - last.penOffset(flush: 1, width: room) : 0, i = frame.lines.count &- 1
                if options.progression == .topToBottom { frame.origins[i].x += moved } else { frame.origins[i].y += moved }
                frame.lines[i] = line
            }
        }
        return frame
    }

    private static func isBreak(_ b: [UInt8], before i: Int) -> Bool {
        guard i > 0 else { return false }
        let c = b[i &- 1]
        return c == 0x0A || c == 0x0D || c == 0x0B || c == 0x0C || i > 1 && c == 0x85 && b[i &- 2] == 0xC2 || i > 2 && (c == 0xA8 || c == 0xA9) && b[i &- 2] == 0x80 && b[i &- 3] == 0xE2
    }
    /// Text that ends with a line break has an empty line after it.
    private static func endsWithBreak(_ t: AttributedText) -> Bool { isBreak(t.utf8, before: t.count) || t.count == 0 }

    /// How big a box has to be for the text, within limits, and how much of the text it then holds.
    public mutating func suggestedSize(_ range: Range<Int>? = nil, width: Float = .infinity, height: Float = .infinity, options: FrameOptions = FrameOptions())
        -> (width: Float, height: Float, fits: Range<Int>) {
        let large: Float = 1_048_576, isVertical = options.progression != .topToBottom
        let box = Rect2D(minX: 0, minY: 0, maxX: min(width, large), maxY: min(height, large))
        let f = frame(in: Path(box), range, options: options)
        var along: Float = 0, across: Float = 0
        for i in f.lines.indices {
            let l = f.lines[i], k = typesetter.paragraphIndex(at: l.range.lowerBound), style = typesetter.paragraphs[k].style
            let indent = l.range.lowerBound == typesetter.paragraphs[k].range.lowerBound ? style.firstLineIndent : 0
            along = max(along, l.bounds.width - l.trailingWhitespaceWidth + style.fullStartIndent + max(0, style.endIndent) + indent)
            across = max(across, f.bottoms[i])
        }
        if options.lineHeight == .coreText { across.round(.up) }
        return isVertical ? (across, along, f.visibleRange) : (along, across, f.visibleRange)
    }
}
