// FontUnicode/Segmentation.swift
// UAX #29 grapheme, word and sentence boundaries, and UAX #14 line breaking.

/// What may happen immediately *before* a scalar.
@frozen
public struct TextBoundary: OptionSet, Equatable, Hashable, BitwiseCopyable, Sendable {
    public var rawValue: UInt8
    @inlinable public init(rawValue: UInt8) { self.rawValue = rawValue }

    /// A user-perceived character starts here. Carets go at these positions.
    public static let grapheme = TextBoundary(rawValue: 1)
    public static let word = TextBoundary(rawValue: 2)
    public static let sentence = TextBoundary(rawValue: 4)
    /// The line may be broken here.
    public static let line = TextBoundary(rawValue: 8)
    /// The line must be broken here. Always set together with `.line`.
    public static let mandatoryLine = TextBoundary(rawValue: 16)
    /// The line may be broken here, but that would split a phrase. Only set when asked to keep phrases together.
    public static let phraseInterior = TextBoundary(rawValue: 32)

    public static let all: TextBoundary = [.grapheme, .word, .sentence, .line]
}

/// Line-breaking tailorings, named after the CSS properties they implement.
public struct LineBreakOptions: Equatable, Sendable {
    public enum Strictness: UInt8, Sendable { case loose, normal, strict }
    public enum WordBreak: UInt8, Sendable { case normal, breakAll, keepAll }
    /// How small kana and similar behave: `.strict` forbids a break before them.
    public var strictness: Strictness
    public var wordBreak: WordBreak
    public init(strictness: Strictness = .strict, wordBreak: WordBreak = .normal) {
        self.strictness = strictness; self.wordBreak = wordBreak
    }
}

public enum TextSegmentation {
    /// Finds the requested boundaries. The result has `scalars.count + 1` entries; entry *i* describes the position
    /// before scalar *i*, and the last one the end of the text.
    public static func boundaries(
        in scalars: Span<UInt32>, _ kinds: TextBoundary = .all, lineBreaking: LineBreakOptions = .init()
    ) -> [TextBoundary] {
        var out: [TextBoundary] = []
        var properties: [SegmentationProperties] = []
        boundaries(in: scalars, kinds, lineBreaking: lineBreaking, into: &out, scratch: &properties)
        return out
    }

    /// As above, reusing the caller's storage.
    public static func boundaries(
        in scalars: Span<UInt32>, _ kinds: TextBoundary, lineBreaking: LineBreakOptions = .init(),
        into out: inout [TextBoundary], scratch: inout [SegmentationProperties]
    ) {
        let n = scalars.count
        scratch.removeAll(keepingCapacity: true)
        // Where characters and lines are parted in plain English is quickly found.
        if kinds.isSubset(of: [.grapheme, .line]), lineBreaking.wordBreak != .breakAll, contents(of: scalars).isPlain {
            var starts: [Int32] = []
            plainBoundaries(scalars, kinds, &out, lineStarts: &starts)
            return
        }
        out = Array(repeating: [], count: n &+ 1)
        guard n > 0 else { return }
        scratch.reserveCapacity(n)
        for i in 0..<n { scratch.append(SegmentationProperties(scalars[i])) }
        if kinds.contains(.grapheme) { graphemes(scratch.span, &out) }
        if kinds.contains(.word) { words(scratch.span, &out) }
        if kinds.contains(.sentence) { sentences(scratch.span, &out) }
        if kinds.contains(.line) { lines(scratch.span, scalars, lineBreaking, &out) }
    }

    // MARK: Plain text

    /// What kinds of characters there are in a text. All of it is found in one pass.
    package struct Contents: OptionSet, BitwiseCopyable, Sendable {
        package var rawValue: UInt32
        package init(rawValue: UInt32) { self.rawValue = rawValue }
        /// Latin letters, with or without accents.
        package static let letters = Contents(rawValue: 1)
        /// Tabs and line ends.
        package static let controls = Contents(rawValue: 2)
        /// Letters with accents, dashes, ellipses and curly quotation marks.
        package static let beyondASCII = Contents(rawValue: 4)
        /// Anything else that isn't ASCII, and other control characters.
        package static let others = Contents(rawValue: 8)
        /// Text whose boundaries are found by `plainBoundaries`. All of it is Latin and runs from left to right.
        package var isPlain: Bool { !contains(.others) }
    }

    package static func contents(of scalars: Span<UInt32>) -> Contents {
        var all: UInt32 = 0, i = 0
        let n = scalars.count, bytes = scalars.bytes
        while i < n {
            // Eight at once where nothing but ASCII is found.
            if i &+ 8 <= n {
                let c = bytes.load(fromByteOffset: i &* 4, as: SIMD8<UInt32>.self)
                if c.max() < 0x7F, c.min() >= 0x20 {
                    all |= ((c | 0x20) &- 0x61).min() < 26 ? 1 : 0
                    i &+= 8
                    continue
                }
            }
            let c = scalars[i]
            i &+= 1
            let isAccented = c &- 0xC0 < 0x190 && c != 0xD7 && c != 0xF7
            // 2013, 2014, 2018, 2019, 201C, 201D and 2026.
            let isPunctuation = c &- 0x2010 < 0x18 && 0x3318_0040 &>> (c & 31) & 1 != 0
            let isControl = c < 0x20 && 0x2600 &>> (c & 31) & 1 != 0
            all |= (c | 0x20) &- 0x61 < 26 || isAccented ? 1 : 0
            all |= isControl ? 2 : 0
            all |= isAccented || isPunctuation ? 4 : 0
            all |= c &- 0x20 < 0x5F || isAccented || isPunctuation || isControl ? 0 : 8
        }
        return Contents(rawValue: all)
    }

    /// Finds where characters and lines are parted in plain text, and lists where lines may start.
    package static func plainBoundaries(_ s: Span<UInt32>, _ kinds: TextBoundary, _ out: inout [TextBoundary], lineStarts: inout [Int32]) {
        let n = s.count
        lineStarts.removeAll(keepingCapacity: true)
        out.removeAll(keepingCapacity: true)
        out.append(contentsOf: repeatElement(kinds.contains(.grapheme) ? .grapheme : [], count: n &+ 1))
        guard n > 0 else { return }
        var out = out.mutableSpan
        if kinds.contains(.grapheme) { for i in 1..<n where s[i] == 10 && s[i &- 1] == 13 { out[i] = [] } }
        guard kinds.contains(.line) else { return }
        out[n].formUnion([.line, .mandatoryLine])
        @inline(__always) func isLetter(_ c: UInt32) -> Bool { (c | 0x20) &- 0x61 < 26 || c &- 0xC0 < 0x190 && c != 0xD7 && c != 0xF7 }
        @inline(__always) func kind(_ i: Int) -> LineBreakClass { SegmentationProperties(s[i]).lineBreak }
        @inline(__always) func isInitial(_ c: UInt32) -> Bool { c == 0x2018 || c == 0x201C }
        @inline(__always) func isFinal(_ c: UInt32) -> Bool { c == 0x2019 || c == 0x201D }
        /// Whether the character starts a line or comes after something that lets a quotation mark open.
        func opens(_ i: Int) -> Bool {
            guard isInitial(s[i]) else { return false }
            if i == 0 { return true }
            switch kind(i &- 1) { case .cr, .lf, .op, .qu, .sp: return true; default: return false }
        }
        func closes(_ i: Int) -> Bool {
            if i &+ 1 >= n { return true }
            switch kind(i &+ 1) { case .sp, .cl, .cp, .qu, .ex, .is, .sy, .cr, .lf: return true; default: return false }
        }
        @inline(__always) func isFirst(_ i: Int) -> Bool { i < 2 || s[i &- 2] == 0x20 || s[i &- 2] == 10 || s[i &- 2] == 13 }

        // Of the characters before this one: the last, the last that isn't a space, whether that keeps what follows even
        // after spaces, and what number they are part of, as in the general rules below.
        var x = kind(0), z = x, holds = x == .op || opens(0), number: UInt8 = x == .nu ? 1 : 0
        var i = 1
        while i < n {
            let c = s[i]
            if isLetter(c) {
                let isJoined = switch x {
                case .al, .nu, .is, .cp, .pr, .po, .qu, .op: true
                case .sp: holds
                case .hy: isFirst(i)
                default: false
                }
                if !isJoined {
                    let isHard = x == .lf || x == .cr
                    out[i].insert(isHard ? [.line, .mandatoryLine] : .line)
                    lineStarts.append(Int32(truncatingIfNeeded: i))
                }
                x = .al; z = .al; number = 0; holds = false
                i &+= 1
                while i < n, isLetter(s[i]) { i &+= 1 }
                continue
            }
            if c == 0x20, x != .lf, x != .cr { x = .sp; number = 0; i &+= 1; continue }
            let y = kind(i)
            var isHard = false
            let join: Bool
            rules: do {
                if x == .lf || x == .cr { isHard = x == .lf || y != .lf; join = !isHard; break rules }
                switch y {
                case .sp, .lf, .cr, .cl, .cp, .ex, .sy: join = true; break rules
                default: break
                }
                if holds || isFinal(c) && closes(i) { join = true; break rules }
                if y == .is { join = !(x == .sp && i &+ 1 < n && kind(i &+ 1) == .nu); break rules }
                if y == .b2 && z == .b2 { join = true; break rules }
                if x == .sp { join = false; break rules }
                if y == .qu || x == .qu { join = true; break rules }
                if x == .hy, y == .al, isFirst(i) { join = true; break rules }
                if y == .ba || y == .hy || y == .in { join = true; break rules }
                if x == .al, y == .nu || y == .al || y == .pr || y == .po || y == .op { join = true; break rules }
                if x == .nu, y == .al || y == .op { join = true; break rules }
                if number != 0, y == .po || y == .pr { join = true; break rules }
                if x == .po || x == .pr {
                    if y == .nu || y == .al { join = true; break rules }
                    if y == .op, i &+ 1 < n {
                        let next = kind(i &+ 1)
                        if next == .nu || next == .is && i &+ 2 < n && kind(i &+ 2) == .nu { join = true; break rules }
                    }
                }
                if y == .nu, x == .hy || x == .is || x == .cp || number == 1 { join = true; break rules }
                join = y == .al && (x == .is || x == .cp)
            }
            if !join {
                out[i].insert(isHard ? [.line, .mandatoryLine] : .line)
                lineStarts.append(Int32(truncatingIfNeeded: i))
            }
            switch y {
            case .nu: number = 1
            case .sy, .is: if number != 1 { number = 0 }
            case .cl, .cp: number = number == 1 ? 2 : 0
            default: number = 0
            }
            x = y
            if y != .sp { z = y; holds = y == .op || opens(i) }
            i &+= 1
        }
    }

    // MARK: Graphemes

    static func graphemes(_ p: Span<SegmentationProperties>, _ all: inout [TextBoundary]) {
        var out = all.mutableSpan
        out[0].insert(.grapheme); out[p.count].insert(.grapheme)
        var previous = p[0].graphemeBreak
        var oddRegional = previous == .regionalIndicator
        var afterLinker = p[0].conjunctBreak == 3
        // 1: inside "pictograph Extend*", 2: that followed by ZWJ.
        var emoji: UInt8 = p[0].isExtendedPictographic ? 1 : 0
        for i in 1..<p.count {
            let q = p[i], c = q.graphemeBreak
            if c == .other, previous == .other, !afterLinker, emoji == 0, !q.isExtendedPictographic, q.conjunctBreak == 0 {
                out[i].insert(.grapheme)
                continue
            }
            let join: Bool = switch (previous, c) {
            case (.cr, .lf): true
            case (.control, _), (.cr, _), (.lf, _), (_, .control), (_, .cr), (_, .lf): false
            case (.l, .l), (.l, .v), (.l, .lv), (.l, .lvt): true
            case (.lv, .v), (.lv, .t), (.v, .v), (.v, .t): true
            case (.lvt, .t), (.t, .t): true
            case (_, .extend), (_, .zwj), (_, .spacingMark), (.prepend, _): true
            case (.regionalIndicator, .regionalIndicator): oddRegional
            default: afterLinker && q.conjunctBreak == 1 || emoji == 2 && q.isExtendedPictographic
            }
            if !join { out[i].insert(.grapheme) }
            oddRegional = c == .regionalIndicator && !(previous == .regionalIndicator && oddRegional)
            afterLinker = q.conjunctBreak == 3 || afterLinker && q.conjunctBreak == 2
            emoji = q.isExtendedPictographic ? 1 : emoji == 1 && c == .extend ? 1 : emoji == 1 && c == .zwj ? 2 : 0
            previous = c
        }
    }

    // MARK: Words

    static func words(_ p: Span<SegmentationProperties>, _ out: inout [TextBoundary]) {
        let n = p.count
        out[0].insert(.word); out[n].insert(.word)
        @inline(__always) func ignored(_ c: WordBreakClass) -> Bool { c == .extend || c == .format || c == .zwj }
        @inline(__always) func letter(_ c: WordBreakClass) -> Bool { c == .aLetter || c == .hebrewLetter }
        @inline(__always) func midNumLetQ(_ c: WordBreakClass) -> Bool { c == .midNumLet || c == .singleQuote }
        func next(after i: Int) -> WordBreakClass {
            var j = i &+ 1
            while j < n && ignored(p[j].wordBreak) { j &+= 1 }
            return j < n ? p[j].wordBreak : .other
        }
        // Classes of the last two characters that WB4 does not skip, and the raw previous character.
        var a = WordBreakClass.other, b = p[0].wordBreak, raw = b
        var oddRegional = b == .regionalIndicator
        for i in 1..<n {
            let c = p[i].wordBreak
            let join: Bool
            if raw == .cr && c == .lf { join = true }
            else if raw == .cr || raw == .lf || raw == .newline || c == .cr || c == .lf || c == .newline { join = false }
            else if raw == .zwj && p[i].isExtendedPictographic { join = true }
            else if raw == .wSegSpace && c == .wSegSpace { join = true }
            else if ignored(c) { join = true }
            else {
                switch (b, c) {
                case (.aLetter, .aLetter), (.aLetter, .hebrewLetter), (.hebrewLetter, .aLetter),
                     (.hebrewLetter, .hebrewLetter): join = true
                case (.hebrewLetter, .singleQuote): join = true
                case (.aLetter, .midLetter), (.aLetter, .midNumLet), (.aLetter, .singleQuote),
                     (.hebrewLetter, .midLetter), (.hebrewLetter, .midNumLet): join = letter(next(after: i))
                case (.hebrewLetter, .doubleQuote): join = next(after: i) == .hebrewLetter
                case (.midLetter, .aLetter), (.midLetter, .hebrewLetter), (.midNumLet, .aLetter),
                     (.midNumLet, .hebrewLetter), (.singleQuote, .aLetter), (.singleQuote, .hebrewLetter): join = letter(a)
                case (.doubleQuote, .hebrewLetter): join = a == .hebrewLetter
                case (.numeric, .numeric), (.aLetter, .numeric), (.hebrewLetter, .numeric),
                     (.numeric, .aLetter), (.numeric, .hebrewLetter): join = true
                case (.midNum, .numeric), (.midNumLet, .numeric), (.singleQuote, .numeric): join = a == .numeric
                case (.numeric, .midNum), (.numeric, .midNumLet), (.numeric, .singleQuote): join = next(after: i) == .numeric
                case (.katakana, .katakana): join = true
                case (.aLetter, .extendNumLet), (.hebrewLetter, .extendNumLet), (.numeric, .extendNumLet),
                     (.katakana, .extendNumLet), (.extendNumLet, .extendNumLet): join = true
                case (.extendNumLet, .aLetter), (.extendNumLet, .hebrewLetter), (.extendNumLet, .numeric),
                     (.extendNumLet, .katakana): join = true
                case (.regionalIndicator, .regionalIndicator): join = oddRegional
                default: join = false
                }
            }
            if !join { out[i].insert(.word) }
            raw = c
            // WB4 only absorbs into a preceding character that is not a line separator.
            if ignored(c) && b != .cr && b != .lf && b != .newline { continue }
            oddRegional = c == .regionalIndicator && !(b == .regionalIndicator && oddRegional)
            a = b; b = c
        }
    }

    // MARK: Sentences

    static func sentences(_ p: Span<SegmentationProperties>, _ out: inout [TextBoundary]) {
        let n = p.count
        out[0].insert(.sentence); out[n].insert(.sentence)
        // Position of the next character that settles SB8, found once and reused, so the scan stays linear.
        var decisive = 0
        func nextIsLower(from i: Int) -> Bool {
            if decisive < i { decisive = i }
            while decisive < n {
                switch p[decisive].sentenceBreak {
                case .oLetter, .upper, .lower, .sep, .cr, .lf, .sTerm, .aTerm: return p[decisive].sentenceBreak == .lower
                default: decisive &+= 1
                }
            }
            return false
        }
        // 0 none; 1 terminator, 2 closers, 3 spaces, 4 paragraph separator after a terminator.
        var stage: UInt8 = 0
        var terminatorIsATerm = false
        var beforeTerminator = SentenceBreakClass.other, previous = SentenceBreakClass.other
        var raw = SentenceBreakClass.other
        for i in 0..<n {
            let c = p[i].sentenceBreak
            if i > 0 {
                var split = false
                if raw == .cr && c == .lf {}
                else if raw == .cr || raw == .lf || raw == .sep { split = true }
                else if c == .extend || c == .format { raw = c; continue }
                else if stage != 0 {
                    let separator = c == .sep || c == .cr || c == .lf
                    if terminatorIsATerm && stage == 1 && c == .numeric {}
                    else if terminatorIsATerm && stage == 1 && c == .upper
                        && (beforeTerminator == .upper || beforeTerminator == .lower) {}
                    else if terminatorIsATerm && nextIsLower(from: i) {}
                    else if c == .sContinue || c == .sTerm || c == .aTerm {}
                    else if stage <= 2 && (c == .close || c == .sp || separator) {}
                    else if stage == 3 && (c == .sp || separator) {}
                    else { split = true }
                }
                if split { out[i].insert(.sentence) }
            }
            raw = c
            switch c {
            case .aTerm, .sTerm:
                stage = 1; terminatorIsATerm = c == .aTerm; beforeTerminator = previous
            case .close: stage = stage == 1 || stage == 2 ? 2 : 0
            case .sp: stage = stage == 0 ? 0 : 3
            case .extend, .format: break
            default: stage = 0
            }
            previous = c
        }
    }

    // MARK: Lines

    /// One unit after LB9: a base with its combining marks folded in.
    private struct Unit: BitwiseCopyable {
        var index: Int32
        var kind: LineBreakClass
        var flags: UInt8
        static let eastAsian: UInt8 = 1, initial: UInt8 = 2, final: UInt8 = 4, afterZWJ: UInt8 = 8
        static let dottedCircle: UInt8 = 16, unassignedPictograph: UInt8 = 32
        @inline(__always) func has(_ f: UInt8) -> Bool { flags & f != 0 }
        @inline(__always) var isAksara: Bool { kind == .ak || kind == .as || has(Unit.dottedCircle) }
    }

    static func lines(
        _ p: Span<SegmentationProperties>, _ scalars: Span<UInt32>, _ options: LineBreakOptions, _ out: inout [TextBoundary]
    ) {
        let n = p.count
        out[n].formUnion([.line, .mandatoryLine])
        var units: [Unit] = []
        units.reserveCapacity(n)
        for i in 0..<n {
            var kind = p[i].lineBreak
            if scalars[i] < 0x7F, kind == .al || kind == .sp, options.wordBreak == .normal, i == 0 || p[i &- 1].lineBreak != .zwj {
                units.append(Unit(index: Int32(truncatingIfNeeded: i), kind: kind, flags: 0))
                continue
            }
            var flags: UInt8 = p[i].isEastAsian ? Unit.eastAsian : 0
            if i > 0 && p[i &- 1].lineBreak == .zwj { flags |= Unit.afterZWJ }
            switch kind {
            case .cm, .zwj:
                // LB9 folds into the base; LB10 makes strays alphabetic.
                if let last = units.last {
                    switch last.kind {
                    case .bk, .cr, .lf, .nl, .sp, .zw: break
                    default: continue
                    }
                }
                kind = .al; flags &= Unit.afterZWJ
            case .sa: kind = .al
            case .cj: kind = options.strictness == .strict ? .ns : .id
            case .qu:
                switch ShapingProperties(scalars[i]).generalCategory {
                case .initialPunctuation: flags |= Unit.initial
                case .finalPunctuation: flags |= Unit.final
                default: break
                }
            default: break
            }
            switch options.wordBreak {
            case .normal: break
            case .breakAll: if kind == .al || kind == .hl || kind == .nu { kind = .id }
            case .keepAll:
                switch kind { case .id, .h2, .h3, .jl, .jv, .jt, .ai: kind = .al; default: break }
            }
            if scalars[i] == 0x25CC { flags |= Unit.dottedCircle }
            if p[i].isExtendedPictographic && ShapingProperties(scalars[i]).generalCategory == .unassigned {
                flags |= Unit.unassignedPictograph
            }
            units.append(Unit(index: Int32(i), kind: kind, flags: flags))
        }

        applyLineRules(units.span, &out)
    }

    private static func applyLineRules(_ u: Span<Unit>, _ all: inout [TextBoundary]) {
        var out = all.mutableSpan
        let m = u.count
        @inline(__always) func isAL(_ k: LineBreakClass) -> Bool { k == .al || k == .hl }
        @inline(__always) func isHyphen(_ k: LineBreakClass) -> Bool { k == .hy || k == .hh }
        @inline(__always) func isIdeographic(_ k: LineBreakClass) -> Bool { k == .id || k == .eb || k == .em }
        @inline(__always) func isHangul(_ k: LineBreakClass) -> Bool {
            k == .jl || k == .jv || k == .jt || k == .h2 || k == .h3
        }
        /// LB15b: what may follow a closing quotation mark for it to bind left.
        func closesQuotation(_ j: Int) -> Bool {
            guard j < m else { return true }
            switch u[j].kind {
            case .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy, .bk, .cr, .lf, .nl, .zw: return true
            default: return false
            }
        }
        /// LB15a: what may precede an opening quotation mark for it to bind right across spaces.
        func opensQuotation(_ j: Int) -> Bool {
            guard j > 0 else { return true }
            switch u[j &- 1].kind {
            case .bk, .cr, .lf, .nl, .op, .qu, .gl, .sp, .zw: return true
            default: return false
            }
        }

        // `base` is the last unit that is not a space; it differs from i-1 when spaces intervene.
        var base = 0
        var oddRegional = u[0].kind == .ri
        // LB25: 0 outside a number, 1 after NU (SY|IS)*, 2 after the closing punctuation that follows.
        var number: UInt8 = u[0].kind == .nu ? 1 : 0
        for i in 1..<max(m, 1) {
            let a = u[i &- 1], b = u[i], x = a.kind, y = b.kind
            // The usual cases: inside a word, after it, and at the start of the next.
            if b.flags == 0, x == .al || x == .sp {
                if y == .sp { number = 0; oddRegional = false; continue }
                if y == .al, x == .al || u[base].kind == .al {
                    if x == .sp { out[Int(b.index)].insert(.line) }
                    number = 0; oddRegional = false; base = i
                    continue
                }
            }
            let spaced = x == .sp
            let z = u[base].kind
            var hard = false
            let join: Bool
            rules: do {
                switch x { // LB4, LB5
                case .bk, .lf, .nl: hard = true; join = false; break rules
                case .cr: hard = y != .lf; join = !hard; break rules
                default: break
                }
                switch y { // LB6, LB7
                case .bk, .cr, .lf, .nl, .sp, .zw: join = true; break rules
                default: break
                }
                if x == .zw || spaced && z == .zw { join = false; break rules } // LB8
                if b.has(Unit.afterZWJ) { join = true; break rules } // LB8a
                if x == .wj || y == .wj || x == .gl { join = true; break rules } // LB11, LB12
                if y == .gl && !spaced && !isHyphen(x) { join = true; break rules } // LB12a
                if y == .cl || y == .cp || y == .ex || y == .sy { join = true; break rules } // LB13
                if z == .op { join = true; break rules } // LB14
                if u[base].has(Unit.initial) && opensQuotation(base) { join = true; break rules } // LB15a
                if b.has(Unit.final) && closesQuotation(i &+ 1) { join = true; break rules } // LB15b
                if y == .is { // LB15c, LB15d
                    join = !(spaced && i &+ 1 < m && u[i &+ 1].kind == .nu); break rules
                }
                if y == .ns && (z == .cl || z == .cp) { join = true; break rules } // LB16
                if y == .b2 && z == .b2 { join = true; break rules } // LB17
                if spaced { join = false; break rules } // LB18
                if y == .qu { // LB19, LB19a
                    if !b.has(Unit.initial) || !a.has(Unit.eastAsian) || i &+ 1 >= m || !u[i &+ 1].has(Unit.eastAsian) {
                        join = true; break rules
                    }
                }
                if x == .qu {
                    if !a.has(Unit.final) || !b.has(Unit.eastAsian) || i < 2 || !u[i &- 2].has(Unit.eastAsian) {
                        join = true; break rules
                    }
                }
                if x == .cb || y == .cb { join = false; break rules } // LB20
                if isHyphen(x) && isAL(y) { // LB20a
                    let initial: Bool = if i < 2 { true } else {
                        switch u[i &- 2].kind { case .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl: true; default: false }
                    }
                    if initial { join = true; break rules }
                }
                if y == .ba || y == .hh || y == .hy || x == .bb { join = true; break rules } // LB21
                // Small kana and other nonstarters may start a line under loose rules.
                if y == .ns { join = true; break rules }
                if isHyphen(x) && y != .hl && i >= 2 && u[i &- 2].kind == .hl { join = true; break rules } // LB21a
                if x == .sy && y == .hl { join = true; break rules } // LB21b
                if y == .in { join = true; break rules } // LB22
                if isAL(x) && y == .nu || x == .nu && isAL(y) { join = true; break rules } // LB23
                if x == .pr && isIdeographic(y) || isIdeographic(x) && y == .po { join = true; break rules } // LB23a
                if (x == .pr || x == .po) && isAL(y) || isAL(x) && (y == .pr || y == .po) { join = true; break rules } // LB24
                if number != 0 && (y == .po || y == .pr) { join = true; break rules } // LB25
                if x == .po || x == .pr {
                    if y == .nu { join = true; break rules }
                    if y == .op && i &+ 1 < m {
                        let next = u[i &+ 1].kind
                        if next == .nu || next == .is && i &+ 2 < m && u[i &+ 2].kind == .nu { join = true; break rules }
                    }
                }
                if y == .nu && (x == .hy || x == .is || number == 1) { join = true; break rules }
                if x == .jl && (y == .jl || y == .jv || y == .h2 || y == .h3) { join = true; break rules } // LB26
                if (x == .jv || x == .h2) && (y == .jv || y == .jt) { join = true; break rules }
                if (x == .jt || x == .h3) && y == .jt { join = true; break rules }
                if isHangul(x) && y == .po || x == .pr && isHangul(y) { join = true; break rules } // LB27
                if isAL(x) && isAL(y) { join = true; break rules } // LB28
                if x == .ap && b.isAksara { join = true; break rules } // LB28a
                if a.isAksara && (y == .vf || y == .vi) { join = true; break rules }
                if x == .vi && (y == .ak || b.has(Unit.dottedCircle)) && i >= 2 && u[i &- 2].isAksara { join = true; break rules }
                if a.isAksara && b.isAksara && i &+ 1 < m && u[i &+ 1].kind == .vf { join = true; break rules }
                if x == .is && isAL(y) { join = true; break rules } // LB29
                if (isAL(x) || x == .nu) && y == .op && !b.has(Unit.eastAsian) { join = true; break rules } // LB30
                if x == .cp && !a.has(Unit.eastAsian) && (isAL(y) || y == .nu) { join = true; break rules }
                if x == .ri && y == .ri { join = oddRegional; break rules } // LB30a
                if y == .em && (x == .eb || a.has(Unit.unassignedPictograph)) { join = true; break rules } // LB30b
                join = false // LB31
            }
            if !join { out[Int(b.index)].insert(hard ? [.line, .mandatoryLine] : .line) }

            oddRegional = y == .ri && !(x == .ri && oddRegional)
            switch y {
            case .nu: number = 1
            case .sy, .is: if number != 1 { number = 0 }
            case .cl, .cp: number = number == 1 ? 2 : 0
            default: number = 0
            }
            if y != .sp { base = i }
        }
    }
}
