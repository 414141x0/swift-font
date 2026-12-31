// FontLayout/WordShapes.swift
// Remembers what words look like. Texts use the same few thousand words over and over.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// All words shaped in one way: with one font, for one script, direction and language, and with the same features.
struct WordShapes {
    /// A word, with the space before it if there is one.
    struct Word: BitwiseCopyable {
        var hash: UInt32
        var text: UInt32
        var glyphs: UInt32
        var length: UInt16
        var glyphCount: UInt16
        /// Whether a space comes after it. That could be kerned with the last letter.
        var isFollowed: Bool
        /// Whether that kerning is there, so that the line can't simply be cut before the space.
        var bindsSpace: Bool
        /// What the word adds to the space after it, and how far it moves it.
        var spaceAdvance: Int16
        var spaceShift: Int16
    }

    /// A glyph in 12 bytes. Distances are in font units.
    struct Glyph: BitwiseCopyable {
        /// The glyph, and the bits of `LayoutGlyph` above it.
        var id: UInt32
        var advance: Int16
        var along: Int16
        var across: Int16
        /// Counted from the start of the word.
        var cluster: UInt8

        /// Nil if something is too large.
        init?(_ g: LayoutGlyph) {
            guard g.id < 1 &<< 24, max(abs(g.advance), abs(g.along), abs(g.across)) < 32768, g.advance == g.advance.rounded(),
                  g.along == g.along.rounded(), g.across == g.across.rounded() else { return nil }
            id = g.id | UInt32(g.bits) &<< 24
            advance = Int16(g.advance); along = Int16(g.along); across = Int16(g.across)
            cluster = UInt8(truncatingIfNeeded: g.cluster)
        }
        @inline(__always) var full: LayoutGlyph {
            LayoutGlyph(id: id & 0xFF_FFFF, cluster: Int32(cluster), advance: Float(advance), along: Float(along), across: Float(across),
                        bits: UInt8(truncatingIfNeeded: id &>> 24))
        }
    }

    /// Number of the font in the shaper's list.
    let font: Int
    let script: Script
    let isBackward: Bool
    let findsKashidas: Bool
    let language: LanguageTag
    let features: [FontFeature]
    /// Whether words of this font don't depend on their neighbours.
    let isGiven: Bool
    /// Whether text that isn't parted by a space matters.
    let readsContext: Bool
    /// Advance of a space by itself.
    let spaceAdvance: Int32

    /// Number of the word plus one, by hash. 0 is free.
    private(set) var slots: [UInt32] = []
    private(set) var words: [Word] = []
    private(set) var text: [UInt32] = []
    private(set) var glyphs: [Glyph] = []

    /// Longer things are hardly words.
    static let longest = 120
    /// What a glyph takes with its share of everything else: 12 bytes, 4 for its character and 2 for the word and its place.
    static let bytesPerGlyph = 18

    init(font: Int, script: Script, isBackward: Bool, findsKashidas: Bool, language: LanguageTag, features: [FontFeature],
         isGiven: Bool, readsContext: Bool, spaceAdvance: Int32) {
        self.font = font; self.script = script; self.isBackward = isBackward; self.findsKashidas = findsKashidas
        self.language = language; self.features = features
        self.isGiven = isGiven; self.readsContext = readsContext; self.spaceAdvance = spaceAdvance
    }

    func isFor(_ item: TextItem, _ style: borrowing TextStyle, findsKashidas: Bool) -> Bool {
        font == item.font && script == item.script && isBackward == (item.level & 1 == 1) && self.findsKashidas == findsKashidas
            && language == style.language && features == style.features
    }

    @inline(__always)
    func find(_ scalars: Span<UInt32>, _ range: Range<Int>, hash: UInt32, isFollowed: Bool) -> Word? {
        if slots.isEmpty { return nil }
        var i = Int(truncatingIfNeeded: hash) & (slots.count &- 1)
        while slots[i] != 0 {
            let w = words[Int(slots[i]) &- 1]
            if w.hash == hash, Int(w.length) == range.count, w.isFollowed == isFollowed {
                var k = 0
                while k < range.count, text[Int(w.text) &+ k] == scalars[range.lowerBound &+ k] { k &+= 1 }
                if k == range.count { return w }
            }
            i = (i &+ 1) & (slots.count &- 1)
        }
        return nil
    }

    /// Forgets all words when they take more than `limit` bytes.
    mutating func makeRoom(_ limit: Int) {
        guard glyphs.count > limit / Self.bytesPerGlyph else { return }
        for i in slots.indices { slots[i] = 0 }
        words.removeAll(keepingCapacity: true); text.removeAll(keepingCapacity: true); glyphs.removeAll(keepingCapacity: true)
    }

    /// Keeps the glyphs of a word. Returns nil if something about them is out of the ordinary.
    mutating func keep(_ word: Word, _ shaped: Span<LayoutGlyph>) -> Word? {
        var w = word
        w.glyphs = UInt32(truncatingIfNeeded: glyphs.count)
        for i in 0..<shaped.count {
            guard let g = Glyph(shaped[i]) else { glyphs.removeSubrange(Int(w.glyphs)...); return nil }
            glyphs.append(g)
        }
        return w
    }

    /// Lets a word be found again.
    mutating func insert(_ word: Word, _ scalars: Span<UInt32>, _ range: Range<Int>) {
        var w = word
        w.text = UInt32(truncatingIfNeeded: text.count)
        for i in range { text.append(scalars[i]) }
        if (words.count &+ 1) &* 2 > slots.count {
            slots = Array(repeating: 0, count: max(64, slots.count &* 2))
            for i in words.indices { link(i) }
        }
        words.append(w)
        link(words.count &- 1)
    }

    private mutating func link(_ k: Int) {
        var i = Int(truncatingIfNeeded: words[k].hash) & (slots.count &- 1)
        while slots[i] != 0 { i = (i &+ 1) & (slots.count &- 1) }
        slots[i] = UInt32(truncatingIfNeeded: k &+ 1)
    }
}

extension TextShaper {
    /// Whether words of a font that has been used are shaped one by one.
    package func remembersWordsOf(_ font: TextFont) -> Bool { known.contains { fonts[$0.font] === font && $0.isGiven } }

    struct Segment: BitwiseCopyable { var start: Int, end: Int; var hash: UInt32 }

    private mutating func wordShapes(for item: TextItem, _ p: borrowing Paragraph, findsKashidas: Bool) -> Int {
        for i in known.indices where known[i].isFor(item, p.styles[item.style], findsKashidas: findsKashidas) { return i }
        let style = p.styles[item.style], font = p.fonts[item.font]
        buffer.clear()
        buffer.direction = item.level & 1 == 1 ? .rightToLeft : .leftToRight
        buffer.script = item.script
        buffer.language = style.language
        let (isGiven, reads) = buffer.wordIndependence(in: font.shaping, features: style.features)
        var space: Int32 = 0
        if isGiven {
            buffer.add(scalar: 0x20, cluster: 0)
            buffer.shape(with: font.shaping, features: style.features)
            if buffer.count == 1 { space = buffer.positions[0].xAdvance }
        }
        if known.count == 16 { known.removeFirst() }
        known.append(WordShapes(font: item.font, script: item.script, isBackward: item.level & 1 == 1, findsKashidas: findsKashidas,
                                language: style.language, features: style.features, isGiven: isGiven, readsContext: reads, spaceAdvance: space))
        return known.count &- 1
    }

    /// Shapes an item word by word if that gives the same as shaping it at once. Returns nil if not.
    mutating func shapeWords(_ item: TextItem, _ scalars: Span<UInt32>, _ p: inout Paragraph) -> Range<Int>? {
        guard item.gravity == .south, p.styles[item.style].glyph == nil, p.styles[item.style].letterSpacing == 0, remembersWords, p.shown.isEmpty else { return nil }
        let kashidas = p.style.stretchesArabic && item.script == .arabic, wordSpacing = p.styles[item.style].wordSpacing
        let k = wordShapes(for: item, p, findsKashidas: kashidas)
        let first = p.glyphs.count, range = item.scalars
        if !known[k].isGiven {
            // A word that is all there is of its font has no neighbours. Such are most in a text whose own font lacks their script, since spaces are in that.
            for i in range.lowerBound &+ 1..<range.upperBound where scalars[i] == 0x20 { return nil }
            for f in known[k].features where !f.isGlobal { return nil }
        }
        Self.split(scalars, range, &segments)

        known[k].makeRoom(wordMemory)
        found.removeAll(keepingCapacity: true)
        for part in segments {
            let isFollowed = part.end < range.upperBound, length = part.end &- part.start
            var isOpen = length > WordShapes.longest
            if part.start == range.lowerBound {
                isOpen = isOpen || ShapingProperties(scalars[part.start]).isMark
                    || known[k].readsContext && part.start > 0 && scalars[part.start &- 1] != 0x20
            }
            if !isFollowed, known[k].readsContext, part.end < p.contentEnd, scalars[part.end] != 0x20 { isOpen = true }
            if !isOpen, let word = known[k].find(scalars, part.start..<part.end, hash: part.hash, isFollowed: isFollowed) {
                found.append(word)
                continue
            }
            guard length < 256, let new = make(k, item, part, isFollowed: isFollowed, isOpen: isOpen, p),
                  let word = known[k].keep(new, made.span) else { return nil }
            if !isOpen { known[k].insert(word, scalars, part.start..<part.end) }
            found.append(word)
        }

        Self.put(known[k].glyphs, found, segments, isBackward: item.level & 1 == 1, scale: item.scale, wordSpacing: wordSpacing,
                 &p.glyphs, &p.text)
        return first..<p.glyphs.count
    }

    /// Adds words to a paragraph.
    private static func put(
        _ all: borrowing [WordShapes.Glyph], _ words: borrowing [WordShapes.Word], _ segments: borrowing [Segment], isBackward: Bool,
        scale: Float, wordSpacing: Float, _ glyphs: inout GlyphRow, _ text: inout PackedText
    ) {
        var count = 0
        for i in words.indices { count &+= Int(words[i].glyphCount) }
        // Everything is taken along, so that nothing has to be looked up for each glyph.
        let known = all.span, words = words.span, segments = segments.span, isWide = text.isWide, first = glyphs.cells.count
        var plain = glyphs.clusters.isEmpty ? glyphs.plain : -1, moved: [GlyphRow.Shift] = [], clusters: [Int32] = []
        swap(&moved, &glyphs.shifts); swap(&clusters, &glyphs.clusters)
        var units = text.units.mutableSpan
        glyphs.cells.append(addingCapacity: count) { out in
            for s in 0..<words.count {
                let i = isBackward ? words.count &- 1 &- s : s, word = words[i], start = segments[i].start
                for k in Int(word.glyphs)..<Int(word.glyphs) &+ Int(word.glyphCount) {
                    let g = known[k], bits = g.id &>> 24, isSpace = bits & UInt32(LayoutGlyph.space) != 0, cluster = start &+ Int(g.cluster), at = first &+ out.count
                    var advance = Int32(g.advance), along = Int32(g.along)
                    // The word before has a say in how wide this space is.
                    if isSpace, g.cluster == 0, i > 0 { advance &+= Int32(words[i &- 1].spaceAdvance); along &+= Int32(words[i &- 1].spaceShift) }
                    let isMoved = along != 0 || g.across != 0
                    if isMoved { moved.append(GlyphRow.Shift(glyph: Int32(truncatingIfNeeded: at), along: Float(along) * scale, across: Float(g.across) * scale)) }
                    out.append(GlyphRow.Cell(word: g.id & ~(UInt32(LayoutGlyph.bound) &<< 24) | (isMoved ? GlyphRow.shifted : 0), advance: Float(advance) * scale + (isSpace ? wordSpacing : 0)))
                    if plain == at, cluster == at { plain &+= 1 } else { clusters.append(Int32(truncatingIfNeeded: cluster)) }
                    if bits & UInt32(LayoutGlyph.bound) == 0 { units[isWide ? cluster &* 2 &+ 1 : cluster] |= UInt16(TextBoundary.cut.rawValue) &<< 8 }
                }
            }
        }
        if plain >= 0 { glyphs.even = Int32(truncatingIfNeeded: plain) }
        swap(&moved, &glyphs.shifts); swap(&clusters, &glyphs.clusters)
        for i in 0..<words.count where words[i].bindsSpace { text.remove(.cut, at: segments[i].end) }
    }

    /// Cuts text before its spaces.
    private static func split(_ scalars: Span<UInt32>, _ range: Range<Int>, _ out: inout [Segment]) {
        out.removeAll(keepingCapacity: true)
        out.reserveCapacity(range.count / 4 &+ 1)
        var start = range.lowerBound, hash: UInt32 = 0x9E37_79B9
        for i in range {
            let c = scalars[i]
            if c == 0x20, i > start {
                out.append(Segment(start: start, end: i, hash: hash ^ hash &>> 15))
                start = i; hash = 0x9E37_79B9
            }
            hash = (hash ^ c) &* 0x0100_0193
        }
        out.append(Segment(start: start, end: range.upperBound, hash: hash ^ hash &>> 15))
    }

    /// Shapes one word into `made`, in font units.
    private mutating func make(_ k: Int, _ item: TextItem, _ part: Segment, isFollowed: Bool, isOpen: Bool, _ p: borrowing Paragraph) -> WordShapes.Word? {
        buffer.clear()
        for i in part.start..<part.end &+ (isFollowed ? 1 : 0) {
            buffer.add(scalar: p.text[i], cluster: UInt32(truncatingIfNeeded: i &- part.start))
        }
        buffer.options = known[k].findsKashidas ? .produceSafeToInsertTatweel : []
        if isOpen {
            setContext(p, part.start..<part.end)
            if part.start == 0 { buffer.options.insert(.beginningOfText) }
        }
        buffer.direction = known[k].isBackward ? .rightToLeft : .leftToRight
        buffer.script = item.script
        buffer.language = known[k].language
        buffer.shape(with: fonts[known[k].font].shaping, features: known[k].features)

        made.removeAll(keepingCapacity: true)
        // Asked for once: each time costs more than what is done with a glyph.
        let infos = buffer.infos, positions = buffer.positions
        let length = part.end &- part.start, isIdeographic = Self.isIdeographic(item.script)
        var bindsSpace = false, i = 0, spaceAdvance = 0, spaceShift = 0
        while i < infos.count {
            let cluster = infos[i].cluster
            var end = i &+ 1, flags = infos[i].flags
            while end < infos.count, infos[end].cluster == cluster { flags.formUnion(infos[end].flags); end &+= 1 }
            if Int(cluster) >= length {
                bindsSpace = flags.contains(.unsafeToBreak)
                spaceAdvance = Int(positions[i].xAdvance &- known[k].spaceAdvance); spaceShift = Int(positions[i].xOffset)
                let rise = positions[i].yOffset
                if end &- i != 1 || abs(spaceAdvance) > 32767 || abs(spaceShift) > 32767 || rise != 0 { return nil }
                i = end
                continue
            }
            let bits = flags.contains(.unsafeToBreak) ? LayoutGlyph.bound : 0
            for j in i..<end {
                let at = positions[j]
                made.append(LayoutGlyph(id: infos[j].codepoint, cluster: Int32(truncatingIfNeeded: cluster), advance: Float(at.xAdvance),
                                                   along: Float(at.xOffset), across: Float(at.yOffset), bits: bits))
            }
            let c = p.text[part.start &+ Int(cluster)], last = made.count &- 1
            if c == 0x20 || c == 0xA0 { made[last].bits |= LayoutGlyph.space | LayoutGlyph.expandable }
            else if isIdeographic { made[last].bits |= LayoutGlyph.expandable }
            if known[k].findsKashidas, flags.contains(.safeToInsertTatweel) { made[last].bits |= LayoutGlyph.stretchable }
            i = end
        }
        return WordShapes.Word(hash: part.hash, text: 0, glyphs: 0, length: UInt16(truncatingIfNeeded: length),
                               glyphCount: UInt16(truncatingIfNeeded: made.count), isFollowed: isFollowed, bindsSpace: bindsSpace,
                               spaceAdvance: Int16(spaceAdvance), spaceShift: Int16(spaceShift))
    }
}
