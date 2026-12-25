// FontParser/CFFWriter.swift

import FontCore

/// The pieces that `CFF ` and `CFF2` tables are made of.
package enum CFFWriter {
    @inlinable package static func index(_ list: [[UInt8]], wide: Bool) -> [UInt8] {
        var d = index(list.count, list.reduce(0) { $0 &+ $1.count }, wide: wide) { list[$0].count }
        for x in list { d += x }
        return d
    }
    @inlinable package static func index(_ list: ByteStrings, wide: Bool) -> [UInt8] {
        var d = index(list.count, list.bytes.count, wide: wide) { list.ends[$0] &- ($0 == 0 ? 0 : list.ends[$0 &- 1]) }
        d += list.bytes
        return d
    }
    /// All but the strings, for which there is room.
    @inlinable static func index(_ n: Int, _ total: Int, wide: Bool, _ count: (Int) -> Int) -> [UInt8] {
        let size = total &+ 1 < 0x100 ? 1 : total &+ 1 < 0x10000 ? 2 : total &+ 1 < 0x100_0000 ? 3 : 4
        var d: [UInt8] = []
        d.reserveCapacity(5 &+ (n == 0 ? 0 : (n &+ 1) &* size &+ total))
        wide ? d.put32(n) : d.put16(n)
        if n == 0 { return d }
        d.put8(size)
        var at = 1
        for i in 0...n {
            for k in (0..<size).reversed() { d.put8(at &>> (k &* 8)) }
            if i < n { at &+= count(i) }
        }
        return d
    }

    /// The names or numbers of all glyphs but the first, in the shortest of the three forms.
    @inlinable package static func charset(_ ids: ArraySlice<Int>) -> [UInt8] {
        var set: [UInt8] = [], runs: [(Int, Int)] = []
        for id in ids { if let l = runs.last, l.0 &+ l.1 &+ 1 == id { runs[runs.count &- 1].1 &+= 1 } else { runs.append((id, 0)) } }
        let short = runs.reduce(0) { $0 &+ ($1.1 / 256 &+ 1) &* 3 }
        if ids.count &* 2 <= min(short, runs.count &* 4) { set.put8(0); for i in ids { set.put16(i) } }
        else if short <= runs.count &* 4 {
            set.put8(1)
            for r in runs { var (first, more) = r; while more >= 0 { set.put16(first); set.put8(min(more, 255)); first &+= 256; more &-= 256 } }
        } else { set.put8(2); for r in runs { set.put16(r.0); set.put16(r.1) } }
        return set
    }

    @inlinable package static func number<Sink: ByteSink & ~Copyable>(_ v: Int, _ d: inout Sink) {
        if Int16(exactly: v) != nil { fixed(v &<< 16, &d) } else { d.put8(29); d.put32(v) }
    }
    /// An offset, which always takes the same room.
    @inlinable package static func offset<Sink: ByteSink & ~Copyable>(_ v: Int, _ d: inout Sink) { d.put8(29); d.put32(v) }
    @inlinable package static func put<Sink: ByteSink & ~Copyable>(_ op: Int, _ d: inout Sink) { if op >= 1200 { d.put8(12); d.put8(op &- 1200) } else { d.put8(op) } }
    /// With as many decimals as matter.
    @inlinable package static func real<Sink: ByteSink & ~Copyable>(_ v: Double, _ d: inout Sink) {
        if v == v.rounded(), abs(v) < 1e9 { number(Int(v), &d); return }
        let size = abs(v), whole = size.rounded(.down)
        var digits = v < 0 ? [14] : [], fraction = Int(((size - whole) * 1e12).rounded())
        guard whole < 1e9, fraction < 1_000_000_000_000 else { number(Int(max(-1e9, min(1e9, v.rounded()))), &d); return }
        if whole > 0 { digits += String(Int(whole)).utf8.map { Int($0) &- 0x30 } }
        digits.append(10)
        var unit = 100_000_000_000
        while fraction > 0 { digits.append(fraction / unit); fraction %= unit; unit /= 10 }
        digits.append(15)
        if digits.count & 1 != 0 { digits.append(15) }
        d.put8(30)
        for i in stride(from: 0, to: digits.count, by: 2) { d.put8(digits[i] &<< 4 | digits[i &+ 1]) }
    }

    // MARK: - Charstrings

    /// With 16 bits behind the point.
    @inlinable package static func fixed<Sink: ByteSink & ~Copyable>(_ fixed: Int, _ d: inout Sink) {
        if fixed & 0xFFFF != 0 { d.put8(255); d.put32(fixed); return }
        let v = fixed &>> 16
        switch v {
        case -107...107: d.put8(v &+ 139)
        case 108...1131: d.put8(247 &+ (v &- 108) &>> 8); d.put8(v &- 108)
        case -1131 ... -108: d.put8(251 &+ (-v &- 108) &>> 8); d.put8(-v &- 108)
        default: d.put8(28); d.put16(v)
        }
    }
}

/// Many strings, one behind the other.
package struct ByteStrings: Sendable {
    package var bytes: [UInt8] = [], ends: [Int] = []
    @inlinable package init() {}
    @inlinable package var count: Int { ends.count }
    /// Ends the string that has been put into `bytes`.
    @inlinable package mutating func end() { ends.append(bytes.count) }
}
