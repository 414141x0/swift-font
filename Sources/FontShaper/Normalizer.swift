// FontShaper/Normalizer.swift
// Chooses between composed and decomposed forms of characters by what the font has glyphs for, puts marks in the order
// fonts expect, and maps characters to glyphs along the way.

import FontCore
import FontParser
import FontUnicode

/// Longer runs of marks are left alone; sorting them would take quadratic time.
private let maxCombiningMarks = 32

extension ShapeBuffer {
    // MARK: - Properties

    /// Looks up the Unicode properties of a character and records what later passes have to deal with.
    @inline(__always)
    mutating func setProperties<U: UnicodeProvider>(_ g: inout GlyphInfo, _ unicode: U) {
        let u = g.codepoint
        let p = unicode.shapingProperties(of: u)
        var bits = UInt16(truncatingIfNeeded: p.bits & 0x1F)
        if u >= 0x80 {
            if p.isHiddenWhenShaping {
                scratch.insert(.defaultIgnorables)
                bits |= GlyphInfo.UProps.ignorable
                switch u {
                case 0x200C: bits |= GlyphInfo.UProps.zwnj
                case 0x200D: bits |= GlyphInfo.UProps.zwj
                // Mongolian variation selectors, tags and the grapheme joiner disappear, but lookups must see them.
                case 0x180B...0x180D, 0x180F, 0xE0020...0xE007F: bits |= GlyphInfo.UProps.hidden
                case 0x034F:
                    bits |= GlyphInfo.UProps.hidden
                    scratch.insert(.cgj)
                default: break
                }
            }
            if p.isMark {
                scratch.insert(.continuations)
                bits |= GlyphInfo.UProps.continuation | UInt16(p.shapingCombiningClass) &<< 8
            }
        }
        g.unicodeProps = bits
    }

    private static func isRegionalIndicator(_ u: UInt32) -> Bool { u &- 0x1F1E6 < 26 }

    mutating func setProperties<U: UnicodeProvider>(mask: UInt32, _ unicode: U) {
        var i = 0
        while i < len {
            var g = info[i]
            g.mask = mask
            setProperties(&g, unicode)
            info[i] = g
            // Extend graphemes beyond marks; letters and spaces never do.
            let letters: UInt32 = 1 &<< 5 | 1 &<< 7 | 1 &<< 8 | 1 &<< 9 | 1 &<< 29
            if g.codepoint >= 0x80, letters &>> UInt32(g.rawCategory) & 1 == 0 {
                let u = g.codepoint
                var continues = false
                if u &- 0x1F3FB < 5 { continues = true }
                else if i > 0, Self.isRegionalIndicator(u) {
                    continues = Self.isRegionalIndicator(info[i &- 1].codepoint) && !info[i &- 1].isContinuation
                } else if g.isZWJ {
                    continues = true
                    if i &+ 1 < len, unicode.shapingProperties(of: info[i &+ 1].codepoint).isExtendedPictographic {
                        info[i].isContinuation = true
                        i &+= 1
                        var h = info[i]
                        h.mask = mask
                        setProperties(&h, unicode)
                        info[i] = h
                    }
                } else if u &- 0xFF9E < 2 || u &- 0xE0020 < 0x60 { continues = true }
                else if u == 0x2044 { scratch.insert(.fractionSlash) }
                if continues {
                    info[i].isContinuation = true
                    scratch.insert(.continuations)
                }
            }
            i &+= 1
        }
    }

    // MARK: - Decomposition

    private func decompose<U: UnicodeProvider>(_ u: UInt32, _ kind: ShaperKind, _ unicode: U) -> (first: UInt32, second: UInt32)? {
        switch kind {
        case .indic:
            switch u {
            case 0x931, 0x9DC, 0x9DD, 0xB94: return nil // Fonts expect these whole.
            default: break
            }
        case .khmer:
            // Split vowels keep their code for the right half.
            switch u {
            case 0x17BE, 0x17BF, 0x17C0, 0x17C4, 0x17C5: return (0x17C1, u)
            default: break
            }
        default: break
        }
        return unicode.decompose(u)
    }

    private func compose<U: UnicodeProvider>(_ a: UInt32, _ b: UInt32, _ plan: ShapePlan, _ unicode: U) -> UInt32? {
        switch plan.kind {
        case .indic, .khmer, .universal:
            // Never recompose split matras.
            if unicode.shapingProperties(of: a).isMark { return nil }
            if plan.kind == .indic, a == 0x9AF, b == 0x9BC { return 0x9DF }
            return unicode.compose(a, b)
        case .hebrew:
            return unicode.compose(a, b) ?? (plan.hasMarkPositioning ? nil : hebrewPresentationForm(a, b))
        default: return unicode.compose(a, b)
        }
    }

    @inline(__always)
    private mutating func outputCharacter<U: UnicodeProvider>(_ u: UInt32, _ glyph: UInt32, _ unicode: U) {
        var g = idx < len ? info[idx] : prev
        g.codepoint = u
        g.nominalGlyph = glyph
        setProperties(&g, unicode)
        outputInfo(g)
    }
    @inline(__always) private mutating func nextCharacter(_ glyph: UInt32) {
        info[idx].nominalGlyph = glyph
        nextGlyph()
    }

    /// Writes the longest (or shortest) decomposition the font can show. Returns how many characters that is.
    private mutating func decompose<U: UnicodeProvider>(
        _ ab: UInt32, shortest: Bool, _ kind: ShaperKind, _ map: borrowing CharacterMap.View, _ unicode: U
    ) -> Int {
        guard let (a, b) = decompose(ab, kind, unicode) else { return 0 }
        let bGlyph = b == 0 ? 0 : map.glyph(b)
        if b != 0, bGlyph == 0 { return 0 }
        let aGlyph = map.glyph(a)
        var n = 0
        if !(shortest && aGlyph != 0) { n = a == ab ? 0 : decompose(a, shortest: shortest, kind, map, unicode) }
        if n == 0 {
            if aGlyph == 0 { return 0 }
            outputCharacter(a, aGlyph, unicode)
            n = 1
        }
        if b != 0 { outputCharacter(b, bGlyph, unicode); n &+= 1 }
        return n
    }

    private mutating func decomposeCurrent<U: UnicodeProvider>(
        shortest: Bool, _ kind: ShaperKind, _ map: borrowing CharacterMap.View, _ unicode: U
    ) {
        let u = info[idx].codepoint
        let glyph = map.glyph(u)
        if shortest, glyph != 0 { nextCharacter(glyph); return }
        if decompose(u, shortest: shortest, kind, map, unicode) != 0 { skipGlyph(); return }
        if glyph != 0 { nextCharacter(glyph); return }
        if info[idx].isUnicodeSpace {
            let space = SpaceKind(scalar: u)
            let g = map.glyph(0x20) != 0 ? map.glyph(0x20) : invisibleGlyph
            if space != .none, g != 0 {
                info[idx].spaceKind = space
                nextCharacter(g)
                scratch.insert(.spaceFallback)
                return
            }
        }
        // A non-breaking hyphen looks like a hyphen.
        if u == 0x2011, map.has(0x2010) { nextCharacter(map.glyph(0x2010)); return }
        nextCharacter(notFoundGlyph)
    }

    private mutating func nextNominal(_ map: borrowing CharacterMap.View) {
        let g = map.glyph(info[idx].codepoint)
        nextCharacter(g != 0 ? g : notFoundGlyph)
    }

    private static func isVariationSelector(_ u: UInt32) -> Bool { u &- 0xFE00 < 16 || u &- 0xE0100 < 240 }

    private mutating func mapVariationSequences(_ end: Int, _ face: ShapingFace, _ map: borrowing CharacterMap.View) {
        while idx < end &- 1, successful {
            guard Self.isVariationSelector(info[idx &+ 1].codepoint) else { nextNominal(map); continue }
            let u = info[idx].codepoint
            if let g = map.glyph(u, selector: info[idx &+ 1].codepoint) {
                info[idx].nominalGlyph = g
                replaceGlyphs(2, with: [u, 0, 0], count: 1)
            } else {
                // Let the font's lookups see the selector.
                nextNominal(map)
                scratch.insert(.variationSelectorFallback)
                info[idx].isVariationSelector = true
                if notFoundVariationSelectorGlyph != nil { info[idx].unicodeProps &= ~GlyphInfo.UProps.ignorable }
                nextNominal(map)
            }
            while idx < end, successful, Self.isVariationSelector(info[idx].codepoint) { nextNominal(map) }
        }
        if idx < end { nextNominal(map) }
    }

    // MARK: - Normalization

    mutating func normalize<U: UnicodeProvider>(_ plan: ShapePlan, _ map: borrowing CharacterMap.View, _ unicode: U) {
        guard len > 0 else { return }
        let mode = options.contains(.doNotCompose) ? .none : plan.kind.normalization
        let always = mode == .none, might = mode != .composedAlways
        var allSimple = true
        let count = len

        clearOutput()
        repeat {
            var end = idx &+ 1
            while end < count, !info[end].isUnicodeMark { end &+= 1 }
            // Leave the base with its marks.
            if end < count { end &-= 1 }
            if might {
                var k = idx
                while k < end {
                    let g = map.glyph(info[k].codepoint)
                    if g == 0 { break }
                    info[k].nominalGlyph = g
                    k &+= 1
                }
                if k > idx { nextGlyphs(k &- idx) }
            }
            while idx < end, successful { decomposeCurrent(shortest: might, plan.kind, map, unicode) }
            if idx == count || !successful { break }

            allSimple = false
            end = idx &+ 1
            while end < count, info[end].isUnicodeMark { end &+= 1 }
            var hasSelector = false
            for i in idx..<end where Self.isVariationSelector(info[i].codepoint) { hasSelector = true; break }
            if hasSelector { mapVariationSequences(end, plan.face, map) }
            else { while idx < end, successful { decomposeCurrent(shortest: always, plan.kind, map, unicode) } }
        } while idx < count && successful
        if successful, outLen != count { allSimple = false }
        sync()

        if !allSimple {
            var i = 0
            while i < len {
                if info[i].combiningClass == 0 { i &+= 1; continue }
                var end = i &+ 1
                while end < len, info[end].combiningClass != 0 { end &+= 1 }
                if end &- i <= maxCombiningMarks {
                    sort(i, end) { $0.combiningClass }
                    switch plan.kind {
                    case .arabic: reorderArabicMarks(i, end)
                    case .hebrew: reorderHebrewMarks(i, end)
                    default: break
                    }
                }
                i = end &+ 1
            }
        }
        if scratch.contains(.cgj), len > 2 {
            // A grapheme joiner that didn't keep marks from being reordered may be skipped by lookups.
            for i in 1..<len &- 1 where info[i].codepoint == 0x34F {
                let next = info[i &+ 1].combiningClass
                if next == 0 || info[i &- 1].combiningClass <= next { info[i].isHidden = false }
            }
        }
        if allSimple || !successful || mode == .none { return }

        clearOutput()
        let total = len
        var starter = 0
        nextGlyph()
        while idx < total, successful {
            if info[idx].isUnicodeMark, starter == outLen &- 1 || prev.combiningClass < info[idx].combiningClass,
               let c = compose(outInfo(starter).codepoint, info[idx].codepoint, plan, unicode), map.has(c) {
                nextGlyph()
                guard successful else { break }
                mergeOutClusters(starter, outLen)
                outLen &-= 1
                var g = outInfo(starter)
                g.codepoint = c
                g.nominalGlyph = map.glyph(c)
                setProperties(&g, unicode)
                setOut(starter, g)
                continue
            }
            nextGlyph()
            if !successful { break }
            if prev.combiningClass == 0 { starter = outLen &- 1 }
        }
        sync()
    }
}
