// FontShaper/ArabicShaper.swift
// Cursive joining, for Arabic and every other script whose letters change shape with their neighbours.

import FontCore
import FontParser
import FontUnicode

/// Joining form given to a letter. The first seven are also features.
enum JoiningAction {
    static let isolated: UInt8 = 0, final: UInt8 = 1, final2: UInt8 = 2, final3: UInt8 = 3
    static let medial: UInt8 = 4, medial2: UInt8 = 5, initial: UInt8 = 6, none: UInt8 = 7
    static let stretchFixed: UInt8 = 8, stretchRepeating: UInt8 = 9

    /// Next state (from bit 8), form of this letter (bits 4-7) and new form of the previous one (bits 0-3).
    /// Rows are states, columns: non-joining, left, right, dual, Alaph, Dalath Rish.
    static let table: InlineArray<42, UInt16> = [
        0x077, 0x207, 0x107, 0x207, 0x107, 0x607, // 0: previous does not join
        0x077, 0x207, 0x107, 0x207, 0x527, 0x607, // 1: previous is right-joining or isolated Alaph
        0x077, 0x207, 0x116, 0x316, 0x416, 0x616, // 2: previous is dual-joining, isolated so far
        0x077, 0x207, 0x114, 0x314, 0x414, 0x614, // 3: previous is dual-joining, final so far
        0x077, 0x207, 0x105, 0x205, 0x525, 0x605, // 4: previous is a final Alaph
        0x077, 0x207, 0x100, 0x200, 0x520, 0x600, // 5: previous is a second or third final Alaph
        0x077, 0x207, 0x107, 0x207, 0x537, 0x607, // 6: previous is Dalath or Rish
    ]
}

struct ArabicPlan: BitwiseCopyable, Sendable {
    static var features: InlineArray<7, Tag> { [.isol, .fina, .fin2, .fin3, .medi, .med2, .`init`] }
    /// Mask per joining action; the last is for "none".
    var masks = InlineArray<8, UInt32>(repeating: 0)
    var hasStretch = false

    init(_ f: PlanFeatures, userMask: UInt32) {
        let tags = Self.features
        for i in 0..<7 { masks[i] = f.oneMask(tags[i]) & ~userMask }
        hasStretch = f.oneMask(.stch) != 0
    }
}

extension ShapeBuffer {
    /// Column of the joining table, or 6 for characters that joining looks through.
    @inline(__always) private static func joiningColumn<U: UnicodeProvider>(_ u: UInt32, _ unicode: U) -> Int {
        switch unicode.shapingProperties(of: u).joiningType {
        case .nonJoining: 0
        case .leftJoining: 1
        case .rightJoining: 2
        case .dualJoining, .joinCausing: 3
        case .alaph: 4
        case .dalathRish: 5
        case .transparent: 6
        }
    }

    private mutating func join<U: UnicodeProvider>(_ i: Int, _ previous: inout Int, _ state: inout Int, _ unicode: U) {
        let column = Self.joiningColumn(info[i].codepoint, unicode)
        if column == 6 { info[i].auxiliary = JoiningAction.none; return }
        let entry = JoiningAction.table[state &* 6 &+ column]
        let before = UInt8(entry & 15)
        if before != JoiningAction.none, previous >= 0 {
            info[previous].auxiliary = before
            safeToInsertTatweel(min(previous, i), max(previous, i) &+ 1)
        } else if previous < 0 {
            if column >= 2 { unsafeToConcat(0, i &+ 1) }
        } else if column >= 2 || (state >= 2 && state <= 5) {
            unsafeToConcat(min(previous, i), max(previous, i) &+ 1)
        }
        info[i].auxiliary = UInt8(entry &>> 4 & 15)
        previous = i
        state = Int(entry &>> 8)
    }

    /// Gives every letter its form and the matching feature bits.
    mutating func setUpJoining<U: UnicodeProvider>(_ plan: ArabicPlan, script: Script, reversed: Bool, _ unicode: U) {
        var previous = -1, state = 0
        for i in 0..<preCount {
            let c = Self.joiningColumn(preContext[i], unicode)
            if c == 6 { continue }
            state = Int(JoiningAction.table[state &* 6 &+ c] &>> 8)
            break
        }
        if reversed, scratch.contains(.defaultIgnorables) {
            var start = 0
            while start < len {
                let end = graphemeEnd(start)
                var i = end
                while i > start { i &-= 1; join(i, &previous, &state, unicode) }
                start = end
            }
        } else {
            for i in 0..<len { join(i, &previous, &state, unicode) }
        }
        for i in 0..<postCount {
            let c = Self.joiningColumn(postContext[i], unicode)
            if c == 6 { continue }
            let before = UInt8(JoiningAction.table[state &* 6 &+ c] & 15)
            if before != JoiningAction.none, previous >= 0 {
                info[previous].auxiliary = before
                safeToInsertTatweel(previous, len)
            } else if state >= 2, state <= 5, previous >= 0 {
                unsafeToConcat(previous, len)
            }
            break
        }
        if script == .mongolian, len > 1 {
            for i in 1..<len {
                let u = info[i].codepoint
                if u &- 0x180B < 3 || u == 0x180F { info[i].auxiliary = info[i &- 1].auxiliary }
            }
        }
        for i in 0..<len { info[i].mask |= plan.masks[Int(info[i].auxiliary & 7)] }
    }

    // MARK: - Mark order

    /// Combining marks that modify the letter and so belong before the vowel signs.
    private static func isModifierMark(_ u: UInt32) -> Bool {
        switch u {
        case 0x0654, 0x0655, 0x0658, 0x06DC, 0x06E3, 0x06E7, 0x06E8, 0x08CA, 0x08CB, 0x08CD, 0x08CE, 0x08CF, 0x08D3, 0x08F3,
             0x10EF4, 0x10EF6, 0x10EF9: true
        default: false
        }
    }

    mutating func reorderArabicMarks(_ first: Int, _ end: Int) {
        var start = first, i = first
        for cc: UInt8 in [220, 230] as InlineArray<2, UInt8> {
            while i < end, info[i].combiningClass < cc { i &+= 1 }
            if i == end { break }
            if info[i].combiningClass > cc { continue }
            var j = i
            while j < end, info[j].combiningClass == cc, Self.isModifierMark(info[j].codepoint) { j &+= 1 }
            if i == j { continue }
            mergeClusters(start, j)
            // Move i..<j in front, then give it the lowest class of its side so that composition still sees sorted marks.
            for k in i..<j {
                rotateInfo(from: k, to: start)
                info[start].combiningClass = cc == 220 ? 25 : 26
                start &+= 1
            }
            i = j
        }
    }

    // MARK: - Stretching

    /// Remembers which parts of a decomposed subtending mark are fixed and which repeat.
    mutating func recordStretch(_ plan: ArabicPlan) {
        guard plan.hasStretch else { return }
        for i in 0..<len where info[i].isMultiplied {
            info[i].auxiliary = info[i].ligComponent & 1 != 0 ? JoiningAction.stretchRepeating : JoiningAction.stretchFixed
            scratch.insert(.stretch)
        }
    }

    /// Repeats the stretchable parts of marks such as the Syriac abbreviation mark until they span their word.
    mutating func applyStretch(_ font: borrowing ShapingFont) {
        guard scratch.contains(.stretch) else { return }
        let rtl = direction == .rightToLeft
        if !rtl { reverseRange(0, len, positions: true) }
        let sign: Int64 = font.xScale < 0 ? -1 : 1
        var extra = 0
        for cutting in [false, true] as InlineArray<2, Bool> {
            let newLen = len &+ extra
            var j = newLen
            var i = len
            while i > 0 {
                i &-= 1
                guard info[i].auxiliary &- 8 < 2 else {
                    if cutting { j &-= 1; info[j] = info[i]; pos[j] = pos[i] }
                    continue
                }
                var fixed: Int64 = 0, repeating: Int64 = 0, fixedCount = 0, repeatingCount = 0
                let end = i &+ 1
                var start = end
                while start > 0, info[start &- 1].auxiliary &- 8 < 2 {
                    start &-= 1
                    let w = Int64(font.horizontalAdvance(of: info[start].codepoint))
                    if info[start].auxiliary == JoiningAction.stretchFixed { fixed += w; fixedCount &+= 1 }
                    else { repeating += w; repeatingCount &+= 1 }
                }
                i = start
                var total: Int64 = 0, context = start
                while context > 0, info[context &- 1].auxiliary &- 8 >= 2,
                      info[context &- 1].isDefaultIgnorable || Self.isWordCategory(info[context &- 1].rawCategory) {
                    context &-= 1
                    total += Int64(pos[context].xAdvance)
                }
                var copies: Int64 = 0
                let room = (total - fixed) * sign, unit = repeating * sign
                var remaining = total - fixed
                if room > unit, unit > 0 { copies = room / unit - 1 }
                var overlap: Int64 = 0
                let shortfall = room - unit * (copies + 1)
                if shortfall <= 0 { remaining = -shortfall * sign }
                if shortfall > 0, repeatingCount > 0 {
                    // Too short: add one more copy and let the copies overlap.
                    copies += 1
                    let excess = (copies + 1) * unit - room
                    if excess > 0 { overlap = excess / (copies * Int64(repeatingCount)); remaining = 0 }
                }
                let most = repeatingCount > 0 && fixedCount &+ repeatingCount < 256 ? (256 &- fixedCount &- repeatingCount) / repeatingCount : 0
                copies = min(copies, Int64(most))
                if !cutting { extra &+= Int(copies) &* repeatingCount; continue }

                unsafeToBreak(context, end)
                var x = remaining / 2
                if !rtl { x = -x }
                var k = end
                while k > start {
                    k &-= 1
                    let g = info[k]
                    let w = Int64(font.horizontalAdvance(of: g.codepoint))
                    var p = pos[k]
                    p.xAdvance = 0
                    let times = g.auxiliary == JoiningAction.stretchRepeating ? Int(copies) &+ 1 : 1
                    for n in 0..<times {
                        if rtl { x -= w; if n > 0 { x += overlap } }
                        p.xOffset = Int32(clamping: x)
                        j &-= 1
                        info[j] = g; pos[j] = p
                        if !rtl { x += w; if n > 0 { x -= overlap } }
                    }
                }
            }
            if cutting { len = newLen } else {
                ensure(newLen)
                while pos.count < newLen { pos.append(GlyphPosition()) }
            }
        }
        if !rtl { reverseRange(0, len, positions: true) }
    }

    /// Categories that make up a word for stretching: letters without case, marks, numbers and symbols.
    private static func isWordCategory(_ c: UInt8) -> Bool {
        let set: UInt32 = 1 &<< 2 | 1 &<< 3 | 1 &<< 6 | 1 &<< 7 | 7 &<< 10 | 7 &<< 13 | 15 &<< 23
        return set &>> UInt32(c) & 1 != 0
    }
}

// MARK: - Fonts without GSUB

/// Lookups made up on the spot from the presentation forms a font encodes, compiled like the font's own.
final class ArabicFallback: Sendable {
    let data: [UInt8]
    let program: LayoutProgram
    let masks: [UInt32]

    private struct Writer {
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 10]
        mutating func u16(_ v: Int) { bytes.append(UInt8(truncatingIfNeeded: v &>> 8)); bytes.append(UInt8(truncatingIfNeeded: v)) }
        mutating func patch(_ at: Int, _ v: Int) {
            bytes[at] = UInt8(truncatingIfNeeded: v &>> 8); bytes[at &+ 1] = UInt8(truncatingIfNeeded: v)
        }
        mutating func coverage(_ glyphs: [Int]) { u16(1); u16(glyphs.count); for g in glyphs { u16(g) } }

        /// `rows` is sorted; each is a glyph and what replaces it.
        mutating func single(_ rows: [[Int]]) {
            let at = bytes.count
            u16(2); u16(0); u16(rows.count)
            for r in rows { u16(r[1]) }
            patch(at &+ 2, bytes.count &- at)
            coverage(rows.map { $0[0] })
        }
        /// `rows` is sorted by first glyph; each is the input sequence followed by the ligature.
        mutating func ligatures(_ rows: [[Int]]) {
            var firsts: [Int] = []
            for r in rows where firsts.last != r[0] { firsts.append(r[0]) }
            let at = bytes.count
            u16(1); u16(0); u16(firsts.count)
            for _ in firsts { u16(0) }
            for (i, f) in firsts.enumerated() {
                let set = bytes.count
                patch(at &+ 6 &+ i &* 2, set &- at)
                let mine = rows.filter { $0[0] == f }
                u16(mine.count)
                for _ in mine { u16(0) }
                for (k, r) in mine.enumerated() {
                    patch(set &+ 2 &+ k &* 2, bytes.count &- set)
                    u16(r[r.count &- 1]); u16(r.count &- 1)
                    for c in r[1..<(r.count &- 1)] { u16(c) }
                }
            }
            patch(at &+ 2, bytes.count &- at)
            coverage(firsts)
        }
    }

    init?(face: ShapingFace, features: PlanFeatures) {
        // Each subtable is a list of glyph rows, as `Writer` takes them.
        var lookups: [(mask: UInt32, flag: Int, isLigature: Bool, subtables: [[[Int]]])] = []
        func add(_ tag: Tag, _ flag: Int, ligature: Bool = false, _ s: [[[Int]]]) {
            let mask = features.oneMask(tag)
            if mask != 0 { lookups.append((mask, flag, ligature, s)) }
        }
        func glyph(_ u: UInt16) -> Int { u == 0 ? 0 : Int(face.glyph(for: UInt32(u))) }

        for (form, tag) in ([.`init`, .medi, .fina, .isol] as [Tag]).enumerated() {
            var map: [[Int]] = []
            for i in 0..<ArabicForms.letters.count / 4 {
                let to = glyph(ArabicForms.letters[i &* 4 &+ form])
                let from = Int(face.glyph(for: ArabicForms.first &+ UInt32(i)))
                if from == 0 || to == 0 || from == to || from > 0xFFFF || to > 0xFFFF { continue }
                map.append([from, to])
            }
            map.sort { $0[0] < $1[0] }
            if !map.isEmpty { add(tag, 8, [map]) }
        }
        func rows(_ count: Int, _ size: Int, _ at: (Int) -> UInt16) -> [[Int]] {
            var result: [[Int]] = []
            for i in 0..<count / size {
                let row = (0..<size).map { glyph(at(i &* size &+ $0)) }
                if !row.contains(0) { result.append(row) }
            }
            // Stable by first glyph.
            var order = Array(0..<result.count)
            order.sort { result[$0][0] == result[$1][0] ? $0 < $1 : result[$0][0] < result[$1][0] }
            return order.map { result[$0] }
        }
        let triples = rows(ArabicForms.triples.count, 4) { ArabicForms.triples[$0] }
        let pairs = rows(ArabicForms.pairs.count, 3) { ArabicForms.pairs[$0] }
        let marks = rows(ArabicForms.marks.count, 3) { ArabicForms.marks[$0] }
        if !triples.isEmpty { add(.rlig, 8, ligature: true, [triples]) }
        if !pairs.isEmpty { add(.rlig, 8, ligature: true, [pairs]) }
        if !marks.isEmpty { add(.rlig, 0, ligature: true, [marks]) }

        if lookups.isEmpty {
            // Windows 3.1 Arabic fonts keep their forms at fixed glyph indices, unencoded.
            guard face.glyph(for: 0x627) == 199, face.glyph(for: 0x644) == 225, face.glyph(for: 0x649) == 236,
                  face.glyph(for: 0x64A) == 237, face.glyph(for: 0x652) == 250 else { return nil }
            func map(_ a: [Int], _ b: [Int]) -> [[Int]] { (0..<a.count).map { [a[$0], b[$0]] } }
            let both = map([198, 200, 201, 202, 203, 204, 205, 206, 211, 212, 213, 214, 223, 225, 227, 228, 236, 237],
                           [162, 4, 5, 5, 6, 7, 9, 11, 13, 14, 15, 26, 140, 141, 142, 143, 154, 154])
            let lamAlef = map([165, 178, 180, 252], [170, 179, 185, 255])
            add(.rlig, 8, ligature: true, [[[225, 199, 165], [225, 195, 178], [225, 194, 180], [225, 197, 252]]])
            add(.`init`, 8, [both, map([218, 219, 221, 222, 229], [27, 30, 128, 131, 144])])
            add(.medi, 8, [both, map([218, 219, 221, 222, 229], [28, 31, 129, 138, 149]), lamAlef])
            add(.fina, 8, [map([194, 195, 197, 198, 199, 201, 204, 205, 206, 218, 219, 229, 236, 237],
                               [2, 1, 3, 181, 0, 159, 8, 10, 12, 29, 127, 152, 160, 156]), lamAlef])
            add(.rlig, 0, ligature: true, [[[248, 243, 172], [248, 245, 173], [248, 246, 175]]])
        }
        guard !lookups.isEmpty else { return nil }

        var w = Writer()
        let list = w.bytes.count
        w.u16(lookups.count)
        for _ in lookups { w.u16(0) }
        for (i, l) in lookups.enumerated() {
            let at = w.bytes.count
            w.patch(list &+ 2 &+ i &* 2, at &- list)
            w.u16(l.isLigature ? 4 : 1); w.u16(l.flag); w.u16(l.subtables.count)
            for _ in l.subtables { w.u16(0) }
            for (k, s) in l.subtables.enumerated() {
                w.patch(at &+ 6 &+ k &* 2, w.bytes.count &- at)
                if l.isLigature { w.ligatures(s) } else { w.single(s) }
            }
        }
        let bytes = w.bytes
        var compiler = LayoutCompiler(glyphCount: face.glyphCount, fileSize: 0)
        let b = FontBytes(bytes.span.bytes)
        compiler.compileTable(b, at: 4, gpos: false)
        compiler.compileTable(b, at: 0, gpos: true)
        data = bytes
        program = compiler.finish()
        masks = lookups.map { $0.mask }
    }
}
