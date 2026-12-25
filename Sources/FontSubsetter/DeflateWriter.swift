// FontSubsetter/DeflateWriter.swift

import FontCore
import FontParser

/// Packs bytes as WOFF, PNG and PDF files have them. `Inflate` unpacks them again.
public enum Deflate {
    /// With the wrapper of zlib (RFC 1950).
    public static func zlib(_ input: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0xDA], a = 1, b = 0
        out += raw(input)
        // Sums of 5552 bytes are small enough to be reduced only then.
        for i in stride(from: 0, to: input.count, by: 5552) {
            for v in input[i..<min(i &+ 5552, input.count)] { a &+= Int(v); b &+= a }
            a %= 65521; b %= 65521
        }
        out.put16(b); out.put16(a)
        return out
    }

    /// Without any wrapper (RFC 1951).
    public static func raw(_ input: [UInt8]) -> [UInt8] {
        var out = BitSink(), at = 0
        // An empty block with the usual codes.
        if input.isEmpty { out.put(3, 3); out.put(0, 7); return out.finish() }
        var finder = MatchFinder(input, start: 0, shortest: 3, longest: 258, farthest: 1 &<< 15, isCut: true), parser = Parser(input)
        while at < input.count {
            let end = min(at &+ 1 &<< 19, input.count), matches = finder.matches(at..<end)
            var blocks = [Block(range: at..<end, steps: parser.parse(at..<end, matches, from: at, Prices(input[at..<end])))]
            // What a block is like is only known once it is there, and then other steps may be cheaper.
            for _ in 0..<2 {
                blocks = Block.split(blocks.flatMap { $0.steps }, from: at, input)
                for i in blocks.indices { blocks[i].steps = parser.parse(blocks[i].range, matches, from: at, Prices(Counts(blocks[i].steps[...], input, blocks[i].range.lowerBound))) }
            }
            for (i, b) in blocks.enumerated() { b.write(input, isLast: end == input.count && i == blocks.count &- 1, &out) }
            at = end
        }
        return out.finish()
    }

    /// A byte as it is if `length` is 1, or a repeat.
    private struct Step: BitwiseCopyable { var length: UInt16, distance: UInt16 }

    /// The symbols for a length and for a distance less one, each with how many bits follow. Those are the lowest bits of the number.
    @inline(__always) private static func lengthCode(_ n: Int) -> (symbol: Int, bits: Int) {
        if n == 258 { return (285, 0) }
        let v = n &- 3, bits = max(0, 61 &- v.leadingZeroBitCount)
        return v < 4 ? (257 &+ v, 0) : (261 &+ bits &* 4 &+ (v &>> bits) & 3, bits)
    }
    @inline(__always) private static func distanceCode(_ v: Int) -> (symbol: Int, bits: Int) {
        if v < 4 { return (v, 0) }
        let bits = 62 &- v.leadingZeroBitCount
        return (2 &+ bits &* 2 &+ (v &>> bits) & 1, bits)
    }

    /// How often each symbol comes up.
    private struct Counts {
        var literals = [Int32](repeating: 0, count: 286), distances = [Int32](repeating: 0, count: 30)
        init() {}
        init(_ steps: ArraySlice<Step>, _ text: [UInt8], _ start: Int) {
            var at = start
            for s in steps {
                if s.length == 1 { literals[Int(text[at])] &+= 1 } else { literals[Deflate.lengthCode(Int(s.length)).symbol] &+= 1; distances[Deflate.distanceCode(Int(s.distance)).symbol] &+= 1 }
                at &+= Int(s.length)
            }
        }
        static func + (a: Counts, b: Counts) -> Counts {
            var out = a
            for i in out.literals.indices { out.literals[i] &+= b.literals[i] }
            for i in out.distances.indices { out.distances[i] &+= b.distances[i] }
            return out
        }
        /// About how many bits it takes to write all symbols and to say what their codes are.
        var price: Float {
            var bits: Float = 60
            for list in [literals, distances] {
                var total: Int32 = 0, sum: Float = 0
                for c in list where c > 0 { total &+= c; sum -= Float(c) * FloatMath.log2(Float(c)); bits += 4 }
                if total > 0 { bits += sum + Float(total) * FloatMath.log2(Float(total)) }
            }
            return bits
        }
    }

    /// What each symbol costs, in bits.
    private struct Prices {
        var literals: [Float], lengths = [Float](repeating: 0, count: 259), distances: [Float]
        /// Before anything is known but the bytes themselves.
        init(_ bytes: ArraySlice<UInt8>) {
            var counts = [Int](repeating: 0, count: 256)
            for b in bytes { counts[Int(b)] &+= 1 }
            literals = BrotliPrices.prices(counts)
            distances = (0..<30).map { 4.5 + Float(max(0, $0 / 2 - 1)) }
            for n in 3...258 { let c = Deflate.lengthCode(n); lengths[n] = 5 + Float(c.symbol - 257) / 6 + Float(c.bits) }
        }
        init(_ c: Counts) {
            literals = BrotliPrices.prices(c.literals.map { Int($0) }); distances = BrotliPrices.prices(c.distances.map { Int($0) })
            for i in distances.indices { distances[i] += Float(max(0, i / 2 - 1)) }
            for n in 3...258 { let c = Deflate.lengthCode(n); lengths[n] = literals[c.symbol] + Float(c.bits) }
        }
    }

    /// Finds the cheapest steps through a text.
    private struct Parser {
        private let text: [UInt8]
        init(_ text: [UInt8]) { self.text = text }

        /// `matches` are those from `first` on.
        func parse(_ range: Range<Int>, _ matches: MatchFinder.Matches, from first: Int, _ prices: Prices) -> [Step] {
            let n = range.count
            var best = [Float](repeating: .infinity, count: n &+ 1), steps = [Step](repeating: Step(length: 1, distance: 0), count: n &+ 1), i = 0
            best[0] = 0
            while i < n {
                let p = range.lowerBound &+ i, now = best[i], next = now + prices.literals[Int(text[p])]
                if next < best[i &+ 1] { best[i &+ 1] = next; steps[i &+ 1] = Step(length: 1, distance: 0) }
                var low = 3
                let to = Int(matches.first[p &- first &+ 1])
                for m in Int(matches.first[p &- first])..<to {
                    let high = min(Int(matches.lengths[m]), n &- i), d = Int(matches.distances[m]) &- 1
                    if high < low { break }
                    let price = now + prices.distances[Deflate.distanceCode(d).symbol], distance = UInt16(truncatingIfNeeded: d)
                    // Something very long is taken as it is.
                    if high >= 192 { low = high }
                    for l in low...high where price + prices.lengths[l] < best[i &+ l] { best[i &+ l] = price + prices.lengths[l]; steps[i &+ l] = Step(length: UInt16(truncatingIfNeeded: l), distance: distance) }
                    low = high &+ 1
                }
                i &+= low > 192 ? low &- 1 : 1
            }
            var out: [Step] = [], at = n
            while at > 0 { out.append(steps[at]); at &-= Int(steps[at].length) }
            out.reverse()
            return out
        }
    }

    /// Steps that share their codes.
    private struct Block {
        var range: Range<Int>, steps: [Step]

        /// Cuts steps where they change their nature.
        static func split(_ steps: [Step], from start: Int, _ text: [UInt8]) -> [Block] {
            var parts: [(steps: Range<Int>, range: Range<Int>, counts: Counts, price: Float)] = [], at = start
            for i in stride(from: 0, to: steps.count, by: 2048) {
                let own = i..<min(i &+ 2048, steps.count), counts = Counts(steps[own], text, at), size = steps[own].reduce(0) { $0 &+ Int($1.length) }
                parts.append((own, at..<at &+ size, counts, counts.price)); at &+= size
            }
            // Neighbours that have the most in common are joined first.
            func gain(_ i: Int) -> Float { parts[i].price + parts[i &+ 1].price - (parts[i].counts + parts[i &+ 1].counts).price }
            var gains = parts.indices.dropLast().map(gain)
            while let i = gains.indices.max(by: { gains[$0] < gains[$1] }), gains[i] > 0 {
                let counts = parts[i].counts + parts[i &+ 1].counts
                parts[i] = (parts[i].steps.lowerBound..<parts[i &+ 1].steps.upperBound, parts[i].range.lowerBound..<parts[i &+ 1].range.upperBound, counts, counts.price)
                parts.remove(at: i &+ 1); gains.remove(at: i)
                if i > 0 { gains[i &- 1] = gain(i &- 1) }
                if i < gains.count { gains[i] = gain(i) }
            }
            return parts.map { Block(range: $0.range, steps: Array(steps[$0.steps])) }
        }

        func write(_ text: [UInt8], isLast: Bool, _ out: inout BitSink) {
            var counts = Counts(steps[...], text, range.lowerBound)
            counts.literals[256] = 1
            // The codes that need no words.
            var usual = out
            usual.put(isLast ? 3 : 2, 3)
            write(text, PrefixCode(lengths: [UInt8](repeating: 8, count: 144) + [UInt8](repeating: 9, count: 112) + [UInt8](repeating: 7, count: 24) + [UInt8](repeating: 8, count: 8)), PrefixCode(lengths: [UInt8](repeating: 5, count: 32)), &usual)
            // Some readers want two distances at least.
            for i in 0..<2 where counts.distances.count(where: { $0 > 0 }) < 2 { counts.distances[i] = max(1, counts.distances[i]) }
            let literals = PrefixCode(counts.literals), distances = PrefixCode(counts.distances)
            var own = out
            own.put(isLast ? 5 : 4, 3)
            Self.write(literals.lengths, distances.lengths, &own)
            write(text, literals, distances, &own)
            let best = own.count < usual.count ? own : usual
            if best.count &- out.count < (range.count &+ 5 &* (range.count / 65535 &+ 1)) &* 8 { out = best; return }
            // Nothing helps.
            var at = range.lowerBound
            while at < range.upperBound {
                let n = min(65535, range.upperBound &- at)
                out.put(isLast && at &+ n == range.upperBound ? 1 : 0, 3); out.align()
                out.put(n, 16); out.put(n ^ 0xFFFF, 16)
                out.append(text[at..<at &+ n])
                at &+= n
            }
        }

        private func write(_ text: [UInt8], _ literals: PrefixCode, _ distances: PrefixCode, _ out: inout BitSink) {
            var at = range.lowerBound
            for s in steps {
                if s.length == 1 { literals.put(Int(text[at]), &out) } else {
                    let l = Deflate.lengthCode(Int(s.length)), d = Deflate.distanceCode(Int(s.distance))
                    literals.put(l.symbol, &out); out.put((Int(s.length) &- 3) & (1 &<< l.bits &- 1), l.bits)
                    distances.put(d.symbol, &out); out.put(Int(s.distance) & (1 &<< d.bits &- 1), d.bits)
                }
                at &+= Int(s.length)
            }
            literals.put(256, &out)
        }

        /// The lengths of both codes, which are packed themselves: 16 repeats the last one, and 17 and 18 repeat 0.
        private static func write(_ literals: [UInt8], _ distances: [UInt8], _ out: inout BitSink) {
            let l = max(257, literals.lastIndex { $0 > 0 }! &+ 1), d = distances.lastIndex { $0 > 0 }! &+ 1, all = literals[..<l] + distances[..<d]
            var tokens: [(symbol: Int, extra: Int, bits: Int)] = [], i = 0
            while i < all.count {
                let v = Int(all[i])
                var n = 1
                while i &+ n < all.count, all[i &+ n] == all[i] { n &+= 1 }
                i &+= n
                if v != 0 { tokens.append((v, 0, 0)); n &-= 1 }
                while n >= 3 {
                    let k = min(n, v != 0 ? 6 : 138)
                    tokens.append(v != 0 ? (16, k &- 3, 2) : k < 11 ? (17, k &- 3, 3) : (18, k &- 11, 7))
                    n &-= k
                }
                for _ in 0..<n { tokens.append((v, 0, 0)) }
            }
            var counts = [Int32](repeating: 0, count: 19)
            for t in tokens { counts[t.symbol] &+= 1 }
            let code = PrefixCode(counts, limit: 7)
            var last = 19
            while last > 4, code.lengths[Inflate.order[last &- 1]] == 0 { last &-= 1 }
            out.put(l &- 257, 5); out.put(d &- 1, 5); out.put(last &- 4, 4)
            for k in 0..<last { out.put(Int(code.lengths[Inflate.order[k]]), 3) }
            for t in tokens { code.put(t.symbol, &out); out.put(t.extra, t.bits) }
        }
    }
}
