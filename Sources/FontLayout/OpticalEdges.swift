// FontLayout/OpticalEdges.swift
// Lines that look straight at their ends, and not only measure so.

import FontCore
import FontParser
import FontShaper

/// What may stand a little outside of the lines, so that their ends look straight.
///
/// Every letter has some room on its sides, which grows with its size: a large heading looks indented over the text below it. Round and pointed letters look
/// indented even when their ink begins where that of others does. And a quote at the start of a line leaves a hole in the edge.
public struct OpticalEdges: OptionSet, Hashable, BitwiseCopyable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Lines begin and end with the ink of their letters, and round and pointed ones reach a little farther. How far follows from the shape of the glyph,
    /// so that no font has to say anything about it.
    public static let letters = OpticalEdges(rawValue: 1)
    /// Quotes, full stops, commas and hyphens stand outside.
    public static let punctuation = OpticalEdges(rawValue: 2)
    public static let all: OpticalEdges = [.letters, .punctuation]
}

/// How far a glyph may stand outside, in font units.
struct GlyphHang: BitwiseCopyable, Sendable {
    var left: Float = 0, right: Float = 0
}
struct HangKey: Hashable { var font: ObjectIdentifier, glyph: UInt32 }

/// Where the ink of a glyph begins and ends at different heights.
private struct EdgeProfile: OutlineSink {
    static let bands = 24
    let bottom: Float, step: Float
    var left = InlineArray<24, Float>(repeating: .infinity), right = InlineArray<24, Float>(repeating: -.infinity)
    private var at = Point2D(x: 0, y: 0), start = Point2D(x: 0, y: 0)

    init(from bottom: Float, to top: Float) { self.bottom = bottom; step = max(top - bottom, 1) / Float(Self.bands) }

    mutating func moveTo(_ p: Point2D) { at = p; start = p }
    mutating func lineTo(_ p: Point2D) {
        let a = at.y < p.y ? at : p, b = at.y < p.y ? p : at
        at = p
        if a.y == b.y { return }
        // The middles of the bands between both.
        var i = max(Int(((a.y - bottom) / step - 0.5).rounded(.up)), 0)
        while i < Self.bands {
            let y = bottom + (Float(i) + 0.5) * step
            if y > b.y { return }
            let x = a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
            left[i] = min(left[i], x); right[i] = max(right[i], x)
            i &+= 1
        }
    }
    mutating func quadTo(control c: Point2D, to e: Point2D) {
        let s = at
        for k in 1...8 {
            let t = Float(k) / 8, u = 1 - t
            lineTo(Point2D(x: u * u * s.x + 2 * u * t * c.x + t * t * e.x, y: u * u * s.y + 2 * u * t * c.y + t * t * e.y))
        }
    }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to e: Point2D) {
        let s = at
        for k in 1...8 {
            let t = Float(k) / 8, u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            lineTo(Point2D(x: a * s.x + b * c1.x + c * c2.x + d * e.x, y: a * s.y + b * c1.y + c * c2.y + d * e.y))
        }
    }
    mutating func close() { lineTo(start) }

    /// How far to move the glyph so that both of its sides look like those of an upright stem: up to its ink, and farther the less of it stands there.
    func hang(advance: Float, em: Float) -> GlyphHang {
        var from = Float.infinity, to = -Float.infinity
        for i in 0..<Self.bands { from = min(from, left[i]); to = max(to, right[i]) }
        guard from < to else { return GlyphHang() }
        // Ink that is farther away than this isn't seen as the side any more.
        let deep = em * 0.08
        var missingLeft: Float = 0, missingRight: Float = 0
        for i in 0..<Self.bands { missingLeft += min(left[i] - from, deep); missingRight += min(to - right[i], deep) }
        let share = 0.35 / Float(Self.bands)
        return GlyphHang(left: from + missingLeft * share, right: advance - to + missingRight * share)
    }
}

extension TextShaper {
    /// How far a glyph may stand outside.
    mutating func hang(of glyph: UInt32, _ font: TextFont) -> GlyphHang {
        let key = HangKey(font: ObjectIdentifier(font), glyph: glyph)
        if let known = hangs[key] { return known }
        var profile = EdgeProfile(from: 0, to: font.metrics.capHeight), outliner = GlyphOutliner(font.shaping.face.font, coordinates: font.shaping.coordinates)
        let isDrawn = !font.hasColor && outliner.draw(glyph, into: &profile)
        let new = isDrawn ? profile.hang(advance: Float(font.shaping.horizontalAdvance(of: glyph)), em: font.metrics.unitsPerEm) : GlyphHang()
        // The fonts may be gone, and others may be where they were.
        if hangs.count > 1024 { hangs.removeAll() }
        hangs[key] = new
        return new
    }
}

extension Paragraph {
    /// The part of itself by which a character stands outside, if it may.
    private static func hangingPart(_ c: UInt32) -> Float {
        switch c {
        case 0x22, 0x27, 0xAB, 0xBB, 0x2018...0x201F, 0x2039, 0x203A: return 1
        case 0x2C, 0x2E, 0x2D, 0xAD, 0x2010, 0x2011, 0x060C, 0x06D4: return 1
        case 0x3A, 0x3B, 0x2013, 0x061B, 0x2026: return 0.5
        default: return 0
        }
    }
    /// How far a line may stand outside at its left and its right, in points.
    func hang(of line: TextLine, _ fragments: [LineFragment], _ edges: OpticalEdges, _ shaper: inout TextShaper) -> (left: Float, right: Float) {
        func side(isLeft: Bool) -> Float {
            // What stands outside altogether, and then the letter at the edge. A full stop and a quote can both stand there, but not more.
            var outside: Float = 0, signs = 0
            for f in isLeft ? fragments : fragments.reversed() {
                guard f.kind == .text || f.kind == .hyphen else { return outside }
                let item = items[f.item]
                var g = isLeft ? f.glyphs.lowerBound : f.glyphs.upperBound &- 1
                while f.glyphs.contains(g) {
                    let c = min(glyphs.cluster(g), max(text.count &- 1, 0)), glyph = glyphs[g]
                    g &+= isLeft ? 1 : -1
                    if f.kind == .text, c >= line.visibleEnd || Self.isTrimmed(text[c]) { continue }
                    let part = f.kind == .hyphen ? 1 : Self.hangingPart(text[c])
                    if part > 0, signs < 2, edges.contains(.punctuation) {
                        outside += glyph.advance * part
                        if part < 1 { return outside }
                        signs &+= 1
                        continue
                    }
                    guard part == 0, edges.contains(.letters), item.gravity == .south, !FontCascade.isCell(text[c]) else { return outside }
                    let own = shaper.hang(of: glyph.id, fonts[item.font])
                    return outside + (isLeft ? own.left : own.right) * item.scale
                }
            }
            return outside
        }
        return (side(isLeft: true), side(isLeft: false))
    }
}
