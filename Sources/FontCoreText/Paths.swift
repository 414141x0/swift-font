// FontCoreText/Paths.swift
// Between the types of `CG` and those of the rasterizer.

import CG
import FontCore
import FontDrawing
import FontGraphics
import Sync

extension Path {
    /// The same shape, seen through a transform.
    init(_ p: CGPath, _ t: AffineTransform2D = .identity) {
        self.init()
        func at(_ p: CGPoint) -> Point2D { t.apply(Point2D(x: Float(p.x), y: Float(p.y))) }
        p.applyWithBlock { e in
            let v = e.points
            switch e.type {
            case .moveToPoint: moveTo(at(v[0]))
            case .addLineToPoint: lineTo(at(v[0]))
            case .addQuadCurveToPoint: quadTo(control: at(v[0]), to: at(v[1]))
            case .addCurveToPoint: cubicTo(c1: at(v[0]), c2: at(v[1]), to: at(v[2]))
            case .closeSubpath: close()
            }
        }
    }
}

struct PathMaker: OutlineSink {
    let path = CGMutablePath()
    mutating func moveTo(_ p: Point2D) { path.move(to: CGPoint(p)) }
    mutating func lineTo(_ p: Point2D) { path.addLine(to: CGPoint(p)) }
    mutating func quadTo(control c: Point2D, to e: Point2D) { path.addQuadCurve(to: CGPoint(e), control: CGPoint(c)) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to e: Point2D) { path.addCurve(to: CGPoint(e), control1: CGPoint(c1), control2: CGPoint(c2)) }
    mutating func close() { path.closeSubpath() }
    static func make(_ p: Path, _ t: AffineTransform2D = .identity) -> CGPath {
        var m = PathMaker()
        p.draw(into: &m, t)
        return m.path
    }
}

/// Shared by everything that is drawn, since they keep the pixels of glyphs. A thread alone always gets the same one, others at the same time have their own.
let painters = PerCore<TextPainter> { TextPainter() }
