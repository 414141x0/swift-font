// FontUnicode/Bidi.swift
// UAX #9, Unicode Bidirectional Algorithm, including isolates and paired brackets.

/// Resolved embedding levels for one paragraph. Reuse an instance to avoid reallocating its scratch storage.
public struct BidiParagraph: Sendable {
    /// Embedding level of each scalar. Odd levels are right-to-left.
    public private(set) var levels: [UInt8] = []
    /// Paragraph embedding level: 0 or 1.
    public private(set) var baseLevel: UInt8 = 0
    /// Whether anything differs from plain left-to-right text.
    public private(set) var needsReordering = false

    private var types: [BidiClass] = []
    private var original: [BidiClass] = []
    private var matchingPDI: [Int32] = []
    private var runs: [LevelRun] = []
    private var runOf: [Int32] = []
    private var sequence: [Int32] = []

    private struct LevelRun {
        /// Range within `visible`.
        var start: Int32, end: Int32
        var level: UInt8
        var isContinuation: Bool
    }
    private struct StackEntry: BitwiseCopyable {
        var level: UInt8 = 0
        var override: UInt8 = 0 // 0 neutral, 1 L, 2 R
        var isolate = false
    }
    private static let maxDepth: UInt8 = 125

    public init() {}

    /// Resolves levels for `scalars`, which should be a single paragraph.
    /// - Parameter baseDirection: `.invalid` detects the direction from the first strong character (P2, P3).
    public mutating func resolve(_ scalars: Span<UInt32>, baseDirection: Direction = .invalid) {
        original.removeAll(keepingCapacity: true)
        original.reserveCapacity(scalars.count)
        var seen: UInt32 = 0
        for i in 0..<scalars.count {
            let c = SegmentationProperties(scalars[i]).bidiClass
            original.append(c); seen |= 1 &<< UInt32(c.rawValue)
        }
        resolveClasses(seen: seen, baseDirection: baseDirection, scalars: scalars)
    }

    /// Keeps only the levels of some of the scalars. The others were there to steer the algorithm.
    public mutating func keep(_ places: [Int]) { levels = places.map { levels[$0] } }

    /// Resolves levels from bidi classes alone; brackets are treated as ordinary neutrals.
    public mutating func resolve(classes: Span<BidiClass>, baseDirection: Direction = .invalid) {
        original.removeAll(keepingCapacity: true)
        var seen: UInt32 = 0
        for i in 0..<classes.count { original.append(classes[i]); seen |= 1 &<< UInt32(classes[i].rawValue) }
        let none = InlineArray<1, UInt32>(repeating: 0)
        resolveClasses(seen: seen, baseDirection: baseDirection, scalars: none.span)
    }

    @inline(__always) private static func bit(_ c: BidiClass) -> UInt32 { 1 &<< UInt32(c.rawValue) }
    @inline(__always) private static func isIsolateInitiator(_ c: BidiClass) -> Bool { c == .lri || c == .rli || c == .fsi }
    /// X9: explicit formatting characters and BN play no further part in the algorithm.
    @inline(__always) private static func isRemoved(_ c: BidiClass) -> Bool {
        switch c { case .lre, .lro, .rle, .rlo, .pdf, .bn: true; default: false }
    }

    private mutating func resolveClasses(seen: UInt32, baseDirection: Direction, scalars: Span<UInt32>) {
        let n = original.count
        let rtlish = Self.bit(.r) | Self.bit(.al) | Self.bit(.an) | Self.bit(.rle) | Self.bit(.rlo) | Self.bit(.rli)
            | Self.bit(.lre) | Self.bit(.lro) | Self.bit(.fsi) | Self.bit(.lri)
        levels.removeAll(keepingCapacity: true)
        if seen & rtlish == 0 && baseDirection != .rightToLeft {
            baseLevel = 0; needsReordering = false
            levels.append(contentsOf: repeatElement(0, count: n))
            return
        }
        needsReordering = true
        levels.append(contentsOf: repeatElement(0, count: n))
        types = original
        matchIsolates(n)
        switch baseDirection {
        case .leftToRight: baseLevel = 0
        case .rightToLeft: baseLevel = 1
        default: baseLevel = firstStrongLevel(from: 0, to: n) ?? 0
        }
        resolveExplicit(n)
        buildRuns(n)
        for r in 0..<runs.count where !runs[r].isContinuation {
            collectSequence(from: r, count: n)
            resolveSequence(level: runs[r].level, lastRunEnd: n, scalars: scalars)
        }
        finish(n)
    }

    /// BD9: `matchingPDI[i]` is the PDI for an isolate initiator, the initiator for a PDI, or -1.
    private mutating func matchIsolates(_ n: Int) {
        matchingPDI.removeAll(keepingCapacity: true)
        matchingPDI.append(contentsOf: repeatElement(-1, count: n))
        var stack: [Int32] = []
        for i in 0..<n {
            if Self.isIsolateInitiator(types[i]) { stack.append(Int32(i)) }
            else if types[i] == .pdi, let open = stack.popLast() {
                matchingPDI[Int(open)] = Int32(i); matchingPDI[i] = open
            } else if types[i] == .b { stack.removeAll(keepingCapacity: true) }
        }
    }

    /// P2–P3 over `[from, to)`, skipping isolates. `nil` when there is no strong character.
    private func firstStrongLevel(from: Int, to: Int) -> UInt8? {
        var i = from
        while i < to {
            switch types[i] {
            case .l: return 0
            case .r, .al: return 1
            case .lri, .rli, .fsi:
                guard matchingPDI[i] >= 0 else { return nil }
                i = Int(matchingPDI[i])
            case .b: return nil
            default: break
            }
            i &+= 1
        }
        return nil
    }

    /// X1–X8.
    private mutating func resolveExplicit(_ n: Int) {
        var stack = InlineArray<128, StackEntry>(repeating: StackEntry())
        var top = 0
        stack[0].level = baseLevel
        var overflowIsolates = 0, overflowEmbeddings = 0, validIsolates = 0

        for i in 0..<n {
            let c = types[i]
            switch c {
            case .rle, .lre, .rlo, .lro:
                levels[i] = stack[top].level
                let next = c == .rle || c == .rlo ? stack[top].level &+ 1 | 1 : (stack[top].level &+ 2) & ~1
                if next <= Self.maxDepth && overflowIsolates == 0 && overflowEmbeddings == 0 {
                    top &+= 1
                    stack[top] = StackEntry(level: next, override: c == .rlo ? 2 : c == .lro ? 1 : 0, isolate: false)
                } else if overflowIsolates == 0 { overflowEmbeddings &+= 1 }
            case .rli, .lri, .fsi:
                levels[i] = stack[top].level
                applyOverride(stack[top].override, at: i)
                var rtl = c == .rli
                if c == .fsi {
                    let end = matchingPDI[i] >= 0 ? Int(matchingPDI[i]) : n
                    rtl = firstStrongLevel(from: i &+ 1, to: end) == 1
                }
                let next = rtl ? stack[top].level &+ 1 | 1 : (stack[top].level &+ 2) & ~1
                if next <= Self.maxDepth && overflowIsolates == 0 && overflowEmbeddings == 0 {
                    validIsolates &+= 1; top &+= 1
                    stack[top] = StackEntry(level: next, override: 0, isolate: true)
                } else { overflowIsolates &+= 1 }
            case .pdi:
                if overflowIsolates > 0 { overflowIsolates &-= 1 }
                else if validIsolates > 0 {
                    overflowEmbeddings = 0
                    while !stack[top].isolate { top &-= 1 }
                    top &-= 1; validIsolates &-= 1
                }
                levels[i] = stack[top].level
                applyOverride(stack[top].override, at: i)
            case .pdf:
                levels[i] = stack[top].level
                if overflowIsolates > 0 {}
                else if overflowEmbeddings > 0 { overflowEmbeddings &-= 1 }
                else if !stack[top].isolate && top > 0 { top &-= 1 }
            case .b:
                levels[i] = baseLevel
                top = 0; overflowIsolates = 0; overflowEmbeddings = 0; validIsolates = 0
            case .bn:
                levels[i] = stack[top].level
            default:
                levels[i] = stack[top].level
                applyOverride(stack[top].override, at: i)
            }
        }
    }

    @inline(__always) private mutating func applyOverride(_ o: UInt8, at i: Int) {
        if o != 0 { types[i] = o == 1 ? .l : .r }
    }

    /// BD7 level runs over the characters X9 keeps.
    private mutating func buildRuns(_ n: Int) {
        runs.removeAll(keepingCapacity: true)
        runOf.removeAll(keepingCapacity: true)
        runOf.append(contentsOf: repeatElement(-1, count: n))
        var last: UInt8 = 255
        for i in 0..<n where !Self.isRemoved(original[i]) {
            if levels[i] != last {
                last = levels[i]
                let continuation = original[i] == .pdi && matchingPDI[i] >= 0
                runs.append(LevelRun(start: Int32(i), end: Int32(i), level: last, isContinuation: continuation))
            }
            runs[runs.count &- 1].end = Int32(i &+ 1)
            runOf[i] = Int32(runs.count &- 1)
        }
    }

    /// BD13: follows isolate initiators to the level run holding the matching PDI.
    private mutating func collectSequence(from first: Int, count n: Int) {
        sequence.removeAll(keepingCapacity: true)
        var r = first
        while true {
            for i in Int(runs[r].start)..<Int(runs[r].end) where !Self.isRemoved(original[i]) { sequence.append(Int32(i)) }
            guard let l = sequence.last, Self.isIsolateInitiator(original[Int(l)]), matchingPDI[Int(l)] >= 0 else { return }
            r = Int(runOf[Int(matchingPDI[Int(l)])])
        }
    }

    private mutating func resolveSequence(level: UInt8, lastRunEnd n: Int, scalars: Span<UInt32>) {
        guard let firstIndex = sequence.first, let lastIndex = sequence.last else { return }
        let count = sequence.count
        // X10: sos and eos compare *explicit* levels, so read them from the runs: `levels` of sequences resolved
        // earlier already include the implicit adjustment of I1 and I2.
        var before = Int(firstIndex) &- 1
        while before >= 0 && Self.isRemoved(original[before]) { before &-= 1 }
        let previousLevel = before >= 0 && original[before] != .b ? runs[Int(runOf[before])].level : baseLevel
        var after = Int(lastIndex) &+ 1
        while after < n && Self.isRemoved(original[after]) { after &+= 1 }
        let openIsolate = Self.isIsolateInitiator(original[Int(lastIndex)])
        let nextLevel = after < n && !openIsolate ? runs[Int(runOf[after])].level : baseLevel
        let sos: BidiClass = max(level, previousLevel) & 1 == 1 ? .r : .l
        let eos: BidiClass = max(level, nextLevel) & 1 == 1 ? .r : .l
        let embedding: BidiClass = level & 1 == 1 ? .r : .l

        // W1–W3, W4 (needs the *original-after-W3* neighbour), W7 and the strong-type tracking they share.
        var previous = sos, strong = sos
        for k in 0..<count {
            let i = Int(sequence[k])
            var t = types[i]
            if t == .nsm {
                t = previous == .lri || previous == .rli || previous == .fsi || previous == .pdi ? .on : previous
            }
            // `previous` for W1 is the type after W1 but before W2.
            previous = t
            if t == .en && strong == .al { t = .an }
            if t == .r || t == .l || t == .al { strong = t }
            types[i] = t
        }
        for k in 0..<count where types[Int(sequence[k])] == .al { types[Int(sequence[k])] = .r }
        if count > 2 {
            for k in 1..<(count &- 1) {
                let i = Int(sequence[k]), t = types[i]
                guard t == .es || t == .cs else { continue }
                let p = types[Int(sequence[k &- 1])], q = types[Int(sequence[k &+ 1])]
                if p == .en && q == .en { types[i] = .en }
                else if t == .cs && p == .an && q == .an { types[i] = .an }
            }
        }
        // W5, W6
        var k = 0
        while k < count {
            let t = types[Int(sequence[k])]
            if t == .et {
                var e = k
                while e < count && types[Int(sequence[e])] == .et { e &+= 1 }
                let en = k > 0 && types[Int(sequence[k &- 1])] == .en || e < count && types[Int(sequence[e])] == .en
                for j in k..<e { types[Int(sequence[j])] = en ? .en : .on }
                k = e; continue
            }
            if t == .es || t == .cs { types[Int(sequence[k])] = .on }
            k &+= 1
        }
        // W7
        strong = sos
        for k in 0..<count {
            let i = Int(sequence[k])
            if types[i] == .l || types[i] == .r { strong = types[i] }
            else if types[i] == .en && strong == .l { types[i] = .l }
        }
        if scalars.count == original.count { resolveBrackets(embedding: embedding, sos: sos, scalars: scalars) }

        // N1, N2
        k = 0
        var lastStrong = sos
        while k < count {
            let t = types[Int(sequence[k])]
            if let s = Self.strongForNeutrals(t) { lastStrong = s; k &+= 1; continue }
            var e = k
            while e < count && Self.strongForNeutrals(types[Int(sequence[e])]) == nil { e &+= 1 }
            let next = e < count ? Self.strongForNeutrals(types[Int(sequence[e])]) ?? eos : eos
            let resolved = lastStrong == next ? next : embedding
            for j in k..<e { types[Int(sequence[j])] = resolved }
            k = e
        }
        // I1, I2
        for k in 0..<count {
            let i = Int(sequence[k])
            switch types[i] {
            case .r: if level & 1 == 0 { levels[i] = level &+ 1 }
            case .l: if level & 1 == 1 { levels[i] = level &+ 1 }
            case .an, .en: levels[i] = level &+ (level & 1 == 0 ? 2 : 1)
            default: break
            }
        }
    }

    @inline(__always) private static func strongForNeutrals(_ t: BidiClass) -> BidiClass? {
        switch t { case .l: .l; case .r, .en, .an: .r; default: nil }
    }

    /// BD16 and N0.
    private mutating func resolveBrackets(embedding: BidiClass, sos: BidiClass, scalars: Span<UInt32>) {
        var openers = InlineArray<63, (scalar: UInt32, position: Int32)>(repeating: (0, 0))
        var depth = 0
        var pairs: [(open: Int32, close: Int32)] = []
        scan: for k in 0..<sequence.count {
            let i = Int(sequence[k])
            guard types[i] == .on else { continue }
            let kind = SegmentationProperties(scalars[i]).bracketType
            if kind == 1 {
                if depth == 63 { break scan }
                openers[depth] = (Self.canonicalBracket(CanonicalMappings.mirror(scalars[i])), Int32(k)); depth &+= 1
            } else if kind == 2 {
                let c = Self.canonicalBracket(scalars[i])
                var d = depth &- 1
                while d >= 0 {
                    if openers[d].scalar == c {
                        pairs.append((openers[d].position, Int32(k))); depth = d; break
                    }
                    d &-= 1
                }
            }
        }
        guard !pairs.isEmpty else { return }
        pairs.sort { $0.open < $1.open }
        // Preceding strong context is computed incrementally as pairs are visited in opening order.
        var cursor = 0, context = sos
        for pair in pairs {
            while cursor < Int(pair.open) {
                if let s = Self.strongForNeutrals(types[Int(sequence[cursor])]) { context = s }
                cursor &+= 1
            }
            var foundEmbedding = false, foundOpposite = false
            for k in Int(pair.open &+ 1)..<Int(pair.close) {
                guard let s = Self.strongForNeutrals(types[Int(sequence[k])]) else { continue }
                if s == embedding { foundEmbedding = true; break }
                foundOpposite = true
            }
            let direction: BidiClass
            if foundEmbedding { direction = embedding }
            else if foundOpposite { direction = context == embedding ? embedding : context }
            else { continue }
            setBracket(Int(pair.open), direction); setBracket(Int(pair.close), direction)
        }
    }

    /// Sets a bracket and the characters that were NSM after it before W1.
    private mutating func setBracket(_ k: Int, _ direction: BidiClass) {
        types[Int(sequence[k])] = direction
        var j = k &+ 1
        while j < sequence.count && original[Int(sequence[j])] == .nsm { types[Int(sequence[j])] = direction; j &+= 1 }
    }

    @inline(__always) private static func canonicalBracket(_ c: UInt32) -> UInt32 {
        c == 0x2329 ? 0x3008 : c == 0x232A ? 0x3009 : c
    }

    /// Gives removed characters a level so that every scalar has one, then applies L1 to paragraph-final whitespace.
    private mutating func finish(_ n: Int) {
        var previous = baseLevel
        for i in 0..<n {
            if Self.isRemoved(original[i]) { levels[i] = previous } else { previous = levels[i] }
        }
        resetTrailingWhitespace(in: 0..<n)
    }

    /// L1 for a line: separators, and the whitespace before them and at the line's end, take the paragraph level.
    /// Call it for each line after breaking, before `visualRuns`.
    public mutating func resetTrailingWhitespace(in line: Range<Int>) {
        guard needsReordering else { return }
        var resetting = true
        var i = line.upperBound &- 1
        while i >= line.lowerBound {
            switch original[i] {
            case .b, .s: levels[i] = baseLevel; resetting = true
            case .ws, .lri, .rli, .fsi, .pdi, .lre, .lro, .rle, .rlo, .pdf, .bn: if resetting { levels[i] = baseLevel }
            default: resetting = false
            }
            i &-= 1
        }
    }

    /// L2 over logical runs: returns run indices in visual order, left to right.
    public static func visualOrder(levels: Span<UInt8>) -> [Int] {
        let n = levels.count
        var order: [Int] = []
        order.reserveCapacity(n)
        var highest: UInt8 = 0, lowestOdd: UInt8 = 255
        for i in 0..<n {
            order.append(i)
            highest = max(highest, levels[i])
            if levels[i] & 1 == 1 { lowestOdd = min(lowestOdd, levels[i]) }
        }
        var level = highest
        while level >= lowestOdd && level > 0 {
            var i = 0
            while i < n {
                guard levels[order[i]] >= level else { i &+= 1; continue }
                var e = i
                while e < n && levels[order[e]] >= level { e &+= 1 }
                var a = i, b = e &- 1
                while a < b { order.swapAt(a, b); a &+= 1; b &-= 1 }
                i = e
            }
            level &-= 1
        }
        return order
    }
}

extension BidiParagraph {
    /// Whether each bracket has its partner in the same text.
    package static func areBracketsMatched(_ scalars: Span<UInt32>) -> Bool {
        var open: [UInt32] = []
        for i in 0..<scalars.count {
            let kind = SegmentationProperties(scalars[i]).bracketType
            if kind == 1 { open.append(canonicalBracket(CanonicalMappings.mirror(scalars[i]))) }
            else if kind == 2, open.popLast() != canonicalBracket(scalars[i]) { return false }
        }
        return open.isEmpty
    }

    package static func hasBrackets(_ scalars: Span<UInt32>) -> Bool {
        for i in 0..<scalars.count where SegmentationProperties(scalars[i]).bracketType != 0 { return true }
        return false
    }

    /// Whether there are controls that embed or isolate text, which matter to text far away from them.
    package static func hasControls(_ scalars: Span<UInt32>) -> Bool {
        @inline(__always) func isControl(_ c: UInt32) -> Bool { c &- 0x202A < 5 || c &- 0x2066 < 4 }
        let bytes = scalars.bytes
        var i = 0
        while i &+ 16 <= scalars.count {
            let v = bytes.load(fromByteOffset: i &* 4, as: SIMD16<UInt32>.self)
            // Both kinds are between 0x202A and 0x2069.
            if any((v &- SIMD16(repeating: 0x202A)) .< SIMD16(repeating: 0x40)) { for k in i..<i &+ 16 where isControl(scalars[k]) { return true } }
            i &+= 16
        }
        while i < scalars.count { if isControl(scalars[i]) { return true }; i &+= 1 }
        return false
    }
}
