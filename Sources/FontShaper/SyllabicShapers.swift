// FontShaper/SyllabicShapers.swift
// Scripts written in syllables whose parts are stored in spoken order and drawn in another: the Indic scripts, Khmer,
// Myanmar and everything covered by the Universal Shaping Engine.

import FontCore
import FontParser
import FontUnicode

// MARK: - Categories

/// Indic, Khmer and Myanmar character categories.
private enum Cat {
    static let consonant: UInt8 = 1, vowel: UInt8 = 2, nukta: UInt8 = 3, halant: UInt8 = 4, zwnj: UInt8 = 5, zwj: UInt8 = 6
    static let matra: UInt8 = 7, syllableModifier: UInt8 = 8, vedic: UInt8 = 9, placeholder: UInt8 = 10, dottedCircle: UInt8 = 11
    static let registerShifter: UInt8 = 12, postMatra: UInt8 = 13, repha: UInt8 = 14, ra: UInt8 = 15, medial: UInt8 = 16
    static let consonantWithStacker: UInt8 = 18, vowelBelow: UInt8 = 21, vowelPre: UInt8 = 22
    static let asat: UInt8 = 32, medialRa: UInt8 = 36, variationSelector: UInt8 = 40

    static let joiners: UInt64 = 1 &<< 5 | 1 &<< 6
    static let halants: UInt64 = 1 &<< 4
    static let matras: UInt64 = 1 &<< 7 | 1 &<< 13
    static let indicConsonants: UInt64 = 1 &<< 1 | 1 &<< 2 | 1 &<< 10 | 1 &<< 11 | 1 &<< 15 | 1 &<< 16 | 1 &<< 18
    static let myanmarConsonants: UInt64 = 1 &<< 1 | 1 &<< 2 | 1 &<< 10 | 1 &<< 11 | 1 &<< 15 | 1 &<< 18
}

private enum Pos {
    static let start: UInt8 = 0, reph: UInt8 = 1, preMatra: UInt8 = 2, preConsonant: UInt8 = 3, base: UInt8 = 4, afterMain: UInt8 = 5
    static let beforeSub: UInt8 = 7, below: UInt8 = 8, afterSub: UInt8 = 9, beforePost: UInt8 = 10, post: UInt8 = 11
    static let afterPost: UInt8 = 12, modifier: UInt8 = 13, end: UInt8 = 14
}

/// Universal Shaping Engine categories.
private enum USE {
    static let base: UInt8 = 1, baseOther: UInt8 = 5, cgj: UInt8 = 6, halant: UInt8 = 12, zwnj: UInt8 = 14, repha: UInt8 = 18
    static let vowelPre: UInt8 = 22, vowelModifierPre: UInt8 = 23, consonantWithStacker: UInt8 = 43
    static let invisibleStacker: UInt8 = 44, halantOrVowelModifier: UInt8 = 53
    static let postBase: UInt64 = 0x1FF &<< 22 | 7 &<< 33 | 7 &<< 37 | 7 &<< 45
}

enum IndicFeature {
    static var tags: InlineArray<17, Tag> {
        [.nukt, .akhn, .rphf, .rkrf, .pref, .blwf, .abvf, .half, .pstf, .vatu, .cjct, .`init`, .pres, .abvs, .blws, .psts, .haln]
    }
    /// Features up to here run one at a time, before final reordering.
    static let basicCount = 11
    static func isGlobal(_ i: Int) -> Bool { 0x1F60B &>> i & 1 != 0 }
}

// MARK: - Plan

/// The lookups of one feature's stage, to ask whether the font has a form for a sequence.
struct FormQuery: BitwiseCopyable, Sendable {
    var start: Int32 = 0
    var end: Int32 = 0
}

struct SyllabicPlan: Sendable {
    enum RephMode: UInt8 { case implicit, explicit, logical }

    var rphf: UInt32 = 0
    var pref: UInt32 = 0
    var blwf: UInt32 = 0
    var abvf: UInt32 = 0
    var half: UInt32 = 0
    var pstf: UInt32 = 0
    var initial: UInt32 = 0
    var cfar: UInt32 = 0
    /// isol, init, medi, fina for scripts that join by syllable.
    var topographical = InlineArray<4, UInt32>(repeating: 0)
    var joinsLikeArabic = false

    var rephMode = RephMode.implicit
    var rephPosition = Pos.beforePost
    var formsBelowBeforeBase = true
    var isOldSpec = false
    var queriesAlone = false
    var virama: UInt32 = 0
    var rphfQuery = FormQuery()
    var prefQuery = FormQuery()
    var blwfQuery = FormQuery()
    var pstfQuery = FormQuery()
    var vatuQuery = FormQuery()
    /// Where the glyphs of the script's own consonants go, from `firstConsonant` on; 0xFF for all others.
    var consonantPositions: [UInt8] = []
    var firstConsonant: UInt32 = 0

    init(
        kind: ShaperKind, script: Script, face: ShapingFace, features f: PlanFeatures, stages: [PlanStage], lookups: [PlanLookup],
        gsubScript: Tag
    ) {
        switch kind {
        case .khmer:
            pref = f.oneMask(.pref); blwf = f.oneMask(.blwf); abvf = f.oneMask(.abvf)
            pstf = f.oneMask(.pstf); cfar = f.oneMask(.cfar)
        case .universal:
            rphf = f.oneMask(.rphf)
            joinsLikeArabic = script.hasCursiveJoining
            for (i, t) in ([.isol, .`init`, .medi, .fina] as [Tag]).enumerated() {
                if let x = f.find(t), !x.isGlobal { topographical[i] = x.oneMask }
            }
        case .indic:
            rphf = f.oneMask(.rphf); pref = f.oneMask(.pref); blwf = f.oneMask(.blwf); abvf = f.oneMask(.abvf)
            half = f.oneMask(.half); pstf = f.oneMask(.pstf); initial = f.oneMask(.`init`)
            var v: UInt32 = 0
            switch script {
            case .devanagari: v = 0x94D
            case .bengali: v = 0x9CD; rephPosition = Pos.afterSub
            case .gurmukhi: v = 0xA4D; rephPosition = Pos.beforeSub
            case .gujarati: v = 0xACD
            case .oriya: v = 0xB4D; rephPosition = Pos.afterMain
            case .tamil: v = 0xBCD; rephPosition = Pos.afterPost
            case .telugu: v = 0xC4D; rephPosition = Pos.afterPost; rephMode = .explicit; formsBelowBeforeBase = false
            case .kannada: v = 0xCCD; rephPosition = Pos.afterPost; formsBelowBeforeBase = false
            case .malayalam: v = 0xD4D; rephPosition = Pos.afterMain; rephMode = .logical
            default: break
            }
            isOldSpec = v != 0 && gsubScript.rawValue & 0xFF != 0x32
            queriesAlone = !isOldSpec && script != .malayalam
            func query(_ t: Tag) -> FormQuery {
                guard let x = f.find(t) else { return FormQuery() }
                let s = Int(x.stage.sub)
                return FormQuery(start: s == 0 ? 0 : Int32(stages[s &- 1].end), end: Int32(stages[s].end))
            }
            rphfQuery = query(.rphf); prefQuery = query(.pref); blwfQuery = query(.blwf)
            pstfQuery = query(.pstf); vatuQuery = query(.vatu)
            virama = v == 0 ? 0 : face.glyph(for: v)
            // Without an index, it is quicker to look when a consonant comes up.
            if virama != 0, let index = face.index { precomputePositions(face, index.program, index.glyphProps, lookups, block: v & ~0x7F) }
        default: break
        }
    }

    private mutating func precomputePositions(_ face: ShapingFace, _ program: borrowing LayoutProgram, _ props: [UInt16], _ lookups: [PlanLookup], block: UInt32) {
        var low = UInt32.max, high: UInt32 = 0
        for u in block..<block &+ 128 where ShapingProperties(u).indicPosition == Pos.base {
            let g = face.glyph(for: u)
            if g != 0 { low = min(low, g); high = max(high, g) }
        }
        guard low <= high, high &- low < 4096 else { return }
        var table = [UInt8](repeating: 0xFF, count: Int(high &- low) &+ 1)
        let data = face.font.data, none: [Float] = []
        let v = LayoutView<Indexed>(data: data, program: program, glyphProps: props, regions: none, hasGlyphClasses: face.hasGlyphClasses, end: face.gsubEnd)
        for u in block..<block &+ 128 where ShapingProperties(u).indicPosition == Pos.base {
            let g = face.glyph(for: u)
            if g != 0 { table[Int(g &- low)] = position(of: g, lookups, v) }
        }
        firstConsonant = low
        consonantPositions = table
    }

    func has(_ q: FormQuery, _ a: UInt32, _ b: UInt32, third c: UInt32? = nil, _ lookups: [PlanLookup], _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        for i in Int(q.start)..<Int(q.end) where v.wouldSubstitute(Int(lookups[i].index), [a, b, c ?? 0], count: c == nil ? 2 : 3, alone: queriesAlone) {
            return true
        }
        return false
    }

    /// A consonant sits wherever the font has a form for it next to a virama.
    func position(of g: UInt32, _ lookups: [PlanLookup], _ v: borrowing LayoutView<some RuleAccess>) -> UInt8 {
        let h = virama
        if has(blwfQuery, h, g, lookups, v) || has(blwfQuery, g, h, lookups, v)
            || has(vatuQuery, h, g, lookups, v) || has(vatuQuery, g, h, lookups, v) { return Pos.below }
        if has(pstfQuery, h, g, lookups, v) || has(pstfQuery, g, h, lookups, v)
            || has(prefQuery, h, g, lookups, v) || has(prefQuery, g, h, lookups, v) { return Pos.post }
        return Pos.base
    }
}

// MARK: - Syllables

protocol SyllableMachine {
    static func next(_ state: Int, _ category: UInt8) -> Int
    static func accept(_ state: Int) -> UInt8
}
extension IndicSyllableMachine: SyllableMachine {
    @inline(__always) static func next(_ s: Int, _ c: UInt8) -> Int { Int(transitions[s &* classCount &+ Int(classes[Int(c & 63)])]) }
    @inline(__always) static func accept(_ s: Int) -> UInt8 { accepts[s] }
}
extension KhmerSyllableMachine: SyllableMachine {
    @inline(__always) static func next(_ s: Int, _ c: UInt8) -> Int { Int(transitions[s &* classCount &+ Int(classes[Int(c & 63)])]) }
    @inline(__always) static func accept(_ s: Int) -> UInt8 { accepts[s] }
}
extension MyanmarSyllableMachine: SyllableMachine {
    @inline(__always) static func next(_ s: Int, _ c: UInt8) -> Int { Int(transitions[s &* classCount &+ Int(classes[Int(c & 63)])]) }
    @inline(__always) static func accept(_ s: Int) -> UInt8 { accepts[s] }
}
extension USESyllableMachine: SyllableMachine {
    @inline(__always) static func next(_ s: Int, _ c: UInt8) -> Int { Int(transitions[s &* classCount &+ Int(classes[Int(c & 63)])]) }
    @inline(__always) static func accept(_ s: Int) -> UInt8 { accepts[s] }
}

extension ShapeBuffer {
    private static var brokenType: UInt8 { 5 }
    private static var otherType: UInt8 { 6 }

    /// Splits the text into the longest syllables a grammar accepts. `isSkipped` characters stay with whatever they follow.
    @inline(__always)
    private mutating func findSyllables<M: SyllableMachine>(
        _ m: M.Type, broken: UInt8, joinerRun: UInt8 = 7, isSkipped: (borrowing ShapeBuffer, Int) -> Bool
    ) {
        func after(_ i: Int) -> Int {
            var k = i &+ 1
            while k < len, isSkipped(self, k) { k &+= 1 }
            return k
        }
        var serial: UInt8 = 1
        var start = after(-1)
        while start < len {
            var state = 1, end = start, type: UInt8 = 0, last = start, p = start
            while p < len {
                state = M.next(state, info[p].category)
                if state == 0 { break }
                let following = after(p)
                let a = M.accept(state)
                if a != 0 { type = a; end = following; last = p }
                p = following
            }
            if end == start { end = after(start); type = 0 }
            if type == joinerRun {
                // Each joiner stands alone, except that the last may start a cluster with what follows.
                for i in start..<last {
                    info[i].syllable = serial &<< 4 | Self.otherType
                    serial = serial == 15 ? 1 : serial &+ 1
                }
                start = last
                continue
            }
            if type == broken { scratch.insert(.brokenSyllable) }
            for i in start..<end { info[i].syllable = serial &<< 4 | type }
            serial = serial == 15 ? 1 : serial &+ 1
            start = end
        }
    }

    @inline(__always)
    private mutating func forEachSyllable(_ body: (inout ShapeBuffer, Int, Int) -> Void) {
        var start = 0
        while start < len {
            let end = syllableEnd(start)
            body(&self, start, end)
            start = end
        }
    }

    /// Makes the pieces of a syllable that is too long distinguishable.
    @inline(__always) private mutating func recordCut(_ start: Int, _ end: Int) {
        if end &- start >= maxSyllable { recordCutSlow(start, end) }
    }
    @inline(never) private mutating func recordCutSlow(_ from: Int, _ cut: Int) {
        var start = from, end = cut
        let syllable = info[start].syllable
        if end == len || info[end].syllable != syllable { return }
        while end < len, info[end].syllable == syllable { end &+= 1 }
        mergeClusters(start, end)
        let before = start > 0 ? info[start &- 1].syllable &>> 4 : 0, own = syllable &>> 4
        var serial: UInt8 = 1, serials: InlineArray<2, UInt8> = [0, 0]
        for j in 0..<2 {
            while serial == before || serial == own { serial &+= 1 }
            serials[j] = serial
            serial &+= 1
        }
        var j = 0
        while end &- start > maxSyllable {
            for i in start..<start &+ maxSyllable { info[i].syllable = serials[j] &<< 4 | syllable & 15 }
            start &+= maxSyllable
            j ^= 1
        }
    }

    /// Gives syllables without a base a dotted circle to sit on. Returns whether glyphs may have been added.
    private mutating func insertDottedCircles(
        _ glyph: UInt32, type: UInt8 = 5, category: UInt8, position: UInt8 = 0, repha: UInt8 = 0xFF, ra: UInt8 = 0xFF, halant: UInt8 = 0xFF
    ) -> Bool {
        guard !options.contains(.doNotInsertDottedCircle), scratch.contains(.brokenSyllable), glyph != 0 else { return false }
        var circle = GlyphInfo.empty
        circle.codepoint = glyph
        circle.category = category
        circle.auxiliary = position
        clearOutput()
        idx = 0
        var last: UInt8 = 0
        while idx < len, successful {
            let syllable = cur.syllable
            guard last != syllable, syllable & 15 == type else { nextGlyph(); continue }
            last = syllable
            circle.cluster = cur.cluster
            circle.mask = cur.mask
            circle.syllable = syllable
            if repha != 0xFF {
                while idx < len, successful, cur.syllable == last, cur.category == repha { nextGlyph() }
            }
            if ra != 0xFF, idx &+ 1 < len, successful, cur.category == ra, info[idx &+ 1].syllable == last, info[idx &+ 1].category == halant {
                nextGlyph()
                nextGlyph()
            }
            outputInfo(circle)
        }
        sync()
        return true
    }

    // MARK: - Helpers

    @inline(__always) private func isOne(_ i: Int, of set: UInt64) -> Bool {
        !info[i].isLigated && set &>> UInt64(info[i].category & 63) & 1 != 0
    }
    @inline(__always) private func isCategory(_ i: Int, in set: UInt64) -> Bool { set &>> UInt64(info[i].category & 63) & 1 != 0 }
    @inline(__always) private func isConsonant(_ i: Int) -> Bool { isOne(i, of: Cat.indicConsonants) }
    @inline(__always) private func isJoiner(_ i: Int) -> Bool { isOne(i, of: Cat.joiners) }
    @inline(__always) private func isHalant(_ i: Int) -> Bool { isOne(i, of: Cat.halants) }

    private mutating func unsafeToConcatBefore(_ start: Int, _ plan: ShapePlan) {
        if start == 0 || info[start &- 1].cluster == info[start].cluster { return }
        let i = plan.direction == direction ? start : start &- 1
        unsafeToConcat(i, i &+ 1)
    }

    /// Left matras were sorted into reading order; they are drawn outermost first, each with its own marks.
    private mutating func reverseLeftMatras(_ first: Int, _ last: Int, _ matras: UInt64) {
        guard first < last else { return }
        reverseRange(first, last &+ 1)
        var i = first
        for j in first...last where isCategory(j, in: matras) {
            reverseRange(i, j &+ 1)
            i = j &+ 1
        }
    }

    // MARK: - Indic

    mutating func setIndicCategories<U: UnicodeProvider>(_ unicode: U) {
        for i in 0..<len {
            let p = unicode.shapingProperties(of: info[i].codepoint)
            info[i].category = p.indicCategory
            info[i].auxiliary = p.indicPosition
        }
    }

    mutating func findIndicSyllables(_ plan: ShapePlan) {
        findSyllables(IndicSyllableMachine.self, broken: Self.brokenType) { _, _ in false }
        forEachSyllable { b, start, end in
            b.recordCut(start, end)
            b.unsafeToBreak(start, end)
            if b.info[start].category == Cat.zwj { b.unsafeToConcatBefore(start, plan) }
        }
    }

    mutating func reorderIndicInitially(_ plan: ShapePlan, _ v: borrowing LayoutView<some RuleAccess>) -> Bool {
        let s = plan.syllabic
        if s.virama != 0 {
            for i in 0..<len where info[i].auxiliary == Pos.base {
                let g = info[i].codepoint, k = Int(g &- s.firstConsonant)
                if k < s.consonantPositions.count, s.consonantPositions[k] != 0xFF { info[i].auxiliary = s.consonantPositions[k] }
                else {
                    charge(8)
                    info[i].auxiliary = s.position(of: g, plan.subLookups, v)
                }
            }
        }
        let inserted = insertDottedCircles(plan.face.glyph(for: 0x25CC), category: Cat.dottedCircle, position: Pos.end,
                                           repha: Cat.repha, ra: Cat.ra, halant: Cat.halant)
        var start = 0
        while start < len {
            let end = syllableEnd(start)
            recordCut(start, end)
            switch info[start].syllable & 15 {
            case 1, 2, 3, 5: reorderIndicInitially(start, end, plan, s, v)
            default: break
            }
            start = end
        }
        return inserted
    }

    private mutating func reorderIndicInitially(_ start: Int, _ end: Int, _ plan: ShapePlan, _ s: SyllabicPlan, _ v: borrowing LayoutView<some RuleAccess>) {
        // Kannada: Ra, virama, ZWJ asks for the Ra to keep its form, which fonts expect as Ra, ZWJ, virama.
        if script == .kannada, start &+ 3 <= end, isOne(start, of: 1 &<< UInt64(Cat.ra)), isHalant(start &+ 1),
           isOne(start &+ 2, of: 1 &<< UInt64(Cat.zwj)) {
            mergeClusters(start &+ 1, start &+ 3)
            rotateInfo(from: start &+ 2, to: start &+ 1)
        }

        // Find the base: the last consonant that doesn't have a below-base or post-base form.
        var base = end, hasReph = false, limit = start
        let third = start &+ 2
        if s.rphf != 0, start &+ 3 <= end,
           (s.rephMode == .implicit && !isJoiner(third)) || (s.rephMode == .explicit && info[third].category == Cat.zwj) {
            let a = info[start].codepoint, b = info[start &+ 1].codepoint
            if s.has(s.rphfQuery, a, b, plan.subLookups, v)
                || (s.rephMode == .explicit && s.has(s.rphfQuery, a, b, third: info[third].codepoint, plan.subLookups, v)) {
                limit &+= 2
                while limit < end, isJoiner(limit) { limit &+= 1 }
                base = start
                hasReph = true
            }
        } else if s.rephMode == .logical, info[start].category == Cat.repha {
            limit &+= 1
            while limit < end, isJoiner(limit) { limit &+= 1 }
            base = start
            hasReph = true
        }
        var i = end, seenBelow = false
        repeat {
            i &-= 1
            if isConsonant(i) {
                let p = info[i].auxiliary
                base = i
                if p != Pos.below, p != Pos.post || seenBelow { break }
                if p == Pos.below { seenBelow = true }
            } else if start < i, info[i].category == Cat.zwj, info[i &- 1].category == Cat.halant { break }
        } while i > limit
        // A lone Ra with virama stays a Ra.
        if hasReph, base == start, limit &- base <= 2 { hasReph = false }

        for i in start..<base { info[i].auxiliary = min(Pos.preConsonant, info[i].auxiliary) }
        if base < end { info[base].auxiliary = Pos.base }
        if hasReph { info[start].auxiliary = Pos.reph }

        // Old-style fonts want the first post-base halant after the last consonant.
        if s.isOldSpec, base &+ 1 < end {
            for i in base &+ 1..<end where info[i].category == Cat.halant {
                var j = end &- 1
                while j > i, !(isConsonant(j) || (script == .kannada && info[j].category == Cat.halant)) { j &-= 1 }
                if j > i, info[j].category != Cat.halant { rotateInfo(from: i, to: j) }
                break
            }
        }

        // Nuktas, joiners and halants go with what they follow.
        let attached: UInt64 = Cat.joiners | Cat.halants | 1 &<< UInt64(Cat.nukta) | 1 &<< UInt64(Cat.registerShifter) | 1 &<< UInt64(Cat.medial)
        var last = Pos.start
        for i in start..<end {
            if isCategory(i, in: attached) {
                info[i].auxiliary = last
                if info[i].category == Cat.halant, last == Pos.preMatra {
                    // A halant doesn't move with a left matra.
                    var j = i
                    while j > start {
                        if info[j &- 1].auxiliary != Pos.preMatra { info[i].auxiliary = info[j &- 1].auxiliary; break }
                        j &-= 1
                    }
                }
            } else if info[i].auxiliary != Pos.modifier {
                if info[i].category == Cat.postMatra, i > start, info[i &- 1].category == Cat.syllableModifier {
                    info[i &- 1].auxiliary = info[i].auxiliary
                }
                last = info[i].auxiliary
            }
        }
        // Whatever stands between post-base consonants belongs to the later one.
        if base < end {
            var last = base
            var i = base &+ 1
            while i < end {
                if isConsonant(i) {
                    var j = last &+ 1
                    while j < i { if info[j].auxiliary < Pos.modifier { info[j].auxiliary = info[i].auxiliary }; j &+= 1 }
                    last = i
                } else if isCategory(i, in: Cat.matras) { last = i }
                i &+= 1
            }
        }

        // Sort by position, remembering where everything came from.
        let syllable = info[start].syllable
        for i in start..<end { info[i].syllable = UInt8(truncatingIfNeeded: i &- start) }
        var k = start &+ 1
        while k < end {
            let p = info[k].auxiliary
            var j = k
            while j > start, info[j &- 1].auxiliary > p { j &-= 1 }
            if j != k { rotateInfo(from: k, to: j) }
            k &+= 1
        }
        base = end
        var firstLeft = end, lastLeft = end
        for i in start..<end {
            if info[i].auxiliary == Pos.base { base = i; break }
            if info[i].auxiliary == Pos.preMatra {
                if firstLeft == end { firstLeft = i }
                lastLeft = i
            }
        }
        reverseLeftMatras(firstLeft, lastLeft, Cat.matras)

        // Merge only the clusters of what traded places after the base; what comes before is still going to move.
        if s.isOldSpec { mergeClusters(base, end) }
        else {
            for i in base..<max(base, end) where info[i].syllable != 255 {
                var low = i, high = i, j = start &+ Int(info[i].syllable)
                while j != i {
                    low = min(low, j)
                    high = max(high, j)
                    let next = start &+ Int(info[j].syllable)
                    info[j].syllable = 255
                    j = next
                }
                mergeClusters(max(base, low), high &+ 1)
            }
        }
        for i in start..<end { info[i].syllable = syllable }

        // Features.
        var r = start
        while r < end, info[r].auxiliary == Pos.reph { info[r].mask |= s.rphf; r &+= 1 }
        let before = s.half | (!s.isOldSpec && s.formsBelowBeforeBase ? s.blwf : 0)
        for i in start..<base { info[i].mask |= before }
        let after = s.blwf | s.abvf | s.pstf
        var q = base &+ 1
        while q < end { info[q].mask |= after; q &+= 1 }

        if s.isOldSpec, script == .devanagari {
            // Old-style fonts form eyelash Ra with below-base lookups.
            var i = start
            while i &+ 1 < base {
                if info[i].category == Cat.ra, info[i &+ 1].category == Cat.halant,
                   i &+ 2 == base || info[i &+ 2].category != Cat.zwj {
                    info[i].mask |= s.blwf
                    info[i &+ 1].mask |= s.blwf
                }
                i &+= 1
            }
        }
        if s.pref != 0, base &+ 2 < end {
            var i = base &+ 1
            while i &+ 1 < end {
                if s.has(s.prefQuery, info[i].codepoint, info[i &+ 1].codepoint, plan.subLookups, v) {
                    info[i].mask |= s.pref
                    info[i &+ 1].mask |= s.pref
                    break
                }
                i &+= 1
            }
        }
        // ZWNJ keeps the consonant before it whole.
        var z = start &+ 1
        while z < end {
            if isJoiner(z), info[z].category == Cat.zwnj {
                var j = z
                repeat {
                    j &-= 1
                    info[j].mask &= ~s.half
                } while j > start && !isConsonant(j)
            }
            z &+= 1
        }
    }

    mutating func reorderIndicFinally<U: UnicodeProvider>(_ plan: ShapePlan, _ unicode: U) {
        let s = plan.syllabic
        forEachSyllable { b, start, end in b.reorderIndicFinally(start, end, plan, s, unicode) }
    }

    private mutating func reorderIndicFinally<U: UnicodeProvider>(_ start: Int, _ end: Int, _ plan: ShapePlan, _ s: SyllabicPlan, _ unicode: U) {
        // A virama that was ligated and then taken apart again acts like the character it came from.
        if s.virama != 0 {
            for i in start..<end where info[i].codepoint == s.virama && info[i].isLigated && info[i].isMultiplied {
                info[i].category = Cat.halant
                info[i].glyphProps &= ~(GlyphInfo.GProps.ligated | GlyphInfo.GProps.multiplied)
            }
        }
        var tryPref = s.pref != 0

        // Find the base again.
        var base = start
        while base < end, info[base].auxiliary < Pos.base { base &+= 1 }
        if base < end {
            findBase: do {
                if tryPref, base &+ 1 < end {
                    for i in base &+ 1..<end where info[i].mask & s.pref != 0 {
                        if !(info[i].isSubstituted && info[i].isLigatedAndNotMultiplied) {
                            // The pre-base form didn't happen, so this consonant is a base after all.
                            base = i
                            while base < end, isHalant(base) { base &+= 1 }
                            if base < end { info[base].auxiliary = Pos.base }
                            tryPref = false
                        }
                        break
                    }
                    if base == end { break findBase }
                }
                if script == .malayalam {
                    // Skip over unformed below-base consonants.
                    var i = base &+ 1
                    while i < end {
                        while i < end, isJoiner(i) { i &+= 1 }
                        if i == end || !isHalant(i) { break }
                        i &+= 1
                        while i < end, isJoiner(i) { i &+= 1 }
                        if i < end, isConsonant(i), info[i].auxiliary == Pos.below {
                            base = i
                            info[base].auxiliary = Pos.base
                        }
                        i &+= 1
                    }
                }
                if start < base, info[base].auxiliary > Pos.base { base &-= 1 }
            }
        }
        if base == end, start < base, isOne(base &- 1, of: 1 &<< UInt64(Cat.zwj)) { base &-= 1 }
        if base < end { while start < base, isOne(base, of: 1 &<< UInt64(Cat.nukta) | Cat.halants) { base &-= 1 } }

        // Left matras move next to the base unless a halant stands in between.
        if start &+ 1 < end, start < base {
            var to = base == end ? base &- 2 : base &- 1
            if script != .malayalam, script != .tamil {
                while true {
                    while to > start, !isOne(to, of: Cat.matras | Cat.halants) { to &-= 1 }
                    if isHalant(to), info[to].auxiliary != Pos.preMatra {
                        // Go on looking if the halant is followed by ZWJ.
                        if to &+ 1 < end, info[to &+ 1].category == Cat.zwj, to > start { to &-= 1; continue }
                    } else { to = start }
                    break
                }
            }
            if start < to, info[to].auxiliary != Pos.preMatra {
                var i = to
                while i > start {
                    if info[i &- 1].auxiliary == Pos.preMatra {
                        let from = i &- 1
                        if from < base, base <= to { base &-= 1 }
                        rotateInfo(from: from, to: to)
                        mergeClusters(to, min(end, base &+ 1))
                        to &-= 1
                    }
                    i &-= 1
                }
            } else {
                for i in start..<base where info[i].auxiliary == Pos.preMatra {
                    mergeClusters(i, min(end, base &+ 1))
                    break
                }
            }
        }

        // Reph moves to where the script wants it.
        if start &+ 1 < end, info[start].auxiliary == Pos.reph,
           (info[start].category == Cat.repha) != info[start].isLigatedAndNotMultiplied {
            let to = rephTarget(start, end, base, s.rephPosition)
            mergeClusters(start, to &+ 1)
            rotateInfo(from: start, to: to)
            if start < base, base <= to { base &-= 1 }
        }

        // A formed pre-base consonant moves before the base.
        if tryPref, base &+ 1 < end {
            for i in base &+ 1..<end where info[i].mask & s.pref != 0 {
                if info[i].isLigatedAndNotMultiplied {
                    var to = base
                    if script != .malayalam, script != .tamil {
                        while to > start, !isOne(to &- 1, of: Cat.matras | Cat.halants) { to &-= 1 }
                    }
                    if to > start, isHalant(to &- 1), to < end, isJoiner(to) { to &+= 1 }
                    mergeClusters(to, i &+ 1)
                    rotateInfo(from: i, to: to)
                    if to <= base, base < i { base &+= 1 }
                }
                break
            }
        }

        // A left matra at the start of a word may have its own form.
        if info[start].auxiliary == Pos.preMatra {
            let before: UInt8 = start > 0 ? info[start &- 1].rawCategory
                : preCount > 0 ? unicode.shapingProperties(of: preContext[0]).generalCategory.rawValue : 29
            if !(before >= 1 && before <= 12) { info[start].mask |= s.initial }
            else if start > 0 { unsafeToBreak(start &- 1, start &+ 1) }
            unsafeToConcatBefore(start, plan)
        }
    }

    private func rephTarget(_ start: Int, _ end: Int, _ base: Int, _ position: UInt8) -> Int {
        // After the first halant before the base.
        var to = start &+ 1
        while to < base, !isHalant(to) { to &+= 1 }
        if to < base { return to &+ 1 < base && isJoiner(to &+ 1) ? to &+ 1 : to }

        if position == Pos.afterMain {
            to = base
            while to &+ 1 < end, info[to &+ 1].auxiliary <= Pos.afterMain { to &+= 1 }
            if to < end { return to }
        }
        if position == Pos.afterSub {
            to = base
            while to &+ 1 < end {
                let p = info[to &+ 1].auxiliary
                if p >= Pos.post, p <= Pos.modifier { break }
                to &+= 1
            }
            if to < end { return to }
        }
        // The end of the syllable, before syllable modifiers.
        to = end &- 1
        while to > start, info[to].auxiliary == Pos.modifier { to &-= 1 }
        if isHalant(to) {
            // Before a matra that is followed by a halant, as fonts expect.
            var i = base &+ 1
            while i < to {
                if isCategory(i, in: Cat.matras) { to &-= 1 }
                i &+= 1
            }
        }
        return to
    }

    // MARK: - Khmer

    mutating func setKhmerCategories<U: UnicodeProvider>(_ unicode: U) {
        for i in 0..<len { info[i].category = unicode.shapingProperties(of: info[i].codepoint).indicCategory }
    }

    mutating func findKhmerSyllables() {
        findSyllables(KhmerSyllableMachine.self, broken: Self.brokenType) { _, _ in false }
        forEachSyllable { b, start, end in b.recordCut(start, end); b.unsafeToBreak(start, end) }
    }

    mutating func reorderKhmer(_ plan: ShapePlan) -> Bool {
        let s = plan.syllabic
        let inserted = insertDottedCircles(plan.face.glyph(for: 0x25CC), category: Cat.dottedCircle)
        forEachSyllable { b, start, end in
            let type = b.info[start].syllable & 15
            guard type == 1 || type == Self.brokenType else { return }
            var coengs = 0
            var i = start &+ 1
            while i < end { b.info[i].mask |= s.blwf | s.abvf | s.pstf; i &+= 1 }
            i = start &+ 1
            while i < end {
                if b.info[i].category == Cat.halant, coengs < 2, i &+ 1 < end {
                    coengs &+= 1
                    if b.info[i &+ 1].category == Cat.ra {
                        // Subscript Ro is drawn before the base.
                        b.info[i].mask |= s.pref
                        b.info[i &+ 1].mask |= s.pref
                        b.mergeClusters(start, i &+ 2)
                        b.rotateInfo(from: i, to: start)
                        b.rotateInfo(from: i &+ 1, to: start &+ 1)
                        if s.cfar != 0 {
                            var j = i &+ 2
                            while j < end { b.info[j].mask |= s.cfar; j &+= 1 }
                        }
                        coengs = 2
                    }
                } else if b.info[i].category == Cat.vowelPre {
                    b.mergeClusters(start, i &+ 1)
                    b.rotateInfo(from: i, to: start)
                }
                i &+= 1
            }
        }
        return inserted
    }

    // MARK: - Myanmar

    mutating func findMyanmarSyllables() {
        findSyllables(MyanmarSyllableMachine.self, broken: Self.brokenType) { _, _ in false }
        forEachSyllable { b, start, end in b.recordCut(start, end); b.unsafeToBreak(start, end) }
    }

    mutating func reorderMyanmar(_ plan: ShapePlan) -> Bool {
        let inserted = insertDottedCircles(plan.face.glyph(for: 0x25CC), category: Cat.dottedCircle)
        forEachSyllable { b, start, end in
            let type = b.info[start].syllable & 15
            if type == 1 || type == Self.brokenType { b.reorderMyanmar(start, end) }
        }
        return inserted
    }

    private mutating func reorderMyanmar(_ start: Int, _ end: Int) {
        let hasKinzi = start &+ 3 <= end && info[start].category == Cat.ra && info[start &+ 1].category == Cat.asat
            && info[start &+ 2].category == Cat.halant
        let limit = hasKinzi ? start &+ 3 : start
        var base = start
        for i in limit..<end where isOne(i, of: Cat.myanmarConsonants) { base = i; break }

        for i in start..<limit { info[i].auxiliary = Pos.afterMain }
        var i = limit
        while i < base { info[i].auxiliary = Pos.preConsonant; i &+= 1 }
        if i < end { info[i].auxiliary = Pos.base; i &+= 1 }
        var p = Pos.afterMain
        while i < end {
            let c = info[i].category
            switch c {
            case Cat.medialRa: info[i].auxiliary = Pos.preConsonant
            case Cat.vowelPre: info[i].auxiliary = Pos.preMatra
            case Cat.variationSelector: info[i].auxiliary = info[i &- 1].auxiliary
            default:
                if p == Pos.afterMain, c == Cat.vowelBelow { p = Pos.below }
                else if p == Pos.below {
                    if c == Cat.vedic { info[i].auxiliary = Pos.beforeSub; i &+= 1; continue }
                    if c != Cat.vowelBelow { p = Pos.afterSub }
                }
                info[i].auxiliary = p
            }
            i &+= 1
        }
        sort(start, end) { $0.auxiliary }
        var first = end, last = end
        for i in start..<end where info[i].auxiliary == Pos.preMatra {
            if first == end { first = i }
            last = i
        }
        reverseLeftMatras(first, last, 1 &<< UInt64(Cat.vowelPre))
    }

    // MARK: - Universal

    mutating func setUniversalCategories<U: UnicodeProvider>(_ plan: ShapePlan, reversed: Bool, _ unicode: U) {
        if plan.syllabic.joinsLikeArabic { setUpJoining(plan.arabic, script: plan.script, reversed: reversed, unicode) }
        for i in 0..<len { info[i].category = unicode.shapingProperties(of: info[i].codepoint).useCategory }
    }

    mutating func findUniversalSyllables(_ plan: ShapePlan) {
        findSyllables(USESyllableMachine.self, broken: 8, joinerRun: 0xFF) { b, i in
            let c = b.info[i].category
            if c == USE.cgj { return true }
            guard c == USE.zwnj else { return false }
            var k = i &+ 1
            while k < b.len, b.info[k].category == USE.cgj { k &+= 1 }
            return k < b.len && b.info[k].isUnicodeMark
        }
        let s = plan.syllabic
        forEachSyllable { b, start, end in
            b.recordCut(start, end)
            b.unsafeToBreak(start, end)
        }
        if s.rphf != 0 {
            forEachSyllable { b, start, end in
                let n = b.info[start].category == USE.repha ? 1 : min(3, end &- start)
                for i in start..<start &+ n { b.info[i].mask |= s.rphf }
            }
        }
        if !s.joinsLikeArabic { setTopographicalForms(s.topographical) }
    }

    /// Scripts whose syllables, not letters, have initial, medial and final forms.
    private mutating func setTopographicalForms(_ masks: InlineArray<4, UInt32>) {
        let all = masks[0] | masks[1] | masks[2] | masks[3]
        guard all != 0 else { return }
        let isolated = 0, initial = 1, medial = 2, final = 3, none = 4
        var lastStart = 0, form = none
        forEachSyllable { b, start, end in
            var type = b.info[start].syllable & 15
            var base = start
            if b.info[base].category == USE.repha || b.info[base].category == USE.consonantWithStacker { base &+= 1 }
            if base < end, b.info[base].category == USE.baseOther { type = 9 }
            switch type {
            case 1, 2, 3, 4, 5, 8:
                let joins = form == final || form == isolated
                b.unsafeToConcat(lastStart, end)
                if joins {
                    b.unsafeToBreak(lastStart, end)
                    form = form == final ? medial : initial
                    for i in lastStart..<start { b.info[i].mask = b.info[i].mask & ~all | masks[form] }
                }
                form = joins ? final : isolated
                for i in start..<end { b.info[i].mask = b.info[i].mask & ~all | masks[form] }
            case 6, 7, 9:
                if form != none { b.unsafeToConcat(lastStart, end) }
                form = none
            default: break
            }
            lastStart = start
            for i in start..<end where b.info[i].category == USE.zwnj { form = none; break }
        }
    }

    mutating func recordUniversalReph(_ plan: ShapePlan) {
        let mask = plan.syllabic.rphf
        guard mask != 0 else { return }
        forEachSyllable { b, start, end in
            var i = start
            while i < end, b.info[i].mask & mask != 0 {
                if b.info[i].isSubstituted { b.info[i].category = USE.repha; break }
                i &+= 1
            }
        }
    }

    mutating func recordUniversalPref() {
        forEachSyllable { b, start, end in
            for i in start..<end where b.info[i].isSubstituted { b.info[i].category = USE.vowelPre; break }
        }
    }

    private func isUniversalHalant(_ i: Int) -> Bool {
        let c = info[i].category
        return (c == USE.halant || c == USE.halantOrVowelModifier || c == USE.invisibleStacker) && !info[i].isLigated
    }

    mutating func reorderUniversal(_ plan: ShapePlan) -> Bool {
        let inserted = insertDottedCircles(plan.face.glyph(for: 0x25CC), type: 8, category: USE.base, repha: USE.repha)
        forEachSyllable { b, start, end in
            switch b.info[start].syllable & 15 {
            case 1, 2, 3, 6, 8: break
            default: return
            }
            // Reph goes after the base and what is attached below it.
            if b.info[start].category == USE.repha, end &- start > 1 {
                var i = start &+ 1
                while i < end {
                    let isPostBase = b.isCategory(i, in: USE.postBase) || b.isUniversalHalant(i)
                    if isPostBase || i == end &- 1 {
                        if isPostBase { i &-= 1 }
                        b.mergeClusters(start, i &+ 1)
                        b.rotateInfo(from: start, to: i)
                        break
                    }
                    i &+= 1
                }
            }
            // Pre-base vowels go before the base, but not past a halant.
            var j = start
            for i in start..<end {
                let c = b.info[i].category
                if b.isUniversalHalant(i) { j = i &+ 1 }
                else if c == USE.vowelPre || c == USE.vowelModifierPre, b.info[i].ligComponent == 0, j < i {
                    b.mergeClusters(j, i &+ 1)
                    b.rotateInfo(from: i, to: j)
                }
            }
        }
        return inserted
    }
}
