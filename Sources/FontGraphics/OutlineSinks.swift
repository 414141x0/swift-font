// FontGraphics/OutlineSinks.swift
// Outlines of glyphs, drawn into anything that takes lines and curves.

import FontCore
import FontParser

/// Draws glyphs of any outline format into an `OutlineSink`.
public enum FontOutlineExtractor {
    /// For drawing more than a few glyphs, keep a `GlyphOutliner` and use the overload that takes one.
    public static func draw<S: OutlineSink>(
        glyph: GlyphID, in face: FontFace, variationCoords: [F2Dot14] = [], transform: AffineTransform2D = .identity, into sink: inout S
    ) {
        var outliner = GlyphOutliner(face, coordinates: variationCoords)
        draw(glyph: glyph, with: &outliner, transform: transform, into: &sink)
    }

    public static func draw<S: OutlineSink>(
        glyph: GlyphID, with outliner: inout GlyphOutliner, transform: AffineTransform2D = .identity, into sink: inout S
    ) {
        if transform == .identity { outliner.draw(glyph.rawValue, into: &sink); return }
        var transformed = TransformedSink(sink, transform: transform)
        outliner.draw(glyph.rawValue, into: &transformed)
        sink = transformed.target
    }
}
