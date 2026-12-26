// FontDrawing/ContextSink.swift
// Text in the contexts of `CG`.

public import CG
import FontCore
import FontGraphics
import FontLayout

/// Stands for whatever colour the context has.
package let contextColor: RGBA = [-1, -1, -1, 1]

private struct ContextPen: OutlineSink {
    let context: CGContext
    private func at(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
    mutating func moveTo(_ p: Point2D) { context.move(to: at(p)) }
    mutating func lineTo(_ p: Point2D) { context.addLine(to: at(p)) }
    mutating func quadTo(control c: Point2D, to e: Point2D) { context.addQuadCurve(to: at(e), control: at(c)) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to e: Point2D) { context.addCurve(to: at(e), control1: at(c1), control2: at(c2)) }
    mutating func close() { context.closePath() }
}

/// Draws into the pixels of a context, in its colours, and lets its text drawing mode decide what becomes of letters.
package struct ContextSink: PaintSink, Sendable {
    private var canvas: Canvas
    private let colors: CanvasColors
    /// The context's opacity and mode are for whole groups, not for what is in them.
    private var outside: (depth: Int, opacity: Float, mode: ColorCompositeMode) = (0, 1, .srcOver)

    /// Between where drawing began and where it is now. Only lines around letters, and clips made of them, need to know.
    private var transforms: [AffineTransform2D] = []
    /// What is drawn from here on is cut to it, if the context wants that.
    private var clip = Path()

    package static func draw(into context: CGContext, _ body: (inout ContextSink) -> Void) {
        var clip: Path?
        context.withCanvas { canvas, colors in
            var sink = ContextSink(canvas: Canvas(PixelRect(x: 0, y: 0, width: 0, height: 0)), colors: colors)
            swap(&sink.canvas, &canvas)
            body(&sink)
            swap(&sink.canvas, &canvas)
            if colors.textMode.rawValue >= CGTextDrawingMode.fillClip.rawValue { clip = sink.clip }
        }
        guard let clip else { return }
        var pen = ContextPen(context: context)
        context.beginPath()
        clip.draw(into: &pen)
        context.clip()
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
    package mutating func push(_ t: AffineTransform2D) {
        canvas.push(t)
        if !isPlain { transforms.append(transforms.last.map { $0.concatenated(t) } ?? t) }
    }
    package mutating func popTransform() { canvas.popTransform(); if !isPlain { transforms.removeLast() } }
    package mutating func pushClip(_ path: Path, _ rule: FillRule) { canvas.pushClip(path, rule) }
    package mutating func pushBounds(_ box: Rect2D) { canvas.pushBounds(box) }
    package mutating func popClip() { canvas.popClip() }
    package mutating func paint(_ p: Paint) { canvas.paint(paint(p)) }
    package mutating func fill(_ path: Path, _ rule: FillRule, _ p: Paint) {
        if isPlain { return canvas.fill(path, rule, paint(p)) }
        let mode = colors.textMode
        if mode == .fillStroke || mode == .fillClip || mode == .fillStrokeClip { canvas.fill(path, rule, paint(p)) }
        let t = transforms.last ?? .identity, shape = path.applying(t)
        if mode == .stroke || mode == .fillStroke || mode == .strokeClip || mode == .fillStrokeClip, let back = t.inverse {
            // As wide as the context says, however large the letter is.
            canvas.push(back)
            canvas.fill(shape.stroked(colors.strokeStyle), .nonZero, .color(colors.stroke))
            canvas.popTransform()
        }
        if mode.rawValue >= CGTextDrawingMode.fillClip.rawValue { shape.draw(into: &clip) }
    }
    private var isPlain: Bool { colors.textMode == .fill }
    package mutating func pushGroup() {
        if outside.depth == 0 { outside = (0, canvas.opacity, canvas.mode); canvas.opacity = 1; canvas.mode = .srcOver }
        outside.depth += 1
        canvas.pushGroup()
    }
    package mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {
        outside.depth -= 1
        if outside.depth > 0 { canvas.popGroup(mode, opacity: opacity); return }
        canvas.popGroup(mode == .srcOver ? outside.mode : mode, opacity: opacity * outside.opacity)
        canvas.opacity = outside.opacity; canvas.mode = outside.mode
    }
    package mutating func popMask(usesBrightness: Bool) {
        outside.depth -= 1
        canvas.popMask(usesBrightness: usesBrightness)
        if outside.depth == 0 { canvas.opacity = outside.opacity; canvas.mode = outside.mode }
    }
    package mutating func draw(_ image: Bitmap, _ t: AffineTransform2D) { canvas.draw(image, t) }
    package var pixelTransform: AffineTransform2D? { isPlain ? canvas.pixelTransform : nil }
    package mutating func fill(_ coverage: Span<UInt8>, from start: Int, _ rect: PixelRect, _ c: RGBA) { canvas.fill(coverage, from: start, rect, color(c)) }
}

extension CGContext {
    /// Draws text whose layout has its top left corner at `origin`, in a context in which y points down.
    public func draw(_ layout: borrowing TextLayout, at origin: CGPoint = .zero, color: (Int) -> RGBA = { _ in [0, 0, 0, 1] }, with painter: inout TextPainter) {
        let scale = pixelsPerPoint
        // Lent to a closure, which can't take what is borrowed with it.
        ContextSink.draw(into: self) { sink in painter.draw(layout, at: LayoutPoint(x: origin.x, y: origin.y), scale: scale, color: color, into: &sink) }
    }
    /// Draws in other coordinates. A clip that is made there stays, as `restoreGState()` wouldn't let it.
    package func within(_ t: CGAffineTransform, _ body: () -> Void) {
        if t.isIdentity { return body() }
        concatenate(t); body(); concatenate(t.inverted())
    }
    package var pixelsPerPoint: Float { let t = ctm; return Float(max((t.a * t.a + t.b * t.b).squareRoot(), (t.c * t.c + t.d * t.d).squareRoot())) }
}
