// FontText/Line.swift
// A line of text, ready to be measured, drawn and pointed at.

public import CG
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

/// Measurements for setting lines below each other. None is negative, as a rule.
public struct TypographicBounds: Equatable, Sendable {
    public var width: Float = 0
    public var ascent: Float = 0
    public var descent: Float = 0
    public var leading: Float = 0
}

/// Glyphs of a line that belong together: neighbours with the same attributes, font and direction.
public struct GlyphRun: Sendable {
    public struct Status: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let rightToLeft = Status(rawValue: 1)
        /// The glyphs are neither in the order of the text nor in the opposite one.
        public static let nonMonotonic = Status(rawValue: 2)
        public static let hasNonIdentityMatrix = Status(rawValue: 4)
    }
    public struct Glyph: Sendable {
        public let id: GlyphID
        /// From the start of the line, with y up.
        public let position: Point2D
        public let advance: Float
        /// Byte offset of the first character it stands for.
        public let textOffset: Int
    }

    let layout: TextLayout
    let run: LineRun
    /// From the line's own left end to the start of its visible text.
    let shift: Float
    public let attributes: TextAttributes

    /// Bytes of the text it stands for.
    public var range: Range<Int> { run.text }
    public var count: Int { run.glyphs.count }
    public var isEmpty: Bool { run.glyphs.isEmpty }
    /// The font that is used, which needn't be the one asked for.
    public var font: Font { run.font === attributes.font.face && run.size == attributes.font.size ? attributes.font : Font(run.font, size: run.size, matrix: attributes.font.matrix) }
    public var isVerticalUpright: Bool { layout.options.isVertical && run.gravity == .east }
    /// The side of the line that the foot of its characters is on.
    public var gravity: TextGravity { run.gravity }

    /// Goes over the glyphs from left to right.
    @inline(__always)
    public func forEachGlyph(_ body: (Glyph) -> Void) {
        var pen = run.x + shift
        for i in run.glyphs {
            let g = layout.glyph(i)
            body(Glyph(id: GlyphID(rawValue: g.id), position: Point2D(x: pen + g.along, y: g.across + run.baselineOffset), advance: g.advance, textOffset: g.text))
            pen += g.advance
        }
    }
    public var glyphs: [GlyphID] { run.glyphs.map { GlyphID(rawValue: layout.glyph($0).id) } }
    public var advances: [Float] { run.glyphs.map { layout.glyph($0).advance } }
    /// Byte offsets of the characters.
    public var textOffsets: [Int] { run.glyphs.map { layout.glyph($0).text } }
    public var positions: [Point2D] { var out: [Point2D] = []; out.reserveCapacity(count); forEachGlyph { out.append($0.position) }; return out }
    /// Where the pen is for each glyph, before the glyph's own offset.
    public var origins: [Point2D] {
        var pen = run.x + shift, out: [Point2D] = []
        for i in run.glyphs { out.append(Point2D(x: pen, y: run.baselineOffset)); pen += layout.glyph(i).advance }
        return out
    }

    public var status: Status {
        var s: Status = run.isRightToLeft ? .rightToLeft : []
        let all = textOffsets
        for i in 1..<max(all.count, 1) where run.isRightToLeft ? all[i] > all[i &- 1] : all[i] < all[i &- 1] { s.insert(.nonMonotonic); break }
        if attributes.font.matrix != .identity { s.insert(.hasNonIdentityMatrix) }
        return s
    }
    public var textMatrix: AffineTransform2D { attributes.font.matrix }

    public var bounds: TypographicBounds { bounds(of: 0..<count) }
    /// Measurements of some of the glyphs.
    public func bounds(of part: Range<Int>) -> TypographicBounds {
        var b = Self.height(run)
        if run.box != nil || run.kind == .tab { b.width = run.width }
        else { for i in part { b.width += layout.glyph(run.glyphs[i]).advance } }
        return b
    }
    static func height(_ run: LineRun, raised: Bool = false, _ height: LineHeight = .natural) -> TypographicBounds {
        if let box = run.box { return TypographicBounds(ascent: box.ascent, descent: box.descent) }
        let m = run.font.metrics, k = run.size / m.unitsPerEm, up = raised ? run.baselineOffset : 0
        var top = m.ascender * k, low = -m.descender * k
        if !run.isCentered {
            switch run.gravity { case .south: break; case .north: swap(&top, &low); case .east, .west: top = (top + low) / 2; low = top }
        }
        let b = TypographicBounds(ascent: top + up, descent: low - up, leading: m.lineGap * k), wanted: Float
        switch height { case .natural: return b; case .fixed(let h): wanted = h; case .multiple(let h): wanted = h * run.size }
        // More or less room on both sides.
        let extra = (wanted - b.ascent - b.descent) / 2
        return TypographicBounds(ascent: b.ascent + extra, descent: b.descent + extra)
    }

    /// A box around the ink, from the start of the line with y up.
    public var imageBounds: Rect2D { imageBounds(of: 0..<count) }
    public func imageBounds(of part: Range<Int>) -> Rect2D {
        var out = Rect2D.empty, i = -1
        let k = run.size / run.font.metrics.unitsPerEm, low = run.font.shaping.face.pictureLowering * run.size
        forEachGlyph { g in
            i &+= 1
            guard part.contains(i), let e = run.font.shaping.extents(of: g.id.rawValue), e.width != 0 else { return }
            var box = Rect2D(minX: Float(e.xBearing) * k, minY: Float(e.yBearing &+ e.height) * k - low, maxX: Float(e.xBearing &+ e.width) * k, maxY: Float(e.yBearing) * k - low)
            if attributes.font.matrix != .identity { box = Path(box).bounds(attributes.font.matrix) }
            out.include(Point2D(x: box.minX + g.position.x, y: box.minY + g.position.y)); out.include(Point2D(x: box.maxX + g.position.x, y: box.maxY + g.position.y))
        }
        return out.isEmpty ? .zero : out
    }

    /// Draws the glyphs alone, without lines or a background. `origin` is where the line starts, on its baseline, with y down.
    public func draw<S: PaintSink>(_ part: Range<Int>? = nil, at origin: Point2D, scale: Float = 1, with painter: inout TextPainter, into sink: inout S) {
        let k = run.size / run.font.metrics.unitsPerEm, m = attributes.font.matrix, isVertical = layout.options.isVertical
        let color = attributes.foregroundColor ?? [0, 0, 0, 1], isStrokedOnly = attributes.strokeWidth > 0, metrics = run.font.metrics
        // Turned text sits so that its middle is on the centre line.
        let half = run.isCentered ? (metrics.ascender + metrics.descender) * k / 2 : 0, drop = run.gravity == .south ? half : run.gravity == .north ? -half : 0
        let turn = QuarterTurn(run.gravity, vertical: isVertical)
        var i = 0
        forEachGlyph { g in
            defer { i &+= 1 }
            if let part, !part.contains(i) { return }
            if g.id.rawValue == 0, attributes.showsMissingCharacters, let c = layout.scalar(at: g.textOffset) {
                let at = isVertical ? Point2D(x: origin.x + g.position.y - g.advance / 2, y: origin.y + g.position.x + g.advance) : Point2D(x: origin.x + g.position.x, y: origin.y - g.position.y)
                drawCode(c, at, width: g.advance, color, scale, &painter, &sink)
                return
            }
            var t = AffineTransform2D(xx: m.xx * k, yx: m.yx * k, xy: m.xy * k, yy: m.yy * k, dx: m.dx, dy: m.dy)
            let along = g.position.x, up = g.position.y - drop
            t = (isVertical ? turn.transform(dx: origin.x + up, dy: origin.y + along) : turn.transform(dx: origin.x + along, dy: origin.y - up)).concatenated(t)
            if !isStrokedOnly { painter.draw(g.id, of: run.font, t, ppem: run.size * scale, color: color, into: &sink) }
            if attributes.strokeWidth != 0 {
                painter.stroke(g.id, of: run.font, t, width: abs(attributes.strokeWidth) / 100 * metrics.unitsPerEm, color: attributes.strokeColor ?? color, into: &sink)
            }
        }
    }
}

extension GlyphRun {
    /// A box with a character's number in two rows.
    private func drawCode<S: PaintSink>(_ c: UInt32, _ at: Point2D, width: Float, _ color: RGBA, _ scale: Float, _ painter: inout TextPainter, _ sink: inout S) {
        let digits = String(c, radix: 16, uppercase: true), all = String(repeating: "0", count: max(0, (c > 0xFFFF ? 6 : 4) - digits.count)) + digits
        let height = font.capHeight, t = max(run.size / 24, 0.2), inside = Rect2D(minX: at.x + t, minY: at.y - height, maxX: at.x + width - t, maxY: at.y)
        if width < 4 * t { return }
        sink.fill(Path(inside).stroked(StrokeStyle(width: t)), .nonZero, .color(color))
        let small = attributes.font.withSize(min((inside.maxX - inside.minX - 2 * t) / (attributes.font.digitWidth / attributes.font.size * 1.15) / Float(all.count / 2), height * 0.55))
        for (row, part) in [all.prefix(all.count / 2), all.suffix(all.count / 2)].enumerated() {
            let line = Line(AttributedText(String(part), TextAttributes(small, color: color)))
            line.draw(at: Point2D(x: (inside.minX + inside.maxX - line.bounds.width) / 2, y: at.y - height * (row == 0 ? 0.55 : 0.1)), scale: scale, with: &painter, into: &sink)
        }
    }
}

/// Makes lines one after the other. That is quicker than each by itself, most of all if they look the same.
///
///     var maker = LineMaker()
///     let lines = titles.map { maker.line(AttributedText($0, TextAttributes(font))) }
public struct LineMaker: ~Copyable {
    private var shaper = TextShaper()
    /// The text before, if it looked the same everywhere and was a single paragraph.
    private var last: (attributes: TextAttributes, paragraph: ParagraphStyle, isVertical: Bool, text: StyledText)?
    public init() {}

    /// All of a text on one line, whatever line breaks it has.
    public mutating func line(_ text: AttributedText, vertical: Bool = false) -> Line {
        // A long text isn't worth keeping.
        let look = text.utf8.count < shaper.longText ? text.onlyLook : nil
        if let look, last != nil, last!.isVertical == vertical, last!.attributes.isAlike(look.attributes[0]), last!.paragraph == look.paragraph {
            last!.text.setText(text.utf8)
            if let p = shaper.onlyParagraph(of: last!.text, vertical: vertical, isAlike: true) { return line(p, look.attributes) }
        }
        last = nil
        let s = text.styled(vertical: vertical)
        if s.rubies.isEmpty, !text.hasLists, let p = shaper.onlyParagraph(of: s.text, vertical: vertical) {
            if let look { last = (look.attributes[0], look.paragraph, vertical, s.text) }
            return line(p, s.attributes)
        }
        var own = TextShaper()
        swap(&own, &shaper)
        var t = Typesetter(text, vertical: vertical, shaper: own)
        let line = t.wholeLine()
        shaper = t.finish()
        return line
    }
    private mutating func line(_ p: consuming Paragraph, _ attributes: [TextAttributes]) -> Line {
        var height = Line.Height(attributes)
        let range = p.range, (layout, trailing) = TextLayout.line(p, shaper: &shaper) { height.add($0) }
        return Line(layout, attributes, range, height.bounds(empty: attributes[0].font), trailing)
    }
}

/// One line of text. Its start is at 0 on its baseline, and it includes the white space at its end.
///
///     let line = Line(AttributedText("Hello", TextAttributes(font)))
///     line.bounds.width
public struct Line: Sendable {
    public enum Truncation: UInt8, Sendable { case start, end, middle }
    public struct BoundsOptions: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let excludesLeading = BoundsOptions(rawValue: 1), excludesShifts = BoundsOptions(rawValue: 2), hangsPunctuation = BoundsOptions(rawValue: 4)
        public static let usesGlyphPaths = BoundsOptions(rawValue: 8), usesOpticalBounds = BoundsOptions(rawValue: 16), includesLanguageExtents = BoundsOptions(rawValue: 32)
    }
    struct Annotation: Sendable { var line: Line; var x: Float; var y: Float; var isStacked = false; var isToken = false; var isMarker = false }

    let layout: TextLayout
    package private(set) var attributes: [TextAttributes]
    var annotations: [Annotation] = []
    /// Bytes of the text it was made of.
    public private(set) var range: Range<Int>
    /// How much room it takes, with the white space at its end.
    public internal(set) var bounds: TypographicBounds
    public private(set) var trailingWhitespaceWidth: Float
    /// Where the visible text starts. White space at the end of right-to-left lines is on the left.
    private(set) var shift: Float

    /// All of a text on one line, whatever line breaks it has.
    public init(_ text: AttributedText, vertical: Bool = false) {
        var maker = LineMaker()
        self = maker.line(text, vertical: vertical)
    }
    init(_ layout: TextLayout, _ attributes: [TextAttributes], _ range: Range<Int>, empty: Font) {
        var height = Height(attributes)
        let trailing = layout.lookAtRuns { height.add($0) }
        self.init(layout, attributes, range, height.bounds(empty: empty), trailing)
    }
    fileprivate init(_ layout: TextLayout, _ attributes: [TextAttributes], _ range: Range<Int>, _ height: TypographicBounds, _ trailing: Float) {
        self.layout = layout; self.attributes = attributes; self.range = range
        trailingWhitespaceWidth = trailing
        shift = layout.lines[0].isRightToLeft ? trailingWhitespaceWidth : 0
        bounds = height
        bounds.width = layout.width + trailing
    }
    /// How high the runs of a line are together.
    fileprivate struct Height {
        private let attributes: [TextAttributes]
        private var b = TypographicBounds(), isEmpty = true
        init(_ a: [TextAttributes]) { attributes = a }
        mutating func add(_ r: LineRun) {
            if r.kind == .tab { return }
            let h = GlyphRun.height(r, raised: true, attributes[r.tag].lineHeight)
            b.ascent = isEmpty ? h.ascent : max(b.ascent, h.ascent); b.descent = isEmpty ? h.descent : max(b.descent, h.descent); b.leading = max(b.leading, h.leading)
            isEmpty = false
        }
        func bounds(empty: Font) -> TypographicBounds {
            isEmpty ? TypographicBounds(ascent: max(0, empty.ascent), descent: max(0, empty.descent), leading: empty.leading) : TypographicBounds(ascent: max(0, b.ascent), descent: max(0, b.descent), leading: b.leading)
        }
    }

    public var isRightToLeft: Bool { layout.lines[0].isRightToLeft }
    public var isTruncated: Bool { layout.lines[0].isTruncated }
    public var isVertical: Bool { layout.options.isVertical }

    // MARK: - Glyphs

    /// From left to right.
    public var runs: [GlyphRun] {
        guard let token = annotations.first(where: { $0.isToken }) else { return ownRuns }
        var out = ownRuns
        let at = out.firstIndex { $0.run.kind == .mark && $0.isEmpty } ?? out.count
        out.replaceSubrange(at..<min(at &+ 1, out.count), with: token.line.runs.map { r in GlyphRun(layout: r.layout, run: r.run, shift: r.shift + token.x, attributes: r.attributes) })
        return out
    }
    /// Without what stands for text that is left out.
    private var ownRuns: [GlyphRun] {
        let shift = shift
        return layout.runs().map { GlyphRun(layout: layout, run: $0, shift: shift, attributes: attributes[$0.tag]) }
    }
    public var glyphCount: Int { runs.reduce(0) { $0 &+ $1.count } }

    /// A box around the ink, from the start of the line with y up.
    public var imageBounds: Rect2D {
        var out = Rect2D.empty
        for r in ownRuns { let b = r.imageBounds; if b != .zero { out.include(b) } }
        for a in annotations {
            let b = a.line.imageBounds
            if b != .zero { out.include(Rect2D(minX: b.minX + a.x, minY: b.minY + a.y, maxX: b.maxX + a.x, maxY: b.maxY + a.y)) }
        }
        return out.isEmpty ? .zero : out
    }

    /// A box around the line, from its start with y up.
    public func bounds(_ options: BoundsOptions) -> Rect2D {
        if options.contains(.usesGlyphPaths) { return imageBounds }
        var b = bounds
        if options.contains(.excludesShifts) {
            b.ascent = 0; b.descent = 0
            for r in layout.runs() where r.kind != .tab { let h = GlyphRun.height(r); b.ascent = max(b.ascent, h.ascent); b.descent = max(b.descent, h.descent) }
        }
        if options.contains(.includesLanguageExtents) { let i = imageBounds; b.ascent = max(b.ascent, i.maxY); b.descent = max(b.descent, -i.minY) }
        var left: Float = 0, right = b.width
        if options.contains(.hangsPunctuation) || options.contains(.usesOpticalBounds) {
            // Marks that look better a little outside the edge.
            let hang = hanging
            left += hang.left; right -= hang.right
        }
        return Rect2D(minX: left, minY: -b.descent - (options.contains(.excludesLeading) ? 0 : b.leading), maxX: right, maxY: b.ascent)
    }
    /// How far punctuation at the ends may stand out.
    private var hanging: (left: Float, right: Float) {
        func isHanging(_ offset: Int) -> Bool {
            let bytes = text
            var d = UTF8Decoder(at: offset &- range.lowerBound)
            guard offset >= range.lowerBound, offset < range.upperBound, let c = d.next(bytes.span) else { return false }
            return switch c { case 0x2E, 0x2C, 0x2D, 0x22, 0x27, 0x2018...0x201F, 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0x300C...0x300F: true; default: false }
        }
        var first: (Int, Float)?, last: (Int, Float)?
        for r in layout.runs() where r.kind == .text {
            for i in r.glyphs { let g = layout.glyph(i); if g.text < layout.visibleEnd { if first == nil { first = (g.text, g.advance) }; last = (g.text, g.advance) } }
        }
        return (first.map { isHanging($0.0) ? $0.1 : 0 } ?? 0, last.map { isHanging($0.0) ? $0.1 : 0 } ?? 0)
    }
    private var text: [UInt8] { layout.lineText }
    /// The line's text.
    public var string: String { String(decoding: text, as: UTF8.self) }

    /// The bounds without annotations.
    var textBounds: TypographicBounds { annotations.isEmpty ? bounds : Line(layout, attributes, range, empty: attributes[0].font).bounds }

    /// Measurements in whole points.
    func wholeBounds(widens: Bool) -> (Float, Float, Float) {
        var ascent: Float = 0, descent: Float = 0, leading: Float = 0, isEmpty = true
        func add(_ h: TypographicBounds, _ font: Font, _ shift: Float) {
            let d = (h.descent + 0.5).rounded(.down), g = h.leading > 0 ? (h.leading + 0.5).rounded(.down) : h.leading
            let room = widens && h.leading == 0 && font.face.needsRoom ? (h.ascent + h.descent) * 0.2 : 0, a = (h.ascent + room + 0.5).rounded(.down)
            ascent = isEmpty ? a + shift : max(ascent, a + shift); descent = isEmpty ? d - shift : max(descent, d - shift); leading = isEmpty ? g : max(leading, g)
            isEmpty = false
        }
        for r in runs where r.run.kind != .tab { add(GlyphRun.height(r.run), r.font, r.run.box == nil ? r.run.baselineOffset : 0) }
        if isEmpty { add(bounds, attributes[0].font, 0) }
        return (ascent, descent, leading)
    }

    // MARK: - Carets

    /// Where the caret can be drawn at a byte offset: before the character that follows, and after the one that precedes.
    /// These are different places where the text changes direction, and the same everywhere else.
    public func offsets(at position: Int) -> (beforeNext: Float, afterPrevious: Float) {
        // Not between a letter and its marks.
        let position = position <= range.lowerBound ? range.lowerBound : min(layout.offset(.character, after: position &- 1), range.upperBound)
        func x(_ c: Caret) -> Float { Float(isVertical ? c.frame.y : c.frame.x) + shift }
        let end = isRightToLeft ? 0 : bounds.width, start = isRightToLeft ? bounds.width : 0
        let previous = x(layout.caret(at: TextPosition(position, isUpstream: true))), next = x(layout.caret(at: TextPosition(position)))
        if range.isEmpty { return (0, 0) }
        if position >= range.upperBound { return (end, trailingWhitespaceWidth > 0 ? end : previous) }
        return (next, position == range.lowerBound ? start : previous)
    }

    /// Where the caret is at a byte offset: before the character that follows, or at the end of the line.
    public func offset(at position: Int) -> Float { offsets(at: position).beforeNext }

    /// The position in the text closest to a distance from the start of the line.
    public func index(at x: Float) -> Int {
        var best = Float.infinity, isBestInside = false, found = range.lowerBound, first: (x: Float, isLeading: Bool)?
        // Each character comes with two edges.
        forEachCaret { at, offset, isLeading in
            guard let a = first else { first = (at, isLeading); return }
            first = nil
            let isInside = x >= min(a.x, at) && x < max(a.x, at), d = min(abs(a.x - x), abs(at - x))
            if d < best || d == best && isInside && !isBestInside {
                best = d; isBestInside = isInside
                found = (abs(a.x - x) <= abs(at - x) ? a.isLeading : isLeading) ? offset : next(after: offset)
            }
        }
        return found
    }
    private func next(after offset: Int) -> Int { min(layout.offset(.character, after: offset), range.upperBound) }

    /// Goes over the edges of all characters from left to right, each with the byte offset of its character. A leading edge is
    /// where the character starts in reading order.
    public func forEachCaret(_ body: (_ x: Float, _ textOffset: Int, _ isLeading: Bool) -> Void) {
        let shift = shift
        layout.forEachStop { body($0 + shift, $1, $2) }
    }

    /// The room between two byte offsets, as one or more stretches.
    public func selection(_ part: Range<Int>) -> [ClosedRange<Float>] {
        layout.selection(part).map { let r = $0.placed(); return isVertical ? r.minY + shift...r.maxY + shift : r.minX + shift...r.maxX + shift }
    }

    // MARK: - Fitting

    /// How far to move the line so that it fills `width` from the left (`flush` 0), in the middle (0.5) or from the right (1).
    /// White space at its end hangs over the edge.
    public func penOffset(flush: Float, width: Float) -> Float { (width - layout.width) * flush - shift }

    /// The line made as wide as `width`, or part of the way there with a `factor` below 1. `nil` if it has no spaces to widen.
    public func justified(to width: Float, factor: Float = 1) -> Line? {
        let slack = (width - layout.width) * min(max(factor, 0), 1)
        if slack == 0 { return self }
        guard let new = layout.stretched(by: slack) else { return nil }
        var line = Line(new, self)
        // White space at the end hangs over the edge.
        line.bounds.width = new.width; line.trailingWhitespaceWidth = 0; line.shift = 0
        return line
    }

    /// The line without what doesn't fit into `width`. `token` stands for what is missing; without one it is an ellipsis.
    /// `nil` if there isn't even room for that.
    public func truncated(to width: Float, at place: Truncation = .end, token: Line? = nil) -> Line? {
        if layout.width <= width + 0.015625 { return self }
        var p = layout.paragraphs[0].whole, shaper = TextShaper()
        let how: TextTruncation = switch place { case .start: .start; case .end: .end; case .middle: .middle }
        let new = TextLayout(line: range, of: &p, width: width, truncation: how, mark: token.map { .room($0.bounds.width) }, shaper: &shaper)
        if new.width > width + 0.015625 { return nil }
        var line = Line(new, self)
        if let token, let mark = new.runs().first(where: { $0.kind == .mark }) {
            line.annotations.append(Annotation(line: token, x: mark.x + line.shift, y: 0, isToken: true))
            line.bounds.ascent = max(line.bounds.ascent, token.bounds.ascent); line.bounds.descent = max(line.bounds.descent, token.bounds.descent)
        }
        return line
    }
    /// The same line with other tags on its attributes.
    package func tagged(_ change: (Int) -> Int) -> Line {
        var line = self
        for i in attributes.indices { line.attributes[i].tag = change(attributes[i].tag) }
        return line
    }
    /// A changed version of another line.
    private init(_ layout: TextLayout, _ old: Line) {
        self.init(layout, old.attributes, old.range, empty: old.attributes[0].font)
        // Annotations follow their text.
        annotations = old.annotations
        bounds.ascent = max(bounds.ascent, old.bounds.ascent); bounds.descent = max(bounds.descent, old.bounds.descent)
        if !annotations.isEmpty { placeAnnotations(moving: old) }
    }

    // MARK: - Drawing

    /// Draws the line with y pointing down, its start at `origin` on the baseline. Vertical lines run down from there.
    /// `scale` is how many pixels a point will have, for fonts made of pictures.
    public func draw<S: PaintSink>(at origin: Point2D, scale: Float = 1, with painter: inout TextPainter, into sink: inout S) {
        let runs = ownRuns, shift = shift
        // From the layout's corner.
        let baseline = Float(layout.lines[0].baseline)
        let corner = isVertical ? Point2D(x: origin.x - (Float(layout.height) - baseline), y: origin.y + shift) : Point2D(x: origin.x + shift, y: origin.y - baseline)
        func fill(_ r: Rect2D, _ c: RGBA, _ sink: inout S) {
            sink.fill(Path(Rect2D(minX: r.minX + corner.x, minY: r.minY + corner.y, maxX: r.maxX + corner.x, maxY: r.maxY + corner.y)), .nonZero, .color(c))
        }
        func decorate(_ boxes: [Rect2D], _ u: UnderlineStyle, _ color: RGBA?, _ sink: inout S) {
            let c = color ?? [0, 0, 0, 1]
            for box in boxes {
                if u.pattern == .wave { sink.fill(Self.wave(box, isVertical, corner), .nonZero, .color(c)); continue }
                for part in Self.pieces(box, u, isVertical) { fill(part, c, &sink) }
            }
        }
        for r in runs { if let c = r.attributes.backgroundColor { for box in layout.selection(r.range) { fill(box.placed(), c, &sink) } } }
        for r in runs {
            guard let u = r.attributes.underline else { continue }
            var boxes = u.pattern == .wave || u.isLow || !r.attributes.skipsInk ? layout.decoration(.underline, r.range).map { $0.frame.placed() } : painter.decoration(.underline, r.range, of: layout).map { $0.placed() }
            if u.isLow, !isVertical { boxes = boxes.map { let y = max($0.minY, baseline + r.bounds.descent); return Rect2D(minX: $0.minX, minY: y, maxX: $0.maxX, maxY: y + $0.height) } }
            decorate(boxes, u, r.attributes.underlineColor ?? r.attributes.foregroundColor, &sink)
        }
        for r in runs { if let u = r.attributes.overline { decorate(layout.decoration(.overline, r.range).map { $0.frame.placed() }, u, r.attributes.overlineColor ?? r.attributes.foregroundColor, &sink) } }
        for r in runs { r.draw(at: origin, scale: scale, with: &painter, into: &sink) }
        for r in runs {
            guard let u = r.attributes.strikethrough else { continue }
            decorate(painter.decoration(.strikethrough, r.range, of: layout).map { $0.placed() }, u, r.attributes.strikethroughColor ?? r.attributes.foregroundColor, &sink)
        }
        for r in runs where !r.attributes.shows.isEmpty { drawInvisibles(r, corner, scale, &painter, &sink) }
        for a in annotations {
            let at = isVertical ? Point2D(x: origin.x + a.y, y: origin.y + a.x) : Point2D(x: origin.x + a.x, y: origin.y - a.y)
            a.line.draw(at: at, scale: scale, with: &painter, into: &sink)
        }
    }

    /// A line that goes up and down in the same places wherever it starts.
    private static func wave(_ box: Rect2D, _ isVertical: Bool, _ corner: Point2D) -> Path {
        let t = max(isVertical ? box.width : box.height, 0.1), length = isVertical ? box.height : box.width, step = t * 2, middle = (isVertical ? box.minX : box.minY) + t
        var path = Path(), x: Float = 0, isUp = true
        func at(_ x: Float, _ y: Float) -> Point2D { isVertical ? Point2D(x: middle - y + corner.x, y: box.minY + x + corner.y) : Point2D(x: box.minX + x + corner.x, y: middle + y + corner.y) }
        path.moveTo(at(0, 0))
        while x < length, x < step * 50_000 { path.quadTo(control: at(x + step / 2, isUp ? -step : step), to: at(x + step, 0)); x += step; isUp.toggle() }
        return path.stroked(StrokeStyle(width: t * 0.8, cap: .round, join: .round))
    }

    /// Draws the line into a context in which y points down, its start at `origin` on the baseline.
    public func draw(at origin: CGPoint, in context: CGContext, with painter: inout TextPainter) {
        let scale = context.pixelsPerPoint
        ContextSink.draw(into: context) { draw(at: Point2D(x: Float(origin.x), y: Float(origin.y)), scale: scale, with: &painter, into: &$0) }
    }

    /// Shows the characters of a run that leave no mark.
    private func drawInvisibles<S: PaintSink>(_ r: GlyphRun, _ corner: Point2D, _ scale: Float, _ painter: inout TextPainter, _ sink: inout S) {
        for m in layout.invisibles(r.attributes.shows, in: r.range) {
            let frame = m.frame.placed(), isSpace = m.kind == .spaces, size = r.font.size * (isSpace || m.kind == .lineBreaks ? 1 : 0.4), c = r.attributes.foregroundColor ?? [0, 0, 0, 1]
            let s = Line(AttributedText(m.symbol, TextAttributes(r.font.withSize(size), color: c.opacity(0.4)))), middle = frame.minX + frame.width / 2
            let x = m.kind == .lineBreaks ? frame.minX : middle - s.bounds.width / 2, y = Float(layout.lines[0].baseline) + (isSpace || m.kind == .lineBreaks ? 0 : r.font.descent)
            if isVertical { s.draw(at: Point2D(x: middle - s.bounds.width / 2 + corner.x, y: frame.minY + frame.height / 2 + corner.y), scale: scale, with: &painter, into: &sink) }
            else { s.draw(at: Point2D(x: x + corner.x, y: y + corner.y), scale: scale, with: &painter, into: &sink) }
        }
    }

    /// The parts of a line under text that are drawn.
    private static func pieces(_ box: Rect2D, _ style: UnderlineStyle, _ isVertical: Bool) -> [Rect2D] {
        let t = isVertical ? box.width : box.height, length = isVertical ? box.height : box.width
        var rows: [(Float, Float)] = switch style.lines { case .single: [(0, t)]; case .thick: [(0, t * 2)]; case .double: [(0, t), (t * 2, t)] }
        if isVertical { rows = rows.map { (-$0.0, $0.1) } }
        let pattern: [Float] = switch style.pattern { case .solid: []; case .dot: [3, 3]; case .dash: [10, 5]; case .dashDot: [10, 3, 3, 3]; case .dashDotDot: [10, 3, 3, 3, 3, 3]; case .wave: [] }
        var out: [Rect2D] = []
        for (at, height) in rows {
            func add(_ from: Float, _ to: Float) {
                let x = box.minX + (isVertical ? at : from), y = box.minY + (isVertical ? from : at)
                out.append(Rect2D(minX: x, minY: y, maxX: x + (isVertical ? height : to - from), maxY: y + (isVertical ? to - from : height)))
            }
            if pattern.isEmpty || t <= 0 { add(0, length); continue }
            var x: Float = 0, i = 0
            while x < length, out.count < 100_000 {
                let step = pattern[i % pattern.count] * t
                if i & 1 == 0 { add(x, min(x + step, length)) }
                x += step; i &+= 1
            }
        }
        return out
    }
}
