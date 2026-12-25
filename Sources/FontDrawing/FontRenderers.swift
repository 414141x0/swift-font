// FontDrawing/FontRenderers.swift

import FontCore
import FontGraphics
import FontLayout
import FontParser
import FontShaper

/// One renderer for each font that has been used lately.
package struct FontRenderers: ~Copyable {
    private struct Slot { var font: TextFont?, number: Int, lastUse: Int }
    private var slots: [Slot] = [], free: [Int] = []
    private var places: [ObjectIdentifier: Int] = [:]
    private var renderers = UniqueArray<GlyphRenderer>()
    private var last = -1, frame = 0

    package init() {}
    package var count: Int { places.count }

    /// A small number that stands for the font. No other font gets it when this one has been forgotten.
    package mutating func number(of font: TextFont) -> Int {
        // Text rarely changes its font from one glyph to the next.
        if last >= 0, slots[last].font === font { return slots[last].number }
        if let i = places[ObjectIdentifier(font)] { last = i; slots[i].lastUse = frame; return slots[i].number }
        var r = GlyphRenderer(font.shaping.face.font, coordinates: font.shaping.coordinates)
        r.boldness = Point2D(x: font.shaping.style.boldX, y: font.shaping.style.boldY)
        r.slant = font.shaping.style.slant
        if let i = free.popLast() {
            renderers[i] = r
            // The lower half is the place, and the upper half counts who had it.
            slots[i] = Slot(font: font, number: (slots[i].number &+ 1 &<< 16) & 0x7FFF_FFFF, lastUse: frame)
            last = i
        } else {
            last = slots.count
            precondition(last < 1 << 16, "too many fonts in one frame")
            renderers.append(r)
            slots.append(Slot(font: font, number: last, lastUse: frame))
        }
        places[ObjectIdentifier(font)] = last
        return slots[last].number
    }

    /// Forgets fonts that haven't been used for a while, if there are many: an animated axis makes a new one for each frame.
    /// - Parameter body: Gets their numbers.
    package mutating func nextFrame(_ body: (Int) -> Void = { _ in }) {
        frame &+= 1; last = -1
        if places.count <= 64 || frame & 15 != 0 { return }
        for i in slots.indices {
            guard slots[i].lastUse &+ 60 < frame, let font = slots[i].font else { continue }
            places[ObjectIdentifier(font)] = nil
            slots[i].font = nil
            free.append(i)
            body(slots[i].number)
        }
    }

    package mutating func with<R>(_ number: Int, _ body: (inout GlyphRenderer) -> R) -> R { body(&renderers[number & 0xFFFF]) }
}
