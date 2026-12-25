// FontSubsetter/BrotliWriter.swift

import FontCore
import FontParser

extension Brotli {
    /// Packs bytes tightly. What comes after a `dictionary`, such as an older version of the same table, can refer to it.
    public static func compress(_ input: [UInt8], after dictionary: [UInt8] = []) -> [UInt8] {
        var out = BitSink()
        if input.isEmpty { out.put(6, 4); return out.finish() }
        // How far back a reader has to remember: 256 KB to 16 MB.
        var window = 18
        while window < 24, 1 &<< window &- 16 < input.count { window &+= 1 }
        out.put((window &- 17) &<< 1 | 1, 4)
        let list = BrotliParser(dictionary + input, start: dictionary.count).commands
        // A part can't be longer than 16 MB. Commands are never cut in two, because parts of the text aren't either.
        var first = 0, at = 0
        while first < list.count {
            var last = first, size = 0
            while last < list.count, size &+ Int(list[last].insert &+ list[last].copy) <= 1 &<< 24 { size &+= Int(list[last].insert &+ list[last].copy); last &+= 1 }
            if last == first {
                // More than that without anything to refer to.
                write(input[at..<at &+ 1 &<< 24], &out)
                at &+= 1 &<< 24
                return out.finish(with: compressRest(input, at, window))
            }
            let start = out.count
            var part = out
            BrotliBlock(list[first..<last], input, at).write(&part, size: size, isLast: last == list.count)
            if part.count &- start > size &* 8 &+ 64 { write(input[at..<at &+ size], &out); if last == list.count { out.put(3, 2) } } else { out = part }
            at &+= size; first = last
        }
        return out.finish()
    }
    /// The rest as it is.
    private static func compressRest(_ input: [UInt8], _ start: Int, _ window: Int) -> BitSink {
        var out = BitSink(), at = start
        while at < input.count { let n = min(1 &<< 24, input.count &- at); write(input[at..<at &+ n], &out); at &+= n }
        out.put(3, 2)
        return out
    }
    private static func write(_ bytes: ArraySlice<UInt8>, _ out: inout BitSink) {
        var at = bytes.startIndex
        while at < bytes.endIndex {
            let n = min(1 &<< 24, bytes.endIndex &- at)
            out.put(0, 1); out.putSize(n); out.put(1, 1)
            out.align()
            out.append(bytes[at..<at &+ n])
            at &+= n
        }
    }
}

extension BitSink {
    /// How long a part is, less one, in four to six digits of base 16.
    mutating func putSize(_ n: Int) {
        let digits = n > 1 &<< 20 ? 6 : n > 1 &<< 16 ? 5 : 4
        put(digits &- 4, 2); put(n &- 1, digits &* 4)
    }
    /// One less than a number from 1 to 256.
    mutating func putCount(_ n: Int) {
        if n == 1 { put(0, 1); return }
        let k = 63 &- (n &- 1).leadingZeroBitCount
        put(1, 1); put(k, 3); put(n &- 1 &- 1 &<< k, k)
    }
}

/// How often each symbol is used.
private struct Histogram {
    var counts: [Int32], total = 0
    init(_ size: Int) { counts = [Int32](repeating: 0, count: size) }
    @inline(__always) mutating func add(_ s: Int) { counts[s] &+= 1; total &+= 1 }
    mutating func add(_ o: Histogram) { for i in counts.indices { counts[i] &+= o.counts[i] }; total &+= o.total }

    /// About how many bits it takes to write all symbols and their code. With `o` as if both were one.
    func price(with o: Histogram? = nil) -> Float {
        let total = total &+ (o?.total ?? 0)
        if total == 0 { return 12 }
        let all = FloatMath.log2(Float(total)), n = counts.count
        var bits: Float = 0, used = 0, zeros = 0, deepest = 1, depths: InlineArray<18, Int32> = .init(repeating: 0)
        for i in 0..<n {
            let c = counts[i] &+ (o?.counts[i] ?? 0)
            if c == 0 { zeros &+= 1; continue }
            if zeros > 0 {
                if zeros < 3 { depths[0] &+= Int32(zeros) } else { var z = zeros &- 2; while z > 0 { depths[17] &+= 1; bits += 3; z &>>= 3 } }
                zeros = 0
            }
            let p = all - Self.logs[min(Int(c), 1023)] - (c > 1023 ? FloatMath.log2(Float(c)) - Self.logs[1023] : 0)
            bits += Float(c) * p; used &+= 1
            let d = max(1, min(15, Int(p + 0.5)))
            depths[d] &+= 1; deepest = max(deepest, d)
        }
        if used == 1 { return 12 }
        if used <= 4 { return bits + Float(8 &+ used &* 8) }
        var sum: Float = 0, codes: Float = 0
        for d in 0..<18 where depths[d] > 0 { let c = Float(depths[d]); sum += c; codes -= c * FloatMath.log2(c) }
        return bits + 18 + Float(2 &* deepest) + codes + sum * FloatMath.log2(sum)
    }
    private static let logs: [Float] = (0..<1024).map { $0 == 0 ? 0 : FloatMath.log2(Float($0)) }

    /// Puts alike ones together, as long as that saves something. Returns where each one went.
    static func merge(_ list: [Histogram], most: Int) -> (all: [Histogram], places: [Int]) {
        var all: [Histogram] = [], places = [Int](repeating: 0, count: list.count), prices: [Float] = []
        /// Merges those from `first` on, the best pairs before others.
        func reduce(_ first: Int, _ most: Int) {
            var n = all.count &- first
            if n < 2 { return }
            var gains = [Float](repeating: 0, count: n &* n), isGone = [Bool](repeating: false, count: n)
            func gain(_ i: Int, _ k: Int) -> Float { all[first &+ i].price(with: all[first &+ k]) - prices[first &+ i] - prices[first &+ k] }
            for i in 0..<n { for k in i &+ 1 ..< n { gains[i &* n &+ k] = gain(i, k) } }
            let size = n
            while n > 1 {
                var best = Float.infinity, a = 0, b = 0
                for i in 0..<size where !isGone[i] { for k in i &+ 1 ..< size where !isGone[k] && gains[i &* size &+ k] < best { best = gains[i &* size &+ k]; a = i; b = k } }
                if best >= 0, n <= most { break }
                all[first &+ a].add(all[first &+ b]); prices[first &+ a] = all[first &+ a].price()
                isGone[b] = true; n &-= 1
                for i in places.indices where places[i] == first &+ b { places[i] = first &+ a }
                for i in 0..<size where i != a && !isGone[i] { gains[min(i, a) &* size &+ max(i, a)] = gain(min(i, a), max(i, a)) }
            }
            var kept: [Int: Int] = [:], next = first
            for i in 0..<size where !isGone[i] { kept[first &+ i] = next; all[next] = all[first &+ i]; prices[next] = prices[first &+ i]; next &+= 1 }
            all.removeSubrange(next...); prices.removeSubrange(next...)
            for i in places.indices { if let k = kept[places[i]] { places[i] = k } }
        }
        // What isn't used goes with the one before it.
        var start = 0, last = 0, isEmpty: [Bool] = []
        for (i, h) in list.enumerated() {
            isEmpty.append(h.total == 0)
            if h.total > 0 { places[i] = all.count; all.append(h); prices.append(h.price()) } else { places[i] = -1 }
            if all.count &- start == 48 || i == list.count &- 1 { reduce(start, 48); start = all.count }
        }
        if all.isEmpty { return ([list[0]], places.map { _ in 0 }) }
        reduce(0, most)
        // In the order in which they come, and each symbol where it costs least.
        var order: [Int] = []
        for i in list.indices {
            if isEmpty[i] { places[i] = last; continue }
            if all.count > 1 {
                var best = Float.infinity
                for k in all.indices { let g = list[i].price(with: all[k]) - prices[k]; if g < best { best = g; places[i] = k } }
            }
            last = places[i]
        }
        for i in list.indices where !order.contains(places[i]) { order.append(places[i]) }
        var out = order.map { _ in Histogram(list[0].counts.count) }
        for i in list.indices { places[i] = order.firstIndex(of: places[i])!; out[places[i]].add(list[i]) }
        return (out, places)
    }
}

/// A symbol sequence cut into stretches of a few kinds, each with codes of its own.
private struct BrotliSplit {
    var kinds = 1, runs: [(kind: Int, count: Int)] = []

    init(_ symbols: [UInt16], _ alphabet: Int, each: Int, change: Float) {
        let n = symbols.count, k = min(48, n / each &+ 1)
        runs = [(0, n)]
        if n < 256 || k < 2 { return }
        // Some samples to begin with, and then whatever they attract.
        var kindOf = [UInt8](repeating: 0, count: n), all = (0..<k).map { i -> Histogram in
            var h = Histogram(alphabet)
            let at = i &* n / k, size = min(128, n / k)
            for s in symbols[at..<at &+ size] { h.add(Int(s)) }
            return h
        }
        for _ in 0..<6 {
            let m = all.count
            if m < 2 { break }
            var prices = [Float](repeating: 0, count: alphabet &* m)
            for (i, h) in all.enumerated() {
                let t = FloatMath.log2(Float(h.total) + Float(alphabet) / 16)
                for s in 0..<alphabet { prices[s &* m &+ i] = t - (h.counts[s] == 0 ? -1 : FloatMath.log2(Float(h.counts[s]))) }
            }
            var sums = [Float](repeating: 0, count: m), changes = [UInt64](repeating: 0, count: n), best = [UInt8](repeating: 0, count: n)
            let p = prices.span, text = symbols.span
            for i in 0..<n {
                let row = Int(text[i]) &* m
                var least = Float.infinity, which = 0
                for k in 0..<m { let v = sums[k] + p[row &+ k]; sums[k] = v; if v < least { least = v; which = k } }
                // Changing is cheaper at the start, where little is known.
                let limit = i < 2000 ? change * (0.77 + 0.07 * Float(i) / 2000) : change
                var bits: UInt64 = 0
                for k in 0..<m { let v = sums[k] - least; if v >= limit { sums[k] = limit; bits |= 1 &<< UInt64(k) } else { sums[k] = v } }
                changes[i] = bits; best[i] = UInt8(which)
            }
            var now = Int(best[n &- 1]), i = n &- 1
            kindOf[i] = UInt8(now)
            while i > 0 {
                i &-= 1
                if changes[i] >> UInt64(now) & 1 != 0 { now = Int(best[i]) }
                kindOf[i] = UInt8(now)
            }
            all = (0..<m).map { _ in Histogram(alphabet) }
            for i in 0..<n { all[Int(kindOf[i])].add(Int(symbols[i])) }
            let used = all.indices.filter { all[$0].total > 0 }
            if used.count < m { for i in 0..<n { kindOf[i] = UInt8(used.firstIndex(of: Int(kindOf[i]))!) }; all = used.map { all[$0] } }
        }
        let (merged, places) = Histogram.merge(all, most: 48)
        kinds = merged.count
        runs = []
        for v in kindOf { let kind = places[Int(v)]; if runs.last?.kind == kind { runs[runs.count &- 1].count &+= 1 } else { runs.append((kind, 1)) } }
        if kinds > 1 {
            // Kinds are numbered as they come.
            var order: [Int] = []
            for r in runs where !order.contains(r.kind) { order.append(r.kind) }
            for i in runs.indices { runs[i].kind = order.firstIndex(of: runs[i].kind)! }
            kinds = order.count
        }
        if runs.count == 1 { kinds = 1; runs[0].kind = 0 }
    }
}

extension PrefixCode {
    /// Makes a code and writes it.
    fileprivate static func write(_ counts: [Int32], _ out: inout BitSink) -> PrefixCode {
        let code = PrefixCode(counts), used = counts.indices.filter { counts[$0] > 0 }, width = Int.bitWidth &- (counts.count &- 1).leadingZeroBitCount
        if used.count <= 4 {
            let list = (used.isEmpty ? [0] : used).sorted { (code.lengths[$0], $0) < (code.lengths[$1], $1) }
            out.put(1, 2); out.put(list.count &- 1, 2)
            for s in list { out.put(s, width) }
            if list.count == 4 { out.put(code.lengths[list[0]] == 2 ? 0 : 1, 1) }
            return code
        }
        // The lengths themselves are packed: 16 repeats the last one, and 17 repeats 0.
        var tokens: [(symbol: Int, extra: Int)] = [], last = 8, i = 0
        let end = (code.lengths.lastIndex { $0 > 0 } ?? 0) &+ 1
        while i < end {
            let v = Int(code.lengths[i])
            var n = 1
            while i &+ n < end, Int(code.lengths[i &+ n]) == v { n &+= 1 }
            i &+= n
            if v != 0, v != last { tokens.append((v, 0)); n &-= 1; last = v }
            // Lengths that don't fit in one digit of the repeated number would take two for nothing.
            if n == (v == 0 ? 11 : 7) { tokens.append((v, 0)); n &-= 1 }
            if n < 3 { for _ in 0..<n { tokens.append((v, 0)) }; continue }
            let digit = v == 0 ? 3 : 2, first = tokens.count
            n &-= 3
            while true { tokens.append((v == 0 ? 17 : 16, n & (1 &<< digit &- 1))); n &>>= digit; if n == 0 { break }; n &-= 1 }
            tokens[first...].reverse()
        }
        var sizes = [Int32](repeating: 0, count: 18)
        for t in tokens { sizes[t.symbol] &+= 1 }
        var small = PrefixCode(sizes, limit: 5)
        let isOne = sizes.filter { $0 > 0 }.count == 1
        if isOne { small.lengths[sizes.firstIndex { $0 > 0 }!] = 4 }
        let order = [1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15], names = [(0, 2), (7, 4), (3, 3), (2, 2), (1, 2), (15, 4)]
        var to = 18
        if !isOne { while small.lengths[order[to &- 1]] == 0 { to &-= 1 } }
        let skipped = small.lengths[1] == 0 && small.lengths[2] == 0 ? (small.lengths[3] == 0 ? 3 : 2) : 0
        out.put(skipped, 2)
        for k in order[skipped..<to] { let (v, n) = names[Int(small.lengths[k])]; out.put(v, n) }
        if isOne { small.lengths = small.lengths.map { _ in 0 } }
        for t in tokens { small.put(t.symbol, &out); if t.symbol > 15 { out.put(t.extra, t.symbol &- 14) } }
        return code
    }
}

/// One part of the packed text: commands, and all codes for them.
private struct BrotliBlock {
    private let list: ArraySlice<BrotliCommand>, text: [UInt8], start: Int

    init(_ list: ArraySlice<BrotliCommand>, _ text: [UInt8], _ start: Int) { self.list = list; self.text = text; self.start = start }

    /// Writes when which kind of block comes.
    private struct Switches {
        private var kinds: PrefixCode?, lengths: PrefixCode?, runs: [(kind: Int, count: Int)], at = 0, left = 0
        private var last = 1, now = 0
        var kind: Int { runs[at].kind }

        private static func lengthCode(_ n: Int) -> Int { var k = 25; while Brotli.blockLengths[k].0 > n { k &-= 1 }; return k }
        private static func symbol(_ kind: Int, _ now: Int, _ last: Int) -> Int { kind == now &+ 1 ? 1 : kind == last ? 0 : kind &+ 2 }

        init(_ s: BrotliSplit, _ out: inout BitSink) {
            runs = s.runs; left = runs[0].count
            out.putCount(s.kinds)
            if s.kinds == 1 { left = .max; return }
            var a = [Int32](repeating: 0, count: s.kinds &+ 2), b = [Int32](repeating: 0, count: 26), now = 0, last = 1
            for (i, r) in runs.enumerated() {
                b[Self.lengthCode(r.count)] &+= 1
                if i > 0 { a[Self.symbol(r.kind, now, last)] &+= 1; last = now; now = r.kind }
            }
            kinds = PrefixCode.write(a, &out); lengths = PrefixCode.write(b, &out)
            putLength(&out)
        }
        private func putLength(_ out: inout BitSink) {
            let k = Self.lengthCode(runs[at].count)
            lengths!.put(k, &out); out.put(runs[at].count &- Brotli.blockLengths[k].0, Brotli.blockLengths[k].1)
        }
        @inline(__always) mutating func step(_ out: inout BitSink) {
            if left == 0 {
                at &+= 1
                kinds!.put(Self.symbol(runs[at].kind, now, last), &out)
                last = now; now = runs[at].kind
                putLength(&out)
                left = runs[at].count
            }
            left &-= 1
        }
    }

    private static func writeMap(_ map: [Int], _ trees: Int, _ out: inout BitSink) {
        out.putCount(trees)
        if trees == 1 { return }
        // How long ago each was used last, so that most are 0, and how many of these there are in a row.
        var order = Array(0..<trees), steps: [Int] = []
        for v in map { let k = order.firstIndex(of: v)!; order.remove(at: k); order.insert(v, at: 0); steps.append(k) }
        var best: (longest: Int, tokens: [(Int, Int, Int)], price: Float) = (0, [], .infinity)
        for longest in [0, 3, 6, 9] {
            var tokens: [(Int, Int, Int)] = [], i = 0, h = Histogram(trees &+ longest), extra = 0
            while i < steps.count {
                if steps[i] > 0 { tokens.append((steps[i] &+ longest, 0, 0)); i &+= 1; continue }
                var n = 1
                while i &+ n < steps.count, steps[i &+ n] == 0 { n &+= 1 }
                i &+= n
                while n > 0 {
                    let k = min(longest, 63 &- n.leadingZeroBitCount), size = k == 0 ? 1 : min(n, 1 &<< (k &+ 1) &- 1)
                    tokens.append((k, k == 0 ? 0 : size &- 1 &<< k, k))
                    extra &+= k; n &-= size
                }
            }
            for t in tokens { h.add(t.0) }
            let price = h.price() + Float(extra)
            if price < best.price { best = (longest, tokens, price) }
        }
        out.put(best.longest > 0 ? 1 : 0, 1)
        if best.longest > 0 { out.put(best.longest &- 1, 4) }
        var counts = [Int32](repeating: 0, count: trees &+ best.longest)
        for t in best.tokens { counts[t.0] &+= 1 }
        let code = PrefixCode.write(counts, &out)
        for t in best.tokens { code.put(t.0, &out); out.put(t.1, t.2) }
        out.put(1, 1)
    }

    func write(_ out: inout BitSink, size: Int, isLast: Bool) {
        out.put(isLast ? 1 : 0, 1)
        if isLast { out.put(0, 1) }
        out.putSize(size)
        if !isLast { out.put(0, 1) }

        // All symbols, before they are cut into blocks.
        var bytes: [UInt16] = [], places: [Int] = [], symbols: [UInt16] = [], at = start
        bytes.reserveCapacity(size / 2); places.reserveCapacity(size / 2); symbols.reserveCapacity(list.count)
        for c in list {
            for i in at..<at &+ Int(c.insert) { bytes.append(UInt16(text[i])); places.append(i) }
            at &+= Int(c.insert &+ c.copy)
            // The end needs no copy, but has one by name.
            symbols.append(UInt16(c.copy == 0 ? BrotliCommand.symbol(BrotliCommand.insertCode(Int(c.insert)), 0, isLast: true) : c.symbol))
        }
        let far = zip(list, symbols).filter { $0.copy > 0 && $1 >= 128 }.map { $0.0 }
        // Distances between things of the same size have the same lowest bits.
        var postfix = 0, least = Float.infinity
        for p in 0..<4 {
            var h = Histogram(16 &+ 48 &<< p), extra = 0
            for c in far { if c.short >= 0 { h.add(Int(c.short)) } else { let d = BrotliCommand.distanceCode(Int(c.distance), postfix: p); h.add(d.symbol); extra &+= d.bits } }
            let v = h.price() + Float(extra)
            if v < least { least = v; postfix = p }
        }
        let codes = far.map { c in c.short >= 0 ? (symbol: Int(c.short), bits: 0, extra: 0) : BrotliCommand.distanceCode(Int(c.distance), postfix: postfix) }
        let distanceCount = 16 &+ 48 &<< postfix

        let literalSplit = BrotliSplit(bytes, 256, each: 544, change: 40), commandSplit = BrotliSplit(symbols, 704, each: 530, change: 13.5)
        let distanceSplit = BrotliSplit(codes.map { UInt16($0.symbol) }, distanceCount, each: 544, change: 14.6)

        // Codes depend on what was before. The best way to look at that is found by trying.
        func context(_ i: Int, _ mode: Int) -> Int { Int(Brotli.contexts[mode &* 512 &+ (i > 0 ? Int(text[i &- 1]) : 0)] | Brotli.contexts[mode &* 512 &+ 256 &+ (i > 1 ? Int(text[i &- 2]) : 0)]) }
        var modes = [Int](repeating: 0, count: literalSplit.kinds), cheapest = modes.map { _ in Float.infinity }, literals: [Histogram] = []
        for m in 0..<4 {
            var h = (0..<literalSplit.kinds &* 64).map { _ in Histogram(256) }, i = 0
            for r in literalSplit.runs { for _ in 0..<r.count { h[r.kind &* 64 &+ context(places[i], m)].add(Int(bytes[i])); i &+= 1 } }
            if m == 0 { literals = h }
            for k in modes.indices {
                let v = h[k &* 64 ..< k &* 64 &+ 64].reduce(Float(0)) { $0 + $1.price() }
                if v < cheapest[k] { cheapest[k] = v; modes[k] = m; literals.replaceSubrange(k &* 64 ..< k &* 64 &+ 64, with: h[k &* 64 ..< k &* 64 &+ 64]) }
            }
        }
        var commands = (0..<commandSplit.kinds).map { _ in Histogram(704) }, distances = (0..<distanceSplit.kinds &* 4).map { _ in Histogram(distanceCount) }
        var i = 0
        for r in commandSplit.runs { for _ in 0..<r.count { commands[r.kind].add(Int(symbols[i])); i &+= 1 } }
        i = 0
        for r in distanceSplit.runs { for _ in 0..<r.count { distances[r.kind &* 4 &+ min(Int(far[i].copy) &- 2, 3)].add(codes[i].symbol); i &+= 1 } }
        let (literalTrees, literalMap) = Histogram.merge(literals, most: 256), (distanceTrees, distanceMap) = Histogram.merge(distances, most: 256)

        var l = Switches(literalSplit, &out), c = Switches(commandSplit, &out), d = Switches(distanceSplit, &out)
        out.put(postfix, 2); out.put(0, 4)
        for m in modes { out.put(m, 2) }
        Self.writeMap(literalMap, literalTrees.count, &out); Self.writeMap(distanceMap, distanceTrees.count, &out)
        let literalCodes = literalTrees.map { PrefixCode.write($0.counts, &out) }, commandCodes = commands.map { PrefixCode.write($0.counts, &out) }, distanceCodes = distanceTrees.map { PrefixCode.write($0.counts, &out) }

        var byte = 0, place = 0
        for (k, x) in list.enumerated() {
            c.step(&out)
            commandCodes[c.kind].put(Int(symbols[k]), &out)
            let insert = BrotliCommand.insertCode(Int(x.insert)), copy = x.copy == 0 ? 0 : BrotliCommand.copyCode(Int(x.copy))
            out.put(Int(x.insert) &- Brotli.insertLengths[insert].0, Brotli.insertLengths[insert].1)
            if x.copy > 0 { out.put(Int(x.copy) &- Brotli.copyLengths[copy].0, Brotli.copyLengths[copy].1) }
            for _ in 0..<Int(x.insert) {
                l.step(&out)
                literalCodes[literalMap[l.kind &* 64 &+ context(places[byte], modes[l.kind])]].put(Int(bytes[byte]), &out)
                byte &+= 1
            }
            if x.copy > 0, symbols[k] >= 128 {
                d.step(&out)
                distanceCodes[distanceMap[d.kind &* 4 &+ min(Int(x.copy) &- 2, 3)]].put(codes[place].symbol, &out)
                out.put(codes[place].extra, codes[place].bits)
                place &+= 1
            }
        }
    }
}
