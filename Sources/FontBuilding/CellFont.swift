// FontBuilding/CellFont.swift
// A font whose lines, blocks and dots fill the cells of another one.

import FontCore

/// The cell of a font in which all letters are equally wide.
public struct LetterCell: Hashable, Sendable {
    /// How wide a letter is, and how far a line reaches above and below its baseline, with what lies between lines. All in units of the font.
    public var width: Float, ascent: Float, descent: Float
    /// How thick a light line is. Heavy ones are twice as thick.
    public var stroke: Float
    public var unitsPerEm: Int
    public init(width: Float, ascent: Float, descent: Float, stroke: Float, unitsPerEm: Int = 1000) {
        self.width = width; self.ascent = ascent; self.descent = descent; self.stroke = stroke; self.unitsPerEm = unitsPerEm
    }
}

extension FontDesign {
    /// Box drawing characters, block elements and Braille patterns: U+2500 to 259F, and U+2800 to 28FF.
    ///
    /// Tables and trees that are drawn with characters only look right if their lines meet. Those of most fonts don't as soon as there is some space between
    /// the lines of a text, or when they come from another font than the letters.
    ///
    ///     let cell = LetterCell(width: 600, ascent: 1050, descent: 350, stroke: 80)
    ///     let font = try TextFont(data: FontDesign.cells(cell).build())
    ///     cascade.cells = font
    public static func cells(_ cell: LetterCell) -> FontDesign {
        var d = FontDesign("Cells", unitsPerEm: cell.unitsPerEm)
        d.isMonospaced = true; d.keepsGlyphNames = false
        d.metrics.ascender = DesignNumber(cell.ascent); d.metrics.descender = DesignNumber(-cell.descent)
        d.metrics.xHeight = DesignNumber(cell.ascent * 0.5); d.metrics.capHeight = DesignNumber(cell.ascent * 0.7)
        let pen = CellPen(cell)
        for c in UInt32(0x2500)...0x259F {
            guard let scalar = Unicode.Scalar(c) else { continue }
            d.glyphs.append(GlyphDesign("u\(c)", characters: [scalar], advance: cell.width) { path in if c < 0x2580 { pen.drawLines(Int(c &- 0x2500), into: &path) } else { pen.drawBlock(c, into: &path) } })
        }
        // Braille is made of one dot in up to eight places.
        let dot = min(cell.width / 4, pen.height / 8) * 0.62
        d.glyphs.append(GlyphDesign("dot", advance: cell.width) { $0.addEllipse(center: Point2D(x: 0, y: 0), rx: dot, ry: dot) })
        for c in UInt32(0x2800)...0x28FF {
            guard let scalar = Unicode.Scalar(c) else { continue }
            var parts: [GlyphPart] = []
            for bit in 0..<8 where c >> UInt32(bit) & 1 != 0 {
                let place = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (0, 3), (1, 3)][bit]
                parts.append(GlyphPart("dot", dx: cell.width * (0.25 + 0.5 * Float(place.0)), dy: cell.ascent - pen.height * (0.125 + 0.25 * Float(place.1))))
            }
            d.glyphs.append(GlyphDesign("u\(c)", characters: [scalar], GlyphShape(advance: cell.width, parts: parts)))
        }
        return d
    }
}

/// Draws in a cell.
private struct CellPen {
    let width: Float, top: Float, bottom: Float, stroke: Float
    /// Lines and blocks reach a little into the next cell, so that nothing shines through between them.
    let over: Float
    var height: Float { top - bottom }
    var middle: Point2D { Point2D(x: width / 2, y: (top + bottom) / 2) }

    init(_ c: LetterCell) { width = c.width; top = c.ascent; bottom = -c.descent; stroke = c.stroke; over = c.width * 0.04 }

    func drawLines(_ i: Int, into path: inout Path) {
        switch i {
        case 0x04...0x0B: drawDashes((i &- 4) / 4 &+ 3, thick: i & 1 != 0, isUpright: i & 2 != 0, into: &path)
        case 0x4C...0x4F: drawDashes(2, thick: i & 1 != 0, isUpright: i & 2 != 0, into: &path)
        case 0x6D: drawArc(1, -1, into: &path)
        case 0x6E: drawArc(-1, -1, into: &path)
        case 0x6F: drawArc(-1, 1, into: &path)
        case 0x70: drawArc(1, 1, into: &path)
        case 0x71: drawDiagonal(rises: true, into: &path)
        case 0x72: drawDiagonal(rises: false, into: &path)
        case 0x73: drawDiagonal(rises: true, into: &path); drawDiagonal(rises: false, into: &path)
        default: drawArms(Self.arms(of: i), into: &path)
        }
    }

    /// How thick the lines to the left, to the right, up and down are: 1 is light, 2 heavy, 3 double.
    private static func arms(of i: Int) -> SIMD4<UInt8> {
        /// The arms that are heavy, of those there are: one bit for each, in the order of the characters.
        func mixed(_ all: SIMD4<UInt8>, _ heavy: [UInt8], _ k: Int) -> SIMD4<UInt8> {
            var out = all
            for a in 0..<4 where heavy[k] >> UInt8(a) & 1 != 0 { out[a] = 2 }
            return out
        }
        let l: UInt8 = 1, r: UInt8 = 2, u: UInt8 = 4, d: UInt8 = 8
        switch i {
        case 0x00...0x03: return [SIMD4(1, 1, 0, 0), SIMD4(2, 2, 0, 0), SIMD4(0, 0, 1, 1), SIMD4(0, 0, 2, 2)][i]
        case 0x0C...0x0F: return mixed(SIMD4(0, 1, 0, 1), [0, r, d, r | d], i &- 0x0C)
        case 0x10...0x13: return mixed(SIMD4(1, 0, 0, 1), [0, l, d, l | d], i &- 0x10)
        case 0x14...0x17: return mixed(SIMD4(0, 1, 1, 0), [0, r, u, r | u], i &- 0x14)
        case 0x18...0x1B: return mixed(SIMD4(1, 0, 1, 0), [0, l, u, l | u], i &- 0x18)
        case 0x1C...0x23: return mixed(SIMD4(0, 1, 1, 1), [0, r, u, d, u | d, r | u, r | d, r | u | d], i &- 0x1C)
        case 0x24...0x2B: return mixed(SIMD4(1, 0, 1, 1), [0, l, u, d, u | d, l | u, l | d, l | u | d], i &- 0x24)
        case 0x2C...0x33: return mixed(SIMD4(1, 1, 0, 1), [0, l, r, l | r, d, l | d, r | d, l | r | d], i &- 0x2C)
        case 0x34...0x3B: return mixed(SIMD4(1, 1, 1, 0), [0, l, r, l | r, u, l | u, r | u, l | r | u], i &- 0x34)
        case 0x3C...0x4B:
            return mixed(SIMD4(1, 1, 1, 1), [0, l, r, l | r, u, d, u | d, l | u, r | u, l | d, r | d, l | r | u, l | r | d, l | u | d, r | u | d, 15], i &- 0x3C)
        case 0x50: return SIMD4(3, 3, 0, 0)
        case 0x51: return SIMD4(0, 0, 3, 3)
        case 0x52...0x6C:
            // In threes: the level lines double, then the upright ones, then both.
            let shape: SIMD4<UInt8> = [SIMD4(0, 1, 0, 1), SIMD4(1, 0, 0, 1), SIMD4(0, 1, 1, 0), SIMD4(1, 0, 1, 0), SIMD4(0, 1, 1, 1), SIMD4(1, 0, 1, 1), SIMD4(1, 1, 0, 1), SIMD4(1, 1, 1, 0), SIMD4(1, 1, 1, 1)][(i &- 0x52) / 3]
            let level: UInt8 = (i &- 0x52) % 3 == 1 ? 1 : 3, upright: UInt8 = (i &- 0x52) % 3 == 0 ? 1 : 3
            return shape &* SIMD4(level, level, upright, upright)
        case 0x74...0x7F:
            return [SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0, 1), SIMD4(2, 0, 0, 0), SIMD4(0, 0, 2, 0), SIMD4(0, 2, 0, 0), SIMD4(0, 0, 0, 2),
                    SIMD4(1, 2, 0, 0), SIMD4(0, 0, 1, 2), SIMD4(2, 1, 0, 0), SIMD4(0, 0, 2, 1)][i &- 0x74]
        default: return .zero
        }
    }

    private func drawArms(_ arms: SIMD4<UInt8>, into path: inout Path) {
        func thickness(_ w: UInt8) -> Float { w == 0 ? 0 : w == 2 ? 2 * stroke : stroke }
        for a in 0..<4 where arms[a] != 0 {
            let isLevel = a < 2, sign: Float = a == 0 || a == 3 ? -1 : 1
            // The arms on both sides of this one, and the one it goes on in.
            let above = arms[isLevel ? 2 : 1], below = arms[isLevel ? 3 : 0], opposite = arms[a ^ 1]
            let half = thickness(arms[a]) / 2, reach = (isLevel ? width : height) / 2 + over
            for offset in arms[a] == 3 ? [stroke, -stroke] : [0] {
                var from: Float
                if offset == 0 {
                    if above == 3 || below == 3 { from = opposite != 0 ? 0 : above != 0 && below != 0 ? stroke / 2 : -1.5 * stroke }
                    else { from = -max(thickness(above), thickness(below)) / 2 }
                } else {
                    // It ends at the nearest line there is, and otherwise goes around the corner.
                    let near = offset > 0 ? above : below, far = offset > 0 ? below : above
                    if near != 0 { from = near == 3 ? stroke / 2 : -thickness(near) / 2 }
                    else if opposite != 0 || far == 0 { from = 0 }
                    else { from = far == 3 ? -1.5 * stroke : -thickness(far) / 2 }
                }
                let start = min(from * sign, reach * sign), end = max(from * sign, reach * sign), m = middle
                path.addRect(isLevel ? Rect2D(minX: m.x + start, minY: m.y + offset - half, maxX: m.x + end, maxY: m.y + offset + half)
                                     : Rect2D(minX: m.x + offset - half, minY: m.y + start, maxX: m.x + offset + half, maxY: m.y + end))
            }
        }
    }

    private func drawDashes(_ n: Int, thick: Bool, isUpright: Bool, into path: inout Path) {
        let half = thick ? stroke : stroke / 2, m = middle, step = (isUpright ? height : width) / Float(n)
        for k in 0..<n {
            let a = (Float(k) + 0.2) * step, b = (Float(k) + 0.8) * step
            path.addRect(isUpright ? Rect2D(minX: m.x - half, minY: bottom + a, maxX: m.x + half, maxY: bottom + b) : Rect2D(minX: a, minY: m.y - half, maxX: b, maxY: m.y + half))
        }
    }

    /// A round corner between the middles of two sides.
    private func drawArc(_ sx: Float, _ sy: Float, into path: inout Path) {
        let m = middle, r = min(width, height) / 2, c = Point2D(x: m.x + sx * r, y: m.y + sy * r), k: Float = 0.5523
        func quarter(_ r: Float, isBack: Bool) {
            let a = Point2D(x: c.x, y: c.y - sy * r), b = Point2D(x: c.x - sx * r, y: c.y)
            let ca = Point2D(x: c.x - sx * r * k, y: a.y), cb = Point2D(x: b.x, y: c.y - sy * r * k)
            if isBack { path.lineTo(b); path.cubicTo(c1: cb, c2: ca, to: a) } else { path.moveTo(a); path.cubicTo(c1: ca, c2: cb, to: b) }
        }
        quarter(r + stroke / 2, isBack: false)
        quarter(r - stroke / 2, isBack: true)
        path.close()
        let far = sx > 0 ? width + over : -over, end = sy > 0 ? top + over : bottom - over
        if abs(far - c.x) > 0.5 { path.addRect(Rect2D(minX: min(c.x, far), minY: m.y - stroke / 2, maxX: max(c.x, far), maxY: m.y + stroke / 2)) }
        if abs(end - c.y) > 0.5 { path.addRect(Rect2D(minX: m.x - stroke / 2, minY: min(c.y, end), maxX: m.x + stroke / 2, maxY: max(c.y, end))) }
    }

    private func drawDiagonal(rises: Bool, into path: inout Path) {
        // As wide on a level as it takes to be as thick as the others.
        let half = stroke / 2 * (width * width + height * height).squareRoot() / height
        let low = rises ? 0 : width, high = rises ? width : 0
        path.moveTo(Point2D(x: low - half, y: bottom)); path.lineTo(Point2D(x: low + half, y: bottom))
        path.lineTo(Point2D(x: high + half, y: top)); path.lineTo(Point2D(x: high - half, y: top))
        path.close()
    }

    /// - Parameter c: U+2580 to 259F.
    func drawBlock(_ c: UInt32, into path: inout Path) {
        /// Parts of the cell, counted from its left and lower side. At the sides of the cell they go on a little.
        func fill(_ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float) {
            path.addRect(Rect2D(minX: x0 <= 0 ? -over : x0 * width, minY: y0 <= 0 ? bottom - over : bottom + y0 * height,
                                maxX: x1 >= 1 ? width + over : x1 * width, maxY: y1 >= 1 ? top + over : bottom + y1 * height))
        }
        switch c {
        case 0x2580: fill(0, 0.5, 1, 1)
        case 0x2581...0x2588: fill(0, 0, 1, Float(c &- 0x2580) / 8)
        case 0x2589...0x258F: fill(0, 0, Float(0x2590 &- c) / 8, 1)
        case 0x2590: fill(0.5, 0, 1, 1)
        case 0x2591...0x2593:
            // Dots, of which a quarter, a half or three quarters are there.
            let rows = max(2, Int((height / width * 4).rounded()) &* 2), w = width / 8, h = height / Float(rows)
            for y in 0..<rows {
                for x in 0..<8 {
                    let isOne = x & 1 == 0 && y & 1 == 0, isOther = x & 1 == 1 && y & 1 == 1
                    guard c == 0x2591 ? (x &+ (y & 2)) & 3 == 0 && y & 1 == 0 : c == 0x2592 ? isOne || isOther : !isOne else { continue }
                    path.addRect(Rect2D(minX: Float(x) * w, minY: bottom + Float(y) * h, maxX: Float(x &+ 1) * w, maxY: bottom + Float(y &+ 1) * h))
                }
            }
        case 0x2594: fill(0, 0.875, 1, 1)
        case 0x2595: fill(0.875, 0, 1, 1)
        default:
            // Quarters: upper left, upper right, lower left, lower right.
            let quarters: [UInt8] = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14], q = quarters[Int(c &- 0x2596)]
            if q & 1 != 0 { fill(0, 0.5, 0.5, 1) }
            if q & 2 != 0 { fill(0.5, 0.5, 1, 1) }
            if q & 4 != 0 { fill(0, 0, 0.5, 0.5) }
            if q & 8 != 0 { fill(0.5, 0, 1, 0.5) }
        }
    }
}
