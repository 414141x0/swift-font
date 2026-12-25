// FontSubsetter/BrotliParse.swift
// Finds what a text repeats, and the cheapest way to say so.

import FontCore
import FontParser

/// Some bytes as they are, and then some that were there before.
struct BrotliCommand: BitwiseCopyable {
    var insert: Int32, copy: Int32, distance: Int32
    /// 0 to 15 if the distance is one of the last ones or close to it, and else -1.
    var short: Int32

    static func insertCode(_ n: Int) -> Int { n < 6 ? n : n < 130 ? { let b = 62 &- (n &- 2).leadingZeroBitCount; return b &<< 1 &+ (n &- 2) &>> b &+ 2 }() : n < 2114 ? 73 &- (n &- 66).leadingZeroBitCount : n < 6210 ? 21 : n < 22594 ? 22 : 23 }
    static func copyCode(_ n: Int) -> Int { n < 10 ? n &- 2 : n < 134 ? { let b = 62 &- (n &- 6).leadingZeroBitCount; return b &<< 1 &+ (n &- 6) &>> b &+ 4 }() : n < 2118 ? 75 &- (n &- 70).leadingZeroBitCount : 23 }
    /// The symbol for both lengths. The lowest 128 also mean the last distance.
    static func symbol(_ i: Int, _ c: Int, isLast: Bool) -> Int {
        let low = c & 7 | (i & 7) &<< 3
        if isLast, i < 8, c < 16 { return c < 8 ? low : low | 64 }
        let at = 2 &* (c &>> 3 &+ 3 &* (i &>> 3))
        return at &<< 5 &+ 64 &+ (0x520D40 &>> at) & 0xC0 | low
    }
    var symbol: Int { Self.symbol(Self.insertCode(Int(insert)), Self.copyCode(Int(copy)), isLast: short == 0) }

    /// The symbol of a distance that is none of the last ones, and how many bits follow with what.
    static func distanceCode(_ d: Int, postfix p: Int) -> (symbol: Int, bits: Int, extra: Int) {
        let v = 1 &<< (p &+ 2) &+ d &- 1, bucket = 62 &- v.leadingZeroBitCount, low = v & (1 &<< p &- 1), prefix = v &>> bucket & 1, bits = bucket &- p
        return (16 &+ (2 &* (bits &- 1) &+ prefix) &<< p &+ low, bits, (v &- (2 &+ prefix) &<< bucket) &>> p)
    }
}

/// What everything costs, in bits.
struct BrotliPrices {
    /// By context and byte.
    var literals = [Float](repeating: 0, count: 64 &* 256)
    var commands = [Float](repeating: 0, count: 704), distances = [Float](repeating: 0, count: 64)
    var mode = 0

    static func prices(_ counts: [Int]) -> [Float] {
        let total = counts.reduce(0, +), all = FloatMath.log2(Float(max(1, total)))
        return counts.map { $0 == 0 ? all + 2 : max(1, all - FloatMath.log2(Float($0))) }
    }
    /// Before anything is known but the bytes themselves.
    init(_ bytes: ArraySlice<UInt8>) {
        var counts = [Int](repeating: 0, count: 256)
        for b in bytes { counts[Int(b)] &+= 1 }
        let p = Self.prices(counts)
        for c in 0..<64 { for b in 0..<256 { literals[c &* 256 &+ b] = p[b] } }
        for i in 0..<704 { commands[i] = FloatMath.log2(Float(11 &+ i)) }
        for i in 0..<64 { distances[i] = FloatMath.log2(Float(20 &+ i)) }
    }
    /// From what was chosen before.
    init(_ list: ArraySlice<BrotliCommand>, _ text: [UInt8], from start: Int) {
        var l = [Int](repeating: 0, count: 64 &* 256), c = [Int](repeating: 0, count: 704), d = [Int](repeating: 0, count: 64)
        mode = 3
        let table = Brotli.contexts, contexts = table.span
        var at = start
        for x in list {
            for i in at..<at &+ Int(x.insert) { l[Int(contexts[1536 &+ (i > 0 ? Int(text[i &- 1]) : 0)] | contexts[1792 &+ (i > 1 ? Int(text[i &- 2]) : 0)]) &* 256 &+ Int(text[i])] &+= 1 }
            at &+= Int(x.insert &+ x.copy)
            if x.copy == 0 { continue }
            let s = x.symbol
            c[s] &+= 1
            if s >= 128 { d[x.short >= 0 ? Int(x.short) : BrotliCommand.distanceCode(Int(x.distance), postfix: 0).symbol] &+= 1 }
        }
        // Contexts that are rare know little by themselves.
        var all = [Int](repeating: 0, count: 256)
        for i in l.indices { all[i & 255] &+= l[i] }
        let sum = Float(max(1, all.reduce(0, +))), usual = all.map { max(0.25, Float($0)) / sum }
        for k in 0..<64 {
            let total = l[k &* 256 ..< k &* 256 &+ 256].reduce(0, +), n = Float(total) + 30
            for b in 0..<256 { literals[k &* 256 &+ b] = max(0.5, -FloatMath.log2((Float(l[k &* 256 &+ b]) + 30 * usual[b]) / n)) }
        }
        commands = Self.prices(c); distances = Self.prices(d)
    }
}

/// Goes through a text, which may have something before it, and finds the cheapest commands.
struct BrotliParser {
    private let text: [UInt8]
    /// Where the text to be packed starts.
    private let start: Int
    private var finder: MatchFinder
    private(set) var commands: [BrotliCommand] = []
    private static let farthest = 1 &<< 24 &- 16

    init(_ text: [UInt8], start: Int) {
        self.text = text; self.start = start
        finder = MatchFinder(text, start: start, shortest: 4, longest: 1024, farthest: Self.farthest)
        var at = start, literals = start, recent: InlineArray<4, Int> = [4, 11, 15, 16]
        while at < text.count {
            let end = min(at &+ 1 &<< 20, text.count), first = commands.count, state = (literals, recent)
            let matches = finder.matches(at..<end)
            var prices = at == start ? BrotliPrices(text[at..<end]) : BrotliPrices(commands[...], text, from: start)
            for pass in 0..<(at == start ? 3 : 2) {
                if pass > 0 { prices = BrotliPrices(commands[(at == start ? 0 : first)...], text, from: at == start ? start : state.0); commands.removeSubrange(first...) }
                (literals, recent) = state
                parse(at..<end, matches, prices, &literals, &recent)
            }
            at = end
        }
        if literals < text.count { commands.append(BrotliCommand(insert: Int32(text.count &- literals), copy: 0, distance: 0, short: -1)) }
    }

    /// The cheapest way to get to a place that ends with a copy.
    private struct Node: BitwiseCopyable {
        var price = Float.infinity
        var length: Int32 = 0, distance: Int32 = 0, insert: Int32 = 0, short: Int32 = -1
        var recent: InlineArray<4, Int32> = [4, 11, 15, 16]
    }

    private mutating func parse(_ range: Range<Int>, _ matches: MatchFinder.Matches, _ prices: BrotliPrices, _ literals: inout Int, _ recent: inout InlineArray<4, Int>) {
        let n = range.count, base = range.lowerBound, raw = text.span.bytes, table = Brotli.contexts, contexts = table.span
        var nodes = [Node](repeating: Node(), count: n &+ 1), sums = [Float](repeating: 0, count: n &+ 1)
        let literalPrices = prices.literals.span, commandPrices = prices.commands.span, distancePrices = prices.distances.span
        for i in 0..<n {
            let p = base &+ i, a = p > start ? Int(raw.load(fromByteOffset: p &- 1, as: UInt8.self)) : 0, b = p &- 1 > start ? Int(raw.load(fromByteOffset: p &- 2, as: UInt8.self)) : 0
            sums[i &+ 1] = sums[i] + literalPrices[Int(contexts[prices.mode &* 512 &+ a] | contexts[prices.mode &* 512 &+ 256 &+ b]) &* 256 &+ Int(raw.load(fromByteOffset: p, as: UInt8.self))]
        }
        /// Extra bits and codes of short lengths, which come up all the time.
        let copyCodes = (0..<326).map { l in l < 2 ? (0, Float(0)) : (BrotliCommand.copyCode(l), Float(Brotli.copyLengths[BrotliCommand.copyCode(l)].1)) }

        // From where the bytes that go as they are may start. The best ones are first.
        var starts: InlineArray<4, (at: Int, saved: Float, recent: InlineArray<4, Int32>)> = .init(repeating: (0, .infinity, [4, 11, 15, 16])), count = 0
        func add(_ at: Int, _ saved: Float, _ r: InlineArray<4, Int32>) {
            var k = min(count, 3)
            if count == 4, starts[3].saved <= saved { return }
            while k > 0, starts[k &- 1].saved > saved { starts[k] = starts[k &- 1]; k &-= 1 }
            starts[k] = (at, saved, r)
            count = min(4, count &+ 1)
        }
        var first: InlineArray<4, Int32> = [0, 0, 0, 0]
        for k in 0..<4 { first[k] = Int32(truncatingIfNeeded: recent[k]) }
        add(literals, 0, first)

        var i = 0
        while i < n {
            if i > 0, nodes[i].price < .infinity { add(base &+ i, nodes[i].price - sums[i], nodes[i].recent) }
            let p = base &+ i, most = min(n &- i, 1 &<< 24), from = Int(matches.first[i]), to = Int(matches.first[i &+ 1]), room = min(p &- start, Self.farthest) &+ (p &- start <= Self.farthest ? start : 0)
            var jump = 0
            for s in 0..<count {
                let state = starts[s], insert = p &- state.at, insertCode = BrotliCommand.insertCode(insert), sofar = state.saved + sums[i] + Float(Brotli.insertLengths[insertCode].1)
                /// Tries all lengths up to one.
                func use(_ low: Int, _ high: Int, _ distance: Int, _ short: Int, _ price: Float) {
                    var l = low
                    while l <= high {
                        let (code, extra) = l < 326 ? copyCodes[l] : (BrotliCommand.copyCode(l), Float(Brotli.copyLengths[BrotliCommand.copyCode(l)].1))
                        let symbol = BrotliCommand.symbol(insertCode, code, isLast: short == 0), total = sofar + extra + commandPrices[symbol] + (symbol < 128 ? 0 : price)
                        if total < nodes[i &+ l].price {
                            let d = Int32(truncatingIfNeeded: distance), r = state.recent
                            nodes[i &+ l] = Node(price: total, length: Int32(truncatingIfNeeded: l), distance: d, insert: Int32(truncatingIfNeeded: insert), short: Int32(truncatingIfNeeded: short),
                                                 recent: short == 0 ? r : [d, r[0], r[1], r[2]])
                        }
                        // Of very long ones only the longest matters.
                        l = l < 326 || l == high ? l &+ 1 : high
                    }
                }
                var longest = 1
                for k in 0..<(s == 0 ? 16 : 4) {
                    let d = k < 4 ? Int(state.recent[k]) : Int(state.recent[k < 10 ? 0 : 1]) &+ (k & 1 == 0 ? -1 : 1) &* (((k &- 4) % 6) / 2 &+ 1)
                    guard d > 0, d <= room else { continue }
                    let c = p &- d, limit = c < start ? min(most, start &- c) : most
                    guard longest < limit, raw.load(fromByteOffset: c &+ longest, as: UInt8.self) == raw.load(fromByteOffset: p &+ longest, as: UInt8.self) else { continue }
                    let l = MatchFinder.length(raw, c, p, limit)
                    if l > longest { use(longest &+ 1, l, d, k, distancePrices[k]); longest = l }
                }
                var low = 4
                for m in from..<to {
                    let l = Int(matches.lengths[m]), d = Int(matches.distances[m]), code = BrotliCommand.distanceCode(d, postfix: 0)
                    if l >= low { use(low, l, d, -1, distancePrices[code.symbol] + Float(code.bits)); low = l &+ 1 }
                }
                jump = max(jump, longest)
            }
            if from < to { jump = max(jump, Int(matches.lengths[to &- 1])) }
            // Inside something very long nothing else is worth looking for.
            i &+= jump > 1024 ? jump &- 8 : 1
        }

        // Back from the cheapest end, after which some bytes may be left for the next part.
        var end = 0, best = Float.infinity
        for i in 1...n where nodes[i].price - sums[i] < best { best = nodes[i].price - sums[i]; end = i }
        if best >= 0 { return }
        var path: [Int] = []
        while end > 0 { path.append(end); end &-= Int(nodes[end].length &+ nodes[end].insert) }
        for e in path.reversed() { let x = nodes[e]; commands.append(BrotliCommand(insert: x.insert, copy: x.length, distance: x.distance, short: x.short)) }
        let last = nodes[path[0]]
        literals = base &+ path[0]
        for k in 0..<4 { recent[k] = Int(last.recent[k]) }
    }
}
