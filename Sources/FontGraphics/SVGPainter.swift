// FontGraphics/SVGPainter.swift
// Draws the parts of SVG that glyphs may use: shapes, gradients, clips, masks,
// patterns, groups, pictures and references to them. Filters and text are left out.

import ByteCodecs
import FontCore
import FontParser
import ImageCodecs

private enum N {
    static let id = Name("id"), href = Name("href"), style = Name("style"), klass = Name("class"), transform = Name("transform")
    static let fill = Name("fill"), stroke = Name("stroke"), color = Name("color"), opacity = Name("opacity")
    static let fillOpacity = Name("fill-opacity"), strokeOpacity = Name("stroke-opacity"), fillRule = Name("fill-rule"), clipRule = Name("clip-rule")
    static let strokeWidth = Name("stroke-width"), lineCap = Name("stroke-linecap"), lineJoin = Name("stroke-linejoin")
    static let miterLimit = Name("stroke-miterlimit"), dashes = Name("stroke-dasharray"), dashOffset = Name("stroke-dashoffset")
    static let clipPath = Name("clip-path"), display = Name("display"), visibility = Name("visibility")
    static let stopColor = Name("stop-color"), stopOpacity = Name("stop-opacity"), offset = Name("offset"), stop = Name("stop")
    static let mask = Name("mask"), maskUnits = Name("maskUnits"), maskContentUnits = Name("maskContentUnits"), maskType = Name("mask-type")
    static let pattern = Name("pattern"), patternUnits = Name("patternUnits"), patternContentUnits = Name("patternContentUnits")
    static let patternTransform = Name("patternTransform")
    static let g = Name("g"), svg = Name("svg"), use = Name("use"), a = Name("a"), symbol = Name("symbol"), clip = Name("clipPath"), image = Name("image")
    static let path = Name("path"), rect = Name("rect"), circle = Name("circle"), ellipse = Name("ellipse")
    static let line = Name("line"), polyline = Name("polyline"), polygon = Name("polygon")
    static let linear = Name("linearGradient"), radial = Name("radialGradient")
    static let d = Name("d"), points = Name("points"), x = Name("x"), y = Name("y"), width = Name("width"), height = Name("height")
    static let cx = Name("cx"), cy = Name("cy"), r = Name("r"), rx = Name("rx"), ry = Name("ry"), fx = Name("fx"), fy = Name("fy"), fr = Name("fr")
    static let x1 = Name("x1"), y1 = Name("y1"), x2 = Name("x2"), y2 = Name("y2")
    static let gradientUnits = Name("gradientUnits"), gradientTransform = Name("gradientTransform"), spreadMethod = Name("spreadMethod")
    static let clipPathUnits = Name("clipPathUnits"), userSpaceOnUse = Name("userSpaceOnUse"), viewBox = Name("viewBox")
    static let none = Name("none"), currentColor = Name("currentColor"), inherit = Name("inherit"), url = Name("url"), `var` = Name("var")
    static let evenodd = Name("evenodd"), hidden = Name("hidden"), collapse = Name("collapse")
}

struct SVGPainter {
    enum Fill { case none, color(RGBA), current, server(Name, RGBA?) }
    /// What children get from their parents.
    struct Style {
        var fill = Fill.color([0, 0, 0, 1]), stroke = Fill.none
        var fillOpacity: Float = 1, strokeOpacity: Float = 1
        var fillRule = FillRule.nonZero, clipRule = FillRule.nonZero
        var pen = StrokeStyle()
        var color: RGBA
        var isVisible = true
    }
    /// What they don't.
    struct Local {
        var opacity: Float = 1, clip = Name.none, mask = Name.none, masksByOpacity = false, isShown = true
        var stopColor: RGBA = [0, 0, 0, 1], stopOpacity: Float = 1
    }

    let document: SVGDocument
    /// The colours that `var(--color0)` and so on stand for.
    let palette: [RGBA]
    /// The size that percentages are of.
    var viewport = Point2D(x: 1000, y: 1000)
    /// How many pixels a unit is long, so that round parts of strokes are smooth.
    var scale: Float = 1
    /// References can form loops.
    private var budget = 200_000
    private var depth = 0

    init(_ document: SVGDocument, palette: [RGBA]) { self.document = document; self.palette = palette }

    // MARK: - Properties

    private func style(_ e: SVGElement, _ parent: Style) -> (Style, Local) {
        var style = parent, local = Local()
        for a in e.attributes { apply(a.name, a.value, &style, &local) }
        if !document.rules.isEmpty {
            let classes = e.value(N.klass), id = e.value(N.id)
            for r in document.rules where matches(r.selector, e.name, classes, id) { declarations(r.declarations, &style, &local) }
        }
        if let s = e.value(N.style) { declarations(s, &style, &local) }
        return (style, local)
    }

    /// Selectors by element, `.class` or `#id`.
    private func matches(_ selector: Name, _ element: Name, _ classes: Range<Int>?, _ id: Range<Int>?) -> Bool {
        if selector == element { return true }
        let s = document.text.span
        func prefixed(_ c: UInt8, _ r: Range<Int>) -> Name { Name(([c] + r.map { document.text[$0] }).span, 0..<r.count &+ 1) }
        if let id, prefixed(0x23, id) == selector { return true }
        guard let classes else { return false }
        var p = classes.lowerBound
        while p < classes.upperBound {
            while p < classes.upperBound, s[p] <= 0x20 { p &+= 1 }
            let start = p
            while p < classes.upperBound, s[p] > 0x20 { p &+= 1 }
            if start < p, prefixed(0x2E, start..<p) == selector { return true }
        }
        return false
    }

    private func declarations(_ r: Range<Int>, _ style: inout Style, _ local: inout Local) {
        let s = document.text.span
        var p = r.lowerBound
        while p < r.upperBound {
            while p < r.upperBound, s[p] <= 0x20 || s[p] == 0x3B { p &+= 1 }
            let start = p
            while p < r.upperBound, s[p] != 0x3A, s[p] != 0x3B { p &+= 1 }
            var end = p
            while end > start, s[end &- 1] <= 0x20 { end &-= 1 }
            guard p < r.upperBound, s[p] == 0x3A else { continue }
            let value = p &+ 1
            while p < r.upperBound, s[p] != 0x3B { p &+= 1 }
            apply(Name(s, start..<end), value..<p, &style, &local)
        }
    }

    private func apply(_ n: Name, _ r: Range<Int>, _ style: inout Style, _ local: inout Local) {
        var v = SVGScanner(document.text.span, r)
        switch n {
        case N.fill: if let f = fill(r) { style.fill = f }
        case N.stroke: if let f = fill(r) { style.stroke = f }
        case N.color: if let c = v.color() { style.color = c }
        case N.fillOpacity: if let o = v.fraction() { style.fillOpacity = o }
        case N.strokeOpacity: if let o = v.fraction() { style.strokeOpacity = o }
        case N.opacity: if let o = v.fraction() { local.opacity = o }
        case N.fillRule: style.fillRule = v.word() == N.evenodd ? .evenOdd : .nonZero
        case N.clipRule: style.clipRule = v.word() == N.evenodd ? .evenOdd : .nonZero
        case N.strokeWidth: if let w = v.length(diagonal) { style.pen.width = w }
        case N.miterLimit: if let m = v.number() { style.pen.miterLimit = max(1, m) }
        case N.lineCap:
            switch v.word() { case Name("round"): style.pen.cap = .round; case Name("square"): style.pen.cap = .square; default: style.pen.cap = .butt }
        case N.lineJoin:
            switch v.word() { case Name("round"): style.pen.join = .round; case Name("bevel"): style.pen.join = .bevel; default: style.pen.join = .miter }
        case N.dashes:
            style.pen.dashes = []
            while let d = v.length(diagonal) { style.pen.dashes.append(d) }
        case N.dashOffset: if let o = v.length(diagonal) { style.pen.dashOffset = o }
        case N.clipPath: local.clip = reference(r)
        case N.mask: local.mask = reference(r)
        case N.maskType: local.masksByOpacity = v.word() == Name("alpha")
        case N.display: local.isShown = v.word() != N.none
        case N.visibility: let w = v.word(); if w != N.inherit { style.isVisible = w != N.hidden && w != N.collapse }
        case N.stopColor: if case .color(let c)? = fill(r) { local.stopColor = c } else if v.word() == N.currentColor { local.stopColor = style.color }
        case N.stopOpacity: if let o = v.fraction() { local.stopOpacity = o }
        default: break
        }
    }

    private var diagonal: Float { ((viewport.x * viewport.x + viewport.y * viewport.y) / 2).squareRoot() }

    /// `nil` if the value is to be left as it was.
    private func fill(_ r: Range<Int>) -> Fill? {
        var v = SVGScanner(document.text.span, r)
        if let c = v.color() { return .color(c) }
        v = SVGScanner(document.text.span, r)
        switch v.word() {
        case N.none: return Fill.none
        case N.currentColor, Name("context-fill"), Name("context-stroke"): return .current
        case N.url:
            let id = reference(r)
            v = SVGScanner(document.text.span, r)
            while !v.isAtEnd, v.peek() != 0x29 { v.advance() }
            v.advance()
            return .server(id, v.color())
        case N.var:
            // var(--color3, #fallback)
            guard v.skip(0x28), v.skip(0x2D), v.skip(0x2D) else { return nil }
            var index = 0, digits = 0, letters = 0
            while !v.isAtEnd, v.peek() != 0x2C, v.peek() != 0x29 {
                let c = v.peek()
                if c &- 0x30 < 10 { index = min(index &* 10 &+ Int(c &- 0x30), 0xFFFF); digits &+= 1 } else if c > 0x20 { letters &+= 1 }
                v.advance()
            }
            if digits > 0, letters == 5, index < palette.count { return .color(palette[index]) }
            return v.skip(0x2C) ? fill(v.rest.lowerBound..<max(v.rest.lowerBound, r.upperBound &- 1)) : nil
        default: return nil
        }
    }

    /// The name in `url(#name)` or `#name`.
    private func reference(_ r: Range<Int>) -> Name {
        let s = document.text.span
        guard var p = r.first(where: { s[$0] == 0x23 }) else { return .none }
        p &+= 1
        let start = p
        while p < r.upperBound, s[p] > 0x20, s[p] != 0x29, s[p] != 0x22, s[p] != 0x27 { p &+= 1 }
        return Name(s, start..<p)
    }

    private func length(_ e: SVGElement, _ n: Name, _ whole: Float, _ other: Float = 0) -> Float {
        length(e.value(n), whole, other)
    }
    private func length(_ r: Range<Int>?, _ whole: Float, _ other: Float = 0) -> Float {
        guard let r else { return other }
        var v = SVGScanner(document.text.span, r)
        return v.length(whole) ?? other
    }

    private func transform(_ e: SVGElement, _ n: Name = N.transform) -> AffineTransform2D {
        guard let r = e.value(n) else { return .identity }
        var v = SVGScanner(document.text.span, r)
        return v.transform()
    }

    // MARK: - Shapes

    private func shape(_ e: SVGElement) -> Path? {
        var path = Path()
        let w = viewport.x, h = viewport.y
        switch e.name {
        case N.path:
            guard let r = e.value(N.d) else { return nil }
            var v = SVGScanner(document.text.span, r)
            return v.path()
        case N.rect:
            let x = length(e, N.x, w), y = length(e, N.y, h), rw = length(e, N.width, w), rh = length(e, N.height, h)
            guard rw > 0, rh > 0 else { return nil }
            var rx = length(e, N.rx, w, -1), ry = length(e, N.ry, h, -1)
            if rx < 0 { rx = ry }
            if ry < 0 { ry = rx }
            rx = min(max(rx, 0), rw / 2); ry = min(max(ry, 0), rh / 2)
            if rx == 0 || ry == 0 { path.addRect(Rect2D(minX: x, minY: y, maxX: x + rw, maxY: y + rh)); return path }
            func corner(_ ax: Float, _ ay: Float, _ bx: Float, _ by: Float) {
                path.lineTo(Point2D(x: ax, y: ay))
                path.addArc(from: Point2D(x: ax, y: ay), to: Point2D(x: bx, y: by), rx: rx, ry: ry, rotation: 0, isLarge: false, isPositive: true)
            }
            path.moveTo(Point2D(x: x + rx, y: y))
            corner(x + rw - rx, y, x + rw, y + ry); corner(x + rw, y + rh - ry, x + rw - rx, y + rh)
            corner(x + rx, y + rh, x, y + rh - ry); corner(x, y + ry, x + rx, y)
            path.close()
        case N.circle, N.ellipse:
            var rx = length(e, N.rx, w, -1), ry = length(e, N.ry, h, -1)
            if e.name == N.circle { rx = length(e, N.r, diagonal); ry = rx } else { if rx < 0 { rx = ry }; if ry < 0 { ry = rx } }
            guard rx > 0, ry > 0 else { return nil }
            path.addEllipse(center: Point2D(x: length(e, N.cx, w), y: length(e, N.cy, h)), rx: rx, ry: ry)
        case N.line:
            path.moveTo(Point2D(x: length(e, N.x1, w), y: length(e, N.y1, h)))
            path.lineTo(Point2D(x: length(e, N.x2, w), y: length(e, N.y2, h)))
        case N.polyline, N.polygon:
            guard let r = e.value(N.points) else { return nil }
            var v = SVGScanner(document.text.span, r), isFirst = true
            while let x = v.number(), let y = v.number() {
                if isFirst { path.moveTo(Point2D(x: x, y: y)); isFirst = false } else { path.lineTo(Point2D(x: x, y: y)) }
            }
            if e.name == N.polygon { path.close() }
        default: return nil
        }
        return path
    }

    // MARK: - Drawing

    /// Draws an element as it appears in its place in the document.
    mutating func draw<S: PaintSink>(_ index: Int, foreground: RGBA, into sink: inout S) {
        var style = Style(color: foreground)
        // Elements above it can hold styles.
        var parents: [Int] = [], at = index
        while at != 0, let p = document.elements.indices.first(where: { document.elements[$0].children.contains(at) }) { parents.append(p); at = p }
        for p in parents.reversed() { style = self.style(document.elements[p], style).0 }
        // The outermost element sets the size that percentages mean, but in fonts it scales nothing.
        if let root = document.elements.first, let r = root.value(N.viewBox) {
            var v = SVGScanner(document.text.span, r)
            if v.number() != nil, v.number() != nil, let w = v.number(), let h = v.number(), w > 0, h > 0 { viewport = Point2D(x: w, y: h) }
        }
        draw(index, style, isReferenced: false, into: &sink)
    }

    private mutating func draw<S: PaintSink>(_ index: Int, _ parent: Style, isReferenced: Bool, into sink: inout S) {
        budget &-= 1
        guard budget > 0, depth < 48 else { return }
        depth &+= 1
        defer { depth &-= 1 }
        let e = document.elements[index]
        let isContainer = e.name == N.g || e.name == N.svg || e.name == N.a || e.name == N.symbol && isReferenced
        let isLeaf = !isContainer && e.name != N.use && e.name != N.image
        let path = isLeaf ? shape(e) : nil
        if isLeaf, path == nil { return }
        let (style, local) = style(e, parent)
        guard local.isShown, local.opacity > 0 else { return }

        let t = transform(e)
        sink.push(t)
        let outerScale = scale
        scale *= t.determinant.magnitude.squareRoot()
        defer { sink.popTransform(); scale = outerScale }
        var clips = 0
        // Clips and masks may be measured by what they apply to.
        let box = local.clip == .none && local.mask == .none ? .empty : path?.tightBounds() ?? content(e, style)
        if local.clip != .none, let c = document.ids[local.clip], document.elements[c].name == N.clip {
            clips = pushClip(c, bounds: box, &sink)
        }
        defer { for _ in 0..<clips { sink.popClip() } }
        var mask: Int?
        if local.mask != .none, let m = document.ids[local.mask], document.elements[m].name == N.mask { mask = m }
        let isGroup = local.opacity < 1 || mask != nil
        if isGroup { sink.pushGroup() }

        if isContainer { for c in e.children { draw(c, style, isReferenced: false, into: &sink) } }
        else if e.name == N.use {
            if let r = e.value(N.href), let target = document.ids[reference(r)] {
                sink.push(.translation(dx: length(e, N.x, viewport.x), dy: length(e, N.y, viewport.y)))
                draw(target, style, isReferenced: true, into: &sink)
                sink.popTransform()
            }
        } else if e.name == N.image { drawImage(e, &sink) }
        else if let path, style.isVisible {
            if let (i, box) = pattern(style.fill, path) { fill(path, style.fillRule, pattern: i, box, style.fillOpacity, &sink) }
            else if let p = paint(style.fill, style.fillOpacity, style, path) { sink.fill(path, style.fillRule, p) }
            if style.pen.width > 0 {
                if let (i, box) = pattern(style.stroke, path) { fill(path.stroked(style.pen, scale: scale), .nonZero, pattern: i, box, style.strokeOpacity, &sink) }
                else if let p = paint(style.stroke, style.strokeOpacity, style, path) { sink.fill(path.stroked(style.pen, scale: scale), .nonZero, p) }
            }
        }
        if let mask {
            sink.pushGroup()
            let byOpacity = drawMask(mask, box, foreground: style.color, &sink)
            sink.popMask(usesBrightness: !byOpacity)
        }
        if isGroup { sink.popGroup(.srcOver, opacity: local.opacity) }
    }

    /// Where the children of an element draw.
    private func content(_ e: SVGElement, _ style: Style) -> Rect2D {
        var extent = PaintBounds(), other = self
        for c in e.children { other.draw(c, style, isReferenced: false, into: &extent) }
        return extent.bounds
    }

    /// Whether `userSpaceOnUse` is what an attribute says, or else what it says by not being there.
    private func isInUserSpace(_ r: Range<Int>?, _ other: Bool) -> Bool { r.map { Name(document.text.span, $0) == N.userSpaceOnUse } ?? other }

    /// The box that `x`, `y`, `width` and `height` describe, some of them as shares of another.
    private func area(_ value: (Name) -> Range<Int>?, isInUserSpace: Bool, _ box: Rect2D, _ others: SIMD4<Float>) -> Rect2D {
        let w = isInUserSpace ? viewport.x : 1, h = isInUserSpace ? viewport.y : 1
        let x = length(value(N.x), w, others.x * w), y = length(value(N.y), h, others.y * h)
        let r = Rect2D(minX: x, minY: y, maxX: x + length(value(N.width), w, others.z * w), maxY: y + length(value(N.height), h, others.w * h))
        if isInUserSpace { return r }
        return Rect2D(minX: box.minX + r.minX * box.width, minY: box.minY + r.minY * box.height, maxX: box.minX + r.maxX * box.width, maxY: box.minY + r.maxY * box.height)
    }

    /// Draws what is in a mask. Returns whether only its opacity counts.
    private mutating func drawMask<S: PaintSink>(_ index: Int, _ box: Rect2D, foreground: RGBA, _ sink: inout S) -> Bool {
        let e = document.elements[index], area = area({ e.value($0) }, isInUserSpace: isInUserSpace(e.value(N.maskUnits), false), box, [-0.1, -0.1, 1.2, 1.2])
        let (style, local) = style(e, Style(color: foreground))
        // A mask can have one itself.
        var outer: Int?
        if local.mask != .none, let m = document.ids[local.mask], m != index, document.elements[m].name == N.mask, depth < 47 { outer = m; sink.pushGroup() }
        let isFitted = !isInUserSpace(e.value(N.maskContentUnits), true), t = isFitted ? Self.fitted(box) : .identity
        sink.pushClip(Path(area), .nonZero)
        sink.push(t)
        let outerScale = scale, outerViewport = viewport
        if isFitted { scale *= t.determinant.magnitude.squareRoot(); viewport = Point2D(x: 1, y: 1) }
        depth &+= 1
        for c in e.children { draw(c, style, isReferenced: false, into: &sink) }
        depth &-= 1
        scale = outerScale; viewport = outerViewport
        sink.popTransform()
        sink.popClip()
        if let outer {
            sink.pushGroup()
            depth &+= 1
            let byOpacity = drawMask(outer, box, foreground: foreground, &sink)
            depth &-= 1
            sink.popMask(usesBrightness: !byOpacity)
            sink.popGroup(.srcOver, opacity: 1)
        }
        return local.masksByOpacity
    }

    /// The pattern a shape is to be filled with, and the box around the shape.
    private func pattern(_ fill: Fill, _ path: Path) -> (Int, Rect2D)? {
        guard case .server(let id, _) = fill, let i = document.ids[id], document.elements[i].name == N.pattern else { return nil }
        return (i, path.tightBounds())
    }

    private mutating func fill<S: PaintSink>(_ path: Path, _ rule: FillRule, pattern index: Int, _ box: Rect2D, _ opacity: Float, _ sink: inout S) {
        // As with gradients, others fill in what isn't there.
        var chain: [Int] = [], at: Int? = index
        while let i = at, chain.count < 16 {
            chain.append(i)
            at = document.elements[i].value(N.href).flatMap { document.ids[reference($0)] }
        }
        func value(_ n: Name) -> Range<Int>? { for i in chain { if let r = document.elements[i].value(n) { return r } }; return nil }
        let isFitted = !isInUserSpace(value(N.patternContentUnits), true)
        let tile = area(value, isInUserSpace: isInUserSpace(value(N.patternUnits), false), box, .zero)
        guard tile.width > 0, tile.height > 0, depth < 47, let source = chain.first(where: { !document.elements[$0].children.isEmpty }) else { return }
        var placement = AffineTransform2D.identity
        if let r = value(N.patternTransform) { var v = SVGScanner(document.text.span, r); placement = v.transform() }
        guard let inverse = placement.inverse else { return }

        var inner = AffineTransform2D.translation(dx: tile.minX, dy: tile.minY), size = viewport
        if let r = value(N.viewBox) {
            var v = SVGScanner(document.text.span, r)
            guard let x = v.number(), let y = v.number(), let w = v.number(), let h = v.number(), w > 0, h > 0 else { return }
            var sx = tile.width / w, sy = tile.height / h, dx: Float = 0, dy: Float = 0
            let isStretched = value(Name("preserveAspectRatio")).map { var v = SVGScanner(document.text.span, $0); return v.word() == N.none } ?? false
            if !isStretched { let s = min(sx, sy); dx = (tile.width - w * s) / 2; dy = (tile.height - h * s) / 2; sx = s; sy = s }
            inner = inner.concatenated(AffineTransform2D(xx: sx, yx: 0, xy: 0, yy: sy, dx: dx - x * sx, dy: dy - y * sy))
            size = Point2D(x: w, y: h)
        } else if isFitted {
            inner = inner.concatenated(.scale(sx: box.width, sy: box.height)); size = Point2D(x: 1, y: 1)
        }

        // The tiles that the shape touches.
        let covered = path.bounds(inverse)
        let x0 = ((covered.minX - tile.minX) / tile.width).rounded(.down), x1 = ((covered.maxX - tile.minX) / tile.width).rounded(.up)
        let y0 = ((covered.minY - tile.minY) / tile.height).rounded(.down), y1 = ((covered.maxY - tile.minY) / tile.height).rounded(.up)
        guard x0.isFinite, x1.isFinite, y0.isFinite, y1.isFinite, (x1 - x0) * (y1 - y0) <= 10_000 else { return }

        var style = Style(color: [0, 0, 0, 1])
        style = self.style(document.elements[source], style).0
        let outerScale = scale, outerViewport = viewport
        scale *= placement.concatenated(inner).determinant.magnitude.squareRoot(); viewport = size
        depth &+= 1
        sink.pushClip(path, rule)
        if opacity < 1 { sink.pushGroup() }
        sink.push(placement)
        for y in Int(y0)..<max(Int(y0), Int(y1)) {
            for x in Int(x0)..<max(Int(x0), Int(x1)) {
                sink.push(.translation(dx: Float(x) * tile.width, dy: Float(y) * tile.height))
                sink.pushBounds(tile)
                sink.push(inner)
                for c in document.elements[source].children { draw(c, style, isReferenced: false, into: &sink) }
                sink.popTransform()
                sink.popClip()
                sink.popTransform()
            }
        }
        sink.popTransform()
        if opacity < 1 { sink.popGroup(.srcOver, opacity: opacity) }
        sink.popClip()
        depth &-= 1
        scale = outerScale; viewport = outerViewport
    }

    /// Returns how many clips there are to take back.
    private mutating func pushClip<S: PaintSink>(_ index: Int, bounds: Rect2D, _ sink: inout S) -> Int {
        budget &-= 1
        guard budget > 0, depth < 48 else { return 0 }
        let e = document.elements[index]
        var area = Path(), rule = FillRule.nonZero, t = transform(e), count = 0
        if let r = e.value(N.clipPathUnits), Name(document.text.span, r) != N.userSpaceOnUse { t = Self.fitted(bounds).concatenated(t) }
        let (own, local) = style(e, Style(color: .zero))
        if local.clip != .none, local.clip != e.value(N.id).map({ Name(document.text.span, $0) }), let c = document.ids[local.clip] {
            depth &+= 1
            count = pushClip(c, bounds: bounds, &sink)
            depth &-= 1
        }
        for c in e.children {
            var child = document.elements[c], u = t.concatenated(transform(child))
            if child.name == N.use, let r = child.value(N.href), let target = document.ids[reference(r)] {
                u = u.concatenated(.translation(dx: length(child, N.x, viewport.x), dy: length(child, N.y, viewport.y)))
                child = document.elements[target]
                u = u.concatenated(transform(child))
            }
            guard let path = shape(child) else { continue }
            let (s, l) = style(child, own)
            guard l.isShown, s.isVisible else { continue }
            rule = s.clipRule
            path.draw(into: &area, u)
        }
        sink.pushClip(area, rule)
        return count &+ 1
    }

    /// Takes the unit square to a box.
    private static func fitted(_ b: Rect2D) -> AffineTransform2D {
        AffineTransform2D(xx: b.width, yx: 0, xy: 0, yy: b.height, dx: b.isEmpty ? 0 : b.minX, dy: b.isEmpty ? 0 : b.minY)
    }

    private func paint(_ fill: Fill, _ opacity: Float, _ style: Style, _ path: Path) -> Paint? {
        switch fill {
        case .none: return nil
        case .color(let c): return .color(c.opacity(opacity))
        case .current: return .color(style.color.opacity(opacity))
        case .server(let id, let other):
            if let i = document.ids[id], let g = gradient(i, opacity, style, path) { return g }
            return other.map { .color($0.opacity(opacity)) }
        }
    }

    private func gradient(_ index: Int, _ opacity: Float, _ style: Style, _ path: Path) -> Paint? {
        let kind = document.elements[index].name
        guard kind == N.linear || kind == N.radial else { return nil }
        // A gradient takes what it doesn't say itself from the one it refers to.
        var chain: [SVGElement] = [], at: Int? = index
        while let i = at, chain.count < 16 {
            chain.append(document.elements[i])
            at = document.elements[i].value(N.href).flatMap { document.ids[reference($0)] }
        }
        func value(_ n: Name) -> Range<Int>? { for e in chain { if let r = e.value(n) { return r } }; return nil }
        var stops: [GradientStop] = []
        for e in chain where stops.isEmpty {
            for c in e.children where document.elements[c].name == N.stop {
                let (_, local) = self.style(document.elements[c], style)
                let o = min(max(length(document.elements[c], N.offset, 1), 0), 1)
                stops.append(GradientStop(offset: max(o, stops.last?.offset ?? 0), color: local.stopColor.opacity(local.stopOpacity * opacity)))
            }
        }
        guard let last = stops.last else { return nil }
        if stops.count == 1 { return .color(last.color) }

        let isInUserSpace = value(N.gradientUnits).map { Name(document.text.span, $0) == N.userSpaceOnUse } ?? false
        let whole = isInUserSpace ? viewport : Point2D(x: 1, y: 1), radius: Float = isInUserSpace ? diagonal : 1
        func number(_ n: Name, _ whole: Float, _ other: Float) -> Float {
            guard let r = value(n) else { return other }
            var v = SVGScanner(document.text.span, r)
            return v.length(whole) ?? other
        }
        var t = AffineTransform2D.identity
        if let r = value(N.gradientTransform) { var v = SVGScanner(document.text.span, r); t = v.transform() }
        if !isInUserSpace {
            let box = path.tightBounds()
            guard box.width > 0, box.height > 0 else { return nil }
            t = Self.fitted(box).concatenated(t)
        }
        var extend = ColorExtendMode.pad
        if let r = value(N.spreadMethod) {
            let w = Name(document.text.span, r)
            extend = w == Name("repeat") ? .repeat : w == Name("reflect") ? .reflect : .pad
        }
        let shape: Gradient.Shape
        if kind == N.linear {
            let a = Point2D(x: number(N.x1, whole.x, 0), y: number(N.y1, whole.y, 0)), b = Point2D(x: number(N.x2, whole.x, whole.x), y: number(N.y2, whole.y, 0))
            if a == b { return .color(last.color) }
            shape = .linear(a, b)
        } else {
            let c = Point2D(x: number(N.cx, whole.x, whole.x / 2), y: number(N.cy, whole.y, whole.y / 2)), r = number(N.r, radius, radius / 2)
            if r <= 0 { return .color(last.color) }
            var f = Point2D(x: number(N.fx, whole.x, c.x), y: number(N.fy, whole.y, c.y))
            let fr = number(N.fr, radius, 0), d = f - c, distance = (d.x * d.x + d.y * d.y).squareRoot()
            // The focus has to be inside the circle.
            if distance > r * 0.999 { f = c + d * (r * 0.999 / distance) }
            shape = .radial(f, fr, c, r)
        }
        return .gradient(Gradient(shape, stops: stops, extend: extend, transform: t, mixesPremultiplied: false))
    }

    /// Pictures that are part of the document.
    private func drawImage<S: PaintSink>(_ e: SVGElement, _ sink: inout S) {
        guard let r = e.value(N.href) else { return }
        let s = document.text.span
        guard let comma = r.first(where: { s[$0] == 0x2C }) else { return }
        var data: [UInt8] = [], bits: UInt32 = 0, n = 0
        for i in comma &+ 1..<r.upperBound {
            let c = s[i], v: UInt8
            switch c {
            case 0x41...0x5A: v = c &- 0x41
            case 0x61...0x7A: v = c &- 0x47
            case 0x30...0x39: v = c &+ 4
            case 0x2B: v = 62
            case 0x2F: v = 63
            default: continue
            }
            bits = bits &<< 6 | UInt32(v); n &+= 6
            if n >= 8 { n &-= 8; data.append(UInt8(truncatingIfNeeded: bits &>> UInt32(n))) }
        }
        guard let image = try? Bitmap(decoding: data.span) else { return }
        let w = length(e, N.width, viewport.x, Float(image.width)), h = length(e, N.height, viewport.y, Float(image.height))
        // Fitted into the box and centred, keeping its shape.
        let scale = min(w / Float(image.width), h / Float(image.height))
        sink.draw(image, AffineTransform2D(xx: scale, yx: 0, xy: 0, yy: scale, dx: length(e, N.x, viewport.x) + (w - scale * Float(image.width)) / 2,
                                           dy: length(e, N.y, viewport.y) + (h - scale * Float(image.height)) / 2))
    }
}

extension Path {
    /// A box around the shape itself, without control points that lie outside.
    func tightBounds() -> Rect2D {
        var flat = Flattener(tolerance: max(bounds().width, bounds().height, 1e-3) * 1e-4), r = Rect2D.empty
        draw(into: &flat)
        flat.finish()
        for c in flat.contours { for p in c.points { r.include(p) } }
        return r
    }
}

// MARK: - Fonts

/// The `SVG ` table of a font. Documents are read when a glyph needs them; the last few are kept.
struct SVGGlyphs: Sendable {
    private let face: FontFace
    private var documents: [(range: Range<Int>, document: SVGDocument)] = []

    init?(_ face: FontFace) {
        guard face.hasTable(.svg) else { return nil }
        self.face = face
    }

    func contains(_ glyph: UInt32) -> Bool { range(glyph) != nil }

    private func range(_ glyph: UInt32) -> Range<Int>? {
        guard let table = face.range(of: .svg) else { return nil }
        let b = FontBytes(face.data.span.bytes, end: table.upperBound), list = table.lowerBound &+ b.u32(table.lowerBound &+ 2)
        let i = partitionPoint(b.u16(list)) { b.u16(list &+ 4 &+ $0 &* 12) < Int(glyph) }, e = list &+ 2 &+ i &* 12
        guard i < b.u16(list), Int(glyph) >= b.u16(e) else { return nil }
        let start = list &+ b.u32(e &+ 4), n = b.u32(e &+ 8)
        return n > 0 && start &+ n <= table.upperBound ? start..<start &+ n : nil
    }

    /// Draws a glyph with y pointing up, as everything else in fonts. `false` if there is no picture of it.
    mutating func draw<S: PaintSink>(_ glyph: UInt32, palette: [RGBA], foreground: RGBA, scale: Float, into sink: inout S) -> Bool {
        guard let range = range(glyph) else { return false }
        let document: SVGDocument
        if let known = documents.first(where: { $0.range == range }) { document = known.document } else {
            var text = Array(face.data[range])
            if text.count > 18, text[0] == 0x1F, text[1] == 0x8B {
                guard let plain = try? Inflate.gzip(text.span) else { return false }
                text = plain
            }
            document = SVGDocument(text)
            if documents.count == 4 { documents.removeFirst() }
            documents.append((range, document))
        }
        guard let element = document.ids[Name("glyph\(glyph)")] else { return false }
        var painter = SVGPainter(document, palette: palette)
        painter.scale = scale
        sink.push(.scale(sx: 1, sy: -1))
        painter.draw(element, foreground: foreground, into: &sink)
        sink.popTransform()
        return true
    }

}
