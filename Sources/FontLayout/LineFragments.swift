// FontLayout/LineFragments.swift
// The stretches a line consists of. They follow from the paragraph and where the line starts and ends, so most lines don't keep them.

import FontCore
import FontUnicode

extension LineFragment {
    /// Puts the fragments of a line, which are in the order of the text, into the order they have on the line.
    static func reorder(_ all: inout [LineFragment], from first: Int) {
        guard all.count &- first > 1 else { return }
        let logical = Array(all[first...]), levels = logical.map { $0.level }
        for (k, i) in BidiParagraph.visualOrder(levels: levels.span).enumerated() { all[first &+ k] = logical[i] }
    }
    /// Gives each its place after the one before.
    static func place(_ all: inout [LineFragment], from first: Int, at start: Double) {
        var x = start
        for i in first..<all.count { all[i].x = x; x += Double(all[i].width) }
    }
}

extension Paragraph {
    /// How many places there are in a fragment that a justified line stretches.
    func expandable(_ f: LineFragment, in scalars: Range<Int>) -> Int {
        guard f.kind == .text else { return 0 }
        var n = 0
        for g in f.glyphs where glyphs.cells[g].word &>> 24 & UInt32(LayoutGlyph.expandable) != 0 && scalars.contains(glyphs.cluster(g)) { n &+= 1 }
        return n
    }

    /// Adds fragments for text on one line, in logical order. `edges` are the glyphs that look different there.
    func addFragments(_ scalars: Range<Int>, visibleEnd: Int, indent: Double, base: UInt8, edges: (start: Edge?, end: Edge?), to fragments: inout [LineFragment]) {
        guard !scalars.isEmpty else { return }
        var tabWidths: [Float] = [], tab = 0
        if hasTabs {
            let shift = edges.start.map { $0.width - (pen($0.scalars.upperBound) - pen($0.scalars.lowerBound)) } ?? 0
            _ = measure(scalars, indent: indent, shift: shift, tabWidths: &tabWidths)
        }
        var k = itemIndex(at: scalars.lowerBound)
        while k < items.count, items[k].scalars.lowerBound < scalars.upperBound {
            let item = items[k], range = item.scalars.clamped(to: scalars)
            defer { k &+= 1 }
            switch item.kind {
            case .control: continue
            case .tab:
                fragments.append(LineFragment(kind: .tab, level: item.level, item: k, scalars: range, glyphs: 0..<0, width: tab < tabWidths.count ? tabWidths[tab] : 0))
                tab &+= 1
                continue
            case .box:
                fragments.append(LineFragment(kind: .box, level: item.level, item: k, scalars: range, glyphs: 0..<0, width: styles[item.style].box?.width ?? 0))
                continue
            case .text: break
            }
            func add(_ piece: Range<Int>, _ glyphs: Range<Int>, _ level: UInt8, isOwn: Bool, _ fragments: inout [LineFragment]) {
                if piece.isEmpty { return }
                let mine = self.glyphs(of: piece, in: glyphs, isBackward: item.level & 1 == 1)
                var w: Float = 0
                if isOwn { w = Float(reach(piece)) } else { for g in mine { w += self.glyphs.advance(g) } }
                fragments.append(LineFragment(kind: .text, level: level, item: k, scalars: piece, glyphs: mine, width: w))
            }
            func add(_ part: Range<Int>, _ glyphs: Range<Int>, isOwn: Bool = false, _ fragments: inout [LineFragment]) {
                // White space that ends the line goes to the paragraph's end side, whatever its own direction.
                let cut = min(max(visibleEnd, part.lowerBound), part.upperBound)
                add(part.lowerBound..<cut, glyphs, item.level, isOwn: isOwn, &fragments)
                add(cut..<part.upperBound, glyphs, base, isOwn: isOwn, &fragments)
            }
            var middle = range
            if let e = edges.start, e.scalars.overlaps(range) {
                add(e.scalars, e.glyphs, &fragments)
                middle = min(e.scalars.upperBound, range.upperBound)..<range.upperBound
            }
            let tail = edges.end.flatMap { $0.scalars.overlaps(range) ? $0 : nil }
            if let tail { middle = middle.lowerBound..<max(middle.lowerBound, tail.scalars.lowerBound) }
            if !middle.isEmpty { add(middle, item.glyphs, isOwn: true, &fragments) }
            if let tail { add(tail.scalars, tail.glyphs, &fragments) }
        }
    }
}
