// FontSubsetter/MatchFinder.swift

import FontCore

/// Finds where a text says again what it said before.
struct MatchFinder {
    private let text: [UInt8]
    /// Where the text to be packed starts. What is before it can be repeated, too.
    private let start: Int
    /// Matches shorter than `shortest` are of no use, and at `longest` the search ends. If `isCut`, none may be longer.
    private let shortest: Int, longest: Int, farthest: Int, isCut: Bool
    /// The last place for each hash of three or four bytes. There are about as many hashes as places, so that few share one by chance.
    private var heads: [Int32], before: [Int32]
    private let bits: Int
    private var hashed = 0

    init(_ text: [UInt8], start: Int, shortest: Int, longest: Int, farthest: Int, isCut: Bool = false) {
        self.text = text; self.start = start; self.shortest = shortest; self.longest = longest; self.farthest = farthest; self.isCut = isCut
        bits = min(max(Int.bitWidth &- text.count.leadingZeroBitCount, 10), 22)
        heads = [Int32](repeating: -1, count: 1 &<< bits)
        before = [Int32](repeating: -1, count: text.count)
    }

    @inline(__always) static func length(_ t: RawSpan, _ a: Int, _ b: Int, _ limit: Int) -> Int {
        var n = 0
        while n &+ 8 <= limit {
            let x = t.load(fromByteOffset: a &+ n, as: UInt64.self, .littleEndian) ^ t.load(fromByteOffset: b &+ n, as: UInt64.self, .littleEndian)
            if x != 0 { return n &+ x.trailingZeroBitCount &>> 3 }
            n &+= 8
        }
        while n < limit, t.load(fromByteOffset: a &+ n, as: UInt8.self) == t.load(fromByteOffset: b &+ n, as: UInt8.self) { n &+= 1 }
        return n
    }

    struct Matches { var first: [Int32] = [], lengths: [Int32] = [], distances: [Int32] = [] }

    /// For each place, longer and longer matches, each as near as there is one of its length.
    mutating func matches(_ range: Range<Int>) -> Matches {
        var out = Matches()
        out.first.reserveCapacity(range.count &+ 1)
        let raw = text.span.bytes, n = text.count
        let shift = shortest == 3 ? 8 as UInt32 : 0, down = UInt32(32 &- bits)
        func hash(_ i: Int) -> Int { Int((raw.load(fromByteOffset: i, as: UInt32.self, .littleEndian) &<< shift &* 0x1E35_A7BD) &>> down) }
        while hashed < range.lowerBound {
            if hashed &+ 4 <= n { let h = hash(hashed); before[hashed] = heads[h]; heads[h] = Int32(truncatingIfNeeded: hashed) }
            hashed &+= 1
        }
        var skip = 0
        for i in range {
            out.first.append(Int32(truncatingIfNeeded: out.lengths.count))
            hashed = i &+ 1
            guard i &+ 4 <= n else { continue }
            let h = hash(i)
            var c = Int(heads[h]), best = shortest &- 1, tries = 256
            before[i] = Int32(truncatingIfNeeded: c); heads[h] = Int32(truncatingIfNeeded: i)
            if skip > 0 { skip &-= 1; continue }
            // Within the window, and within what came before the text as long as that can be reached.
            let limit = min(range.upperBound &- i, isCut ? longest : .max), reach = i &- start <= farthest ? 0 : max(start, i &- farthest)
            while c >= reach, tries > 0 {
                tries &-= 1
                let most = c < start ? min(limit, start &- c) : limit
                if best < most, raw.load(fromByteOffset: c &+ best, as: UInt8.self) == raw.load(fromByteOffset: i &+ best, as: UInt8.self) {
                    let l = Self.length(raw, c, i, most)
                    if l > best { best = l; out.lengths.append(Int32(truncatingIfNeeded: l)); out.distances.append(Int32(truncatingIfNeeded: i &- c)); if l >= longest { break } }
                }
                c = Int(before[c])
            }
            // Nothing better can come within something that long.
            if best >= 1024 { skip = best &- 16 }
        }
        out.first.append(Int32(truncatingIfNeeded: out.lengths.count))
        return out
    }
}
