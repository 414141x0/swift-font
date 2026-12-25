// FontParser/ItemVariations.swift
// Item variation stores: how `HVAR`, `MVAR`, `GDEF`, `COLR` and others make single numbers vary.

import FontCore

/// An item variation store with every region's scalar worked out for one design-space position.
public struct ItemVariations: Sendable {
    public let store: Int
    public let scalars: [Float]

    public init(_ b: borrowing FontBytes, _ store: Int, coordinates: [F2Dot14]) {
        self.store = store
        var result: [Float] = []
        if b.u16(store) == 1, b.u32(store &+ 2) != 0 {
            let list = store &+ b.u32(store &+ 2), axes = b.u16(list), n = b.u16(list &+ 2)
            result.reserveCapacity(n)
            for r in 0..<n {
                let at = list &+ 4 &+ r &* axes &* 6
                guard at &+ axes &* 6 <= b.count else { break }
                result.append(Self.scalar(b, at, axes: axes, coordinates))
            }
        }
        scalars = result
    }

    static func scalar(_ b: borrowing FontBytes, _ region: Int, axes: Int, _ coordinates: [F2Dot14]) -> Float {
        var s: Float = 1
        for a in 0..<axes {
            let at = region &+ a &* 6
            let start = b.i16(at), peak = b.i16(at &+ 2), end = b.i16(at &+ 4)
            let c = a < coordinates.count ? Int(coordinates[a].rawValue) : 0
            if peak == 0 || c == peak || start > peak || peak > end || (start < 0 && end > 0) { continue }
            if c <= start || c >= end { return 0 }
            s *= c < peak ? Float(c &- start) / Float(peak &- start) : Float(end &- c) / Float(end &- peak)
        }
        return s
    }

    public func delta(_ b: borrowing FontBytes, outer: Int, inner: Int) -> Float {
        Self.delta(b, store: store, scalars: scalars.span, outer: outer, inner: inner)
    }

    public static func delta(_ b: borrowing FontBytes, store: Int, scalars: Span<Float>, outer: Int, inner: Int) -> Float {
        guard !scalars.isEmpty, outer < b.u16(store &+ 6), b.u32(store &+ 8 &+ outer &* 4) != 0 else { return 0 }
        let data = store &+ b.u32(store &+ 8 &+ outer &* 4)
        guard inner < b.u16(data) else { return 0 }
        let rawWords = b.u16(data &+ 2), n = b.u16(data &+ 4)
        let long = rawWords & 0x8000 != 0, words = rawWords & 0x7FFF
        let narrow = long ? 2 : 1
        var at = data &+ 6 &+ n &* 2 &+ inner &* ((n &+ words) &* narrow)
        var sum: Float = 0
        for i in 0..<n {
            let r = b.u16(data &+ 6 &+ i &* 2)
            let v: Int
            if i < words { v = long ? b.i32(at) : b.i16(at); at &+= narrow &* 2 }
            else { v = long ? b.i16(at) : b.i8(at); at &+= narrow }
            if v != 0, r < scalars.count { sum += scalars[r] * Float(v) }
        }
        return sum
    }

    /// The deltas of the first `n` indices, one after the other. Regions that don't count here are left out from the start,
    /// which in fonts with many axes is nearly all of them.
    public func forEachDelta(_ b: borrowing FontBytes, map: Int, count n: Int, _ body: (Int, Float) -> Void) {
        struct Rows { var start = 0, size = 0, count = 0, isLong = false, columns = 0..<0 }
        var tables: [Rows] = [], columns: [(at: Int, isWide: Bool, scalar: Float)] = []
        for t in 0..<b.fit(b.u16(store &+ 6), store &+ 8, 4) {
            let offset = b.u32(store &+ 8 &+ t &* 4), data = store &+ offset, raw = b.u16(data &+ 2), n = b.u16(data &+ 4), words = raw & 0x7FFF
            guard offset != 0, !scalars.isEmpty else { tables.append(Rows()); continue }
            let first = columns.count, isLong = raw & 0x8000 != 0
            for i in 0..<n {
                let r = b.u16(data &+ 6 &+ i &* 2)
                if r < scalars.count, scalars[r] != 0 { columns.append(((i &+ min(i, words)) &* (isLong ? 2 : 1), i < words, scalars[r])) }
            }
            tables.append(Rows(start: data &+ 6 &+ n &* 2, size: (n &+ words) &* (isLong ? 2 : 1), count: b.u16(data), isLong: isLong, columns: first..<columns.count))
        }
        let format = map == 0 ? 0 : b.u8(map &+ 1), isWide = map != 0 && b.u8(map) == 1, entries = map == 0 ? 0 : isWide ? b.u32(map &+ 2) : b.u16(map &+ 2)
        let size = (format &>> 4 & 3) &+ 1, bits = entries > 0 ? (format & 15) &+ 1 : 16, first = map &+ (isWide ? 6 : 4)
        for g in 0..<n {
            var v = g
            if entries > 0 {
                v = 0
                for p in first &+ min(g, entries &- 1) &* size..<first &+ (min(g, entries &- 1) &+ 1) &* size { v = v &<< 8 | b.u8(p) }
            }
            let outer = v &>> bits, inner = v & (1 &<< bits &- 1)
            var sum: Float = 0
            if outer < tables.count, inner < tables[outer].count {
                let t = tables[outer], row = t.start &+ inner &* t.size
                for i in t.columns {
                    let c = columns[i], at = row &+ c.at
                    sum += c.scalar * Float(c.isWide == t.isLong ? (t.isLong ? b.i32(at) : b.i8(at)) : b.i16(at))
                }
            }
            body(g, sum)
        }
    }

    /// `map` is where the delta-set index map is, or 0 if indices are used as they are.
    public func delta(_ b: borrowing FontBytes, map: Int, index: Int) -> Float {
        if map == 0 { return delta(b, outer: index &>> 16, inner: index & 0xFFFF) }
        let format = b.u8(map &+ 1), wide = b.u8(map) == 1
        let n = wide ? b.u32(map &+ 2) : b.u16(map &+ 2)
        guard n > 0 else { return delta(b, outer: index &>> 16, inner: index & 0xFFFF) }
        let size = (format &>> 4 & 3) &+ 1, bits = (format & 15) &+ 1
        var p = map &+ (wide ? 6 : 4) &+ min(index, n &- 1) &* size, v = 0
        for _ in 0..<size { v = v &<< 8 | b.u8(p); p &+= 1 }
        return delta(b, outer: v &>> bits, inner: v & (1 &<< bits &- 1))
    }
}
