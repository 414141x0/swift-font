// FontGraphics/PDFWriter.swift

import FontCore
import FontParser

/// Writes what is drawn into it as a PDF document with one page.
public struct PDFWriter: PaintSink, Sendable {
    private var body: DocumentBody
    private let base: AffineTransform2D
    /// Numbered from 5; the first four are the document's skeleton.
    private var objects: [DocumentText] = []
    private var states = DocumentText(), patterns = DocumentText(), forms = DocumentText()

    /// A page of the given size in points. `transform` applies to everything; y points up.
    public init(width: Float, height: Float, transform: AffineTransform2D = .identity) {
        base = transform; body = DocumentBody(Rect2D(minX: 0, minY: 0, maxX: width, maxY: height), transform)
    }

    private mutating func add(_ object: DocumentText) -> Int { objects.append(object); return objects.count &+ 4 }
    private static func stream(_ dictionary: DocumentText, _ body: DocumentText) -> DocumentText {
        "<<\(dictionary)/Length \(body.bytes.count)>>\nstream\n\(body)\nendstream"
    }

    /// The whole file.
    public func document() -> [UInt8] {
        var out: DocumentText = "%PDF-1.7\n%\u{E9}\u{E9}\n", offsets: [Int] = []
        let skeleton: [DocumentText] = [
            "<</Type/Catalog/Pages 2 0 R>>",
            "<</Type/Pages/Kids[\(objects.count &+ 5) 0 R]/Count 1>>",
            "<</ExtGState<<\(states)>>/Pattern<<\(patterns)>>/XObject<<\(forms)>>>>",
            Self.stream("", "\(base) cm\n\(body.text)"),
        ]
        let page: DocumentText = "<</Type/Page/Parent 2 0 R/MediaBox[0 0 \(body.page.maxX, body.page.maxY)]/Group<</S/Transparency/CS/DeviceRGB>>/Resources 3 0 R/Contents 4 0 R>>"
        for o in skeleton + objects + [page] {
            offsets.append(out.bytes.count)
            out += "\(offsets.count) 0 obj\n\(o)\nendobj\n"
        }
        let table = out.bytes.count
        out += "xref\n0 \(offsets.count &+ 1)\n0000000000 65535 f \n"
        for o in offsets {
            let digits: DocumentText = "\(o)"
            out += "\(String(repeating: "0", count: 10 - digits.bytes.count))\(digits) 00000 n \n"
        }
        out += "trailer\n<</Size \(offsets.count &+ 1)/Root 1 0 R>>\nstartxref\n\(table)\n%%EOF\n"
        return out.bytes
    }

    public mutating func push(_ t: AffineTransform2D) { body.push(t); body.open("q \(t) cm\n") }
    public mutating func popTransform() { body.popTransform(); body.close("Q\n") }
    public mutating func pushClip(_ path: Path, _ rule: FillRule) {
        // An empty path has to hide everything.
        body.open("q \(path.isEmpty ? "0 0 0 0 re " : Self.text(path))\(rule == .evenOdd ? "W* n\n" : "W n\n")")
    }
    public mutating func popClip() { body.close("Q\n") }

    private struct PathText: OutlineSink {
        var text = DocumentText(), at = Point2D.zero
        mutating func moveTo(_ p: Point2D) { text += "\(p.x, p.y) m "; at = p }
        mutating func lineTo(_ p: Point2D) { text += "\(p.x, p.y) l "; at = p }
        mutating func quadTo(control c: Point2D, to: Point2D) { cubicTo(c1: at + (c - at) * (2 / 3), c2: to + (c - to) * (2 / 3), to: to) }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { text += "\(c1.x, c1.y, c2.x, c2.y, to.x, to.y) c "; at = to }
        mutating func close() { text += "h " }
    }
    private static func text(_ path: Path) -> DocumentText { var s = PathText(); path.draw(into: &s); return s.text }

    // MARK: - Painting

    public mutating func paint(_ paint: Paint) { fill(body.visible, .nonZero, paint) }

    public mutating func fill(_ path: Path, _ rule: FillRule, _ paint: Paint) {
        if path.isEmpty { return }
        var s: DocumentText = "q "
        switch paint {
        case .color(let c):
            if c.w < 1 { s += use("/ca \(c.w)") }
            s += "\(c.x, c.y, c.z, places: 4) rg "
        case .gradient(let g):
            if fillSlices(path, rule, g) { return }
            guard let shading = shading(g, over: path, isOpacity: false) else { return }
            if let a = g.stops.first?.color.w, g.stops.contains(where: { $0.color.w != a }), let mask = opacityMask(g, path) {
                s += use("/SMask<</S/Luminosity/G \(mask) 0 R>>")
            } else if let a = g.stops.first?.color.w, a < 1 { s += use("/ca \(a)") }
            s += pattern(shading, g.transform, body.transform)
        }
        body.write("\(s)\(Self.text(path))\(rule == .evenOdd ? "f* Q\n" : "f Q\n")")
    }

    /// Chooses settings such as opacity.
    private mutating func use(_ settings: DocumentText) -> DocumentText {
        let id = add("<<\(settings)>>")
        states += "/E\(id) \(id) 0 R"
        return "/E\(id) gs "
    }

    /// A pattern, chosen as the colour. Patterns don't follow the current transform but that of the page or form.
    private mutating func pattern(_ shading: DocumentText, _ t: AffineTransform2D, _ current: AffineTransform2D) -> DocumentText {
        let id = add("<</PatternType 2/Shading \(shading)/Matrix[\(current.concatenated(t))]>>")
        patterns += "/P\(id) \(id) 0 R"
        return "/Pattern cs /P\(id) scn "
    }

    /// A form that shows the opacity of a gradient as grey.
    private mutating func opacityMask(_ g: Gradient, _ path: Path) -> Int? {
        guard let shading = shading(g, over: path, isOpacity: true) else { return nil }
        // Masks are placed by the transform at the time they are chosen, which is the current one.
        return form("\(pattern(shading, g.transform, .identity))\(Self.text(path))f", space: "DeviceGray")
    }

    private mutating func form(_ content: DocumentText, space: String = "DeviceRGB") -> Int {
        let id = add(Self.stream("/Type/XObject/Subtype/Form/BBox[-1000000 -1000000 1000000 1000000]/Group<</S/Transparency/I true/CS/\(space)>>/Resources 3 0 R", content))
        forms += "/X\(id) \(id) 0 R"
        return id
    }

    private func shading(_ g: Gradient, over path: Path, isOpacity: Bool) -> DocumentText? {
        var stops = g.plainStops
        guard let first = stops.first, let last = stops.last else { return nil }
        var from = first.offset, to = last.offset
        if from == to {
            if g.extend != .pad { return nil }
            to += 1e-4
            stops = [first, GradientStop(offset: to, color: last.color)]
        }
        if g.extend != .pad {
            // PDF can't repeat, so the colours are written out as often as it takes to cover the shape.
            let period = to - from, area = path.bounds(g.transform.inverse ?? .identity)
            var before = 0, after = 0
            func note(_ t: Float) {
                guard t.isFinite else { return }
                before = max(before, min(64, Int(((from - t) / period).rounded(.up)))); after = max(after, min(64, Int(((t - to) / period).rounded(.up))))
            }
            for p in [Point2D(x: area.minX, y: area.minY), Point2D(x: area.maxX, y: area.minY), Point2D(x: area.maxX, y: area.maxY), Point2D(x: area.minX, y: area.maxY)] {
                switch g.shape {
                case .linear(let a, let b): let d = b - a, q = p - a; note((q.x * d.x + q.y * d.y) / (d.x * d.x + d.y * d.y))
                case .radial(let a, let r0, let b, let r1):
                    let d = b - a, q = p - a, reach = (d.x * d.x + d.y * d.y).squareRoot(), dr = (r1 - r0).magnitude
                    let t = ((q.x * q.x + q.y * q.y).squareRoot() + r0) / max((dr - reach).magnitude, dr * 0.05, 1e-3)
                    note(t); note(-t)
                case .sweep: break
                }
            }
            if case .radial(_, let r0, _, let r1) = g.shape, r1 != r0 {
                // Circles stop where their radius would be negative.
                let zero = -r0 / (r1 - r0)
                if r1 > r0 { before = min(before, max(0, Int(((from - zero) / period).rounded(.up)))) } else { after = min(after, max(0, Int(((zero - to) / period).rounded(.up)))) }
            }
            var all: [GradientStop] = []
            for k in -before...after {
                let turned = g.extend == .reflect && k & 1 != 0
                for s in turned ? stops.reversed() : stops {
                    let o = turned ? from + to - s.offset : s.offset
                    all.append(GradientStop(offset: o + Float(k) * period, color: s.color))
                }
            }
            stops = all
            from = all[0].offset; to = all[all.count &- 1].offset
        }
        // One function between each two stops, sewn together.
        var pieces = DocumentText(), bounds = DocumentText(), encode = DocumentText()
        func color(_ c: RGBA) -> DocumentText { isOpacity ? "\(c.w, places: 4)" : "\(c.x, c.y, c.z, places: 4)" }
        for (a, b) in zip(stops, stops.dropFirst()) where b.offset > a.offset {
            if !pieces.bytes.isEmpty { bounds += "\((a.offset - from) / (to - from), places: 6) " }
            pieces += "<</FunctionType 2/Domain[0 1]/N 1/C0[\(color(a.color))]/C1[\(color(b.color))]>>"
            encode += "0 1 "
        }
        let (isRadial, a, ra, b, rb) = g.ends(from, to)
        let coordinates: DocumentText = isRadial ? "3/Coords[\(a.x, a.y, ra, b.x, b.y, rb)" : "2/Coords[\(a.x, a.y, b.x, b.y)"
        return "<</ShadingType \(coordinates)]/ColorSpace/\(isOpacity ? "DeviceGray" : "DeviceRGB")/Extend[true true]/Function<</FunctionType 3/Domain[0 1]/Functions[\(pieces)]/Bounds[\(bounds)]/Encode[\(encode)]>>>>"
    }

    public mutating func draw(_ image: Bitmap, _ transform: AffineTransform2D) {
        var colors = DocumentText(), opacity = DocumentText()
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            let a = Int(image.pixels[i &+ 3])
            for k in 0..<3 { colors.bytes.append(a == 0 ? 0 : UInt8(min(255, (Int(image.pixels[i &+ k]) &* 255 &+ a / 2) / a))) }
            opacity.bytes.append(UInt8(a))
        }
        func picture(_ data: DocumentText, _ space: String, _ more: DocumentText) -> Int {
            add(Self.stream("/Type/XObject/Subtype/Image/ColorSpace/\(space)/BitsPerComponent 8/Interpolate true/Width \(image.width)/Height \(image.height)\(more)", data))
        }
        let mask = picture(opacity, "DeviceGray", ""), id = picture(colors, "DeviceRGB", "/SMask \(mask) 0 R")
        forms += "/X\(id) \(id) 0 R"
        // PDF puts pictures into the unit square, the last row at the bottom.
        let w = Float(image.width), h = Float(image.height)
        push(transform.concatenated(AffineTransform2D(xx: w, yx: 0, xy: 0, yy: -h, dx: 0, dy: h)))
        body.write("/X\(id) Do\n")
        popTransform()
    }

    // MARK: - Groups

    public mutating func pushGroup() { body.pushGroup() }
    public mutating func popMask(usesBrightness: Bool) { pop(.destIn, opacity: 1, usesBrightness: usesBrightness) }
    public mutating func popGroup(_ mode: ColorCompositeMode, opacity: Float) { pop(mode, opacity: opacity, usesBrightness: false) }

    private mutating func pop(_ mode: ColorCompositeMode, opacity: Float, usesBrightness: Bool) {
        // Forms start with the page's transform, and what is in them was written for the current one.
        let current = body.transform, top = form("q \(current) cm\n\(body.popGroup()) Q")
        guard let inverse = current.inverse else { return }
        func show(_ id: Int, _ settings: DocumentText, mask: Int? = nil, outside: Bool = false, opacity: Float = 1) {
            var s = settings
            if opacity < 1 { s += "/ca \(opacity)" }
            if var mask {
                if outside {
                    // Black in the mask's shape on white. Not all readers know how to turn a mask around by themselves.
                    let everything = "-100000 -100000 200000 200000 re f"
                    mask = form("1 g \(everything) \(use("/SMask<</S/Alpha/G \(mask) 0 R>>"))0 g \(everything)", space: "DeviceGray")
                }
                s += "/SMask<</S/\(outside || usesBrightness ? "Luminosity" : "Alpha")/G \(mask) 0 R>>"
            }
            // Masks are placed by the transform at the time they are chosen.
            body.write("q \(inverse) cm \(s.bytes.isEmpty ? "" : use(s))/X\(id) Do Q\n")
        }
        if let blend = mode.blendName {
            show(top, "/BM/\(blend.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined())", opacity: opacity)
        } else if mode != .srcOver, mode != .plus, body.canRework {
            let below = form("q \(current) cm\n\(body.text) Q")
            body.text = ""
            for p in mode.parts { show(p.isTop ? top : below, "", mask: p.isCut ? (p.isTop ? below : top) : nil, outside: p.isOutside, opacity: p.isTop ? opacity : 1) }
        } else { show(top, "", opacity: opacity) }
    }
}

extension GlyphRenderer {
    /// A glyph as an SVG document, one unit per font unit.
    public mutating func svg(of glyph: UInt32, foreground: RGBA = [0, 0, 0, 1]) -> [UInt8] {
        let flip = AffineTransform2D.scale(sx: 1, sy: -1)
        var extent = PaintBounds(flip)
        draw(glyph, foreground: foreground, into: &extent)
        let b = extent.bounds
        var writer = SVGWriter(b.isEmpty ? Rect2D(minX: 0, minY: 0, maxX: 1, maxY: 1) : b, transform: flip)
        draw(glyph, foreground: foreground, into: &writer)
        return writer.document()
    }

    /// A glyph as a PDF document just big enough for it.
    public mutating func pdf(of glyph: UInt32, size: Float, foreground: RGBA = [0, 0, 0, 1]) -> [UInt8] {
        let scale = AffineTransform2D.scale(sx: size / unitsPerEm, sy: size / unitsPerEm)
        var extent = PaintBounds(scale)
        draw(glyph, foreground: foreground, into: &extent)
        let b = extent.bounds.isEmpty ? Rect2D(minX: 0, minY: 0, maxX: 1, maxY: 1) : extent.bounds
        var writer = PDFWriter(width: b.width, height: b.height, transform: AffineTransform2D.translation(dx: -b.minX, dy: -b.minY).concatenated(scale))
        draw(glyph, foreground: foreground, into: &writer)
        return writer.document()
    }
}
