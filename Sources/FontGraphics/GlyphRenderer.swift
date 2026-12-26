// FontGraphics/GlyphRenderer.swift
// Draws any glyph, whichever way its font describes it.

import FontCore
import FontHinting
import FontParser
import ImageCodecs

/// Whether outlines are fitted to rows of pixels, which makes small text sharper on screens with few pixels.
/// Horizontal positions never change, so glyphs can still be anywhere within a pixel and lines keep their length.
public enum GlyphFitting: UInt8, Equatable, Hashable, Sendable {
    case none
    /// By looking at the font's letters.
    case automatic
    /// By the font's own programs if it has some and wants them used at that size, or else automatically.
    case font
}

/// A glyph as pixels.
public struct GlyphImage: Equatable, Sendable {
    public enum Pixels: Equatable, Sendable {
        /// Coverage, to be filled with the text's colour.
        case mask([UInt8])
        /// Four bytes a pixel: red, green, blue and opacity, multiplied by the opacity.
        case color([UInt8])
    }
    /// Where the pixels go. (0, 0) is the pixel to the lower right of the glyph's origin, and rows count downwards.
    public var rect: PixelRect
    public var pixels: Pixels
    public static let empty = GlyphImage(rect: .zero, pixels: .mask([]))
    public init(rect: PixelRect, pixels: Pixels) { self.rect = rect; self.pixels = pixels }
}

/// Draws the glyphs of a font at one position in design space. It owns working memory, so keep one around.
public struct GlyphRenderer: ~Copyable {
    public enum Format: Sendable { case outline, colorOutline, svg, bitmap }

    public let face: FontFace
    public let unitsPerEm: Float
    private var outliner: GlyphOutliner
    private var colors: ColorOutlines?
    private var pictures: SVGGlyphs?
    /// The font's colours, which you may change before drawing.
    public var palette: [RGBA] { didSet { colors = colors.map { var c = $0; c.palette = palette; return c } } }
    private let strikes: BitmapStrikes?
    private var builder = CoverageBuilder()
    private var path = Path()
    private var recent = RecentEdges(), placed: [OutlinePoint] = []
    private let coordinates: [F2Dot14]
    /// Nothing but outlines, made of points.
    private let isPlain: Bool, hasPoints: Bool
    private var autoHinter: AutoHinter?
    private var programs: GlyphHinter?
    private var programsSize: Float = 0

    /// Taken instead of the usual one if a glyph has it.
    public var preferredFormat: Format?
    /// Extra thickness of plain glyphs, in ems.
    public var boldness = Point2D.zero
    /// How far the top leans over, as a fraction of the height.
    public var slant: Float = 0
    /// Only plain glyphs that are upright and as heavy as the font made them can be fitted.
    public var fitting = GlyphFitting.none

    public init(_ face: FontFace, coordinates: [F2Dot14] = [], palette: Int = 0) {
        self.face = face
        unitsPerEm = Float(face.unitsPerEm)
        outliner = GlyphOutliner(face, coordinates: coordinates)
        self.coordinates = coordinates
        self.palette = ColorOutlines.palette(of: face, palette)
        colors = ColorOutlines(face, coordinates: coordinates, palette: self.palette)
        pictures = SVGGlyphs(face)
        strikes = BitmapStrikes(face)
        isPlain = colors == nil && pictures == nil && strikes == nil
        hasPoints = outliner.source.hasTrueTypeOutlines
    }

    /// Which of a glyph's descriptions will be drawn. Fonts may have several.
    public func format(of glyph: UInt32) -> Format {
        if isPlain { return .outline }
        func has(_ f: Format) -> Bool {
            switch f {
            case .outline: true
            case .colorOutline: colors?.contains(glyph) ?? false
            case .svg: pictures?.contains(glyph) ?? false
            case .bitmap: strikes?.bitmap(for: glyph, in: face) != nil
            }
        }
        if let preferredFormat, has(preferredFormat) { return preferredFormat }
        for f in [Format.colorOutline, .svg, .bitmap] where has(f) { return f }
        return .outline
    }

    /// The outline, in font units with y pointing up, made bolder and slanted if so wished.
    public mutating func outline(of glyph: UInt32) -> Path {
        path.removeAll()
        outliner.draw(glyph, into: &path)
        if boldness != .zero { path.embolden(x: boldness.x * unitsPerEm, y: boldness.y * unitsPerEm) }
        if slant != 0 {
            var slanted = Path()
            path.draw(into: &slanted, AffineTransform2D(xx: 1, yx: 0, xy: slant, yy: 1, dx: 0, dy: 0))
            return slanted
        }
        return path
    }

    /// Draws a glyph in font units, with y pointing up. `ppem` is how big it will be, to choose among pictures.
    public mutating func draw<S: PaintSink>(_ glyph: UInt32, foreground: RGBA = [0, 0, 0, 1], ppem: Float = 0, into sink: inout S) {
        switch format(of: glyph) {
        case .colorOutline:
            colors?.foreground = foreground
            if let colors, colors.draw(glyph, with: &outliner, into: &sink) { return }
        case .bitmap:
            if let strikes, let b = strikes.bitmap(for: glyph, ppem: Int(ppem.rounded(.up)), in: face),
               let image = try? Bitmap(decoding: face.part(b.data).span) {
                let sx = unitsPerEm / Float(b.xPPEM), sy = unitsPerEm / Float(b.yPPEM)
                let left = Float(b.isMirrored ? b.left &+ image.width : b.left)
                sink.draw(image, AffineTransform2D(xx: b.isMirrored ? -sx : sx, yx: 0, xy: 0, yy: -sy, dx: left * sx, dy: Float(b.top) * sy - strikes.lowering * unitsPerEm))
                return
            }
        case .svg:
            if pictures?.draw(glyph, palette: palette, foreground: foreground,
                              scale: (ppem > 0 ? ppem : 1000) / unitsPerEm, into: &sink) == true { return }
        case .outline: break
        }
        let shape = outline(of: glyph)
        if !shape.isEmpty { sink.fill(shape, .nonZero, .color(foreground)) }
    }

    /// A glyph's pixels. `offset` moves it by parts of a pixel, right and down.
    public mutating func image(of glyph: UInt32, ppem: Float, offset: Point2D = .zero, foreground: RGBA = [0, 0, 0, 1]) -> GlyphImage {
        let scale = ppem / unitsPerEm
        if fitting != .none, boldness == .zero, slant == 0, ppem > 0, ppem < 200, format(of: glyph) == .outline {
            return fittedImage(of: glyph, ppem: ppem, offset: offset)
        }
        return image(of: glyph, AffineTransform2D(xx: scale, yx: 0, xy: 0, yy: -scale, dx: offset.x, dy: offset.y), ppem: ppem, foreground: foreground)
    }

    private mutating func fittedImage(of glyph: UInt32, ppem: Float, offset: Point2D) -> GlyphImage {
        path.removeAll()
        if fitting == .font, programsSize != ppem {
            programsSize = ppem
            programs = GlyphHinter(outliner.source, ppem: ppem, style: .smooth)
            if programs?.isRecommended == false { programs = nil }
        }
        if fitting == .font, programs != nil {
            programs?.draw(glyph, into: &path)
        } else {
            if autoHinter == nil { autoHinter = AutoHinter(face, coordinates: coordinates) }
            autoHinter?.draw(glyph, ppem: ppem, into: &path)
        }
        let t = AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: offset.x, dy: offset.y), rect = PixelRect(around: path.bounds(t))
        guard !rect.isEmpty, max(rect.width, rect.height) < 1 << 16, rect.width &* rect.height < 1 << 26 else { return .empty }
        builder.begin(rect, isInside: true)
        builder.draw(path, t)
        return GlyphImage(rect: rect, pixels: .mask(builder.finish().pixels))
    }

    /// Moves points to where they will be drawn, and finds the pixels they need.
    private static func place(_ points: Span<OutlinePoint>, _ placed: inout [OutlinePoint], _ t: AffineTransform2D) -> PixelRect {
        if placed.count < points.count { placed.append(contentsOf: repeatElement(OutlinePoint(x: 0, y: 0), count: points.count &- placed.count)) }
        var placed = placed.mutableSpan
        var low = SIMD2<Float>(repeating: .infinity), high = -low
        let across = SIMD2(t.xx, t.yx), up = SIMD2(t.xy, t.yy), offset = SIMD2(t.dx, t.dy)
        var check = SIMD2<Float>.zero
        for i in points.indices {
            let v = across * points[i].x + up * points[i].y + offset
            check += v * 0
            placed[i] = OutlinePoint(x: v.x, y: v.y, isOnCurve: points[i].isOnCurve, endsContour: points[i].endsContour)
            low.replace(with: v, where: v .< low); high.replace(with: v, where: v .> high)
        }
        // Anything infinite or undefined ends up here.
        if check != .zero { return .zero }
        return PixelRect(around: Rect2D(minX: low.x, minY: low.y, maxX: high.x, maxY: high.y))
    }

    @inline(never)
    private mutating func remember(_ glyph: UInt32) -> EdgeList? {
        if !outliner.load(glyph) { outliner.points.removeAll(keepingCapacity: true) }
        return recent.add(glyph, outliner.points.span)
    }

    /// A glyph's pixels after any transform from font units to pixels with y pointing down.
    public mutating func image(of glyph: UInt32, _ transform: AffineTransform2D, ppem: Float, foreground: RGBA = [0, 0, 0, 1]) -> GlyphImage {
        // Asking for the format copies the renderer, so most fonts don't.
        if isPlain || format(of: glyph) == .outline {
            if boldness == .zero, slant == 0, hasPoints {
                // Upright, as nearly all text is.
                if transform.xy == 0, transform.yx == 0, transform.yy < 0, let e = recent.find(glyph) ?? remember(glyph) {
                    let rect = e.rect(transform)
                    guard !rect.isEmpty, max(rect.width, rect.height) < 1 << 16, rect.width &* rect.height < 1 << 26 else { return .empty }
                    builder.begin(rect, isInside: true)
                    builder.draw(e, recent.records.span.extracting(e.range), transform)
                    return GlyphImage(rect: rect, pixels: .mask(builder.finish().pixels))
                }
                guard outliner.load(glyph) else { return .empty }
                let rect = Self.place(outliner.points.span, &placed, transform), count = outliner.points.count
                guard !rect.isEmpty, max(rect.width, rect.height) < 1 << 16, rect.width &* rect.height < 1 << 26 else { return .empty }
                builder.begin(rect, isInside: true)
                builder.draw(placed.span.extracting(0..<count))
                return GlyphImage(rect: rect, pixels: .mask(builder.finish().pixels))
            }
            let shape = outline(of: glyph), rect = PixelRect(around: shape.bounds(transform))
            guard !rect.isEmpty, max(rect.width, rect.height) < 1 << 16, rect.width &* rect.height < 1 << 26 else { return .empty }
            builder.begin(rect, isInside: true)
            builder.draw(shape, transform)
            return GlyphImage(rect: rect, pixels: .mask(builder.finish().pixels))
        }
        var extent = PaintBounds(transform)
        draw(glyph, foreground: foreground, ppem: ppem, into: &extent)
        let rect = PixelRect(around: extent.bounds)
        guard !rect.isEmpty, max(rect.width, rect.height) < 1 << 16, rect.width &* rect.height < 1 << 24 else { return .empty }
        var canvas = Canvas(rect, transform: transform)
        draw(glyph, foreground: foreground, ppem: ppem, into: &canvas)
        return GlyphImage(rect: rect, pixels: .color(canvas.bitmap().pixels))
    }
}
