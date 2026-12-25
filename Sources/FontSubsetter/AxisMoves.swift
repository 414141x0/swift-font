// FontSubsetter/AxisMoves.swift
// Version 2 of `avar`, where every axis can move every other one, for a design space that has been cut down.
//
// Such a font has two spaces. People move in the first one, and the font's deltas add to where they are; the sum is a
// place in the second, which glyphs and everything else depend on. The first can be cut as in any other font. For the
// second, this works out how much of it can still be reached, makes the place of the new default its middle, and gives
// `avar` new deltas that lead there. So the new default really is what the glyphs are without any variations.
//
// The new scale of the second space is always the old one moved and multiplied, since sums of deltas can follow that.

import FontCore
import FontParser

struct AxisMoves: Sendable {
    /// Part of what moves an axis, in 2.14.
    private struct Term: Sendable { var region: [Tent]; var delta: Float }

    /// The limits of the first space.
    private(set) var inputs: AxisLimits
    /// For each axis that is left.
    private var rows: [[Term]] = []

    /// Changes `limits` to those of the second space. The axes in `whole` can be anywhere in it, whatever the user does.
    init(_ face: FontFace, _ b: borrowing FontBytes, _ avar: Range<Int>?, _ limits: inout AxisLimits, whole: Set<Int>) {
        inputs = limits
        func normalized(_ pick: (AxisLimits.Axis) -> Float) -> [F2Dot14] { face.normalizedCoordinates(for: limits.axes.map { ($0.tag, pick($0)) }, isFinal: false) }
        let lo = normalized { $0.new.x }, mid = normalized { $0.new.y }, hi = normalized { $0.new.z }
        for i in inputs.axes.indices where i < mid.count {
            inputs.axes[i].pin = mid[i]
            inputs.axes[i].limit = inputs.axes[i].isChanged ? Tent(lo[i].asFloat, mid[i].asFloat, hi[i].asFloat) : nil
            if inputs.axes[i].isPinned { inputs.axes[i].isPinned = false; inputs.axes[i].isFlat = true }
        }

        // 1. Where each axis is in the second space: what it is in the first, and what others add to that.
        let count = limits.axes.count
        var all: [[Term]] = [], starts: [Float] = []
        let source = Source(b, avar, axes: count)
        for i in 0..<count {
            var terms: [Term] = [], start: Float = 0, numbers: [[Tent]: Int] = [:]
            func add(_ region: [Tent], _ delta: Float) {
                for part in inputs.rebase(region) {
                    if part.region.allSatisfy({ $0.isEverywhere }) { start += delta * part.scale; continue }
                    let region = part.region.map(Self.quantized)
                    if let n = numbers[region] { terms[n].delta += delta * part.scale } else { numbers[region] = terms.count; terms.append(Term(region: region, delta: delta * part.scale)) }
                }
            }
            for t in Self.itself(i, count) { add(t.region, t.delta) }
            source.each(b, i) { add($0, $1) }
            all.append(terms); starts.append(start)
        }

        // 2. How much of the second space that is, and the new scale.
        for i in 0..<count {
            let pin = Float(limits.axes[i].pin.rawValue), isWhole = whole.contains(i)
            let moves = all[i].contains { $0.delta.magnitude >= 0.5 }
            var reach = moves ? Self.range(all[i], inputs, start: starts[i]) : (pin, pin)
            if isWhole { reach = (-16384, 16384) }
            let low = min(pin, max(reach.0, -16384)), high = max(pin, min(reach.1, 16384)), width = max(high - pin, pin - low)
            var factor: Float = 1
            limits.axes[i].isPinned = false; limits.axes[i].limit = nil
            if width < 1 {
                // It doesn't move any more.
                limits.axes[i].limit = Tent(pin / 16384, pin / 16384, pin / 16384)
                if inputs.axes[i].isFlat { limits.axes[i].isPinned = true } else { limits.axes[i].isFlat = true }
                factor = 0
            } else if pin != 0 || width < 14746 || low == 0 || high == 0 {
                factor = 16384 / width
                limits.axes[i].limit = Tent(low / 16384, pin / 16384, high / 16384)
                limits.axes[i].factor = factor
                limits.axes[i].overflows = isWhole ? (false, false) : (reach.0 < -16384.5, reach.1 > 16384.5)
            }

            // 3. What leads there from the first space.
            if limits.axes[i].isPinned { rows.append([]); continue }
            var row = all[i].map { Term(region: $0.region, delta: $0.delta * factor) }
            if !inputs.axes[i].isFlat {
                for t in Self.itself(i, count) { if let n = row.firstIndex(where: { $0.region == t.region }) { row[n].delta -= t.delta } else { row.append(Term(region: t.region, delta: -t.delta)) } }
            }
            // The default may be further out than the scale goes.
            let rest = (starts[i] - pin) * factor
            if rest.magnitude > 2 { row.append(Term(region: [Tent](repeating: .everywhere, count: count), delta: rest)) }
            rows.append(row.filter { rounded($0.delta) != 0 })
        }
        limits.kept = limits.axes.indices.filter { !limits.axes[$0].isPinned }
        for i in 0..<count where limits.axes[i].isPinned { inputs.axes[i].isPinned = true }
        inputs.kept = limits.kept
        rows = limits.kept.map { i in rows[i].map { t in Term(region: limits.kept.map { t.region[$0] }, delta: t.delta) } }
    }

    private static func quantized(_ t: Tent) -> Tent {
        func q(_ v: Float) -> Float { (v * 16384).rounded() / 16384 }
        return t.isEverywhere ? .everywhere : Tent(q(t.start), q(t.peak), q(t.end))
    }

    /// An axis as a sum of two tents.
    private static func itself(_ i: Int, _ count: Int) -> [Term] {
        var up = [Tent](repeating: .everywhere, count: count), down = up
        up[i] = Tent(0, 1, 1); down[i] = Tent(-1, -1, 0)
        return [Term(region: up, delta: 16384), Term(region: down, delta: -16384)]
    }

    /// The least and the most that some terms come to.
    private static func range(_ terms: [Term], _ limits: AxisLimits, start: Float) -> (Float, Float) {
        // Between the bends of all tents the sum is as steep everywhere, so its ends are at some of them.
        var bends: [(axis: Int, at: [Float])] = [], corners = 1
        for a in limits.axes.indices where !limits.axes[a].isFlat {
            let x = limits.axes[a], low: Float = x.new.x < x.new.y ? -1 : 0, high: Float = x.new.z > x.new.y ? 1 : 0
            var at: Set<Float> = [low, 0, high]
            for t in terms where !t.region[a].isEverywhere {
                let r = t.region[a]
                for v in [r.start, r.peak, r.end] + (r.start == r.peak ? [r.peak - 1 / 16384] : []) + (r.end == r.peak ? [r.peak + 1 / 16384] : []) where v > low && v < high { at.insert(v) }
            }
            if terms.contains(where: { !$0.region[a].isEverywhere }) { bends.append((a, at.sorted())); corners = min(corners &* at.count, 1 << 30) }
        }
        var least = start, most = start
        if corners &* terms.count > 200_000 {
            for t in terms { least += min(t.delta, 0); most += max(t.delta, 0) }
            return (least, most)
        }
        var place = [Float](repeating: 0, count: limits.axes.count)
        for c in 0..<corners {
            var k = c
            for b in bends { place[b.axis] = b.at[k % b.at.count]; k /= b.at.count }
            var v = start
            for t in terms {
                var s = t.delta
                for b in bends { s *= t.region[b.axis].scalar(at: place[b.axis]) }
                v += s
            }
            least = min(least, v); most = max(most, v)
        }
        return (least, most)
    }

    /// The deltas of the font as it was.
    private struct Source {
        private var map = 0, store = 0, regions: [[Tent]] = []

        init(_ b: borrowing FontBytes, _ r: Range<Int>?, axes: Int) {
            guard let r else { return }
            var p = r.lowerBound &+ 8
            for _ in 0..<b.u16(r.lowerBound &+ 6) { p &+= 2 &+ b.u16(p) &* 4 }
            guard p &+ 8 <= r.upperBound, b.u32(p &+ 4) != 0 else { return }
            map = b.u32(p) == 0 ? 0 : r.lowerBound &+ b.u32(p)
            store = r.lowerBound &+ b.u32(p &+ 4)
            let list = store &+ b.u32(store &+ 2), n = b.u16(list)
            for k in 0..<b.fit(b.u16(list &+ 2), list &+ 4, max(1, n &* 6)) {
                regions.append((0..<axes).map { a in
                    let q = list &+ 4 &+ (k &* n &+ a) &* 6
                    func v(_ i: Int) -> Float { Float(b.i16(q &+ i)) / 16384 }
                    return a < n ? Tent(v(0), v(2), v(4)).checked : .everywhere
                })
            }
        }

        func each(_ b: borrowing FontBytes, _ axis: Int, _ body: ([Tent], Float) -> Void) {
            guard store != 0 else { return }
            var outer = 0, inner = axis
            if map != 0 {
                let isBig = b.u8(map) == 1, format = b.u8(map &+ 1), n = isBig ? b.u32(map &+ 2) : b.u16(map &+ 2), size = (format &>> 4 & 3) &+ 1, bits = (format & 15) &+ 1
                guard n > 0 else { return }
                var v = 0
                for k in 0..<size { v = v &<< 8 | b.u8(map &+ (isBig ? 6 : 4) &+ min(axis, n &- 1) &* size &+ k) }
                outer = v &>> bits; inner = v & ((1 &<< bits) &- 1)
            }
            guard outer < b.u16(store &+ 6) else { return }
            let data = store &+ b.u32(store &+ 8 &+ outer &* 4), words = b.u16(data &+ 2), n = b.u16(data &+ 4), isLong = words & 0x8000 != 0, wide = min(words & 0x7FFF, n)
            guard inner < b.u16(data) else { return }
            let size = isLong ? 2 : 1
            var at = data &+ 6 &+ n &* 2 &+ inner &* (n &+ wide) &* size
            for c in 0..<n {
                let d: Int
                if c < wide { d = isLong ? b.i32(at) : b.i16(at); at &+= 2 &* size } else { d = isLong ? b.i16(at) : b.i8(at); at &+= size }
                let r = b.u16(data &+ 6 &+ c &* 2)
                if d != 0, r < regions.count { body(regions[r], Float(d)) }
            }
        }
    }

    /// The variation store, or `nil` if no axis moves another. Each axis has the row with its number.
    func write() -> [UInt8]? {
        if rows.allSatisfy({ $0.isEmpty }) { return nil }
        var regions: [[Tent]] = [], numbers: [[Tent]: Int] = [:]
        for t in rows.joined() where numbers[t.region] == nil { numbers[t.region] = regions.count; regions.append(t.region) }
        var list = Draft(), data = Draft()
        list.u16(inputs.kept.count); list.u16(regions.count)
        for r in regions { for t in r { for v in [t.start, t.peak, t.end] { list.u16(Int((v * 16384).rounded())) } } }
        // Deltas may go beyond 16 bits, as they can lead from one end of the scale to the other and further.
        data.u16(rows.count); data.u16(0x8000 | regions.count); data.u16(regions.count)
        for i in regions.indices { data.u16(i) }
        for row in rows {
            var values = [Int](repeating: 0, count: regions.count)
            for t in row { values[numbers[t.region]!] &+= rounded(t.delta) }
            for v in values { data.u32(v) }
        }
        var d = Draft()
        d.u16(1); d.u32(12); d.u16(1); d.u32(12 &+ list.count)
        return d.bytes + list.bytes + data.bytes
    }
}
