// FontShaper/Shaper.swift
// From characters to positioned glyphs.

import FontCore
import FontParser
import FontUnicode

extension ShapeBuffer {
    // MARK: - Public interface

    /// Turns the text in the buffer into positioned glyphs of `font`, in visual order.
    ///
    /// Script and direction are guessed from the text where they aren't set. The buffer remembers how to shape for the
    /// fonts, scripts and features it was last used with, so reuse one buffer for many runs.
    public mutating func shape(with font: borrowing ShapingFont, features: [FontFeature] = []) {
        guessSegmentProperties()
        let p = plan(for: font, features: features)
        shape(with: font, features: features, plan: p, unicode: BuiltInUnicodeProvider())
    }

    /// Shapes with a plan made earlier and character properties from elsewhere.
    ///
    /// The plan has to be for the same face, direction, script, language, coordinates and features.
    public mutating func shape<U: UnicodeProvider>(
        with font: borrowing ShapingFont, features: [FontFeature] = [], plan: ShapePlan, unicode: U
    ) {
        precondition(plan.face === font.face, "The plan is for another font.")
        guard len > 0 else { isShaped = true; return }
        let face = plan.face
        enter()
        // Until there is an index, the font's own tables are searched. That may change on the way.
        if let index = plan.index ?? face.index {
            run(font, features, plan, unicode, index, isIndexed: true, data: face.font.data, regions: font.regionScalars, characters: index.characters)
        } else {
            patience = face.patienceLeft
            let before = patience
            run(font, features, plan, unicode, .empty, isIndexed: false, data: face.font.data, regions: font.regionScalars, characters: face.characters)
            face.lose(patience: before &- patience)
        }
        isShaped = true
    }

    /// The plan for the buffer's current settings, from the buffer's own small cache if it is there.
    public mutating func plan(for font: borrowing ShapingFont, features: [FontFeature] = []) -> ShapePlan {
        for i in 0..<plans.count where plans[i].matches(font.face, script, direction, language, features, font.coordinates) {
            if i > 0 { plans.swapAt(i, i &- 1); return plans[i &- 1] }
            return plans[0]
        }
        let p = ShapePlan(face: font.face, script: script, direction: direction, language: language, features: features,
                          coordinates: font.coordinates)
        if plans.count == 16 { plans.removeLast() }
        plans.insert(p, at: 0)
        return p
    }

    // MARK: - Pipeline

    private mutating func run<U: UnicodeProvider>(
        _ font: borrowing ShapingFont, _ features: [FontFeature], _ plan: ShapePlan, _ unicode: U,
        _ index: FaceIndex, isIndexed: Bool, data: borrowing [UInt8], regions: borrowing [Float], characters: borrowing CharacterMap
    ) {
        let face = plan.face
        let map = CharacterMap.View(characters, FontBytes(data.span.bytes))
        let target = direction

        // Characters.
        setProperties(mask: plan.globalMask, unicode)
        insertLeadingCircle(map, unicode)
        formClusters()
        useNativeDirection()
        switch plan.kind {
        case .indic, .universal: constrainVowels(plan, unicode)
        case .hangul: prepareHangul(map, font, unicode)
        case .thai: prepareThai(plan, map)
        default: break
        }
        if target.isBackward { mirror(plan, map, unicode) }
        if target.isVertical, !plan.hasVerticalForms {
            for i in 0..<len {
                let v = verticalForm(info[i].codepoint)
                if v != 0, map.has(v) { info[i].codepoint = v }
            }
        }
        normalize(plan, map, unicode)
        if !chosen.isEmpty { useChosenGlyphs() }

        // Features.
        setFractionMasks(plan, target)
        let reversed = direction != target
        switch plan.kind {
        case .arabic: setUpJoining(plan.arabic, script: plan.script, reversed: reversed, unicode)
        case .hangul: setHangulMasks(plan.features)
        case .indic: setIndicCategories(unicode)
        case .khmer, .myanmar: setKhmerCategories(unicode)
        case .universal: setUniversalCategories(plan, reversed: reversed, unicode)
        default: break
        }
        if !features.isEmpty { setRangeMasks(plan, features) }
        if plan.positionsMarksByFallback, mayHaveMarks { recategorizeMarks() }

        // Glyphs.
        iter.featureStarts = plan.featureStarts
        var place = Place()
        if isIndexed {
            _ = applyRules(plan, from: &place, index.aat, Indexed.self, features, font, map, unicode, data: data, program: index.program, props: index.glyphProps, regions: regions)
        } else if !applyRules(plan, from: &place, index.aat, Searched.self, features, font, map, unicode, data: data, program: index.program, props: [], regions: regions) {
            let index = face.indexed()
            _ = applyRules(plan, from: &place, index.aat, Indexed.self, features, font, map, unicode, data: data, program: index.program, props: index.glyphProps, regions: regions)
        }
        let adjust = plan.adjustsMarksWhenZeroing && direction.isForward
        if plan.zeroesMarks, plan.kind.zeroMarks == .late { zeroMarks(adjust) }
        zeroIgnorables()
        finishOffsets()
        if plan.positionsMarksByFallback, mayHaveMarks { positionMarksByFallback(font, script: plan.script, target: plan.direction, adjustOffsets: adjust) }
        if direction.isBackward { reverseRange(0, len, positions: true) }

        // Cleanup.
        if plan.appliesMorx, !plan.appliesGPOS { removeDeleted() }
        replaceVariationSelectors()
        hideIgnorables(map)
        applyStretch(font)
        propagateFlags()
        if direction != target { swapContext() }
        direction = target
    }

    /// Replaces and positions glyphs, from `place` on. Returns whether it got to the end; otherwise it wants to go on with an index.
    private mutating func applyRules<U: UnicodeProvider, A: RuleAccess>(
        _ plan: ShapePlan, from place: inout Place, _ aat: borrowing AATProgram, _ access: A.Type,
        _ features: [FontFeature], _ font: borrowing ShapingFont, _ map: borrowing CharacterMap.View, _ unicode: U,
        data: borrowing [UInt8], program: borrowing LayoutProgram, props: borrowing [UInt16], regions: borrowing [Float]
    ) -> Bool {
        let face = plan.face
        var v = LayoutView<A>(data: data, program: program, glyphProps: props, regions: regions, face, gpos: place.isPositioning)
        if !place.isPositioning {
            if !place.hasGlyphs {
                place.hasGlyphs = true
                var bits = LookupBits()
                for i in 0..<len {
                    var g = info[i]
                    let glyph = g.nominalGlyph
                    g.codepoint = glyph
                    g.ligProps = 0; g.syllable = 0
                    g.glyphProps = v.hasGlyphClasses ? v.props(glyph)
                        : g.generalCategory == .nonSpacingMark && g.unicodeProps & GlyphInfo.UProps.ignorable == 0
                        ? GlyphInfo.GProps.mark : GlyphInfo.GProps.base
                    info[i] = g
                    bits |= v.bits(glyph)
                }
                digest = bits
                laneIsCurrent = false
                if !A.isIndexed { updateDigest(v) }
            } else { updateDigest(v) }
            if !plan.appliesMorx {
                if !substitute(plan, from: &place, v, font, unicode) { return false }
            } else {
                // State machines only ever run with an index.
                let v = LayoutView<Indexed>(data: data, program: program, glyphProps: props, regions: regions, face, gpos: false)
                if plan.aatMap.ends.count == 1, !Self.hasRanges(features) {
                    substituteAAT(plan.aatMap, aat, v, glyphCount: face.glyphCount)
                } else {
                    let m = aat.map(v.all, features: features, language: plan.language)
                    substituteAAT(m, aat, v, glyphCount: face.glyphCount)
                }
                if plan.appliesGPOS { removeDeleted() }
            }
            place = Place(isPositioning: true)
            clearPositions()
            setAdvances(font, map)
            if plan.zeroesMarks, plan.kind.zeroMarks == .early { zeroMarks(plan.adjustsMarksWhenZeroing && direction.isForward) }
        }
        if plan.appliesGPOS {
            if !v.gpos { v.goOnToPositioning(face) }
            if !position(plan, from: &place, v, font) { return false }
        }
        if plan.appliesKerx || plan.appliesKern {
            kernAAT(plan, aat, LayoutView<Indexed>(data: data, program: program, glyphProps: props, regions: regions, face, gpos: true), font)
        }
        if plan.appliesTrak { track(font, map.bytes) }
        return true
    }

    private static func hasRanges(_ features: [FontFeature]) -> Bool {
        for f in features where !f.isGlobal { return true }
        return false
    }

    // MARK: - Characters

    private mutating func useChosenGlyphs() {
        for i in 0..<len {
            let c = info[i], k = partitionPoint(chosen.count) { chosen[$0].cluster < c.cluster }
            if k < chosen.count, chosen[k].cluster == c.cluster, chosen[k].scalar == c.codepoint { info[i].nominalGlyph = chosen[k].glyph }
        }
    }

    private mutating func insertLeadingCircle<U: UnicodeProvider>(_ map: borrowing CharacterMap.View, _ unicode: U) {
        guard options.contains(.beginningOfText), !options.contains(.doNotInsertDottedCircle), preCount == 0,
              info[0].isUnicodeMark, map.has(0x25CC) else { return }
        clearOutput()
        var g = GlyphInfo(codepoint: 0x25CC, cluster: info[0].cluster)
        setProperties(&g, unicode)
        g.mask = info[0].mask
        outputInfo(g)
        sync()
    }

    private mutating func formClusters() {
        guard scratch.contains(.continuations), len > 0 else { return }
        info[0].isContinuation = false
        var start = 0
        while start < len {
            let end = graphemeEnd(start)
            mergeGraphemeClusters(start, end)
            start = end
        }
    }

    /// Fonts are written for text running the way its script does; reverse text that runs the other way.
    private mutating func useNativeDirection() {
        var native = script.horizontalDirection
        if native == .rightToLeft, direction == .leftToRight {
            // Digits run left to right in every script.
            var hasNumber = false, hasLetter = false
            for i in 0..<len {
                let c = info[i].rawCategory
                if c >= 5, c <= 9 { hasLetter = true; break }
                if c == 13 || info[i].codepoint &- 0x1F1E6 < 26 { hasNumber = true }
            }
            if hasNumber, !hasLetter { native = .leftToRight }
        }
        if direction.isHorizontal ? native != .invalid && direction != native : direction != .topToBottom {
            reverseGraphemes()
            direction = direction.reversed
            swapContext()
        }
    }

    private mutating func mirror<U: UnicodeProvider>(_ plan: ShapePlan, _ map: borrowing CharacterMap.View, _ unicode: U) {
        for i in 0..<len {
            let u = info[i].codepoint
            if unicode.shapingProperties(of: u).hasMirror, case let m = unicode.mirror(u), m != u, map.has(m) { info[i].codepoint = m }
            else { info[i].mask |= plan.mirrorMask }
        }
    }

    // MARK: - Features

    private mutating func setFractionMasks(_ plan: ShapePlan, _ target: Direction) {
        guard scratch.contains(.fractionSlash), plan.hasFractions else { return }
        let before = plan.fractionMask | (direction.isForward ? plan.numeratorMask : plan.denominatorMask)
        let after = plan.fractionMask | (direction.isForward ? plan.denominatorMask : plan.numeratorMask)
        let maxDigits = 126
        var i = 0
        while i < len {
            defer { i &+= 1 }
            guard info[i].codepoint == 0x2044 else { continue }
            var start = i, end = i &+ 1
            while start > 0, i &- start < maxDigits, info[start &- 1].generalCategory == .decimalNumber { start &-= 1 }
            while end < len, end &- i &- 1 < maxDigits, info[end].generalCategory == .decimalNumber { end &+= 1 }
            if direction == target { unsafeToConcat(start, min(end &+ 1, len)) } else { unsafeToConcat(max(0, start &- 1), end) }
            if start == i || end == i &+ 1 { continue }
            unsafeToBreak(start, end)
            for k in start..<i { info[k].mask |= before }
            info[i].mask |= plan.fractionMask
            for k in i &+ 1..<end { info[k].mask |= after }
            i = end &- 1
        }
    }

    /// Applies feature settings that cover only part of the run. A later setting for the whole run cancels earlier ones.
    private mutating func setRangeMasks(_ plan: ShapePlan, _ features: [FontFeature]) {
        for (i, f) in features.enumerated() where !f.isGlobal {
            guard let p = plan.features.find(f.tag), !p.isGlobal || p.shift != 31, p.mask != 0 else { continue }
            var cancelled = false
            for g in features[(i &+ 1)...] where g.isGlobal && g.tag == f.tag { cancelled = true; break }
            if cancelled || p.shift == 31 { continue }
            setMasks(f.clampedValue &<< p.shift, p.mask, from: Int(f.start), to: Int(f.end))
        }
    }

    // MARK: - Lookups

    /// The lookup that comes next.
    private struct Place { var isPositioning = false, stage = 0, lookup = 0, hasGlyphs = false }

    /// Applies the lookups from `place` on.
    @inline(always)
    private mutating func substitute<U: UnicodeProvider>(
        _ plan: ShapePlan, from place: inout Place, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont, _ unicode: U
    ) -> Bool {
        iter.gpos = false
        while place.stage < plan.subStages.count {
            let stage = plan.subStages[place.stage]
            while place.lookup < stage.end, successful {
                if !apply(plan.subLookups, plan.subStarts, place.lookup, v, font) { return false }
                place.lookup &+= 1
            }
            place.stage &+= 1
            var changed = false
            if stage.pause != .none, stage.pause != .clearSubstituted { laneIsCurrent = false }
            switch stage.pause {
            case .none: break
            case .clearSubstituted: for i in 0..<len { info[i].glyphProps &= ~GlyphInfo.GProps.substituted }
            case .recordStretch: recordStretch(plan.arabic)
            case .arabicFallback:
                if let f = plan.arabicFallback { substitute(f, f.data, f.program, font, v); changed = true }
            case .indicSyllables: findIndicSyllables(plan)
            case .indicInitial: changed = reorderIndicInitially(plan, v)
            case .indicFinal: reorderIndicFinally(plan, unicode)
            case .khmerSyllables: findKhmerSyllables()
            case .khmerReorder: changed = reorderKhmer(plan)
            case .myanmarSyllables: findMyanmarSyllables()
            case .myanmarReorder: changed = reorderMyanmar(plan)
            case .useSyllables: findUniversalSyllables(plan)
            case .useRecordReph: recordUniversalReph(plan)
            case .useRecordPref: recordUniversalPref()
            case .useReorder: changed = reorderUniversal(plan)
            }
            if changed { updateDigest(v) }
        }
        return true
    }

    /// Applies a lookup, unless searching for its rules would take longer than making an index.
    @inline(__always)
    private mutating func apply(_ list: [PlanLookup], _ starts: [LookupStart], _ i: Int, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        let l = list[i], bit: UInt64 = 1 &<< UInt64(l.index & 63)
        guard v.isIndexed ? (digest.first & bit != 0 || isMidway) && Int(l.index) < v.lookupCount : starts[i].digest.mayMeet(seen) else { return true }
        iter.mask = l.mask
        iter.autoZWNJ = l.autoZWNJ
        iter.autoZWJ = l.autoZWJ
        iter.perSyllable = l.perSyllable
        iter.randomShift = l.randomShift
        if !v.isIndexed { return run(starts[i], v, font) }
        run(v.lookups[v.base &+ Int(l.index)], bit: bit, v, font)
        return true
    }

    /// As with `substitute`.
    @inline(always)
    private mutating func position(_ plan: ShapePlan, from place: inout Place, _ v: borrowing LayoutView<some RuleAccess>, _ font: borrowing ShapingFont) -> Bool {
        iter.gpos = true
        updateDigest(v)
        while place.lookup < plan.posLookups.count, successful {
            if !apply(plan.posLookups, plan.posStarts, place.lookup, v, font) { return false }
            place.lookup &+= 1
        }
        return true
    }

    private mutating func substitute(
        _ f: ArabicFallback, _ data: borrowing [UInt8], _ program: borrowing LayoutProgram, _ font: borrowing ShapingFont, _ original: borrowing LayoutView<some RuleAccess>
    ) {
        let none: [Float] = []
        let props = font.face.indexed().glyphProps
        let v = LayoutView<Indexed>(data: data, program: program, glyphProps: props, regions: none, hasGlyphClasses: original.hasGlyphClasses, end: data.count)
        let lookups = f.masks.enumerated().map { PlanLookup(index: UInt16($0.offset), autoZWNJ: true, autoZWJ: true, perSyllable: false, randomShift: 0xFF, mask: $0.element) }
        for i in 0..<lookups.count {
            updateDigest(v)
            _ = apply(lookups, [], i, v, font)
        }
    }

    // MARK: - Positions

    private mutating func setAdvances(_ font: borrowing ShapingFont, _ map: borrowing CharacterMap.View) {
        if direction.isHorizontal {
            font.setAdvances(info.span.extracting(first: len), &pos, map.bytes)
        } else {
            for i in 0..<len {
                let g = info[i].codepoint, o = font.verticalOrigin(of: g)
                pos[i].yAdvance = font.verticalAdvance(of: g)
                pos[i].xOffset = 0 &- o.x
                pos[i].yOffset = 0 &- o.y
            }
        }
        if scratch.contains(.spaceFallback) { setSpaceWidths(font, map) }
    }

    private mutating func zeroMarks(_ adjustOffsets: Bool) {
        for i in 0..<len where info[i].isMarkGlyph {
            if adjustOffsets { pos[i].xOffset &-= pos[i].xAdvance; pos[i].yOffset &-= pos[i].yAdvance }
            pos[i].xAdvance = 0; pos[i].yAdvance = 0
        }
    }

    private mutating func zeroIgnorables() {
        guard scratch.contains(.defaultIgnorables), options.isDisjoint(with: [.preserveDefaultIgnorables, .removeDefaultIgnorables])
        else { return }
        let horizontal = direction.isHorizontal
        for i in 0..<len where info[i].isDefaultIgnorable {
            pos[i].xAdvance = 0; pos[i].yAdvance = 0
            if horizontal { pos[i].xOffset = 0 } else { pos[i].yOffset = 0 }
        }
    }

    // MARK: - Cleanup

    private mutating func removeDeleted() {
        if scratch.contains(.aatDeleted) { deleteGlyphsInPlace { $0.isAATDeleted } }
    }

    private mutating func replaceVariationSelectors() {
        guard scratch.contains(.variationSelectorFallback), let g = notFoundVariationSelectorGlyph else { return }
        for i in 0..<len where info[i].isVariationSelector {
            info[i].codepoint = g
            pos[i] = GlyphPosition()
            info[i].isVariationSelector = false
        }
    }

    private mutating func hideIgnorables(_ map: borrowing CharacterMap.View) {
        guard scratch.contains(.defaultIgnorables), !options.contains(.preserveDefaultIgnorables) else { return }
        let blank = invisibleGlyph != 0 ? invisibleGlyph : map.glyph(0x20)
        if blank != 0, !options.contains(.removeDefaultIgnorables) {
            for i in 0..<len where info[i].isDefaultIgnorable { info[i].codepoint = blank }
        } else { deleteGlyphsInPlace { $0.isDefaultIgnorable } }
    }

    /// Whether there may be characters that stand on others or can't be seen. Most text has none.
    private var mayHaveMarks: Bool { !scratch.isDisjoint(with: [.continuations, .defaultIgnorables]) }

    /// Makes the flags of all glyphs of a cluster agree.
    private mutating func propagateFlags() {
        var keep = glyphFlagsMask
        if !options.contains(.produceUnsafeToConcat) { keep &= ~unsafeToConcatBit }
        let tatweel = options.contains(.produceSafeToInsertTatweel)
        var start = 0
        while start < len {
            var m = info[start].mask, end = start &+ 1
            let cluster = info[start].cluster
            while end < len, info[end].cluster == cluster { m |= info[end].mask; end &+= 1 }
            if tatweel {
                if m & 1 != 0 { m &= ~tatweelBit }
                if m & tatweelBit != 0 { m |= unsafeToBreakBits }
            }
            m &= keep
            for i in start..<end { info[i].mask = m }
            start = end
        }
    }
}

/// Presentation form of punctuation for vertical lines, 0 if there is none.
private func verticalForm(_ u: UInt32) -> UInt32 {
    switch u {
    case 0x2013: 0xFE32
    case 0x2014: 0xFE31
    case 0x2025: 0xFE30
    case 0x2026: 0xFE19
    case 0x3001: 0xFE11
    case 0x3002: 0xFE12
    case 0x3008: 0xFE3F
    case 0x3009: 0xFE40
    case 0x300A: 0xFE3D
    case 0x300B: 0xFE3E
    case 0x300C...0x300F: 0xFE41 &+ (u &- 0x300C)
    case 0x3010: 0xFE3B
    case 0x3011: 0xFE3C
    case 0x3014: 0xFE39
    case 0x3015: 0xFE3A
    case 0x3016: 0xFE17
    case 0x3017: 0xFE18
    case 0xFE4F: 0xFE34
    case 0xFF01: 0xFE15
    case 0xFF08: 0xFE35
    case 0xFF09: 0xFE36
    case 0xFF0C: 0xFE10
    case 0xFF1A: 0xFE13
    case 0xFF1B: 0xFE14
    case 0xFF1F: 0xFE16
    case 0xFF3B: 0xFE47
    case 0xFF3D: 0xFE48
    case 0xFF3F: 0xFE33
    case 0xFF5B: 0xFE37
    case 0xFF5D: 0xFE38
    default: 0
    }
}
