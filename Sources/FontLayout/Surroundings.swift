// FontLayout/Surroundings.swift
// What is there besides the letters: paragraphs as boxes, characters that can't be seen, and characters that no font has.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// Kinds of characters that leave no mark.
public struct InvisibleCharacters: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Spaces and tabs.
    public static let spaces = InvisibleCharacters(rawValue: 1)
    public static let lineBreaks = InvisibleCharacters(rawValue: 2)
    /// Joiners, directional marks, soft hyphens and the like.
    public static let ignorables = InvisibleCharacters(rawValue: 4)
    public static let all: InvisibleCharacters = [.spaces, .lineBreaks, .ignorables]
}

/// A character that can't be seen, with what could be shown for it.
public struct InvisibleMark: Sendable {
    public let scalar: UInt32
    public let kind: InvisibleCharacters
    /// Where the character is. Ignorables take no room.
    public let frame: LayoutRect
    public let textOffset: Int
    /// `·` for a space, `→` for a tab, `↵` for a line break, and short names such as `ZWJ` for the others.
    public var symbol: String {
        switch scalar {
        case 0x20: return "·"
        case 9: return "→"
        case 0xA0, 0x202F: return "°"
        case 0x0A, 0x0D, 0x85, 0x0B, 0x0C, 0x2028: return "↵"
        case 0x2029: return "¶"
        default: break
        }
        let names: [(UInt32, String)] = [
            (0xAD, "SHY"), (0x34F, "CGJ"), (0x61C, "ALM"), (0x115F, "HCF"), (0x1160, "HJF"), (0x180E, "MVS"), (0x200B, "ZWS"), (0x200C, "ZWNJ"), (0x200D, "ZWJ"), (0x200E, "LRM"), (0x200F, "RLM"),
            (0x202A, "LRE"), (0x202B, "RLE"), (0x202C, "PDF"), (0x202D, "LRO"), (0x202E, "RLO"), (0x2060, "WJ"), (0x2061, "FA"), (0x2062, "IT"), (0x2063, "IS"), (0x2064, "IP"),
            (0x2066, "LRI"), (0x2067, "RLI"), (0x2068, "FSI"), (0x2069, "PDI"), (0xFEFF, "BOM"),
        ]
        for (c, name) in names where c == scalar { return name }
        if kind == .spaces { return "·" }
        if 0xFE00...0xFE0F ~= scalar { return "VS\(scalar &- 0xFDFF)" }
        return String(scalar, radix: 16, uppercase: true)
    }
}

/// Which measurements of text to go by when putting it next to something.
public enum VerticalEdges: UInt8, Sendable {
    /// All the room that the lines take.
    case lines
    /// From the top of capital letters in the first line to the baseline of the last, which looks centred in buttons.
    case capitals
}

public enum VerticalAlignment: UInt8, Sendable { case top, center, bottom }

extension TextLayout {
    /// Characters of part of the text that can't be seen, from line to line. They are found without laying out the text differently.
    public func invisibles(_ kinds: InvisibleCharacters = .all, in range: Range<Int>? = nil) -> [InvisibleMark] {
        var out: [InvisibleMark] = []
        for line in lines[(range.map { max(0, line(at: TextPosition($0.lowerBound)) &- 1) } ?? 0)...] {
            if let range, line.range.lowerBound > range.upperBound { break }
            let p = paragraphs[line.paragraph].whole
            var found: Set<Int> = []
            func add(_ i: Int, _ x: Double, _ width: Double) {
                let c = p.text[i], at = p.offsets[i]
                if let range, !range.contains(at) { return }
                let kind: InvisibleCharacters = c == 9 || ShapingProperties(c).generalCategory == .spaceSeparator ? .spaces : Paragraph.isControl(c) ? .lineBreaks : ShapingProperties(c).isDefaultIgnorable ? .ignorables : []
                guard !kind.isEmpty, !kind.isDisjoint(with: kinds), found.insert(i).inserted else { return }
                out.append(InvisibleMark(scalar: c, kind: kind, frame: frame(line, x, width, up: line.ascent, down: line.descent), textOffset: at))
            }
            forEachCluster(line, p) { c in
                for i in c.scalars { add(i, c.isBackward || i == c.scalars.lowerBound ? c.x : c.x + Double(c.width), c.scalars.count == 1 ? Double(c.width) : 0) }
                return true
            }
            // Separators belong to no glyph, and two of them can be one line break.
            let end = line.isRightToLeft ? line.x : line.end
            for i in line.scalars where i >= line.visibleEnd && Paragraph.isControl(p.text[i]) && p.text[i] != 9 && !(p.text[i] == 10 && i > line.scalars.lowerBound && p.text[i &- 1] == 13) { add(i, end, 0) }
        }
        return out
    }

    /// Byte offsets of the characters that none of the fonts has.
    public var missingCharacters: [Int] {
        var out: [Int] = []
        var p = Paragraph(ScalarOffsets(start: 0, count: 0), [], isRightToLeft: false, base: .south), known = -1
        for line in lines {
            if line.paragraph != known { known = line.paragraph; p = paragraphs[known].whole }
            for f in fragments(of: line, p) where f.kind == .text { for g in f.glyphs where p.glyphs[g].id == 0 { out.append(p.offsets[p.glyphs.cluster(g)]) } }
        }
        return out.sorted()
    }

    /// The box around a paragraph's lines, as wide as the layout less the paragraph's indents. Colour it for a background.
    /// Nothing if none of its lines are shown.
    public func frame(ofParagraph k: Int) -> LayoutRect? {
        let first = lineIndex(ofParagraph: k), last = lineIndex(ofParagraph: k &+ 1) &- 1
        guard first <= last else { return nil }
        let style = paragraphs[k].style, container = available == .infinity ? width : available, isRight = paragraphs[k].isRightToLeft
        let end = Double(style.endIndent(in: container)), start = Double(style.startIndent), x = isRight ? end : start, y = lines[first].top, length = Double(container) - start - end, depth = lines[last].bottom - y
        return options.isVertical ? LayoutRect(x: options.stacksRightward ? y : height - y - depth, y: x, width: depth, height: length) : LayoutRect(x: x, y: y, width: length, height: depth)
    }

    /// Paragraphs that follow each other in the same group, and the box around them.
    public func groups() -> [(group: Int, paragraphs: Range<Int>, frame: LayoutRect)] {
        var out: [(group: Int, paragraphs: Range<Int>, frame: LayoutRect)] = []
        for k in paragraphs.indices where paragraphs[k].style.group != 0 {
            guard let f = frame(ofParagraph: k) else { break }
            let i = out.count &- 1
            if i >= 0, out[i].group == paragraphs[k].style.group, out[i].paragraphs.upperBound == k {
                let o = out[i].frame, x = min(o.x, f.x), y = min(o.y, f.y)
                out[i].paragraphs = out[i].paragraphs.lowerBound..<k &+ 1
                out[i].frame = LayoutRect(x: x, y: y, width: max(o.maxX, f.maxX) - x, height: max(o.maxY, f.maxY) - y)
            } else { out.append((paragraphs[k].style.group, k..<k &+ 1, f)) }
        }
        return out
    }

    /// Where lines go that show how far list items and quotations are moved in: one for each level of a paragraph, at the left of its room.
    public func indentGuides() -> [LayoutRect] {
        var out: [LayoutRect] = []
        for k in paragraphs.indices {
            guard let m = paragraphs[k].style.list, let f = frame(ofParagraph: k) else { continue }
            for level in 0..<max(0, m.level) {
                let x = (Double(level) + 0.5) * Double(m.indent)
                if options.isVertical { out.append(LayoutRect(x: f.x, y: paragraphs[k].isRightToLeft ? f.maxY - x : f.y + x, width: f.width, height: 0)) }
                else { out.append(LayoutRect(x: paragraphs[k].isRightToLeft ? f.maxX - x : f.x + x, y: f.y, width: 0, height: f.height)) }
            }
        }
        return out
    }

    /// Boxes behind a range of text with the padding of its style, for tags and code in running text.
    public func frames(of range: Range<Int>) -> [LayoutRect] {
        let p = paragraphs[paragraphIndex(at: range.lowerBound)].whole, padding = p.styles[p.styleIndex(at: p.scalar(at: range.lowerBound))].padding, top = Double(padding.top), bottom = Double(padding.bottom)
        return selection(range).map {
            options.isVertical ? LayoutRect(x: $0.x - bottom, y: $0.y, width: $0.width + top + bottom, height: $0.height)
                               : LayoutRect(x: $0.x, y: $0.y - top, width: $0.width, height: $0.height + top + bottom)
        }
    }

    /// The tag of the text under a point, to find out what somebody clicked at. Nothing beside the text.
    public func tag(atX x: Double, y: Double) -> Int? {
        let along = options.isVertical ? y : x, across = !options.isVertical ? y : options.stacksRightward ? x : height - x
        let k = partitionPoint(lines.count) { across >= lines[$0].bottom }
        guard k < lines.count, across >= lines[k].top else { return nil }
        let line = lines[k], p = paragraphs[line.paragraph].whole
        var found: Int?
        forEachCluster(line, p) { c in
            guard along >= c.x, along < c.x + Double(c.width), !c.scalars.isEmpty else { return true }
            found = p.styles[p.styleIndex(at: c.scalars.lowerBound)].tag
            return false
        }
        return found
    }

    /// How far down to draw the layout so that it sits at the top, the middle or the bottom of a box.
    public func offset(in room: Double, _ alignment: VerticalAlignment, edges: VerticalEdges = .lines) -> Double {
        var top = 0.0, bottom = height
        if edges == .capitals, let first = lines.first, let last = lines.last {
            var cap: Float = 0
            let p = paragraphs[first.paragraph].whole
            for f in fragments(of: first, p) { let item = p.items[f.item]; cap = max(cap, p.fonts[item.font].metrics.capHeight * item.scale) }
            top = first.baseline - Double(cap); bottom = last.baseline
        }
        switch alignment {
        case .top: return -top
        case .center: return (room - bottom - top) / 2
        case .bottom: return room - bottom
        }
    }
}

/// A height in a font to line text or pictures up at.
public enum BaselineReference: UInt8, Sendable {
    /// Where most letters stand.
    case alphabetic
    /// The top of capital letters, and half of it.
    case capitals, capitalsCenter
    /// Half the height of small letters.
    case middle
    /// Where Devanagari and its relatives hang from.
    case hanging
    /// The bottom, the middle and the top of the square that Chinese characters fill.
    case ideographicBottom, ideographicCenter, ideographicTop

    /// How far above the usual baseline it is, for text of a size.
    public func height(in font: TextFont, size: Float) -> Float {
        let m = font.metrics, k = size / m.unitsPerEm
        switch self {
        case .alphabetic: return 0
        case .capitals: return m.capHeight * k
        case .capitalsCenter: return m.capHeight * k / 2
        case .middle: return m.xHeight * k / 2
        case .hanging: return font.baseline("hang").map { $0 * k } ?? size * 0.8
        case .ideographicBottom: return font.baseline("ideo").map { $0 * k } ?? size * -0.12
        case .ideographicCenter: return font.baseline("ideo").map { ($0 + (font.baseline("idtp") ?? $0 + m.unitsPerEm)) * k / 2 } ?? size * 0.38
        case .ideographicTop: return font.baseline("idtp").map { $0 * k } ?? font.baseline("ideo").map { ($0 + m.unitsPerEm) * k } ?? size * 0.88
        }
    }
}

extension TextFont {
    /// A height that the font's `BASE` table gives for horizontal text, in font units, of the first script that has it.
    func baseline(_ tag: Tag) -> Float? {
        let font = shaping.face.font, start = font.offset(of: .base, atLeast: 8)
        let b = font.bytes, axis = start &+ b.u16(start &+ 4)
        guard start != 0, axis != start else { return nil }
        let tags = axis &+ b.u16(axis), scripts = axis &+ b.u16(axis &+ 2)
        guard let i = (0..<min(b.u16(tags), 64)).first(where: { b.tag(tags &+ 2 &+ $0 &* 4) == tag }) else { return nil }
        for s in 0..<min(b.u16(scripts), 1024) {
            let script = scripts &+ b.u16(scripts &+ 6 &+ s &* 6), values = script &+ b.u16(script)
            if values != script, i < b.u16(values &+ 2) { let at = values &+ b.u16(values &+ 4 &+ i &* 2); if b.u16(at) &- 1 < 3 { return Float(b.i16(at &+ 2)) } }
        }
        return nil
    }
}

extension TextStyle {
    /// The same style, raised so that the text lines up with text in another style at a height that both have.
    public func aligned(with other: TextStyle, at reference: BaselineReference) -> TextStyle {
        var s = self
        s.baselineOffset = other.baselineOffset + reference.height(in: other.fonts.fonts[0], size: other.size) - reference.height(in: fonts.fonts[0], size: size)
        return s
    }
}

extension InlineBox {
    /// Room for a picture whose own baseline, a part of its height from the top, lines up with some height of the text.
    public init(width: Float, height: Float, baseline: Float = 0.5, at reference: BaselineReference = .capitalsCenter, of style: TextStyle) {
        let up = reference.height(in: style.fonts.fonts[0], size: style.size) + height * baseline
        self.init(width: width, ascent: up, descent: height - up)
    }
}
