// FontLayout/Kashida.swift
// Justifies Arabic by making the connections between letters longer.

import FontCore
import FontShaper
import FontUnicode

/// Where a word can be stretched.
private struct Kashida {
    /// Tatweels go before this scalar.
    var position: Int
    /// 1 for the best kind of place.
    var rank: Int
    var fragment: Int
    var width: Float
    var limit: Int
    var count = 0
}

extension Paragraph {
    /// The best place in each word of `range`: rank and position. `canStretch` tells where the font allows it.
    ///
    /// The ranks are those common in word processors: after a tatweel that is there already; after Seen and Sad; before a final
    /// Teh Marbuta, Heh or Dal; before a final Alef, Tah, Lam, Kaf or Gaf; before a tooth that a final Reh or Yeh follows;
    /// before a final Waw, Ain, Qaf or Feh; and anywhere else. Of equal places the last one in the word is best.
    func kashidas(in range: Range<Int>, canStretch: (Int) -> Bool) -> [(position: Int, rank: Int)] {
        var out: [(position: Int, rank: Int)] = []
        var best = (position: -1, rank: Int.max)
        // The last letter, and a place before it that depends on the letter after it.
        var previous: UInt32 = 0, joinsNext = false, tooth = -1
        var i = range.lowerBound
        while i <= range.upperBound {
            let c = i < range.upperBound ? text[i] : 0
            let joining = c == 0 ? .nonJoining : ShapingProperties(c).joiningType
            if joining == .transparent { i &+= 1; continue }
            guard joining != .nonJoining || Self.isArabicLetter(c) else {
                if best.position >= 0 { out.append(best) }
                best = (-1, .max); previous = 0; joinsNext = false; tooth = -1
                i &+= 1
                continue
            }
            let isJoined = joinsNext && joining != .nonJoining
            if isJoined, canStretch(i) {
                var k = i &+ 1
                while k < range.upperBound, ShapingProperties(text[k]).joiningType == .transparent { k &+= 1 }
                let follower = k < range.upperBound ? ShapingProperties(text[k]).joiningType : .nonJoining
                let isFinal = joining == .rightJoining || follower == .nonJoining
                var rank = 7
                if previous == 0x640 { rank = 1 }
                else if Self.isSeenOrSad(previous) { rank = 2 }
                else if isFinal {
                    switch c {
                    case 0x629, 0x647, 0x6C0...0x6C3, 0x6D5, 0x62F, 0x630, 0x688...0x690: rank = 3
                    case 0x622, 0x623, 0x625, 0x627, 0x671, 0x637, 0x638, 0x644, 0x643, 0x6A9...0x6B4: rank = 4
                    case 0x648, 0x624, 0x6C4...0x6CB, 0x639, 0x63A, 0x642, 0x641, 0x6A1...0x6A8: rank = 6
                    default: break
                    }
                }
                if rank <= best.rank { best = (i, rank) }
            }
            if isJoined, tooth >= 0, 5 <= best.rank {
                switch c {
                case 0x631, 0x632, 0x691...0x699, 0x649, 0x64A, 0x626, 0x6CC, 0x6D2: best = (tooth, 5)
                default: break
                }
            }
            tooth = -1
            if isJoined, c == 0x628 || c == 0x62A || c == 0x62B || c == 0x646 || c &- 0x679 < 6, canStretch(i) { tooth = i }
            previous = c
            joinsNext = joining == .dualJoining || joining == .joinCausing || joining == .leftJoining
            i &+= 1
        }
        return out
    }

    private static func isArabicLetter(_ c: UInt32) -> Bool { c &- 0x620 < 0x2B || c &- 0x66E < 0x66 || c &- 0x6EE < 2 || c &- 0x6FA < 6 || c &- 0x750 < 0x30 }
    private static func isSeenOrSad(_ c: UInt32) -> Bool { c &- 0x633 < 4 || c &- 0x69A < 5 || c == 0x6FA || c == 0x6FB }
}

extension TextLayout {
    /// Fills up to `slack` of a line with tatweels, and returns how much it was.
    mutating func stretchArabic(_ index: Int, by slack: Float, shaper: inout TextShaper) -> Float {
        let line = lines[index]
        // Text before a tab must stay where the tab stop expects it.
        for f in fragments[line.fragments] where f.kind == .tab && f.scalars.lowerBound < line.visibleEnd { return 0 }
        var p = paragraphs[line.paragraph].take()
        defer { paragraphs[line.paragraph] = FoldedParagraph(p, folds: isLong(shaper), with: &shaper.folder) }

        var places: [Kashida] = [], known = (item: -1, width: Float(0))
        for k in line.fragments {
            let f = fragments[k], item = p.items[f.item]
            guard f.kind == .text, item.script == .arabic, item.gravity == .south, f.level & 1 == 1, f.scalars.lowerBound < line.visibleEnd else { continue }
            if known.item != f.item {
                known = (f.item, p.fonts[item.font].glyph(for: 0x640) == 0 ? 0 : Float(shaper.marker(&p, item, [0x640], at: f.scalars.lowerBound).width))
            }
            guard known.width > 0.01 else { continue }
            var allowed = [Bool](repeating: false, count: f.scalars.count)
            for g in f.glyphs where p.glyphs[g].bits & LayoutGlyph.stretchable != 0 {
                let at = p.glyphs.cluster(g) &- f.scalars.lowerBound
                if at > 0, at < allowed.count { allowed[at] = true }
            }
            // No connection becomes longer than the letters are high.
            let limit = max(1, Int(min(p.styles[item.style].size / known.width, 100)))
            for (position, rank) in p.kashidas(in: f.scalars, canStretch: { allowed[$0 &- f.scalars.lowerBound] }) {
                places.append(Kashida(position: position, rank: rank, fragment: k, width: known.width, limit: limit))
            }
        }
        guard !places.isEmpty else { return 0 }

        // The best places first, and among those the ones towards the end of the line. One tatweel each, then another.
        places.sort { ($0.rank, -$0.position) < ($1.rank, -$1.position) }
        var left = slack, isDone = false
        while !isDone {
            isDone = true
            for k in places.indices where places[k].count < places[k].limit && places[k].width <= left {
                places[k].count &+= 1
                left -= places[k].width
                isDone = false
            }
        }

        var moved: Float = 0
        for k in line.fragments {
            fragments[k].x += Double(moved)
            var tatweels: [(position: Int, count: Int)] = []
            for place in places where place.fragment == k && place.count > 0 { tatweels.append((place.position, place.count)) }
            if tatweels.isEmpty { continue }
            tatweels.sort { $0.position < $1.position }
            let f = fragments[k], known = p.glyphs.count
            // The words and spaces next to it have a say in the spaces at its ends.
            var from = f.scalars.lowerBound, to = f.scalars.upperBound
            if p.items[f.item].hasWords {
                let limits = p.items[f.item].scalars.clamped(to: line.scalars)
                var spaces = 0
                while from > limits.lowerBound, spaces < 2 { from &-= 1; if p.text[from] == 0x20 { spaces &+= 1 } }
                spaces = 0
                while to < limits.upperBound, spaces < 2 { if p.text[to] == 0x20 { spaces &+= 1 }; to &+= 1 }
            }
            let glyphs = shaper.shape(p.items[f.item], from..<to, &p, tatweels: tatweels, keeping: f.scalars)
            var width: Float = 0
            for g in glyphs { width += p.glyphs.advance(g) }
            // A font may draw other letters next to a tatweel. If they don't fit, the word stays as it was.
            guard width > f.width, moved + width - f.width <= slack + 0.01 else {
                p.glyphs.cut(at: known)
                continue
            }
            fragments[k].glyphs = glyphs
            fragments[k].width = width
            moved += width - f.width
        }
        lines[index].width += moved
        return moved
    }
}
