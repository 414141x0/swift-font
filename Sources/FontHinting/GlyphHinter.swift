// FontHinting/GlyphHinter.swift
// Fits TrueType glyphs to the pixel grid with the programs that come with the font.

import FontCore
import FontParser

/// Runs a font's own hinting programs at one size and design-space position.
///
/// Making one runs the font's setup programs, so keep it for as long as you draw at that size. Coordinates come out in pixels.
public struct GlyphHinter: ~Copyable {
    public enum Style: Sendable {
        /// For text in shades of grey or colour. Letters keep their widths and horizontal positions; only heights are fitted.
        case smooth
        /// For text in black and white, and for looking at what a font was made for. Programs have full control.
        case monochrome
    }

    /// Points of the glyph loaded last, in pixels, with the left edge of its advance width at 0.
    public private(set) var points: [OutlinePoint] = []
    /// Its advance width in pixels.
    public private(set) var advance: Float = 0
    public var source: GlyphOutlines { outliner.source }
    public private(set) var ppem: Float = 0
    /// Whether the font's designers want it fitted at this size, when it's smoothed in both directions.
    public private(set) var isRecommended = true

    private var outliner: GlyphOutliner
    private var machine = HintMachine()
    private var edges = InlineArray<4, Vector>(repeating: .zero)
    /// The font says that none of its glyphs has a program.
    private var isPlain = false
    // What the setup programs left, to be put back when a glyph's program has changed it.
    private var values: [Int32] = [], storage: [Int32] = []
    private var twilightOriginal: [Vector] = [], twilightCurrent: [Vector] = [], twilightFlags: [UInt8] = []

    /// Nil if the font has no TrueType outlines, or if its setup programs say that there's nothing to do at this size.
    public init?(_ source: GlyphOutlines, ppem: Float, style: Style = .smooth) {
        outliner = GlyphOutliner(source)
        guard source.hasTrueTypeOutlines, !source.hasVariableComposites, ppem.isFinite, ppem >= 1, ppem <= 4096 else { return nil }
        let data = source.face.data, face = source.face
        let b = FontBytes(data.span.bytes)
        func table(_ tag: Tag) -> Range<Int> {
            face.range(of: tag) ?? 0..<0
        }
        let head = table(.head).lowerBound, maxp = table(.maxp), fpgm = table(.fpgm), prep = table(.prep), cvt = table(.cvt)
        let unitsPerEm = b.u16(head &+ 18)
        guard unitsPerEm > 0, maxp.count >= 32 else { return nil }
        var size = Int32((ppem * 64).rounded())
        // Some fonts only work at whole sizes.
        if b.u16(head &+ 16) & 8 != 0 { size = (size &+ 32) & ~63 }
        self.ppem = Float(size) / 64
        machine.size.scale = divide16(size, Int32(unitsPerEm))
        machine.size.ppem = (size &+ 32) &>> 6
        machine.size.pointSize = size
        machine.size.isSmooth = style == .smooth
        // `gasp`, or what Windows assumes without it.
        let gasp = table(.gasp)
        isRecommended = b.u16(maxp.lowerBound &+ 26) != 0
        machine.size.isSymmetric = !isRecommended || machine.size.ppem > 20
        if !gasp.isEmpty, b.u16(gasp.lowerBound) != 0 {
            for i in 0..<b.fit(b.u16(gasp.lowerBound &+ 2), gasp.lowerBound &+ 4, 4) {
                let at = gasp.lowerBound &+ 4 &+ i &* 4
                if b.u16(at) >= Int(machine.size.ppem) {
                    isRecommended = b.u16(at &+ 2) & 4 != 0; machine.size.isSymmetric = b.u16(at &+ 2) & 8 != 0
                    break
                }
            }
        }
        isPlain = b.u16(maxp.lowerBound &+ 26) == 0
        let fvar = table(.fvar)
        machine.size.axisCount = fvar.isEmpty ? 0 : Int32(min(b.u16(fvar.lowerBound &+ 8), 64))
        machine.coordinates = source.coordinates.map { Int32($0.rawValue) }
        machine.prepare(stackSize: b.u16(maxp.lowerBound &+ 24) &+ 32, functionCount: b.u16(maxp.lowerBound &+ 20),
                        storageCount: b.u16(maxp.lowerBound &+ 18), twilightCount: b.u16(maxp.lowerBound &+ 16) &+ 4)

        let n = cvt.count / 2
        var sums = [Float](repeating: 0, count: source.coordinates.isEmpty ? 0 : n)
        if !sums.isEmpty { Self.varyValues(b, table(.cvar), source.coordinates, &sums) }
        machine.values.reserveCapacity(n)
        for i in 0..<n {
            let v = Int32(truncatingIfNeeded: b.i16(cvt.lowerBound &+ i &* 2))
            // Varied values are cut to whole units.
            machine.values.append(multiply16(sums.isEmpty ? v : (v &* 64 &+ Self.integer((sums[i] * 64).rounded())) / 64, machine.size.scale))
        }

        machine.run(b, fpgm, .font)
        machine.defaults = HintDefaults()
        machine.run(b, prep, .controlValues)
        if machine.control & 1 != 0 { return nil }
        machine.hasDirtyValues = false; machine.hasDirtyStorage = false; machine.hasDirtyTwilight = false
        values = machine.values; storage = machine.storage
        twilightOriginal = machine.original; twilightCurrent = machine.current; twilightFlags = machine.flags
    }

    /// Adds what `cvar` has to say about the control values.
    private static func varyValues(_ b: borrowing FontBytes, _ table: Range<Int>, _ coordinates: [F2Dot14], _ sums: inout [Float]) {
        guard table.count >= 8 else { return }
        let count = b.u16(table.lowerBound &+ 4), axes = coordinates.count
        var header = table.lowerBound &+ 8, data = table.lowerBound &+ b.u16(table.lowerBound &+ 6)
        var shared: [Int] = [], own: [Int] = [], budget = 4_000_000
        let hasShared = count & 0x8000 != 0 && GlyphOutliner.readPoints(b, &data, into: &shared)
        for _ in 0..<(count & 0xFFF) {
            guard header &+ 4 <= b.count, budget > 0 else { return }
            let size = b.u16(header), index = b.u16(header &+ 2)
            header &+= 4
            var peak = 0, middle = 0
            if index & 0x8000 != 0 { peak = header; header &+= axes &* 2 }
            if index & 0x4000 != 0 { middle = header; header &+= axes &* 4 }
            var p = data
            data &+= size
            if peak == 0 { continue }
            let s = GlyphOutlines.scalar(b, peak: peak, middle: middle, axes: axes, coordinates)
            if s == 0 { continue }
            let isPrivate = index & 0x2000 != 0, hasOwn = isPrivate && GlyphOutliner.readPoints(b, &p, into: &own)
            let isAll = !(isPrivate ? hasOwn : hasShared), n = isAll ? sums.count : isPrivate ? own.count : shared.count
            budget &-= n
            GlyphOutliner.readDeltas(b, &p, n) { k, d in
                let i = isAll ? k : isPrivate ? own[k] : shared[k]
                if i < sums.count { sums[i] += d * s }
            }
        }
    }

    /// Loads a glyph and fits it. Returns false if the font has no sound outline for it.
    public mutating func load(_ glyph: UInt32) -> Bool {
        points.removeAll(keepingCapacity: true)
        advance = 0
        let first = machine.twilightCount
        machine.pointCount = first
        machine.ends.removeAll(keepingCapacity: true)
        if isPlain {
            if let sides = loadPlain(Int(glyph), depth: 0) { finishPlain(sides); return true }
            // It was wrong, or the glyph is broken.
            isPlain = false
        }
        let data = source.face.data
        // The programs of components may leave something for the program that puts them together, but not for other glyphs.
        let isSound = loadGlyph(FontBytes(data.span.bytes), Int(glyph), depth: 0)
        restore()
        guard isSound else { return false }
        let left = edges[0].x
        let current = machine.current.span, flags = machine.flags.span
        for i in first..<machine.pointCount {
            let p = current[i]
            points.append(OutlinePoint(x: Float(p.x &- left) / 64, y: Float(p.y) / 64, isOnCurve: flags[i] & HintMachine.onCurve != 0, endsContour: false))
        }
        for e in machine.ends { points[Int(e) &- first].endsContour = true }
        advance = Float(edges[1].x &- left) / 64
        return true
    }

    /// Loads a glyph and draws it.
    @discardableResult
    public mutating func draw<S: OutlineSink>(_ glyph: UInt32, into sink: inout S) -> Bool {
        guard load(glyph) else { return false }
        OutlinePoint.trace(points.span, into: &sink)
        return true
    }

    /// Adds a glyph's points to the machine's, and sets `edges`.
    private mutating func loadGlyph(_ b: borrowing FontBytes, _ g: Int, depth: Int) -> Bool {
        guard depth < 32, let part = outliner.loadPart(g, isFirst: depth == 0) else { return false }
        let start = machine.pointCount, firstContour = machine.ends.count, scale = machine.size.scale
        switch part {
        case .simple(let instructions):
            for k in 0..<4 { outliner.points.append(outliner.edges[k]) }
            let n = outliner.points.count
            defer { outliner.points.removeAll(keepingCapacity: true) }
            machine.reserve(n)
            Self.place(outliner.points.span, at: start, scale, hasProgram: !instructions.isEmpty, &machine.unscaled, &machine.original, &machine.current, &machine.flags, &machine.ends)
            machine.pointCount &+= n
            run(b, instructions, from: start, firstContour, isComposite: false)
            return true

        case .composite(let instructions, let firstComponent):
            var own = scaledEdges()
            defer { outliner.removeComponents(from: firstComponent) }
            for k in firstComponent..<outliner.components.count {
                let c = outliner.components[k], offset = outliner.offsets[k]
                let first = machine.pointCount
                guard loadGlyph(b, c.glyph, depth: depth &+ 1) else { return false }
                if c.flags & 0x200 != 0 { own = edges }
                let xx = Self.integer(c.xx * 65536), xy = Self.integer(c.xy * 65536), yx = Self.integer(c.yx * 65536), yy = Self.integer(c.yy * 65536)
                let isTransformed = c.flags & 0xC8 != 0
                if isTransformed {
                    for i in first..<machine.pointCount {
                        let p = machine.current[i]
                        machine.current[i] = Vector(multiply16(p.x, xx) &+ multiply16(p.y, xy), multiply16(p.x, yx) &+ multiply16(p.y, yy))
                    }
                }
                var move: Vector
                if c.hasOffset {
                    move = self.move(c, offset, isTransformed ? Vector(Self.length(xx, xy), Self.length(yy, yx)) : nil)
                } else {
                    let a = start &+ c.arg1, d = first &+ c.arg2
                    guard a < machine.pointCount, d < machine.pointCount else { return false }
                    move = machine.current[a] &- machine.current[d]
                }
                if move != .zero { for i in first..<machine.pointCount { machine.current[i] &+= move } }
            }
            edges = own
            if instructions.isEmpty { return true }
            // For the glyph's own program the components as they are now are the original.
            machine.reserve(4)
            for k in 0..<4 {
                machine.current[machine.pointCount] = edges[k]; machine.flags[machine.pointCount] = 0
                machine.pointCount &+= 1
            }
            for i in start..<machine.pointCount {
                machine.original[i] = machine.current[i]; machine.unscaled[i] = machine.current[i]
                machine.flags[i] &= HintMachine.onCurve
            }
            run(b, instructions, from: start, firstContour, isComposite: true)
            return true
        }
    }

    private func scaledEdges() -> InlineArray<4, Vector> {
        let scale = machine.size.scale
        return InlineArray { k in Vector(multiply16(Self.integer(outliner.edges[k].x.rounded()), scale), multiply16(Self.integer(outliner.edges[k].y.rounded()), scale)) }
    }

    /// Where a component goes. `stretch` is by how much it is scaled.
    private func move(_ c: GlyphOutliner.Component, _ offset: OutlinePoint, _ stretch: Vector?) -> Vector {
        var x = Self.integer(offset.x.rounded()), y = Self.integer(offset.y.rounded())
        if let stretch, c.flags & 0x1800 == 0x800 { x = multiply16(x, stretch.x); y = multiply16(y, stretch.y) }
        var move = Vector(multiply16(x, machine.size.scale), multiply16(y, machine.size.scale))
        if c.flags & 4 != 0 {
            if !machine.size.isSmooth { move.x = (move.x &+ 32) & ~63 }
            move.y = (move.y &+ 32) & ~63
        }
        return move
    }

    // MARK: - Glyphs without programs

    /// Does the same as `loadGlyph` if there are no programs, but leaves the points where they are, in 64ths of a pixel, and returns
    /// both sides of the advance width. Nil if there are.
    private mutating func loadPlain(_ g: Int, depth: Int) -> SIMD2<Int32>? {
        let start = outliner.points.count
        guard depth < 32, let part = outliner.loadPart(g, isFirst: depth == 0) else { return nil }
        switch part {
        case .simple(let instructions):
            guard instructions.isEmpty else { return nil }
            Self.scale(&outliner.points, from: start, machine.size.scale, isVaried: !source.coordinates.isEmpty)
            let sides = plainSides()
            return machine.size.isSmooth ? sides : (sides &+ Vector(repeating: 32)) & Vector(repeating: ~63)
        case .composite(let instructions, let firstComponent):
            guard instructions.isEmpty else { return nil }
            var own = plainSides()
            for k in firstComponent..<outliner.components.count {
                let c = outliner.components[k], offset = outliner.offsets[k], first = outliner.points.count
                guard let sides = loadPlain(c.glyph, depth: depth &+ 1) else { return nil }
                if c.flags & 0x200 != 0 { own = sides }
                var stretch: Vector?
                if c.flags & 0xC8 != 0 {
                    let xx = Self.integer(c.xx * 65536), xy = Self.integer(c.xy * 65536), yx = Self.integer(c.yx * 65536), yy = Self.integer(c.yy * 65536)
                    stretch = Vector(Self.length(xx, xy), Self.length(yy, yx))
                    for i in first..<outliner.points.count {
                        let x = Self.integer(outliner.points[i].x), y = Self.integer(outliner.points[i].y)
                        outliner.points[i].x = Float(multiply16(x, xx) &+ multiply16(y, xy)); outliner.points[i].y = Float(multiply16(x, yx) &+ multiply16(y, yy))
                    }
                }
                var x: Float, y: Float
                if c.hasOffset { let m = move(c, offset, stretch); x = Float(m.x); y = Float(m.y) } else {
                    let a = start &+ c.arg1, d = first &+ c.arg2
                    guard a < outliner.points.count, d < outliner.points.count else { return nil }
                    x = outliner.points[a].x - outliner.points[d].x; y = outliner.points[a].y - outliner.points[d].y
                }
                if x != 0 || y != 0 { Self.move(&outliner.points, from: first, x, y) }
            }
            outliner.removeComponents(from: firstComponent)
            return own
        }
    }

    private func plainSides() -> SIMD2<Int32> {
        let left = outliner.edges[0].x.rounded(), right = outliner.edges[1].x.rounded()
        return Vector(multiply16(Self.integer(left), machine.size.scale), multiply16(Self.integer(right), machine.size.scale))
    }

    private mutating func finishPlain(_ sides: SIMD2<Int32>) {
        swap(&points, &outliner.points)
        let left = Float(sides.x)
        var list = points.mutableSpan
        for i in list.indices { list[i].x = (list[i].x - left) * 0.015625; list[i].y *= 0.015625 }
        advance = Float(sides.y &- sides.x) / 64
    }

    private static func scale(_ points: inout [OutlinePoint], from first: Int, _ scale: Int32, isVaried: Bool) {
        var list = points.mutableSpan
        // A double holds every product.
        let factor = Double(scale) / 65536
        for i in first..<list.count {
            let p = list[i], x = p.x.rounded(), y = p.y.rounded()
            if isVaried, p.x != x || p.y != y {
                list[i].x = Float(multiply22(integer((p.x * 64).rounded()), scale)); list[i].y = Float(multiply22(integer((p.y * 64).rounded()), scale))
            } else { list[i].x = Float((Double(p.x) * factor).rounded()); list[i].y = Float((Double(p.y) * factor).rounded()) }
        }
    }

    private static func move(_ points: inout [OutlinePoint], from first: Int, _ x: Float, _ y: Float) {
        var list = points.mutableSpan
        for i in first..<list.count { list[i].x += x; list[i].y += y }
    }

    /// Adds scaled points to the machine's.
    private static func place(
        _ points: Span<OutlinePoint>, at start: Int, _ scale: Int32, hasProgram: Bool, _ unscaled: inout [Vector], _ original: inout [Vector], _ current: inout [Vector],
        _ flags: inout [UInt8], _ ends: inout [Int32]
    ) {
        let n = points.count
        var u = unscaled.mutableSpan, o = original.mutableSpan, c = current.mutableSpan, f = flags.mutableSpan
        for i in 0..<n {
            let p = points[i]
            let x = p.x.rounded(), y = p.y.rounded(), v = Vector(Self.integer(x), Self.integer(y))
            // Deltas are parts of units: they count for where a point is, but not for what it was.
            let at = p.x == x && p.y == y ? Vector(multiply16(v.x, scale), multiply16(v.y, scale))
                : Vector(multiply22(Self.integer((p.x * 64).rounded()), scale), multiply22(Self.integer((p.y * 64).rounded()), scale))
            if hasProgram { u[start &+ i] = v; o[start &+ i] = at }
            c[start &+ i] = at
            f[start &+ i] = p.isOnCurve ? HintMachine.onCurve : 0
            if p.endsContour, i < n &- 4 { ends.append(Int32(truncatingIfNeeded: start &+ i)) }
        }
    }

    /// Runs the program of a glyph whose points and four metric points come last, and takes away the metric points.
    private mutating func run(_ b: borrowing FontBytes, _ code: Range<Int>, from start: Int, _ firstContour: Int, isComposite: Bool) {
        let n = machine.pointCount &- 4
        for k in 0..<4 { edges[k] = machine.current[n &+ k] }
        if !code.isEmpty {
            for i in n..<n &+ 4 { machine.current[i] = (machine.current[i] &+ Vector(repeating: 32)) & Vector(repeating: ~63) }
            machine.run(b, code, .glyph, points: start..<n &+ 4, firstContour: firstContour, isComposite: isComposite)
            if !machine.isCautious { for k in 0..<4 { edges[k] = machine.current[n &+ k] } }
        } else if !machine.size.isSmooth {
            for k in 0..<4 { edges[k] = (edges[k] &+ Vector(repeating: 32)) & Vector(repeating: ~63) }
        }
        machine.pointCount = n
    }

    private mutating func restore() {
        if machine.hasDirtyValues { for i in 0..<values.count { machine.values[i] = values[i] } }
        if machine.hasDirtyStorage { for i in 0..<storage.count { machine.storage[i] = storage[i] } }
        if machine.hasDirtyTwilight {
            for i in 0..<twilightCurrent.count {
                machine.original[i] = twilightOriginal[i]; machine.current[i] = twilightCurrent[i]; machine.flags[i] = twilightFlags[i]
            }
        }
        machine.hasDirtyValues = false; machine.hasDirtyStorage = false; machine.hasDirtyTwilight = false
    }

    /// The length of the vector, about.
    private static func length(_ a: Int32, _ b: Int32) -> Int32 {
        let a = a < 0 ? 0 &- a : a, b = b < 0 ? 0 &- b : b
        return a > b ? a &+ (3 &* b) &>> 3 : b &+ (3 &* a) &>> 3
    }
    /// Damaged variation data can lead anywhere.
    @inline(__always) private static func integer(_ v: Float) -> Int32 { abs(v) < 1e9 ? Int32(v) : 0 }
}
