// FontShaper/ShapingFont.swift
// A face at a size and a point in its design space. Cheap to copy; the face is shared.

import FontCore
import FontParser
import FontUnicode
import Sync

/// Bounding box of a glyph's ink. `height` is negative: it runs down from `yBearing`.
public struct GlyphExtents: Equatable, BitwiseCopyable, Sendable {
    public var xBearing: Int32
    public var yBearing: Int32
    public var width: Int32
    public var height: Int32
}

/// Boldness and slant made up by moving outlines, for families that lack the real thing.
public struct SyntheticStyle: Equatable, BitwiseCopyable, Sendable {
    /// How much wider and taller strokes get, in ems.
    public var boldX: Float
    public var boldY: Float
    /// Whether glyphs get bolder without taking more room, like a grade axis.
    public var keepsAdvances: Bool
    /// Horizontal shift per unit of height; 0.2 is a typical oblique.
    public var slant: Float

    public init(boldX: Float = 0, boldY: Float = 0, keepsAdvances: Bool = false, slant: Float = 0) {
        self.boldX = boldX; self.boldY = boldY; self.keepsAdvances = keepsAdvances; self.slant = slant
    }
    public init(bold: Float = 0, slant: Float = 0) { self.init(boldX: bold, boldY: bold, slant: slant) }
}

/// To whole output units: halves go up, also below zero, so that shapes don't change when text moves across the origin.
@inline(__always)
func units(_ v: Float) -> Int32 {
    let r = (v + 0.5).rounded(.down)
    if r >= -2147483648, r < 2147483648 { return Int32(r) }
    return r > 0 ? .max : r < 0 ? .min : 0
}
@inline(__always) func saturated(_ v: Int) -> Int32 { Int32(clamping: v) }

/// How wide glyphs are somewhere on a font's axes. Worked out one by one at first, as many fonts are made for a few letters, and for all glyphs at once
/// when so many have been asked for that this is quicker.
private final class VariedAdvances: Sendable {
    private let face: ShapingFace, outlines: GlyphOutlines
    private let made = OnceCell<[UInt16]>(), variations = OnceCell<ItemVariations>(), asked = Atomic(0)

    /// `nil` if the widths don't vary.
    init?(_ face: ShapingFace, _ outlines: GlyphOutlines) {
        guard face.hasHorizontalMetrics, face.font.offset(of: .hvar, atLeast: 20) != 0 || face.font.hasTable(.gvar) else { return nil }
        self.face = face; self.outlines = outlines
    }
    /// The widths of all glyphs, or `nil` if it isn't worth it yet with `n` more.
    @inline(__always) func values(for n: Int) -> [UInt16]? {
        if let all = made.withValueIfInitialized({ $0 }) { return all }
        return count(n)
    }
    @inline(never) private func count(_ n: Int) -> [UInt16]? {
        if asked.wrappingAdd(n, ordering: .relaxed).newValue &<< 6 < face.glyphCount { return nil }
        return made.getOrInitialize { make() }
    }

    /// The width of one glyph.
    @inline(never) func value(of g: Int, _ b: borrowing FontBytes) -> Int {
        let hvar = face.font.offset(of: .hvar, atLeast: 20)
        guard hvar != 0 else {
            var outliner = GlyphOutliner(outlines)
            return Int(value(of: g, &outliner))
        }
        let map = b.u32(hvar &+ 8), store = hvar &+ b.u32(hvar &+ 4)
        let delta = variations.getOrInitialize { regions(store) }.delta(b, map: map == 0 ? 0 : hvar &+ map, index: g)
        return Int(UInt16(clamping: Int32(face.advance(of: g, b)) &+ units(delta)))
    }
    private func regions(_ store: Int) -> ItemVariations {
        let font = face.font, b = font.bytes
        return ItemVariations(b, store, coordinates: outlines.coordinates)
    }
    private func value(of g: Int, _ outliner: inout GlyphOutliner) -> UInt16 {
        outliner.loadMetrics(of: UInt32(g)) ? UInt16(clamping: units(outliner.metrics[1].x - outliner.metrics[0].x)) : UInt16(clamping: face.unitsPerEm / 2)
    }

    private func make() -> [UInt16] {
        let font = face.font, b = font.bytes, count = face.glyphCount, hvar = font.offset(of: .hvar, atLeast: 20)
        var all: [UInt16] = []
        all.reserveCapacity(count)
        if hvar != 0 {
            let map = b.u32(hvar &+ 8), variations = ItemVariations(b, hvar &+ b.u32(hvar &+ 4), coordinates: outlines.coordinates)
            variations.forEachDelta(b, map: map == 0 ? 0 : hvar &+ map, count: count) { all.append(UInt16(clamping: Int32(face.advance(of: $0, b)) &+ units($1))) }
        } else {
            var outliner = GlyphOutliner(outlines)
            for g in 0..<count { all.append(value(of: g, &outliner)) }
        }
        return all
    }
}

public struct ShapingFont: Sendable {
    public let face: ShapingFace
    /// What one em measures in the output, e.g. 16 × 64 for 16 px in 26.6 fixed point. Defaults to font units.
    public let xScale: Int32
    public let yScale: Int32
    /// Pixels per em for fonts with device tables; 0 turns them off.
    public let xPPEM: Int
    public let yPPEM: Int
    /// Point size for optical tracking (`trak`); 0 when unknown.
    public let pointSize: Float
    /// Normalized design-space position, empty for the default instance.
    public let coordinates: [F2Dot14]

    public let style: SyntheticStyle
    /// What bold adds to advances and heights, in output units.
    let growthX: Int32
    let growthY: Int32
    let boldX: Int32
    let boldY: Int32

    let xMult: Int64
    let yMult: Int64
    let isUnscaled: Bool
    let usesDevices: Bool
    /// Extent of a line above and below the baseline, in output units. `descender` is negative.
    public let ascender: Int32
    public let descender: Int32
    let outlines: GlyphOutlines
    /// Scalar of every region in GDEF's variation store at `coordinates`.
    let regionScalars: [Float]
    /// Advances at `coordinates`, or `nil` when they are the face's own.
    private let variedAdvances: VariedAdvances?

    public init(
        _ face: ShapingFace, xScale: Int32? = nil, yScale: Int32? = nil, xPPEM: Int = 0, yPPEM: Int = 0,
        pointSize: Float = 0, coordinates: [F2Dot14] = [], style: SyntheticStyle = SyntheticStyle()
    ) {
        self.face = face
        let em = Int64(face.unitsPerEm)
        self.xScale = xScale ?? Int32(em)
        self.yScale = yScale ?? Int32(em)
        self.xPPEM = xPPEM
        self.yPPEM = yPPEM
        self.pointSize = pointSize
        xMult = (Int64(self.xScale) &<< 16) / em
        yMult = (Int64(self.yScale) &<< 16) / em
        isUnscaled = Int64(self.xScale) == em && Int64(self.yScale) == em
        var isDefault = true
        for c in coordinates where c.rawValue != 0 { isDefault = false }
        self.coordinates = isDefault ? [] : coordinates
        outlines = isDefault ? face.outlines : GlyphOutlines(face.font, coordinates: coordinates)
        usesDevices = xPPEM != 0 || yPPEM != 0 || !isDefault

        var scalars: [Float] = []
        var up = Float(face.ascender), down = Float(face.descender)
        if !isDefault {
            let font = face.font, b = font.bytes, mvar = face.font.offset(of: .mvar, atLeast: 12)
            if mvar != 0 {
                up = abs(up + Self.metricDelta(b, mvar, 0x6861_7363, at: coordinates)) // hasc
                down = -abs(down + Self.metricDelta(b, mvar, 0x6864_7363, at: coordinates)) // hdsc
            }
            if face.layoutVariations != 0 { scalars = ItemVariations(b, face.layoutVariations, coordinates: coordinates).scalars }
        }
        variedAdvances = isDefault ? nil : VariedAdvances(face, outlines)
        let scale = Float(self.yScale) / Float(em)
        self.style = style
        boldX = units(Float(self.xScale) * style.boldX)
        boldY = units(Float(self.yScale) * style.boldY)
        growthX = style.keepsAdvances ? 0 : boldX
        growthY = style.keepsAdvances ? 0 : boldY
        ascender = units(isUnscaled ? up : up * scale) &+ (style.keepsAdvances ? boldY / 2 : boldY)
        descender = units(isUnscaled ? down : down * scale) &- (style.keepsAdvances ? boldY &- boldY / 2 : 0)
        regionScalars = scalars
    }

    // MARK: Scaling

    @inline(__always) func scaleX(_ v: Int) -> Int32 {
        isUnscaled ? Int32(truncatingIfNeeded: v) : Int32(truncatingIfNeeded: (Int64(v) &* xMult &+ 0x8000) &>> 16)
    }
    @inline(__always) func scaleY(_ v: Int) -> Int32 {
        isUnscaled ? Int32(truncatingIfNeeded: v) : Int32(truncatingIfNeeded: (Int64(v) &* yMult &+ 0x8000) &>> 16)
    }
    @inline(__always) func scaleX(_ v: Float) -> Float { isUnscaled ? v : v * Float(xScale) / Float(face.unitsPerEm) }
    @inline(__always) func scaleY(_ v: Float) -> Float { isUnscaled ? v : v * Float(yScale) / Float(face.unitsPerEm) }

    // MARK: Metrics

    public func horizontalAdvance(of glyph: UInt32) -> Int32 {
        let data = face.font.data
        return horizontalAdvance(of: glyph, FontBytes(data.span.bytes))
    }
    /// Hands over the advance of each glyph in turn, `tracking` included, which is quicker than asking for each.
    package func horizontalAdvances(of glyphs: Span<UInt16>, _ take: (Int, Int32) -> Void) {
        let data = face.font.data, b = FontBytes(data.span.bytes)
        let extra = tracking
        if growthX == 0, variedAdvances == nil, let table = face.advanceTable {
            let n = face.glyphCount
            for i in 0..<glyphs.count {
                let g = Int(glyphs[i])
                take(i, (g < n ? scaleX(b.u16(table.at &+ min(g, table.last) &* 4)) : 0) &+ extra)
            }
            return
        }
        for i in 0..<glyphs.count { take(i, horizontalAdvance(of: UInt32(glyphs[i]), b) &+ extra) }
    }
    func setAdvances(_ glyphs: Span<GlyphInfo>, _ positions: inout UniqueArray<GlyphPosition>, _ b: borrowing FontBytes) {
        var positions = positions.mutableSpan
        if let varied = variedAdvances?.values(for: glyphs.count) {
            for i in 0..<glyphs.count {
                let g = Int(glyphs[i].codepoint), v = g < varied.count ? scaleX(Int(varied[g])) : 0
                positions[i].xAdvance = growthX != 0 && v != 0 ? v &+ growthX : v
            }
            return
        }
        guard growthX == 0, variedAdvances == nil, let table = face.advanceTable else {
            for i in 0..<glyphs.count { positions[i].xAdvance = horizontalAdvance(of: glyphs[i].codepoint, b, asks: 0) }
            return
        }
        for i in 0..<glyphs.count {
            let g = Int(glyphs[i].codepoint)
            positions[i].xAdvance = g < face.glyphCount ? scaleX(b.u16(table.at &+ min(g, table.last) &* 4)) : 0
        }
    }
    @inline(__always)
    func horizontalAdvance(of glyph: UInt32, _ b: borrowing FontBytes, asks n: Int = 1) -> Int32 {
        let v = naturalAdvance(of: glyph, b, asks: n)
        return growthX != 0 && v != 0 ? v &+ growthX : v
    }
    @inline(__always)
    private func naturalAdvance(of glyph: UInt32, _ b: borrowing FontBytes, asks n: Int) -> Int32 {
        let g = Int(glyph)
        if let varied = variedAdvances {
            if g >= face.glyphCount { return 0 }
            return scaleX(varied.values(for: n).map { Int($0[g]) } ?? varied.value(of: g, b))
        }
        return scaleX(face.hasHorizontalMetrics ? face.advance(of: g, b) : face.unitsPerEm / 2)
    }

    /// Negative: text runs down.
    public func verticalAdvance(of glyph: UInt32) -> Int32 {
        guard face.vmtx != 0 else { return saturated(Int(descender) &- Int(ascender) &+ Int(growthY)) }
        let font = face.font, b = font.bytes
        guard Int(glyph) < face.glyphCount else { return 0 }
        var v = Float(b.u16(face.vmtx &+ min(Int(glyph), face.longVerticalMetrics &- 1) &* 4))
        if !coordinates.isEmpty {
            let vvar = face.font.offset(of: .vvar, atLeast: 24), map = b.u32(vvar &+ 8)
            if vvar != 0 {
                let d = ItemVariations(b, vvar &+ b.u32(vvar &+ 4), coordinates: coordinates).delta(b, map: map == 0 ? 0 : vvar &+ map, index: Int(glyph))
                v += Float(units(d))
            } else if face.font.hasTable(.gvar) {
                var outliner = GlyphOutliner(outlines)
                v = outliner.loadMetrics(of: glyph) ? max(0, Float(units(outliner.metrics[2].y - outliner.metrics[3].y))) : Float(face.unitsPerEm)
            }
        }
        let advance = scaleY(-Int(v))
        return growthY != 0 && advance != 0 ? advance &- growthY : advance
    }

    /// Where the vertical pen position sits relative to the horizontal origin.
    public func verticalOrigin(of glyph: UInt32) -> (x: Int32, y: Int32) {
        let o = naturalOrigin(of: glyph)
        return (o.x &+ growthX, o.y &+ growthY)
    }
    private func naturalOrigin(of glyph: UInt32) -> (x: Int32, y: Int32) {
        let x = horizontalAdvance(of: glyph) / 2
        let font = face.font, b = font.bytes
        let g = Int(glyph)
        if face.vorg != 0 {
            let n = b.u16(face.vorg &+ 6), r = face.vorg &+ 8 &+ partitionPoint(n) { b.u16(face.vorg &+ 8 &+ $0 &* 4) < g } &* 4
            let y = b.i16(r < face.vorg &+ 8 &+ n &* 4 && b.u16(r) == g ? r &+ 2 : face.vorg &+ 4)
            let vvar = coordinates.isEmpty ? 0 : face.font.offset(of: .vvar, atLeast: 24), map = b.u32(vvar &+ 20)
            if vvar == 0 || map == 0 { return (x, scaleY(y)) }
            return (x, units(scaleY(Float(y) + ItemVariations(b, vvar &+ b.u32(vvar &+ 4), coordinates: coordinates).delta(b, map: vvar &+ map, index: g))))
        }
        if face.vmtx != 0, face.font.hasTable(.glyf) {
            guard g < face.glyphCount else { return (x, 0) }
            var outliner = GlyphOutliner(outlines)
            let top = outliner.loadMetrics(of: glyph) ? outliner.metrics[2].y : Float(face.unitsPerEm)
            return (x, units(scaleY(top)))
        }
        guard let e = extents(of: glyph) else { return (x, ascender) }
        let line = Int(saturated(Int(ascender) &- Int(descender)))
        return (x, saturated(Int(e.yBearing) &+ (line &+ Int(e.height)) &>> 1))
    }

    /// Ink bounds, or `nil` if the glyph doesn't exist. Colour glyphs report the box of their picture.
    public func extents(of glyph: UInt32) -> GlyphExtents? {
        guard var e = naturalExtents(of: glyph) else { return nil }
        if style.slant != 0, yScale != 0 {
            let slant = style.slant * Float(xScale) / Float(yScale)
            let a = Float(e.yBearing) * slant, b = Float(e.yBearing &+ e.height) * slant
            let left = units(min(a, b).rounded(.down))
            e.xBearing &+= left
            e.width &+= units(max(a, b).rounded(.up)) &- left
        }
        if boldX != 0 || boldY != 0 {
            e.yBearing &+= boldY; e.height &-= boldY
            if style.keepsAdvances { e.xBearing &-= boldX / 2 }
            e.width &+= boldX
        }
        return e
    }
    private func naturalExtents(of glyph: UInt32) -> GlyphExtents? {
        guard Int(glyph) < face.glyphCount else { return nil }
        if let picture = face.strikes?.bitmap(for: glyph, ppem: max(xPPEM, yPPEM), in: face.font) {
            let em = Float(face.unitsPerEm), x = em / Float(picture.xPPEM), y = em / Float(picture.yPPEM)
            var box = OutlineBounds()
            let left = Float(units(Float(picture.left) * x)), top = Float(units(Float(picture.top) * y))
            box.add(Point2D(x: left, y: top))
            box.add(Point2D(x: left + Float(units(Float(picture.width) * x)), y: top + Float(units(Float(-picture.height) * y))))
            return output(box)
        }
        if face.hasColorLayers {
            if let box = face.font.colorBounds(of: glyph, coordinates: coordinates) { return output(box) }
        }
        if coordinates.isEmpty, let box = outlines.declaredBounds(of: glyph) { return output(box) }
        var outliner = GlyphOutliner(outlines)
        return outliner.bounds(of: glyph).map(output)
    }

    /// Scales a box and rounds it outward.
    private func output(_ box: OutlineBounds) -> GlyphExtents {
        if box.isEmpty { return GlyphExtents(xBearing: 0, yBearing: 0, width: 0, height: 0) }
        let x0 = scaleX(box.xMin), x1 = scaleX(box.xMax), y0 = scaleY(box.yMin), y1 = scaleY(box.yMax)
        let left = xScale >= 0 ? x0.rounded(.down) : x0.rounded(.up), right = xScale >= 0 ? x1.rounded(.up) : x1.rounded(.down)
        let bottom = yScale >= 0 ? y0.rounded(.down) : y0.rounded(.up), top = yScale >= 0 ? y1.rounded(.up) : y1.rounded(.down)
        return GlyphExtents(xBearing: units(left), yBearing: units(top), width: units(right - left), height: units(bottom - top))
    }

    /// Position of an outline point, for fonts that attach glyphs by point number.
    func contourPoint(of glyph: UInt32, _ index: Int) -> (x: Int32, y: Int32)? {
        var outliner = GlyphOutliner(outlines)
        guard Int(glyph) < face.glyphCount, outliner.load(glyph), index < outliner.points.count else { return nil }
        let p = outliner.points[index]
        let y = units(scaleY(p.y))
        let slant = yScale == 0 ? 0 : style.slant * Float(xScale) / Float(yScale)
        return (units(scaleX(p.x) + Float(y) * slant) &+ growthX, y)
    }

    /// What `MVAR` adds to a font-wide metric.
    static func metricDelta(_ b: borrowing FontBytes, _ mvar: Int, _ tag: Int, at coords: [F2Dot14]) -> Float {
        let size = b.u16(mvar &+ 6), n = b.u16(mvar &+ 8), store = b.u16(mvar &+ 10)
        guard store != 0, size >= 8 else { return 0 }
        for i in 0..<n {
            let r = mvar &+ 12 &+ i &* size
            if b.u32(r) != tag { continue }
            return ItemVariations(b, mvar &+ store, coordinates: coords).delta(b, outer: b.u16(r &+ 4), inner: b.u16(r &+ 6))
        }
        return 0
    }
}
