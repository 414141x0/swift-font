// FontBuilding/ColorDesign.swift
// Glyphs in colour.

import FontCore
import FontParser

/// A colour of its own, or one from a palette.
public enum DesignColor: Hashable, Sendable {
    /// The colour of the text.
    case text
    case palette(Int)
    /// Goes to the end of all palettes.
    case color(ColorRGBA)
}

public struct ColorStop: Hashable, Sendable {
    public var offset: DesignNumber, color: DesignColor, opacity: DesignNumber
    public init(_ offset: DesignNumber, _ color: DesignColor, opacity: DesignNumber = 1) { self.offset = offset; self.color = color; self.opacity = opacity }
}

/// What a coloured glyph is painted with.
///
///     glyph.color = .layers([.glyph("face", .solid(.color(yellow))), .glyph("eyes", .solid(.text))])
public indirect enum ColorDesign: Hashable, Sendable {
    /// One on top of the other, the last one uppermost.
    case layers([ColorDesign])
    case solid(DesignColor, opacity: DesignNumber = 1)
    /// Colours change from the first point to the second. Lines of the same colour run from the first to the third, or at a right angle if it is `nil`.
    case linear(DesignPoint, DesignPoint, DesignPoint? = nil, stops: [ColorStop], extend: ColorExtendMode = .pad)
    case radial(DesignPoint, DesignNumber, DesignPoint, DesignNumber, stops: [ColorStop], extend: ColorExtendMode = .pad)
    /// Angles in degrees, counted against the clock.
    case sweep(DesignPoint, from: DesignNumber, to: DesignNumber, stops: [ColorStop], extend: ColorExtendMode = .pad)
    /// Fills a glyph's outline.
    case glyph(String, ColorDesign)
    /// What another coloured glyph is painted with.
    case colorGlyph(String)
    case translated(dx: DesignNumber, dy: DesignNumber, ColorDesign)
    case scaled(x: DesignNumber, y: DesignNumber, around: DesignPoint? = nil, ColorDesign)
    /// In degrees, against the clock.
    case rotated(DesignNumber, around: DesignPoint? = nil, ColorDesign)
    case skewed(x: DesignNumber, y: DesignNumber, around: DesignPoint? = nil, ColorDesign)
    case transformed(AffineTransform2D, ColorDesign)
    case composite(ColorDesign, ColorCompositeMode, onto: ColorDesign)
}
