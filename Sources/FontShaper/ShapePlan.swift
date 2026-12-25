// FontShaper/ShapePlan.swift
// Everything about shaping that depends on the font, script, language and features but not on the text.

import FontCore
import FontParser
import FontUnicode

/// An OpenType feature setting, for the whole run or part of it.
@frozen
public struct FontFeature: Equatable, Hashable, BitwiseCopyable, Sendable {
    public var tag: Tag
    /// 0 is off, 1 on; larger values pick an alternate.
    public var value: UInt32
    /// Cluster values the setting applies to. `end` is exclusive; `.max` means no limit.
    public var start: UInt32
    public var end: UInt32

    @inlinable public init(_ tag: Tag, _ value: UInt32 = 1, from start: UInt32 = 0, to end: UInt32 = .max) {
        self.tag = tag; self.value = value; self.start = start; self.end = end
    }
    @inlinable public var isGlobal: Bool { start == 0 && end == .max }
    var clampedValue: UInt32 { value <= 255 ? value : 0 }
}

struct PlanLookup: BitwiseCopyable, Sendable {
    var index: UInt16
    var autoZWNJ: Bool
    var autoZWJ: Bool
    var perSyllable: Bool
    var randomShift: UInt8
    var mask: UInt32
}

/// Work done between two groups of lookups.
enum Pause: UInt8, Sendable {
    case none, clearSubstituted
    case recordStretch, arabicFallback
    case indicSyllables, indicInitial, indicFinal
    case khmerSyllables, khmerReorder
    case myanmarSyllables, myanmarReorder
    case useSyllables, useRecordReph, useRecordPref, useReorder
}

struct PlanStage: BitwiseCopyable, Sendable {
    var end: Int
    var pause: Pause
}

struct PlanFeature: BitwiseCopyable, Sendable {
    var tag: Tag
    var index: (sub: Int32, pos: Int32)
    var stage: (sub: Int32, pos: Int32)
    var shift: UInt32
    var mask: UInt32
    var oneMask: UInt32
    var isGlobal: Bool
    var autoZWNJ: Bool
    var autoZWJ: Bool
    var random: Bool
    var perSyllable: Bool
}

struct PlanFeatures: Sendable {
    var list: [PlanFeature] = []
    func find(_ tag: Tag) -> PlanFeature? {
        let lo = partitionPoint(list.count) { list[$0].tag < tag }
        return lo < list.count && list[lo].tag == tag ? list[lo] : nil
    }
    func oneMask(_ tag: Tag) -> UInt32 { find(tag)?.oneMask ?? 0 }
    func mask(_ tag: Tag) -> UInt32 { find(tag)?.mask ?? 0 }
}

/// Which script-specific behaviour a run gets.
enum ShaperKind: UInt8, Sendable {
    case standard, plain, arabic, hebrew, hangul, thai, indic, khmer, myanmar, zawgyi, universal

    init(script: Script, direction: Direction, gsubScript: Tag) {
        let unspecific = gsubScript == .dflt || gsubScript == .latn
        switch script {
        case .arabic: self = direction.isHorizontal ? .arabic : .standard
        case .syriac: self = gsubScript != .dflt && direction.isHorizontal ? .arabic : .standard
        case .thai, .lao: self = .thai
        case .zawgyi: self = .zawgyi
        case .hangul: self = .hangul
        case .hebrew: self = .hebrew
        case .bengali, .devanagari, .gujarati, .gurmukhi, .kannada, .malayalam, .oriya, .tamil, .telugu:
            self = unspecific ? .standard : gsubScript.rawValue & 0xFF == 0x33 ? .universal : .indic
        case .khmer: self = .khmer
        case .myanmar: self = unspecific || gsubScript == .mymr ? .standard : .myanmar
        case .tibetan, .mongolian, .sinhala, .buhid, .hanunoo, .tagalog, .tagbanwa, .limbu, .taiLe, .buginese, .kharoshthi,
             .sylotiNagri, .tifinagh, .balinese, .nko, .phagsPa, .cham, .kayahLi, .lepcha, .rejang, .saurashtra, .sundanese,
             .egyptianHieroglyphs, .javanese, .kaithi, .meeteiMayek, .taiTham, .taiViet, .batak, .brahmi, .mandaic, .chakma,
             .miao, .sharada, .takri, .duployan, .grantha, .khojki, .khudawadi, .mahajani, .manichaean, .modi, .pahawhHmong,
             .psalterPahlavi, .siddham, .tirhuta, .ahom, .multani, .adlam, .bhaiksuki, .marchen, .newa, .masaramGondi,
             .soyombo, .zanabazarSquare, .dogra, .gunjalaGondi, .hanifiRohingya, .makasar, .medefaidrin, .oldSogdian,
             .sogdian, .elymaic, .nandinagari, .nyiakengPuachueHmong, .wancho, .chorasmian, .divesAkuru, .khitanSmallScript,
             .yezidi, .cyproMinoan, .oldUyghur, .tangsa, .toto, .vithkuqi, .kawi, .nagMundari, .garay, .gurungKhema,
             .kiratRai, .olOnal, .sunuwar, .todhri, .tuluTigalari, .beriaErfe, .sidetic, .taiYo, .tolongSiki, .jurchen,
             .protoCuneiform, .seal:
            self = unspecific ? .standard : .universal
        default: self = .standard
        }
    }

    enum ZeroMarks { case never, early, late }
    var zeroMarks: ZeroMarks {
        switch self {
        case .standard, .arabic, .hebrew, .thai: .late
        case .myanmar, .universal: .early
        case .plain, .hangul, .indic, .khmer, .zawgyi: .never
        }
    }
    /// Whether marks and kerning are positioned by guesswork when the font says nothing.
    var usesFallbackPositioning: Bool {
        switch self {
        case .standard, .arabic, .hebrew, .hangul: true
        default: false
        }
    }
    enum Normalization { case none, composed, composedAlways }
    var normalization: Normalization {
        switch self {
        case .hangul, .zawgyi: .none
        case .indic, .khmer, .myanmar, .universal: .composedAlways
        default: .composed
        }
    }
}

extension Script {
    var hasCursiveJoining: Bool {
        switch self {
        case .adlam, .arabic, .chorasmian, .hanifiRohingya, .mandaic, .manichaean, .mongolian, .nko, .oldUyghur, .phagsPa,
             .psalterPahlavi, .sogdian, .syriac: true
        default: false
        }
    }
}

/// How to shape one kind of run. Plans are immutable and can be shared between threads.
///
/// `ShapeBuffer.shape(with:features:)` makes and remembers plans by itself; create one only to control when that happens.
public final class ShapePlan: Sendable {
    public let face: ShapingFace
    public let script: Script
    public let direction: Direction
    public let language: LanguageTag
    let userFeatures: [FontFeature]
    let coordinates: [F2Dot14]

    let kind: ShaperKind
    let features: PlanFeatures
    let subLookups: [PlanLookup]
    /// Where the lookups start, for as long as the face has no index. Otherwise empty.
    let subStarts: [LookupStart]
    let posStarts: [LookupStart]
    /// The face's index, if there was one. Plans made without are made again once there is.
    let index: FaceIndex?
    let posLookups: [PlanLookup]
    let subStages: [PlanStage]
    let chosenScripts: (sub: Tag, pos: Tag)
    let foundScript: Bool

    let globalMask: UInt32
    let featureStarts: UInt32
    let fractionMask: UInt32
    let numeratorMask: UInt32
    let denominatorMask: UInt32
    let hasFractions: Bool
    let mirrorMask: UInt32
    let kernMask: UInt32
    let hasVerticalForms: Bool

    let hasMarkPositioning: Bool
    let appliesGPOS: Bool
    let appliesMorx: Bool
    let appliesKerx: Bool
    let appliesKern: Bool
    let appliesTrak: Bool
    let zeroesMarks: Bool
    let adjustsMarksWhenZeroing: Bool
    let positionsMarksByFallback: Bool

    let arabic: ArabicPlan
    let arabicFallback: ArabicFallback?
    let syllabic: SyllabicPlan
    let aatMap: AATMap

    public init(
        face: ShapingFace, script: Script, direction: Direction, language: LanguageTag = .none,
        features user: [FontFeature] = [], coordinates: [F2Dot14] = []
    ) {
        self.face = face
        self.script = script
        self.direction = direction
        self.language = language
        self.userFeatures = user
        self.coordinates = coordinates
        let data = face.font.data
        let b = FontBytes(data.span.bytes)
        let store = face.layoutVariations
        let regions = store == 0 || coordinates.isEmpty ? [] : ItemVariations(b, store, coordinates: coordinates).scalars

        let tags = language.openTypeTags(script: script)
        var sub = LayoutTable(b, at: face.gsub), pos = LayoutTable(b, at: face.gpos)
        sub.select(b, scripts: tags.scripts, languages: tags.languages)
        pos.select(b, scripts: tags.scripts, languages: tags.languages)
        sub.selectVariation(b, store: store, regions: regions.span, at: coordinates)
        pos.selectVariation(b, store: store, regions: regions.span, at: coordinates)

        let morx = (face.morx != 0 || face.mort != 0) && (direction.isHorizontal || face.gsub == 0)
        let native = ShaperKind(script: script, direction: direction, gsubScript: sub.chosenScript)
        let kind: ShaperKind = morx && native != .standard ? .plain : native
        self.kind = kind

        var builder = PlanBuilder(sub: sub, pos: pos, script: script)
        builder.collect(b, kind: kind, direction: direction, user: user)
        builder.compile(b, store: store, regions: regions.span, coordinates: coordinates)
        let features = builder.features
        self.features = features
        subLookups = builder.subLookups
        posLookups = builder.posLookups
        subStages = builder.compiledStages
        chosenScripts = (sub.chosenScript, pos.chosenScript)
        foundScript = sub.foundScript
        globalMask = builder.globalMask
        featureStarts = builder.featureStarts

        var userMask: UInt32 = 0
        for f in user where f.isGlobal { userMask |= features.mask(f.tag) }
        let frac = features.oneMask(.frac), numr = features.oneMask(.numr), dnom = features.oneMask(.dnom)
        fractionMask = frac & ~userMask
        numeratorMask = numr & ~userMask
        denominatorMask = dnom & ~userMask
        hasFractions = (frac != 0 || (numr != 0 && dnom != 0)) && (frac | numr | dnom) & ~userMask != 0
        mirrorMask = features.oneMask(.rtlm)
        hasVerticalForms = direction.isVertical && (features.oneMask(.vert) != 0 || sub.findAnywhere(b, .vert) >= 0
                                                    || pos.findAnywhere(b, .vert) >= 0)

        let kernTag: Tag = direction.isHorizontal ? .kern : .vkrn
        kernMask = features.mask(kernTag)
        let required = pos.requiredFeature(b)
        let hasPosKern = (features.find(kernTag)?.index.pos ?? -1) >= 0 || (required >= 0 && pos.featureTag(b, required) == kernTag)

        let hasSub = !morx && face.gsub != 0
        let hasPos = face.gpos != 0 && (kind != .hebrew || pos.chosenScript == .hebr)
        let hasKerx = face.kerx != 0
        var gpos = hasPos, kerx = false
        if hasKerx, !(hasSub && hasPos) { kerx = true; gpos = false }
        let needsKerning = !hasPosKern || !gpos
        if needsKerning, hasKerx { kerx = true }
        let old = KernTable.traits(b, face.kern)
        let fallback = native.usesFallbackPositioning
        let kern = needsKerning && !kerx && face.kern != 0 && fallback
        appliesMorx = morx
        appliesGPOS = gpos
        appliesKerx = kerx
        appliesKern = kern
        appliesTrak = face.trak != 0 && face.hasStat
        zeroesMarks = native.zeroMarks != .never && (!kerx || gpos) && (!kern || !old.hasStateMachine)
        hasMarkPositioning = gpos && (pos.find(b, .mark) >= 0 || sub.find(b, .mark) >= 0)
        let adjusts = !gpos && !kerx && (!kern || !old.hasCrossStream)
        positionsMarksByFallback = adjusts && fallback
        adjustsMarksWhenZeroing = adjusts && !morx

        // State machines need the index.
        if morx || kerx || kern { face.prepare() }
        index = face.index
        let isProvisional = index == nil
        let subSource = face.source(gpos: false), posSource = face.source(gpos: true)
        subStarts = isProvisional && !morx ? builder.subLookups.map { LookupStart(b, lookup: subSource.lookup(b, Int($0.index)), gpos: false) } : []
        posStarts = isProvisional && gpos ? builder.posLookups.map { LookupStart(b, lookup: posSource.lookup(b, Int($0.index)), gpos: true) } : []

        arabic = ArabicPlan(features, userMask: userMask)
        arabicFallback = builder.usesArabicFallback ? ArabicFallback(face: face, features: features) : nil
        syllabic = SyllabicPlan(kind: kind, script: script, face: face, features: features, stages: builder.compiledStages,
                                lookups: builder.subLookups, gsubScript: sub.chosenScript)
        var global = true
        for f in user where !f.isGlobal { global = false }
        aatMap = morx && global ? face.indexed().aat.map(b, features: user, language: language) : AATMap()
    }

    func matches(
        _ face: ShapingFace, _ script: Script, _ direction: Direction, _ language: LanguageTag, _ user: [FontFeature], _ coords: [F2Dot14]
    ) -> Bool {
        guard self.face === face, self.script == script, self.direction == direction, userFeatures.count == user.count,
              self.language == language, coordinates == coords else { return false }
        for i in 0..<user.count {
            let a = userFeatures[i], b = user[i]
            if a.tag != b.tag || a.value != b.value || a.isGlobal != b.isGlobal { return false }
        }
        return index != nil || face.index == nil
    }
}

// MARK: - Builder

struct PlanBuilder {
    struct Flags: OptionSet {
        let rawValue: UInt8
        static let global = Flags(rawValue: 1)
        static let hasFallback = Flags(rawValue: 2)
        static let manualZWNJ = Flags(rawValue: 4)
        static let manualZWJ = Flags(rawValue: 8)
        /// Use the feature even if the script does not list it.
        static let anywhere = Flags(rawValue: 0x10)
        static let random = Flags(rawValue: 0x20)
        static let perSyllable = Flags(rawValue: 0x40)
        static let manualJoiners: Flags = [.manualZWNJ, .manualZWJ]
    }
    private struct Request {
        var tag: Tag
        var maxValue: UInt32
        var defaultValue: UInt32
        var flags: Flags
        var stage: Int32
    }

    let sub: LayoutTable
    let pos: LayoutTable
    let script: Script
    private var requests: [Request] = []
    private var stage: Int32 = 0
    private var pauses: [Pause] = []

    private(set) var features = PlanFeatures()
    private(set) var subLookups: [PlanLookup] = []
    private(set) var posLookups: [PlanLookup] = []
    private(set) var compiledStages: [PlanStage] = []
    private(set) var globalMask = globalMaskBit
    private(set) var featureStarts = globalMaskBit
    private(set) var usesArabicFallback = false

    init(sub: LayoutTable, pos: LayoutTable, script: Script) {
        self.sub = sub; self.pos = pos; self.script = script
    }

    private mutating func add(_ tag: Tag, _ flags: Flags = [], _ value: UInt32 = 1) {
        requests.append(Request(tag: tag, maxValue: value, defaultValue: flags.contains(.global) ? value : 0, flags: flags, stage: stage))
    }
    private mutating func enable(_ tag: Tag, _ flags: Flags = [], _ value: UInt32 = 1) { add(tag, flags.union(.global), value) }
    private mutating func pause(_ p: Pause = .none) { pauses.append(p); stage &+= 1 }
    private func has(_ b: borrowing FontBytes, _ tag: Tag) -> Bool { sub.find(b, tag) >= 0 || pos.find(b, tag) >= 0 }

    mutating func collect(_ b: borrowing FontBytes, kind: ShaperKind, direction: Direction, user: [FontFeature]) {
        enable(.rvrn)
        pause()
        switch direction {
        case .leftToRight: enable(.ltra); enable(.ltrm)
        case .rightToLeft: enable(.rtla); add(.rtlm)
        default: break
        }
        add(.frac); add(.numr); add(.dnom)
        enable(.rand, .random, 255)
        enable(.harf); enable(.HARF)
        collectScript(b, kind)
        enable(.buzz); enable(.BUZZ)
        enable(.abvm); enable(.blwm); enable(.ccmp); enable(.locl)
        enable(.mark, .manualJoiners); enable(.mkmk, .manualJoiners)
        enable(.rlig)
        if direction.isHorizontal {
            enable(.calt); enable(.clig); enable(.curs); enable(.dist)
            enable(.kern, .hasFallback)
            enable(.liga); enable(.rclt)
        } else {
            enable(.vkrn, .hasFallback, 0)
            enable(.vert, .anywhere)
        }
        for f in user { add(f.tag, f.isGlobal ? .global : [], f.clampedValue) }
        switch kind {
        case .hangul: add(.calt)
        case .indic:
            add(.half, [], 0)
            enable(.liga, [], 0)
            pause()
        case .khmer:
            enable(.clig)
            enable(.liga, [], 0)
        default: break
        }
    }

    private mutating func collectScript(_ b: borrowing FontBytes, _ kind: ShaperKind) {
        let perSyllable: Flags = .perSyllable
        switch kind {
        case .arabic:
            enable(.stch)
            pause(.recordStretch)
            enable(.ccmp, .manualZWJ); enable(.locl, .manualZWJ)
            pause()
            let isArabic = script == .arabic
            usesArabicFallback = isArabic
            let forms = ArabicPlan.features
            for i in 0..<forms.count {
                let t = forms[i]
                let hasFallback = isArabic && t != .fin2 && t != .fin3 && t != .med2
                if hasFallback, has(b, t) { usesArabicFallback = false }
                add(t, hasFallback ? [.manualZWJ, .hasFallback] : .manualZWJ)
                pause()
            }
            pause()
            enable(.rlig, [.manualZWJ, .hasFallback])
            if isArabic { pause(usesArabicFallback ? .arabicFallback : .none) }
            enable(.calt, .manualZWJ)
            if !has(b, .rclt) { pause() }
            enable(.liga, .manualZWJ); enable(.clig, .manualZWJ); enable(.mset, .manualZWJ)
        case .hangul:
            add(.ljmo); add(.vjmo); add(.tjmo)
        case .indic:
            pause(.indicSyllables)
            enable(.locl, perSyllable); enable(.ccmp, perSyllable)
            pause(.indicInitial)
            let tags = IndicFeature.tags
            for i in 0..<tags.count {
                let t = tags[i]
                if i == IndicFeature.basicCount { pause(.indicFinal) }
                add(t, IndicFeature.isGlobal(i) ? [.global, .manualJoiners, perSyllable] : [.manualJoiners, perSyllable])
                if i < IndicFeature.basicCount { pause() }
            }
        case .khmer:
            pause(.khmerSyllables)
            pause(.khmerReorder)
            enable(.locl, perSyllable); enable(.ccmp, perSyllable)
            add(.pref, [.manualJoiners, perSyllable]); add(.blwf, [.manualJoiners, perSyllable])
            add(.abvf, [.manualJoiners, perSyllable]); add(.pstf, [.manualJoiners, perSyllable])
            add(.cfar, [.manualJoiners, perSyllable])
            pause()
            enable(.pres, .manualJoiners); enable(.abvs, .manualJoiners)
            enable(.blws, .manualJoiners); enable(.psts, .manualJoiners)
        case .myanmar:
            pause(.myanmarSyllables)
            enable(.locl, perSyllable); enable(.ccmp, perSyllable)
            pause(.myanmarReorder)
            enable(.rphf, [.manualZWJ, perSyllable]); pause()
            enable(.pref, [.manualZWJ, perSyllable]); pause()
            enable(.blwf, [.manualZWJ, perSyllable]); pause()
            enable(.pstf, [.manualZWJ, perSyllable]); pause()
            pause()
            enable(.pres, .manualZWJ); enable(.abvs, .manualZWJ); enable(.blws, .manualZWJ); enable(.psts, .manualZWJ)
        case .universal:
            pause(.useSyllables)
            enable(.locl, perSyllable); enable(.ccmp, perSyllable); enable(.nukt, perSyllable)
            enable(.akhn, [.manualZWJ, perSyllable])
            pause(.clearSubstituted)
            add(.rphf, [.manualZWJ, perSyllable])
            pause(.useRecordReph)
            pause(.clearSubstituted)
            enable(.pref, [.manualZWJ, perSyllable])
            pause(.useRecordPref)
            for t: Tag in [.rkrf, .abvf, .blwf, .half, .pstf, .vatu, .cjct] { enable(t, [.manualZWJ, perSyllable]) }
            pause(.useReorder)
            pause()
            add(.isol); add(.`init`); add(.medi); add(.fina)
            pause()
            enable(.abvs, .manualZWJ); enable(.blws, .manualZWJ); enable(.haln, .manualZWJ)
            enable(.pres, .manualZWJ); enable(.psts, .manualZWJ)
        default: break
        }
    }

    mutating func compile(_ b: borrowing FontBytes, store: Int, regions: Span<Float>, coordinates: [F2Dot14]) {
        // Requests for the same feature combine; later ones win. The sort is stable.
        var order = Array(0..<requests.count)
        order.sort { requests[$0].tag == requests[$1].tag ? $0 < $1 : requests[$0].tag < requests[$1].tag }
        var merged: [Request] = []
        for i in order {
            let r = requests[i]
            guard let last = merged.last, last.tag == r.tag else { merged.append(r); continue }
            var m = last
            if r.flags.contains(.global) {
                m.flags.insert(.global)
                m.maxValue = r.maxValue
                m.defaultValue = r.defaultValue
            } else {
                m.flags.remove(.global)
                m.maxValue = max(m.maxValue, r.maxValue)
            }
            if r.flags.contains(.hasFallback) { m.flags.insert(.hasFallback) }
            m.stage = min(m.stage, r.stage)
            merged[merged.count &- 1] = m
        }

        let requiredSub = sub.requiredFeature(b), requiredPos = pos.requiredFeature(b)
        let requiredSubTag = sub.featureTag(b, max(0, requiredSub))
        var requiredStage: Int32 = 0
        // Bits 0-2 are the glyph flags and bit 31 is set on every glyph.
        var nextBit: UInt32 = 4
        for r in merged {
            if requiredSub >= 0, requiredSubTag == r.tag { requiredStage = r.stage }
            let isPlainGlobal = r.flags.contains(.global) && r.maxValue == 1
            let bits: UInt32 = isPlainGlobal ? 0 : min(8, UInt32(32 &- r.maxValue.leadingZeroBitCount))
            if r.maxValue == 0 || nextBit &+ bits > 31 { continue }
            var i = sub.find(b, r.tag), j = pos.find(b, r.tag)
            if i < 0, j < 0, r.flags.contains(.anywhere) { i = sub.findAnywhere(b, r.tag); j = pos.findAnywhere(b, r.tag) }
            if i < 0, j < 0, !r.flags.contains(.hasFallback) { continue }
            var f = PlanFeature(
                tag: r.tag, index: (Int32(i), Int32(j)), stage: (r.stage, 0), shift: 31, mask: globalMaskBit, oneMask: globalMaskBit,
                isGlobal: r.flags.contains(.global), autoZWNJ: !r.flags.contains(.manualZWNJ), autoZWJ: !r.flags.contains(.manualZWJ),
                random: r.flags.contains(.random), perSyllable: r.flags.contains(.perSyllable))
            if !isPlainGlobal {
                f.shift = nextBit
                f.mask = (1 &<< (nextBit &+ bits)) &- (1 &<< nextBit)
                f.oneMask = 1 &<< nextBit
                featureStarts |= 1 &<< nextBit
                nextBit &+= bits
                globalMask |= r.defaultValue &<< f.shift & f.mask
            }
            features.list.append(f)
        }

        pause()
        func add(_ f: PlanFeature, _ list: inout [PlanLookup], _ lookup: Int, limit: Int) {
            guard lookup < limit else { return }
            list.append(PlanLookup(index: UInt16(lookup), autoZWNJ: f.autoZWNJ, autoZWJ: f.autoZWJ, perSyllable: f.perSyllable,
                                   randomShift: f.random ? UInt8(f.mask.trailingZeroBitCount) : 0xFF, mask: f.mask))
        }
        let required = PlanFeature(tag: Tag(rawValue: 0), index: (-1, -1), stage: (0, 0), shift: 31, mask: globalMaskBit, oneMask: globalMaskBit,
                                   isGlobal: true, autoZWNJ: true, autoZWJ: true, random: false, perSyllable: false)
        for s in 0..<Int(stage) {
            let start = subLookups.count
            if requiredSub >= 0, requiredStage == Int32(s) {
                sub.forEachLookup(b, feature: requiredSub, store: store, regions: regions, at: coordinates) {
                    add(required, &subLookups, $0, limit: sub.lookupCount)
                }
            }
            for f in features.list where f.stage.sub == Int32(s) {
                sub.forEachLookup(b, feature: Int(f.index.sub), store: store, regions: regions, at: coordinates) {
                    add(f, &subLookups, $0, limit: sub.lookupCount)
                }
            }
            Self.combine(&subLookups, from: start)
            compiledStages.append(PlanStage(end: subLookups.count, pause: pauses[s]))
        }
        if requiredPos >= 0 {
            pos.forEachLookup(b, feature: requiredPos, store: store, regions: regions, at: coordinates) {
                add(required, &posLookups, $0, limit: pos.lookupCount)
            }
        }
        for f in features.list {
            pos.forEachLookup(b, feature: Int(f.index.pos), store: store, regions: regions, at: coordinates) {
                add(f, &posLookups, $0, limit: pos.lookupCount)
            }
        }
        Self.combine(&posLookups, from: 0)
    }

    /// Sorts the lookups of one stage into font order and joins those reached through several features.
    private static func combine(_ list: inout [PlanLookup], from start: Int) {
        guard list.count &- start > 1 else { return }
        var part = Array(list[start...])
        var order = Array(0..<part.count)
        order.sort { part[$0].index == part[$1].index ? $0 < $1 : part[$0].index < part[$1].index }
        part = order.map { part[$0] }
        list.removeLast(part.count)
        for l in part {
            if list.count > start, var m = list.last, m.index == l.index {
                m.mask |= l.mask
                m.randomShift = min(m.randomShift, l.randomShift)
                m.autoZWNJ = m.autoZWNJ && l.autoZWNJ
                m.autoZWJ = m.autoZWJ && l.autoZWJ
                list[list.count &- 1] = m
            } else { list.append(l) }
        }
    }
}
