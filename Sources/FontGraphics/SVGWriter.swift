// FontGraphics/SVGWriter.swift

import FontCore
import FontParser
import ImageCodecs

/// Writes what is drawn into it as an SVG document.
public struct SVGWriter: PaintSink, Sendable {
    private var body: DocumentBody
    private var definitions = DocumentText(), count = 0, hasBlackener = false
    private let base: AffineTransform2D

    /// `box` is what the document shows. `transform` applies to everything; fonts point y up and SVG down.
    public init(_ box: Rect2D, transform: AffineTransform2D = .identity) { base = transform; body = DocumentBody(box, transform) }

    /// The whole document.
    public func document() -> [UInt8] {
        let b = body.page, isMoved = base != .identity
        var out: DocumentText = #"<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="\#(b.minX, b.minY, b.width, b.height)">"#
        if !definitions.bytes.isEmpty { out += "<defs>\(definitions)</defs>" }
        out += isMoved ? #"<g transform="matrix(\#(base))">\#(body.text)</g></svg>"# : "\(body.text)</svg>"
        return out.bytes
    }

    private mutating func newID() -> Int { count &+= 1; return count }

    public mutating func push(_ t: AffineTransform2D) { body.push(t); body.open(#"<g transform="matrix(\#(t))">"#) }
    public mutating func popTransform() { body.popTransform(); body.close("</g>") }
    public mutating func pushClip(_ path: Path, _ rule: FillRule) {
        let id = newID()
        definitions += #"<clipPath id="c\#(id)"><path d="\#(Self.text(path))"\#(rule == .evenOdd ? #" clip-rule="evenodd""# : "")/></clipPath>"#
        body.open(#"<g clip-path="url(#c\#(id))">"#)
    }
    public mutating func popClip() { body.close("</g>") }

    private struct PathText: OutlineSink {
        var text = DocumentText()
        mutating func moveTo(_ p: Point2D) { text += "M\(p.x, p.y)" }
        mutating func lineTo(_ p: Point2D) { text += "L\(p.x, p.y)" }
        mutating func quadTo(control c: Point2D, to: Point2D) { text += "Q\(c.x, c.y, to.x, to.y)" }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { text += "C\(c1.x, c1.y, c2.x, c2.y, to.x, to.y)" }
        mutating func close() { text += "Z" }
    }
    private static func text(_ path: Path) -> DocumentText { var s = PathText(); path.draw(into: &s); return s.text }

    // MARK: - Painting

    public mutating func paint(_ paint: Paint) { fill(body.visible, .nonZero, paint) }

    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) {
        let color: DocumentText
        switch paint {
        case .color(let c): color = Self.color(c, "fill", "fill-opacity")
        case .gradient(let g):
            if fillSlices(path, rule, g) { return }
            guard let id = define(g) else { return }
            color = #" fill="url(#g\#(id))""#
        }
        body.write(#"<path d="\#(Self.text(path))"\#(rule == .evenOdd ? #" fill-rule="evenodd""# : "")\#(color)/>"#)
    }

    private static func color(_ c: RGBA, _ name: String, _ opacity: String) -> DocumentText {
        var digits = DocumentText()
        for i in 0..<3 {
            let v = UInt8(min(max(c[i], 0), 1) * 255 + 0.5)
            for d in [v &>> 4, v & 15] { digits.bytes.append(d < 10 ? 0x30 &+ d : 0x57 &+ d) }
        }
        return c.w < 1 ? ##" \##(name)="#\##(digits)" \##(opacity)="\##(c.w)""## : ##" \##(name)="#\##(digits)""##
    }

    private mutating func define(_ g: Gradient) -> Int? {
        let stops = g.plainStops
        guard let first = stops.first, let last = stops.last else { return nil }
        if first.offset == last.offset, g.extend != .pad { return nil }
        // Offsets have to be between 0 and 1, so the shape is moved to where the first and last stops are.
        let from = first.offset, size = last.offset - from, isFlat = size <= 0
        let id = newID(), (isRadial, a, ra, b, rb) = g.ends(from, isFlat ? from + 1e-3 : last.offset), tag = isRadial ? "radialGradient" : "linearGradient"
        definitions += #"<\#(tag) id="g\#(id)" gradientUnits="userSpaceOnUse""#
        definitions += isRadial ? #" fx="\#(a.x)" fy="\#(a.y)" fr="\#(ra)" cx="\#(b.x)" cy="\#(b.y)" r="\#(rb)""# : #" x1="\#(a.x)" y1="\#(a.y)" x2="\#(b.x)" y2="\#(b.y)""#
        if g.transform != .identity { definitions += #" gradientTransform="matrix(\#(g.transform))""# }
        if g.extend != .pad { definitions += #" spreadMethod="\#(g.extend == .repeat ? "repeat" : "reflect")""# }
        definitions += ">"
        for (i, stop) in stops.enumerated() {
            let at = isFlat ? (i == 0 ? 0 : 1) : (stop.offset - from) / size
            definitions += #"<stop offset="\#(at, places: 5)"\#(Self.color(stop.color, "stop-color", "stop-opacity"))/>"#
        }
        definitions += "</\(tag)>"
        return id
    }

    public mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) {
        let png = PNG.encode(image), letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
        var data = DocumentText()
        for i in stride(from: 0, to: png.count, by: 3) {
            let v = Int(png[i]) &<< 16 | (i &+ 1 < png.count ? Int(png[i &+ 1]) &<< 8 : 0) | (i &+ 2 < png.count ? Int(png[i &+ 2]) : 0)
            data.bytes.append(letters[v &>> 18]); data.bytes.append(letters[v &>> 12 & 63])
            data.bytes.append(i &+ 1 < png.count ? letters[v &>> 6 & 63] : 0x3D); data.bytes.append(i &+ 2 < png.count ? letters[v & 63] : 0x3D)
        }
        body.write(#"<image width="\#(image.width)" height="\#(image.height)" preserveAspectRatio="none" transform="matrix(\#(transform))" xlink:href="data:image/png;base64,\#(data)"/>"#)
    }

    // MARK: - Groups

    public mutating func pushGroup() { body.pushGroup() }
    public mutating func popMask(usesBrightness: Bool) { pop(.destIn, opacity: 1, usesBrightness: usesBrightness) }
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) { pop(mode, opacity: opacity, usesBrightness: false) }

    private mutating func pop(_ mode: ColorCompositeMode, opacity: Float, usesBrightness: Bool) {
        var style: DocumentText = "isolation:isolate"
        if opacity < 1 { style += ";opacity:\(opacity)" }
        let blend = mode == .plus ? "plus-lighter" : mode.blendName
        if let blend { style += ";mix-blend-mode:\(blend)" }
        let top: DocumentText = #"<g style="\#(style)">\#(body.popGroup())</g>"#
        // The other modes cut one of the two by the other, which needs everything below. Between open elements, that
        // can't be had.
        guard blend == nil, mode != .srcOver, body.canRework else { body.write(top); return }
        let below = body.text
        var result = DocumentText()
        for p in mode.parts {
            let what = p.isTop ? top : below
            result += p.isCut ? cut(what, by: p.isTop ? below : top, outside: p.isOutside, usesBrightness: usesBrightness) : what
        }
        body.text = result
    }

    private mutating func cut(_ what: DocumentText, by mask: DocumentText, outside: Bool, usesBrightness: Bool) -> DocumentText {
        let id = newID(), b = body.visible.bounds()
        let area: DocumentText = #" x="\#(b.minX)" y="\#(b.minY)" width="\#(b.width)" height="\#(b.height)""#
        if outside, !hasBlackener {
            hasBlackener = true
            definitions += #"<filter id="k" x="0" y="0" width="1" height="1"><feColorMatrix values="0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 0"/></filter>"#
        }
        definitions += #"<mask id="m\#(id)" maskUnits="userSpaceOnUse"\#(area)"#
        definitions += outside ? ##"><rect fill="#fff"\##(area)/><g filter="url(#k)">\##(mask)</g></mask>"## : #"\#(usesBrightness ? "" : #" style="mask-type:alpha""#)>\#(mask)</mask>"#
        return #"<g mask="url(#m\#(id))">\#(what)</g>"#
    }
}
