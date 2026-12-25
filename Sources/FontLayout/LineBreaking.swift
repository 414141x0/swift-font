// FontLayout/LineBreaking.swift
// Measuring lines and choosing where they end.

import FontCore
import FontParser
import FontShaper
import FontUnicode

extension Paragraph {
    /// Whether `a` fits in `b`, forgiving rounding, so that text always fits in a box of its own measured size.
    static func fits(_ a: Double, _ b: Double) -> Bool { a <= b + 0.015625 }

    /// How far the text in `scalars` reaches, with tabs. `shift` is added to the text before the first tab, and
    /// `widths` receives the width of each tab.
    func measure(_ scalars: Range<Int>, indent: Double, shift: Double = 0, tabWidths widths: inout [Float]) -> Double {
        let whole = pen(scalars.upperBound) - pen(scalars.lowerBound) + shift
        if extras.isEmpty { return whole }
        let tabs = tabs
        guard let first = tabs.firstIndex(where: { $0 >= scalars.lowerBound }), tabs[first] < scalars.upperBound else { return whole }
        var x = indent + shift, from = scalars.lowerBound, t = first
        while t < tabs.count, tabs[t] < scalars.upperBound {
            let at = tabs[t]
            x += pen(at) - pen(from)
            t &+= 1
            let end = t < tabs.count ? min(tabs[t], scalars.upperBound) : scalars.upperBound
            let next = nextStop(after: x, text: (at &+ 1)..<max(at &+ 1, end))
            widths.append(Float(next - x))
            x = next
            from = at &+ 1
        }
        return x + pen(scalars.upperBound) - pen(from) - indent
    }

    /// Where the text after a tab at `x` starts.
    private func nextStop(after x: Double, text part: Range<Int>) -> Double {
        for stop in style.tabStops where Double(stop.position) > x + 0.01 {
            let at = Double(stop.position)
            switch stop.alignment {
            case .start: return at
            case .end: return max(x, at - reach(part))
            case .center: return max(x, at - reach(part) / 2)
            case .decimal:
                var point = part.upperBound
                for i in part.reversed() where stop.decimalPoint.map({ $0.value == text[i] }) ?? (text[i] == 0x2E || text[i] == 0x2C || text[i] == 0x66B) { point = i; break }
                return max(x, at - reach(part.lowerBound..<point))
            }
        }
        if style.tabInterval <= 0 { return x }
        let step = Double(max(style.tabInterval, 1))
        return ((x + 0.01) / step).rounded(.down) * step + step
    }

    /// The width of an edge's glyphs that belong to text before `end`.
    func width(of edge: Edge, before end: Int) -> Double {
        if end >= edge.scalars.upperBound { return edge.width }
        var w = 0.0
        for g in edge.glyphs where glyphs.cluster(g) < end { w += Double(glyphs.advance(g)) }
        return w
    }
}

extension TextShaper {
    /// - Parameter space: A space next to the text that isn't part of the edge but has a say in how it looks.
    private mutating func edge(_ p: inout Paragraph, _ scalars: Range<Int>, beside space: Int? = nil) -> Edge {
        let all = space.map { min($0, scalars.lowerBound)..<max($0 &+ 1, scalars.upperBound) } ?? scalars
        let glyphs = shape(p.items[p.itemIndex(at: scalars.lowerBound)], all, &p, keeping: scalars)
        var w = 0.0
        for g in glyphs { w += Double(p.glyphs.advance(g)) }
        return Edge(scalars: scalars, glyphs: glyphs, width: w)
    }

    /// The glyphs that differ from the paragraph's when a line starts at `start` and ends at `end`. One edge when
    /// there is no unaffected text between them.
    mutating func edges(_ p: inout Paragraph, _ start: Int, _ end: Int) -> (start: Edge?, end: Edge?) {
        let startsSafely = p.isSafe(start), endsSafely = p.isSafe(end)
        if startsSafely, endsSafely { return (nil, nil) }
        var hi = start, lo = end
        // Where words are independent, the second word from the edge is as it was, and so is what it does to the space beside it.
        // What the space does to the word is seen only with it.
        var after: Int?, before: Int?
        if !startsSafely {
            var spaces = p.items[p.itemIndex(at: start)].hasWords ? 2 : Int.max
            while !p.isSafe(hi) {
                hi &+= 1
                if hi < p.text.count, p.text[hi] == 0x20 { spaces &-= 1; if spaces == 0 { after = hi; break } }
            }
        }
        if !endsSafely {
            var spaces = p.items[p.itemIndex(at: end &- 1)].hasWords ? 2 : Int.max
            while !p.isSafe(lo) {
                lo &-= 1
                if p.text[lo] == 0x20 { spaces &-= 1; if spaces == 0 { before = lo; lo &+= 1; break } }
            }
        }
        if (!startsSafely && hi > end) || (!endsSafely && lo < start) || (!startsSafely && !endsSafely && hi > lo) {
            return (edge(&p, start..<end), nil)
        }
        var first: Edge?, last: Edge?
        if !startsSafely {
            first = p.starts[start]
            if first == nil { first = edge(&p, start..<hi, beside: after); p.extend { $0.starts[start] = first } }
        }
        if !endsSafely {
            last = p.ends[end]
            if last == nil { last = edge(&p, lo..<end, beside: before); p.extend { $0.ends[end] = last } }
        }
        return (first, last)
    }

    mutating func hyphen(_ p: inout Paragraph, at position: Int) -> Edge {
        let k = p.itemIndex(at: position &- 1)
        if let known = p.hyphens[k] { return known }
        let item = p.items[k]
        let made = !p.styles[item.style].insertsHyphens ? Edge(scalars: position..<position, glyphs: 0..<0, width: 0) : marker(&p, item, p.fonts[item.font].glyph(for: 0x2010) != 0 ? [0x2010] : [0x2D], at: position)
        p.extend { $0.hyphens[k] = made }
        return made
    }

    /// Glyphs for characters that aren't in the text.
    mutating func marker(_ p: inout Paragraph, _ item: TextItem, _ text: [UInt32], at position: Int) -> Edge {
        buffer.clear()
        for c in text { buffer.add(scalar: c, cluster: UInt32(truncatingIfNeeded: position)) }
        buffer.options = []
        buffer.direction = item.gravity.isAcross ? .topToBottom : .leftToRight
        buffer.script = item.script
        buffer.language = p.styles[item.style].language
        buffer.shape(with: p.fonts[item.font].shaping, features: p.styles[item.style].features)
        let first = p.glyphs.count
        var w = 0.0
        let infos = buffer.infos, positions = buffer.positions
        let isReversed = item.gravity == .north || item.gravity == .west
        for k in 0..<infos.count {
            let i = isReversed ? infos.count &- 1 &- k : k, g = LayoutGlyph(infos[i].codepoint, position, positions[i], item.gravity, item.scale)
            p.glyphs.append(g)
            w += Double(g.advance)
        }
        return Edge(scalars: position..<position, glyphs: first..<p.glyphs.count, width: w)
    }

    /// The exact width of the visible text of a line.
    mutating func lineWidth(_ p: inout Paragraph, _ start: Int, _ end: BreakOpportunity, indent: Double) -> Double {
        var none: [Float] = []
        let visible = max(start, end.visibleEnd)
        let extra = end.kind == .hyphen ? hyphen(&p, at: end.position).width : 0
        if p.isSafe(start), p.isSafe(end.position) {
            return p.measure(start..<visible, indent: indent, tabWidths: &none) + extra
        }
        let known = p.glyphs.count
        let (first, last) = edges(&p, start, end.position)
        var shift = 0.0
        if let first {
            if first.scalars.upperBound >= end.position, last == nil {
                let w = p.width(of: first, before: visible)
                // Nobody remembers this one.
                if first.glyphs.lowerBound >= known, p.starts[start] == nil { p.glyphs.cut(at: known) }
                return w + extra
            }
            shift = first.width - (p.pen(first.scalars.upperBound) - p.pen(start))
        }
        var w = p.measure(start..<visible, indent: indent, shift: shift, tabWidths: &none)
        if let last, visible > last.scalars.lowerBound {
            w += p.width(of: last, before: visible) - (p.pen(visible) - p.pen(last.scalars.lowerBound))
        }
        return w + extra
    }

    // MARK: - Choosing

    /// The first opportunity after `start`.
    static func firstOpportunity(_ p: borrowing Paragraph, after start: Int) -> Int {
        return partitionPoint(p.opportunities.count &- 1) { p.opportunities[$0].position <= start }
    }

    /// Where a line that starts at `start` should end, putting as much on it as fits.
    mutating func nextBreak(_ p: inout Paragraph, from start: Int, width: Double, indent: Double) -> BreakOpportunity {
        var k = Self.firstOpportunity(p, after: start)
        if p.style.wrapping == .none || width == .infinity {
            while p.opportunities[k].kind != .mandatory, p.opportunities[k].kind != .end { k &+= 1 }
            return p.opportunities[k]
        }
        if p.style.wrapping == .characters {
            let end = p.scalar(at: clusterEnd(&p, from: p.offsets[start], width: Float(width), indent: Float(indent)))
            while k < p.opportunities.count, p.opportunities[k].position < end { k &+= 1 }
            if k < p.opportunities.count, p.opportunities[k].position == end { return p.opportunities[k] }
            var visible = end
            while visible > start, Paragraph.isTrimmed(p.text[visible &- 1]) { visible &-= 1 }
            return BreakOpportunity(position: end, visibleEnd: visible, kind: .word)
        }
        var best: BreakOpportunity?
        let first = k
        if !p.hasTabs {
            // Reshaping at the line's ends changes little, so what is clearly short enough needs no exact look.
            let slack = max(width * 0.125, 2 * Double(p.items.isEmpty ? 0 : p.styles[p.items[p.itemIndex(at: start)].style].size)), limit = p.pen(start) + width - slack
            let end = p.opportunities.count &- 1
            if p.pen(p.opportunities[end].visibleEnd) < limit, !(first..<end).contains(where: { p.opportunities[$0].kind == .mandatory }) { return p.opportunities[end] }
            // The next one is often too far already.
            if p.pen(p.opportunities[k].visibleEnd) < limit {
                let reach = p.scalar(before: limit, from: p.opportunities[k].visibleEnd)
                while k < end, p.opportunities[k].visibleEnd <= reach, p.opportunities[k].kind != .mandatory { k &+= 1 }
            }
            if k > first {
                // Not a hyphen: that could still not fit.
                var last = k &- 1
                while last > first, p.opportunities[last].kind == .hyphen { last &-= 1 }
                if p.opportunities[last].kind == .hyphen { k = first } else { best = p.opportunities[last]; k = last &+ 1 }
            }
        }
        while k < p.opportunities.count {
            let o = p.opportunities[k]
            if Paragraph.fits(lineWidth(&p, start, o, indent: indent), width) {
                best = o
                if o.kind == .mandatory || o.kind == .end { break }
            } else if o.kind != .hyphen { break }
            k &+= 1
        }
        if let best { return best }
        guard p.style.breaksLongWords else { return p.opportunities[first] }

        // Not even one word fits. Break between characters, keeping at least one.
        let limit = p.opportunities[first]
        var end = start &+ 1
        while end < limit.position, !p.text.boundary(end).contains(.grapheme) { end &+= 1 }
        var result = BreakOpportunity(position: end, visibleEnd: end, kind: .emergency)
        // Inside a phrase there are still better and worse places.
        var inPhrase = p.text.boundary(end).contains(.phraseInterior) ? result : nil
        while end < limit.position {
            end &+= 1
            while end < limit.position, !p.text.boundary(end).contains(.grapheme) { end &+= 1 }
            let o = BreakOpportunity(position: end, visibleEnd: min(end, limit.visibleEnd), kind: .emergency)
            if !Paragraph.fits(lineWidth(&p, start, o, indent: indent), width) { break }
            result = o
            if p.text.boundary(end).contains(.phraseInterior) { inPhrase = o }
        }
        return result.position >= limit.position ? limit : inPhrase ?? result
    }

    /// Chooses the line ends of a paragraph: all, or the first ones if later ones have no influence on them.
    mutating func breaks(_ p: inout Paragraph, width: Double, atLeast wanted: Int = .max) -> [BreakOpportunity] {
        let indent = Double(p.style.firstLineIndent)
        switch p.style.wrapping {
        case .optimal:
            if width != .infinity, let best = optimalBreaks(&p, width: width) { return best }
        case .balanced:
            let widest = greedyBreaks(&p, width: width)
            if width == .infinity || widest.count < 2 || widest.count > 12 { return widest }
            // The narrowest width that needs no more lines.
            var lo = width / 2, hi = width, best = widest
            for _ in 0..<12 {
                let middle = (lo + hi) / 2
                let tried = greedyBreaks(&p, width: middle)
                var fits = tried.count <= widest.count, start = 0
                for (i, b) in tried.enumerated() where fits {
                    fits = b.kind != .emergency
                        && Paragraph.fits(lineWidth(&p, start, b, indent: i == 0 ? indent : 0), i == 0 ? middle - indent : middle)
                    start = b.position
                }
                if fits { hi = middle; best = tried } else { lo = middle }
            }
            return best
        default: break
        }
        return greedyBreaks(&p, width: width, wanted)
    }

    private mutating func greedyBreaks(_ p: inout Paragraph, width: Double, _ wanted: Int = .max) -> [BreakOpportunity] {
        var result: [BreakOpportunity] = [], start = 0
        let indent = Double(p.style.firstLineIndent)
        repeat {
            let isFirst = result.isEmpty
            let b = nextBreak(&p, from: start, width: isFirst ? width - indent : width, indent: isFirst ? indent : 0)
            result.append(b)
            start = b.position
        } while start < p.text.count && result.count < wanted
        return result
    }

    /// Total-fit breaking after Knuth and Plass: the set of breaks whose lines are least uneven overall.
    private mutating func optimalBreaks(_ p: inout Paragraph, width: Double) -> [BreakOpportunity]? {
        let options = p.opportunities, indent = Double(p.style.firstLineIndent)
        let isJustified = p.style.alignment == .justified
        // Spaces before each opportunity, to know how much they would have to stretch.
        var spaces = [0], count = 0, at = 0
        for o in options {
            while at < o.visibleEnd { if p.text[at] == 0x20 { count &+= 1 }; at &+= 1 }
            spaces.append(count)
        }
        // Node 0 is the start of the text, node k + 1 opportunity k.
        var cost = [Double](repeating: .infinity, count: options.count &+ 1), from = [Int](repeating: -1, count: options.count &+ 1)
        cost[0] = 0
        var earliest = 0
        for k in options.indices {
            let o = options[k], endsParagraph = o.kind == .end || o.kind == .mandatory
            var i = k
            while i >= earliest {
                defer { i &-= 1 }
                if cost[i] == .infinity { continue }
                let start = i == 0 ? 0 : options[i &- 1].position
                let room = i == 0 ? width - indent : width
                let w = lineWidth(&p, start, o, indent: i == 0 ? indent : 0)
                if !Paragraph.fits(w, room) { if o.kind != .hyphen { break }; continue }
                var badness = 0.0
                let slack = max(0, room - w) / max(room, 1)
                if endsParagraph {
                    // The last line may be short, but one lonely word looks lost.
                    if slack > 0.85, i > 0 { badness = (slack - 0.85) * 4 }
                } else if isJustified {
                    let stretch = slack / Double(max(1, spaces[k &+ 1] &- spaces[i])) * 20
                    badness = slack * slack + stretch * stretch * stretch
                } else { badness = slack * slack * 4 }
                if o.kind == .hyphen {
                    badness += 0.08
                    if i > 0, options[i &- 1].kind == .hyphen { badness += 0.3 }
                }
                let total = cost[i] + badness + 0.002
                if total < cost[k &+ 1] { cost[k &+ 1] = total; from[k &+ 1] = i }
            }
            if o.kind == .mandatory { earliest = k &+ 1 }
            if endsParagraph, cost[k &+ 1] == .infinity { return nil }
        }
        var result: [BreakOpportunity] = [], node = options.count
        while node > 0 { result.append(options[node &- 1]); node = from[node] }
        result.reverse()
        return result
    }
}
