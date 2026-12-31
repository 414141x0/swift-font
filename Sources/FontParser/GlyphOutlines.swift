// FontParser/GlyphOutlines.swift
// Glyph outlines at any point of the design space: `glyf` with `gvar`, `CFF ` and `CFF2`.

import FontCore

/// Box around all points of an outline, control points included.
public struct OutlineBounds: OutlineSink, Equatable, BitwiseCopyable, Sendable {
    public private(set) var isEmpty = true
    public private(set) var xMin: Float = 0
    public private(set) var yMin: Float = 0
    public private(set) var xMax: Float = 0
    public private(set) var yMax: Float = 0
    // A contour counts from its first segment on; a lone move draws nothing.
    private var start: Point2D? = nil

    public init() {}

    public mutating func add(_ p: Point2D) {
        if isEmpty { xMin = p.x; xMax = p.x; yMin = p.y; yMax = p.y; isEmpty = false; return }
        xMin = min(xMin, p.x); xMax = max(xMax, p.x); yMin = min(yMin, p.y); yMax = max(yMax, p.y)
    }
    private mutating func begin() { if let s = start { add(s); start = nil } }
    public mutating func moveTo(_ p: Point2D) { start = p }
    public mutating func lineTo(_ p: Point2D) { begin(); add(p) }
    public mutating func quadTo(control: Point2D, to: Point2D) { begin(); add(control); add(to) }
    public mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { begin(); add(c1); add(c2); add(to) }
    public mutating func close() {}
}

/// `hmtx` or `vmtx` with its header.
public struct AdvanceTable: BitwiseCopyable, Sendable {
    let offset: Int
    let length: Int
    let longCount: Int
    let glyphCount: Int
    let fallback: Int

    init(_ face: FontFace, header: Tag, table: Tag, glyphCount: Int, fallback: Int) {
        self.glyphCount = glyphCount; self.fallback = fallback
        let h = face.offset(of: header, atLeast: 36), t = h == 0 ? 0..<0 : face.range(of: table) ?? 0..<0
        offset = t.lowerBound; length = t.count
        longCount = min(face.bytes.u16(h &+ 34), length / 4)
    }

    func advance(_ g: Int, _ b: borrowing FontBytes) -> Int {
        longCount == 0 ? fallback : g < glyphCount ? b.u16(offset &+ min(g, longCount &- 1) &* 4) : 0
    }
    func bearing(_ g: Int, _ b: borrowing FontBytes) -> Int? {
        if longCount == 0 { return nil }
        let at = g < longCount ? g &* 4 &+ 2 : longCount &* 4 &+ (g &- longCount) &* 2
        return at &+ 2 <= length ? b.i16(offset &+ at) : 0
    }
}

/// Where a font keeps its outlines, resolved for one design-space position. Immutable, and shared freely.
public struct GlyphOutlines: Sendable {
    /// In one place, so that passing it around costs next to nothing.
    private final class Storage: Sendable {
        let face: FontFace
        let coordinates: [F2Dot14]
        let glyphCount: Int

        let horizontal: AdvanceTable
        let vertical: AdvanceTable
        let glyf: Range<Int>
        let loca: Range<Int>
        let hasLongOffsets: Bool
        let gvar: Int
        /// How much each shared `gvar` tuple contributes at `coordinates`.
        let sharedScalars: [Float]
        let cff: CFFOutlines?
        let composites: VariableComposites?
        let hierarchy: HierarchicalGlyphs?
        let hasTrueTypeOutlines: Bool

        /// `isPart` is for glyphs that a variable composite is made of.
        init(_ face: FontFace, coordinates: [F2Dot14], isPart: Bool) {
            self.face = face
            var varies = false
            for c in coordinates where c.rawValue != 0 { varies = true }
            self.coordinates = varies ? coordinates : []
            let b = face.bytes
            func range(_ tag: Tag) -> Range<Int> { face.range(of: tag) ?? 0..<0 }
            glyphCount = face.glyphCount
            let head = range(.head).lowerBound, em = b.u16(head &+ 18)
            horizontal = AdvanceTable(face, header: .hhea, table: .hmtx, glyphCount: glyphCount, fallback: em / 2)
            vertical = AdvanceTable(face, header: .vhea, table: .vmtx, glyphCount: glyphCount, fallback: em)
            glyf = range(.glyf); loca = range(.loca)
            hasLongOffsets = b.u16(head &+ 50) != 0
            let table = varies ? range(.gvar) : 0..<0
            gvar = table.lowerBound
            var scalars: [Float] = []
            if gvar != 0 {
                let axes = b.u16(gvar &+ 4), first = gvar &+ b.u32(gvar &+ 8)
                for i in 0..<b.u16(gvar &+ 6) where first &+ (i &+ 1) &* axes &* 2 <= b.count {
                    scalars.append(GlyphOutlines.scalar(b, peak: first &+ i &* axes &* 2, middle: 0, axes: axes, self.coordinates))
                }
            }
            sharedScalars = scalars
            composites = isPart ? nil : VariableComposites(b, range(.varc))
            let two = range(.cff2), one = range(.cff)
            hasTrueTypeOutlines = face.hasTable(.glyf) && !loca.isEmpty
            cff = hasTrueTypeOutlines ? nil : !two.isEmpty ? CFFOutlines(b, two, isCFF2: true, coordinates: self.coordinates)
                : !one.isEmpty ? CFFOutlines(b, one, isCFF2: false, coordinates: []) : nil
            hierarchy = hasTrueTypeOutlines || cff != nil ? nil : HierarchicalGlyphs(b, range(.hvgl), mapping: range(.hvpm), outside: face.outside)
        }
    }
    private let storage: Storage

    public var face: FontFace { storage.face }
    public var coordinates: [F2Dot14] { storage.coordinates }
    public var glyphCount: Int { storage.glyphCount }
    public var hasTrueTypeOutlines: Bool { storage.hasTrueTypeOutlines }
    var horizontal: AdvanceTable { storage.horizontal }
    var vertical: AdvanceTable { storage.vertical }
    package var glyf: Range<Int> { storage.glyf }
    var loca: Range<Int> { storage.loca }
    var hasLongOffsets: Bool { storage.hasLongOffsets }
    var gvar: Int { storage.gvar }
    var sharedScalars: [Float] { storage.sharedScalars }
    var cff: CFFOutlines? { storage.cff }
    var composites: VariableComposites? { storage.composites }
    var hierarchy: HierarchicalGlyphs? { storage.hierarchy }
    /// Whether glyphs may be made of other glyphs at other design-space positions. Such glyphs have no instructions.
    package var hasVariableComposites: Bool { composites != nil }

    public init(_ face: FontFace, coordinates: [F2Dot14] = []) { self.init(face, coordinates: coordinates, isPart: false) }
    init(_ face: FontFace, coordinates: [F2Dot14], isPart: Bool) { storage = Storage(face, coordinates: coordinates, isPart: isPart) }

    /// Bytes of a glyph in `glyf`; empty for blank glyphs.
    func glyphRange(_ b: borrowing FontBytes, _ g: Int) -> Range<Int>? {
        let size = hasLongOffsets ? 4 : 2
        guard g >= 0, g < glyphCount, loca.lowerBound &+ (g &+ 2) &* size <= loca.upperBound else { return nil }
        let at = loca.lowerBound &+ g &* size
        let start = hasLongOffsets ? b.u32(at) : b.u16(at) &* 2, end = hasLongOffsets ? b.u32(at &+ 4) : b.u16(at &+ 2) &* 2
        guard start <= end, end <= glyf.count else { return nil }
        return glyf.lowerBound &+ start..<glyf.lowerBound &+ end
    }

    /// The box a TrueType glyph says it has, already moved to where rasterizers draw it. Only right for the default instance.
    public func declaredBounds(of glyph: UInt32) -> OutlineBounds? {
        guard Int(glyph) < glyphCount, hasTrueTypeOutlines else { return nil }
        let b = face.bytes
        if let composites, composites.covers(Int(glyph), b) { return nil }
        var box = OutlineBounds()
        guard let r = glyphRange(b, Int(glyph)), r.count >= 10 else { return box }
        let x0 = b.i16(r.lowerBound &+ 2), y0 = b.i16(r.lowerBound &+ 4), x1 = b.i16(r.lowerBound &+ 6), y1 = b.i16(r.lowerBound &+ 8)
        let left = horizontal.bearing(Int(glyph), b) ?? min(x0, x1)
        box.add(Point2D(x: Float(left), y: Float(y0)))
        box.add(Point2D(x: Float(left &+ abs(x1 &- x0)), y: Float(y1)))
        return box
    }

    package static func scalar(_ b: borrowing FontBytes, peak: Int, middle: Int, axes: Int, _ coordinates: [F2Dot14]) -> Float {
        var s: Float = 1
        for a in 0..<axes {
            let p = b.i16(peak &+ a &* 2), c = a < coordinates.count ? Int(coordinates[a].rawValue) : 0
            if p == 0 || c == p { continue }
            let lo: Int, hi: Int
            if middle != 0 {
                lo = b.i16(middle &+ a &* 2); hi = b.i16(middle &+ (axes &+ a) &* 2)
                if lo > p || p > hi || (lo < 0 && hi > 0) { continue }
            } else { lo = min(p, 0); hi = max(p, 0) }
            if c <= lo || c >= hi { return 0 }
            s *= c < p ? Float(c &- lo) / Float(p &- lo) : Float(hi &- c) / Float(hi &- p)
        }
        return s
    }
}

/// Turns glyphs of one font into outlines, at one design-space position.
///
/// An outliner owns working memory that it reuses from glyph to glyph, so keep one around instead of making one per glyph.
/// Coordinates are in font units and never rounded.
public struct GlyphOutliner: ~Copyable {
    public private(set) var source: GlyphOutlines
    /// Points of the glyph loaded last. Empty for CFF glyphs.
    public package(set) var points: [OutlinePoint] = []
    /// Left and right edge of the advance width, top and bottom of the advance height.
    public private(set) var metrics = InlineArray<4, Point2D>(repeating: .zero)
    /// Components of the composites that are being put together, each with its offset; those of the innermost come last.
    package private(set) var components: [Component] = []
    package private(set) var offsets: [OutlinePoint] = []
    /// The metric points of the part loaded last.
    package private(set) var edges = InlineArray<4, OutlinePoint>(repeating: OutlinePoint(x: 0, y: 0))
    private var flags: [UInt8] = []
    private var deltas = DeltaScratch()
    /// Work left for the current glyph; corrupt fonts can ask for exponential amounts.
    private var budget = 0
    /// The font at positions that parts of variable composites were drawn at.
    private var parts: [GlyphOutlines] = []
    private var workspace = HierarchicalGlyphs.Workspace()

    public init(_ source: GlyphOutlines) { self.source = source }
    public init(_ face: FontFace, coordinates: [F2Dot14] = []) { source = GlyphOutlines(face, coordinates: coordinates) }

    /// Draws a glyph. Returns `false`, having drawn nothing or only part of it, if the font has no sound outline for it.
    @discardableResult
    public mutating func draw<S: OutlineSink>(_ glyph: UInt32, into sink: inout S) -> Bool {
        if source.composites != nil, let leaves = leaves(of: glyph), source.cff != nil {
            return draw(leaves, into: &sink)
        }
        if let hierarchy = source.hierarchy {
            points.removeAll(keepingCapacity: true)
            let data = source.face.data
            return hierarchy.draw(Int(glyph), FontBytes(data.span.bytes), coordinates: source.coordinates, &workspace, into: &sink)
        }
        if let cff = source.cff {
            points.removeAll(keepingCapacity: true)
            let data = source.face.data
            return cff.draw(FontBytes(data.span.bytes, end: cff.table.range.upperBound), Int(glyph), into: &sink)
        }
        guard load(glyph) else { return false }
        OutlinePoint.trace(points.span, into: &sink)
        return true
    }

    /// Box around the points of a glyph, or `nil` if the font has no outline for it.
    public mutating func bounds(of glyph: UInt32) -> OutlineBounds? {
        var box = OutlineBounds()
        if !source.hasTrueTypeOutlines { return draw(glyph, into: &box) ? box : nil }
        guard load(glyph) else { return nil }
        for i in 0..<points.count { box.add(Point2D(x: points[i].x, y: points[i].y)) }
        return box
    }

    /// Moves of the four metric points; the glyph's advance width is the distance between the first two.
    public mutating func loadMetrics(of glyph: UInt32) -> Bool {
        points.removeAll(keepingCapacity: true)
        budget = 1 << 18
        if !components.isEmpty { removeComponents(from: 0) }
        return loadGlyph(Int(glyph), depth: 0, metricsOnly: true)
    }

    /// Loads a TrueType glyph into `points`.
    public mutating func load(_ glyph: UInt32) -> Bool {
        points.removeAll(keepingCapacity: true)
        budget = 1 << 20
        if !components.isEmpty { removeComponents(from: 0) }
        if source.composites != nil, source.hasTrueTypeOutlines, let leaves = leaves(of: glyph) { return load(leaves, of: glyph) }
        guard source.hasTrueTypeOutlines, loadGlyph(Int(glyph), depth: 0, metricsOnly: false) else { points.removeAll(keepingCapacity: true); return false }
        // Rasterizers put the left edge of the advance width at 0.
        let shift = metrics[0].x
        if shift != 0 {
            for i in 0..<points.count { points[i].x -= shift }
            for i in 0..<4 { metrics[i].x -= shift }
        }
        return true
    }

    // MARK: - Variable composites

    private func leaves(of glyph: UInt32) -> [VariableComposites.Leaf]? {
        guard let c = source.composites else { return nil }
        let data = source.face.data
        return c.leaves(of: Int(glyph), FontBytes(data.span.bytes, end: c.end), coordinates: source.coordinates)
    }

    /// The font at another position. Text uses few of them again and again.
    private mutating func part(at coordinates: [F2Dot14]) -> GlyphOutlines {
        if let i = parts.firstIndex(where: { $0.coordinates == coordinates }) { return parts[i] }
        let made = GlyphOutlines(source.face, coordinates: coordinates, isPart: true)
        if made.coordinates != coordinates, let i = parts.firstIndex(where: { $0.coordinates == made.coordinates }) { return parts[i] }
        if parts.count >= 16 { parts.removeFirst(8) }
        parts.append(made)
        return made
    }

    private mutating func load(_ leaves: [VariableComposites.Leaf], of glyph: UInt32) -> Bool {
        let whole = source
        // The metrics are the composite's own.
        if loadGlyph(Int(glyph), depth: 0, metricsOnly: true) {
            let shift = metrics[0].x
            for i in 0..<4 { metrics[i].x -= shift }
        } else { metrics = InlineArray(repeating: .zero) }
        points.removeAll(keepingCapacity: true)
        let own = metrics
        for leaf in leaves {
            source = part(at: leaf.coordinates)
            let first = points.count
            if !loadGlyph(leaf.glyph, depth: 0, metricsOnly: false) { points.removeLast(points.count &- first); continue }
            let shift = metrics[0].x
            for i in first..<points.count {
                let p = leaf.transform.apply(Point2D(x: points[i].x - shift, y: points[i].y))
                points[i].x = p.x; points[i].y = p.y
            }
        }
        source = whole
        metrics = own
        return true
    }

    private mutating func draw<S: OutlineSink>(_ leaves: [VariableComposites.Leaf], into sink: inout S) -> Bool {
        points.removeAll(keepingCapacity: true)
        let data = source.face.data
        var recording = OutlineRecording()
        for leaf in leaves {
            guard let cff = part(at: leaf.coordinates).cff else { continue }
            recording.removeAll()
            if cff.draw(FontBytes(data.span.bytes, end: cff.table.range.upperBound), leaf.glyph, into: &recording) { recording.draw(leaf.transform, into: &sink) }
        }
        return true
    }

    // MARK: - For hinting

    /// What a glyph is made of, before any scaling and composition.
    package enum Part {
        /// The glyph's points have been added to `points`.
        case simple(instructions: Range<Int>)
        /// Its components have been added to `components`, from `first` on, and their offsets to `offsets`.
        case composite(instructions: Range<Int>, first: Int)
    }

    /// Loads one glyph at the current design-space position, without its components.
    package mutating func loadPart(_ g: Int, isFirst: Bool) -> Part? {
        if isFirst {
            budget = 1 << 20
            points.removeAll(keepingCapacity: true)
            if !components.isEmpty { removeComponents(from: 0) }
        }
        budget &-= 16
        let data = source.face.data
        let b = FontBytes(data.span.bytes, end: source.glyf.upperBound), all = FontBytes(data.span.bytes)
        guard budget > 0, let range = source.glyphRange(all, g) else { return nil }
        let at = range.lowerBound, start = points.count
        edges = metricPoints(all, g, range)
        let contours = range.count < 10 ? 0 : b.i16(at)
        if contours >= 0 {
            var instructions = 0..<0
            if contours > 0 {
                guard loadSimple(b, at &+ 10, end: range.upperBound, contours, metricsOnly: false) else { return nil }
                let code = at &+ 12 &+ contours &* 2
                instructions = code..<min(code &+ b.u16(code &- 2), range.upperBound)
            }
            if source.gvar != 0, !varyPoints(all, g, from: start) { return nil }
            return .simple(instructions: instructions)
        }
        guard let list = loadComponents(b, at &+ 10, end: range.upperBound), varyOffsets(all, g, from: list.first) else { return nil }
        return .composite(instructions: list.code, first: list.first)
    }

    /// Forgets components from `first` on.
    package mutating func removeComponents(from first: Int) {
        components.removeLast(components.count &- first); offsets.removeLast(offsets.count &- first)
    }

    private mutating func loadComponents(_ b: borrowing FontBytes, _ at: Int, end: Int) -> (first: Int, code: Range<Int>)? {
        let first = components.count
        var p = at, code = 0..<0
        while p != 0 {
            budget &-= 16
            guard p &+ 6 <= end, budget > 0 else { return nil }
            let c = Component(b, p)
            components.append(c)
            offsets.append(OutlinePoint(x: c.hasOffset ? Float(c.arg1) : 0, y: c.hasOffset ? Float(c.arg2) : 0))
            if c.next == 0, c.flags & 0x100 != 0 {
                let start = c.end &+ 2
                code = start..<max(start, min(start &+ b.u16(c.end), end))
            }
            p = c.next
        }
        return (first, code)
    }

    /// `gvar` moves points and metric points together.
    private mutating func varyPoints(_ all: borrowing FontBytes, _ g: Int, from first: Int, metricsOnly: Bool = false) -> Bool {
        var list: [OutlinePoint] = []
        swap(&list, &points)
        defer { swap(&list, &points) }
        return vary(all, g, &list, from: first, metricsOnly: metricsOnly)
    }

    /// It moves the offsets of the components as if they were points.
    private mutating func varyOffsets(_ all: borrowing FontBytes, _ g: Int, from first: Int) -> Bool {
        if source.gvar == 0 { return true }
        var list: [OutlinePoint] = []
        swap(&list, &offsets)
        defer { swap(&list, &offsets) }
        return vary(all, g, &list, from: first, metricsOnly: false)
    }

    /// The metric points of a glyph.
    private func metricPoints(_ all: borrowing FontBytes, _ g: Int, _ range: Range<Int>) -> InlineArray<4, OutlinePoint> {
        let blank = range.count < 10
        let xMin = blank ? 0 : all.i16(range.lowerBound &+ 2), yMax = blank ? 0 : all.i16(range.lowerBound &+ 8)
        let left = xMin &- (source.horizontal.bearing(g, all) ?? 0), top = yMax &+ (source.vertical.bearing(g, all) ?? 0)
        return [
            OutlinePoint(x: Float(left), y: 0), OutlinePoint(x: Float(left &+ source.horizontal.advance(g, all)), y: 0),
            OutlinePoint(x: 0, y: Float(top)), OutlinePoint(x: 0, y: Float(top &- source.vertical.advance(g, all))),
        ]
    }

    // MARK: - source.glyf

    /// Appends the points of a glyph and sets `metrics`.
    private mutating func loadGlyph(_ g: Int, depth: Int, metricsOnly: Bool) -> Bool {
        budget &-= 16
        guard depth <= 64, budget > 0 else { return false }
        let data = source.face.data
        let b = FontBytes(data.span.bytes, end: source.glyf.upperBound), all = FontBytes(data.span.bytes)
        guard let range = source.glyphRange(all, g) else { return false }
        let at = range.lowerBound
        edges = metricPoints(all, g, range)
        let contours = range.count < 10 ? 0 : b.i16(at)
        if contours >= 0 {
            let first = points.count
            if contours > 0, !loadSimple(b, at &+ 10, end: range.upperBound, contours, metricsOnly: metricsOnly) { return false }
            if source.gvar != 0, !varyPoints(all, g, from: first, metricsOnly: metricsOnly) { return false }
            for i in 0..<4 { metrics[i] = Point2D(x: edges[i].x, y: edges[i].y) }
            if metricsOnly { points.removeLast(points.count &- first) }
            return true
        }
        return loadComposite(b, all, g, at &+ 10, end: range.upperBound, depth: depth, metricsOnly: metricsOnly)
    }

    private mutating func loadSimple(_ b: borrowing FontBytes, _ at: Int, end: Int, _ contours: Int, metricsOnly: Bool) -> Bool {
        let last = b.u16(at &+ (contours &- 1) &* 2), n = last &+ 1
        budget &-= n
        guard at &+ contours &* 2 &+ 2 <= end, budget > 0 else { return false }
        if metricsOnly { points.append(contentsOf: repeatElement(OutlinePoint(x: 0, y: 0, endsContour: false), count: n)); return true }
        let first = points.count, start = at &+ contours &* 2
        guard Self.readOutline(b, start &+ 2 &+ b.u16(start), end: end, n, &flags, &points) else { return false }
        var previous = -1
        for c in 0..<contours {
            let e = b.u16(at &+ c &* 2)
            if e < previous || e > last { return false }
            points[first &+ e].endsContour = true
            previous = e
        }
        return true
    }

    /// Reads flags and coordinates of `n` points, and adds the points.
    ///
    /// Which of its forms a coordinate has is close to random, so there are no branches on it: mispredicting them took most of the time.
    private static func readOutline(
        _ b: borrowing FontBytes, _ start: Int, end: Int, _ n: Int, _ flagArray: inout [UInt8], _ points: inout [OutlinePoint]
    ) -> Bool {
        guard let p = expandFlags(b, start, end: end, n, &flagArray) else { return false }
        return readCoordinates(b, p, end: end, n, flagArray.span, &points)
    }

    private static func readCoordinates(_ b: borrowing FontBytes, _ p: Int, end: Int, _ n: Int, _ flags: Span<UInt8>, _ points: inout [OutlinePoint]) -> Bool {
        let (across, up) = lengths(flags.bytes, n)
        guard p &+ across &+ up <= end else { return false }
        // Two bytes are read even where one or none counts.
        guard p >= 0, p &+ across &+ up &+ 2 <= b.count else { return readLastOutline(b, p, p &+ across, n, flags, &points) }
        let raw = b.raw
        points.append(addingCapacity: n) { out in
            var atX = p, atY = p &+ across, x: Int32 = 0, y: Int32 = 0
            for i in 0..<n {
                let f = Int32(truncatingIfNeeded: flags[i])
                let wideX = Int32(raw.load(fromByteOffset: atX, as: Int16.self, .bigEndian)), wideY = Int32(raw.load(fromByteOffset: atY, as: Int16.self, .bigEndian))
                let byteX = wideX &>> 8 & 0xFF, byteY = wideY &>> 8 & 0xFF
                let shortX = f & 16 != 0 ? byteX : 0 &- byteX, shortY = f & 32 != 0 ? byteY : 0 &- byteY
                let longX = f & 16 != 0 ? 0 : wideX, longY = f & 32 != 0 ? 0 : wideY
                x &+= f & 2 != 0 ? shortX : longX
                y &+= f & 4 != 0 ? shortY : longY
                atX &+= Int(f & 2 != 0 ? 1 : 2 &- (f &>> 3 & 2))
                atY &+= Int(f & 4 != 0 ? 1 : 2 &- (f &>> 4 & 2))
                out.append(OutlinePoint(x: Float(x), y: Float(y), isOnCurve: f & 1 != 0, endsContour: false))
            }
        }
        return true
    }

    /// Writes out repeated flags. Returns where the coordinates start.
    ///
    /// Copies everything up to the next repeated flag at once, and then that one many times, needed or not.
    private static func expandFlags(_ b: borrowing FontBytes, _ start: Int, end: Int, _ n: Int, _ flags: inout [UInt8]) -> Int? {
        if flags.count < n &+ 40 { flags = Array(repeating: 0, count: max(n &+ 40, 256)) }
        var list = flags.mutableSpan, out = list.mutableBytes
        var p = start, i = 0
        let raw = b.raw, roomy = min(end, b.count) &- 10
        while i < n {
            if p > roomy || p < 0 {
                // The last few bytes.
                guard p < end else { return nil }
                let f = UInt8(truncatingIfNeeded: b.u8(p))
                p &+= 1
                var more = 1
                if f & 8 != 0 { more &+= b.u8(p); p &+= 1 }
                for _ in 0..<min(more, n &- i) { out.storeBytes(of: f, toByteOffset: i, as: UInt8.self); i &+= 1 }
                continue
            }
            let word = raw.load(fromByteOffset: p, as: UInt64.self, .littleEndian)
            out.storeBytes(of: word.littleEndian, toByteOffset: i, as: UInt64.self)
            let plain = (word & 0x0808_0808_0808_0808).trailingZeroBitCount &>> 3
            i &+= plain; p &+= plain
            if i >= n { return p &- (i &- n) }
            let f = raw.load(fromByteOffset: p, as: UInt8.self), more = Int(raw.load(fromByteOffset: p &+ 1, as: UInt8.self))
            let repeats = f & 8 != 0
            out.storeBytes(of: SIMD16<UInt8>(repeating: f), toByteOffset: i, as: SIMD16<UInt8>.self)
            let count = min(repeats ? more &+ 1 : 1, n &- i)
            if count > 16 { for k in 16..<count { out.storeBytes(of: f, toByteOffset: i &+ k, as: UInt8.self) } }
            i &+= count
            p &+= repeats ? 2 : 1
        }
        return p
    }

    /// How many bytes all x and all y coordinates take, by the flags: one for each short one, two unless it's the same as before.
    private static func lengths(_ flags: RawSpan, _ n: Int) -> (x: Int, y: Int) {
        let ones: UInt64 = 0x0101_0101_0101_0101
        var x = 0, y = 0, i = 0
        while i < n {
            // Eight flags in one number.
            let w = flags.load(fromByteOffset: i, as: UInt64.self, .littleEndian), mask = n &- i >= 8 ? UInt64.max : 1 &<< UInt64((n &- i) &* 8) &- 1
            let shortX = w &>> 1 & ones, shortY = w &>> 2 & ones
            let a = (shortX | ((shortX | w &>> 4 & ones) ^ ones) &<< 1) & mask, b = (shortY | ((shortY | w &>> 5 & ones) ^ ones) &<< 1) & mask
            x &+= Int((a &* ones) &>> 56); y &+= Int((b &* ones) &>> 56)
            i &+= 8
        }
        return (x, y)
    }

    /// The same for a glyph at the very end of a file.
    private static func readLastOutline(_ b: borrowing FontBytes, _ atX: Int, _ atY: Int, _ n: Int, _ flags: Span<UInt8>, _ points: inout [OutlinePoint]) -> Bool {
        var atX = atX, atY = atY, x = 0, y = 0
        for i in 0..<n {
            let f = Int(flags[i])
            if f & 2 != 0 { let d = b.u8(atX); atX &+= 1; x &+= f & 16 != 0 ? d : -d } else if f & 16 == 0 { x &+= b.i16(atX); atX &+= 2 }
            if f & 4 != 0 { let d = b.u8(atY); atY &+= 1; y &+= f & 32 != 0 ? d : -d } else if f & 32 == 0 { y &+= b.i16(atY); atY &+= 2 }
            points.append(OutlinePoint(x: Float(x), y: Float(y), isOnCurve: f & 1 != 0, endsContour: false))
        }
        return true
    }

    package struct Component: BitwiseCopyable {
        package var flags = 0
        package var glyph = 0
        package var arg1 = 0
        package var arg2 = 0
        package var xx: Float = 1, yx: Float = 0, xy: Float = 0, yy: Float = 1
        var next = 0, end = 0
        package var hasOffset: Bool { flags & 2 != 0 }

        init(_ b: borrowing FontBytes, _ at: Int) {
            flags = b.u16(at)
            var p = at &+ 2
            if flags & 0x2000 != 0 { glyph = b.u8(p) &<< 16 | b.u16(p &+ 1); p &+= 3 } else { glyph = b.u16(p); p &+= 2 }
            let signed = flags & 2 != 0
            if flags & 1 != 0 {
                arg1 = signed ? b.i16(p) : b.u16(p); arg2 = signed ? b.i16(p &+ 2) : b.u16(p &+ 2); p &+= 4
            } else {
                arg1 = signed ? b.i8(p) : b.u8(p); arg2 = signed ? b.i8(p &+ 1) : b.u8(p &+ 1); p &+= 2
            }
            func scale(_ i: Int) -> Float { Float(b.i16(p &+ i &* 2)) / 16384 }
            if flags & 8 != 0 { xx = scale(0); yy = xx; p &+= 2 }
            else if flags & 0x40 != 0 { xx = scale(0); yy = scale(1); p &+= 4 }
            else if flags & 0x80 != 0 { xx = scale(0); yx = scale(1); xy = scale(2); yy = scale(3); p &+= 8 }
            end = p
            next = flags & 0x20 != 0 ? p : 0
        }
    }

    private mutating func loadComposite(
        _ b: borrowing FontBytes, _ all: borrowing FontBytes, _ g: Int, _ at: Int, end: Int,
        depth: Int, metricsOnly: Bool
    ) -> Bool {
        guard let list = loadComponents(b, at, end: end), varyOffsets(all, g, from: list.first) else { return false }
        let start = points.count, count = components.count &- list.first
        var own = InlineArray<4, Point2D> { Point2D(x: edges[$0].x, y: edges[$0].y) }
        defer { removeComponents(from: list.first) }
        for i in list.first..<list.first &+ count {
            let c = components[i]
            let usesMetrics = c.flags & 0x200 != 0
            if metricsOnly, !usesMetrics { continue }
            if c.glyph == g { continue }
            let first = points.count
            guard loadGlyph(c.glyph, depth: depth &+ 1, metricsOnly: metricsOnly) else { return false }
            if usesMetrics { own = metrics }
            if metricsOnly { continue }
            budget &-= points.count &- first
            var dx = offsets[i].x, dy = offsets[i].y
            let isScaled = c.xx != 1 || c.yy != 1 || c.xy != 0 || c.yx != 0
            if isScaled, c.flags & 0x1800 == 0x800 { (dx, dy) = (dx * c.xx + dy * c.xy, dx * c.yx + dy * c.yy) }
            if isScaled {
                for k in first..<points.count {
                    let x = points[k].x, y = points[k].y
                    points[k].x = x * c.xx + y * c.xy; points[k].y = x * c.yx + y * c.yy
                }
            }
            if !c.hasOffset, start &+ c.arg1 < points.count, first &+ c.arg2 < points.count {
                dx = points[start &+ c.arg1].x - points[first &+ c.arg2].x
                dy = points[start &+ c.arg1].y - points[first &+ c.arg2].y
            }
            if dx != 0 || dy != 0 { for k in first..<points.count { points[k].x += dx; points[k].y += dy } }
        }
        metrics = own
        return true
    }

    // MARK: - source.gvar

    private struct DeltaScratch {
        var x: [Float] = [], y: [Float] = []
        var sumX: [Float] = [], sumY: [Float] = []
        var isTouched: [Bool] = []
        var shared: [Int] = [], own: [Int] = []
    }

    /// Reads packed point numbers. `false` stands for "all points".
    package static func readPoints(_ b: borrowing FontBytes, _ p: inout Int, into list: inout [Int]) -> Bool {
        list.removeAll(keepingCapacity: true)
        var n = b.u8(p); p &+= 1
        if n == 0 { return false }
        if n & 0x80 != 0 { n = (n & 0x7F) &<< 8 | b.u8(p); p &+= 1 }
        var current = 0
        while list.count < n, p < b.count {
            let c = b.u8(p); p &+= 1
            for _ in 0..<min(c & 0x7F &+ 1, n &- list.count) {
                if c & 0x80 != 0 { current &+= b.u16(p); p &+= 2 } else { current &+= b.u8(p); p &+= 1 }
                list.append(current)
            }
        }
        return true
    }

    @inline(__always)
    package static func readDeltas(_ b: borrowing FontBytes, _ p: inout Int, _ n: Int, _ body: (Int, Float) -> Void) {
        var i = 0
        while i < n, p < b.count {
            let c = b.u8(p); p &+= 1
            let run = min(c & 0x3F &+ 1, n &- i)
            switch c & 0xC0 {
            case 0: for k in 0..<run { body(i &+ k, Float(b.i8(p &+ k))) }; p &+= run
            case 0x40: for k in 0..<run { body(i &+ k, Float(b.i16(p &+ k &* 2))) }; p &+= run &* 2
            case 0x80: break
            default: for k in 0..<run { body(i &+ k, Float(b.i32(p &+ k &* 4))) }; p &+= run &* 4
            }
            i &+= run
        }
    }

    /// Moves `list[first...]` and `edges` to the current design-space position.
    private mutating func vary(_ b: borrowing FontBytes, _ g: Int, _ list: inout [OutlinePoint], from first: Int, metricsOnly: Bool) -> Bool {
        guard g < b.u16(source.gvar &+ 12) else { return true }
        for i in 0..<4 { list.append(edges[i]) }
        defer {
            for i in 0..<4 { edges[i] = list[list.count &- 4 &+ i] }
            list.removeLast(4)
        }
        let axes = b.u16(source.gvar &+ 4), long = b.u16(source.gvar &+ 14) & 1 != 0
        let at = long ? b.u32(source.gvar &+ 20 &+ g &* 4) : b.u16(source.gvar &+ 20 &+ g &* 2) &* 2
        let end = long ? b.u32(source.gvar &+ 24 &+ g &* 4) : b.u16(source.gvar &+ 22 &+ g &* 2) &* 2
        guard end > at else { return true }
        let start = source.gvar &+ b.u32(source.gvar &+ 16) &+ at
        let count = b.u16(start), n = list.count &- first
        var header = start &+ 4, data = start &+ b.u16(start &+ 2)
        var hasShared = false
        if count & 0x8000 != 0 { hasShared = Self.readPoints(b, &data, into: &deltas.shared) }
        deltas.sumX.removeAll(keepingCapacity: true)
        let skipped = metricsOnly ? max(0, n &- 4) : 0
        for _ in 0..<(count & 0xFFF) {
            guard header &+ 4 <= b.count else { break }
            let size = b.u16(header), index = b.u16(header &+ 2)
            header &+= 4
            var peak = 0, middle = 0
            if index & 0x8000 != 0 { peak = header; header &+= axes &* 2 }
            if index & 0x4000 != 0 { middle = header; header &+= axes &* 4 }
            var p = data
            data &+= size
            budget &-= 1 &+ axes
            guard budget > 0 else { return false }
            let shared = index & 0xFFF
            let s = peak == 0 && middle == 0 ? (shared < source.sharedScalars.count ? source.sharedScalars[shared] : 0)
                : GlyphOutlines.scalar(b, peak: peak != 0 ? peak : source.gvar &+ b.u32(source.gvar &+ 8) &+ shared &* axes &* 2, middle: middle, axes: axes, source.coordinates)
            if s == 0 { continue }
            budget &-= n
            if deltas.sumX.isEmpty {
                deltas.sumX.append(contentsOf: repeatElement(0, count: n))
                deltas.sumY.removeAll(keepingCapacity: true)
                deltas.sumY.append(contentsOf: repeatElement(0, count: n))
            }
            let isPrivate = index & 0x2000 != 0
            let hasOwn = isPrivate && Self.readPoints(b, &p, into: &deltas.own)
            if !(isPrivate ? hasOwn : hasShared) {
                Self.readDeltas(b, &p, n) { i, d in if i >= skipped { deltas.sumX[i] += d * s } }
                Self.readDeltas(b, &p, n) { i, d in if i >= skipped { deltas.sumY[i] += d * s } }
                continue
            }
            if deltas.x.count < n {
                let more = n &- deltas.x.count
                deltas.x.append(contentsOf: repeatElement(0, count: more)); deltas.y.append(contentsOf: repeatElement(0, count: more))
                deltas.isTouched.append(contentsOf: repeatElement(false, count: more))
            }
            for i in 0..<n { deltas.x[i] = 0; deltas.y[i] = 0; deltas.isTouched[i] = false }
            let m = isPrivate ? deltas.own.count : deltas.shared.count
            budget &-= m
            func point(_ k: Int) -> Int { isPrivate ? deltas.own[k] : deltas.shared[k] }
            Self.readDeltas(b, &p, m) { k, d in let i = point(k); if i < n { deltas.x[i] = d * s } }
            Self.readDeltas(b, &p, m) { k, d in let i = point(k); if i < n { deltas.y[i] = d * s } }
            for k in 0..<m { let i = point(k); if i < n { deltas.isTouched[i] = true } }
            if !metricsOnly { inferDeltas(list, from: first, count: n) }
            for i in skipped..<n { deltas.sumX[i] += deltas.x[i]; deltas.sumY[i] += deltas.y[i] }
        }
        if !deltas.sumX.isEmpty {
            for i in skipped..<n { list[first &+ i].x += deltas.sumX[i]; list[first &+ i].y += deltas.sumY[i] }
        }
        return true
    }

    /// Points a tuple doesn't mention follow their neighbours on the contour.
    private mutating func inferDeltas(_ list: [OutlinePoint], from first: Int, count n: Int) {
        var start = 0
        while start < n {
            var end = start
            while end < n &- 1, !list[first &+ end].endsContour { end &+= 1 }
            defer { start = end &+ 1 }
            var anchor = start
            while anchor <= end, !deltas.isTouched[anchor] { anchor &+= 1 }
            if anchor > end || start == end { continue }
            // Walk around the contour from one touched point to the next.
            var previous = anchor
            repeat {
                var next = previous
                repeat { next = next == end ? start : next &+ 1 } while !deltas.isTouched[next]
                var i = previous == end ? start : previous &+ 1
                while i != next {
                    if deltas.isTouched[i] { break }
                    let a = list[first &+ previous], c = list[first &+ next], t = list[first &+ i]
                    deltas.x[i] = Self.infer(t.x, a.x, c.x, deltas.x[previous], deltas.x[next])
                    deltas.y[i] = Self.infer(t.y, a.y, c.y, deltas.y[previous], deltas.y[next])
                    i = i == end ? start : i &+ 1
                }
                previous = next
            } while previous != anchor
        }
    }
    @inline(__always)
    private static func infer(_ v: Float, _ a: Float, _ b: Float, _ da: Float, _ db: Float) -> Float {
        if a == b { return da == db ? da : 0 }
        if v <= min(a, b) { return a < b ? da : db }
        if v >= max(a, b) { return a > b ? da : db }
        return da + (v - a) / (b - a) * (db - da)
    }}
