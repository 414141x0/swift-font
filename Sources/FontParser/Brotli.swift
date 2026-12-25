// FontParser/Brotli.swift

import FontCore

/// Brotli (RFC 7932), which WOFF 2 is packed with.
public enum Brotli {
    package static let blockLengths: InlineArray<26, (Int, Int)> = [
        (1, 2), (5, 2), (9, 2), (13, 2), (17, 3), (25, 3), (33, 3), (41, 3), (49, 4), (65, 4), (81, 4), (97, 4), (113, 5), (145, 5), (177, 5), (209, 5),
        (241, 6), (305, 6), (369, 7), (497, 8), (753, 9), (1265, 10), (2289, 11), (4337, 12), (8433, 13), (16625, 24),
    ]
    package static let insertLengths: InlineArray<24, (Int, Int)> = [
        (0, 0), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0), (6, 1), (8, 1), (10, 2), (14, 2), (18, 3), (26, 3),
        (34, 4), (50, 4), (66, 5), (98, 5), (130, 6), (194, 7), (322, 8), (578, 9), (1090, 10), (2114, 12), (6210, 14), (22594, 24),
    ]
    package static let copyLengths: InlineArray<24, (Int, Int)> = [
        (2, 0), (3, 0), (4, 0), (5, 0), (6, 0), (7, 0), (8, 0), (9, 0), (10, 1), (12, 1), (14, 2), (18, 2),
        (22, 3), (30, 3), (38, 4), (54, 4), (70, 5), (102, 5), (134, 6), (198, 7), (326, 8), (582, 9), (1094, 10), (2118, 24),
    ]
    /// For each mode, what the last byte and the one before it add to the context of the next.
    package static let contexts: [UInt8] = {
        func kind(_ b: Int) -> Int { b == 0 ? 0 : b < 16 ? 1 : b < 64 ? 2 : b < 128 ? 3 : b < 192 ? 4 : b < 240 ? 5 : b < 255 ? 6 : 7 }
        // What comes after spaces, letters, digits and each kind of punctuation.
        let marks: [UInt8] = [8, 12, 16, 12, 12, 20, 12, 16, 24, 28, 12, 12, 32, 12, 36, 12, 44, 44, 44, 44, 44, 44, 44, 44, 44, 44, 32, 32, 24, 40, 28, 12, 12]
        func last(_ b: Int) -> Int {
            switch b {
            case 9, 10, 13: return 4
            case 0..<32, 127: return 0
            case 32...64: return Int(marks[b &- 32])
            case 91, 123: return 24
            case 93, 125: return 28
            case 92, 94...96, 124, 126: return 12
            case 65...126:
                let isVowel = "aeiou".utf8.contains(UInt8(b | 32))
                return (b < 96 ? 48 : 56) &+ (isVowel ? 0 : 4)
            default: return (b < 192 ? 0 : 2) | b & 1
            }
        }
        func before(_ b: Int) -> Int {
            switch b {
            case 48...57, 65...90: 2
            case 97...122: 3
            case 33...126: 1
            case 224...: 2
            default: 0
            }
        }
        let modes: [((Int) -> Int, (Int) -> Int)] = [({ $0 & 63 }, { _ in 0 }), ({ $0 &>> 2 }, { _ in 0 }), (last, before), ({ kind($0) &<< 3 }, kind)]
        return modes.flatMap { m in (0..<256).map { UInt8(m.0($0)) } + (0..<256).map { UInt8(m.1($0)) } }
    }()

    /// Literals, commands and distances are each split into blocks of several kinds, with codes of their own.
    private struct Blocks {
        var kinds = 1, now = 0, left = Int.max
        private var before = 1, code = 0

        init(_ b: inout BitSource, _ codes: inout PrefixCodes) throws(FontError) {
            kinds = Brotli.count(&b)
            guard kinds > 1 else { return }
            code = codes.count
            try Brotli.readCode(&b, kinds &+ 2, &codes); try Brotli.readCode(&b, 26, &codes)
            left = try length(&b, codes)
        }
        private func length(_ b: inout BitSource, _ codes: borrowing PrefixCodes) throws(FontError) -> Int {
            let s = codes.next(code &+ 1, &b)
            guard s >= 0 else { throw .decompressionFailed }
            return Brotli.blockLengths[s].0 &+ b.take(Brotli.blockLengths[s].1)
        }
        mutating func advance(_ b: inout BitSource, _ codes: borrowing PrefixCodes) throws(FontError) {
            let s = codes.next(code, &b), kind = s == 0 ? before : s == 1 ? (now &+ 1) % kinds : s &- 2
            guard 0..<kinds ~= kind else { throw .decompressionFailed }
            before = now; now = kind
            left = try length(&b, codes)
        }
    }

    /// `size` is how much is expected to come out, if that is known.
    public static func decompress(_ input: Span<UInt8>, expecting size: Int = 0, limit: Int = .max) throws(FontError) -> [UInt8] {
        let none: [UInt8] = []
        return try decompress(input, after: none.span, expecting: size, limit: limit)
    }

    /// For data that was compressed as if it came after `dictionary`, as differences between files are.
    public static func decompress(_ input: Span<UInt8>, after dictionary: Span<UInt8>, expecting size: Int = 0, limit: Int = .max) throws(FontError) -> [UInt8] {
        var b = BitSource(input.bytes), codes = PrefixCodes(), isLast = false
        var out = [UInt8](repeating: 0, count: max(0, min(size, 1 &<< 26)) &+ 64), n = 0
        var recent: InlineArray<4, Int> = [4, 11, 15, 16]
        var window = 16
        if b.take(1) == 1 {
            let large = b.take(3)
            if large > 0 { window = 17 &+ large } else { let small = b.take(3); window = small == 0 ? 17 : 8 &+ small }
        }
        while !isLast {
            isLast = b.take(1) == 1
            if isLast, b.take(1) == 1 { break }
            let size = b.take(2)
            if size == 3 {
                // Something for others to read.
                guard b.take(1) == 0 else { throw .decompressionFailed }
                let bytes = b.take(2), count = bytes == 0 ? 0 : b.take(bytes &* 8) &+ 1
                b.drop(b.count & 7)
                for _ in 0..<count where !b.isShort { _ = b.take(8) }
            } else {
                let end = n &+ b.take(16 &+ size &* 4) &+ 1, isPlain = !isLast && b.take(1) == 1
                guard !b.isShort, end <= limit else { throw .decompressionFailed }
                if out.count < end &+ 64 { out.append(contentsOf: repeatElement(0, count: end &+ 64 &- out.count)) }
                var span = out.mutableSpan, place = span.mutableBytes
                if isPlain {
                    b.drop(b.count & 7)
                    guard b.copy(end &- n, to: &place, at: n) else { throw .decompressionFailed }
                    n = end
                } else { try block(&b, &codes, &place, &n, end, &recent, window: 1 &<< window &- 16, dictionary) }
            }
            guard !b.isShort else { throw .decompressionFailed }
        }
        out.removeLast(out.count &- n)
        return out
    }

    private static func block(_ b: inout BitSource, _ codes: inout PrefixCodes, _ out: inout MutableRawSpan, _ n: inout Int, _ end: Int, _ recent: inout InlineArray<4, Int>, window: Int, _ dictionary: Span<UInt8>) throws(FontError) {
        codes.removeAll()
        var literals = try Blocks(&b, &codes), commands = try Blocks(&b, &codes), distances = try Blocks(&b, &codes)
        let postfix = b.take(2), direct = b.take(4) &<< postfix
        var modes: [Int] = []
        for _ in 0..<literals.kinds { modes.append(b.take(2) &<< 9) }
        let literalTrees = count(&b), literalMap = try contextMap(&b, literals.kinds &* 64, trees: literalTrees)
        let distanceTrees = count(&b), distanceMap = try contextMap(&b, distances.kinds &* 4, trees: distanceTrees)
        let firstLiteral = codes.count, firstCommand = firstLiteral &+ literalTrees, firstDistance = firstCommand &+ commands.kinds
        for _ in 0..<literalTrees { try readCode(&b, 256, &codes) }
        for _ in 0..<commands.kinds { try readCode(&b, 704, &codes) }
        for _ in 0..<distanceTrees { try readCode(&b, 16 &+ direct &+ 48 &<< postfix, &codes) }

        let contexts = Self.contexts.span, literalCodes = literalMap.span, distanceCodes = distanceMap.span
        var mode = modes[0], map = 0
        while n < end {
            if commands.left == 0 { try commands.advance(&b, codes) }
            commands.left &-= 1
            let command = codes.next(firstCommand &+ commands.now, &b)
            guard command >= 0, !b.isShort else { throw .decompressionFailed }
            let cell: InlineArray<11, (Int, Int)> = [(0, 0), (0, 8), (0, 0), (0, 8), (8, 0), (8, 8), (0, 16), (16, 0), (8, 16), (16, 8), (16, 16)]
            let (insertFrom, copyFrom) = cell[command &>> 6]
            let insert = insertLengths[insertFrom &+ command &>> 3 & 7], copy = copyLengths[copyFrom &+ command & 7]
            let insertCount = insert.0 &+ b.take(insert.1), length = copy.0 &+ b.take(copy.1)

            guard insertCount <= end &- n else { throw .decompressionFailed }
            var last = n > 0 ? Int(out.bytes.load(fromByteOffset: n &- 1, as: UInt8.self)) : 0
            var before = n > 1 ? Int(out.bytes.load(fromByteOffset: n &- 2, as: UInt8.self)) : 0
            for i in n..<n &+ insertCount {
                if literals.left == 0 { try literals.advance(&b, codes); mode = modes[literals.now]; map = literals.now &* 64 }
                literals.left &-= 1
                let context = Int(contexts[mode &+ last] | contexts[mode &+ 256 &+ before])
                let s = codes.next(firstLiteral &+ Int(literalCodes[map &+ context]), &b)
                guard s >= 0 else { throw .decompressionFailed }
                out.storeBytes(of: UInt8(truncatingIfNeeded: s), toByteOffset: i, as: UInt8.self)
                before = last; last = s & 255
            }
            n &+= insertCount
            if n == end { break }

            var distance = recent[0], symbol = 0
            if command >= 128 {
                if distances.left == 0 { try distances.advance(&b, codes) }
                distances.left &-= 1
                symbol = codes.next(firstDistance &+ Int(distanceCodes[distances.now &* 4 &+ min(length &- 2, 3)]), &b)
                switch symbol {
                case 0..<4: distance = recent[symbol]
                case 4..<16:
                    // -1, 1, -2, 2, -3 or 3 from one of the last two.
                    let k = (symbol &- 4) % 6, by = k &>> 1 &+ 1
                    distance = recent[symbol < 10 ? 0 : 1] &+ (k & 1 == 0 ? -by : by)
                case 16..<16 &+ direct: distance = symbol &- 15
                case 16...:
                    let s = symbol &- direct &- 16, bits = 1 &+ s &>> (postfix &+ 1), low = s & (1 &<< postfix &- 1)
                    distance = (((2 &+ s &>> postfix & 1) &<< bits &- 4 &+ b.take(bits)) &<< postfix) &+ low &+ direct &+ 1
                default: throw .decompressionFailed
                }
            }
            let reach = min(n, window)
            guard distance > 0 else { throw .decompressionFailed }
            if symbol != 0, distance <= reach &+ dictionary.count { recent = [distance, recent[0], recent[1], recent[2]] }
            if distance <= reach {
                guard length <= end &- n else { throw .decompressionFailed }
                out.repeatBytes(length, from: distance, at: n)
                n &+= length
            } else if distance &- reach <= dictionary.count {
                let from = dictionary.count &- (distance &- reach)
                guard length <= dictionary.count &- from, length <= end &- n else { throw .decompressionFailed }
                for i in from..<from &+ length { out.storeBytes(of: dictionary[i], toByteOffset: n, as: UInt8.self); n &+= 1 }
            } else {
                guard let word = BrotliWords.word(length, distance &- reach &- dictionary.count &- 1), word.count <= end &- n else { throw .decompressionFailed }
                for v in word { out.storeBytes(of: v, toByteOffset: n, as: UInt8.self); n &+= 1 }
            }
        }
    }

    /// From 1 to 256.
    private static func count(_ b: inout BitSource) -> Int {
        guard b.take(1) == 1 else { return 1 }
        let bits = b.take(3)
        return 1 &<< bits &+ b.take(bits) &+ 1
    }

    /// Which code goes with each context.
    private static func contextMap(_ b: inout BitSource, _ size: Int, trees: Int) throws(FontError) -> [UInt8] {
        guard trees > 1 else { return [UInt8](repeating: 0, count: size) }
        let longest = b.take(1) == 1 ? b.take(4) &+ 1 : 0
        var code = PrefixCodes(), map: [UInt8] = []
        map.reserveCapacity(size)
        try readCode(&b, trees &+ longest, &code)
        while map.count < size {
            let s = code.next(0, &b)
            guard s >= 0, !b.isShort else { throw .decompressionFailed }
            if s == 0 || s > longest { map.append(UInt8(s == 0 ? 0 : s &- longest)); continue }
            let run = 1 &<< s &+ b.take(s)
            guard run <= size &- map.count else { throw .decompressionFailed }
            map.append(contentsOf: repeatElement(0, count: run))
        }
        if b.take(1) == 1 {
            // Numbers say how long ago a code was used last.
            var order = [UInt8](0...255)
            for i in map.indices { let k = Int(map[i]), v = order.remove(at: k); order.insert(v, at: 0); map[i] = v }
        }
        return map
    }

    private static func readCode(_ b: inout BitSource, _ alphabet: Int, _ codes: inout PrefixCodes) throws(FontError) {
        var lengths = [UInt8](repeating: 0, count: alphabet), i = 0
        let skipped = b.take(2)
        if skipped == 1 {
            let n = b.take(2) &+ 1, bits = Int.bitWidth &- (alphabet &- 1).leadingZeroBitCount
            var symbols: InlineArray<4, Int> = .init(repeating: 0)
            for k in 0..<n {
                symbols[k] = b.take(bits)
                guard symbols[k] < alphabet else { throw .decompressionFailed }
            }
            if n == 1 { codes.add(only: symbols[0]); return }
            let sizes: InlineArray<4, UInt8> = n == 2 ? [1, 1, 0, 0] : n == 3 ? [1, 2, 2, 0] : b.take(1) == 0 ? [2, 2, 2, 2] : [1, 2, 3, 3]
            for k in 0..<n { lengths[symbols[k]] = sizes[k] }
        } else {
            let order: InlineArray<18, Int> = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15]
            let size: InlineArray<16, (UInt8, Int)> = [
                (0, 2), (4, 2), (3, 2), (2, 3), (0, 2), (4, 2), (3, 2), (1, 4), (0, 2), (4, 2), (3, 2), (2, 3), (0, 2), (4, 2), (3, 2), (5, 4),
            ]
            var small = PrefixCodes(), sizes = [UInt8](repeating: 0, count: 18), space = 32, used = 0, only = 0
            for k in skipped..<18 where space > 0 {
                if b.count < 4 { b.fill() }
                let (l, bits) = size[Int(b.bits & 15)]
                b.drop(bits)
                if l > 0 { sizes[order[k]] = l; space &-= 32 &>> Int(l); used &+= 1; only = order[k] }
            }
            guard space == 0 || used == 1 else { throw .decompressionFailed }
            if used == 1 { small.add(only: only) } else if !small.add(sizes[...]) { throw .decompressionFailed }

            // A length of 16 repeats the last one that isn't 0, 17 repeats 0, and several of them count together.
            var last: UInt8 = 8, repeated = 0, count = 0
            space = 32768
            while i < alphabet, space > 0 {
                let s = small.next(0, &b)
                guard s >= 0, !b.isShort else { throw .decompressionFailed }
                if s < 16 {
                    lengths[i] = UInt8(s); i &+= 1; count = 0
                    if s > 0 { last = UInt8(s); space &-= 32768 &>> s }
                    continue
                }
                if repeated != s { count = 0; repeated = s }
                let bits = s &- 14, old = count
                count = (count > 0 ? (count &- 2) &<< bits : 0) &+ b.take(bits) &+ 3
                guard i &+ count &- old <= alphabet else { throw .decompressionFailed }
                for _ in old..<count { lengths[i] = s == 16 ? last : 0; i &+= 1 }
                if s == 16 { space &-= (count &- old) &* (32768 &>> Int(last)) }
            }
            guard space == 0 else { throw .decompressionFailed }
        }
        guard codes.add(lengths[...]) else { throw .decompressionFailed }
    }
}
