// FontShaper/WordIndependence.swift
// Whether words can be shaped one by one, so that a word that was shaped before needn't be shaped again.

import FontCore
import FontParser
import FontUnicode

extension ShapeBuffer {
    /// Whether a word looks the same in all texts, for the buffer's current script, direction and language.
    ///
    /// Of the words around it, a word must see no more than that a space comes before or after it. That is so if the rules
    /// of the font use the glyph of the space only at the far ends of a context, and if state machines rest after it.
    /// Kerning is no problem: what it does to a space on behalf of the words on both sides adds up.
    /// `readsContext` tells whether text that isn't parted by a space may matter.
    package mutating func wordIndependence(in font: borrowing ShapingFont, features: [FontFeature]) -> (isGiven: Bool, readsContext: Bool) {
        let p = plan(for: font, features: features), face = p.face
        let reads = switch p.kind { case .standard, .plain, .hebrew, .hangul, .thai: false; default: true }
        let native = script.horizontalDirection
        guard direction.isHorizontal, native == .invalid || native == direction else { return (false, reads) }
        for f in features where !f.isGlobal { return (false, reads) }
        let space = Int(face.glyph(for: 0x20))
        guard space != 0 else { return (false, reads) }
        let known = face.glyphProps(of: space)
        var search = RuleSearch(glyph: space, props: face.hasGlyphClasses ? known : GlyphInfo.GProps.base)
        let data = face.font.data
        if p.appliesMorx || p.appliesKerx || p.appliesKern {
            let index = face.indexed()
            guard MachineSearch(glyph: space, plan: p).rests(FontBytes(data.span.bytes), index.aat, index.program) else { return (false, reads) }
        }
        let sub = FontBytes(data.span.bytes, end: face.gsubEnd), pos = FontBytes(data.span.bytes, end: face.gposEnd)
        let isUsed = !p.appliesMorx && search.uses(sub, table: face.gsub, p.subLookups, gpos: false)
            || p.appliesGPOS && search.uses(pos, table: face.gpos, p.posLookups, gpos: true)
        return (!isUsed, reads)
    }
}

/// Looks for a glyph in the rules of lookups.
private struct RuleSearch {
    let glyph: Int
    /// Class bits of the glyph, as in `GlyphInfo.GProps`.
    let props: UInt16
    /// Steps left before giving up, which counts as having found it.
    var budget = 1_000_000
    /// Lookups to look at, and those already seen.
    var pending: [Int] = []
    var seen: [Bool] = []

    init(glyph: Int, props: UInt16) { self.glyph = glyph; self.props = props }

    mutating func uses(_ b: borrowing FontBytes, table: Int, _ lookups: [PlanLookup], gpos: Bool) -> Bool {
        guard table != 0, !lookups.isEmpty else { return false }
        let list = table &+ b.u16(table &+ 8), count = b.u16(list)
        seen = Array(repeating: false, count: count)
        pending.removeAll()
        for l in lookups {
            if l.randomShift != 0xFF { return true }
            add(Int(l.index))
        }
        while let i = pending.popLast() {
            let rel = b.u16(list &+ 2 &+ i &* 2)
            if rel != 0, usesLookup(b, list &+ rel, gpos: gpos) { return true }
        }
        return false
    }

    private mutating func add(_ i: Int) { if i < seen.count, !seen[i] { seen[i] = true; pending.append(i) } }

    private mutating func usesLookup(_ b: borrowing FontBytes, _ lookup: Int, gpos: Bool) -> Bool {
        let flag = b.u16(lookup &+ 2)
        for i in 0..<b.u16(lookup &+ 4) {
            var at = lookup &+ b.u16(lookup &+ 6 &+ i &* 2), type = b.u16(lookup)
            if type == (gpos ? 9 : 7) { type = b.u16(at &+ 2); at &+= b.u32(at &+ 4) }
            // Marks attach to what is before them up to the space, never beyond.
            if gpos, type >= 4, type <= 6 { continue }
            // What steps over the space sees the word behind it.
            if props & GlyphInfo.GProps.mark != 0 || props & 2 != 0 && flag & 2 != 0 || props & 4 != 0 && flag & 4 != 0 { return true }
            budget &-= 16
            if budget < 0 { return true }
            let isUsed = if type == (gpos ? 7 : 5) { usesContext(b, at, chained: false) }
                else if type == (gpos ? 8 : 6) { usesContext(b, at, chained: true) }
                else if gpos { type == 2 ? b.u16(at &+ 6) != 0 : covers(b, at &+ b.u16(at &+ 2)) }
                else if type == 4 { usesLigature(b, at) }
                else if type == 8 { usesReverse(b, at) }
                else { covers(b, at &+ b.u16(at &+ 2)) }
            if isUsed { return true }
        }
        return false
    }

    private func covers(_ b: borrowing FontBytes, _ at: Int) -> Bool {
        let isRanges = b.u16(at) == 2, size = isRanges ? 6 : 2
        for i in 0..<b.u16(at &+ 2) {
            let r = at &+ 4 &+ i &* size, first = b.u16(r)
            if glyph >= first, glyph <= (isRanges ? b.u16(r &+ 2) : first) { return true }
        }
        return false
    }

    private mutating func coversAny(_ b: borrowing FontBytes, _ base: Int, _ list: Int, _ n: Int) -> Bool {
        if n <= 0 { return false }
        budget &-= n
        if budget < 0 { return true }
        for i in 0..<n where covers(b, base &+ b.u16(list &+ i &* 2)) { return true }
        return false
    }

    private mutating func contains(_ b: borrowing FontBytes, _ list: Int, _ n: Int, _ value: Int) -> Bool {
        if n <= 0 { return false }
        budget &-= n
        if budget < 0 { return true }
        for i in 0..<n where b.u16(list &+ i &* 2) == value { return true }
        return false
    }

    private mutating func addNested(_ b: borrowing FontBytes, _ records: Int, _ n: Int) {
        budget &-= n
        if budget < 0 { return }
        for i in 0..<n { add(b.u16(records &+ i &* 4 &+ 2)) }
    }

    private mutating func usesLigature(_ b: borrowing FontBytes, _ at: Int) -> Bool {
        if covers(b, at &+ b.u16(at &+ 2)) { return true }
        for i in 0..<b.u16(at &+ 4) {
            let set = at &+ b.u16(at &+ 6 &+ i &* 2)
            for j in 0..<b.u16(set) {
                let l = set &+ b.u16(set &+ 2 &+ j &* 2)
                if contains(b, l &+ 4, max(0, b.u16(l &+ 2) &- 1), glyph) { return true }
            }
        }
        return false
    }

    private mutating func usesReverse(_ b: borrowing FontBytes, _ at: Int) -> Bool {
        let back = b.u16(at &+ 4), look = at &+ 6 &+ back &* 2
        return covers(b, at &+ b.u16(at &+ 2)) || coversAny(b, at, at &+ 6, back &- 1) || coversAny(b, at, look &+ 2, b.u16(look) &- 1)
    }

    private mutating func usesContext(_ b: borrowing FontBytes, _ at: Int, chained: Bool) -> Bool {
        let format = b.u16(at)
        // Nothing is looked at beyond the ends, so there may be a space.
        if format == 3 {
            let back = chained ? b.u16(at &+ 2) : 0, input = chained ? at &+ 4 &+ back &* 2 : at &+ 2, first = input &+ (chained ? 2 : 4)
            let look = first &+ b.u16(input) &* 2, ahead = chained ? b.u16(look) : 0, records = look &+ (chained ? 2 &+ ahead &* 2 : 0)
            addNested(b, chained ? records &+ 2 : records, b.u16(chained ? records : at &+ 4))
            return coversAny(b, at, at &+ 4, back &- 1) || coversAny(b, at, first, b.u16(input)) || coversAny(b, at, look &+ 2, ahead &- 1)
        }
        if covers(b, at &+ b.u16(at &+ 2)) { return true }
        func value(_ i: Int) -> Int { format == 2 ? b.glyphClass(at &+ b.u16(at &+ 4 &+ i &* 2), glyph) : glyph }
        let before = chained ? value(0) : 0, inside = value(chained ? 1 : 0), after = chained ? value(2) : 0
        let sets = at &+ (format == 1 ? 4 : chained ? 10 : 6)
        for i in 0..<b.u16(sets) {
            let rel = b.u16(sets &+ 2 &+ i &* 2), set = at &+ rel
            if rel == 0 { continue }
            for j in 0..<b.u16(set) {
                let r = set &+ b.u16(set &+ 2 &+ j &* 2), back = chained ? b.u16(r) : 0, input = chained ? r &+ 2 &+ back &* 2 : r
                let first = input &+ (chained ? 2 : 4), n = max(0, b.u16(input) &- 1), look = first &+ n &* 2, ahead = chained ? b.u16(look) : 0
                if contains(b, r &+ 2, back &- 1, before) || contains(b, first, n, inside) || contains(b, look &+ 2, ahead &- 1, after) { return true }
                if chained { addNested(b, look &+ 4 &+ ahead &* 2, b.u16(look &+ 2 &+ ahead &* 2)) } else { addNested(b, look, b.u16(r &+ 2)) }
            }
        }
        return budget < 0
    }
}

/// Finds out whether Apple's state machines forget everything at a glyph.
private struct MachineSearch {
    let glyph: Int
    let plan: ShapePlan

    func rests(_ b: borrowing FontBytes, _ aat: borrowing AATProgram, _ program: borrowing LayoutProgram) -> Bool {
        if plan.appliesMorx {
            guard plan.aatMap.ends.count == 1 else { return false }
            for i in 0..<aat.substitutionCount {
                let t = aat.subtables[i]
                if plan.aatMap.flags[Int(t.chain)] & t.features == 0 || t.isVertical && !t.appliesToAllDirections { continue }
                switch t.kind {
                case .unknown: continue
                case .noncontextual: if AATLookup.find(b, t.body, glyph, size: 2, glyphCount: plan.face.glyphCount) != 0 { return false }
                default: if !rests(b, t, program) { return false }
                }
            }
        }
        guard plan.appliesKerx || plan.appliesKern else { return true }
        for i in aat.substitutionCount..<max(aat.substitutionCount, aat.subtables.count) {
            let t = aat.subtables[i], isMachine = t.kind == .kernMachine || t.kind == .attachment
            if t.kind == .unknown || t.isVertical || !t.isExtended && t.isVariation || plan.appliesGPOS && (isMachine || t.isCrossStream) { continue }
            if t.isCrossStream || isMachine && !rests(b, t, program) { return false }
        }
        return true
    }

    private func rests(_ b: borrowing FontBytes, _ t: AATSubtable, _ program: borrowing LayoutProgram) -> Bool {
        let kind = t.kind, value = program.lookup(t.classes, glyph) ^ 1, own = value < t.classCount ? value : 1
        func acts(_ e: AATEntry) -> Bool { AATSubtable.isActionable(kind, t.isExtended, e) }
        // A word at the end of the text doesn't look different from one before a space because of what comes after the space.
        if t.classCount == 0 || acts(t.entry(b, 0, 0, kind)) { return false }
        /// Whether the glyph may be met with this entry: nothing is noted about it, and nothing happens to it.
        func isHarmless(_ e: AATEntry) -> Bool {
            if e.flags & 0x8000 != 0 { return false }
            switch kind {
            case .rearrangement: return e.flags & 0x2000 == 0
            case .contextual: return e.b == (t.isExtended ? 0xFFFF : 0)
            case .ligature, .kernMachine: return true
            default: return !acts(e)
            }
        }
        func isStart(_ state: Int) -> Bool {
            if state == 0 { return true }
            for c in 0..<t.classCount {
                let x = t.entry(b, state, c, kind), y = t.entry(b, 0, c, kind)
                if x.state != y.state || x.flags != y.flags || x.a != y.a || x.b != y.b { return false }
            }
            return true
        }
        var seen: [Bool] = [true], pending = [0], budget = 200_000
        while let state = pending.popLast() {
            budget &-= t.classCount
            if budget < 0 { return false }
            for c in 0..<t.classCount {
                let next = t.entry(b, state, c, kind).state
                while seen.count <= next { seen.append(false) }
                if !seen[next] { seen[next] = true; pending.append(next) }
            }
            var e = t.entry(b, state, own, kind), steps = 0
            while isHarmless(e), !e.advances, steps < 8 { e = t.entry(b, e.state, own, kind); steps &+= 1 }
            if !isHarmless(e) || !e.advances || !isStart(e.state) { return false }
        }
        return true
    }
}
