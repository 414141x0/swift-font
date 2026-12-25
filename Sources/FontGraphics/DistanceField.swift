// FontGraphics/DistanceField.swift
// Pictures that say how far each point is from a shape's edge, so that a GPU can draw it at any size.

import FontCore
import FontParser

public enum DistanceField {
    /// Distances to the edge of a shape in pixels with y pointing down. 128 is on the edge, and the value changes by 127
    /// over `range` pixels, going up inside.
    public static func make(_ path: Path, _ transform: AffineTransform2D, range: Float) -> Mask {
        let box = path.bounds(transform)
        guard !box.isEmpty, range > 0 else { return .empty }
        let rect = PixelRect(around: Rect2D(minX: box.minX - range, minY: box.minY - range, maxX: box.maxX + range, maxY: box.maxY + range))
        guard !rect.isEmpty, rect.width &* rect.height < 1 << 24 else { return .empty }
        var flat = Flattener(tolerance: 0.02)
        path.draw(into: &flat, transform)
        flat.finish()
        let w = rect.width, h = rect.height, left = Float(rect.x) + 0.5, top = Float(rect.y) + 0.5
        // Square of the distance to the nearest edge, as far as it matters.
        let stride = (w &+ 7) & ~7
        var nearest = [Float](repeating: range * range, count: stride &* h)
        // How many times the outline goes around each point; rows are summed up from the left.
        var turns = [Int32](repeating: 0, count: (w &+ 1) &* h)
        for c in flat.contours where c.points.count > 1 {
            var a = c.points[c.points.count &- 1]
            for b in c.points {
                defer { a = b }
                let d = b - a, length = d.x * d.x + d.y * d.y
                if length == 0 { continue }
                let x0 = max(0, Int((min(a.x, b.x) - range - left).rounded(.up))), x1 = min(w &- 1, Int((max(a.x, b.x) + range - left).rounded(.down)))
                let y0 = max(0, Int((min(a.y, b.y) - range - top).rounded(.up))), y1 = min(h &- 1, Int((max(a.y, b.y) + range - top).rounded(.down)))
                if y0 <= y1, x0 <= x1 { spread(&nearest, stride, x0...x1, y0...y1, Point2D(x: left - a.x, y: top - a.y), d, 1 / length) }
                // Rows whose middle the edge crosses.
                let upper = min(a.y, b.y), lower = max(a.y, b.y)
                let first = max(0, Int((upper - top).rounded(.up))), last = min(h, Int((lower - top).rounded(.up)))
                for y in first..<max(first, last) {
                    let x = a.x + (top + Float(y) - a.y) * d.x / d.y
                    turns[y &* (w &+ 1) &+ min(max(Int((x - left).rounded(.up)), 0), w)] &+= b.y > a.y ? 1 : -1
                }
            }
        }
        var pixels: [UInt8] = []
        pixels.reserveCapacity(w &* h)
        for y in 0..<h {
            var n: Int32 = 0
            for x in 0..<w {
                n &+= turns[y &* (w &+ 1) &+ x]
                let d = nearest[y &* stride &+ x].squareRoot() / range * 127
                pixels.append(UInt8(min(max(128 + (n != 0 ? d : -d), 0), 254.5) + 0.5))
            }
        }
        return Mask(rect: rect, pixels: pixels)
    }

    /// Notes the distances of a box of pixels to one line, eight at a time.
    private static func spread(_ nearest: inout [Float], _ stride: Int, _ xs: ClosedRange<Int>, _ ys: ClosedRange<Int>, _ from: Point2D, _ d: Point2D, _ inverse: Float) {
        var span = nearest.mutableSpan
        var raw = span.mutableBytes
        let steps = SIMD8<Float>(0, 1, 2, 3, 4, 5, 6, 7), dx = d.x * inverse, dy = d.y * inverse
        for y in ys {
            let py = from.y + Float(y)
            var x = xs.lowerBound & ~7
            while x <= xs.upperBound {
                let px = steps + (from.x + Float(x)), at = (y &* stride &+ x) &* 4
                var t = px * dx + py * dy
                t.replace(with: 0, where: t .< 0)
                t.replace(with: 1, where: t .> 1)
                let ex = px - t * d.x, ey = py - t * d.y, e = ex * ex + ey * ey
                let old = raw.bytes.load(fromByteOffset: at, as: SIMD8<Float>.self)
                raw.storeBytes(of: old.replacing(with: e, where: e .< old), toByteOffset: at, as: SIMD8<Float>.self)
                x &+= 8
            }
        }
    }
}
