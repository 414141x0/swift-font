// FontParser/FontMetrics.swift
// Font-wide measurements for laying out lines and drawing decorations.

import FontCore

/// Measurements that hold for a whole font at one design-space position, in font units with y up.
public struct FontMetrics: Equatable, BitwiseCopyable, Sendable {
    public var unitsPerEm: Float = 1000
    /// Above the baseline.
    public var ascender: Float = 0
    /// Below the baseline, so usually negative.
    public var descender: Float = 0
    /// Recommended extra space between lines.
    public var lineGap: Float = 0

    /// Top of the underline.
    public var underlinePosition: Float = -75
    public var underlineThickness: Float = 50
    /// Top of the line through struck-out text.
    public var strikeoutPosition: Float = 300
    public var strikeoutThickness: Float = 50

    public var xHeight: Float = 500
    public var capHeight: Float = 700

    public var superscriptSize: Float = 650
    public var superscriptOffset: Float = 350
    public var subscriptSize: Float = 650
    public var subscriptOffset: Float = 100

    /// Direction of an upright caret: (0, 1) for roman, leaning right for italic fonts.
    public var caretRise: Float = 1
    public var caretRun: Float = 0
    public var isFixedPitch = false

    public init(_ face: FontFace, coordinates: [F2Dot14] = []) {
        let b = face.bytes
        let hhea = face.offset(of: .hhea, atLeast: 36), os2 = face.offset(of: .os2, atLeast: 78), post = face.offset(of: .post, atLeast: 16), mvar = face.offset(of: .mvar, atLeast: 12)
        unitsPerEm = Float(face.unitsPerEm)
        let em = unitsPerEm
        let hasOutline = os2 != 0 && b.u16(os2) != 0xFFFF
        let newer = hasOutline && b.u16(os2) >= 2 && face.offset(of: .os2, atLeast: 96) != 0

        // MVAR records, sorted by tag.
        let store = mvar == 0 || coordinates.allSatisfy({ $0.rawValue == 0 }) ? 0 : b.u16(mvar &+ 10)
        let variations = store == 0 ? nil : ItemVariations(b, mvar &+ store, coordinates: coordinates)
        func varied(_ v: Int, _ tag: Tag) -> Float {
            guard let variations else { return Float(v) }
            let size = b.u16(mvar &+ 6)
            for i in 0..<b.u16(mvar &+ 8) {
                let r = mvar &+ 12 &+ i &* size
                if b.tag(r) == tag { return Float(v) + variations.delta(b, outer: b.u16(r &+ 4), inner: b.u16(r &+ 6)) }
            }
            return Float(v)
        }

        var up = 0, down = 0, gap = 0
        if hasOutline, b.u16(os2 &+ 62) & 0x80 != 0 {
            up = b.i16(os2 &+ 68); down = b.i16(os2 &+ 70); gap = b.i16(os2 &+ 72)
        } else if hhea != 0, b.i16(hhea &+ 4) != 0 || b.i16(hhea &+ 6) != 0 {
            up = b.i16(hhea &+ 4); down = b.i16(hhea &+ 6); gap = b.i16(hhea &+ 8)
        } else if hasOutline {
            up = b.i16(os2 &+ 68); down = b.i16(os2 &+ 70); gap = b.i16(os2 &+ 72)
            if up == 0, down == 0 { up = b.u16(os2 &+ 74); down = 0 &- b.u16(os2 &+ 76); gap = 0 }
        }
        if up == 0, down == 0 { up = Int(em * 0.8); down = Int(em * -0.2) }
        ascender = abs(varied(up, "hasc"))
        descender = -abs(varied(down, "hdsc"))
        lineGap = max(0, varied(gap, "hlgp"))

        underlinePosition = em * -0.075; underlineThickness = em * 0.05
        if post != 0, b.i16(post &+ 10) > 0 {
            underlinePosition = varied(b.i16(post &+ 8), "undo")
            underlineThickness = varied(b.i16(post &+ 10), "unds")
        }
        isFixedPitch = post != 0 && b.u32(post &+ 12) != 0

        // Fonts too old to say: measure the letters.
        func top(of scalar: UInt32) -> Float? {
            let glyph = CharacterMap(face)[scalar]
            if glyph == 0 { return nil }
            var outliner = GlyphOutliner(face, coordinates: coordinates)
            return outliner.bounds(of: glyph)?.yMax
        }
        let x = newer ? b.i16(os2 &+ 86) : 0, cap = newer ? b.i16(os2 &+ 88) : 0
        xHeight = x > 0 ? varied(x, "xhgt") : top(of: 0x78) ?? em * 0.5
        capHeight = cap > 0 ? varied(cap, "cpht") : top(of: 0x48) ?? em * 0.7

        strikeoutThickness = underlineThickness
        strikeoutPosition = xHeight * 0.5 + strikeoutThickness * 0.5
        superscriptSize = em * 0.65; superscriptOffset = em * 0.35
        subscriptSize = em * 0.65; subscriptOffset = em * 0.1
        if hasOutline {
            if b.i16(os2 &+ 26) > 0 {
                strikeoutThickness = varied(b.i16(os2 &+ 26), "strs")
                strikeoutPosition = varied(b.i16(os2 &+ 28), "stro")
            }
            if b.i16(os2 &+ 12) > 0 {
                subscriptSize = varied(b.i16(os2 &+ 12), "sbys"); subscriptOffset = varied(b.i16(os2 &+ 16), "sbyo")
            }
            if b.i16(os2 &+ 20) > 0 {
                superscriptSize = varied(b.i16(os2 &+ 20), "spys"); superscriptOffset = varied(b.i16(os2 &+ 24), "spyo")
            }
        }
        if hhea != 0, b.i16(hhea &+ 18) > 0 {
            caretRise = varied(b.i16(hhea &+ 18), "hcrs")
            caretRun = varied(b.i16(hhea &+ 20), "hcrn")
        }
    }
}
