// FontLayout/Editing.swift
// Changes inside a long paragraph, without making the rest of it again.
//
// Only a window around the change is shaped: the words it touches, and a margin on either side that must come out as it was. What is between the margins goes into the
// paragraph. Lines are broken anew from just before the change to where they fall as they did. Whenever anything speaks against it, `patch` says so before
// it has changed anything, and the paragraph is made anew.

import FontCore
import FontParser
import FontPhrases
import FontShaper
import FontUnicode

/// What a change did to the parts of a paragraph.
struct ParagraphPatch {
    /// The scalars that were replaced, counted before the change, and how many more there are now.
    var core: Range<Int>
    var growth: Int
    /// How many more items there are.
    var itemGrowth: Int
    /// Where glyphs went that were there before.
    var moves: [(from: Range<Int>, to: Int)]

    func moved(_ glyphs: Range<Int>) -> Range<Int> {
        if glyphs.isEmpty { return glyphs }
        for m in moves where m.from.contains(glyphs.lowerBound) {
            let start = m.to &+ glyphs.lowerBound &- m.from.lowerBound
            return start..<start &+ glyphs.count
        }
        return glyphs
    }
}

extension Paragraph {
    /// Below this, making all of it anew is as fast.
    static let leastToPatch = 400
    /// Rules of fonts see at most 64 glyphs, those of Unicode a few characters.
    private static let margin = 64
    /// How much of a margin is compared.
    private static let compared = 24

    /// A letter after which it no longer matters what came before, neither for breaking lines nor for the direction of text.
    private static func isSolid(_ c: UInt32) -> Bool {
        if c < 0x80 { return (c | 0x20) &- 0x61 < 26 }
        let p = SegmentationProperties(c)
        switch p.lineBreak { case .al, .hl, .id, .h2, .h3: break; default: return false }
        switch p.bidiClass { case .l, .r, .al: break; default: return false }
        switch p.graphemeBreak { case .other, .lv, .lvt: return !p.isExtendedPictographic; default: return false }
    }
    private func isAnchor(_ i: Int) -> Bool {
        text.boundary(i).contains(.line) && Self.isSolid(text[i]) && (text[i &- 1] == 0x20 || Self.isSolid(text[i &- 1]))
    }
    /// Whether glyphs on both sides of an anchor don't depend on one another.
    private func isJoint(_ i: Int) -> Bool {
        guard isSafe(i) else { return false }
        let item = items[itemIndex(at: i)]
        return item.kind == .text && item.scalars.contains(i) && (item.scalars.lowerBound == i || !styles[item.style].isWhole)
    }
    private func startsItem(_ i: Int) -> Bool { items[itemIndex(at: i)].scalars.lowerBound == i }

    /// The scalars to replace for a change, and those to shape for that.
    func window(around change: Range<Int>) -> (core: Range<Int>, all: Range<Int>) {
        let n = text.count
        var a = change.lowerBound &- 1
        while a > 0, !(isAnchor(a) && isJoint(a)) { a &-= 1 }
        a = max(a, 0)
        // Two characters before the anchor stay as they are.
        var b = change.upperBound &+ 2
        while b < contentEnd, !(isAnchor(b) && isJoint(b)) { b &+= 1 }
        if b >= contentEnd { b = n }
        var start = a &- Self.margin
        while start > 0, !isAnchor(start) { start &-= 1 }
        var end = b &+ Self.margin
        while end < contentEnd, !isAnchor(end) { end &+= 1 }
        if end >= contentEnd { end = n }
        return (a..<b, max(start, 0)..<end)
    }

    /// Whether items are made alike, apart from which text they have.
    private func isAlike(_ a: TextItem, _ w: Paragraph, _ b: TextItem) -> Bool {
        a.kind == b.kind && a.gravity == b.gravity && a.hasWords == b.hasWords && a.level == b.level && a.script == b.script && a.font == b.font && a.scale == b.scale
            && a.ascent == b.ascent && a.descent == b.descent && (styles[a.style].shapesLike(w.styles[b.style]) || styles[a.style].isSame(as: w.styles[b.style]))
    }

    /// Whether `w` looks the same from `theirs` on as this paragraph in `mine`.
    private func looksLike(_ w: Paragraph, _ mine: Range<Int>, at theirs: Int) -> Bool {
        let shift = theirs &- mine.lowerBound
        for i in mine {
            if text.boundary(i) != w.text.boundary(i &+ shift) { return false }
            if (levels.isEmpty ? 0 : levels[i]) != (w.levels.isEmpty ? 0 : w.levels[i &+ shift]) { return false }
        }
        // Item by item. The separator at the end belongs to none.
        var k = itemIndex(at: mine.lowerBound), j = w.itemIndex(at: theirs), at = mine.lowerBound
        while at < min(mine.upperBound, contentEnd) {
            guard k < items.count, j < w.items.count else { return false }
            let a = items[k], b = w.items[j], back = a.level & 1 == 1, part = a.scalars.clamped(to: mine), other = part.lowerBound &+ shift..<part.upperBound &+ shift
            guard isAlike(a, w, b), b.scalars.clamped(to: theirs..<mine.upperBound &+ shift) == other else { return false }
            if a.kind == .text {
                let x = glyphs(of: part, in: a.glyphs, isBackward: back), y = w.glyphs(of: other, in: b.glyphs, isBackward: back)
                guard x.count == y.count else { return false }
                for k in 0..<x.count {
                    let g = glyphs[x.lowerBound &+ k], h = w.glyphs[y.lowerBound &+ k]
                    if g.id != h.id || g.advance != h.advance || g.along != h.along || g.across != h.across || g.bits != h.bits || Int(g.cluster) &+ shift != Int(h.cluster) { return false }
                }
            }
            at = part.upperBound; k &+= 1; j &+= 1
        }
        return true
    }

    /// Whether what is in `w` between the margins can take the place of `core`.
    func accepts(_ w: Paragraph, _ core: Range<Int>, _ all: Range<Int>, bidi: inout BidiParagraph) -> Bool {
        let n = text.count, growth = w.text.count &- all.count
        let first = core.lowerBound &- all.lowerBound, last = core.upperBound &- all.lowerBound &+ growth
        guard !w.items.isEmpty, !items.isEmpty, first < last, w.isRightToLeft == isRightToLeft, fonts.count <= w.fonts.count else { return false }
        for i in fonts.indices where fonts[i] !== w.fonts[i] { return false }
        if core.lowerBound > 0 {
            guard w.isJoint(first), w.startsItem(first) == startsItem(core.lowerBound), looksLike(w, max(all.lowerBound, core.lowerBound &- Self.compared)..<core.lowerBound, at: max(0, first &- Self.compared)),
                  text.boundary(core.lowerBound) == w.text.boundary(first), isAlike(items[itemIndex(at: core.lowerBound)], w, w.items[w.itemIndex(at: first)]) else { return false }
        }
        if core.upperBound < n {
            guard w.isJoint(last), w.startsItem(last) == startsItem(core.upperBound), looksLike(w, core.upperBound..<min(all.upperBound, core.upperBound &+ Self.compared), at: last) else { return false }
        }

        if style.keepsPhrases {
            // Phrases go by the language where a run of characters starts, and if nobody tells it, by whether there are kana anywhere.
            for s in styles where s.language != styles[0].language { return false }
            for s in w.styles where s.language != styles[0].language { return false }
            func hasKana(_ text: PackedText, _ range: Range<Int>) -> Bool { range.contains { text[$0] &- 0x3041 < 0xBF } }
            let has = hasKana(w.text, 0..<w.text.count)
            if hasKana(text, 0..<n) != has || !hasKana(w.text, first..<last) && !hasKana(text, 0..<core.lowerBound) && !hasKana(text, core.upperBound..<n) != !has { return false }
        }

        // Brackets carry direction and script from one to the other, however far apart they are.
        let isMixed = !levels.isEmpty || !w.levels.isEmpty
        let script = items[0].script
        if !items.allSatisfy({ $0.script == script }) || !w.items.allSatisfy({ $0.script == script }) {
            if !BidiParagraph.areBracketsMatched(text.scalars(core).span) || !BidiParagraph.areBracketsMatched(w.text.scalars(first..<last).span) {
                var whole = text.scalars
                whole.replaceSubrange(core, with: w.text.scalars(first..<last))
                let runs = ScriptItemizer.runs(in: whole.span.extracting(0..<contentEnd &+ growth))
                var r = 0
                /// Whether text has the script that it gets when all is looked at. To be asked from first to last.
                func isRight(_ range: Range<Int>, _ script: Script) -> Bool {
                    if range.isEmpty { return true }
                    while r < runs.count, runs[r].range.upperBound <= range.lowerBound { r &+= 1 }
                    return r < runs.count && runs[r].script == script && runs[r].range.upperBound >= range.upperBound
                }
                for i in items where !isRight(i.scalars.clamped(to: 0..<core.lowerBound), i.script) { return false }
                for i in w.items {
                    let part = i.scalars.clamped(to: first..<last)
                    if !isRight(part.lowerBound &+ all.lowerBound..<part.upperBound &+ all.lowerBound, i.script) { return false }
                }
                for i in items {
                    let part = i.scalars.clamped(to: core.upperBound..<n)
                    if !isRight(part.lowerBound &+ growth..<part.upperBound &+ growth, i.script) { return false }
                }
            }
        }
        if isMixed {
            if BidiParagraph.hasControls(text.scalars.span) || BidiParagraph.hasControls(w.text.scalars.span) { return false }
            // A pair around the core goes by whether there is a letter of the paragraph's direction between them. As long as there is one in the core, all is as it was.
            func isInert(_ text: Span<UInt32>) -> Bool {
                var hasLetter = false
                for i in 0..<text.count {
                    let c = SegmentationProperties(text[i]).bidiClass
                    if isRightToLeft ? c == .r || c == .al : c == .l { hasLetter = true; break }
                }
                return hasLetter && !BidiParagraph.hasBrackets(text)
            }
            if !isInert(text.scalars(core).span) || !isInert(w.text.scalars(first..<last).span) {
                var whole = text.scalars
                whole.replaceSubrange(core, with: w.text.scalars(first..<last))
                bidi.resolve(whole.span, baseDirection: isRightToLeft ? .rightToLeft : .leftToRight)
                for i in 0..<whole.count {
                    let old = i < core.lowerBound ? i : i &- growth
                    let level = i >= core.lowerBound && i < core.upperBound &+ growth ? (w.levels.isEmpty ? 0 : w.levels[i &- all.lowerBound]) : levels.isEmpty ? 0 : levels[old]
                    if level != bidi.levels[i] { return false }
                }
            }
        }
        return true
    }

    /// The styles of `w` by their numbers here. Those that are new are added.
    private mutating func numbers(of w: Paragraph, around old: Range<Int>) -> [Int] {
        var candidates = [styleIndex(at: old.lowerBound)]
        for r in styleRuns.partitionPoint(after: old.lowerBound)..<styleRuns.partitionPoint(after: old.upperBound) { candidates.append(styleRuns[r].style) }
        var used = Array(repeating: false, count: w.styles.count), numbers = Array(repeating: 0, count: w.styles.count)
        if w.styleRuns.isEmpty { used[w.firstStyle] = true } else { for r in w.styleRuns { used[r.style] = true } }
        for i in used.indices where used[i] {
            if let known = candidates.first(where: { styles[$0].isSame(as: w.styles[i]) }) { numbers[i] = known; continue }
            numbers[i] = styles.count
            candidates.append(styles.count)
            looks[0].styles.append(w.styles[i])
        }
        return numbers
    }

    /// Gives the scalars in `core` the styles that those in `new` have in `w`.
    private mutating func replaceStyles(_ core: Range<Int>, _ numbers: [Int], _ w: Paragraph, _ new: Range<Int>, _ growth: Int) {
        let isPlain = styleRuns.isEmpty
        if isPlain, w.styleRuns.isEmpty, numbers[w.firstStyle] == firstStyle { return }
        if isPlain { styleRuns = [(0, firstStyle)] }
        let after = core.upperBound < text.count ? styleIndex(at: core.upperBound) : nil
        var runs = [(start: core.lowerBound, style: numbers[w.styleIndex(at: new.lowerBound)])]
        for r in w.styleRuns.partitionPoint(after: new.lowerBound)..<w.styleRuns.partitionPoint(after: new.upperBound &- 1) {
            runs.append((w.styleRuns[r].start &- new.lowerBound &+ core.lowerBound, numbers[w.styleRuns[r].style]))
        }
        if let after { runs.append((core.upperBound &+ growth, after)) }
        // A run that goes on needn't start again.
        let a = styleRuns.partitionPoint(after: core.lowerBound &- 1), b = styleRuns.partitionPoint(after: core.upperBound)
        var last = a > 0 ? styleRuns[a &- 1].style : -1
        runs.removeAll { r in defer { last = r.style }; return r.style == last }
        extend { x in
            for i in b..<x.styleRuns.count { x.styleRuns[i].start &+= growth }
            x.styleRuns.replaceSubrange(a..<b, with: runs)
        }
        if styleRuns.count == 1 { firstStyle = styleRuns[0].style; styleRuns = [] }
    }

    /// Puts what is in `w` between the margins in the place of `core`.
    mutating func splice(_ w: Paragraph, _ core: Range<Int>, _ all: Range<Int>, byteGrowth: Int) -> ParagraphPatch {
        let n = text.count, start = all.lowerBound, growth = w.text.count &- all.count
        let new = core.lowerBound &- start..<core.upperBound &- start &+ growth
        let hasHead = core.lowerBound > 0, hasTail = core.upperBound < n

        let numbers = numbers(of: w, around: all)
        replaceStyles(core, numbers, w, new, growth)

        // MARK: Items and glyphs
        let a = hasHead ? itemIndex(at: core.lowerBound) : 0, b = hasTail ? itemIndex(at: core.upperBound) : items.count &- 1
        let c = hasHead ? w.itemIndex(at: new.lowerBound) : 0, d = hasTail ? w.itemIndex(at: new.upperBound) : w.items.count &- 1
        var itemsEnd = 0
        for i in items { itemsEnd = max(itemsEnd, i.glyphs.upperBound) }
        struct Piece { var isNew: Bool, isTail: Bool, glyphs: Range<Int> }
        var pieces: [Piece] = [], changed: [TextItem] = [], counts: [Int] = []
        for k in c...d {
            var item = w.items[k]
            let back = item.level & 1 == 1, part = item.scalars.clamped(to: new)
            var mine = [Piece(isNew: true, isTail: false, glyphs: item.kind == .text ? w.glyphs(of: part, in: item.glyphs, isBackward: back) : 0..<0)]
            var from = part.lowerBound &+ start, to = part.upperBound &+ start
            if hasHead, k == c {
                let head = items[a].scalars.lowerBound..<core.lowerBound
                mine.insert(Piece(isNew: false, isTail: false, glyphs: glyphs(of: head, in: items[a].glyphs, isBackward: back)), at: 0)
                from = head.lowerBound
            }
            if hasTail, k == d {
                let tail = core.upperBound..<items[b].scalars.upperBound
                mine.append(Piece(isNew: false, isTail: true, glyphs: glyphs(of: tail, in: items[b].glyphs, isBackward: back)))
                to = tail.upperBound &+ growth
            }
            item.scalars = from..<to
            item.style = numbers[item.style]
            changed.append(item)
            counts.append(mine.reduce(0) { $0 &+ $1.glyphs.count })
            pieces.append(contentsOf: back ? mine.reversed() : mine)
        }
        // The glyphs between `low` and `high` are replaced. What stays in place at either end needn't be copied.
        let oldLow = hasHead ? items[a].glyphs.lowerBound : 0, oldHigh = hasTail ? items[b].glyphs.upperBound : itemsEnd
        let glyphGrowth = pieces.reduce(0) { $0 &+ $1.glyphs.count } &- (oldHigh &- oldLow)
        var moves = [(from: 0..<oldLow, to: 0), (from: oldHigh..<Int.max, to: oldHigh &+ glyphGrowth)], at = oldLow
        for p in pieces {
            if !p.isNew, !p.glyphs.isEmpty { moves.append((from: p.glyphs, to: at)) }
            at &+= p.glyphs.count
        }
        at = oldLow
        for k in changed.indices {
            if changed[k].kind == .text { changed[k].glyphs = at..<at &+ counts[k] }
            at &+= counts[k]
        }
        var low = oldLow, high = oldHigh, shiftsStart = false
        while let p = pieces.first, !p.isNew, p.glyphs.lowerBound == low { low = p.glyphs.upperBound; shiftsStart = shiftsStart || p.isTail; pieces.removeFirst() }
        while let p = pieces.last, !p.isNew, p.glyphs.upperBound == high, p.glyphs.lowerBound >= low { high = p.glyphs.lowerBound; pieces.removeLast() }
        var middle: [LayoutGlyph] = []
        for p in pieces {
            let by = Int32(truncatingIfNeeded: p.isNew ? start : p.isTail ? growth : 0)
            for g in p.glyphs { var x = p.isNew ? w.glyphs[g] : glyphs[g]; x.cluster &+= by; middle.append(x) }
        }
        glyphs.replace(low..<high, with: middle, from: shiftsStart ? oldLow : low, limit: core.upperBound, growth: growth)
        for k in b &+ 1..<max(items.count, b &+ 1) {
            items[k].scalars = items[k].scalars.lowerBound &+ growth..<items[k].scalars.upperBound &+ growth
            if items[k].kind == .text { items[k].glyphs = items[k].glyphs.lowerBound &+ glyphGrowth..<items[k].glyphs.upperBound &+ glyphGrowth }
        }
        items.replaceSubrange(a...b, with: changed)
        if fonts.count != w.fonts.count { fonts = w.fonts }

        // MARK: Everything that goes by scalars
        if !levels.isEmpty || !w.levels.isEmpty {
            if levels.isEmpty { levels = Array(repeating: 0, count: n) }
            if w.levels.isEmpty { levels.replaceSubrange(core, with: repeatElement(0, count: new.count)) } else { levels.replaceSubrange(core, with: w.levels[new]) }
        }
        if !shown.isEmpty || !w.shown.isEmpty {
            if shown.isEmpty { shown = text.scalars.map { ScalarTriple($0) } }
            if w.shown.isEmpty { shown.replaceSubrange(core, with: new.map { ScalarTriple(w.text[$0]) }) } else { shown.replaceSubrange(core, with: w.shown[new]) }
        }
        text.replace(core, with: w.text, new)
        offsets.replace(core, with: w.offsets, new, growth: byteGrowth)
        contentEnd &+= growth

        replaceWidths(core, with: w, new)
        if !tabs.isEmpty || !w.tabs.isEmpty {
            tabs = tabs.filter { $0 < core.lowerBound } + w.tabs.filter { new.contains($0) }.map { $0 &+ start } + tabs.filter { $0 >= core.upperBound }.map { $0 &+ growth }
        }
        // Up to and with the one at the end of the core, since white space before it could have changed.
        func opportunity(_ list: [BreakOpportunity], after i: Int) -> Int {
            return partitionPoint(list.count) { list[$0].position <= i }
        }
        let x = opportunity(opportunities, after: core.lowerBound), y = opportunity(opportunities, after: core.upperBound)
        var found = Array(w.opportunities[opportunity(w.opportunities, after: new.lowerBound)..<opportunity(w.opportunities, after: new.upperBound)])
        for i in found.indices { found[i] = found[i].moved(by: start) }
        opportunities.replaceSubrange(x..<y, with: found)
        if growth != 0 {
            var o = opportunities.mutableSpan
            for i in x &+ found.count..<o.count { o[i] = o[i].moved(by: growth) }
        }

        // Edges near the change could have looked at it.
        func kept(_ edges: [Int: Edge]) -> [Int: Edge] {
            var out: [Int: Edge] = [:]
            for (at, e) in edges {
                let isBefore = max(at, e.scalars.upperBound) &+ 8 <= core.lowerBound
                guard isBefore || min(at, e.scalars.lowerBound) >= core.upperBound &+ 8 else { continue }
                let by = isBefore ? 0 : growth
                out[at &+ by] = Edge(scalars: e.scalars.lowerBound &+ by..<e.scalars.upperBound &+ by,
                                     glyphs: e.glyphs.lowerBound &+ glyphGrowth..<e.glyphs.upperBound &+ glyphGrowth, width: e.width)
            }
            return out
        }
        if !starts.isEmpty { starts = kept(starts) }
        if !ends.isEmpty { ends = kept(ends) }
        hyphens = [:]
        return ParagraphPatch(core: core, growth: growth, itemGrowth: changed.count &- (b &- a &+ 1), moves: moves)
    }
}

extension Array where Element == (start: Int, style: Int) {
    /// How many runs start at `position` or before.
    fileprivate func partitionPoint(after position: Int) -> Int {
        return FontCore.partitionPoint(count) { self[$0].start <= position }
    }
}

extension TextShaper {
    /// Follows a change of the text within a paragraph. Returns nil, with the paragraph as it was, if it has to be made anew.
    mutating func patch(_ p: inout Paragraph, _ text: borrowing StyledText, _ change: TextChange, _ phrases: PhraseModels) -> ParagraphPatch? {
        let growth = change.count &- change.range.count, bytes = p.range
        guard p.text.count >= Paragraph.leastToPatch, change.range.lowerBound >= bytes.lowerBound, change.range.upperBound <= p.offsets[p.contentEnd],
              !text.hasDirections, p.styles.count <= 2 &* p.styleRuns.count &+ 256,
              text.paragraphs.values[text.paragraphs.index(at: bytes.lowerBound)] == p.style else { return nil }
        // Glyphs of lines that are gone pile up.
        var used = 0
        for i in p.items { used = max(used, i.glyphs.upperBound) }
        guard p.glyphs.count <= 2 &* used &+ 4096 else { return nil }

        let first = p.scalar(at: change.range.lowerBound)
        var last = p.scalar(at: change.range.upperBound)
        if p.offsets[last] < change.range.upperBound { last &+= 1 }
        let (core, all) = p.window(around: first..<last)
        // Half of it saves next to nothing.
        guard all.count &* 2 <= p.text.count else { return nil }
        let range = p.offsets[all.lowerBound]..<p.offsets[all.upperBound] &+ growth
        let isLast = all.upperBound == p.text.count, content = isLast ? p.offsets[p.contentEnd] &+ growth : range.upperBound
        // No paragraph may end in it, or only this one.
        let line = Self.paragraphEnd(text.utf8.span.extracting(0..<range.upperBound), from: range.lowerBound)
        guard line.end == range.upperBound, line.content == content else { return nil }
        var style = p.style
        if all.lowerBound > 0 {
            if style.direction == .invalid {
                // The first letter decides.
                var i = 0
                while i < first { let c = SegmentationProperties(p.text[i]).bidiClass; if c == .l || c == .r || c == .al { break }; i &+= 1 }
                if i == first { return nil }
            }
            style.direction = p.isRightToLeft ? .rightToLeft : .leftToRight
        }

        let hasOneStyle = prepare(text)
        var w = Paragraph(ScalarOffsets(start: range.lowerBound, count: range.count), [Looks(styles: styles, fonts: fonts, paragraphs: [style])], isRightToLeft: false, base: p.base)
        w.isJoined = p.isJoined
        fill(&w, text, range, contentEnd: content, isASCII: line.isASCII, isPlain: line.isASCII && !line.hasControls, hasOneStyle: hasOneStyle, phrases)
        if all.lowerBound == 0, style.direction == .invalid {
            let end = min(w.text.count, core.upperBound &+ w.text.count &- all.count)
            guard (0..<end).contains(where: { let c = SegmentationProperties(w.text[$0]).bidiClass; return c == .l || c == .r || c == .al }) else { return nil }
        }
        guard p.accepts(w, core, all, bidi: &bidi) else { return nil }
        return p.splice(w, core, all, byteGrowth: growth)
    }
}

extension TextLayout {
    /// Follows a change within one paragraph, if that is possible without making the paragraph anew. Returns whether it was.
    mutating func patch(_ text: StyledText, _ change: TextChange, shaper: inout TextShaper) -> Bool {
        let k = paragraphIndex(at: change.range.lowerBound), growth = change.count &- change.range.count
        guard paragraphs[k].count >= Paragraph.leastToPatch else { return false }
        // A line feed at the start could belong to the separator before.
        if k > 0, change.range.lowerBound == paragraphs[k].range.lowerBound, change.range.lowerBound >= text.count || text.utf8[change.range.lowerBound] == 0x0A { return false }
        // Taken out, so that there is only one of it.
        var p = paragraphs[k].take()
        defer { paragraphs[k] = FoldedParagraph(p, folds: isLong(shaper), with: &shaper.folder) }
        guard let patch = shaper.patch(&p, text, change, options.phrases) else { return false }
        shaper.patches &+= 1
        if options.isLimited {
            for i in k &+ 1..<paragraphs.count { paragraphs[i].start &+= growth }
            return true
        }

        let firstLine = lineIndex(ofParagraph: k), endLine = lineIndex(ofParagraph: k &+ 1)
        let room = Double(available) - Double(p.style.fullStartIndent + p.style.endIndent(in: available)), firstIndent = p.style.firstLineIndent
        var new = TextLayout(empty: options), from = firstLine, to = endLine
        if p.style.wrapping == .optimal || p.style.wrapping == .balanced {
            var start = 0
            for (i, b) in shaper.breaks(&p, width: room).enumerated() {
                let indent = i == 0 ? firstIndent : 0
                new.addLine(k, &p, start, b, room: room - Double(indent), indent: indent, truncates: false, shaper: &shaper)
                start = b.position
            }
        } else {
            // A word that got shorter can go up to the line before, whose end could also look different because of what follows.
            while from < endLine &- 1, lines[from].scalars.upperBound &+ 8 <= patch.core.lowerBound { from &+= 1 }
            from = max(firstLine, from &- 1)
            var start = lines[from].scalars.lowerBound, old = from
            repeat {
                let indent = start == 0 ? firstIndent : 0
                let b = shaper.nextBreak(&p, from: start, width: room - Double(indent), indent: Double(indent))
                new.addLine(k, &p, start, b, room: room - Double(indent), indent: indent, truncates: false, shaper: &shaper)
                start = b.position
                // Where a line starts as it did, so do all that follow.
                let before = start &- patch.growth
                if before >= patch.core.upperBound &+ 8 {
                    while old < endLine, lines[old].scalars.lowerBound < before { old &+= 1 }
                    if old < endLine, lines[old].scalars.lowerBound == before { to = old; break }
                }
            } while start < p.text.count
        }

        // Lines that stay.
        for i in firstLine..<endLine where i < from || i >= to {
            let isAfter = i >= to
            for f in lines[i].fragments {
                fragments[f].glyphs = patch.moved(fragments[f].glyphs)
                if isAfter {
                    fragments[f].item &+= patch.itemGrowth
                    fragments[f].scalars = fragments[f].scalars.lowerBound &+ patch.growth..<fragments[f].scalars.upperBound &+ patch.growth
                }
            }
            if isAfter { lines[i].move(by: 0 &- patch.growth) }
        }
        let oldFragments = lines[from].fragments.lowerBound..<lines[to &- 1].fragments.upperBound, more = new.fragments.count &- oldFragments.count
        for i in to..<lines.count {
            lines[i].move(bytes: growth, fragments: more)
        }
        for i in new.lines.indices {
            new.lines[i].move(bytes: 0, fragments: oldFragments.lowerBound)
        }
        fragments.replaceSubrange(oldFragments, with: new.fragments)
        lines.replaceSubrange(from..<to, with: new.lines)
        for i in k &+ 1..<paragraphs.count { paragraphs[i].start &+= growth }
        changedLines = from..<from &+ new.lines.count
        return true
    }
}
