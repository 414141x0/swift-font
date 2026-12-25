// FontGraphics/Picture.swift
// Pictures that aren't glyphs, such as icons.

import FontCore
import FontParser

/// An SVG drawing. Share one instance between all its uses.
///
/// What it draws in `currentColor` takes the colour you ask for. Text, filters and style sheets beyond simple
/// selectors are left out.
public final class Picture: Sendable {
    public let width: Float
    public let height: Float
    /// The whole drawing as one shape, if it has only one colour and that is up to you.
    public let shape: Path?
    /// Whether the colour asked for makes a difference.
    public let usesForeground: Bool
    private let document: SVGDocument
    private let origin: Point2D

    public init?(svg: [UInt8]) {
        let document = SVGDocument(svg)
        guard let root = document.elements.first, root.name == Name("svg") else { return nil }
        let text = document.text.span
        var box: [Float] = []
        if let r = root.value(Name("viewBox")) {
            var s = SVGScanner(text, r)
            while box.count < 4, let v = s.number() { box.append(v) }
        }
        if box.count < 4 || box[2] <= 0 || box[3] <= 0 {
            guard let w = root.value(Name("width")), let h = root.value(Name("height")) else { return nil }
            var a = SVGScanner(text, w), b = SVGScanner(text, h)
            guard let width = a.length(0), let height = b.length(0), width > 0, height > 0 else { return nil }
            box = [0, 0, width, height]
        }
        self.document = document
        origin = Point2D(x: box[0], y: box[1]); width = box[2]; height = box[3]
        var finder = ForegroundFinder()
        Self.draw(document, origin, foreground: ForegroundFinder.marker, scale: 1, into: &finder)
        usesForeground = finder.isUsed
        shape = finder.isSimple && finder.isUsed ? finder.shape : nil
    }

    /// Draws it into a box `width` by `height`, with y pointing down. `scale` is how many pixels a unit will be long.
    public func draw<S: PaintSink>(foreground: RGBA = [0, 0, 0, 1], scale: Float = 1, into sink: inout S) {
        Self.draw(document, origin, foreground: foreground, scale: scale, into: &sink)
    }
    private static func draw<S: PaintSink>(_ document: SVGDocument, _ origin: Point2D, foreground: RGBA, scale: Float, into sink: inout S) {
        var painter = SVGPainter(document, palette: [])
        painter.scale = scale
        sink.push(.translation(dx: -origin.x, dy: -origin.y))
        painter.draw(0, foreground: foreground, into: &sink)
        sink.popTransform()
    }
}

/// Finds out what a drawing does with the text's colour.
public struct ForegroundFinder: PaintSink {
    /// Draw with this as the foreground.
    public static let marker = RGBA(-1, -1, -1, 1)
    public private(set) var isUsed = false
    /// Whether it's nothing but filled shapes in that colour.
    public private(set) var isSimple = true
    public private(set) var shape = Path()
    private var transforms = [AffineTransform2D.identity]

    public init() {}
    private static func overlap(_ a: Rect2D, _ b: Rect2D) -> Bool { a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY }
    private mutating func note(_ p: Paint) {
        switch p {
        case .color(let c): if c.x < 0 { isUsed = true }; if c.x >= 0 || c.w != 1 { isSimple = false }
        case .gradient(let g): isSimple = false; if g.stops.contains(where: { $0.color.x < 0 }) { isUsed = true }
        }
    }
    public mutating func push(_ t: AffineTransform2D) { transforms.append(transforms[transforms.count &- 1].concatenated(t)) }
    public mutating func popTransform() { transforms.removeLast() }
    public mutating func pushClip(_ path: Path, _ rule: FillRule) { isSimple = false }
    public mutating func popClip() {}
    public mutating func paint(_ paint: Paint) { isSimple = false; note(paint) }
    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) {
        note(paint)
        let t = transforms[transforms.count &- 1], box = path.bounds(t)
        // Overlapping shapes that go round opposite ways would cancel out if they were one.
        if rule == .evenOdd || Self.overlap(box, shape.bounds()) { isSimple = false }
        if isSimple { path.draw(into: &shape, t) }
    }
    public mutating func pushGroup() { isSimple = false }
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) {}
    public mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) { isSimple = false }
}
