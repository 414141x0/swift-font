// FontSubsetter/TupleVariations.swift
// The deltas of `gvar` and `cvar`: read, moved to a new design space, and written.

import FontCore

/// Deltas for one region of the design space.
package struct TupleVariation: Sendable {
    /// A number in `VariationRegions.new`.
    package var region: Int
    /// Which points or values move; `nil` means all.
    package var points: [Int]?
    package var x: [Float]
    /// Empty in `cvar`.
    package var y: [Float]
    package init(region: Int, points: [Int]?, x: [Float], y: [Float]) { self.region = region; self.points = points; self.x = x; self.y = y }
}

/// The regions that variations are for, before and after.
package struct VariationRegions: Sendable {
    /// A region in 2.14, as it is in the file.
    package struct Region: Sendable { var peak: [Int]; var start: [Int]; var end: [Int]; var isPlain: Bool; var uses = 0 }
    package private(set) var new: [Region] = []
    private var numbers: [[Int]: Int] = [:]
    /// For regions of the source, by their coordinates and by the number of a shared one: factors and new regions, or -1
    /// for the default itself.
    private var known: [[Int]: Int] = [:], shared: [Int]
    private(set) var parts: [[(scale: Float, region: Int)]] = []
    let limits: AxisLimits, axes: Int, sharedAt: Int
    /// Used up and given back by variations.
    fileprivate var spare: [[Float]] = []

    init(_ limits: AxisLimits, axes: Int, sharedTuples: Int, count: Int) {
        self.limits = limits; self.axes = axes; sharedAt = sharedTuples
        shared = Array(repeating: -1, count: count)
    }

    /// For values that are new, not taken from a font.
    package init(axes: Int) { self.init(AxisLimits(axes: axes), axes: axes, sharedTuples: 0, count: 0) }

    package static func fixed(_ v: Float) -> Int { Int((v * 16384).rounded()) }

    /// Reads the region of a variation, and moves `p` behind it. Returns a number in `parts`.
    mutating func read(_ b: borrowing FontBytes, _ p: inout Int, _ index: Int) -> Int {
        let isShared = index & 0x8000 == 0, hasEnds = index & 0x4000 != 0, number = index & 0xFFF
        if isShared, !hasEnds, number < shared.count, shared[number] >= 0 { return shared[number] }
        var at = sharedAt &+ number &* axes &* 2
        if !isShared { at = p; p &+= axes &* 2 } else if number >= shared.count { at = -1 &<< 40 }
        var key = (0..<axes).map { b.i16(at &+ $0 &* 2) }
        if hasEnds { for i in 0..<axes &* 2 { key.append(b.i16(p &+ i &* 2)) }; p &+= axes &* 4 }
        let n: Int
        if let old = known[key] { n = old } else {
            var region: [Tent] = []
            for i in 0..<axes {
                let peak = Float(key[i]) / 16384
                region.append(hasEnds && peak != 0 ? Tent(Float(key[axes &+ i]) / 16384, peak, Float(key[2 &* axes &+ i]) / 16384) : Tent(min(peak, 0), peak, max(peak, 0)))
            }
            n = parts.count
            known[key] = n
            parts.append(limits.rebase(region).map { part in (part.scale, part.region.allSatisfy { $0.isEverywhere } ? -1 : add(part.region)) })
        }
        if isShared, !hasEnds, number < shared.count { shared[number] = n }
        return n
    }

    package mutating func add(_ r: [Tent]) -> Int {
        let key = r.flatMap { $0.isEverywhere ? [0, 0, 0] : [Self.fixed($0.start), Self.fixed($0.peak), Self.fixed($0.end)] }
        if let n = numbers[key] { return n }
        var out = Region(peak: [], start: [], end: [], isPlain: true)
        for i in r.indices {
            let (a, p, e) = (key[i &* 3], key[i &* 3 &+ 1], key[i &* 3 &+ 2])
            out.start.append(a); out.peak.append(p); out.end.append(e)
            if a != min(p, 0) || e != max(p, 0) { out.isPlain = false }
        }
        numbers[key] = new.count
        new.append(out)
        return new.count &- 1
    }
    package mutating func use(_ list: [TupleVariation]) { for v in list { new[v.region].uses &+= 1 } }

    /// Peaks that several variations use, which `gvar` stores once, and their number for each region, or -1.
    func sharedPeaks() -> (list: [[Int]], numbers: [Int]) {
        var uses: [[Int]: Int] = [:]
        for r in new where r.uses > 0 { uses[r.peak, default: 0] &+= r.uses }
        let often = uses.filter { $0.value > 1 }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.lexicographicallyPrecedes($1.key) }.prefix(4095).map { $0.key }
        return (often, new.map { r in often.firstIndex(of: r.peak) ?? -1 })
    }

    fileprivate mutating func buffer() -> [Float] { spare.popLast() ?? [] }
    /// Takes back what variations that are no longer needed were stored in.
    mutating func recycle(_ v: consuming [Float]) { if spare.count < 64 { v.removeAll(keepingCapacity: true); spare.append(v) } }
}

package enum TupleVariations {
    /// Reads the variations at `at`, whose data offset counts from `base`, and moves them to the new design space.
    /// `count` is how many points or values there are. What goes into the default is added to `x` and `y`. `infer` fills
    /// in the deltas of points that a variation doesn't mention.
    static func read(_ b: borrowing FontBytes, _ at: Int, base: Int, end: Int, count: Int, is2D: Bool, _ regions: inout VariationRegions,
                     _ x: inout [Float], _ y: inout [Float], infer: (inout TupleVariation) -> Void) -> [TupleVariation] {
        let tuples = b.u16(at), n = tuples & 0xFFF, moves = regions.limits.movesDefault
        var p = at &+ 4, data = base &+ b.u16(at &+ 2), rest: [TupleVariation] = []
        var shared: [Int]?, whole: [(region: Int, place: Int)] = []
        if tuples & 0x8000 != 0 { shared = points(b, &data, end) }
        for _ in 0..<n {
            let size = b.u16(p), index = b.u16(p &+ 2)
            p &+= 4
            let source = regions.read(b, &p, index)
            var q = data
            let stop = min(data &+ size, end)
            data &+= size
            if regions.parts[source].isEmpty { continue }
            let mine = index & 0x2000 != 0 ? points(b, &q, stop) : shared, m = mine?.count ?? count
            var v = TupleVariation(region: 0, points: mine, x: regions.buffer(), y: regions.buffer())
            deltas(b, &q, stop, m, &v.x)
            if is2D { deltas(b, &q, stop, m, &v.y) }
            let parts = regions.parts[source]
            // What points in between do depends on the outline at the default, which may be about to change, and on
            // whether two deltas are the same, which rounding may make them.
            if moves || parts.count > 1 || parts[0].scale != 1, v.points != nil { infer(&v) }
            for (k, part) in parts.enumerated() {
                if part.region < 0 {
                    if let points = v.points {
                        for (k, i) in points.enumerated() where i < count { x[i] += v.x[k] * part.scale; if is2D { y[i] += v.y[k] * part.scale } }
                    } else {
                        for i in 0..<min(count, v.x.count) { x[i] += v.x[i] * part.scale }
                        if is2D { for i in 0..<min(count, v.y.count) { y[i] += v.y[i] * part.scale } }
                    }
                    continue
                }
                // Several may have come to lie in the same region.
                if v.points == nil, let same = whole.first(where: { $0.region == part.region })?.place {
                    for i in v.x.indices { rest[same].x[i] += v.x[i] * part.scale }
                    for i in v.y.indices { rest[same].y[i] += v.y[i] * part.scale }
                    continue
                }
                if v.points == nil { whole.append((part.region, rest.count)) }
                var new = v
                if k == parts.count &- 1 { v.x = []; v.y = [] }
                new.region = part.region
                if part.scale != 1 { for i in new.x.indices { new.x[i] *= part.scale }; for i in new.y.indices { new.y[i] *= part.scale } }
                rest.append(new)
            }
            if !v.x.isEmpty { regions.recycle(v.x); regions.recycle(v.y) }
        }
        rest.removeAll { v in !v.x.contains { rounded($0) != 0 } && !v.y.contains { rounded($0) != 0 } }
        return rest
    }

    /// `nil` for all points.
    private static func points(_ b: borrowing FontBytes, _ p: inout Int, _ end: Int) -> [Int]? {
        var n = b.u8(p); p &+= 1
        if n == 0 { return nil }
        if n & 0x80 != 0 { n = (n & 0x7F) &<< 8 | b.u8(p); p &+= 1 }
        var out: [Int] = [], last = 0
        out.reserveCapacity(n)
        while out.count < n, p < end {
            let run = b.u8(p), isWide = run & 0x80 != 0
            p &+= 1
            for _ in 0...run & 0x7F where out.count < n {
                last &+= isWide ? b.u16(p) : b.u8(p)
                p &+= isWide ? 2 : 1
                out.append(last)
            }
        }
        return out
    }

    private static func deltas(_ b: borrowing FontBytes, _ p: inout Int, _ end: Int, _ n: Int, _ out: inout [Float]) {
        var at = p
        out.append(addingCapacity: n) { out in
            while out.count < n, at < end {
                let run = b.u8(at), k = min(run & 0x3F &+ 1, n &- out.count)
                at &+= 1
                switch run & 0xC0 {
                case 0x80: for _ in 0..<k { out.append(0) }
                case 0x40: for _ in 0..<k { out.append(Float(b.i16(at))); at &+= 2 }
                case 0xC0: for _ in 0..<k { out.append(Float(b.i32(at))); at &+= 4 }
                default: for _ in 0..<k { out.append(Float(b.i8(at))); at &+= 1 }
                }
            }
            while out.count < n { out.append(0) }
        }
        p = at
    }

    // MARK: - Writing

    /// Writes all variations of a glyph or of `cvar`, with the offset of the data counting from `prefix` bytes earlier.
    package static func write(_ list: [TupleVariation], _ regions: [VariationRegions.Region], peaks: [Int], prefix: Int = 0) -> [UInt8] {
        var body: [UInt8] = [], heads: [(size: Int, own: Bool)] = []
        let packed = list.map { $0.points.map(pack) ?? [0] }
        // Points that all or many have in common are written once.
        var shared: [UInt8]?, best = 0
        for p in packed {
            let gain = (packed.count { $0 == p } &- 1) &* p.count
            if gain > best { best = gain; shared = p }
        }
        if let shared { body += shared }
        for (i, v) in list.enumerated() {
            let start = body.count, isOwn = packed[i] != shared
            if isOwn { body += packed[i] }
            pack(v.x, &body); pack(v.y, &body)
            heads.append((body.count &- start, isOwn))
        }
        var d = Draft()
        d.u16(list.count | (shared == nil ? 0 : 0x8000)); d.u16(0)
        for (i, v) in list.enumerated() {
            let r = regions[v.region], index = v.region < peaks.count ? peaks[v.region] : -1
            d.u16(heads[i].size)
            d.u16((index >= 0 ? index : 0x8000) | (r.isPlain ? 0 : 0x4000) | (heads[i].own ? 0x2000 : 0))
            if index < 0 { for p in r.peak { d.u16(p) } }
            if !r.isPlain { for t in r.start { d.u16(t) }; for t in r.end { d.u16(t) } }
        }
        d.set16(d.count &+ prefix, at: 2)
        return d.bytes + body
    }

    private static func pack(_ points: [Int]) -> [UInt8] {
        var out: [UInt8] = []
        if points.count < 0x80 { out.append(UInt8(points.count)) } else { out.append(UInt8(0x80 | points.count &>> 8)); out.append(UInt8(points.count & 0xFF)) }
        var i = 0, last = 0
        while i < points.count {
            let isWide = points[i] &- last > 0xFF, head = out.count
            var k = i
            out.append(0)
            while k < points.count, k &- i < 0x80 {
                let step = points[k] &- last
                if (step > 0xFF) != isWide { break }
                if isWide { out.append(UInt8(step &>> 8)) }
                out.append(UInt8(step & 0xFF))
                last = points[k]; k &+= 1
            }
            out[head] = UInt8(k &- i &- 1) | (isWide ? 0x80 : 0)
            i = k
        }
        return out
    }

    private static func pack(_ values: [Float], _ out: inout [UInt8]) {
        @inline(__always) func whole(_ i: Int) -> Int { rounded(values[i]) }
        @inline(__always) func size(_ x: Int) -> Int { x == 0 ? 0 : Int8(exactly: x) != nil ? 1 : Int16(exactly: x) != nil ? 2 : 4 }
        let n = values.count
        var i = 0
        while i < n {
            let kind = size(whole(i))
            var k = i &+ 1
            while k < n, k &- i < 64 {
                let s = size(whole(k))
                if s != kind {
                    // A single small value inside a run costs less than a new run.
                    let next = k &+ 1 < n ? size(whole(k &+ 1)) : -1
                    if !(kind == 1 && s == 0 && next == 1 || kind == 2 && s == 1 && next == 2 || kind == 4 && s < 4 && s > 0) { break }
                }
                k &+= 1
            }
            out.append(UInt8(k &- i &- 1) | (kind == 0 ? 0x80 : kind == 1 ? 0 : kind == 2 ? 0x40 : 0xC0))
            if kind > 0 { for j in i..<k { let x = whole(j); for s in (0..<kind).reversed() { out.append(UInt8(truncatingIfNeeded: x &>> (s &* 8))) } } }
            i = k
        }
    }
}
