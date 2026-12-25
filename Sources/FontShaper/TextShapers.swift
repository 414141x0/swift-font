// FontShaper/TextShapers.swift
// Changes made to the text itself before it becomes glyphs: Hebrew, Hangul, Thai and Lao, and vowel signs that would
// pass for another vowel.

import FontCore
import FontParser
import FontUnicode

/// Hebrew letters with points that Unicode encodes but excludes from composition, for fonts that can't position points.
func hebrewPresentationForm(_ a: UInt32, _ b: UInt32) -> UInt32? {
    switch (b, a) {
    case (0x5B4, 0x5D9): 0xFB1D // yod, hiriq
    case (0x5B7, 0x5F2): 0xFB1F // yod yod, patah
    case (0x5B7, 0x5D0): 0xFB2E // alef, patah
    case (0x5B8, 0x5D0): 0xFB2F // alef, qamats
    case (0x5B9, 0x5D5): 0xFB4B // vav, holam
    case (0x5BC, 0xFB2A): 0xFB2C // shin with shin dot, dagesh
    case (0x5BC, 0xFB2B): 0xFB2D
    case (0x5BC, 0x5D0...0x5EA): hebrewDagesh(a)
    case (0x5BF, 0x5D1): 0xFB4C // bet, rafe
    case (0x5BF, 0x5DB): 0xFB4D
    case (0x5BF, 0x5E4): 0xFB4E
    case (0x5C1, 0x5E9): 0xFB2A // shin, shin dot
    case (0x5C1, 0xFB49): 0xFB2C
    case (0x5C2, 0x5E9): 0xFB2B // shin, sin dot
    case (0x5C2, 0xFB49): 0xFB2D
    default: nil
    }
}

/// The letters with dagesh are encoded in alphabetical order, with holes for those that never take one.
private func hebrewDagesh(_ a: UInt32) -> UInt32? {
    switch a {
    case 0x5D7, 0x5DD, 0x5DF, 0x5E2, 0x5E5: nil
    default: a &- 0x5D0 &+ 0xFB30
    }
}

/// Precomposed and conjoining Hangul.
private enum Hangul {
    static let l: UInt32 = 0x1100, v: UInt32 = 0x1161, t: UInt32 = 0x11A7, s: UInt32 = 0xAC00
    static func isL(_ u: UInt32) -> Bool { u &- 0x1100 < 0x60 || u &- 0xA960 < 0x1D }
    static func isV(_ u: UInt32) -> Bool { u &- 0x1160 < 0x48 || u &- 0xD7B0 < 0x17 }
    static func isT(_ u: UInt32) -> Bool { u &- 0x11A8 < 0x58 || u &- 0xD7CB < 0x31 }
    static func isTone(_ u: UInt32) -> Bool { u &- 0x302E < 2 }
}

extension ShapeBuffer {
    // MARK: - Hebrew

    mutating func reorderHebrewMarks(_ start: Int, _ end: Int) {
        var i = start &+ 2
        while i < end {
            let a = info[i &- 2].combiningClass, b = info[i &- 1].combiningClass, c = info[i].combiningClass
            // Patah or qamats, sheva or hiriq, then meteg or a mark below: the last two trade places.
            if a == 20 || a == 21, b == 22 || b == 23, c == 25 || c == 220 {
                mergeClusters(i &- 1, i &+ 1)
                rotateInfo(from: i, to: i &- 1)
                break
            }
            i &+= 1
        }
    }

    // MARK: - Hangul

    /// Composes syllables the font has, takes apart those it hasn't, and moves tone marks to the front.
    mutating func prepareHangul<U: UnicodeProvider>(_ map: borrowing CharacterMap.View, _ font: borrowing ShapingFont, _ unicode: U) {
        func isZeroWidth(_ u: UInt32) -> Bool { map.has(u) && font.horizontalAdvance(of: map.glyph(u)) == 0 }
        clearOutput()
        var start = 0, end = 0
        let count = len
        while idx < count, successful {
            let u = info[idx].codepoint
            if Hangul.isTone(u) {
                if start < end, end == outLen {
                    // After a syllable: goes in front of it unless it is a zero-width mark.
                    unsafeToBreakFromOut(start, idx)
                    nextGlyph()
                    guard successful else { break }
                    if !isZeroWidth(u) {
                        mergeOutClusters(start, end &+ 1)
                        let tone = outInfo(end)
                        var k = end
                        while k > start { setOut(k, outInfo(k &- 1)); k &-= 1 }
                        setOut(start, tone)
                    }
                } else if !options.contains(.doNotInsertDottedCircle), map.has(0x25CC) {
                    let circleFirst = isZeroWidth(u)
                    replaceGlyphs(1, with: circleFirst ? [0x25CC, u, 0] : [u, 0x25CC, 0], count: 2)
                    guard successful else { break }
                    let at = outLen &- (circleFirst ? 2 : 1)
                    var g = outInfo(at)
                    setProperties(&g, unicode)
                    setOut(at, g)
                } else { nextGlyph() }
                start = outLen
                end = start
                continue
            }

            start = outLen
            if Hangul.isL(u), idx &+ 1 < count {
                let v = info[idx &+ 1].codepoint
                if Hangul.isV(v) {
                    var t: UInt32 = 0
                    if idx &+ 2 < count, Hangul.isT(info[idx &+ 2].codepoint) { t = info[idx &+ 2].codepoint }
                    let n = t != 0 ? 3 : 2
                    unsafeToBreak(idx, idx &+ n)
                    if u &- Hangul.l < 19, v &- Hangul.v < 21, t == 0 || t &- Hangul.t &- 1 < 27 {
                        let s = Hangul.s &+ (u &- Hangul.l) &* 588 &+ (v &- Hangul.v) &* 28 &+ (t != 0 ? t &- Hangul.t : 0)
                        if map.has(s) {
                            replaceGlyphs(n, with: [s, 0, 0], count: 1)
                            end = start &+ 1
                            continue
                        }
                    }
                    // Mark the parts for the ljmo, vjmo and tjmo features.
                    for k in 1...n { info[idx].auxiliary = UInt8(k); nextGlyph() }
                    end = start &+ n
                    guard successful else { break }
                    mergeOutGraphemeClusters(start, end)
                    continue
                }
            } else if u &- Hangul.s < 11172 {
                let hasGlyph = map.has(u)
                let l = (u &- Hangul.s) / 588, v = (u &- Hangul.s) % 588 / 28, t = (u &- Hangul.s) % 28
                let next = t == 0 && idx &+ 1 < count ? info[idx &+ 1].codepoint : 0
                if next &- Hangul.t &- 1 < 27 {
                    let s = u &+ (next &- Hangul.t)
                    if map.has(s) {
                        replaceGlyphs(2, with: [s, 0, 0], count: 1)
                        end = start &+ 1
                        continue
                    }
                    unsafeToBreak(idx, idx &+ 2)
                }
                if !hasGlyph || Hangul.isT(next) {
                    let parts: InlineArray<3, UInt32> = [Hangul.l &+ l, Hangul.v &+ v, Hangul.t &+ t]
                    if map.has(parts[0]), map.has(parts[1]), t == 0 || map.has(parts[2]) {
                        var n = t != 0 ? 3 : 2
                        replaceGlyphs(1, with: parts, count: n)
                        if hasGlyph, t == 0 { nextGlyph(); n &+= 1 }
                        guard successful else { break }
                        end = start &+ n
                        for k in 0..<n {
                            var g = outInfo(start &+ k)
                            g.auxiliary = UInt8(k &+ 1)
                            setOut(start &+ k, g)
                        }
                        mergeOutGraphemeClusters(start, end)
                        continue
                    } else if Hangul.isT(next) { unsafeToBreak(idx, idx &+ 2) }
                }
                if hasGlyph { end = start &+ 1 }
            } else if u == 0x25CC { end = start &+ 1 }
            nextGlyph()
        }
        sync()
    }

    mutating func setHangulMasks(_ f: PlanFeatures) {
        let masks: InlineArray<4, UInt32> = [0, f.oneMask(.ljmo), f.oneMask(.vjmo), f.oneMask(.tjmo)]
        let calt = f.oneMask(.calt)
        for i in 0..<len {
            info[i].mask |= masks[Int(info[i].auxiliary & 3)]
            let u = info[i].codepoint
            // Contextual alternates in Korean fonts are for whole syllables.
            if Hangul.isL(u) || Hangul.isV(u) || Hangul.isT(u) { info[i].mask &= ~calt }
        }
    }

    // MARK: - Thai and Lao

    /// Splits sara am and moves its circle before the tone marks.
    mutating func prepareThai(_ plan: ShapePlan, _ map: borrowing CharacterMap.View) {
        func isAbove(_ c: UInt32) -> Bool {
            let u = c & ~0x80
            return u &- 0xE34 < 4 || u &- 0xE47 < 8 || u == 0xE31 || u == 0xE3B
        }
        var any = false
        for i in 0..<len where info[i].codepoint & ~0x80 == 0xE33 { any = true; break }
        if any {
            clearOutput()
            let count = len
            while idx < count, successful {
                let u = info[idx].codepoint
                if u & ~0x80 != 0xE33 { nextGlyph(); continue }
                outputGlyph(u &- 0xE33 &+ 0xE4D)
                guard successful else { break }
                var circle = prev
                circle.isContinuation = true
                circle.generalCategory = .nonSpacingMark
                setOut(outLen &- 1, circle)
                scratch.insert(.continuations)
                replaceGlyph(u &- 1)
                guard successful else { break }
                let end = outLen
                var start = end &- 2
                while start > 0, isAbove(outInfo(start &- 1).codepoint) { start &-= 1 }
                if start &+ 2 < end {
                    mergeOutClusters(start, end)
                    let t = outInfo(end &- 2)
                    var k = end &- 2
                    while k > start { setOut(k, outInfo(k &- 1)); k &-= 1 }
                    setOut(start, t)
                }
                if start > 0 { mergeOutGraphemeClusters(start &- 1, end) }
            }
            sync()
        }
        if plan.script == .thai, !plan.foundScript { shapeThaiByPrivateUse(map) }
    }

    /// Old Thai fonts have shifted marks in the private use area instead of GSUB or GPOS rules.
    private mutating func shapeThaiByPrivateUse(_ map: borrowing CharacterMap.View) {
        // Actions: 1 shift down, 2 shift left, 3 both, 4 remove the consonant's descender.
        func variant(_ u: UInt32, _ action: Int) -> UInt32 {
            // Windows and Macintosh code points.
            let c: (UInt32, UInt32) = switch (action, u) {
            case (1, 0xE48...0xE4C): (0xF70A &+ (u &- 0xE48), 0xF88B &+ (u &- 0xE48) &* 3)
            case (1, 0xE38...0xE3A): (0xF718 &+ (u &- 0xE38), 0xF89B &+ (u &- 0xE38))
            case (2, 0xE48...0xE4C): (0xF713 &+ (u &- 0xE48), 0xF88A &+ (u &- 0xE48) &* 3)
            case (2, 0xE31): (0xF710, 0xF884)
            case (2, 0xE34...0xE37): (0xF701 &+ (u &- 0xE34), 0xF885 &+ (u &- 0xE34))
            case (2, 0xE47): (0xF712, 0xF889)
            case (2, 0xE4D): (0xF711, 0xF899)
            case (3, 0xE48...0xE4C): (0xF705 &+ (u &- 0xE48), 0xF88C &+ (u &- 0xE48) &* 3)
            case (4, 0xE0D): (0xF70F, 0xF89A)
            case (4, 0xE10): (0xF700, 0xF89E)
            default: (u, u)
            }
            return map.has(c.0) ? c.0 : map.has(c.1) ? c.1 : u
        }
        // (action, next state) by state and mark type: above vowel, below vowel, tone.
        let above: InlineArray<12, (Int, Int)> = [
            (0, 3), (0, 0), (1, 3), (2, 2), (0, 1), (3, 2), (0, 3), (0, 2), (2, 3), (0, 3), (0, 3), (0, 3),
        ]
        let below: InlineArray<9, (Int, Int)> = [(0, 0), (0, 2), (0, 0), (0, 1), (4, 2), (0, 1), (0, 2), (1, 2), (0, 2)]
        var a = 3, b = 2, base = 0
        for i in 0..<len {
            let u = info[i].codepoint
            let mark: Int? = switch u {
            case 0xE31, 0xE34...0xE37, 0xE47, 0xE4D, 0xE4E: 0
            case 0xE38...0xE3A: 1
            case 0xE48...0xE4C: 2
            default: nil
            }
            guard let mark else {
                switch u {
                case 0xE1B, 0xE1D, 0xE1F: a = 1; b = 0 // Tall right stroke.
                case 0xE0D, 0xE10: a = 0; b = 1 // Removable descender.
                case 0xE0E, 0xE0F: a = 0; b = 2 // Descender that stays.
                case 0xE01...0xE2E: a = 0; b = 0
                default: a = 3; b = 2
                }
                base = i
                continue
            }
            let x = above[a &* 3 &+ mark], y = below[b &* 3 &+ mark]
            a = x.1; b = y.1
            let action = x.0 != 0 ? x.0 : y.0
            unsafeToBreak(base, i)
            let at = action == 4 ? base : i
            info[at].codepoint = variant(info[at].codepoint, action)
        }
    }

    // MARK: - Vowel constraints

    private static func isForbidden(_ a: UInt32, _ b: UInt32) -> Bool {
        let d = Int32(bitPattern: b &- a)
        guard d >= -128, d < 128 else { return false }
        let key = a &<< 8 | UInt32(UInt8(truncatingIfNeeded: d))
        let lo = partitionPoint(VowelConstraints.pairs.count) { VowelConstraints.pairs[$0] < key }
        return lo < VowelConstraints.pairs.count && VowelConstraints.pairs[lo] == key
    }

    /// The character `n` places after `i`, looking through invisible ones; 0 past the end.
    private func visible(_ i: Int, after n: Int) -> UInt32 {
        var k = i
        for _ in 0..<n where k < len {
            k &+= 1
            while k < len, info[k].isDefaultIgnorable { k &+= 1 }
        }
        return k < len ? info[k].codepoint : 0
    }

    /// Puts a dotted circle inside sequences such as A + sign AA that would look like the letter AA.
    mutating func constrainVowels<U: UnicodeProvider>(_ plan: ShapePlan, _ unicode: U) {
        if options.contains(.doNotInsertDottedCircle) || len < 2 { return }
        switch plan.script {
        case .devanagari, .bengali, .gurmukhi, .gujarati, .oriya, .tamil, .telugu, .kannada, .malayalam, .sinhala, .brahmi,
             .khojki, .khudawadi, .tirhuta, .modi, .takri: break
        default: return
        }
        // 0: fine, otherwise how many characters go before the circle.
        func problem(_ i: Int) -> Int {
            let a = info[i].codepoint
            let b = visible(i, after: 1)
            if a == 0x930 { return plan.script == .devanagari && b == 0x94D && i &+ 2 < len && visible(i, after: 2) == 0x907 ? 2 : 0 }
            return Self.isForbidden(a, b) && unicode.shapingProperties(of: a).script == plan.script ? 1 : 0
        }
        var any = false
        for i in 0..<len &- 1 where problem(i) != 0 { any = true; break }
        if !any { return }

        func next(_ b: inout ShapeBuffer) {
            repeat { b.nextGlyph() } while b.successful && b.idx < b.len && b.info[b.idx].isDefaultIgnorable
        }
        clearOutput()
        let count = len
        while idx &+ 1 < count, successful {
            let start = outLen, n = problem(idx)
            if n == 2 { next(&self) }
            next(&self)
            if n == 0 { continue }
            outputGlyph(0x25CC)
            guard successful else { break }
            var circle = prev
            setProperties(&circle, unicode)
            circle.isContinuation = false
            setOut(outLen &- 1, circle)
            next(&self)
            // The circle depends on everything around it.
            charge(outLen &- start)
            guard successful else { break }
            setFlags(out: true, start, outLen, minCluster(out: true, start, outLen), unsafeToBreakBits)
        }
        sync()
    }
}
