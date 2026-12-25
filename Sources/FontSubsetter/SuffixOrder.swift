// FontSubsetter/SuffixOrder.swift

/// Where each suffix of a list goes if all of them are sorted, and how much neighbours have in common.
struct SuffixOrder {
    /// Starts of suffixes, sorted.
    private(set) var starts: [Int32]
    /// How many numbers the suffix at each place shares with the one before it.
    private(set) var common: [Int32]

    /// Numbers from 1 to `most`, and a single 0 at the end.
    init(_ text: [Int32], most: Int) {
        starts = Self.sorted(text, most: most)
        // Going through the text, the shared part gets shorter by at most one at each step.
        let n = text.count
        var place = [Int32](repeating: 0, count: n), h = 0
        for i in 0..<n { place[Int(starts[i])] = Int32(truncatingIfNeeded: i) }
        common = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            let p = Int(place[i])
            if p == 0 { h = 0; continue }
            let j = Int(starts[p &- 1])
            while i &+ h < n, j &+ h < n, text[i &+ h] == text[j &+ h] { h &+= 1 }
            common[p] = Int32(truncatingIfNeeded: h)
            if h > 0 { h &-= 1 }
        }
    }

    /// Sorting by induction (Nong, Zhang and Chan): sorts some suffixes, and has the others follow from them in two passes.
    private static func sorted(_ s: [Int32], most: Int) -> [Int32] {
        let n = s.count
        var out = [Int32](repeating: -1, count: n)
        if n == 1 { out[0] = 0; return out }
        // Whether a suffix is smaller than the one after it.
        var rises = [Bool](repeating: false, count: n)
        rises[n &- 1] = true
        for i in stride(from: n &- 2, through: 0, by: -1) { rises[i] = s[i] < s[i &+ 1] || s[i] == s[i &+ 1] && rises[i &+ 1] }
        func turns(_ i: Int) -> Bool { i > 0 && rises[i] && !rises[i &- 1] }
        var sizes = [Int32](repeating: 0, count: most &+ 1)
        for c in s { sizes[Int(c)] &+= 1 }
        var bucket = [Int32](repeating: 0, count: most &+ 1)
        func fill(ends: Bool) { var sum: Int32 = 0; for i in 0...most { if ends { sum &+= sizes[i]; bucket[i] = sum } else { bucket[i] = sum; sum &+= sizes[i] } } }
        func induce() {
            fill(ends: false)
            for i in 0..<n { let j = Int(out[i]) &- 1; if j >= 0, !rises[j] { let c = Int(s[j]); out[Int(bucket[c])] = Int32(truncatingIfNeeded: j); bucket[c] &+= 1 } }
            fill(ends: true)
            for i in stride(from: n &- 1, through: 0, by: -1) { let j = Int(out[i]) &- 1; if j >= 0, rises[j] { let c = Int(s[j]); bucket[c] &-= 1; out[Int(bucket[c])] = Int32(truncatingIfNeeded: j) } }
        }
        fill(ends: true)
        for i in 1..<n where turns(i) { let c = Int(s[i]); bucket[c] &-= 1; out[Int(bucket[c])] = Int32(truncatingIfNeeded: i) }
        induce()

        // Those at turns are sorted by their first part now. Equal parts get the same number.
        var count = 0
        for i in 0..<n where turns(Int(out[i])) { out[count] = out[i]; count &+= 1 }
        for i in count..<n { out[i] = -1 }
        var name = 0, last = -1
        for i in 0..<count {
            let p = Int(out[i])
            var isSame = last >= 0, d = 0
            while isSame {
                if p &+ d >= n || last &+ d >= n || s[p &+ d] != s[last &+ d] || rises[p &+ d] != rises[last &+ d] { isSame = false } else if d > 0, turns(p &+ d) || turns(last &+ d) { break }
                d &+= 1
            }
            if !isSame { name &+= 1; last = p }
            out[count &+ p / 2] = Int32(truncatingIfNeeded: name &- 1)
        }
        var part: [Int32] = [], places: [Int32] = []
        part.reserveCapacity(count); places.reserveCapacity(count)
        for i in count..<n where out[i] >= 0 { part.append(out[i]) }
        for i in 1..<n where turns(i) { places.append(Int32(truncatingIfNeeded: i)) }
        var order = [Int32](repeating: 0, count: count)
        if name < count { order = sorted(part, most: name &- 1) } else { for i in 0..<count { order[Int(part[i])] = Int32(truncatingIfNeeded: i) } }
        for i in 0..<n { out[i] = -1 }
        fill(ends: true)
        for i in stride(from: count &- 1, through: 0, by: -1) { let j = places[Int(order[i])], c = Int(s[Int(j)]); bucket[c] &-= 1; out[Int(bucket[c])] = j }
        induce()
        return out
    }
}
