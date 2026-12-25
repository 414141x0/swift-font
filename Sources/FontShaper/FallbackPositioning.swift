// FontShaper/FallbackPositioning.swift
// Reasonable placement for marks and spaces when the font has nothing to say about them.

import FontCore
import FontParser
import FontUnicode

@inline(__always) private func clamp(_ v: Int64) -> Int32 { Int32(clamping: v) }

extension ShapeBuffer {
    /// Turns script-specific combining classes into plain places around the base: 220 below, 230 above, and so on.
    mutating func recategorizeMarks() {
        for i in 0..<len where info[i].generalCategory == .nonSpacingMark {
            let c = info[i].combiningClass
            if c < 200 { info[i].combiningClass = Self.place(info[i].codepoint, c) }
        }
    }

    private static func place(_ u: UInt32, _ c: UInt8) -> UInt8 {
        if u & ~0xFF == 0xE00 {
            if c == 0 {
                switch u {
                case 0xE31, 0xE34...0xE37, 0xE47, 0xE4C...0xE4E: return 232
                case 0xEB1, 0xEB4...0xEB7, 0xEBB, 0xECC, 0xECD: return 230
                case 0xEBC: return 220
                default: return c
                }
            }
            if u == 0xE3A { return 222 }
        }
        switch c {
        // Hebrew points.
        case 22, 15, 16, 17, 23, 18, 19, 20, 24, 25: return 220
        case 13: return 214
        case 10: return 232
        case 11, 14: return 228
        case 26: return 230
        // Arabic and Syriac marks.
        case 28, 29, 31, 32, 27, 34, 35, 36: return 230
        case 30, 33: return 220
        // Thai, Lao, Tibetan.
        case 3: return 222
        case 107: return 232
        case 118, 129, 131: return 220
        case 122, 132: return 230
        default: return c
        }
    }

    mutating func positionMarksByFallback(_ font: borrowing ShapingFont, script: Script, target: Direction, adjustOffsets: Bool) {
        var start = 0
        while start < len {
            var end = start &+ 1
            while end < len, info[end].isUnicodeMark || info[end].isHidden || info[end].isDefaultIgnorable { end &+= 1 }
            if end &- start > 1 {
                var i = start
                while i < end {
                    if info[i].isUnicodeMark { i &+= 1; continue }
                    var j = i &+ 1
                    while j < end, info[j].isHidden || info[j].isDefaultIgnorable || info[j].isUnicodeMark { j &+= 1 }
                    positionMarks(i, j, font, script: script, target: target, adjustOffsets: adjustOffsets)
                    i = j
                }
            }
            start = end
        }
    }

    private mutating func positionMarks(
        _ base: Int, _ end: Int, _ font: borrowing ShapingFont, script: Script, target: Direction, adjustOffsets: Bool
    ) {
        unsafeToBreak(base, end)
        guard var box = font.extents(of: info[base].codepoint) else {
            for i in base &+ 1..<max(end, base &+ 1) where info[i].generalCategory == .nonSpacingMark {
                if adjustOffsets { pos[i].xOffset &-= pos[i].xAdvance; pos[i].yOffset &-= pos[i].yAdvance }
                pos[i].xAdvance = 0; pos[i].yAdvance = 0
            }
            return
        }
        box.yBearing &+= pos[base].yOffset
        // Center on the advance rather than the ink.
        box.xBearing = pos[base].xOffset
        box.width = font.horizontalAdvance(of: info[base].codepoint)

        let id = info[base].ligID, components = info[base].ligComponentCount
        let forward = direction.isForward
        var dx: Int32 = 0, dy: Int32 = 0
        if forward { dx = 0 &- pos[base].xAdvance; dy = 0 &- pos[base].yAdvance }
        let leftToRight = (target.isHorizontal ? target : script.horizontalDirection) == .leftToRight

        var part = box, stack = box
        var lastComponent = -1, lastClass: UInt8 = 255
        for i in base &+ 1..<max(end, base &+ 1) {
            let c = info[i].combiningClass
            if c == 0 {
                if forward { dx &-= pos[i].xAdvance; dy &-= pos[i].yAdvance } else { dx &+= pos[i].xAdvance; dy &+= pos[i].yAdvance }
                continue
            }
            if components > 1 {
                var k = info[i].ligComponent &- 1
                if id == 0 || id != info[i].ligID || k >= components { k = components &- 1 }
                if k != lastComponent {
                    lastComponent = k
                    lastClass = 255
                    part = box
                    let slot = leftToRight ? k : components &- 1 &- k
                    part.xBearing = clamp(Int64(part.xBearing) + Int64(slot) * Int64(part.width) / Int64(components))
                    part.width /= Int32(components)
                }
            }
            if c != lastClass { lastClass = c; stack = part }
            placeMark(i, c, &stack, font)
            pos[i].xAdvance = 0; pos[i].yAdvance = 0
            pos[i].xOffset &+= dx; pos[i].yOffset &+= dy
        }
    }

    /// Puts a mark next to `box` and grows the box around it.
    private mutating func placeMark(_ i: Int, _ c: UInt8, _ box: inout GlyphExtents, _ font: borrowing ShapingFont) {
        guard let mark = font.extents(of: info[i].codepoint) else { return }
        let gap = font.yScale / 16
        let left = Int64(box.xBearing) - Int64(mark.xBearing), room = Int64(box.width) - Int64(mark.width)
        let x: Int64 = switch c {
        // Double marks span the join with the next letter.
        case 233 where direction == .leftToRight, 234 where direction == .leftToRight: left + Int64(box.width) - Int64(mark.width / 2)
        case 233 where direction == .rightToLeft, 234 where direction == .rightToLeft: left - Int64(mark.width / 2)
        case 200, 218, 228: left
        case 216, 222, 232: left + room
        default: left + room / 2
        }
        var y: Int32 = 0
        switch c {
        case 233, 218, 220, 222, 200, 202:
            if c != 200, c != 202 { box.height &-= gap }
            y = clamp(Int64(box.yBearing) + Int64(box.height) - Int64(mark.yBearing))
            // Never move a mark below further up than the font has it.
            if (gap > 0) == (y > 0) { box.height &-= y; y = 0 }
            box.height &+= mark.height
        case 234, 228, 230, 232, 214, 216:
            if c != 214, c != 216 { box.yBearing &+= gap; box.height &-= gap }
            y = clamp(Int64(box.yBearing) - Int64(mark.yBearing) - Int64(mark.height))
            // Don't shift down marks above too much.
            if (gap > 0) != (y > 0) {
                let correction = 0 &- y / 2
                box.yBearing &+= correction; box.height &-= correction
                y &+= correction
            }
            box.yBearing &-= mark.height; box.height &+= mark.height
        default: break
        }
        pos[i].xOffset = clamp(x)
        pos[i].yOffset = y
    }

    /// Widths of Unicode spaces that are shown with the ordinary space glyph.
    mutating func setSpaceWidths(_ font: borrowing ShapingFont, _ map: borrowing CharacterMap.View) {
        let horizontal = direction.isHorizontal
        let em = horizontal ? Int64(font.xScale) : Int64(font.yScale)
        func set(_ b: inout ShapeBuffer, _ i: Int, _ v: Int64) {
            if horizontal { b.pos[i].xAdvance = Int32(truncatingIfNeeded: v) } else { b.pos[i].yAdvance = Int32(truncatingIfNeeded: -v) }
        }
        func advance(_ g: UInt32) -> Int64 { horizontal ? Int64(font.horizontalAdvance(of: g)) : -Int64(font.verticalAdvance(of: g)) }
        for i in 0..<len where info[i].isUnicodeSpace && !info[i].isLigated {
            if invisibleGlyph != 0, info[i].codepoint == invisibleGlyph { set(&self, i, em / 4) }
            let kind = info[i].spaceKind
            switch kind {
            case .none, .space: break
            case .em, .em2, .em3, .em4, .em5, .em6, .em16:
                let n = Int64(kind.rawValue)
                set(&self, i, (em + n / 2) / n)
            case .em4of18: set(&self, i, em * 4 / 18)
            case .figure:
                for u in UInt32(0x30)...0x39 where map.has(u) { set(&self, i, advance(map.glyph(u))); break }
            case .punctuation:
                let g = map.has(0x2E) ? map.glyph(0x2E) : map.glyph(0x2C)
                if g != 0 { set(&self, i, advance(g)) }
            case .narrow:
                if horizontal { pos[i].xAdvance /= 2 } else { pos[i].yAdvance /= 2 }
            }
        }
    }
}
