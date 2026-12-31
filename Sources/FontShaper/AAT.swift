// FontShaper/AAT.swift
// Apple Advanced Typography: morx and mort substitution, kerx and kern kerning, ankr anchors, trak tracking.

import FontCore
import FontParser
import FontUnicode

/// One state machine or kerning table, with its glyph classes and starting conditions indexed.
struct AATSubtable: BitwiseCopyable, Sendable {
    enum Kind: UInt8 {
        case unknown
        case rearrangement, contextual, ligature, noncontextual, insertion
        case pairs, kernMachine, classMatrix, compactMatrix, attachment, indexMatrix
    }
    var kind = Kind.unknown
    /// 32-bit offsets and state indices (morx, kerx) rather than 16-bit ones (mort, kern).
    var isExtended = true
    var isVertical = false
    var isBackwards = false
    var isCrossStream = false
    var isVariation = false
    var appliesToAllDirections = false
    var isLogical = false
    /// Whether the machine can only act at glyphs marked as second in the lookup bits.
    var hasSeconds = false
    var chain: UInt16 = 0
    /// Feature flags that turn the subtable on.
    var features: UInt32 = 0
    var tuples = 0
    /// Start and end of the subtable, and start of what follows its header.
    var start = 0, end = 0, body = 0

    var classes = GlyphMap()
    var classCount = 0
    var states = 0
    var entries = 0
    /// In `AATProgram.classBits`: classes that do something at the start of text, then those that can be skipped quickly.
    var classBits = 0

    @inline(__always) var word: Int { isExtended ? 4 : 2 }
    @inline(__always) func offset(_ b: borrowing FontBytes, _ i: Int) -> Int {
        isExtended ? b.u32(body &+ i &* 4) : b.u16(body &+ i &* 2)
    }
}

struct AATProgram: Sendable {
    struct Chain: BitwiseCopyable, Sendable { var flags: UInt32; var features: Int; var featureCount: Int }

    /// Substitution subtables first, then kerning.
    var subtables: [AATSubtable] = []
    var substitutionCount = 0
    var chains: [Chain] = []
    /// Per glyph, the subtables (modulo 64) that can start at it, for substitution and for kerning.
    var bits: [LookupBits] = []
    var kernBits: [LookupBits] = []
    /// Per glyph, the subtables that can act at it.
    var classBits: [UInt64] = []
    var ankr = 0
    var feat = 0
    var ltag = 0
}

/// Feature flags of every chain, for each stretch of text with its own settings.
struct AATMap: Sendable {
    /// Last cluster of each stretch.
    var ends: [UInt32] = []
    /// `ends.count` flags for each chain.
    var flags: [UInt32] = []
}

struct AATEntry: BitwiseCopyable {
    var state: Int
    var flags: Int
    var a: Int
    var b: Int
    @inline(__always) var advances: Bool { flags & 0x4000 == 0 }
}

/// The glyph index that stands for a removed glyph.
let aatDeletedGlyph: UInt32 = 0xFFFF

extension AATSubtable {
    @inline(__always) static func entrySize(_ kind: Kind, _ extended: Bool) -> Int {
        switch kind {
        case .contextual, .insertion: 8
        case .ligature, .kernMachine: extended ? 6 : 4
        case .attachment: 6
        default: 4
        }
    }
    @inline(__always) static func isActionable(_ kind: Kind, _ extended: Bool, _ e: AATEntry) -> Bool {
        switch kind {
        case .rearrangement: e.flags & 0xF != 0
        case .contextual: extended ? e.a != 0xFFFF || e.b != 0xFFFF : e.a | e.b != 0
        case .ligature: e.flags & (extended ? 0x2000 : 0x3FFF) != 0
        case .insertion: e.flags & 0x3FF != 0 && (e.a != 0xFFFF || e.b != 0xFFFF)
        case .kernMachine: extended ? e.a != 0xFFFF : e.flags & 0x3FFF != 0
        case .attachment: e.a != 0xFFFF
        default: false
        }
    }
    @inline(__always) func entry(_ b: borrowing FontBytes, _ state: Int, _ cls: Int, _ kind: Kind) -> AATEntry {
        let i = state &* classCount &+ (cls < classCount ? cls : 1)
        let size = Self.entrySize(kind, isExtended)
        let at = entries &+ (isExtended ? b.u16(states &+ i &* 2) : b.u8(states &+ i)) &* size
        var e = AATEntry(state: b.u16(at), flags: b.u16(at &+ 2), a: 0, b: 0)
        if !isExtended { e.state = (e.state &- (states &- body)) / classCount }
        if size > 4 { e.a = b.u16(at &+ 4) }
        if size > 6 { e.b = b.u16(at &+ 6) }
        return e
    }
}

// MARK: - Lookup tables

enum AATLookup {
    /// Position of the value for a glyph, or 0.
    @inline(never)
    static func find(_ b: borrowing FontBytes, _ at: Int, _ glyph: Int, size: Int, glyphCount: Int) -> Int {
        switch b.u16(at) {
        case 0: return glyph < glyphCount ? at &+ 2 &+ glyph &* size : 0
        case 2, 4, 6:
            let format = b.u16(at), unit = b.u16(at &+ 2), base = at &+ 12
            var lo = 0, hi = b.u16(at &+ 4)
            if unit < (format == 6 ? 2 &+ size : format == 4 ? 6 : 4 &+ size) { return 0 }
            if hi > 0, b.u16(base &+ (hi &- 1) &* unit) == 0xFFFF { hi &-= 1 }
            while lo < hi {
                let mid = (lo &+ hi) &>> 1, u = base &+ mid &* unit
                let last = b.u16(u), first = format == 6 ? last : b.u16(u &+ 2)
                if glyph < first { hi = mid } else if glyph > last { lo = mid &+ 1 }
                else {
                    if format == 6 { return u &+ 2 }
                    return format == 2 ? u &+ 4 : at &+ b.u16(u &+ 4) &+ (glyph &- first) &* size
                }
            }
            return 0
        case 8:
            let i = glyph &- b.u16(at &+ 2)
            return i >= 0 && i < b.u16(at &+ 4) ? at &+ 6 &+ i &* size : 0
        default: return 0
        }
    }

    /// The value for a glyph, 0 if it isn't listed.
    static func value(_ b: borrowing FontBytes, _ at: Int, _ glyph: Int, size: Int, glyphCount: Int) -> Int {
        if b.u16(at) == 10 {
            let width = b.u16(at &+ 2), i = glyph &- b.u16(at &+ 4)
            guard i >= 0, i < b.u16(at &+ 6), width >= 1, width <= 4 else { return 0 }
            var v = 0
            for k in 0..<width { v = v &<< 8 | b.u8(at &+ 8 &+ i &* width &+ k) }
            return v
        }
        let p = find(b, at, glyph, size: size, glyphCount: glyphCount)
        return p == 0 ? 0 : size == 4 ? b.u32(p) : b.u16(p)
    }

    /// Calls `body(glyph, value)` for every glyph listed. Values are 16 bits.
    static func forEach(_ b: borrowing FontBytes, _ at: Int, size: Int, glyphCount: Int, _ body: (Int, Int) -> Void) {
        func read(_ p: Int) -> Int { size == 4 ? b.u32(p) : b.u16(p) }
        let format = b.u16(at)
        switch format {
        case 0: for g in 0..<glyphCount { body(g, read(at &+ 2 &+ g &* size)) }
        case 2, 4, 6:
            let unit = b.u16(at &+ 2), base = at &+ 12
            if unit < (format == 6 ? 2 &+ size : format == 4 ? 6 : 4 &+ size) { return }
            // Segments may be out of order, and in broken fonts all cover the same glyphs.
            var budget = 1 << 18
            for i in 0..<b.u16(at &+ 4) {
                let u = base &+ i &* unit
                guard u &+ unit <= b.count else { return }
                let last = b.u16(u)
                if format == 6 { if last != 0xFFFF { body(last, read(u &+ 2)) }; continue }
                let first = b.u16(u &+ 2)
                if first > last || first == 0xFFFF { continue }
                budget &-= last &- first &+ 1
                guard budget > 0 else { return }
                for g in first...last {
                    body(g, format == 2 ? read(u &+ 4) : read(at &+ b.u16(u &+ 4) &+ (g &- first) &* size))
                }
            }
        case 8:
            let first = b.u16(at &+ 2)
            for i in 0..<b.u16(at &+ 4) where first &+ i < 0xFFFF { body(first &+ i, read(at &+ 6 &+ i &* size)) }
        case 10:
            let first = b.u16(at &+ 4)
            for i in 0..<b.u16(at &+ 6) where first &+ i < 0xFFFF {
                body(first &+ i, value(b, at, first &+ i, size: size, glyphCount: glyphCount))
            }
        default: break
        }
    }

    /// Same for the class tables of mort and kern: a glyph range and one class each.
    static func forEachOld(_ b: borrowing FontBytes, _ at: Int, wide: Bool, _ body: (Int, Int) -> Void) {
        let first = b.u16(at), n = b.u16(at &+ 2)
        for i in 0..<n where first &+ i < 0xFFFF { body(first &+ i, wide ? b.u16(at &+ 4 &+ i &* 2) : b.u8(at &+ 4 &+ i)) }
    }
}

enum KernTable {
    static func traits(_ b: borrowing FontBytes, _ at: Int) -> (hasStateMachine: Bool, hasCrossStream: Bool) {
        var machine = false, cross = false
        forEach(b, at) { s in
            if s.kind == .kernMachine { machine = true }
            if s.isCrossStream { cross = true }
        }
        return (machine, cross)
    }

    static func forEach(_ b: borrowing FontBytes, _ at: Int, _ body: (AATSubtable) -> Void) {
        guard at != 0 else { return }
        let apple = b.u16(at) == 1
        guard apple || b.u16(at) == 0 else { return }
        let n = apple ? b.u32(at &+ 4) : b.u16(at &+ 2)
        var p = at &+ (apple ? 8 : 4)
        for _ in 0..<min(n, 1024) {
            var s = AATSubtable()
            s.isExtended = false
            s.start = p
            let format: Int, length: Int
            if apple {
                length = b.u32(p)
                let c = b.u8(p &+ 4)
                format = b.u8(p &+ 5)
                s.isVertical = c & 0x80 != 0; s.isCrossStream = c & 0x40 != 0; s.isVariation = c & 0x20 != 0
                s.body = p &+ 8
            } else {
                length = b.u16(p &+ 2)
                format = b.u8(p &+ 4)
                let c = b.u8(p &+ 5)
                s.isVertical = c & 1 == 0; s.isCrossStream = c & 4 != 0
                s.body = p &+ 6
            }
            guard length >= s.body &- p, p < b.count else { return }
            s.kind = switch format {
            case 0: .pairs
            case 1: .kernMachine
            case 2: .classMatrix
            case 3: .compactMatrix
            default: .unknown
            }
            s.end = min(p &+ length, b.count)
            body(s)
            p &+= length
        }
    }
}

// MARK: - Preparation

extension LayoutCompiler {
    mutating func compileAAT(_ b: borrowing FontBytes, morx: Int, isExtended: Bool, kerx: Int, kern: Int, glyphCount: Int) -> AATProgram {
        var p = AATProgram()
        if morx != 0 {
            p.bits = Array(repeating: LookupBits(), count: glyphCount)
            var at = morx &+ 8
            for c in 0..<min(b.u32(morx &+ 4), 1024) where at &+ 12 <= b.count {
                let length = b.u32(at &+ 4)
                let features = isExtended ? b.u32(at &+ 8) : b.u16(at &+ 8), n = isExtended ? b.u32(at &+ 12) : b.u16(at &+ 10)
                let first = at &+ (isExtended ? 16 : 12)
                if length < 12 || features > (b.count &- first) / 12 { break }
                p.chains.append(.init(flags: UInt32(truncatingIfNeeded: b.u32(at)), features: first, featureCount: features))
                var s = first &+ features &* 12
                for _ in 0..<min(n, 4096) where p.subtables.count < 4096 && s &+ 12 <= b.count {
                    var t = AATSubtable()
                    t.isExtended = isExtended
                    t.chain = UInt16(c)
                    let size = isExtended ? b.u32(s) : b.u16(s), coverage = isExtended ? b.u32(s &+ 4) : b.u16(s &+ 2)
                    let flags = coverage &>> (isExtended ? 24 : 8)
                    t.isVertical = flags & 0x80 != 0; t.isBackwards = flags & 0x40 != 0
                    t.appliesToAllDirections = flags & 0x20 != 0; t.isLogical = flags & 0x10 != 0
                    t.kind = switch coverage & 0xFF {
                    case 0: .rearrangement
                    case 1: .contextual
                    case 2: .ligature
                    case 4: .noncontextual
                    case 5: .insertion
                    default: .unknown
                    }
                    t.features = UInt32(truncatingIfNeeded: b.u32(s &+ (isExtended ? 8 : 4)))
                    t.start = s; t.body = s &+ (isExtended ? 12 : 8); t.end = min(s &+ size, b.count)
                    if size < t.body &- s || !spend(glyphCount) { break }
                    prepare(b, &t, &p, index: p.subtables.count, glyphCount, kerning: false)
                    p.subtables.append(t)
                    s &+= size
                }
                at &+= length
            }
        }
        p.substitutionCount = p.subtables.count
        guard kerx != 0 || kern != 0 else { return p }
        p.kernBits = Array(repeating: LookupBits(), count: glyphCount)
        func add(_ s: AATSubtable) {
            guard spend(glyphCount) else { return }
            var t = s
            prepare(b, &t, &p, index: p.subtables.count &- p.substitutionCount, glyphCount, kerning: true)
            p.subtables.append(t)
        }
        if kerx != 0 {
            var s = kerx &+ 8
            for _ in 0..<min(b.u32(kerx &+ 4), 1024) where s &+ 12 <= b.count {
                var t = AATSubtable()
                let size = b.u32(s), coverage = b.u32(s &+ 4)
                t.tuples = b.u32(s &+ 8)
                t.isVertical = coverage &>> 31 & 1 != 0; t.isCrossStream = coverage &>> 30 & 1 != 0
                t.isVariation = coverage &>> 29 & 1 != 0; t.isBackwards = coverage &>> 28 & 1 != 0
                t.kind = switch coverage & 0xFF {
                case 0: .pairs
                case 1: .kernMachine
                case 2: .classMatrix
                case 4: .attachment
                case 6: .indexMatrix
                default: .unknown
                }
                t.start = s; t.body = s &+ 12; t.end = min(s &+ size, b.count)
                if size < 12 { break }
                add(t)
                s &+= size
            }
        } else { KernTable.forEach(b, kern) { add($0) } }
        return p
    }

    private mutating func prepare(
        _ b: borrowing FontBytes, _ t: inout AATSubtable, _ p: inout AATProgram, index: Int, _ glyphCount: Int, kerning: Bool
    ) {
        let bit: UInt64 = 1 &<< UInt64(index & 63)
        func start(_ g: Int) {
            let bits = LookupBits(first: bit)
            if kerning { Self.mark(&p.kernBits, g, bits) } else { Self.mark(&p.bits, g, bits) }
        }
        func second(_ g: Int) {
            let bits = LookupBits(second: bit)
            if kerning { Self.mark(&p.kernBits, g, bits) } else { Self.mark(&p.bits, g, bits) }
        }
        let size = t.isExtended ? 4 : 2
        switch t.kind {
        case .unknown: return
        case .noncontextual:
            AATLookup.forEach(b, t.body, size: 2, glyphCount: glyphCount) { g, _ in start(g) }
            return
        case .pairs:
            let n = t.offset(b, 0), first = t.body &+ 4 &* size
            for i in 0..<min(n, max(0, b.count &- first) / 6) { start(b.u16(first &+ i &* 6)); second(b.u16(first &+ i &* 6 &+ 2)) }
            return
        case .classMatrix:
            let l = t.start &+ t.offset(b, 1), r = t.start &+ t.offset(b, 2)
            if t.isExtended {
                AATLookup.forEach(b, l, size: 2, glyphCount: glyphCount) { g, _ in start(g) }
                AATLookup.forEach(b, r, size: 2, glyphCount: glyphCount) { g, _ in second(g) }
            } else {
                AATLookup.forEachOld(b, l, wide: true) { g, _ in start(g) }
                AATLookup.forEachOld(b, r, wide: true) { g, _ in second(g) }
            }
            return
        case .compactMatrix:
            for g in 0..<glyphCount { start(g); second(g) }
            return
        case .indexMatrix:
            let size = b.u32(t.body) & 1 != 0 ? 4 : 2
            AATLookup.forEach(b, t.start &+ b.u32(t.body &+ 8), size: size, glyphCount: glyphCount) { g, _ in start(g) }
            AATLookup.forEach(b, t.start &+ b.u32(t.body &+ 12), size: size, glyphCount: glyphCount) { g, _ in second(g) }
            return
        default: break
        }

        // A state machine.
        t.classCount = t.offset(b, 0)
        t.states = t.body &+ t.offset(b, 2)
        t.entries = t.body &+ t.offset(b, 3)
        guard t.classCount >= 4, t.classCount <= 0xFFFF, t.states < b.count, t.entries < b.count else { t.kind = .unknown; return }
        let words = (t.classCount &+ 63) &>> 6
        t.classBits = p.classBits.count
        p.classBits.append(contentsOf: repeatElement(0, count: words &* 2))
        for c in 0..<t.classCount {
            let e = t.entry(b, 0, c, t.kind)
            let bit: UInt64 = 1 &<< UInt64(c & 63)
            let idle = e.state == 0 && e.flags & 0x8000 == 0 && !AATSubtable.isActionable(t.kind, t.isExtended, e)
            if !idle { p.classBits[t.classBits &+ c &>> 6] |= bit }
            if idle, e.flags & 0xE000 == 0 { p.classBits[t.classBits &+ words &+ c &>> 6] |= bit }
        }
        // Classes at which a reachable state acts.
        var acting: [UInt64]? = nil
        if t.isExtended, t.classCount <= 512 {
            var set = [UInt64](repeating: 0, count: words)
            var visited: [Bool] = [true], queue = [0]
            var gates = true
            search: while let s = queue.popLast() {
                for c in 0..<t.classCount {
                    let e = t.entry(b, s, c, t.kind)
                    if AATSubtable.isActionable(t.kind, true, e) {
                        if c < 2 { gates = false; break search }
                        set[c &>> 6] |= 1 &<< UInt64(c & 63)
                    }
                    if e.state >= visited.count { visited.append(contentsOf: repeatElement(false, count: e.state &+ 1 &- visited.count)) }
                    if !visited[e.state], t.states &+ e.state &* t.classCount &* 2 < b.count {
                        visited[e.state] = true
                        queue.append(e.state)
                    }
                }
            }
            if gates { acting = set; t.hasSeconds = true }
        }
        // Glyphs that the table doesn't list are of class 1. Machines may start with them, as in Core Text.
        let startsAnywhere = p.classBits[t.classBits] & 2 != 0
        if startsAnywhere { for g in 0..<glyphCount { start(g) } }
        func classify(_ g: Int, _ c: Int) {
            if c != 1 { setClass(g, c ^ 1) }
            let k = c < t.classCount ? c : 1
            if t.classCount > 512 || p.classBits[t.classBits &+ k &>> 6] &>> UInt64(k & 63) & 1 != 0 { start(g) }
            if let acting, acting[k &>> 6] &>> UInt64(k & 63) & 1 != 0 { second(g) }
        }
        let classes = t.body &+ t.offset(b, 1)
        if t.isExtended { AATLookup.forEach(b, classes, size: 2, glyphCount: glyphCount, classify) }
        else { AATLookup.forEachOld(b, classes, wide: false, classify) }
        t.classes = finishMap()
    }
}

// MARK: - Features

/// OpenType features and the AAT settings (type, selector for on, selector for off) that mean the same.
private let featureMappings: [(tag: UInt32, type: UInt16, on: UInt16, off: UInt16)] = [
        (0x61667263, 11, 1, 0), (0x63327063, 38, 2, 0), (0x63327363, 38, 1, 0), (0x63616C74, 36, 0, 1),
        (0x63617365, 33, 0, 1), (0x636C6967, 1, 18, 19), (0x63707370, 33, 2, 3), (0x63737768, 36, 4, 5),
        (0x646C6967, 1, 4, 5), (0x65787074, 20, 10, 16), (0x66726163, 11, 2, 0), (0x66776964, 22, 1, 7),
        (0x68616C74, 22, 6, 7), (0x68697374, 40, 0, 1), (0x686B6E61, 34, 0, 1), (0x686C6967, 1, 20, 21),
        (0x686E676C, 23, 1, 0), (0x686F6A6F, 20, 12, 16), (0x68776964, 22, 2, 7), (0x6974616C, 32, 2, 3),
        (0x6A703034, 20, 11, 16), (0x6A703738, 20, 2, 16), (0x6A703833, 20, 3, 16), (0x6A703930, 20, 4, 16),
        (0x6C696761, 1, 2, 3), (0x6C6E756D, 21, 1, 2), (0x6D67726B, 15, 10, 11), (0x6E6C636B, 20, 13, 16),
        (0x6F6E756D, 21, 0, 2), (0x6F72646E, 10, 3, 0), (0x70616C74, 22, 5, 7), (0x70636170, 37, 2, 0),
        (0x706B6E61, 22, 0, 7), (0x706E756D, 6, 1, 4), (0x70776964, 22, 0, 7), (0x71776964, 22, 4, 7),
        (0x726C6967, 1, 0, 1), (0x72756279, 28, 2, 3), (0x73696E66, 10, 4, 0), (0x736D6370, 37, 1, 0),
        (0x736D706C, 20, 1, 16), (0x73733031, 35, 2, 3), (0x73733032, 35, 4, 5), (0x73733033, 35, 6, 7),
        (0x73733034, 35, 8, 9), (0x73733035, 35, 10, 11), (0x73733036, 35, 12, 13), (0x73733037, 35, 14, 15),
        (0x73733038, 35, 16, 17), (0x73733039, 35, 18, 19), (0x73733130, 35, 20, 21), (0x73733131, 35, 22, 23),
        (0x73733132, 35, 24, 25), (0x73733133, 35, 26, 27), (0x73733134, 35, 28, 29), (0x73733135, 35, 30, 31),
        (0x73733136, 35, 32, 33), (0x73733137, 35, 34, 35), (0x73733138, 35, 36, 37), (0x73733139, 35, 38, 39),
        (0x73733230, 35, 40, 41), (0x73756273, 10, 2, 0), (0x73757073, 10, 1, 0), (0x73777368, 36, 2, 3),
        (0x7469746C, 19, 4, 0), (0x746E616D, 20, 14, 16), (0x746E756D, 6, 0, 4), (0x74726164, 20, 0, 16),
        (0x74776964, 22, 3, 7), (0x756E6963, 3, 14, 15), (0x76616C74, 22, 5, 7), (0x76657274, 4, 0, 1),
        (0x7668616C, 22, 6, 7), (0x766B6E61, 34, 2, 3), (0x7670616C, 22, 5, 7), (0x76727432, 4, 0, 1),
        (0x76727472, 4, 2, 3), (0x7A65726F, 14, 4, 5),]

extension AATProgram {
    /// Settings of a feature type as listed in `feat`; `nil` if the font doesn't have it.
    private func isExclusive(_ b: borrowing FontBytes, _ type: Int) -> Bool? {
        guard feat != 0, b.u16(feat) == 1 else { return nil }
        let n = b.u16(feat &+ 4), i = partitionPoint(n) { b.u16(feat &+ 12 &+ $0 &* 12) < type }, r = feat &+ 12 &+ i &* 12
        return i < n && b.u16(r) == type && b.u16(r &+ 2) != 0 ? b.u16(r &+ 8) & 0x8000 != 0 : nil
    }

    private func matchesLanguage(_ b: borrowing FontBytes, _ index: Int, _ language: LanguageTag) -> Bool {
        guard ltag != 0, b.u32(ltag) >= 1, index < b.u32(ltag &+ 8) else { return language.isEmpty }
        let r = ltag &+ 12 &+ index &* 4
        let at = ltag &+ b.u16(r), n = min(b.u16(r &+ 2), 47)
        if n == 0 || b.u8(at) == 0 { return language.isEmpty }
        if language.isEmpty { return false }
        var i = 0
        while i < n {
            var c = UInt8(truncatingIfNeeded: b.u8(at &+ i))
            if c == 0x5F { c = 0x2D }
            if c &- 0x41 < 26 { c |= 0x20 }
            guard c == 0x2D || c &- 0x61 < 26 || c &- 0x30 < 10 else { break }
            if c != language[i] { return false }
            i &+= 1
        }
        return language[i] == 0 || language[i] == 0x2D
    }

    /// The setting of the font's own that means the same as `f`. `nil` if the font has none.
    private func appleSetting(_ b: borrowing FontBytes, _ f: FontFeature) -> (type: Int, selector: Int, isExclusive: Bool)? {
        if f.tag == .aalt { return isExclusive(b, 17) == nil ? nil : (17, Int(f.value), true) }
        // Already one of Apple's settings.
        if f.tag.rawValue <= 0xFFFF { return isExclusive(b, Int(f.tag.rawValue)).map { (Int(f.tag.rawValue), Int(f.value), $0) } }
        let i = partitionPoint(featureMappings.count) { featureMappings[$0].tag < f.tag.rawValue }
        guard i < featureMappings.count, featureMappings[i].tag == f.tag.rawValue else { return nil }
        let m = featureMappings[i]
        // Small capitals used to be a letter case (type 3) before they got a type of their own.
        guard let exclusive = isExclusive(b, Int(m.type)) ?? (m.type == 37 && m.on == 1 ? isExclusive(b, 3) : nil) else { return nil }
        return (Int(m.type), Int(f.value != 0 ? m.on : m.off), exclusive)
    }
    /// Whether an entry in a chain's list of features is about a setting.
    private static func isFor(_ type: Int, _ selector: Int, _ s: (type: Int, selector: Int)) -> Bool {
        s.type == type && s.selector == selector || type == 3 && selector == 3 && s.type == 37 && s.selector == 1
    }

    /// The substitutions that a setting switches on.
    func subtables(turnedOnBy feature: FontFeature, _ b: borrowing FontBytes) -> [AATSubtable] {
        guard let s = appleSetting(b, feature) else { return [] }
        var flags = [UInt32](repeating: 0, count: chains.count)
        for c in chains.indices {
            for i in 0..<chains[c].featureCount {
                let r = chains[c].features &+ i &* 12
                if Self.isFor(b.u16(r), b.u16(r &+ 2), (s.type, s.selector)) { flags[c] |= UInt32(truncatingIfNeeded: b.u32(r &+ 4)) }
            }
        }
        return subtables[..<substitutionCount].filter { $0.features & flags[Int($0.chain)] != 0 }
    }
    /// Whether a substitution can begin at a glyph.
    func starts(_ t: AATSubtable, _ b: borrowing FontBytes, _ glyph: Int, glyphCount: Int) -> Bool {
        if t.kind == .noncontextual {
            // Tables that are complete lists have the glyph itself where nothing changes.
            let new = AATLookup.value(b, t.body, glyph, size: 2, glyphCount: glyphCount)
            return new != 0 && new != glyph
        }
        if t.kind == .unknown { return false }
        let table = t.body &+ t.offset(b, 1)
        // Rules for any glyph, or for the start of a line, aren't about this one.
        let c: Int
        if t.isExtended {
            let p = AATLookup.find(b, table, glyph, size: 2, glyphCount: glyphCount)
            if p == 0 { return false }
            c = b.u16(p)
        } else {
            let first = b.u16(table)
            guard glyph >= first, glyph < first &+ b.u16(table &+ 2) else { return false }
            c = b.u8(table &+ 4 &+ glyph &- first)
        }
        guard c >= 4, c < t.classCount else { return false }
        return classBits[t.classBits &+ c &>> 6] &>> UInt64(c & 63) & 1 != 0
    }

    private struct Setting { var type: Int; var selector: Int; var exclusive: Bool; var start: UInt32; var end: UInt32 }

    func map(_ b: borrowing FontBytes, features user: [FontFeature], language: LanguageTag) -> AATMap {
        var settings: [Setting] = []
        for f in user {
            guard let s = appleSetting(b, f) else { continue }
            settings.append(Setting(type: s.type, selector: s.selector, exclusive: s.isExclusive, start: f.start, end: f.end))
        }
        // Stretches of text between the points where settings change.
        var cuts: [UInt32] = [0]
        for s in settings where s.start < s.end { cuts.append(s.start); if s.end != .max { cuts.append(s.end) } }
        cuts.sort()
        var starts: [UInt32] = []
        for c in cuts where starts.last != c { starts.append(c) }

        var result = AATMap()
        for i in 0..<starts.count { result.ends.append(i &+ 1 < starts.count ? starts[i &+ 1] &- 1 : .max) }
        var active: [[(type: Int, selector: Int)]] = []
        for c in starts {
            // The last setting wins. Selectors of non-exclusive types come in on/off pairs.
            var list: [(type: Int, selector: Int)] = [], groups: [(Int, Int)] = []
            for s in settings.reversed() where s.start <= c && c < s.end || s.start < s.end && s.end == .max && c >= s.start {
                let group = (s.type, s.exclusive ? -1 : s.selector & ~1)
                var seen = false
                for g in groups where g == group { seen = true; break }
                if !seen { groups.append(group); list.append((s.type, s.selector)) }
            }
            active.append(list)
        }
        for chain in chains {
            for list in active {
                var flags = chain.flags
                for i in 0..<chain.featureCount {
                    let r = chain.features &+ i &* 12
                    let type = b.u16(r), selector = b.u16(r &+ 2)
                    var on = false
                    for s in list where Self.isFor(type, selector, s) { on = true; break }
                    if !on, type == 39, selector != 0 { on = matchesLanguage(b, selector &- 1, language) }
                    if on {
                        flags &= UInt32(truncatingIfNeeded: b.u32(r &+ 8))
                        flags |= UInt32(truncatingIfNeeded: b.u32(r &+ 4))
                    }
                }
                result.flags.append(flags)
            }
        }
        return result
    }
}

// MARK: - State machines

private protocol AATAction {
    static var kind: AATSubtable.Kind { get }
    static var inPlace: Bool { get }
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>)
}

/// Which stretches of text a subtable is on for.
private struct AATRanges {
    let map: AATMap
    let first: Int
    let features: UInt32
    var current = 0

    mutating func isOn(_ cluster: UInt32?) -> Bool {
        if let cluster {
            while current > 0, cluster <= map.ends[current &- 1] { current &-= 1 }
            while current &+ 1 < map.ends.count, cluster > map.ends[current] { current &+= 1 }
        }
        return map.flags[first &+ current] & features != 0
    }
}

extension ShapeBuffer {
    @inline(__always)
    private mutating func drive<A: AATAction>(
        _ t: AATSubtable, _ action: inout A, _ p: borrowing AATProgram, _ v: borrowing LayoutView<Indexed>, ranges: inout AATRanges?
    ) {
        @inline(__always) func classOf(_ b: borrowing ShapeBuffer) -> Int {
            if b.idx >= b.len { return 0 }
            let g = b.info[b.idx].codepoint
            return g == aatDeletedGlyph ? 2 : v.value(t.classes, g) ^ 1
        }
        @inline(__always) func acts(_ e: AATEntry) -> Bool { AATSubtable.isActionable(A.kind, t.isExtended, e) }

        if !A.inPlace { clearOutput() }
        let safeAtEnd = !acts(t.entry(v.all, 0, 0, A.kind))
        let idle = t.classBits &+ (t.classCount &+ 63) &>> 6
        let canSkip = safeAtEnd && ranges == nil
        var state = 0
        idx = 0
        while successful {
            var cls = classOf(self)
            if canSkip, state == 0 {
                // Run over glyphs that leave the machine at rest.
                let from = idx
                var k = idx
                while k < len {
                    let g = info[k].codepoint
                    let c = g == aatDeletedGlyph ? 2 : v.value(t.classes, g) ^ 1
                    cls = c < t.classCount ? c : 1
                    if p.classBits[idle &+ cls &>> 6] &>> UInt64(cls & 63) & 1 == 0 { break }
                    k &+= 1
                }
                if k > from { nextGlyphs(k &- from) }
                if !successful { break }
                if idx >= len { cls = 0 }
            }
            let e = t.entry(v.all, state, cls, A.kind)
            if ranges != nil, !ranges!.isOn(idx < len ? info[idx].cluster : nil) {
                if idx == len { break }
                state = 0
                nextGlyph()
                continue
            }
            // Breaking before this glyph is safe if the machine would have done the same from a fresh start.
            var safe = !acts(e)
            if safe {
                safe = state == 0 || (!e.advances && e.state == 0)
                if !safe {
                    let fresh = t.entry(v.all, 0, cls, A.kind)
                    safe = !acts(fresh) && e.state == fresh.state && e.advances == fresh.advances
                }
                if safe { safe = !acts(t.entry(v.all, state, 0, A.kind)) }
            }
            if !safe, idx < len {
                let back = A.inPlace ? idx : outLen
                if back > 0 { unsafeToBreakFromOut(back &- 1, idx &+ 1) }
            }
            action.transition(&self, e, t, v)
            state = e.state
            if idx >= len { break }
            if e.advances { nextGlyph() } else { charge(1) }
        }
        if !A.inPlace { sync() }
    }

    // MARK: Glyph changes

    /// Gives a glyph record the properties of its new glyph.
    @inline(__always)
    private mutating func restyle(_ g: inout GlyphInfo, _ glyph: UInt32, _ v: borrowing LayoutView<Indexed>) {
        if glyph == aatDeletedGlyph {
            scratch.insert(.aatDeleted)
            g.markAATDeleted()
        }
        if v.hasGlyphClasses { g.glyphProps = v.props(glyph); g.ligProps = 0 }
    }

    fileprivate mutating func replaceInPlace(_ i: Int, _ glyph: UInt32, _ v: borrowing LayoutView<Indexed>) {
        var g = info[i]
        g.codepoint = glyph
        restyle(&g, glyph, v)
        info[i] = g
        aatChanged = true
    }

    fileprivate mutating func insertGlyphs(_ at: Int, _ count: Int, _ v: borrowing LayoutView<Indexed>) {
        for i in 0..<count {
            let glyph = UInt32(v.all.u16(at &+ i &* 2))
            if idx == len {
                outputGlyph(glyph)
                guard successful else { return }
                var g = prev
                if glyph == aatDeletedGlyph { restyle(&g, glyph, v) } else if v.hasGlyphClasses { g.glyphProps = v.props(glyph) }
                setOut(outLen &- 1, g)
            } else {
                var g = info[idx]
                if glyph == aatDeletedGlyph { scratch.insert(.aatDeleted); g.markAATDeleted() }
                else if v.hasGlyphClasses { g.glyphProps = v.props(glyph) }
                info[idx] = g
                outputGlyph(glyph)
                guard successful else { return }
            }
        }
        aatChanged = true
    }
}

// MARK: - Substitution

private struct Rearrangement: AATAction {
    static var kind: AATSubtable.Kind { .rearrangement }
    static var inPlace: Bool { true }
    var start = 0, end = 0

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if e.flags & 0x8000 != 0 { start = b.idx }
        if e.flags & 0x2000 != 0 { end = min(b.idx &+ 1, b.len) }
        if e.flags & 0xF != 0, start < end { act(&b, e.flags & 0xF) }
    }
    private func act(_ b: inout ShapeBuffer, _ verb: Int) {
        // How many glyphs move from the left (high digit) and from the right; 3 means two that also trade places.
        let moves: InlineArray<16, UInt8> = [0, 0x10, 0x01, 0x11, 0x20, 0x30, 0x02, 0x03, 0x12, 0x13, 0x21, 0x31, 0x22, 0x32, 0x23, 0x33]
        let m = Int(moves[verb]), l = min(2, m &>> 4), r = min(2, m & 15), n = end &- start
        guard n >= l &+ r, n <= 64 else { return }
        b.mergeClusters(start, min(b.idx &+ 1, b.len))
        b.mergeClusters(start, end)
        let left: InlineArray<2, GlyphInfo> = [b.info[start], b.info[min(start &+ 1, b.len &- 1)]]
        let right: InlineArray<2, GlyphInfo> = [b.info[end &- r], b.info[r == 2 ? end &- 1 : end &- r]]
        if r < l { for i in start &+ l..<end &- r { b.info[i &- l &+ r] = b.info[i] } }
        else if r > l { var i = end &- r; while i > start &+ l { i &-= 1; b.info[i &- l &+ r] = b.info[i] } }
        for i in 0..<r { b.info[start &+ i] = right[i] }
        for i in 0..<l { b.info[end &- l &+ i] = left[i] }
        if m &>> 4 == 3 { b.info.swapAt(end &- 1, end &- 2) }
        if m & 15 == 3 { b.info.swapAt(start, start &+ 1) }
    }
}

private struct Contextual: AATAction {
    static var kind: AATSubtable.Kind { .contextual }
    static var inPlace: Bool { true }
    let tables: Int
    let glyphCount: Int
    var mark = -1

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if b.idx == b.len, mark < 0 { return }
        if AATSubtable.isActionable(.contextual, t.isExtended, e) { act(&b, e, t, v) }
        if e.flags & 0x8000 != 0 { mark = b.idx }
    }
    private func act(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if !e.advances { b.charge(64); if !b.successful { return } }
        func replacement(_ i: Int, _ glyph: UInt32) -> UInt32? {
            if t.isExtended {
                if i == 0xFFFF { return nil }
                let p = AATLookup.find(v.all, tables &+ v.all.u32(tables &+ i &* 4), Int(glyph), size: 2, glyphCount: glyphCount)
                return p == 0 ? nil : UInt32(v.all.u16(p))
            }
            if i == 0 { return nil }
            let at = t.body &+ 2 &* (Int(Int16(truncatingIfNeeded: i)) &+ Int(glyph))
            let g = at < tables ? 0 : v.all.u16(at)
            return g == 0 ? nil : UInt32(g)
        }
        let m = max(0, mark)
        if m < b.len, let g = replacement(e.a, b.info[m].codepoint) {
            b.unsafeToBreak(m, min(b.idx &+ 1, b.len))
            b.replaceInPlace(m, g, v)
        }
        let i = min(b.idx, b.len &- 1)
        if let g = replacement(e.b, b.info[i].codepoint) { b.replaceInPlace(i, g, v) }
    }
}

private struct Ligature: AATAction {
    static var kind: AATSubtable.Kind { .ligature }
    static var inPlace: Bool { false }
    let actions: Int, components: Int, ligatures: Int
    var count = 0
    var stack = InlineArray<64, Int32>(repeating: 0)

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if e.flags & 0x8000 != 0 {
            // The same position is never marked twice in a row.
            if count > 0, Int(stack[(count &- 1) & 63]) == b.outLen { count &-= 1 }
            stack[count & 63] = Int32(truncatingIfNeeded: b.outLen)
            count &+= 1
        }
        if AATSubtable.isActionable(.ligature, t.isExtended, e) { act(&b, e, t, v) }
    }

    private mutating func act(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        let end = b.outLen
        if count == 0 || b.idx >= b.len { return }
        if !e.advances { b.charge(16); if !b.successful { return } }
        // Offsets in the old tables count from the start of the subtable.
        func locate(_ array: Int, _ offset: Int, _ size: Int) -> Int {
            if t.isExtended { return offset < 0 ? -1 : array &+ offset &* size }
            let d = t.body &+ offset &- array
            return d < 0 ? -1 : array &+ d / size &* size
        }
        var cursor = count
        var at = locate(actions, t.isExtended ? e.a : e.flags & 0x3FFF, 4)
        var ligature = 0
        while true {
            if cursor == 0 { count = 0; break }
            cursor &-= 1
            guard b.move(to: Int(stack[cursor & 63])), b.idx < b.len else { return }
            guard at >= 0, at &+ 4 <= t.end else { break }
            let action = v.all.u32(at)
            var offset = action & 0x3FFF_FFFF
            if offset & 0x2000_0000 != 0 { offset &-= 0x4000_0000 }
            let i = Int(b.info[b.idx].codepoint) &+ offset
            let c = locate(components, t.isExtended ? i : 2 &* i, 2)
            guard c >= 0, c &+ 2 <= t.end else { break }
            ligature &+= v.all.u16(c)
            if action & 0xC000_0000 != 0 {
                let l = locate(ligatures, ligature, 2)
                guard l >= 0, l &+ 2 <= t.end else { break }
                if !t.isExtended { ligature = (l &- ligatures) / 2 }
                b.replaceForAAT(UInt32(v.all.u16(l)), v)
                guard b.successful else { return }
                let after = Int(stack[(count &- 1) & 63]) &+ 1
                while count &- 1 > cursor {
                    count &-= 1
                    guard b.move(to: Int(stack[count & 63])), b.idx < b.len else { return }
                    b.replaceForAAT(aatDeletedGlyph, v)
                    guard b.successful else { return }
                }
                guard b.move(to: after) else { return }
                b.mergeOutClusters(Int(stack[cursor & 63]), b.outLen)
            }
            at &+= 4
            if action & 0x8000_0000 != 0 { break }
        }
        _ = b.move(to: end)
    }
}

extension ShapeBuffer {
    fileprivate mutating func replaceForAAT(_ glyph: UInt32, _ v: borrowing LayoutView<Indexed>) {
        var g = info[idx]
        if glyph == aatDeletedGlyph { scratch.insert(.aatDeleted); g.markAATDeleted() }
        else if v.hasGlyphClasses { g.glyphProps = v.props(glyph); g.ligProps = 0 }
        info[idx] = g
        aatChanged = true
        replaceGlyph(glyph)
    }
}

private struct Insertion: AATAction {
    static var kind: AATSubtable.Kind { .insertion }
    static var inPlace: Bool { false }
    let glyphs: Int
    var mark = 0

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if e.a != 0xFFFF || e.b != 0xFFFF { act(&b, e, t, v) } else if e.flags & 0x8000 != 0 { mark = b.outLen }
    }

    private mutating func act(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        let here = b.outLen, limit = t.end
        func insert(_ index: Int, _ requested: Int, before: Bool, _ b: inout ShapeBuffer) {
            let at = glyphs &+ index &* 2
            let count = at &+ requested &* 2 <= limit ? requested : 0
            let after = !before && b.idx < b.len
            if after {
                // Leave the glyph's place in the input so that the copies can take after it.
                b.outputInfo(b.info[b.idx])
                guard b.successful else { return }
            }
            b.insertGlyphs(at, count, v)
            if b.successful, after { b.skipGlyph() }
        }
        if e.b != 0xFFFF {
            let n = e.flags & 0x1F, end = b.outLen
            b.charge(n)
            guard b.successful, b.move(to: mark) else { return }
            insert(e.b, n, before: e.flags & 0x400 != 0, &b)
            guard b.successful, b.move(to: end &+ n) else { return }
            b.unsafeToBreakFromOut(mark, min(b.idx &+ 1, b.len))
        }
        if e.flags & 0x8000 != 0 { mark = here }
        if e.a != 0xFFFF {
            let n = e.flags &>> 5 & 0x1F, end = b.outLen
            b.charge(n)
            guard b.successful else { return }
            insert(e.a, n, before: e.flags & 0x800 != 0, &b)
            guard b.successful else { return }
            // Without an advance, the machine goes over the new glyphs too.
            _ = b.move(to: e.advances ? end &+ n : end)
        }
    }
}

extension ShapeBuffer {
    /// Collects the subtables that could do something to the text.
    private mutating func updateAATDigest(_ bits: borrowing [LookupBits]) {
        var all = LookupBits()
        for i in 0..<len {
            let g = Int(info[i].codepoint)
            all |= g < bits.count ? bits[g] : LookupBits(first: ~0, second: ~0)
        }
        digest = all
        aatChanged = false
    }

    mutating func substituteAAT(_ map: AATMap, _ p: borrowing AATProgram, _ v: borrowing LayoutView<Indexed>, glyphCount: Int) {
        unsafeToConcat(0, len)
        updateAATDigest(p.bits)
        let stretches = map.ends.count
        var reversed = false
        var chain = 0
        for i in 0..<p.substitutionCount {
            let t = p.subtables[i]
            if Int(t.chain) != chain {
                // Chains start with the text the right way round.
                if reversed { reverseRange(0, len); reversed = false }
                chain = Int(t.chain)
            }
            var on = false
            for k in 0..<stretches where map.flags[chain &* stretches &+ k] & t.features != 0 { on = true; break }
            if !on || t.kind == .unknown { continue }
            if !t.appliesToAllDirections, direction.isVertical != t.isVertical { continue }
            if aatChanged { updateAATDigest(p.bits) }
            let bit: UInt64 = 1 &<< UInt64(i & 63)
            if digest.first & bit == 0 || (t.hasSeconds && digest.second & bit == 0) { continue }
            let wantsReverse = t.isLogical ? t.isBackwards : t.isBackwards != direction.isBackward
            if wantsReverse != reversed { reverseRange(0, len); reversed = wantsReverse }
            var ranges = stretches > 1 ? AATRanges(map: map, first: chain &* stretches, features: t.features) : nil
            switch t.kind {
            case .rearrangement:
                var a = Rearrangement()
                drive(t, &a, p, v, ranges: &ranges)
            case .contextual:
                var a = Contextual(tables: t.body &+ t.offset(v.all, 4), glyphCount: glyphCount)
                drive(t, &a, p, v, ranges: &ranges)
            case .ligature:
                var a = Ligature(actions: t.body &+ t.offset(v.all, 4), components: t.body &+ t.offset(v.all, 5),
                                 ligatures: t.body &+ t.offset(v.all, 6))
                drive(t, &a, p, v, ranges: &ranges)
            case .insertion:
                var a = Insertion(glyphs: t.body &+ t.offset(v.all, 4))
                drive(t, &a, p, v, ranges: &ranges)
            case .noncontextual:
                for k in 0..<len {
                    if ranges != nil, !ranges!.isOn(info[k].cluster) { continue }
                    let g = Int(info[k].codepoint)
                    if g < p.bits.count, p.bits[g].first & bit == 0 { continue }
                    let at = AATLookup.find(v.all, t.body, g, size: 2, glyphCount: glyphCount)
                    if at != 0 { replaceInPlace(k, UInt32(v.all.u16(at)), v) }
                }
            default: break
            }
            if !successful { break }
        }
        if reversed { reverseRange(0, len) }
    }
}

// MARK: - Kerning

private struct KernMachine: AATAction {
    static var kind: AATSubtable.Kind { .kernMachine }
    static var inPlace: Bool { true }
    let values: Int
    let mask: UInt32
    let font: ShapingFont
    var stack = InlineArray<8, Int32>(repeating: 0)
    var depth = 0
    var top = 0

    init(values: Int, mask: UInt32, font: borrowing ShapingFont) {
        self.values = values; self.mask = mask
        self.font = copy font
    }

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if e.flags & 0x8000 != 0 {
            let i = Int32(truncatingIfNeeded: b.idx)
            if t.isExtended { stack[top] = i; top = (top &+ 1) & 7; depth = min(depth &+ 1, 8) }
            else if depth < 8 { stack[depth] = i; depth &+= 1 }
            else { depth = 0 }
        }
        if depth > 0, AATSubtable.isActionable(.kernMachine, t.isExtended, e) { act(&b, e, t, v) }
    }

    private mutating func act(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        let stride = max(1, t.tuples) &* 2
        var at: Int
        if t.isExtended { at = values &+ e.a &* 2 } else {
            let d = t.body &+ (e.flags & 0x3FFF) &- values
            at = values &+ d / 2 &* 2
            if d < 0 || at &+ depth &* stride > t.end { depth = 0; return }
        }
        var cursor = top
        var last = false
        while !last, depth > 0 {
            var value: Int
            let i: Int
            if t.isExtended {
                b.charge(1)
                guard b.successful else { return }
                guard at &+ stride <= t.end else { depth = 0; return }
                value = v.all.i16(at)
                if value == -1 { break }
                cursor = (cursor &+ 7) & 7
                i = Int(stack[cursor])
            } else {
                depth &-= 1
                i = Int(stack[depth])
                value = v.all.i16(at)
            }
            at &+= stride
            if i >= b.len { continue }
            if t.isExtended { b.unsafeToBreak(i, b.idx &+ 1) } else { last = value & 1 != 0; value &= ~1 }
            var o = b.pos[i]
            let horizontal = b.direction.isHorizontal
            if t.isCrossStream {
                if value == -0x8000 {
                    o.attachType = 0; o.attachChain = 0
                    if horizontal { o.yOffset = 0 } else { o.xOffset = 0 }
                } else if o.attachType != 0 {
                    if horizontal { o.yOffset &+= font.scaleY(value) } else { o.xOffset &+= font.scaleX(value) }
                    b.scratch.insert(.gposAttachment)
                }
            } else if b.info[i].mask & mask != 0 {
                if horizontal { let s = font.scaleX(value); o.xAdvance &+= s; o.xOffset &+= s }
                else { let s = font.scaleY(value); o.yAdvance &-= s; o.yOffset &-= s }
            }
            b.pos[i] = o
        }
    }
}

private struct Attachment: AATAction {
    static var kind: AATSubtable.Kind { .attachment }
    static var inPlace: Bool { true }
    let type: Int
    let data: Int
    let ankr: Int
    let reversed: Bool
    let font: ShapingFont
    var mark = -1

    @inline(__always)
    mutating func transition(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) {
        if mark >= 0, e.a != 0xFFFF, b.idx < b.len, !act(&b, e, t, v) { return }
        if e.flags & 0x8000 != 0 { mark = b.idx }
    }

    private func anchor(_ glyph: UInt32, _ i: Int, _ v: borrowing LayoutView<Indexed>) -> (x: Int, y: Int) {
        guard ankr != 0 else { return (0, 0) }
        let table = ankr &+ v.all.u32(ankr &+ 4)
        let p = AATLookup.find(v.all, table, Int(glyph), size: 2, glyphCount: font.face.glyphCount)
        if p == 0 { return (0, 0) }
        let list = ankr &+ v.all.u32(ankr &+ 8) &+ v.all.u16(p)
        return i < v.all.u32(list) ? (v.all.i16(list &+ 4 &+ i &* 4), v.all.i16(list &+ 6 &+ i &* 4)) : (0, 0)
    }

    private func act(_ b: inout ShapeBuffer, _ e: AATEntry, _ t: AATSubtable, _ v: borrowing LayoutView<Indexed>) -> Bool {
        let distance = mark &- b.idx
        guard let chain = Int16(exactly: reversed ? -distance : distance) else { b.pos[b.idx].attachChain = 0; return true }
        let at = data &+ e.a &* (type == 2 ? 8 : 4)
        guard at &+ (type == 2 ? 8 : 4) <= t.end else { return false }
        let first = v.all.u16(at), second = v.all.u16(at &+ 2)
        var o = b.pos[b.idx]
        switch type {
        case 0:
            b.charge(512)
            guard b.successful, let m = font.contourPoint(of: b.info[mark].codepoint, first),
                  let c = font.contourPoint(of: b.info[b.idx].codepoint, second) else { return false }
            o.xOffset = m.x &- c.x; o.yOffset = m.y &- c.y
        case 1:
            let m = anchor(b.info[mark].codepoint, first, v), c = anchor(b.info[b.idx].codepoint, second, v)
            o.xOffset = font.scaleX(m.x) &- font.scaleX(c.x); o.yOffset = font.scaleY(m.y) &- font.scaleY(c.y)
        case 2:
            o.xOffset = font.scaleX(v.all.i16(at)) &- font.scaleX(v.all.i16(at &+ 4))
            o.yOffset = font.scaleY(v.all.i16(at &+ 2)) &- font.scaleY(v.all.i16(at &+ 6))
        default: break
        }
        let cross = b.crossOffset(of: mark, reversed: reversed)
        if b.direction.isHorizontal { o.yOffset &+= cross } else { o.xOffset &+= cross }
        o.attachType = 1
        o.attachChain = chain
        b.pos[b.idx] = o
        b.scratch.insert(.gposAttachment)
        return true
    }
}

extension AATSubtable {
    /// Kerning between two glyphs, in font units.
    fileprivate func kerning(_ l: Int, _ r: Int, _ b: borrowing FontBytes, glyphCount: Int) -> Int {
        func tuple(_ v: Int, _ base: Int) -> Int {
            if tuples == 0 { return v }
            let at = base &+ v
            return at &+ tuples &* 2 <= b.count ? b.i16(at) : 0
        }
        switch kind {
        case .pairs:
            let first = body &+ 4 &* word, key = l &<< 16 | r
            let i = partitionPoint(offset(b, 0)) { b.u32(first &+ $0 &* 6) < key }, p = first &+ i &* 6
            return i < offset(b, 0) && b.u32(p) == key && p &+ 6 <= b.count ? tuple(b.i16(p &+ 4), start) : 0
        case .classMatrix:
            let left = start &+ offset(b, 1), right = start &+ offset(b, 2), array = start &+ offset(b, 3)
            if isExtended {
                let x = AATLookup.find(b, left, l, size: 2, glyphCount: glyphCount), y = AATLookup.find(b, right, r, size: 2, glyphCount: glyphCount)
                let i = (x == 0 ? 0 : b.u16(x)) &+ (y == 0 ? 0 : b.u16(y))
                return tuple(b.i16(array &+ i & ~1), start)
            }
            func cls(_ at: Int, _ g: Int) -> Int {
                let i = g &- b.u16(at)
                return i >= 0 && i < b.u16(at &+ 2) ? b.u16(at &+ 4 &+ i &* 2) : 0
            }
            let d = start &+ cls(left, l) &+ cls(right, r) &- array
            return d < 0 ? 0 : b.i16(array &+ d / 2 &* 2)
        case .compactMatrix:
            let glyphs = b.u16(body), values = b.u8(body &+ 2), lefts = b.u8(body &+ 3), rights = b.u8(body &+ 4)
            guard l < glyphs, r < glyphs else { return 0 }
            let v = body &+ 6, lc = v &+ values &* 2, rc = lc &+ glyphs, index = rc &+ glyphs
            let x = b.u8(lc &+ l), y = b.u8(rc &+ r)
            guard x < lefts, y < rights else { return 0 }
            let i = b.u8(index &+ x &* rights &+ y)
            return i < values ? b.i16(v &+ i &* 2) : 0
        case .indexMatrix:
            let long = b.u32(body) & 1 != 0, size = long ? 4 : 2
            let x = AATLookup.value(b, start &+ b.u32(body &+ 8), l, size: size, glyphCount: glyphCount)
            let y = AATLookup.value(b, start &+ b.u32(body &+ 12), r, size: size, glyphCount: glyphCount)
            let at = start &+ b.u32(body &+ 16) &+ (x &+ y) &* size
            guard at >= 0, at &+ size <= b.count else { return 0 }
            return tuple(long ? b.i32(at) : b.i16(at), start &+ b.u32(body &+ 20))
        default: return 0
        }
    }
}

extension ShapeBuffer {
    /// How far a chain of cursively attached glyphs has moved `i` across the line.
    mutating func crossOffset(of i: Int, reversed: Bool) -> Int32 {
        let horizontal = direction.isHorizontal
        var cross = horizontal ? pos[i].yOffset : pos[i].xOffset
        var k = i, steps = 0
        while steps &+ 1 < len, pos[k].attachType & 2 != 0, pos[k].attachChain != 0 {
            let chain = Int(pos[k].attachChain), parent = k &+ (reversed ? -chain : chain)
            if parent < 0 || parent >= len { break }
            k = parent
            cross &+= horizontal ? pos[k].yOffset : pos[k].xOffset
            steps &+= 1
        }
        charge(steps)
        return cross
    }

    mutating func kernAAT(_ plan: ShapePlan, _ p: borrowing AATProgram, _ v: borrowing LayoutView<Indexed>, _ font: borrowing ShapingFont) {
        unsafeToConcat(0, len)
        let glyphCount = font.face.glyphCount
        updateAATDigest(p.kernBits)
        var reversed = false, seenCrossStream = false
        var whole: AATRanges? = nil
        for i in p.substitutionCount..<max(p.substitutionCount, p.subtables.count) {
            let t = p.subtables[i]
            let isMachine = t.kind == .kernMachine || t.kind == .attachment
            if t.kind == .unknown || (plan.appliesGPOS && (isMachine || t.isCrossStream)) { continue }
            if !t.isExtended && t.isVariation || direction.isVertical != t.isVertical { continue }
            let bit: UInt64 = 1 &<< UInt64((i &- p.substitutionCount) & 63)
            if digest.first & bit == 0 || (t.hasSeconds && digest.second & bit == 0) { continue }
            if !seenCrossStream, t.isCrossStream {
                // Glyphs follow the one before them up and down until told otherwise.
                seenCrossStream = true
                for k in 0..<len { pos[k].attachType = 2; pos[k].attachChain = direction.isForward ? -1 : 1 }
            }
            let wantsReverse = t.isBackwards != direction.isBackward
            if wantsReverse != reversed { reverseRange(0, len, positions: true); reversed = wantsReverse }
            switch t.kind {
            case .kernMachine:
                if plan.kernMask != 0 || t.isCrossStream {
                    var a = KernMachine(values: t.body &+ t.offset(v.all, 4), mask: plan.kernMask, font: font)
                    drive(t, &a, p, v, ranges: &whole)
                }
            case .attachment:
                let flags = v.all.u32(t.body &+ 16)
                var a = Attachment(type: flags &>> 30, data: t.body &+ flags & 0xFF_FFFF, ankr: p.ankr, reversed: reversed, font: copy font)
                drive(t, &a, p, v, ranges: &whole)
            default:
                if plan.kernMask != 0, !t.isBackwards { kernPairs(t, bit, plan.kernMask, p, v, font, glyphCount) }
            }
            if !successful { break }
        }
        if reversed { reverseRange(0, len, positions: true) }
        if seenCrossStream, scratch.contains(.gposAttachment) { unsafeToBreak(0, len) }
    }

    private mutating func kernPairs(
        _ t: AATSubtable, _ bit: UInt64, _ mask: UInt32, _ p: borrowing AATProgram, _ v: borrowing LayoutView<Indexed>,
        _ font: borrowing ShapingFont, _ glyphCount: Int
    ) {
        unsafeToConcat(0, len)
        let horizontal = direction.isHorizontal
        var i = 0
        while i < len {
            if info[i].mask & mask == 0 { i &+= 1; continue }
            var j = i &+ 1
            while j < len, info[j].isMarkGlyph || info[j].isDefaultIgnorable { j &+= 1 }
            if j >= len { break }
            if info[j].mask & mask == 0 { i = j &+ 1; continue }
            let l = Int(info[i].codepoint), r = Int(info[j].codepoint)
            guard l < p.kernBits.count, r < p.kernBits.count, p.kernBits[l].first & bit != 0, p.kernBits[r].second & bit != 0,
                  case let k = t.kerning(l, r, v.all, glyphCount: glyphCount), k != 0 else { i = j; continue }
            var a = pos[i], z = pos[j]
            if t.isCrossStream {
                if k == -0x8000 {
                    z.attachType = 0; z.attachChain = 0
                    if horizontal { z.yOffset = 0 } else { z.xOffset = 0 }
                } else {
                    if horizontal { z.yOffset = font.scaleY(k) } else { z.xOffset = font.scaleX(k) }
                    scratch.insert(.gposAttachment)
                }
            } else if horizontal {
                let s = font.scaleX(k), half = s &>> 1
                a.xAdvance &+= half; z.xAdvance &+= s &- half; z.xOffset &+= s &- half
            } else {
                let s = font.scaleY(k), half = s &>> 1
                a.yAdvance &-= half; z.yAdvance &-= s &- half; z.yOffset &-= s &- half
            }
            pos[i] = a; pos[j] = z
            unsafeToBreak(i, j &+ 1)
            i = j
        }
    }

    // MARK: - Tracking

    mutating func track(_ font: borrowing ShapingFont, _ b: borrowing FontBytes) {
        let horizontal = direction.isHorizontal, add = font.tracking(isHorizontal: horizontal, b)
        if add == 0 { return }
        var start = 0
        while start < len {
            if horizontal { pos[start].xAdvance &+= add } else { pos[start].yAdvance &-= add }
            start = graphemeEnd(start)
        }
    }
}

extension ShapingFont {
    /// What the font adds to each character at this size, by its own wish.
    package var tracking: Int32 {
        if !face.appliesTracking { return 0 }
        let data = face.font.data
        return tracking(isHorizontal: true, FontBytes(data.span.bytes))
    }
    func tracking(isHorizontal: Bool, _ b: borrowing FontBytes) -> Int32 {
        let trak = face.trak
        let size = pointSize > 0 ? pointSize : 12
        let offset = b.u16(trak &+ (isHorizontal ? 6 : 8))
        guard offset != 0 else { return 0 }
        let data = trak &+ offset, tracks = b.u16(data), sizes = b.u16(data &+ 2), table = trak &+ b.u32(data &+ 4)
        guard tracks > 0 else { return 0 }
        func fixed(_ at: Int) -> Float { Float(b.i32(at)) / 65536 }
        func level(_ i: Int) -> Float { fixed(data &+ 8 &+ i &* 8) }
        func value(_ i: Int) -> Float {
            let values = trak &+ b.u16(data &+ 8 &+ i &* 8 &+ 6)
            func at(_ k: Int) -> Float { Float(b.i16(values &+ k &* 2)) }
            if sizes == 0 { return 0 }
            if sizes == 1 { return at(0) }
            var k = 0
            while k < sizes, fixed(table &+ k &* 4) < size { k &+= 1 }
            if k == 0 { return at(0) }
            if k == sizes { return at(sizes &- 1) }
            let s1 = fixed(table &+ k &* 4), s0 = fixed(table &+ k &* 4 &- 4)
            if s1 == size || s0 >= s1 { return at(k) }
            return at(k &- 1) + (size - s0) / (s1 - s0) * (at(k) - at(k &- 1))
        }
        // Normal tracking is level 0, which may lie between two tracks.
        var i = 0, j = tracks &- 1
        while i &+ 1 < tracks, level(i &+ 1) <= 0 { i &+= 1 }
        while j > 0, level(j &- 1) >= 0 { j &-= 1 }
        var v = value(i)
        if tracks > 1, i != j {
            let t0 = level(i), t1 = level(j), z = value(j)
            v = t0 == t1 ? (v + z) / 2 : v + (0 - t0) / (t1 - t0) * (z - v)
        }
        return units(isHorizontal ? scaleX(v) : scaleY(v))
    }
}

extension FontFeature {
    /// One of Apple's settings, by the numbers in a font's `feat` table. If there is an OpenType feature that means the same, it is
    /// that, so that it works in fonts of either kind.
    public static func apple(type: Int, selector: Int) -> FontFeature {
        if type == 17 { return FontFeature(.aalt, UInt32(truncatingIfNeeded: selector)) }
        for m in featureMappings where Int(m.type) == type {
            if Int(m.on) == selector { return FontFeature(Tag(rawValue: m.tag), 1) }
        }
        for m in featureMappings where Int(m.type) == type && Int(m.off) == selector && selector & 1 == 1 && type != 22 { return FontFeature(Tag(rawValue: m.tag), 0) }
        return FontFeature(Tag(rawValue: UInt32(type & 0xFFFF)), UInt32(truncatingIfNeeded: selector))
    }
}
