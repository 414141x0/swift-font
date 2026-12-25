// FontText/Shaping.swift
// From a string to positioned glyphs in one call.

import FontCore
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

/// Glyphs that show a piece of text, from left to right or top to bottom.
public struct ShapedText: Equatable, Sendable {
    public struct Glyph: Equatable, BitwiseCopyable, Sendable {
        public var id: GlyphID
        /// Where the characters start that it stands for, as an offset into the text. Glyphs that belong together share one.
        public var textOffset: Int
        /// How far it moves the pen, in points.
        public var advance: Point2D
        /// Where it goes, relative to the pen.
        public var offset: Point2D
        /// Whether the text can be cut before this glyph and both parts still look the same. If not, shape them anew.
        public var isSafeToBreak: Bool
    }
    public var glyphs: [Glyph]
    public var direction: Direction
    public var script: Script

    /// How far all glyphs together move the pen.
    public var advance: Point2D { glyphs.reduce(.zero) { Point2D(x: $0.x + $1.advance.x, y: $0.y + $1.advance.y) } }

    /// Calls `body` with each glyph and its place, if the text starts at `origin`.
    public func forEachGlyph(from origin: Point2D = .zero, _ body: (GlyphID, Point2D) -> Void) {
        var pen = origin
        for g in glyphs {
            body(g.id, Point2D(x: pen.x + g.offset.x, y: pen.y + g.offset.y))
            pen = Point2D(x: pen.x + g.advance.x, y: pen.y + g.advance.y)
        }
    }
}

extension Font {
    /// Turns text of one script and direction into glyphs of this font.
    ///
    ///     let run = font.shape("Hello, AV!", features: ["-liga", "ss01"])
    ///     run.advance.x
    ///
    /// What isn't given is guessed from the text. For text that mixes directions, or that needs other fonts too, use `Line`;
    /// for paragraphs, `Typesetter` or `TextLayout`. The `features` are added to the font's own; their ranges are UTF-8 offsets.
    public func shape(_ text: String, features: [FontFeature] = [], direction: Direction? = nil, script: Script? = nil, language: LanguageTag = .none) -> ShapedText {
        var buffer = ShapeBuffer(capacity: text.utf8.count)
        return shape(text, features: features, direction: direction, script: script, language: language, with: &buffer)
    }

    /// The same for many texts in a row. The buffer remembers how to shape for the last few fonts, scripts and settings.
    public func shape(_ text: String, features: [FontFeature] = [], direction: Direction? = nil, script: Script? = nil, language: LanguageTag = .none,
                      with buffer: inout ShapeBuffer) -> ShapedText {
        buffer.clear()
        var i = 0
        for u in text.unicodeScalars {
            buffer.add(scalar: u.value, cluster: UInt32(truncatingIfNeeded: i))
            i &+= UTF8.width(u)
        }
        return finish(&buffer, features, direction, script, language)
    }

    /// Shapes a part of a longer text, whose letters may join those around it. Offsets are in UTF-16 units of the whole text.
    public func shape(utf16 text: [UInt16], range: Range<Int>? = nil, features: [FontFeature] = [], direction: Direction? = nil, script: Script? = nil,
                      language: LanguageTag = .none) -> ShapedText {
        let range = range ?? 0..<text.count
        precondition(range.lowerBound >= 0 && range.upperBound <= text.count, "The range is outside of the text.")
        /// The character at `i`, and how long it is.
        func scalar(_ i: Int, before end: Int) -> (UInt32, Int) {
            let a = UInt32(text[i])
            guard a &- 0xD800 < 0x400, i &+ 1 < end, UInt32(text[i &+ 1]) &- 0xDC00 < 0x400 else { return (a, 1) }
            return ((a &- 0xD800) &<< 10 &+ UInt32(text[i &+ 1]) &- 0xDC00 &+ 0x10000, 2)
        }
        var buffer = ShapeBuffer(capacity: range.count), before: [UInt32] = [], after: [UInt32] = []
        var i = range.lowerBound
        while i > 0, before.count < 5 {
            i &-= 1
            if i > 0, text[i] &- 0xDC00 < 0x400, text[i &- 1] &- 0xD800 < 0x400 { i &-= 1 }
            before.append(scalar(i, before: range.lowerBound).0)
        }
        i = range.lowerBound
        while i < range.upperBound {
            let (c, n) = scalar(i, before: range.upperBound)
            buffer.add(scalar: c, cluster: UInt32(truncatingIfNeeded: i))
            i &+= n
        }
        while i < text.count, after.count < 5 {
            let (c, n) = scalar(i, before: text.count)
            after.append(c)
            i &+= n
        }
        buffer.setContext(before: before.span, after: after.span)
        return finish(&buffer, features, direction, script, language)
    }

    private func finish(_ buffer: inout ShapeBuffer, _ features: [FontFeature], _ direction: Direction?, _ script: Script?, _ language: LanguageTag) -> ShapedText {
        buffer.direction = direction ?? .invalid; buffer.script = script ?? .unknown; buffer.language = language
        buffer.shape(with: face.shaping, features: self.features + features)
        func scaled(_ x: Int32, _ y: Int32) -> Point2D {
            let x = Float(x) * scale, y = Float(y) * scale
            return matrix == .identity ? Point2D(x: x, y: y) : Point2D(x: matrix.xx * x + matrix.xy * y, y: matrix.yx * x + matrix.yy * y)
        }
        var out: [ShapedText.Glyph] = []
        out.reserveCapacity(buffer.count)
        let infos = buffer.infos, positions = buffer.positions
        for i in infos.indices {
            let g = infos[i], p = positions[i]
            out.append(.init(id: g.glyphID, textOffset: Int(g.cluster), advance: scaled(p.xAdvance, p.yAdvance), offset: scaled(p.xOffset, p.yOffset),
                             isSafeToBreak: !g.flags.contains(.unsafeToBreak)))
        }
        return ShapedText(glyphs: out, direction: buffer.direction, script: buffer.script)
    }

    /// The outlines of all glyphs, in points with y up, for a text that starts at `origin`.
    public func path(of text: ShapedText, from origin: Point2D = .zero) -> Path {
        var all = Path()
        text.forEachGlyph(from: origin) { id, p in path(of: id)?.draw(into: &all, AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: 1, dx: p.x, dy: p.y)) }
        return all
    }

    // MARK: - Axes by name

    /// A font from a file's bytes, somewhere on its axes: `variation: [.wght: 650]`.
    public init(data: [UInt8], index: Int = 0, size: Float = 12, variation: KeyValuePairs<Tag, Float>) throws(FontError) {
        try self.init(data: data, index: index, size: size, variation: variation.map { FontAxisSetting(tag: $0.key, value: $0.value) })
    }
    /// The same font elsewhere on its axes: `font.withVariation([.wght: 650])`.
    public func withVariation(_ variation: KeyValuePairs<Tag, Float>) -> Font {
        withVariation(variation.map { FontAxisSetting(tag: $0.key, value: $0.value) })
    }
}

extension TextStyle {
    /// Text in this font, with its size, features and fallbacks.
    public init(_ font: Font, tag: Int = 0) {
        self.init(font.cascade, size: font.size, tag: tag)
        features = font.features
    }
}
