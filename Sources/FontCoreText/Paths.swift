// FontCoreText/Paths.swift
// Between the types of `CG` and those of the rasterizer.

import CG
import FontCore
import FontDrawing
import FontGraphics
import Synchronization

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

/// Stands for whatever colour the context has.
let contextColor: RGBA = [-1, -1, -1, 1]

/// Shared by everything that is drawn, since it keeps the pixels of glyphs.
let painter = Mutex(TextPainter())

/// Draws into the pixels of a context, in its colours.
struct ContextSink: PaintSink, Sendable {
    private var canvas: Canvas
    private let colors: CanvasColors
    /// The context's opacity and mode are for whole groups, not for what is in them.
    private var outside: (depth: Int, opacity: Float, mode: ColorCompositeMode) = (0, 1, .srcOver)

    static func draw(into context: CGContext, _ body: (inout ContextSink) -> Void) {
        context.withCanvas { canvas, colors in
            var sink = ContextSink(canvas: Canvas(PixelRect(x: 0, y: 0, width: 0, height: 0)), colors: colors)
            swap(&sink.canvas, &canvas)
            body(&sink)
            swap(&sink.canvas, &canvas)
        }
    }

    private func color(_ c: RGBA) -> RGBA {
        if c.x >= 0 { return colors(sRGB: c) }
        var fill = colors.fill
        fill.w *= c.w
        return fill
    }
    private func paint(_ p: Paint) -> Paint {
        switch p {
        case .color(let c): return .color(color(c))
        case .gradient(var g):
            g.stops = g.stops.map { GradientStop(offset: $0.offset, color: color($0.color)) }
            return .gradient(g)
        }
    }
    mutating func push(_ t: AffineTransform2D) { canvas.push(t) }
    mutating func popTransform() { canvas.popTransform() }
    mutating func pushClip(_ path: Path, _ rule: FillRule) { canvas.pushClip(path, rule) }
    mutating func pushBounds(_ box: Rect2D) { canvas.pushBounds(box) }
    mutating func popClip() { canvas.popClip() }
    mutating func paint(_ p: Paint) { canvas.paint(paint(p)) }
    mutating func fill(_ path: Path, _ rule: FillRule, _ p: Paint) { canvas.fill(path, rule, paint(p)) }
    mutating func pushGroup() {
        if outside.depth == 0 { outside = (0, canvas.opacity, canvas.mode); canvas.opacity = 1; canvas.mode = .srcOver }
        outside.depth += 1
        canvas.pushGroup()
    }
    mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {
        outside.depth -= 1
        if outside.depth > 0 { canvas.popGroup(mode, opacity: opacity); return }
        canvas.popGroup(mode == .srcOver ? outside.mode : mode, opacity: opacity * outside.opacity)
        canvas.opacity = outside.opacity; canvas.mode = outside.mode
    }
    mutating func popMask(usesBrightness: Bool) {
        outside.depth -= 1
        canvas.popMask(usesBrightness: usesBrightness)
        if outside.depth == 0 { canvas.opacity = outside.opacity; canvas.mode = outside.mode }
    }
    mutating func draw(_ image: Bitmap, _ t: AffineTransform2D) { canvas.draw(image, t) }
    var pixelTransform: AffineTransform2D? { canvas.pixelTransform }
    mutating func fill(_ coverage: Span<UInt8>, from start: Int, _ rect: PixelRect, _ c: RGBA) { canvas.fill(coverage, from: start, rect, color(c)) }
}
