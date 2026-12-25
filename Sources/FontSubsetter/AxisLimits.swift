// FontSubsetter/AxisLimits.swift
// Cuts a variable font's design space down, and adjusts deltas to what is left of it.

import FontCore
import FontParser

/// What to do with an axis of a variable font. Values are in the axis's own units, such as 400 for weight.
public enum AxisLimit: Equatable, Sendable {
    /// Fixes the axis at a value and takes it away.
    case pinned(Float)
    /// Fixes the axis where the font has its default.
    case pinnedToDefault
    /// Leaves only part of the axis. The default stays where it was if it is inside and `nil` here.
    case limited(ClosedRange<Float>, default: Float? = nil)
}

/// Where a region of the design space starts, is strongest, and ends, along one axis.
package struct Tent: Equatable, Hashable, BitwiseCopyable, Sendable {
    package var start: Float, peak: Float, end: Float
    package init(_ start: Float, _ peak: Float, _ end: Float) { self.start = start; self.peak = peak; self.end = end }
    package static let everywhere = Tent(0, 0, 0)
    fileprivate var mirrored: Tent { Tent(-end, -peak, -start) }

    package func scalar(at v: Float) -> Float {
        if start > peak || peak > end || start < 0 && end > 0 && peak != 0 || peak == 0 || v == peak { return 1 }
        if v <= start || end <= v { return 0 }
        return v < peak ? (v - start) / (peak - start) : (end - v) / (end - peak)
    }
    package var isEverywhere: Bool { peak == 0 }
    /// Tents that make no sense count as none.
    var checked: Tent { start > peak || peak > end || start < 0 && end > 0 || peak == 0 ? .everywhere : self }
}

struct AxisLimits: Sendable {
    struct Axis: Sendable {
        var tag: Tag
        /// Smallest, default and largest value in user units, before and after.
        var old: SIMD3<Float>, new: SIMD3<Float>
        /// Whether `new` is something else than `old`.
        var isChanged = false
        /// What is left of the old scale from -1 to 1, and what is its middle now. `nil` if that is still all.
        var limit: Tent?
        /// Whether the axis goes.
        var isPinned = false
        /// Whether it stays without making a difference, since only `limit.peak` can come up.
        var isFlat = false
        /// If not 0, the new scale is the old one moved and multiplied by this, so that values worked out by the font
        /// itself can follow. The ends of `limit` may then be anywhere on the new scale.
        var factor: Float = 0
        /// With a `factor`: whether values below and above `limit` come up, and count as its ends.
        var overflows = (below: false, above: false)
        /// How long the parts of the old scale below and above 0 are.
        var lengths: SIMD2<Float> = [1, 1]
        /// The new default in F2Dot14, for looking things up.
        var pin: F2Dot14
    }
    var axes: [Axis]
    /// The axes that are left, by their old numbers.
    var kept: [Int]
    /// Whether tables that depend on the design space can stay as they are.
    var isUntouched: Bool { !axes.contains { $0.limit != nil } }
    /// Whether the axes that people see are others now.
    var isChanged: Bool { axes.contains { $0.isChanged } }
    var isStatic: Bool { kept.isEmpty }
    /// Whether the outlines at the default change.
    var movesDefault: Bool { axes.contains { ($0.limit?.peak ?? 0) != 0 } }
    /// The new default on the old scale.
    var coordinates: [F2Dot14] { axes.map { $0.pin } }

    /// For fonts without axes.
    static let none = AxisLimits()
    private init() { axes = []; kept = [] }
    /// For fonts that are new.
    init(axes count: Int) { axes = []; kept = Array(0..<count) }

    init(_ face: FontFace, _ limits: [(Tag, AxisLimit)]) throws(FontError) {
        var list: [Axis] = []
        for a in face.axes {
            let old = SIMD3(a.minimum, a.defaultValue, a.maximum)
            var new = old, isPinned = false
            if let (_, l) = limits.last(where: { $0.0 == a.tag }) {
                func inside(_ v: Float) -> Float { min(max(v, old.x), old.z) }
                switch l {
                case .pinned(let v): new = SIMD3(repeating: inside(v)); isPinned = true
                case .pinnedToDefault: new = SIMD3(repeating: old.y); isPinned = true
                case .limited(let r, let d):
                    let lo = inside(r.lowerBound), hi = inside(r.upperBound)
                    new = SIMD3(lo, min(max(d ?? old.y, lo), hi), hi)
                    isPinned = lo == hi
                }
            }
            list.append(Axis(tag: a.tag, old: old, new: new, isChanged: isPinned || new != old, limit: nil, isPinned: isPinned, lengths: [old.y - old.x, old.z - old.y], pin: F2Dot14(rawValue: 0)))
        }
        // The font's own mapping gives the ends on the scale from -1 to 1.
        func normalized(_ pick: (Axis) -> Float) -> [F2Dot14] { face.normalizedCoordinates(for: list.map { ($0.tag, pick($0)) }) }
        let lo = normalized { $0.new.x }, mid = normalized { $0.new.y }, hi = normalized { $0.new.z }
        for i in list.indices where i < mid.count {
            list[i].pin = mid[i]
            if list[i].isChanged { list[i].limit = Tent(lo[i].asFloat, mid[i].asFloat, hi[i].asFloat) }
        }
        axes = list
        kept = list.indices.filter { !list[$0].isPinned }
    }

    /// Variable composites can set axes that `fvar` doesn't have. They stay as they are.
    mutating func addHidden(upTo count: Int) {
        while axes.count < count {
            kept.append(axes.count)
            axes.append(Axis(tag: Tag(rawValue: 0), old: .zero, new: .zero, limit: nil, pin: F2Dot14(rawValue: 0)))
        }
    }

    /// Makes the new scale one that is straight on both sides of 0, for tables that can't bend it. `avar` has to do that then.
    mutating func straighten() { for i in axes.indices { axes[i].lengths = [1, 1] } }

    /// Turns a region of the old space, one tent per old axis, into regions of the new space with a factor for each.
    func rebase(_ region: [Tent]) -> [(scale: Float, region: [Tent])] {
        var result: [(scale: Float, region: [Tent])] = [(1, [])]
        for (i, axis) in axes.enumerated() {
            let tent = i < region.count ? region[i] : .everywhere
            guard let limit = axis.limit else { for k in result.indices { result[k].region.append(tent) }; continue }
            if axis.isPinned || axis.isFlat {
                let s = tent.scalar(at: limit.peak)
                if s == 0 { return [] }
                for k in result.indices { result[k].scale *= s; if axis.isFlat { result[k].region.append(.everywhere) } }
                continue
            }
            if tent.isEverywhere { for k in result.indices { result[k].region.append(.everywhere) }; continue }
            let parts = Self.solve(tent, limit)
            var next: [(scale: Float, region: [Tent])] = []
            for r in result {
                for p in parts where p.scale != 0 {
                    // A peak at the old default is something else than no tent at all.
                    var t = p.tent == .everywhere ? p.tent : Tent(rescale(p.tent.start, axis), rescale(p.tent.peak, axis), rescale(p.tent.end, axis))
                    if axis.factor != 0, p.tent != .everywhere {
                        // What is strongest at an end of what comes up mustn't break off right behind it, or rounding would do harm.
                        if p.tent.peak == limit.end, t.peak < 1 - 1 / 16384, t.peak > 0 {
                            t.end = 1
                            if axis.overflows.above { next.append((r.scale * p.scale, r.region + [Tent(t.peak, 1, 1)])) }
                        }
                        if p.tent.peak == limit.start, t.peak > -1 + 1 / 16384, t.peak < 0 {
                            t.start = -1
                            if axis.overflows.below { next.append((r.scale * p.scale, r.region + [Tent(-1, -1, t.peak)])) }
                        }
                    }
                    next.append((r.scale * p.scale, r.region + [t]))
                }
            }
            result = next
        }
        return result
    }

    /// From the old scale to the new one, both from -1 to 1.
    func rescale(_ v: Float, _ axis: Axis) -> Float {
        guard let l = axis.limit else { return v }
        if axis.factor != 0 { return (min(max(v, l.start), l.end) - l.peak) * axis.factor }
        // Below and above the default, units have different lengths.
        return Self.rescale(v, l, below: axis.lengths.x, above: axis.lengths.y)
    }

    /// What a condition on an axis comes to, in 2.14 before and after.
    enum Condition { case always, never, range(ClosedRange<Int>) }
    func condition(_ axis: Int, _ lo: Int, _ hi: Int) -> Condition {
        guard axis < axes.count, let limit = axes[axis].limit else { return lo > hi ? .never : .range(lo...hi) }
        let a = axes[axis]
        if a.isPinned || a.isFlat { return lo <= Int(a.pin.rawValue) && Int(a.pin.rawValue) <= hi ? .always : .never }
        let low = max(Float(lo) / 16384, limit.start), high = min(Float(hi) / 16384, limit.end)
        if low > high { return .never }
        if low == limit.start, high == limit.end { return .always }
        func whole(_ v: Float) -> Int { Int((rescale(v, a) * 16384).rounded()) }
        return .range(min(low == limit.start ? -16384 : whole(low), whole(high))...(high == limit.end ? 16384 : max(whole(low), whole(high))))
    }
    private static func rescale(_ value: Float, _ l: Tent, below: Float, above: Float) -> Float {
        let v = min(max(value, l.start), l.end)
        if v == l.peak { return 0 }
        if l.peak < 0 { return -rescale(-v, l.mirrored, below: above, above: below) }
        if v > l.peak { return l.end > l.peak ? (v - l.peak) / (l.end - l.peak) : 1 }
        if l.start >= 0 { return l.peak > l.start ? (v - l.peak) / (l.peak - l.start) : -1 }
        let whole = below * -l.start + above * l.peak
        if whole == 0 { return 0 }
        return -(v >= 0 ? (l.peak - v) * above : -v * below + above * l.peak) / whole
    }

    /// Splits a tent into tents that add up to it inside `limit`. Their peaks are inside `limit` too, and one that is
    /// everywhere stands for what has to go into the new default.
    ///
    /// On each side of the new default, the tent is a line with a few corners. What a line with corners differs from its start by is a sum of tents,
    /// one with its peak at each corner and its feet at the corners next to it.
    private static func solve(_ tent: Tent, _ limit: Tent) -> [(scale: Float, tent: Tent)] {
        let step: Float = 1 / 16384, peak = tent.peak, middle = limit.peak
        // Where a side is upright, it gets a corner just behind.
        let lower = min(tent.start, peak - step), upper = max(tent.end, peak + step)
        func height(_ v: Float) -> Float { v <= lower || v >= upper ? 0 : v < peak ? (v - lower) / (peak - lower) : (upper - v) / (upper - peak) }
        let first = height(middle)
        var out: [(scale: Float, tent: Tent)] = first == 0 ? [] : [(first, .everywhere)]
        for end in [limit.start, limit.end] where end != middle {
            let isUp = end > middle, inner = (isUp ? [lower, peak, upper] : [upper, peak, lower]).filter { isUp ? $0 > middle && $0 < end : $0 < middle && $0 > end }
            let corners = [middle] + inner + [end]
            for i in 1..<corners.count {
                let scale = height(corners[i]) - first, a = corners[i &- 1], b = corners[min(i &+ 1, corners.count &- 1)]
                if scale != 0 { out.append((scale, Tent(min(a, b), corners[i], max(a, b)))) }
            }
        }
        return out
    }
}

/// Values that no font has, such as infinity, become some number or other.
@inline(__always)
package func rounded(_ v: Float) -> Int { v.magnitude < 1e12 ? Int((v + 0.5).rounded(.down)) : 0 }

/// Rows of deltas picked from an item variation store, and rewritten for a new design space.
package struct VariationRows: Sendable {
    /// Rows with the same columns, one behind the other.
    private struct Group: Sendable {
        /// The region that each column is for.
        var columns: [Int]
        var rows: [Int32] = [], count = 0
        /// Open addressing; one more than the number of the row, or 0.
        var table = [Int32](repeating: 0, count: 64)

        /// The number of a row, which may be there already.
        mutating func add(_ row: [Int32]) -> Int {
            let n = columns.count
            func hash(_ at: (Int) -> Int32) -> Int { var h: UInt64 = 0x9E37_79B9; for i in 0..<n { h = (h ^ UInt64(UInt32(bitPattern: at(i)))) &* 0x9FB2_1C65_1E98_DF25; h ^= h &>> 32 }; return Int(truncatingIfNeeded: h & 0x7FFF_FFFF) }
            var i = hash { row[$0] } & (table.count &- 1)
            next: while table[i] != 0 {
                let base = (Int(table[i]) &- 1) &* n
                for k in 0..<n where rows[base &+ k] != row[k] { i = (i &+ 1) & (table.count &- 1); continue next }
                return Int(table[i]) &- 1
            }
            rows.append(contentsOf: row)
            count &+= 1
            table[i] = Int32(count)
            if count &* 2 >= table.count {
                table = [Int32](repeating: 0, count: table.count &* 4)
                for r in 0..<count {
                    var i = hash { rows[r &* n &+ $0] } & (table.count &- 1)
                    while table[i] != 0 { i = (i &+ 1) & (table.count &- 1) }
                    table[i] = Int32(r &+ 1)
                }
            }
            return count &- 1
        }
    }
    /// A group of the source.
    private struct Source: Sendable {
        var data: Int, count: Int, isLong: Bool, wide: Int, columns: Int
        /// Where its rows begin in `known`.
        var first: Int
        var group = -1
        /// Whether the new columns are the same as the old.
        var isSame = false
        /// For each column, what becomes of it: a factor and a new column, or -1 for the default itself.
        var parts: [[(scale: Float, column: Int)]] = []
    }

    private let store: Int, limits: AxisLimits
    private var regions: [[Tent]] = []
    private var groups: [Group] = [], sources: [Source] = []
    /// For each region of the source, the same as in `Source.parts`, but with the numbers of regions.
    private var rebased: [[(scale: Float, region: Int)]] = []
    /// For each row of the source: its new number, -1 if it has none, and what it adds to the default.
    private var known: [(index: Int, shift: Int32)] = []
    private var row: [Int32] = [], sums: [Float] = []

    /// For rows that are new, not taken from a font.
    package init(axes: Int) { store = 0; limits = AxisLimits(axes: axes) }
    /// Adds a row of whole deltas, each for a region. `nil` if nothing varies.
    package mutating func add(_ deltas: [(region: [Tent], value: Int)]) -> Int? {
        var columns: [Int] = [], row: [Int32] = []
        for d in deltas where d.value != 0 {
            let r = regions.firstIndex(of: d.region) ?? regions.count
            if r == regions.count { regions.append(d.region) }
            columns.append(r); row.append(Int32(clamping: d.value))
        }
        if row.isEmpty { return nil }
        let g = groups.lastIndex { $0.columns == columns && $0.count < 0xFFFE } ?? groups.count
        if g == groups.count { groups.append(Group(columns: columns)) }
        return g &<< 16 | groups[g].add(row)
    }

    var isEmpty: Bool { groups.isEmpty }
    /// How many rows there are in the source.
    var rowCount: Int { known.count }

    init(_ b: borrowing FontBytes, store: Int, _ limits: AxisLimits) {
        self.store = store; self.limits = limits
        let list = store &+ b.u32(store &+ 2), axes = b.u16(list), count = b.fit(b.u16(list &+ 2), list &+ 4, max(1, axes &* 6))
        guard store > 0, b.u32(store &+ 2) > 0 else { return }
        var numbers: [[Tent]: Int] = [:]
        for r in 0..<count {
            var tents: [Tent] = []
            for a in 0..<max(axes, limits.axes.count) {
                let at = list &+ 4 &+ (r &* axes &+ a) &* 6
                func v(_ i: Int) -> Float { Float(b.i16(at &+ i)) / 16384 }
                tents.append(a < axes ? Tent(v(0), v(2), v(4)) : .everywhere)
            }
            rebased.append(limits.rebase(tents).map { part in
                if part.region.allSatisfy({ $0.isEverywhere }) { return (part.scale, -1) }
                // What can't be told apart in the file is the same.
                let region = part.region.map { t -> Tent in
                    func q(_ v: Float) -> Float { (v * 16384).rounded() / 16384 }
                    return t.isEverywhere ? .everywhere : Tent(q(t.start), q(t.peak), q(t.end))
                }
                if let n = numbers[region] { return (part.scale, n) }
                numbers[region] = regions.count
                regions.append(region)
                return (part.scale, regions.count &- 1)
            })
        }
        var rows = 0, columns = 0
        for i in 0..<b.fit(b.u16(store &+ 6), store &+ 8, 4) {
            let data = store &+ b.u32(store &+ 8 &+ i &* 4), words = b.u16(data &+ 2), n = b.u16(data &+ 4)
            // Rows without columns take no room, so their number says nothing about the size of the file.
            // Nor can all of them together take more room than there is.
            columns &+= n
            let count = data > store && n > 0 && rows &+ b.u16(data) <= b.count && columns <= b.count ? b.u16(data) : 0
            sources.append(Source(data: data, count: count, isLong: words & 0x8000 != 0, wide: min(words & 0x7FFF, n), columns: n, first: rows))
            rows &+= count
        }
        known = Array(repeating: (-2, 0), count: rows)
    }

    /// The number of a row among all of the source.
    @inline(__always)
    func slot(_ outer: Int, _ inner: Int) -> Int? { outer < sources.count && inner < sources[outer].count ? sources[outer].first &+ inner : nil }

    /// Takes over one row. Returns its new number (group and row in 16 bits each), or `nil` if nothing varies any more,
    /// and what has to be added to the value that it belongs to.
    mutating func take(_ b: borrowing FontBytes, outer: Int, inner: Int) -> (index: Int?, shift: Int) {
        guard let slot = slot(outer, inner) else { return (nil, 0) }
        if known[slot].index == -2 { known[slot] = read(b, outer, inner) }
        let k = known[slot]
        return (k.index < 0 ? nil : k.index, Int(k.shift))
    }

    private mutating func open(_ b: borrowing FontBytes, _ outer: Int) {
        var columns: [Int] = []
        sources[outer].parts = (0..<sources[outer].columns).map { c in
            let r = b.u16(sources[outer].data &+ 6 &+ c &* 2)
            return (r < rebased.count ? rebased[r] : []).map { p in
                if p.region < 0 { return (p.scale, -1) }
                if let k = columns.firstIndex(of: p.region) { return (p.scale, k) }
                columns.append(p.region)
                return (p.scale, columns.count &- 1)
            }
        }
        sources[outer].isSame = sources[outer].parts.indices.allSatisfy { let p = sources[outer].parts[$0]; return p.count == 1 && p[0].scale == 1 && p[0].column == $0 }
        sources[outer].group = groups.count
        groups.append(Group(columns: columns))
    }

    private mutating func read(_ b: borrowing FontBytes, _ outer: Int, _ inner: Int) -> (index: Int, shift: Int32) {
        // A group holds as many rows as 16 bits can count.
        if sources[outer].group < 0 || groups[sources[outer].group].count >= 0xFFFE { open(b, outer) }
        let s = sources[outer], n = s.columns, wide = s.wide, isLong = s.isLong, size = isLong ? 2 : 1, g = s.group
        var at = s.data &+ 6 &+ n &* 2 &+ inner &* ((n &+ wide) &* size), shift: Float = 0, isZero = true
        row.removeAll(keepingCapacity: true)
        if s.isSame {
            var any = 0
            for c in 0..<n {
                let d: Int
                if c < wide { d = isLong ? b.i32(at) : b.i16(at); at &+= 2 &* size } else { d = isLong ? b.i16(at) : b.i8(at); at &+= size }
                any |= d
                row.append(Int32(truncatingIfNeeded: d))
            }
            return (any == 0 ? -1 : g &<< 16 | groups[g].add(row), 0)
        }
        sums.removeAll(keepingCapacity: true)
        for _ in groups[g].columns.indices { sums.append(0) }
        for c in 0..<n {
            let d: Int
            if c < wide { d = isLong ? b.i32(at) : b.i16(at); at &+= 2 &* size } else { d = isLong ? b.i16(at) : b.i8(at); at &+= size }
            if d == 0 { continue }
            for p in s.parts[c] { if p.column < 0 { shift += Float(d) * p.scale } else { sums[p.column] += Float(d) * p.scale } }
        }
        for v in sums { let d = Int32(clamping: rounded(v)); if d != 0 { isZero = false }; row.append(d) }
        return (isZero ? -1 : g &<< 16 | groups[g].add(row), Int32(clamping: rounded(shift)))
    }

    /// The number of a row in which nothing varies.
    mutating func zero() -> Int {
        let g = groups.firstIndex { $0.count < 0xFFFF } ?? 0
        return g &<< 16 | groups[g].add(Array(repeating: 0, count: groups[g].columns.count))
    }

    /// The new store, or `nil` if nothing in it is used.
    package func write(_ graph: inout TableGraph) -> TableGraph.ID? {
        guard groups.contains(where: { $0.count > 0 }) else { return nil }
        // Regions and columns nobody uses go.
        var numbers = [Int](repeating: -1, count: regions.count), used: [Int] = [], widths: [[Int]] = []
        for g in groups {
            // 0 for bytes, 1 for 16 bits, 2 for more; -1 for nothing but zeros.
            var w = [Int](repeating: -1, count: g.columns.count)
            for r in 0..<g.count { for c in w.indices {
                let v = g.rows[r &* w.count &+ c]
                if v != 0 { w[c] = max(w[c], Int8(exactly: v) != nil ? 0 : Int16(exactly: v) != nil ? 1 : 2) }
            } }
            for (c, r) in g.columns.enumerated() where w[c] >= 0 && numbers[r] < 0 { numbers[r] = 0; used.append(r) }
            widths.append(w)
        }
        used.sort()
        for (i, r) in used.enumerated() { numbers[r] = i }
        var list = Draft()
        list.u16(limits.kept.count); list.u16(used.count)
        for r in used { for t in regions[r] { for v in [t.start, t.peak, t.end] { list.u16(Int((v * 16384).rounded())) } } }
        var store = Draft()
        store.u16(1); store.link(graph.add(list), width: 4); store.u16(groups.count)
        for (g, w) in zip(groups, widths) { store.link(Self.write(g, w, numbers, &graph), width: 4) }
        return graph.add(store)
    }

    private static func write(_ g: Group, _ widths: [Int], _ numbers: [Int], _ graph: inout TableGraph) -> TableGraph.ID {
        // Columns that need more room come first.
        let isLong = widths.contains(2), limit = isLong ? 2 : 1
        let order = widths.indices.filter { widths[$0] >= limit } + widths.indices.filter { widths[$0] >= 0 && widths[$0] < limit }
        let wide = widths.count { $0 >= limit }
        var d = Draft()
        d.u16(g.count); d.u16(wide | (isLong ? 0x8000 : 0)); d.u16(order.count)
        for c in order { d.u16(numbers[g.columns[c]]) }
        for r in 0..<g.count {
            for (k, c) in order.enumerated() {
                let v = Int(g.rows[r &* widths.count &+ c])
                if k < wide { isLong ? d.u32(v) : d.u16(v) } else { isLong ? d.u16(v) : d.u8(v) }
            }
        }
        return graph.add(d)
    }
}

/// A `DeltaSetIndexMap`: which row belongs to each glyph.
package func writeIndexMap(_ rows: [Int?]) -> Draft {
    // The last entry holds for all that follow.
    var rows = rows.map { $0 ?? 0xFFFF_FFFF }
    while rows.count > 1, rows[rows.count &- 1] == rows[rows.count &- 2] { rows.removeLast() }
    var inner = 1, outer = 0
    for r in rows where r != 0xFFFF_FFFF { inner = max(inner, 16 &- UInt16(r & 0xFFFF).leadingZeroBitCount); outer = max(outer, 16 &- UInt16(r &>> 16).leadingZeroBitCount) }
    if rows.contains(0xFFFF_FFFF) { inner = 16; outer = 16 }
    let size = max(1, (inner &+ outer &+ 7) / 8)
    var d = Draft()
    d.u8(rows.count > 0xFFFF ? 1 : 0)
    d.u8((size &- 1) &<< 4 | (inner &- 1))
    if rows.count > 0xFFFF { d.u32(rows.count) } else { d.u16(rows.count) }
    for r in rows {
        let v = (r &>> 16) &<< inner | r & ((1 &<< inner) &- 1)
        for k in (0..<size).reversed() { d.u8(v &>> (k &* 8)) }
    }
    return d
}
