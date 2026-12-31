// FontShaper/ShapeBuffer.swift
// Text goes in, positioned glyphs come out. One buffer can be reused for any number of runs without reallocating.

import FontCore
import FontParser
import FontUnicode

/// One character on the way in, one glyph on the way out.
@frozen
public struct GlyphInfo: BitwiseCopyable, Sendable {
    /// A Unicode scalar before shaping, a glyph index afterwards.
    public var codepoint: UInt32
    /// Index of the first source code unit this glyph came from. Glyphs sharing a cluster cannot be separated.
    public var cluster: UInt32
    /// Feature bits while shaping. The low three bits end up as `flags`.
    @usableFromInline var mask: UInt32 = 0
    // GDEF class and substitution history. Holds the nominal glyph while normalizing.
    var glyphProps: UInt16 = 0
    var ligProps: UInt8 = 0
    var syllable: UInt8 = 0
    var unicodeProps: UInt16 = 0
    // Scratch for the script shapers: grammar category, then position or joining action.
    var category: UInt8 = 0
    var auxiliary: UInt8 = 0

    @inlinable public init(codepoint: UInt32, cluster: UInt32) {
        self.codepoint = codepoint
        self.cluster = cluster
    }

    @inlinable public var glyphID: GlyphID { GlyphID(rawValue: codepoint) }
    @inlinable public var flags: GlyphFlags { GlyphFlags(rawValue: UInt8(truncatingIfNeeded: mask) & 7) }
}

/// What a line breaker or an incremental editor may do at the start of a glyph's cluster.
@frozen
public struct GlyphFlags: OptionSet, Hashable, BitwiseCopyable, Sendable {
    public let rawValue: UInt8
    @inlinable public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Breaking the text here changes the shaping of either side, so both must be shaped again.
    public static let unsafeToBreak = GlyphFlags(rawValue: 1)
    /// Text added on either side of this point may change its shaping. Needs `ShapeBuffer.Options.produceUnsafeToConcat`.
    public static let unsafeToConcat = GlyphFlags(rawValue: 2)
    /// A tatweel may be inserted here to stretch the word. Needs `ShapeBuffer.Options.produceSafeToInsertTatweel`.
    public static let safeToInsertTatweel = GlyphFlags(rawValue: 4)
}

/// Pen movement and offset of one glyph, in the font's scale. Y points up.
@frozen
public struct GlyphPosition: Equatable, BitwiseCopyable, Sendable {
    public var xAdvance: Int32 = 0
    public var yAdvance: Int32 = 0
    public var xOffset: Int32 = 0
    public var yOffset: Int32 = 0
    // Attachment to another glyph as a relative index, resolved after all positioning lookups ran.
    var attachChain: Int16 = 0
    var attachType: UInt8 = 0

    @inlinable public init() {}
}

/// How characters are grouped into clusters.
public enum ClusterLevel: UInt8, Sendable {
    /// Clusters follow graphemes and never decrease along the text.
    case monotoneGraphemes = 0
    /// Every character starts its own cluster; clusters still never decrease.
    case monotoneCharacters = 1
    /// Every character keeps its own cluster, even through reordering.
    case characters = 2
    /// Grapheme clusters, without the monotone guarantee.
    case graphemes = 3

    @inline(__always) var isMonotone: Bool { rawValue < 2 }
    @inline(__always) var isGraphemes: Bool { self == .monotoneGraphemes || self == .graphemes }
}

extension GlyphInfo {
    enum UProps {
        static let categoryMask: UInt16 = 0x1F
        static let ignorable: UInt16 = 0x20
        static let hidden: UInt16 = 0x40
        static let continuation: UInt16 = 0x80
        // Bits 8 and up depend on the category: a combining class for marks, a space type for spaces, these for Cf.
        static let zwj: UInt16 = 0x100
        static let zwnj: UInt16 = 0x200
        static let variationSelector: UInt16 = 0x400
        static let aatDeleted: UInt16 = 0x800
    }
    enum GProps {
        static let base: UInt16 = 0x02
        static let ligature: UInt16 = 0x04
        static let mark: UInt16 = 0x08
        static let substituted: UInt16 = 0x10
        static let ligated: UInt16 = 0x20
        static let multiplied: UInt16 = 0x40
        static let preserve: UInt16 = 0x70
    }

    static let empty = GlyphInfo(codepoint: 0, cluster: 0)

    /// The glyph chosen for the scalar while the text is still being normalized.
    @inline(__always) var nominalGlyph: UInt32 {
        get { UInt32(glyphProps) | UInt32(ligProps) &<< 16 | UInt32(syllable) &<< 24 }
        set {
            glyphProps = UInt16(truncatingIfNeeded: newValue)
            ligProps = UInt8(truncatingIfNeeded: newValue &>> 16)
            syllable = UInt8(truncatingIfNeeded: newValue &>> 24)
        }
    }

    @inline(__always) var rawCategory: UInt8 { UInt8(truncatingIfNeeded: unicodeProps & UProps.categoryMask) }
    @inline(__always) var generalCategory: GeneralCategory {
        get { GeneralCategory(rawValue: rawCategory) ?? .unassigned }
        set { unicodeProps = UInt16(newValue.rawValue) | unicodeProps & (0xFF & ~UProps.categoryMask) }
    }
    @inline(__always) var isUnicodeMark: Bool { rawCategory &- 10 < 3 }
    @inline(__always) var isUnicodeSpace: Bool { rawCategory == 29 }
    @inline(__always) var isUnicodeFormat: Bool { rawCategory == 1 }

    @inline(__always) var combiningClass: UInt8 {
        get { isUnicodeMark ? UInt8(truncatingIfNeeded: unicodeProps &>> 8) : 0 }
        set { if isUnicodeMark { unicodeProps = UInt16(newValue) &<< 8 | unicodeProps & 0xFF } }
    }
    @inline(__always) var spaceKind: SpaceKind {
        get { isUnicodeSpace ? SpaceKind(rawValue: UInt8(truncatingIfNeeded: unicodeProps &>> 8)) ?? .none : .none }
        set { if isUnicodeSpace { unicodeProps = UInt16(newValue.rawValue) &<< 8 | unicodeProps & 0xFF } }
    }
    @inline(__always) var isVariationSelector: Bool {
        get { isUnicodeFormat && unicodeProps & UProps.variationSelector != 0 }
        set {
            generalCategory = newValue ? .format : .nonSpacingMark
            if newValue { unicodeProps |= UProps.variationSelector }
        }
    }
    @inline(__always) var isZWNJ: Bool { isUnicodeFormat && unicodeProps & UProps.zwnj != 0 }
    @inline(__always) var isZWJ: Bool { isUnicodeFormat && unicodeProps & UProps.zwj != 0 }
    @inline(__always) var isHidden: Bool {
        get { unicodeProps & UProps.hidden != 0 }
        set { if newValue { unicodeProps |= UProps.hidden } else { unicodeProps &= ~UProps.hidden } }
    }
    @inline(__always) var isContinuation: Bool {
        get { unicodeProps & UProps.continuation != 0 }
        set { if newValue { unicodeProps |= UProps.continuation } else { unicodeProps &= ~UProps.continuation } }
    }
    /// Invisible unless the font substituted something for it.
    @inline(__always) var isDefaultIgnorable: Bool {
        unicodeProps & UProps.ignorable != 0 && glyphProps & GProps.substituted == 0
    }
    @inline(__always) var isAATDeleted: Bool { isUnicodeFormat && unicodeProps & UProps.aatDeleted != 0 }
    mutating func markAATDeleted() {
        generalCategory = .format
        unicodeProps |= UProps.aatDeleted | UProps.hidden
    }

    // MARK: Ligature bookkeeping: id in the top 3 bits, "is ligature" flag, component number or count below.

    @inline(__always) var ligID: UInt8 { ligProps &>> 5 }
    @inline(__always) var isLigatureBase: Bool { ligProps & 0x10 != 0 }
    @inline(__always) var ligComponent: Int { isLigatureBase ? 0 : Int(ligProps & 0x0F) }
    @inline(__always) var ligComponentCount: Int {
        glyphProps & GProps.ligature != 0 && isLigatureBase ? Int(ligProps & 0x0F) : 1
    }
    @inline(__always) var ligComponentCountInLigation: Int {
        isMultiplied && ligComponent != 0 ? 0 : ligComponentCount
    }
    @inline(__always) mutating func setLigature(id: UInt8, components: Int) {
        ligProps = id &<< 5 | 0x10 | UInt8(truncatingIfNeeded: components) & 0x0F
    }
    @inline(__always) mutating func setLigatureMark(id: UInt8, component: Int) {
        ligProps = id &<< 5 | UInt8(truncatingIfNeeded: component) & 0x0F
    }

    @inline(__always) var isBaseGlyph: Bool { glyphProps & GProps.base != 0 }
    @inline(__always) var isLigatureGlyph: Bool { glyphProps & GProps.ligature != 0 }
    @inline(__always) var isMarkGlyph: Bool { glyphProps & GProps.mark != 0 }
    @inline(__always) var isSubstituted: Bool { glyphProps & GProps.substituted != 0 }
    @inline(__always) var isLigated: Bool { glyphProps & GProps.ligated != 0 }
    @inline(__always) var isMultiplied: Bool { glyphProps & GProps.multiplied != 0 }
    @inline(__always) var isLigatedAndNotMultiplied: Bool { glyphProps & (GProps.ligated | GProps.multiplied) == GProps.ligated }
}

/// Unicode spaces a font may lack, and how wide to make them.
enum SpaceKind: UInt8 {
    case none = 0
    case em = 1, em2 = 2, em3 = 3, em4 = 4, em5 = 5, em6 = 6, em16 = 16
    case em4of18 = 17, space = 18, figure = 19, punctuation = 20, narrow = 21

    init(scalar: UInt32) {
        self = switch scalar {
        case 0x20, 0xA0: .space
        case 0x2000, 0x2002: .em2
        case 0x2001, 0x2003, 0x3000: .em
        case 0x2004: .em3
        case 0x2005: .em4
        case 0x2006: .em6
        case 0x2007: .figure
        case 0x2008: .punctuation
        case 0x2009: .em5
        case 0x200A: .em16
        case 0x202F: .narrow
        case 0x205F: .em4of18
        default: .none
        }
    }
}

/// Longer syllables are cut, so that hostile text can't make reordering quadratic.
let maxSyllable = 64
let globalMaskBit: UInt32 = 1 &<< 31
let glyphFlagsMask: UInt32 = 7
let unsafeToBreakBits: UInt32 = 3
let unsafeToConcatBit: UInt32 = 2
let tatweelBit: UInt32 = 4

public struct ShapeBuffer: ~Copyable, Sendable {
    /// Requests that change what shaping produces.
    @frozen
    public struct Options: OptionSet, Sendable {
        public let rawValue: UInt32
        @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
        /// The run starts a paragraph, so a leading combining mark gets a dotted circle.
        public static let beginningOfText = Options(rawValue: 1)
        public static let endOfText = Options(rawValue: 2)
        /// Show the font's own glyphs for characters that are normally invisible.
        public static let preserveDefaultIgnorables = Options(rawValue: 4)
        /// Drop invisible characters instead of replacing them with an empty space glyph.
        public static let removeDefaultIgnorables = Options(rawValue: 8)
        public static let doNotInsertDottedCircle = Options(rawValue: 0x10)
        public static let produceUnsafeToConcat = Options(rawValue: 0x40)
        public static let produceSafeToInsertTatweel = Options(rawValue: 0x80)
        /// Leave a letter and its marks apart, even where the font has one glyph for them together.
        public static let doNotCompose = Options(rawValue: 0x100)
    }

    struct Scratch: OptionSet {
        let rawValue: UInt32
        static let defaultIgnorables = Scratch(rawValue: 2)
        static let spaceFallback = Scratch(rawValue: 4)
        static let gposAttachment = Scratch(rawValue: 8)
        static let cgj = Scratch(rawValue: 0x10)
        static let brokenSyllable = Scratch(rawValue: 0x20)
        static let variationSelectorFallback = Scratch(rawValue: 0x40)
        static let continuations = Scratch(rawValue: 0x80)
        static let fractionSlash = Scratch(rawValue: 0x100)
        static let stretch = Scratch(rawValue: 0x1000)
        static let aatDeleted = Scratch(rawValue: 0x2000)
    }

    // MARK: Public settings

    public var direction: Direction = .invalid
    public var script: Script = .unknown
    /// BCP 47 language, e.g. `ur` or `zh-Hant`.
    public var language: LanguageTag = .none
    public var options: Options = []
    public var clusterLevel: ClusterLevel = .monotoneGraphemes
    /// Glyph shown in place of invisible characters. 0 means the font's space.
    public var invisibleGlyph: UInt32 = 0
    public var notFoundGlyph: UInt32 = 0
    /// Glyph shown for variation selectors the font doesn't support. `nil` hides them.
    public var notFoundVariationSelectorGlyph: UInt32? = nil

    // MARK: Storage

    // `info` holds the text before `idx` (consumed) and from `idx` on (pending). While a pass runs, its output goes to
    // the consumed part of `info`; only when a pass grows the text past `idx` does it move to `out`.
    var info: UniqueArray<GlyphInfo>
    var out: UniqueArray<GlyphInfo>
    var pos: UniqueArray<GlyphPosition>
    var len = 0
    var idx = 0
    var outLen = 0
    var haveOutput = false
    var separate = false
    var successful = true
    var isShaped = false

    var preContext = InlineArray<5, UInt32>(repeating: 0)
    var postContext = InlineArray<5, UInt32>(repeating: 0)
    var preCount = 0
    var postCount = 0

    /// Characters that came with a glyph, in the order they were added.
    var chosen: [(cluster: UInt32, scalar: UInt32, glyph: UInt32)] = []
    var scratch: Scratch = []
    var serial: UInt8 = 0
    var opsLeft = 0
    var maxLen = Int.max
    var randomState: UInt32 = 1
    /// Everything the lookups could do with the glyphs in the buffer.
    var digest = LookupBits()
    /// For fonts without an index: the glyphs that were in the buffer, and how much searching is left until there should be one.
    var seen = GlyphDigest()
    var patience = 0
    /// Whether a lookup was left at the current glyph, for `run` to go on with an index.
    var isMidway = false
    /// The lookups each glyph of `info` can start, side by side so that a lookup finds its glyphs quickly.
    var lane: UniqueArray<UInt64>
    /// Whether `lane` still matches the text at the end of the current pass.
    var laneIsCurrent = false
    /// Whether the glyphs that are yet to come changed during this pass.
    var laneIsBroken = false
    var aatChanged = false
    // Matched input positions of the contextual lookup being applied.
    var matches = InlineArray<64, Int32>(repeating: 0)
    var iter = MatchState()
    /// Plans used lately, the most useful ones first.
    var plans: [ShapePlan] = []

    public init(capacity: Int = 64) {
        info = UniqueArray(minimumCapacity: capacity)
        out = UniqueArray()
        pos = UniqueArray()
        lane = UniqueArray()
    }

    /// Number of characters before shaping, glyphs after.
    public var count: Int { len }
    public var isEmpty: Bool { len == 0 }

    /// Empties the buffer but keeps its settings and storage.
    public mutating func clear() {
        len = 0; idx = 0; outLen = 0
        haveOutput = false; separate = false; successful = true; isShaped = false
        preCount = 0; postCount = 0
        direction = .invalid; script = .unknown; language = .none
        scratch = []; serial = 0; randomState = 1
        if !chosen.isEmpty { chosen.removeAll(keepingCapacity: true) }
    }

    public var infos: Span<GlyphInfo> {
        @_lifetime(borrow self) get { info.span.extracting(0..<len) }
    }
    /// Empty until the buffer has been shaped.
    public var positions: Span<GlyphPosition> {
        @_lifetime(borrow self) get { pos.span.extracting(0..<(isShaped ? len : 0)) }
    }

    // MARK: Adding text

    public mutating func add(scalar: UInt32, cluster: UInt32) {
        ensure(len &+ 1)
        // Surrogates and out-of-range values are not text.
        let u = scalar &- 0xD800 < 0x800 || scalar > 0x10FFFF ? 0xFFFD : scalar
        info[len] = GlyphInfo(codepoint: u, cluster: cluster)
        len &+= 1
        postCount = 0
        isShaped = false
    }

    /// Adds a character that is to be shown with a certain glyph instead of the one the font lists for it, such as its vertical form. The font's rules see that glyph.
    /// Clusters have to go up, and the buffer needs a `clusterLevel` that keeps characters apart. A character that is put together with its marks gets the glyph
    /// for the whole.
    public mutating func add(scalar: UInt32, cluster: UInt32, glyph: GlyphID) {
        add(scalar: scalar, cluster: cluster)
        chosen.append((cluster, scalar, glyph.rawValue))
    }

    public mutating func addScalars(_ scalars: Span<UInt32>) {
        ensure(len &+ scalars.count)
        let base = UInt32(truncatingIfNeeded: len)
        for i in 0..<scalars.count { add(scalar: scalars[i], cluster: base &+ UInt32(truncatingIfNeeded: i)) }
    }
    public mutating func addScalars(_ scalars: [UInt32]) { addScalars(scalars.span) }

    /// Adds `range` of a UTF-8 paragraph. The text around the range is remembered as context, so Arabic letters join
    /// correctly across run boundaries. Clusters are byte offsets into `text`.
    public mutating func addUTF8(_ text: Span<UInt8>, range: Range<Int>) {
        precondition(range.lowerBound >= 0 && range.upperBound <= text.count)
        ensure(len &+ range.count)
        if len == 0 {
            var end = range.lowerBound
            preCount = 0
            while end > 0, preCount < 5 {
                var start = end &- 1
                while start > 0, end &- start < 4, text[start] & 0xC0 == 0x80 { start &-= 1 }
                var d = UTF8Decoder(at: start)
                preContext[preCount] = d.next(text) ?? 0xFFFD
                preCount &+= 1
                end = start
            }
        }
        var decoder = UTF8Decoder(at: range.lowerBound)
        while decoder.position < range.upperBound {
            let at = decoder.position
            guard let u = decoder.next(text) else { break }
            add(scalar: u, cluster: UInt32(truncatingIfNeeded: at))
        }
        postCount = 0
        while postCount < 5, let u = decoder.next(text) {
            postContext[postCount] = u
            postCount &+= 1
        }
    }
    public mutating func addUTF8(_ text: Span<UInt8>) { addUTF8(text, range: 0..<text.count) }

    /// Text just before the run, nearest character first. Only the first five matter.
    public mutating func setContext(before: Span<UInt32>, after: Span<UInt32>) {
        preCount = min(5, before.count)
        for i in 0..<preCount { preContext[i] = before[i] }
        postCount = min(5, after.count)
        for i in 0..<postCount { postContext[i] = after[i] }
    }

    /// Fills in script and direction from the text wherever they were left unset.
    public mutating func guessSegmentProperties() {
        if script == .unknown {
            for i in 0..<len {
                let s = ShapingProperties(info[i].codepoint).script
                if s.isReal { script = s; break }
            }
        }
        if direction == .invalid {
            direction = script.horizontalDirection
            if direction == .invalid { direction = .leftToRight }
        }
    }

    // MARK: - Storage management

    @inline(__always) mutating func ensure(_ n: Int) { if n > info.count { grow(n) } }

    @inline(never) mutating func grow(_ n: Int) {
        let size = max(n, info.count &* 2, 32)
        info.reserveCapacity(size)
        while info.count < size { info.append(.empty) }
    }
    @inline(__always) mutating func ensureOut(_ n: Int) {
        if n > out.count {
            let size = max(n, out.count &* 2, 32)
            out.reserveCapacity(size)
            while out.count < size { out.append(.empty) }
        }
    }

    @inline(__always) mutating func ensureLane() {
        if lane.count < len {
            lane.reserveCapacity(info.count)
            while lane.count < info.count { lane.append(0) }
        }
    }

    mutating func enter() {
        serial = 0
        scratch = []
        successful = true
        isMidway = false
        opsLeft = min(max(len &* 65536, 524_288), 0x3FFF_FFFF)
        maxLen = max(len &* 512, 65536)
    }

    mutating func clearPositions() {
        haveOutput = false; separate = false
        outLen = 0; idx = 0
        if pos.count < len { pos.reserveCapacity(max(len, info.count)); while pos.count < info.count { pos.append(.init()) } }
        var p = pos.mutableSpan
        for i in 0..<len { p[i] = .init() }
    }

    @inline(__always) mutating func charge(_ n: Int) {
        opsLeft &-= n
        if opsLeft < 0 { successful = false }
    }

    // MARK: - Passes

    mutating func clearOutput() {
        haveOutput = true; separate = false
        idx = 0; outLen = 0
    }

    /// Copies whatever is left and makes the output the new text.
    mutating func sync() {
        if successful {
            nextGlyphs(len &- idx)
            if separate { swap(&info, &out) }
            len = outLen
        }
        haveOutput = false; separate = false
        outLen = 0; idx = 0
    }

    @inline(__always) mutating func makeRoom(in numIn: Int, out numOut: Int) -> Bool {
        if !separate, outLen &+ numOut <= idx &+ numIn { return true }
        return makeRoomSlow(numOut)
    }
    @inline(never) mutating func makeRoomSlow(_ numOut: Int) -> Bool {
        laneIsCurrent = false
        if outLen &+ numOut > maxLen { successful = false; return false }
        ensureOut(max(outLen &+ numOut, separate ? 0 : info.count))
        if !separate {
            for i in 0..<outLen { out[i] = info[i] }
            separate = true
        }
        return true
    }

    @inline(__always) func outInfo(_ i: Int) -> GlyphInfo { separate ? out[i] : info[i] }
    @inline(__always) mutating func setOut(_ i: Int, _ v: GlyphInfo) { if separate { out[i] = v } else { info[i] = v } }
    @inline(__always) var cur: GlyphInfo { info[idx] }
    @inline(__always) var prev: GlyphInfo { outInfo(outLen > 0 ? outLen &- 1 : 0) }
    @inline(__always) var backtrackLen: Int { haveOutput ? outLen : idx }
    @inline(__always) var lookaheadLen: Int { len &- idx }

    @inline(__always) mutating func nextGlyph() {
        if haveOutput {
            if separate || outLen != idx {
                guard makeRoom(in: 1, out: 1) else { return }
                setOut(outLen, info[idx])
            }
            outLen &+= 1
        }
        idx &+= 1
    }

    @inline(__always) mutating func nextGlyphs(_ n: Int) {
        if haveOutput {
            if separate || outLen != idx {
                guard makeRoom(in: n, out: n) else { return }
                if separate {
                    for i in 0..<n { out[outLen &+ i] = info[idx &+ i] }
                } else {
                    for i in 0..<n { info[outLen &+ i] = info[idx &+ i] }
                }
            }
            outLen &+= n
        }
        idx &+= n
    }

    /// Drops the current glyph.
    @inline(__always) mutating func skipGlyph() { idx &+= 1; laneIsCurrent = false }

    /// Emits a copy of the current glyph with another codepoint, without consuming anything.
    mutating func outputGlyph(_ g: UInt32) {
        laneIsCurrent = false
        guard makeRoom(in: 0, out: 1) else { return }
        var i = idx < len ? info[idx] : prev
        i.codepoint = g
        setOut(outLen, i)
        outLen &+= 1
    }
    mutating func outputInfo(_ i: GlyphInfo) {
        laneIsCurrent = false
        guard makeRoom(in: 0, out: 1) else { return }
        setOut(outLen, i)
        outLen &+= 1
    }
    @inline(__always) mutating func replaceGlyph(_ g: UInt32) {
        guard makeRoom(in: 1, out: 1) else { return }
        var i = info[idx]
        i.codepoint = g
        setOut(outLen, i)
        idx &+= 1
        outLen &+= 1
    }
    mutating func replaceGlyphs(_ numIn: Int, with glyphs: InlineArray<3, UInt32>, count: Int) {
        laneIsCurrent = false
        guard makeRoom(in: numIn, out: count) else { return }
        mergeClusters(idx, idx &+ numIn)
        let orig = idx < len ? info[idx] : prev
        for i in 0..<count {
            var g = orig
            g.codepoint = glyphs[i]
            setOut(outLen &+ i, g)
        }
        idx &+= numIn
        outLen &+= count
    }

    mutating func deleteGlyph() {
        defer { skipGlyph() }
        let cluster = info[idx].cluster
        if idx &+ 1 < len, cluster == info[idx &+ 1].cluster { return }
        if outLen > 0 {
            let old = outInfo(outLen &- 1).cluster
            if cluster == old { return }
            if cluster < old, successful {
                let mask = info[idx].mask
                var i = outLen
                while i > 0, outInfo(i &- 1).cluster == old {
                    setOutCluster(i &- 1, cluster, mask: mask)
                    i &-= 1
                }
                charge(outLen &- i)
            }
            return
        }
        if idx &+ 1 < len { mergeClusters(idx, idx &+ 2) }
    }

    /// Moves the pass so that `i` glyphs of output are done, pulling glyphs back out of the output if needed.
    mutating func move(to i: Int) -> Bool {
        if !haveOutput { idx = i; return true }
        guard successful else { return false }
        if outLen < i {
            let n = i &- outLen
            guard makeRoom(in: n, out: n) else { return false }
            charge(n)
            guard successful else { return false }
            if separate {
                for k in 0..<n { out[outLen &+ k] = info[idx &+ k] }
            } else if outLen != idx {
                for k in 0..<n { info[outLen &+ k] = info[idx &+ k] }
            }
            idx &+= n; outLen &+= n
        } else if outLen > i {
            let n = outLen &- i
            laneIsCurrent = false; laneIsBroken = true
            if idx < n {
                // Not enough consumed room in front of the pending text; shift it up.
                let shift = n &- idx
                ensure(len &+ shift)
                charge(len &- idx)
                guard successful else { return false }
                var k = len
                while k > idx { k &-= 1; info[k &+ shift] = info[k] }
                len &+= shift; idx &+= shift
            }
            charge(n)
            guard successful else { return false }
            idx &-= n; outLen &-= n
            if separate {
                for k in 0..<n { info[idx &+ k] = out[outLen &+ k] }
            } else if idx != outLen {
                var k = n
                while k > 0 { k &-= 1; info[idx &+ k] = info[outLen &+ k] }
            }
        }
        return true
    }

    /// Removes glyphs after positioning, handing their clusters to a neighbour.
    mutating func deleteGlyphsInPlace(_ shouldDelete: (GlyphInfo) -> Bool) {
        var j = 0
        let n = len
        for i in 0..<n {
            let g = info[i]
            if shouldDelete(g) {
                if i &+ 1 < n, g.cluster == info[i &+ 1].cluster { continue }
                if j > 0 {
                    let old = info[j &- 1].cluster
                    if g.cluster < old, successful {
                        var k = j
                        while k > 0, info[k &- 1].cluster == old {
                            setCluster(k &- 1, g.cluster, mask: g.mask)
                            k &-= 1
                        }
                        charge(j &- k)
                    }
                    continue
                }
                if i &+ 1 < n { mergeClusters(i, i &+ 2) }
                continue
            }
            if j != i { info[j] = info[i]; if pos.count > i { pos[j] = pos[i] } }
            j &+= 1
        }
        len = j
    }

    mutating func reverseRange(_ start: Int, _ end: Int, positions: Bool = false) {
        var i = start, j = end &- 1
        while i < j {
            info.swapAt(i, j)
            if positions { pos.swapAt(i, j) }
            i &+= 1; j &-= 1
        }
    }

    /// Moves the element at `from` to `to`, shifting those in between.
    @inline(__always) mutating func rotateInfo(from: Int, to: Int) {
        let t = info[from]
        var i = from
        while i < to { info[i] = info[i &+ 1]; i &+= 1 }
        while i > to { info[i] = info[i &- 1]; i &-= 1 }
        info[to] = t
    }

    // MARK: - Clusters

    @inline(__always) mutating func setCluster(_ i: Int, _ cluster: UInt32, mask: UInt32 = 0) {
        if info[i].cluster != cluster {
            info[i].mask = info[i].mask & ~glyphFlagsMask | mask & glyphFlagsMask
            info[i].cluster = cluster
        }
    }
    @inline(__always) mutating func setOutCluster(_ i: Int, _ cluster: UInt32, mask: UInt32 = 0) {
        if !separate { setCluster(i, cluster, mask: mask); return }
        if out[i].cluster != cluster {
            out[i].mask = out[i].mask & ~glyphFlagsMask | mask & glyphFlagsMask
            out[i].cluster = cluster
        }
    }

    @inline(__always) mutating func mergeClusters(_ start: Int, _ end: Int) {
        if end &- start < 2 { return }
        if clusterLevel.isMonotone { mergeClustersSlow(start, end) } else { unsafeToBreak(start, end) }
    }
    mutating func mergeGraphemeClusters(_ start: Int, _ end: Int) {
        if end &- start < 2 { return }
        if clusterLevel.isGraphemes { mergeClustersSlow(start, end) } else { unsafeToBreak(start, end) }
    }
    mutating func mergeClustersSlow(_ s: Int, _ e: Int) {
        guard successful else { return }
        var start = s, end = e
        var cluster = info[start].cluster
        for i in start &+ 1..<end { cluster = min(cluster, info[i].cluster) }
        if cluster != info[end &- 1].cluster {
            while end < len, info[end &- 1].cluster == info[end].cluster { end &+= 1 }
        }
        if cluster != info[start].cluster {
            while idx < start, info[start &- 1].cluster == info[start].cluster { start &-= 1 }
        }
        var j = outLen
        if idx == start, info[start].cluster != cluster {
            let old = info[start].cluster
            while j > 0, outInfo(j &- 1).cluster == old { setOutCluster(j &- 1, cluster); j &-= 1 }
        }
        charge(end &- start &+ outLen &- j)
        for i in start..<end { setCluster(i, cluster) }
    }

    mutating func mergeOutClusters(_ start: Int, _ end: Int) {
        if end &- start < 2 || !clusterLevel.isMonotone { return }
        mergeOutClustersSlow(start, end)
    }
    mutating func mergeOutGraphemeClusters(_ start: Int, _ end: Int) {
        if end &- start < 2 { return }
        if clusterLevel.isGraphemes { mergeOutClustersSlow(start, end); return }
        charge(end &- start)
        guard successful else { return }
        let c = minCluster(out: true, start, end)
        setFlags(out: true, start, end, c, unsafeToBreakBits)
    }
    mutating func mergeOutClustersSlow(_ s: Int, _ e: Int) {
        guard successful else { return }
        var start = s, end = e
        var cluster = outInfo(start).cluster
        for i in start &+ 1..<end { cluster = min(cluster, outInfo(i).cluster) }
        if cluster != outInfo(start).cluster {
            while start > 0, outInfo(start &- 1).cluster == outInfo(start).cluster { start &-= 1 }
        }
        if cluster != outInfo(end &- 1).cluster {
            while end < outLen, outInfo(end &- 1).cluster == outInfo(end).cluster { end &+= 1 }
        }
        var j = idx
        if end == outLen {
            let old = outInfo(end &- 1).cluster
            while j < len, info[j].cluster == old { setCluster(j, cluster); j &+= 1 }
        }
        charge(end &- start &+ j &- idx)
        for i in start..<end { setOutCluster(i, cluster) }
    }

    // MARK: - Glyph flags

    func minCluster(out fromOut: Bool, _ start: Int, _ end: Int, _ seed: UInt32 = .max) -> UInt32 {
        if start >= end { return seed }
        if clusterLevel.isMonotone {
            return fromOut ? min(seed, outInfo(start).cluster, outInfo(end &- 1).cluster)
                           : min(seed, info[start].cluster, info[end &- 1].cluster)
        }
        var c = seed
        for i in start..<end { c = min(c, fromOut ? outInfo(i).cluster : info[i].cluster) }
        return c
    }

    @inline(__always) mutating func orMask(out toOut: Bool, _ i: Int, _ mask: UInt32) {
        if toOut && separate { out[i].mask |= mask } else { info[i].mask |= mask }
    }

    /// Flags every glyph whose cluster isn't `cluster`: breaking before the first cluster of a range is always fine.
    mutating func setFlags(out o: Bool, _ start: Int, _ end: Int, _ cluster: UInt32, _ mask: UInt32) {
        if start >= end { return }
        let first = o ? outInfo(start).cluster : info[start].cluster
        let last = o ? outInfo(end &- 1).cluster : info[end &- 1].cluster
        if !clusterLevel.isMonotone || (cluster != first && cluster != last) {
            for i in start..<end where (o ? outInfo(i).cluster : info[i].cluster) != cluster { orMask(out: o, i, mask) }
        } else if cluster == first {
            var i = end
            while start < i, (o ? outInfo(i &- 1).cluster : info[i &- 1].cluster) != first { i &-= 1; orMask(out: o, i, mask) }
        } else {
            var i = start
            while i < end, (o ? outInfo(i).cluster : info[i].cluster) != last { orMask(out: o, i, mask); i &+= 1 }
        }
    }

    mutating func unsafeToBreak(_ start: Int, _ end: Int) { flagInterior(unsafeToBreakBits, start, end) }

    mutating func flagInterior(_ mask: UInt32, _ start: Int, _ e: Int) {
        let end = min(e, len)
        if end &- start < 2 { return }
        charge(end &- start)
        guard successful else { return }
        setFlags(out: false, start, end, minCluster(out: false, start, end), mask)
    }

    mutating func safeToInsertTatweel(_ start: Int, _ end: Int) {
        flagInterior(options.contains(.produceSafeToInsertTatweel) ? tatweelBit : unsafeToBreakBits, start, end)
    }

    @inline(__always) mutating func unsafeToConcat(_ start: Int, _ end: Int) {
        if options.contains(.produceUnsafeToConcat) { unsafeToConcatSlow(start, end) }
    }
    @inline(never) mutating func unsafeToConcatSlow(_ start: Int, _ e: Int) {
        let end = min(e, len)
        if end <= start { return }
        // One bit per glyph is little work. Charging it in full would leave too little for fonts with thousands of rules.
        charge(1 &+ (end &- start) / 16)
        guard successful else { return }
        for i in start..<end { info[i].mask |= unsafeToConcatBit }
    }

    /// `start` counts in the output, `end` in the input.
    mutating func unsafeToBreakFromOut(_ start: Int, _ e: Int) {
        guard haveOutput else { unsafeToBreak(start, e); return }
        let end = min(e, len)
        let n = outLen &- start &+ end &- idx
        if n < 2 { return }
        charge(n)
        guard successful else { return }
        let c = minCluster(out: true, start, outLen, minCluster(out: false, idx, end))
        setFlags(out: true, start, outLen, c, unsafeToBreakBits)
        setFlags(out: false, idx, end, c, unsafeToBreakBits)
    }
    @inline(__always) mutating func unsafeToConcatFromOut(_ start: Int, _ end: Int) {
        if options.contains(.produceUnsafeToConcat) { unsafeToConcatFromOutSlow(start, end) }
    }
    @inline(never) mutating func unsafeToConcatFromOutSlow(_ start: Int, _ e: Int) {
        guard haveOutput else { unsafeToConcatSlow(start, e); return }
        let end = min(e, len)
        charge(1 &+ (outLen &- start &+ end &- idx) / 16)
        guard successful else { return }
        for i in start..<max(start, outLen) { orMask(out: true, i, unsafeToConcatBit) }
        for i in idx..<max(idx, end) { info[i].mask |= unsafeToConcatBit }
    }

    // MARK: - Groups

    @inline(__always) func graphemeEnd(_ start: Int) -> Int {
        var e = start &+ 1
        while e < len, info[e].isContinuation { e &+= 1 }
        return e
    }
    @inline(__always) func clusterEnd(_ start: Int) -> Int {
        var e = start &+ 1
        while e < len, info[e].cluster == info[e &- 1].cluster { e &+= 1 }
        return e
    }
    @inline(__always) func syllableEnd(_ start: Int) -> Int {
        let limit = min(len, start &+ maxSyllable)
        var e = start &+ 1
        while e < limit, info[e].syllable == info[start].syllable { e &+= 1 }
        return e
    }

    mutating func reverseGraphemes() {
        let merge = clusterLevel == .monotoneCharacters
        var start = 0
        while start < len {
            let end = graphemeEnd(start)
            if merge { mergeClusters(start, end) }
            reverseRange(start, end)
            start = end
        }
        reverseRange(0, len)
    }

    mutating func swapContext() {
        swap(&preContext, &postContext)
        swap(&preCount, &postCount)
    }

    /// Stable insertion sort that merges the clusters of everything it moves past.
    @inline(__always) mutating func sort(_ start: Int, _ end: Int, by key: (GlyphInfo) -> UInt8) {
        var i = start &+ 1
        while i < end {
            var j = i
            let k = key(info[i])
            while j > start, key(info[j &- 1]) > k { j &-= 1 }
            if j != i {
                mergeClusters(j, i &+ 1)
                rotateInfo(from: i, to: j)
            }
            i &+= 1
        }
    }

    /// Replaces the masked bits of every glyph whose cluster lies in the range.
    mutating func setMasks(_ value: UInt32, _ mask: UInt32, from start: Int, to end: Int) {
        guard mask != 0, successful else { return }
        charge(len)
        let v = value & mask
        for i in 0..<len {
            let c = Int(info[i].cluster)
            if c >= start, c < end { info[i].mask = info[i].mask & ~mask | v }
        }
    }

    mutating func allocateLigID() -> UInt8 {
        repeat { serial = serial &+ 1 == 0 ? 1 : serial &+ 1 } while serial & 7 == 0
        return serial & 7
    }
}

/// A BCP 47 language tag, lowercased, stored inline.
public struct LanguageTag: Equatable, Hashable, BitwiseCopyable, Sendable {
    // Up to 47 bytes; longer tags are cut at a subtag boundary.
    var words = InlineArray<6, UInt64>(repeating: 0)
    public static let none = LanguageTag()

    init() {}

    public init(_ text: Span<UInt8>) {
        var n = 0
        for i in 0..<min(text.count, 47) {
            var c = text[i]
            if c == 0x5F { c = 0x2D }
            if c &- 0x41 < 26 { c |= 0x20 }
            guard c == 0x2D || c &- 0x61 < 26 || c &- 0x30 < 10 else { break }
            words[n &>> 3] |= UInt64(c) &<< UInt64((n & 7) &* 8)
            n &+= 1
        }
        if n == 47, text.count > 47, self[46] != 0x2D {
            while n > 0, self[n &- 1] != 0x2D { n &-= 1; words[n &>> 3] &= ~(0xFF &<< UInt64((n & 7) &* 8)) }
        }
    }
    public init(_ text: String) {
        let utf8 = Array(text.utf8)
        self.init(utf8.span)
    }

    /// Byte `i`, 0 past the end.
    @inline(__always) subscript(i: Int) -> UInt8 {
        i < 48 ? UInt8(truncatingIfNeeded: words[i &>> 3] &>> UInt64((i & 7) &* 8)) : 0
    }
    public var isEmpty: Bool { words[0] == 0 }
    /// As it is usually written, such as `zh-Hant-TW`.
    public var string: String {
        var out: [UInt8] = [], start = 0, i = 0
        while i < 48, self[i] != 0 {
            out.append(self[i]); i &+= 1
            guard self[i] == 0 || self[i] == 0x2D else { continue }
            // Scripts have four letters, regions two.
            let n = i &- start
            if start > 0, n == 4 || n == 2 { for k in n == 4 ? start..<start &+ 1 : start..<i where out[k] &- 0x61 < 26 { out[k] &-= 32 } }
            start = i &+ 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Whether this tag is `other`, or `other` with more subtags: `zh-Hant-HK` refines `zh-Hant` but not `zh-HK`.
    public func isOrRefines(_ other: LanguageTag) -> Bool {
        var i = 0
        while other[i] != 0 { if self[i] != other[i] { return false }; i &+= 1 }
        return self[i] == 0 || self[i] == 0x2D
    }

    public static func == (a: LanguageTag, b: LanguageTag) -> Bool {
        for i in 0..<6 where a.words[i] != b.words[i] { return false }
        return true
    }
    public func hash(into h: inout Hasher) { for i in 0..<6 { h.combine(words[i]) } }
}
