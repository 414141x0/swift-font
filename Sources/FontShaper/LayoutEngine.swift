// FontShaper/LayoutEngine.swift
// Applies GSUB and GPOS lookups to a buffer.

import FontCore
import FontParser
import FontUnicode

enum LookupFlag {
    static let rightToLeft: UInt32 = 1
    static let ignoreMarks: UInt32 = 8
    static let ignoreAny: UInt32 = 0xE
    static let useMarkFilteringSet: UInt32 = 0x10
    static let markAttachmentType: UInt32 = 0xFF00
}

/// Longest sequence a rule may match.
let maxContext = 64

extension ShapeBuffer {
    private enum Match { case yes, no, skip }

    // MARK: - Matching

    @inline(__always)
    private static func match<M: GlyphMatcher>(
        _ g: GlyphInfo, _ m: M, _ i: Int, _ filter: GlyphFilter, syllable: UInt8, _ v: borrowing LayoutView<some RuleAccess>
    ) -> Match {
        if syllable != 0, syllable != g.syllable { return .no }
        let s = filter.skips(g, v)
        if s == .yes { return .skip }
        if g.mask & filter.mask != 0 {
            if M.matchesAny { if s == .no { return .yes } }
            else if m.matches(g.codepoint, at: i, v) { return .yes }
        }
        return s == .no ? .no : .skip
    }

    @inline(__always) private var syllableScope: UInt8 { iter.perSyllable ? info[idx].syllable : 0 }

    /// Next glyph after `at` that the lookup sees: its index if it matches, else `~end` of the text that decided so.
    @inline(__always)
    mutating func next<M: GlyphMatcher>(
        _ at: Int, _ m: M, _ i: Int, context: Bool, syllable: UInt8, _ v: borrowing LayoutView<some RuleAccess>
    ) -> Int {
        var k = at &+ 1
        let filter = context ? iter.context : iter.input
        while k < len {
            switch Self.match(info[k], m, i, filter, syllable: syllable, v) {
            case .yes: chargeSkipped(k &- at &- 1, v); return k
            case .no: chargeSkipped(k &- at &- 1, v); return ~(k &+ 1)
            case .skip: k &+= 1
            }
        }
        chargeSkipped(k &- at &- 1, v)
        return ~len
    }

    /// Same, going back through the output.
    @inline(__always)
    mutating func previous<M: GlyphMatcher>(
        _ at: Int, _ m: M, _ i: Int, context: Bool, syllable: UInt8, _ v: borrowing LayoutView<some RuleAccess>
    ) -> Int {
        var k = at
        let filter = context ? iter.context : iter.input
        while k > 0 {
            k &-= 1
            switch Self.match(outInfo(k), m, i, filter, syllable: syllable, v) {
            case .yes: chargeSkipped(at &- k &- 1, v); return k
            case .no: chargeSkipped(at &- k &- 1, v); return ~(max(1, k) &- 1)
            case .skip: break
            }
        }
        chargeSkipped(at &- k, v)
        return ~0
    }
    @inline(__always) private mutating func chargeSkipped(_ n: Int, _ v: borrowing LayoutView<some RuleAccess>) {
        if !v.isIndexed { patience &-= n &+ 1 }
        if n >= 32 { charge(n / 32) }
    }

    /// Matches glyphs 1..<count of the input sequence and records where they are in `matches`.
    /// Returns the end of the match, or `~end` of the glyphs that were looked at.
    @inline(__always)
    private mutating func matchInput<M: GlyphMatcher>(
        _ count: Int, _ m: M, _ v: borrowing LayoutView<some RuleAccess>, components: inout Int
    ) -> Int {
        let first = info[idx]
        matches[0] = Int32(truncatingIfNeeded: idx)
        components = first.ligComponentCount
        if count == 1 { return idx &+ 1 }
        if count > maxContext { return ~0 }
        let syllable = syllableScope
        let firstID = first.ligID, firstComponent = first.ligComponent
        var skippable: Bool? = nil
        var at = idx
        for i in 1..<count {
            at = next(at, m, i &- 1, context: false, syllable: syllable, v)
            if at < 0 { return at }
            matches[i] = Int32(truncatingIfNeeded: at)
            let g = info[at]
            if g.ligProps != 0 || firstID != 0 {
                let id = g.ligID, component = g.ligComponent
                if firstID != 0, firstComponent != 0 {
                    // The first glyph is a mark on a ligature component: everything else has to be on the same one,
                    // unless the ligature itself is ignored by this lookup.
                    if firstID != id || firstComponent != component {
                        if skippable == nil { skippable = ligatureIsIgnored(firstID, v) }
                        if skippable == false { return ~0 }
                    }
                } else if id != 0, component != 0, id != firstID { return ~0 }
            }
            components &+= g.ligComponentCountInLigation
        }
        return at &+ 1
    }

    private mutating func ligatureIsIgnored(_ id: UInt8, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        var j = haveOutput ? outLen : 0
        while j > 0, outInfo(j &- 1).ligID == id {
            j &-= 1
            if outInfo(j).ligComponent == 0 {
                charge(outLen &- j)
                return iter.input.skips(outInfo(j), v) == .yes
            }
        }
        charge(outLen &- j)
        return false
    }

    /// Start of the matched text in the output, or `~start`.
    @inline(__always)
    private mutating func matchBacktrack<M: GlyphMatcher>(_ count: Int, _ m: M, _ v: borrowing LayoutView<some RuleAccess>) -> Int {
        var at = backtrackLen
        if count == 0 { return at }
        let syllable = syllableScope
        for i in 0..<count {
            at = previous(at, m, i, context: true, syllable: syllable, v)
            if at < 0 { return at }
        }
        return at
    }

    @inline(__always)
    private mutating func matchLookahead<M: GlyphMatcher>(_ count: Int, _ m: M, from start: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Int {
        if count == 0 { return start }
        let syllable = syllableScope
        var at = start &- 1
        for i in 0..<count {
            at = next(at, m, i, context: true, syllable: syllable, v)
            if at < 0 { return at }
        }
        return at &+ 1
    }

    // MARK: - Substitution primitives

    @inline(__always)
    private mutating func setClass(_ glyph: UInt32, guess: UInt16 = 0, ligature: Bool = false, component: Bool = false, _ v: borrowing LayoutView<some RuleAccess>) {
        let bits = v.bits(glyph)
        digest |= bits
        if !v.isIndexed { seen.insert(glyph) }
        if idx < lane.count { lane[idx] = bits.first }
        var p = info[idx].glyphProps | GlyphInfo.GProps.substituted
        if ligature { p = p & ~GlyphInfo.GProps.multiplied | GlyphInfo.GProps.ligated }
        if component { p |= GlyphInfo.GProps.multiplied }
        if v.hasGlyphClasses { p = p & GlyphInfo.GProps.preserve | v.props(glyph) }
        else if guess != 0 { p = p & GlyphInfo.GProps.preserve | guess }
        info[idx].glyphProps = p
    }

    @inline(__always)
    private mutating func substitute(_ glyph: UInt32, _ v: borrowing LayoutView<some RuleAccess>) {
        setClass(glyph, v)
        replaceGlyph(glyph)
    }

    private mutating func multiply(_ at: Int, _ v: borrowing LayoutView<some RuleAccess>) {
        let n = v.bytes.u16(at)
        if n == 1 { substitute(UInt32(v.bytes.u16(at &+ 2)), v); return }
        if n == 0 { deleteGlyph(); return }
        let guess: UInt16 = info[idx].isLigatureGlyph ? GlyphInfo.GProps.base : 0
        let keep = info[idx].ligID != 0
        for i in 0..<n where successful {
            if !keep { info[idx].setLigatureMark(id: 0, component: i) }
            let g = UInt32(v.bytes.u16(at &+ 2 &+ i &* 2))
            setClass(g, guess: guess, component: true, v)
            outputGlyph(g)
        }
        skipGlyph()
    }

    private mutating func alternate(_ at: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        let n = v.bytes.u16(at)
        if n == 0 { return false }
        var value = iter.mask & info[idx].mask
        var shift = iter.mask.trailingZeroBitCount
        // Several features may share the lookup; the lowest one with a value wins.
        var starts = iter.mask & iter.featureStarts
        starts &= starts &- 1
        while starts != 0 {
            let next = starts.trailingZeroBitCount
            let below: UInt32 = 1 &<< UInt32(next) &- 1
            if value & below != 0 { value &= below; break }
            shift = next
            starts &= starts &- 1
        }
        var index = Int(value &>> UInt32(shift))
        if index == 255, shift == Int(iter.randomShift) {
            unsafeToBreak(0, len)
            randomState = randomState &* 48271 % 2147483647
            index = Int(randomState) % n &+ 1
        }
        if index == 0 || index > n { return false }
        substitute(UInt32(v.bytes.u16(at &+ index &* 2)), v)
        return true
    }

    // MARK: - Ligatures

    private mutating func ligatureSet(_ set: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        let n = v.bytes.u16(set)
        var second = -1, seen = 0
        if n > 1 {
            let k = next(idx, EveryGlyph(), 0, context: true, syllable: syllableScope, v)
            if k >= 0, iter.context.skips(info[k], v) == .no { second = Int(info[k].codepoint); seen = k &+ 1 }
        }
        var missed = false
        for i in 0..<n {
            let lig = set &+ v.bytes.u16(set &+ 2 &+ i &* 2)
            let count = v.bytes.u16(lig &+ 2)
            if second >= 0, count > 1, v.bytes.u16(lig &+ 4) != second { missed = true; continue }
            if ligature(lig, count, v) {
                if missed { unsafeToConcat(idx, seen) }
                return true
            }
        }
        if missed { unsafeToConcat(idx, seen) }
        return false
    }

    private mutating func ligature(_ lig: Int, _ count: Int, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        guard successful, count > 0 else { return false }
        let glyph = UInt32(v.bytes.u16(lig))
        if count == 1 { substitute(glyph, v); return true }
        if count > maxContext { return false }
        var components = 0
        let end = matchInput(count, GlyphList(offset: lig &+ 4), v, components: &components)
        if end < 0 { unsafeToConcat(idx, ~end); return false }
        ligate(glyph, count: count, end: end, components: components, v)
        return true
    }

    private mutating func ligate(_ glyph: UInt32, count: Int, end: Int, components: Int, _ v: borrowing LayoutView<some RuleAccess>) {
        mergeClusters(idx, end)
        // Marks ligating with marks, or a base with marks, don't form a ligature that later marks could attach to by
        // component: they keep whatever they were attached to.
        var isBase = info[idx].isBaseGlyph, isMark = info[idx].isMarkGlyph
        for i in 1..<count where !info[Int(matches[i])].isMarkGlyph { isBase = false; isMark = false; break }
        let isLigature = !isBase && !isMark
        let id: UInt8 = isLigature ? allocateLigID() : 0
        var lastID = info[idx].ligID
        var lastCount = info[idx].ligComponentCount
        var soFar = lastCount
        if isLigature {
            info[idx].setLigature(id: id, components: components)
            if info[idx].generalCategory == .nonSpacingMark { info[idx].generalCategory = .otherLetter }
        }
        setClass(glyph, guess: isLigature ? GlyphInfo.GProps.ligature : 0, ligature: true, v)
        replaceGlyph(glyph)
        for i in 1..<count {
            let stop = Int(matches[i])
            while idx < stop, successful {
                if isLigature {
                    var c = info[idx].ligComponent
                    if c == 0 { c = lastCount }
                    info[idx].setLigatureMark(id: id, component: soFar &- lastCount &+ min(c, lastCount))
                }
                nextGlyph()
            }
            guard successful else { return }
            lastID = info[idx].ligID
            lastCount = info[idx].ligComponentCountInLigation
            soFar &+= lastCount
            skipGlyph()
        }
        if !isMark, lastID != 0 {
            // Marks that followed the last component move to the ligature.
            var i = idx
            while i < len, info[i].ligID == lastID {
                let c = info[i].ligComponent
                if c == 0 { break }
                info[i].setLigatureMark(id: id, component: soFar &- lastCount &+ min(c, lastCount))
                i &+= 1
            }
            charge(i &- idx)
        }
    }

    // MARK: - Contexts

    /// Runs the lookups a contextual rule asks for at its matched positions.
    private mutating func applyRecords(
        _ records: Int, _ recordCount: Int, inputCount: Int, end matchEnd: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) {
        // Positions are relative to the text as it will look, output first.
        let shift = backtrackLen &- idx
        var end = matchEnd &+ shift, count = inputCount
        if recordCount == 0 { _ = move(to: end); return }
        var at = matches
        for j in 0..<count { at[j] &+= Int32(truncatingIfNeeded: shift) }
        for r in 0..<recordCount where successful {
            let i = v.bytes.u16(records &+ r &* 4), lookup = v.bytes.u16(records &+ r &* 4 &+ 2)
            let before = backtrackLen &+ lookaheadLen
            if i >= count || Int(at[i]) >= before { charge(1); continue }
            if !move(to: Int(at[i])) || opsLeft <= 0 { break }
            if !recurse(lookup, v, font) { continue }
            var delta = backtrackLen &+ lookaheadLen &- before
            if delta == 0 { continue }
            // The nested lookup changed the text: keep the positions after it pointing at the same glyphs, and give
            // new glyphs a position of their own.
            end &+= delta
            if end < Int(at[i]) { delta &+= Int(at[i]) &- end; end = Int(at[i]) }
            var next = i &+ 1
            if delta > 0 {
                if delta &+ count > maxContext { break }
            } else {
                delta = max(delta, next &- count)
                next &-= delta
            }
            if delta > 0 {
                var k = count
                while k > next { k &-= 1; at[k &+ delta] = at[k] }
            } else if delta < 0 {
                for k in next..<max(next, count) { at[k &+ delta] = at[k] }
            }
            next &+= delta
            count &+= delta
            for j in (i &+ 1)..<max(i &+ 1, next) { at[j] = at[j &- 1] &+ 1 }
            while next < count { at[next] &+= Int32(truncatingIfNeeded: delta); next &+= 1 }
        }
        _ = move(to: max(0, end))
    }

    private mutating func recurse(_ lookup: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        if iter.nesting == 0 { successful = false; return false }
        charge(1)
        guard successful, lookup < v.lookupCount else { return false }
        let saved = iter.props
        iter.nesting &-= 1
        let done: Bool
        if v.isIndexed {
            let l = v.lookups[v.base &+ lookup]
            iter.setProps(l.props)
            done = applyLookup(l, v, font)
        } else {
            let at = v.source.lookup(v.bytes, lookup)
            iter.setProps(v.flags(at))
            done = applyLookup(at: at, v, font)
        }
        iter.setProps(saved)
        iter.nesting &+= 1
        return done
    }

    /// Where the parts of a rule are. Only chained ones look at what is before and after.
    private struct Rule {
        var before = 0, beforeCount: Int, input = 0, inputCount: Int, after = 0, afterCount: Int

        @inline(__always) init(_ b: borrowing FontBytes, _ at: Int, isChained: Bool) {
            before = at &+ 2
            beforeCount = isChained ? b.u16(at) : 0
            let own = isChained ? before &+ beforeCount &* 2 : at
            inputCount = b.u16(own)
            input = own &+ (isChained ? 2 : 4)
            let end = input &+ max(0, inputCount &- 1) &* 2
            after = end &+ 2
            afterCount = isChained ? b.u16(end) : 0
        }
        init(_ beforeCount: Int, _ inputCount: Int, _ afterCount: Int) {
            self.beforeCount = beforeCount; self.inputCount = inputCount; self.afterCount = afterCount
        }
        /// The lookups to apply. Most rules don't get that far.
        @inline(__always) func records(_ b: borrowing FontBytes, isChained: Bool) -> (at: Int, count: Int) {
            let last = after &+ afterCount &* 2
            return isChained ? (last &+ 2, b.u16(last)) : (after &- 2, b.u16(input &- 2))
        }
    }

    @inline(always)
    private mutating func apply<B: GlyphMatcher, I: GlyphMatcher, L: GlyphMatcher>(
        _ r: Rule, isChained: Bool, records: (at: Int, count: Int)? = nil, before: B, input: I, after: L, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) -> Bool {
        guard r.inputCount <= maxContext, successful else { return false }
        let count = max(1, r.inputCount)
        var components = 0
        let end = matchInput(count, input, v, components: &components)
        if end < 0 { unsafeToConcat(idx, ~end); return false }
        if isChained {
            let stop = matchLookahead(r.afterCount, after, from: end, v)
            if stop < 0 { unsafeToConcat(idx, ~stop); return false }
            let start = matchBacktrack(r.beforeCount, before, v)
            if start < 0 { unsafeToConcatFromOut(~start, stop); return false }
            unsafeToBreakFromOut(start, stop)
        } else { unsafeToBreak(idx, end) }
        let list = records ?? r.records(v.bytes, isChained: isChained)
        applyRecords(list.at, list.count, inputCount: count, end: end, v, font)
        return true
    }

    /// Looks at the glyph before and the next three. The arguments say what rules call a glyph in each part.
    @inline(__always)
    private mutating func surroundings(_ v: borrowing LayoutView<some RuleAccess>, before: (UInt32) -> Int, input: (UInt32) -> Int, after: (UInt32) -> Int) -> Surroundings {
        var s = Surroundings()
        let syllable = syllableScope
        // Where there is no glyph, only rules match that need none. Where there is one that may be stepped over, nothing is known from there on.
        let k = previous(backtrackLen, EveryGlyph(), 0, context: true, syllable: syllable, v)
        if k >= 0 {
            let g = outInfo(k)
            if iter.context.skips(g, v) == .no { s.context[0] = RulePrints.context(before(g.codepoint)) } else { s.open[0] = 255 }
        }
        var at = idx
        for i in 1..<4 {
            at = next(at, EveryGlyph(), 0, context: true, syllable: syllable, v)
            if at < 0 { break }
            if iter.context.skips(info[at], v) != .no { for j in i..<4 { s.open[j] = 255 }; break }
            let g = info[at].codepoint
            s.input[i] = RulePrints.input(input(g)); s.context[i] = RulePrints.context(after(g))
        }
        return s
    }

    private struct Glance {
        var isOn = false
        var first = -1, firstEnd = 0
        var second = -1, secondEnd = 0
        var unsafeTo = -1
    }
    private mutating func glance(_ v: borrowing LayoutView<some RuleAccess>) -> Glance {
        var g = Glance()
        let syllable = syllableScope
        let a = next(idx, EveryGlyph(), 0, context: true, syllable: syllable, v)
        if a < 0 { g.isOn = true; g.firstEnd = ~a; return g }
        if iter.context.skips(info[a], v) != .no { return g }
        g.first = Int(info[a].codepoint)
        g.firstEnd = a &+ 1
        let b = next(a, EveryGlyph(), 0, context: true, syllable: syllable, v)
        if b >= 0 {
            if iter.context.skips(info[b], v) != .no { return Glance() }
            g.second = Int(info[b].codepoint)
            g.secondEnd = b &+ 1
        }
        g.isOn = true
        return g
    }

    /// Tries every rule of a set, first glancing at the next two glyphs to rule most of them out. `input` and the like make
    /// matchers of places in the font, `key` and the like say what rules call a glyph.
    @inline(always)
    private mutating func applyRules<B: GlyphMatcher, I: GlyphMatcher, L: GlyphMatcher>(
        _ set: Int, prints: Int, isChained: Bool, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont,
        before: (Int) -> B, input: (Int) -> I, after: (Int) -> L,
        beforeKey: (UInt32) -> Int, key: (UInt32) -> Int, afterKey: (UInt32) -> Int
    ) -> Bool {
        let n = v.bytes.u16(set)
        if !v.isIndexed { patience &-= n / 4 }
        func rule(_ i: Int, _ b: borrowing FontBytes) -> Rule { Rule(b, set &+ b.u16(set &+ 2 &+ i &* 2), isChained: isChained) }
        // Whoever wants to know what was looked at has to have everything looked at.
        if v.isIndexed, n >= RulePrints.fewest, v.ruleSets[prints] != 0, !options.contains(.produceUnsafeToConcat) {
            let around = surroundings(v, before: beforeKey, input: key, after: afterKey)
            var block = Int(v.ruleSets[prints]) &- 1, base = 0
            while base < n {
                var found = around.candidates(v.rulePrints[block])
                while found != 0 {
                    let i = base &+ found.trailingZeroBitCount
                    found &= found &- 1
                    if i >= n { return false }
                    let r = rule(i, v.bytes)
                    if apply(r, isChained: isChained, before: before(r.before), input: input(r.input), after: after(r.after), v, font) { return true }
                }
                block &+= 1; base &+= 16
            }
            return false
        }
        var glance = Glance()
        if n > 4 { glance = self.glance(v) }
        var i = 0
        while i < n {
            let r = rule(i, v.bytes), mIn = input(r.input), mLook = after(r.after), count = max(1, r.inputCount), nLook = r.afterCount
            i &+= 1
            if glance.isOn {
                if glance.first < 0 {
                    if count > 1 || nLook > 0 { glance.unsafeTo = glance.firstEnd; continue }
                } else if count > 1 ? !mIn.matches(UInt32(glance.first), at: 0, v)
                                    : nLook > 0 && !mLook.matches(UInt32(glance.first), at: 0, v) {
                    if glance.unsafeTo < 0 { glance.unsafeTo = glance.firstEnd }
                    if count > 1 {
                        // Neighbouring rules tend to start alike.
                        let value = v.bytes.u16(r.input)
                        while i < n {
                            let at = set &+ v.bytes.u16(set &+ 2 &+ i &* 2), own = isChained ? at &+ 2 &+ v.bytes.u16(at) &* 2 : at
                            if v.bytes.u16(own) <= 1 || v.bytes.u16(own &+ (isChained ? 2 : 4)) != value { break }
                            i &+= 1
                        }
                    }
                    continue
                } else if glance.second >= 0,
                          count > 2 ? !mIn.matches(UInt32(glance.second), at: 1, v)
                                    : nLook > 2 &- count && !mLook.matches(UInt32(glance.second), at: 2 &- count, v) {
                    glance.unsafeTo = glance.secondEnd
                    continue
                }
            }
            if apply(r, isChained: isChained, before: before(r.before), input: mIn, after: mLook, v, font) {
                if glance.unsafeTo >= 0 { unsafeToConcat(idx, glance.unsafeTo) }
                return true
            }
        }
        if glance.unsafeTo >= 0 { unsafeToConcat(idx, glance.unsafeTo) }
        return false
    }

    @inline(always)
    private mutating func glyphRules(_ s: LayoutSubtable, _ param: Int, isChained: Bool, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let o = Int(s.offset)
        return applyRules(o &+ v.bytes.u16(o &+ 6 &+ param &* 2), prints: Int(s.sets) &+ param, isChained: isChained, v, font,
                          before: { GlyphList(offset: $0) }, input: { GlyphList(offset: $0) }, after: { GlyphList(offset: $0) },
                          beforeKey: { Int($0) }, key: { Int($0) }, afterKey: { Int($0) })
    }
    @inline(always)
    private mutating func classRules(_ s: LayoutSubtable, _ param: Int, isChained: Bool, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let o = Int(s.offset), a = s.a, b = s.b, c = s.c
        return applyRules(o &+ v.bytes.u16(o &+ (isChained ? 12 : 8) &+ param &* 2), prints: Int(s.sets) &+ param, isChained: isChained, v, font,
                          before: { ClassList(offset: $0, map: a) }, input: { ClassList(offset: $0, map: b) }, after: { ClassList(offset: $0, map: c) },
                          beforeKey: { v.value(a, $0) }, key: { v.value(b, $0) }, afterKey: { v.value(c, $0) })
    }

    @inline(always)
    private mutating func setRule(_ s: LayoutSubtable, isChained: Bool, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let first = Int(s.sets), n0 = Int(s.n0), n1 = Int(s.n1)
        let l = v.isIndexed ? (before: first, input: first &+ n0, after: first &+ n0 &+ n1 &- 1) : s.setLists()
        return apply(Rule(n0, n1, Int(s.n2)), isChained: isChained, records: (Int(s.offset), Int(s.n3)), before: SetList(first: l.before, base: first),
                     input: SetList(first: l.input, base: first), after: SetList(first: l.after, base: first), v, font)
    }

    // MARK: - Positioning

    /// Adds a value record to a glyph's position. Returns whether any value was non-zero.
    @inline(__always)
    private mutating func adjust(
        _ i: Int, format: Int, at values: Int, base: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) -> Bool {
        if format == 4 {
            guard direction.isHorizontal else { return false }
            let x = v.bytes.i16(values)
            if x == 0 { return false }
            pos[i].xAdvance &+= font.scaleX(x)
            return true
        }
        return adjustSlow(i, format: format, at: values, base: base, v, font)
    }
    private mutating func adjustSlow(
        _ i: Int, format: Int, at values: Int, base: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) -> Bool {
        var at = values, any = false
        var p = pos[i]
        let horizontal = direction.isHorizontal
        if format & 1 != 0 { let x = v.bytes.i16(at); at &+= 2; any = any || x != 0; p.xOffset &+= font.scaleX(x) }
        if format & 2 != 0 { let y = v.bytes.i16(at); at &+= 2; any = any || y != 0; p.yOffset &+= font.scaleY(y) }
        if format & 4 != 0 {
            if horizontal { let x = v.bytes.i16(at); any = any || x != 0; p.xAdvance &+= font.scaleX(x) }
            at &+= 2
        }
        if format & 8 != 0 {
            if !horizontal { let y = v.bytes.i16(at); any = any || y != 0; p.yAdvance &-= font.scaleY(y) }
            at &+= 2
        }
        if format & 0xF0 != 0, font.usesDevices {
            let varies = !font.coordinates.isEmpty, useX = font.xPPEM != 0 || varies, useY = font.yPPEM != 0 || varies
            func d(_ use: Bool, vertical: Bool) -> Int32 {
                let rel = v.bytes.u16(at)
                guard use, rel != 0 else { return 0 }
                any = true
                return units(v.delta(base &+ rel, font, vertical: vertical))
            }
            if format & 0x10 != 0 { p.xOffset &+= d(useX, vertical: false); at &+= 2 }
            if format & 0x20 != 0 { p.yOffset &+= d(useY, vertical: true); at &+= 2 }
            if format & 0x40 != 0 { p.xAdvance &+= d(useX && horizontal, vertical: false); at &+= 2 }
            if format & 0x80 != 0 { p.yAdvance &-= d(useY && !horizontal, vertical: true); at &+= 2 }
        }
        pos[i] = p
        return any
    }

    /// Kerns the current glyph and the one at `second`, if the subtable has the pair.
    @inline(__always)
    private mutating func pair(
        _ s: LayoutSubtable, _ param: Int, _ second: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) -> Bool {
        let f1 = Int(s.n0), f2 = Int(s.n1), size1 = (f1 & 0xFF).nonzeroBitCount &* 2, size = size1 &+ (f2 & 0xFF).nonzeroBitCount &* 2
        let glyph = info[second].codepoint
        var values = 0, base = Int(s.offset)
        if s.kind == .pair2 {
            let c2 = v.value(s.b, glyph)
            if param < Int(s.n2), c2 < Int(s.n3) { values = base &+ size &* (param &* Int(s.n3) &+ c2) }
            base = Int(s.sets)
        } else if param < Int(s.n2) {
            base &+= v.bytes.u16(base &+ 10 &+ param &* 2)
            // Without branches: where the search goes is a coin toss each time.
            let stride = 2 &+ size
            var at = base &+ 2, n = v.bytes.u16(base)
            while n > 1 {
                let half = n &>> 1, middle = at &+ half &* stride
                at = v.bytes.u16(middle) <= Int(glyph) ? middle : at
                n &-= half
            }
            if n == 1, v.bytes.u16(at) == Int(glyph) { values = at &+ 2 }
        }
        if values == 0 { unsafeToConcat(idx, second &+ 1); return false }
        let one = f1 != 0 && adjust(idx, format: f1, at: values, base: base, v, font)
        let two = f2 != 0 && adjust(second, format: f2, at: values &+ size1, base: base, v, font)
        if one || two { unsafeToBreak(idx, second &+ 1) } else { unsafeToConcat(idx, second &+ 1) }
        if f2 != 0 { unsafeToBreak(idx, second &+ 2) }
        idx = f2 != 0 ? second &+ 1 : second
        return true
    }

    /// `run` for lookups that only kern, which is most of the positioning work in most scripts.
    private mutating func runPairs(_ l: LayoutLookup, bit: UInt64, checksSecond: Bool, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) {
        let first = Int(l.firstSubtable)
        while successful {
            idx = nextStart(l, bit, checksSecond: checksSecond, v)
            if idx >= len { return }
            let k = next(idx, AnyGlyph(), 0, context: false, syllable: 0, v)
            if k < 0 { unsafeToConcat(idx, ~k); idx &+= 1; continue }
            var c = v.candidate(l.dispatch, info[idx].codepoint)
            if c &>> 31 != 0 {
                if !pair(v.subtables[first &+ Int(c &>> 16 & 0x7FFF)], Int(c & 0xFFFF), k, v, font) { idx &+= 1 }
                continue
            }
            if c == 0 { idx &+= 1; continue }
            var i = Int(c) &- 1
            repeat {
                c = v.candidates[i]; i &+= 1
                if pair(v.subtables[first &+ Int(c &>> 16 & 0x7FFF)], Int(c & 0xFFFF), k, v, font) { break }
                if c &>> 31 != 0 { idx &+= 1; break }
            } while successful
        }
    }

    private func anchor(_ at: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> (x: Float, y: Float) {
        var x = font.scaleX(Float(v.bytes.i16(at &+ 2))), y = font.scaleY(Float(v.bytes.i16(at &+ 4)))
        if v.bytes.u16(at) == 3, font.usesDevices {
            let varies = !font.coordinates.isEmpty
            let dx = v.bytes.u16(at &+ 6), dy = v.bytes.u16(at &+ 8)
            if dx != 0, font.xPPEM != 0 || varies { x += v.delta(at &+ dx, font, vertical: false) }
            if dy != 0, font.yPPEM != 0 || varies { y += v.delta(at &+ dy, font, vertical: true) }
        }
        return (x, y)
    }

    private mutating func attachMark(
        to target: Int, markArray: Int, mark: Int, matrix: Int, row: Int, classes: Int,
        _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont
    ) -> Bool {
        guard mark < v.bytes.u16(markArray) else { return false }
        let record = markArray &+ 2 &+ mark &* 4
        let cls = v.bytes.u16(record)
        guard row < v.bytes.u16(matrix), cls < classes else { return false }
        let rel = v.bytes.u16(matrix &+ 2 &+ (row &* classes &+ cls) &* 2)
        guard rel != 0 else { return false }
        unsafeToBreak(target, idx &+ 1)
        let m = anchor(markArray &+ v.bytes.u16(record &+ 2), v, font), b = anchor(matrix &+ rel, v, font)
        let horizontal = direction.isHorizontal
        // If the target hangs on a cursive chain, start from where the chain has put it so far.
        var cross = horizontal ? pos[target].yOffset : pos[target].xOffset
        var k = target, steps = 0
        while steps &+ 1 < len, pos[k].attachType & 2 != 0, pos[k].attachChain != 0 {
            let parent = k &+ Int(pos[k].attachChain)
            if parent < 0 || parent >= len { break }
            k = parent
            cross &+= horizontal ? pos[k].yOffset : pos[k].xOffset
            steps &+= 1
        }
        charge(steps)
        if let chain = Int16(exactly: target &- idx) {
            var p = pos[idx]
            p.attachChain = chain
            p.attachType = 1
            p.xOffset = units(b.x - m.x)
            p.yOffset = units(b.y - m.y)
            if horizontal { p.yOffset &+= cross } else { p.xOffset &+= cross }
            pos[idx] = p
            scratch.insert(.gposAttachment)
        } else {
            pos[idx].attachChain = 0
        }
        idx &+= 1
        return true
    }

    /// The glyph a mark sits on: the closest one before it that isn't a mark.
    private mutating func findBase(_ s: LayoutSubtable, ligature: Bool, _ v: borrowing LayoutView<some RuleAccess>) -> Int {
        iter.inputProps = LookupFlag.ignoreMarks
        if iter.lastBaseUntil > idx { iter.lastBaseUntil = 0; iter.lastBase = -1 }
        var j = idx
        let filter = iter.input
        while j > iter.lastBaseUntil {
            var m = Self.match(info[j &- 1], AnyGlyph(), 0, filter, syllable: 0, v)
            if m == .yes, !acceptsMarks(j &- 1, ligature: ligature), v.value(s.a, info[j &- 1].codepoint) == 0 { m = .skip }
            if m != .skip { iter.lastBase = m == .yes ? j &- 1 : -1; break }
            j &-= 1
        }
        charge(idx &- j)
        guard successful else { return -1 }
        iter.lastBaseUntil = idx
        if iter.lastBase < 0 { unsafeToConcatFromOut(0, idx &+ 1); return -1 }
        return iter.lastBase
    }

    /// Only the first glyph of a multiplied sequence carries marks, unless the sequence was broken up since.
    private func acceptsMarks(_ i: Int, ligature: Bool) -> Bool {
        let g = info[i]
        if !g.isMultiplied || g.ligComponent == 0 { return true }
        if ligature { return false }
        if i == 0 { return true }
        let p = info[i &- 1]
        return p.isMarkGlyph || !p.isMultiplied || g.ligID != p.ligID || g.ligComponent != p.ligComponent &+ 1
    }

    private mutating func markToMark(_ s: LayoutSubtable, _ mark: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        iter.inputProps = iter.props & ~LookupFlag.ignoreAny
        let j = previous(idx, AnyGlyph(), 0, context: false, syllable: 0, v)
        if j < 0 { unsafeToConcatFromOut(~j, idx &+ 1); return false }
        let a = info[idx], b = info[j]
        guard b.isMarkGlyph else { unsafeToConcatFromOut(j, idx &+ 1); return false }
        let id1 = a.ligID, id2 = b.ligID, c1 = a.ligComponent, c2 = b.ligComponent
        // Same base or same ligature component, or one of the two is itself a ligature of marks.
        let good = id1 == id2 ? id1 == 0 || c1 == c2 : (id1 > 0 && c1 == 0) || (id2 > 0 && c2 == 0)
        let row = good ? v.value(s.a, b.codepoint) : 0
        if row == 0 { unsafeToConcatFromOut(j, idx &+ 1); return false }
        let o = Int(s.offset)
        return attachMark(to: j, markArray: o &+ v.bytes.u16(o &+ 8), mark: mark, matrix: o &+ v.bytes.u16(o &+ 10),
                          row: row &- 1, classes: Int(s.n0), v, font)
    }

    private mutating func cursive(_ s: LayoutSubtable, _ index: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let i = previous(idx, AnyGlyph(), 0, context: false, syllable: 0, v)
        if i < 0 { unsafeToConcatFromOut(~i, idx &+ 1); return false }
        let o = Int(s.offset)
        let other = v.value(s.a, info[i].codepoint)
        let exitAt = other == 0 || other > Int(s.n0) ? 0 : v.bytes.u16(o &+ 8 &+ (other &- 1) &* 4)
        if exitAt == 0 { unsafeToConcatFromOut(i, idx &+ 1); return false }
        let j = idx
        unsafeToBreak(i, j &+ 1)
        let exit = anchor(o &+ exitAt, v, font), entry = anchor(o &+ v.bytes.u16(o &+ 6 &+ index &* 4), v, font)
        func r(_ f: Float) -> Int32 { units(f) }
        var pi = pos[i], pj = pos[j]
        // Advance: make the exit of the first glyph meet the entry of the second.
        switch direction {
        case .leftToRight:
            pi.xAdvance = r(exit.x) &+ pi.xOffset
            let d = r(entry.x) &+ pj.xOffset
            pj.xAdvance &-= d; pj.xOffset &-= d
        case .rightToLeft:
            let d = r(exit.x) &+ pi.xOffset
            pi.xAdvance &-= d; pi.xOffset &-= d
            pj.xAdvance = r(entry.x) &+ pj.xOffset
        case .topToBottom:
            pi.yAdvance = r(exit.y) &+ pi.yOffset
            let d = r(entry.y) &+ pj.yOffset
            pj.yAdvance &-= d; pj.yOffset &-= d
        case .bottomToTop:
            let d = r(exit.y) &+ pi.yOffset
            pi.yAdvance &-= d; pi.yOffset &-= d
            pj.yAdvance = r(entry.y)
        default: break
        }
        pos[i] = pi; pos[j] = pj
        // Cross-stream: hang one glyph on the other. Which one stays on the baseline depends on the lookup.
        var child = i, parent = j
        var x = r(entry.x - exit.x), y = r(entry.y - exit.y)
        if iter.props & LookupFlag.rightToLeft == 0 { swap(&child, &parent); x = 0 &- x; y = 0 &- y }
        reverseCursive(child, newParent: parent)
        let horizontal = direction.isHorizontal
        if let chain = Int16(exactly: parent &- child) {
            pos[child].attachChain = chain
            pos[child].attachType = 2
            scratch.insert(.gposAttachment)
            if horizontal { pos[child].yOffset = y } else { pos[child].xOffset = x }
            // Two glyphs can't hang on each other.
            if pos[parent].attachChain == 0 &- chain {
                pos[parent].attachChain = 0
                if horizontal { pos[parent].yOffset = 0 } else { pos[parent].xOffset = 0 }
            }
        } else { pos[child].attachChain = 0 }
        idx &+= 1
        return true
    }

    /// `start` is about to get a new parent, so turn around the chain it was hanging on.
    private mutating func reverseCursive(_ start: Int, newParent: Int) {
        let horizontal = direction.isHorizontal
        var i = start, link = pos[start]
        guard link.attachChain != 0, link.attachType & 2 != 0 else { return }
        pos[start].attachChain = 0
        for _ in 0...64 {
            let chain = Int(link.attachChain), j = i &+ chain
            guard chain != 0, link.attachType & 2 != 0, j >= 0, j < len, j != newParent, chain != -32768 else { return }
            let following = pos[j]
            if horizontal { pos[j].yOffset = 0 &- link.yOffset } else { pos[j].xOffset = 0 &- link.xOffset }
            pos[j].attachChain = Int16(truncatingIfNeeded: 0 &- chain)
            pos[j].attachType = link.attachType
            i = j
            link = following
        }
    }

    // MARK: - Dispatch

    @inline(__always)
    mutating func applyLookup(_ l: LayoutLookup, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let c = v.candidate(l.dispatch, info[idx].codepoint)
        if c == 0 { return false }
        let first = Int(l.firstSubtable)
        if c &>> 31 != 0 { return apply(v.subtables[first &+ Int(c &>> 16 & 0x7FFF)], Int(c & 0xFFFF), v, font) }
        var i = Int(c) &- 1
        if l.filter != 0, !options.contains(.produceUnsafeToConcat) { return applyFiltered(l, i, v, font) }
        while true {
            let e = v.candidates[i]
            if apply(v.subtables[first &+ Int(e &>> 16 & 0x7FFF)], Int(e & 0xFFFF), v, font) { return true }
            if e &>> 31 != 0 || !successful { return false }
            i &+= 1
        }
    }

    /// `param` is the current glyph's coverage index, or its class for class-based contexts and pairs.
    mutating func apply(_ s: LayoutSubtable, _ param: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let o = Int(s.offset)
        switch s.kind {
        case .singleDelta:
            substitute(UInt32((Int(info[idx].codepoint) &+ v.bytes.u16(o &+ 4)) & 0xFFFF), v)
            return true
        case .singleList:
            substitute(UInt32(v.bytes.u16(o &+ 6 &+ param &* 2)), v)
            return true
        case .multiple:
            let rel = param < v.bytes.u16(o &+ 4) ? v.bytes.u16(o &+ 6 &+ param &* 2) : 0
            if rel == 0 { deleteGlyph() } else { multiply(o &+ rel, v) }
            return true
        case .alternate:
            return alternate(o &+ v.bytes.u16(o &+ 6 &+ param &* 2), v)
        case .ligature:
            return ligatureSet(o &+ v.bytes.u16(o &+ 6 &+ param &* 2), v)
        case .reverseChain:
            // Only meaningful at the top level.
            guard iter.nesting == 64 else { return false }
            let sets = Int(s.sets), l = v.isIndexed ? (before: sets, input: 0, after: sets &+ Int(s.n0)) : s.setLists()
            let start = matchBacktrack(Int(s.n0), SetList(first: l.before, base: sets), v)
            if start < 0 { unsafeToConcatFromOut(~start, 0); return false }
            let end = matchLookahead(Int(s.n2), SetList(first: l.after, base: sets), from: idx &+ 1, v)
            if end < 0 { unsafeToConcatFromOut(start, ~end); return false }
            unsafeToBreakFromOut(start, end)
            let g = UInt32(v.bytes.u16(o &+ param &* 2))
            setClass(g, v)
            info[idx].codepoint = g
            return true

        case .context1:
            return glyphRules(s, param, isChained: false, v, font)
        case .chain1: return glyphRules(s, param, isChained: true, v, font)
        case .context2: return classRules(s, param, isChained: false, v, font)
        case .chain2: return classRules(s, param, isChained: true, v, font)
        case .context3: return setRule(s, isChained: false, v, font)
        case .chain3: return setRule(s, isChained: true, v, font)

        case .adjust1:
            _ = adjust(idx, format: Int(s.n0), at: o &+ 6, base: o, v, font)
            idx &+= 1
            return true
        case .adjust2:
            _ = adjust(idx, format: Int(s.n0), at: o &+ 8 &+ param &* (Int(s.n0) & 0xFF).nonzeroBitCount &* 2, base: o, v, font)
            idx &+= 1
            return true
        case .pair1, .pair2:
            let k = next(idx, AnyGlyph(), 0, context: false, syllable: 0, v)
            if k < 0 { unsafeToConcat(idx, ~k); return false }
            return pair(s, param, k, v, font)
        case .cursive: return cursive(s, param, v, font)
        case .markBase:
            let b = findBase(s, ligature: false, v)
            if b < 0 { return false }
            let row = v.value(s.a, info[b].codepoint)
            if row == 0 { unsafeToConcatFromOut(b, idx &+ 1); return false }
            return attachMark(to: b, markArray: o &+ v.bytes.u16(o &+ 8), mark: param, matrix: o &+ v.bytes.u16(o &+ 10),
                              row: row &- 1, classes: Int(s.n0), v, font)
        case .markLigature:
            let b = findBase(s, ligature: true, v)
            if b < 0 { return false }
            let row = v.value(s.a, info[b].codepoint)
            let list = o &+ v.bytes.u16(o &+ 10)
            let rel = row == 0 || row > v.bytes.u16(list) ? 0 : v.bytes.u16(list &+ row &* 2)
            let n = rel == 0 ? 0 : v.bytes.u16(list &+ rel)
            if n == 0 { unsafeToConcatFromOut(b, idx &+ 1); return false }
            let id = info[b].ligID, component = info[idx].ligComponent
            let k = id != 0 && id == info[idx].ligID && component > 0 ? min(n, component) &- 1 : n &- 1
            return attachMark(to: b, markArray: o &+ v.bytes.u16(o &+ 8), mark: param, matrix: list &+ rel,
                              row: k, classes: Int(s.n0), v, font)
        case .markMark: return markToMark(s, param, v, font)
        }
    }

    // MARK: - Running lookups

    mutating func updateDigest(_ v: borrowing LayoutView<some RuleAccess>) {
        if !v.isIndexed { seen = GlyphDigest(); for i in 0..<len { seen.insert(info[i].codepoint) }; return }
        var d = LookupBits()
        ensureLane()
        for i in 0..<len {
            let bits = v.bits(info[i].codepoint)
            d |= bits
            lane[i] = bits.first
        }
        if isMidway, separate { for i in 0..<outLen { d |= v.bits(out[i].codepoint) } }
        digest = d
        laneIsCurrent = true
    }

    /// Applies one lookup to the whole buffer.
    mutating func run(_ l: LayoutLookup, bit: UInt64, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) {
        // Rules that fail for want of a second glyph leave no trace, except in the flags for text that is concatenated.
        let checksSecond = l.needsSecond && !options.contains(.produceUnsafeToConcat)
        guard isMidway || len > 0 && iter.mask != 0 && (!checksSecond || digest.second & bit != 0) else { return }
        charge(len / 16)
        guard successful else { if isMidway { isMidway = false; if !iter.gpos { sync() } }; return }
        iter.setProps(l.props)
        iter.lastBase = -1; iter.lastBaseUntil = 0
        if l.isReverse {
            idx = len &- 1
            while idx >= 0, successful {
                let g = info[idx]
                if v.bits(g.codepoint).first & bit != 0, g.mask & iter.mask != 0, GlyphFilter.passes(g, l.props, v) {
                    _ = applyLookup(l, v, font)
                }
                idx &-= 1
            }
            idx = 0
            return
        }
        if !laneIsCurrent { updateLane(from: 0, v); laneIsCurrent = true }
        laneIsBroken = false
        if !isMidway { if iter.gpos { idx = 0 } else { clearOutput() } }
        // What came before the current glyph may be in `out` already, which the lane doesn't know.
        let wasMidway = isMidway
        isMidway = false
        if l.isPairs { runPairs(l, bit: bit, checksSecond: checksSecond, v, font); return }
        while successful {
            if laneIsBroken { updateLane(from: idx, v); laneIsBroken = false }
            let j = nextStart(l, bit, checksSecond: checksSecond, v)
            if j > idx { if iter.gpos { idx = j } else { nextGlyphs(j &- idx) } }
            if idx >= len || !successful { break }
            if !applyLookup(l, v, font) { if iter.gpos { idx &+= 1 } else { nextGlyph() } }
        }
        if !iter.gpos { sync() }
        if wasMidway { laneIsCurrent = false }
    }

    private mutating func updateLane(from start: Int, _ v: borrowing LayoutView<some RuleAccess>) {
        ensureLane()
        for i in start..<len { lane[i] = v.bits(info[i].codepoint).first }
    }

    /// The first glyph from `idx` on where the lookup could act.
    @inline(always)
    private func nextStart(_ l: LayoutLookup, _ bit: UInt64, checksSecond: Bool, _ v: borrowing LayoutView<some RuleAccess>) -> Int {
        let glyphs = info.span, mask = iter.mask, props = l.props, n = len
        let lane = lane.span.extracting(first: n)
        var j = idx
        while j < lane.count {
            if lane[j] & bit == 0 { j &+= 1; continue }
            let g = glyphs[j]
            j &+= 1
            guard g.mask & mask != 0, GlyphFilter.passes(g, props, v) else { continue }
            if checksSecond {
                if j == n { return n }
                let next = glyphs[j]
                if v.bits(next.codepoint).second & bit == 0, next.unicodeProps & GlyphInfo.UProps.ignorable == 0,
                   GlyphFilter.passes(next, props, v) { continue }
            }
            return j &- 1
        }
        return n
    }

    // MARK: - Attachment

    /// Turns offsets relative to an attachment target into offsets relative to the pen.
    mutating func finishOffsets() {
        guard scratch.contains(.gposAttachment) else { return }
        if direction.isForward {
            var i = 0
            while i < len, successful { if pos[i].attachChain != 0 { propagate(i, 64) }; i &+= 1 }
        } else {
            var i = len
            while i > 0, successful { i &-= 1; if pos[i].attachChain != 0 { propagate(i, 64) } }
        }
    }

    private mutating func propagate(_ i: Int, _ depth: Int) {
        let chain = Int(pos[i].attachChain), type = pos[i].attachType
        pos[i].attachChain = 0
        let j = i &+ chain
        guard j >= 0, j < len, depth > 0 else { return }
        if pos[j].attachChain != 0 { propagate(j, depth &- 1) }
        let horizontal = direction.isHorizontal, forward = direction.isForward
        if type & 2 != 0 {
            if horizontal { pos[i].yOffset &+= pos[j].yOffset } else { pos[i].xOffset &+= pos[j].xOffset }
            return
        }
        var x = pos[i].xOffset, y = pos[i].yOffset
        if horizontal { x &+= pos[j].xOffset } else { y &+= pos[j].yOffset }
        charge(abs(i &- j))
        guard successful else { return }
        // Undo the pen movement between the two glyphs.
        let lo = min(i, j) &+ (forward ? 0 : 1), hi = max(i, j) &+ (forward ? 0 : 1)
        var ax: Int32 = 0, ay: Int32 = 0
        for k in lo..<hi { ax &+= pos[k].xAdvance; ay &+= pos[k].yAdvance }
        if (j < i) == forward { x &-= ax; y &-= ay } else { x &+= ax; y &+= ay }
        pos[i].xOffset = x; pos[i].yOffset = y
    }
}
