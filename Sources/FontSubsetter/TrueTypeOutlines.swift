// FontSubsetter/TrueTypeOutlines.swift
// `glyf`, `loca` and `gvar`.

import FontCore

/// Advance widths and heights and where glyphs begin, by new glyph.
package struct SubsetMetrics: Sendable {
    package var advance: [Int], bearing: [Int]
    package init(advance: [Int], bearing: [Int]) { self.advance = advance; self.bearing = bearing }
    /// Horizontal or vertical metrics of the glyphs that stay.
    init(_ b: borrowing FontBytes, table: Int, length: Int, long: Int, _ glyphs: GlyphMap) {
        advance = []; bearing = []
        for g in glyphs.old {
            if g < 0 || long == 0 { advance.append(0); bearing.append(0); continue }
            let g = Int(g), at = g < long ? g &* 4 &+ 2 : long &* 4 &+ (g &- long) &* 2
            advance.append(b.u16(table &+ min(g, long &- 1) &* 4))
            bearing.append(at &+ 2 <= length ? b.i16(table &+ at) : 0)
        }
    }
    /// The table, and how many entries have an advance.
    package func write() -> (table: [UInt8], long: Int) {
        var long = advance.count
        while long > 1, advance[long &- 1] == advance[long &- 2] { long &-= 1 }
        var d = Draft()
        for i in advance.indices { if i < long { d.u16(max(0, min(0xFFFF, advance[i]))) }; d.u16(max(-32768, min(32767, bearing[i]))) }
        return (d.bytes, long)
    }
}

package struct TrueTypeOutlines {
    private let glyf: Range<Int>, loca: Range<Int>, isLong: Bool
    private let gvar: Range<Int>?
    private let axes: Int

    init(glyf: Range<Int>, loca: Range<Int>, isLong: Bool, gvar: Range<Int>?, axes: Int) {
        self.glyf = glyf; self.loca = loca; self.isLong = isLong; self.gvar = gvar; self.axes = axes
    }

    private func range(_ b: borrowing FontBytes, _ g: Int) -> Range<Int>? {
        let size = isLong ? 4 : 2, p = loca.lowerBound &+ g &* size
        guard p &+ 2 &* size <= loca.upperBound else { return nil }
        let start = glyf.lowerBound &+ (isLong ? b.u32(p) : b.u16(p) &* 2), end = glyf.lowerBound &+ (isLong ? b.u32(p &+ 4) : b.u16(p &+ 2) &* 2)
        return start &+ 10 <= end && end <= glyf.upperBound ? start..<end : nil
    }

    private struct Component { var at: Int; var flags: Int; var glyph: Int; var arguments: (Int, Int); var next: Int }
    private static func component(_ b: borrowing FontBytes, _ p: Int) -> Component {
        let flags = b.u16(p), isWord = flags & 1 != 0, isOffset = flags & 2 != 0
        let x = isWord ? (isOffset ? b.i16(p &+ 4) : b.u16(p &+ 4)) : (isOffset ? b.i8(p &+ 4) : b.u8(p &+ 4))
        let y = isWord ? (isOffset ? b.i16(p &+ 6) : b.u16(p &+ 6)) : (isOffset ? b.i8(p &+ 5) : b.u8(p &+ 5))
        let scale = flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0
        return Component(at: p, flags: flags, glyph: b.u16(p &+ 2), arguments: (x, y), next: p &+ (isWord ? 8 : 6) &+ scale)
    }

    /// Adds the glyphs that composite glyphs are made of.
    func close(_ b: borrowing FontBytes, _ glyphs: inout Bits) {
        var stack = glyphs.elements
        while let g = stack.popLast() {
            guard let r = range(b, g), b.i16(r.lowerBound) < 0 else { continue }
            var p = r.lowerBound &+ 10
            while p &+ 6 <= r.upperBound {
                let c = Self.component(b, p)
                if glyphs.insert(c.glyph) { stack.append(c.glyph) }
                p = c.next
                if c.flags & 0x20 == 0 { break }
            }
        }
    }

    // MARK: - Writing

    struct Result { var glyf: [UInt8] = []; var loca: [UInt8] = []; var isLong = false; var gvar: [UInt8]?; var box: Rect2D = .empty }

    func write(_ b: borrowing FontBytes, _ glyphs: GlyphMap, _ limits: AxisLimits, keepsHints: Bool, _ horizontal: inout SubsetMetrics, _ vertical: inout SubsetMetrics?) -> Result {
        var result = Result(), offsets = [0], variations: [[TupleVariation]] = [], raw: [Range<Int>?] = []
        var corners = [(left: Int, top: Int)](repeating: (0, 0), count: glyphs.count)
        let changes = !limits.isUntouched, moves = limits.movesDefault
        var regions = VariationRegions(limits, axes: axes, sharedTuples: gvar.map { $0.lowerBound &+ b.u32($0.lowerBound &+ 8) } ?? 0, count: gvar.map { b.u16($0.lowerBound &+ 6) } ?? 0)
        // Storage that all glyphs use in turn.
        if !moves { result.glyf.reserveCapacity(glyphs.old.reduce(0) { $0 &+ ($1 < 0 ? 0 : (range(b, Int($1))?.count ?? 0) &+ 1) }) }
        offsets.reserveCapacity(glyphs.count &+ 1)
        var glyph = GlyphPoints(), dx: [Float] = [], dy: [Float] = [], optimizer = DeltaOptimizer()
        for (n, old) in glyphs.old.enumerated() {
            defer {
                if result.glyf.count & 1 != 0 { result.glyf.append(0) }
                offsets.append(result.glyf.count)
            }
            guard old >= 0 else { if changes { variations.append([]) } else { raw.append(nil) }; continue }
            let r = range(b, Int(old)), data = gvarRange(b, Int(old))
            guard changes, gvar != nil, let data else {
                if let r { Self.copy(b, r, glyphs, keepsHints: keepsHints, &result.glyf) }
                if moves, let r { corners[n].left = b.i16(r.lowerBound &+ 2) &- horizontal.bearing[n]; if let vertical { corners[n].top = b.i16(r.lowerBound &+ 8) &+ vertical.bearing[n] } }
                if changes { variations.append([]) } else { raw.append(data) }
                continue
            }
            glyph.load(b, r, keepsHints: keepsHints)
            // Four more points say where the glyph begins and ends.
            let pointCount = glyph.x.count
            let left = Float(r.map { b.i16($0.lowerBound &+ 2) } ?? 0) - Float(horizontal.bearing[n])
            glyph.x.append(left); glyph.x.append(left + Float(horizontal.advance[n])); glyph.x.append(0); glyph.x.append(0)
            glyph.y.append(0); glyph.y.append(0)
            if let vertical {
                let top = Float(r.map { b.i16($0.lowerBound &+ 8) } ?? 0) + Float(vertical.bearing[n])
                glyph.y.append(top); glyph.y.append(top - Float(vertical.advance[n]))
            } else { glyph.y.append(0); glyph.y.append(0) }
            let count = pointCount &+ 4
            dx.removeAll(keepingCapacity: true); dx.append(contentsOf: repeatElement(0, count: count))
            dy.removeAll(keepingCapacity: true); dy.append(contentsOf: repeatElement(0, count: count))
            var rest = TupleVariations.read(b, data.lowerBound, base: data.lowerBound, end: data.upperBound, count: count, is2D: true, &regions, &dx, &dy) {
                Self.infer(&$0, glyph.x, glyph.y, glyph.ends)
            }
            if moves {
                for i in 0..<count { glyph.x[i] = Float(rounded(glyph.x[i] + dx[i])); glyph.y[i] = Float(rounded(glyph.y[i] + dy[i])) }
                corners[n] = (Int(glyph.x[pointCount]), Int(glyph.y[pointCount &+ 2]))
                horizontal.advance[n] = Int(glyph.x[pointCount &+ 1] - glyph.x[pointCount])
                if vertical != nil { vertical!.advance[n] = Int(glyph.y[pointCount &+ 2] - glyph.y[pointCount &+ 3]) }
            }
            // Deltas are inferred from the outline as it is written.
            for i in rest.indices { optimizer.shorten(&rest[i], glyph.x, glyph.y, glyph.ends) }
            if let r {
                if moves {
                    glyph.write(b, glyphs, &result.glyf)
                    if !glyph.isComposite, let box = glyph.box {
                        horizontal.bearing[n] = box.0 &- corners[n].left
                        if vertical != nil { vertical!.bearing[n] = corners[n].top &- box.3 }
                    }
                } else { Self.copy(b, r, glyphs, keepsHints: keepsHints, &result.glyf) }
            }
            if !limits.isStatic { regions.use(rest); variations.append(rest) }
        }
        if limits.movesDefault { fixComposites(&result, offsets, corners, &horizontal, &vertical) }
        // Short offsets hold half the value.
        result.isLong = result.glyf.count > 0x1FFFE
        result.loca.reserveCapacity(offsets.count &* 4)
        for o in offsets { result.isLong ? result.loca.put32(o) : result.loca.put16(o / 2) }
        if gvar != nil, !limits.isStatic { result.gvar = changes ? Self.writeVariations(variations, regions) : copyVariations(b, raw) }
        return result
    }

    /// The boxes of composite glyphs depend on their parts, which may come later in the table.
    private func fixComposites(_ r: inout Result, _ offsets: [Int], _ corners: [(left: Int, top: Int)], _ horizontal: inout SubsetMetrics, _ vertical: inout SubsetMetrics?) {
        let bytes = r.glyf
        let b = FontBytes(bytes.span.bytes)
        typealias Box = SIMD4<Float>
        /// Smallest x and y, and largest, with the sign changed so that they can be compared at once.
        var boxes = [Box?](repeating: nil, count: offsets.count), isKnown = [Bool](repeating: false, count: offsets.count)
        func isEmpty(_ g: Int) -> Bool { g &+ 1 >= offsets.count || offsets[g] >= offsets[g &+ 1] }
        /// All points, for parts that are turned or that are attached to each other by points.
        func points(_ g: Int, _ depth: Int) -> (x: [Float], y: [Float]) {
            guard !isEmpty(g), depth < 8 else { return ([], []) }
            let range = offsets[g]..<offsets[g &+ 1]
            var glyph = GlyphPoints()
            glyph.load(b, range, keepsHints: false)
            if !glyph.isComposite { return (glyph.x, glyph.y) }
            var x: [Float] = [], y: [Float] = [], p = range.lowerBound &+ 10
            while p < range.upperBound {
                let c = Self.component(b, p), part = points(c.glyph, depth &+ 1)
                var m: (Float, Float, Float, Float) = (1, 0, 0, 1)
                let q = p &+ (c.flags & 1 != 0 ? 8 : 6)
                func f(_ i: Int) -> Float { Float(b.i16(q &+ i &* 2)) / 16384 }
                if c.flags & 8 != 0 { m = (f(0), 0, 0, f(0)) } else if c.flags & 0x40 != 0 { m = (f(0), 0, 0, f(1)) } else if c.flags & 0x80 != 0 { m = (f(0), f(1), f(2), f(3)) }
                var px: [Float] = [], py: [Float] = []
                for i in part.x.indices { px.append(part.x[i] * m.0 + part.y[i] * m.2); py.append(part.x[i] * m.1 + part.y[i] * m.3) }
                var dx = Float(c.arguments.0), dy = Float(c.arguments.1)
                if c.flags & 2 == 0 {
                    let i = c.arguments.0, k = c.arguments.1
                    if i < x.count, k < px.count { dx = x[i] - px[k]; dy = y[i] - py[k] } else { dx = 0; dy = 0 }
                }
                for i in px.indices { x.append(px[i] + dx); y.append(py[i] + dy) }
                p = c.next
                if c.flags & 0x20 == 0 { break }
            }
            return (x, y)
        }
        func box(_ g: Int, _ depth: Int) -> Box? {
            if isEmpty(g) || depth > 8 { return nil }
            if isKnown[g] { return boxes[g] }
            var all: Box?
            if b.i16(offsets[g]) >= 0 {
                let p = offsets[g] &+ 2
                all = Box(Float(b.i16(p)), Float(b.i16(p &+ 2)), -Float(b.i16(p &+ 4)), -Float(b.i16(p &+ 6)))
            } else {
                var p = offsets[g] &+ 10, isPlain = true
                while p < offsets[g &+ 1] {
                    let c = Self.component(b, p)
                    if c.flags & 2 == 0 || c.flags & 0xC8 != 0 { isPlain = false; break }
                    if let part = box(c.glyph, depth &+ 1) {
                        let dx = Float(c.arguments.0), dy = Float(c.arguments.1), moved = part + Box(dx, dy, -dx, -dy)
                        all = all.map { pointwiseMin($0, moved) } ?? moved
                    }
                    p = c.next
                    if c.flags & 0x20 == 0 { break }
                }
                if !isPlain {
                    let (x, y) = points(g, 0)
                    all = nil
                    for i in x.indices { let v = Box(x[i], y[i], -x[i], -y[i]); all = all.map { pointwiseMin($0, v) } ?? v }
                }
            }
            isKnown[g] = true; boxes[g] = all
            return all
        }
        for g in 0..<offsets.count &- 1 where !isEmpty(g) {
            guard let all = box(g, 0) else { continue }
            let (x0, y0, x1, y1) = (all.x, all.y, -all.z, -all.w)
            r.box.include(Point2D(x: x0, y: y0)); r.box.include(Point2D(x: x1, y: y1))
            if b.i16(offsets[g]) >= 0 { continue }
            var d = Draft()
            for v in [x0, y0, x1, y1] { d.u16(rounded(v)) }
            for i in 0..<8 { r.glyf[offsets[g] &+ 2 &+ i] = d.bytes[i] }
            horizontal.bearing[g] = rounded(x0) &- corners[g].left
            if vertical != nil { vertical!.bearing[g] = corners[g].top &- rounded(y1) }
        }
    }

    /// Copies a glyph as it is, but for the numbers of its parts and for its instructions.
    private static func copy(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap, keepsHints: Bool, _ out: inout [UInt8]) {
        let n = b.i16(r.lowerBound), start = out.count
        if n >= 0 {
            let p = r.lowerBound &+ 10 &+ n &* 2, code = b.u16(p), end = GlyphPoints.end(b, r) ?? r.upperBound
            if keepsHints || code == 0 { out.append(b, r.lowerBound..<end); return }
            out.append(b, r.lowerBound..<p); out.append(0); out.append(0)
            if p &+ 2 &+ code <= end { out.append(b, p &+ 2 &+ code..<end) }
            return
        }
        func set(_ v: Int, _ at: Int) { out[start &+ at &- r.lowerBound] = UInt8(truncatingIfNeeded: v &>> 8); out[start &+ at &- r.lowerBound &+ 1] = UInt8(truncatingIfNeeded: v) }
        var p = r.lowerBound &+ 10, hasCode = false
        out.append(b, r)
        while p &+ 6 <= r.upperBound {
            let c = component(b, p)
            if c.flags & 0x100 != 0 { hasCode = true }
            if !keepsHints { set(c.flags & ~0x100, p) }
            set(glyphs[old: c.glyph] ?? 0, p &+ 2)
            p = c.next
            if c.flags & 0x20 == 0 { break }
        }
        let end = hasCode && keepsHints ? p &+ 2 &+ b.u16(p) : p
        if end < r.upperBound { out.removeLast(r.upperBound &- end) }
    }

    // MARK: - Variations

    private func gvarRange(_ b: borrowing FontBytes, _ g: Int) -> Range<Int>? {
        guard let gvar, g < b.u16(gvar.lowerBound &+ 12) else { return nil }
        let isLong = b.u16(gvar.lowerBound &+ 14) & 1 != 0, data = gvar.lowerBound &+ b.u32(gvar.lowerBound &+ 16), p = gvar.lowerBound &+ 20 &+ g &* (isLong ? 4 : 2)
        let start = data &+ (isLong ? b.u32(p) : b.u16(p) &* 2), end = data &+ (isLong ? b.u32(p &+ 4) : b.u16(p &+ 2) &* 2)
        return start < end && end <= gvar.upperBound ? start..<end : nil
    }

    /// Puts together a `gvar` table from the data of each glyph.
    private static func assemble(_ data: [[UInt8]], axes: Int, shared: [UInt8], sharedCount: Int) -> [UInt8] {
        var body: [UInt8] = [], offsets = [0]
        for d in data { body += d; if body.count & 1 != 0 { body.append(0) }; offsets.append(body.count) }
        let isLong = body.count > 0x1FFFE
        var d = Draft()
        d.u32(0x10000); d.u16(axes); d.u16(sharedCount)
        let start = 20 &+ offsets.count &* (isLong ? 4 : 2)
        d.u32(start); d.u16(data.count); d.u16(isLong ? 1 : 0); d.u32(start &+ shared.count)
        for o in offsets { isLong ? d.u32(o) : d.u16(o / 2) }
        return d.bytes + shared + body
    }

    private func copyVariations(_ b: borrowing FontBytes, _ raw: [Range<Int>?]) -> [UInt8] {
        let at = gvar!.lowerBound, n = b.u16(at &+ 6), shared = at &+ b.u32(at &+ 8)
        var d = Draft(), data: [[UInt8]] = []
        d.copy(b, shared..<shared &+ n &* axes &* 2)
        for r in raw { var e = Draft(); if let r { e.copy(b, r) }; data.append(e.bytes) }
        return Self.assemble(data, axes: axes, shared: d.bytes, sharedCount: n)
    }

    package static func writeVariations(_ list: [[TupleVariation]], _ regions: VariationRegions) -> [UInt8]? {
        if !list.contains(where: { !$0.isEmpty }) { return nil }
        let peaks = regions.sharedPeaks()
        var d = Draft()
        for p in peaks.list { for v in p { d.u16(v) } }
        return assemble(list.map { $0.isEmpty ? [] : TupleVariations.write($0, regions.new, peaks: peaks.numbers) }, axes: regions.limits.kept.count, shared: d.bytes, sharedCount: peaks.list.count)
    }

    /// Gives every point a delta. Those between two that have one move along with them.
    static func infer(_ v: inout TupleVariation, _ x: [Float], _ y: [Float], _ ends: [Int]) {
        guard let points = v.points else { return }
        var dx = [Float](repeating: 0, count: x.count), dy = dx, has = [Bool](repeating: false, count: x.count)
        for (k, i) in points.enumerated() where i < x.count { dx[i] = v.x[k]; dy[i] = v.y[k]; has[i] = true }
        var start = 0
        for end in ends {
            defer { start = end &+ 1 }
            guard end < x.count, start <= end else { continue }
            guard let first = (start...end).first(where: { has[$0] }) else { continue }
            var a = first
            repeat {
                var c = a == end ? start : a &+ 1
                while !has[c] { c = c == end ? start : c &+ 1 }
                var i = a == end ? start : a &+ 1
                while i != c {
                    dx[i] = between(x[i], x[a], x[c], dx[a], dx[c]); dy[i] = between(y[i], y[a], y[c], dy[a], dy[c])
                    i = i == end ? start : i &+ 1
                }
                a = c
            } while a != first
        }
        v.points = nil; v.x = dx; v.y = dy
    }

    @inline(__always)
    static func between(_ v: Float, _ a: Float, _ b: Float, _ da: Float, _ db: Float) -> Float {
        if a == b { return da == db ? da : 0 }
        if v <= min(a, b) { return a < b ? da : db }
        if v >= max(a, b) { return a > b ? da : db }
        return da + (v - a) / (b - a) * (db - da)
    }
}

/// The points of one glyph, or where a composite glyph puts its parts.
package struct GlyphPoints {
    var x: [Float] = [], y: [Float] = []
    var ends: [Int] = []
    var isComposite = false
    private var code: Range<Int> = 0..<0
    private var parts: [Int] = []
    private var keepsHints = true
    private(set) var box: (Int, Int, Int, Int)?

    private var flags: [UInt8] = []

    init() {}

    mutating func load(_ b: borrowing FontBytes, _ r: Range<Int>?, keepsHints: Bool) {
        self.keepsHints = keepsHints
        isComposite = false; code = 0..<0; box = nil
        x.removeAll(keepingCapacity: true); y.removeAll(keepingCapacity: true); ends.removeAll(keepingCapacity: true)
        parts.removeAll(keepingCapacity: true); flags.removeAll(keepingCapacity: true)
        guard let r else { return }
        let n = b.i16(r.lowerBound)
        var p = r.lowerBound &+ 10
        if n < 0 {
            isComposite = true
            var flags = 0
            while p &+ 6 <= r.upperBound {
                flags = b.u16(p)
                parts.append(p)
                let isWord = flags & 1 != 0
                x.append(flags & 2 == 0 ? 0 : Float(isWord ? b.i16(p &+ 4) : b.i8(p &+ 4)))
                y.append(flags & 2 == 0 ? 0 : Float(isWord ? b.i16(p &+ 6) : b.i8(p &+ 5)))
                p &+= (isWord ? 8 : 6) &+ (flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0)
                if flags & 0x20 == 0 { break }
            }
            if flags & 0x100 != 0, keepsHints { code = p &+ 2..<min(p &+ 2 &+ b.u16(p), max(p &+ 2, r.upperBound)) }
            return
        }
        for i in 0..<n { ends.append(b.u16(p &+ i &* 2)) }
        p &+= n &* 2
        if keepsHints { code = p &+ 2..<p &+ 2 &+ b.u16(p) }
        p &+= 2 &+ b.u16(p)
        let count = (ends.last ?? -1) &+ 1
        while flags.count < count, p < r.upperBound {
            let f = UInt8(b.u8(p)); p &+= 1
            flags.append(f)
            if f & 8 != 0 { for _ in 0..<b.u8(p) where flags.count < count { flags.append(f) }; p &+= 1 }
        }
        if flags.count < count { ends = []; flags = []; code = 0..<0; return }
        func read(_ short: UInt8, _ same: UInt8, _ out: inout [Float]) {
            var v = 0
            out.append(addingCapacity: count) { out in
                for f in flags {
                    if f & short != 0 { v &+= f & same != 0 ? b.u8(p) : -b.u8(p); p &+= 1 } else if f & same == 0 { v &+= b.i16(p); p &+= 2 }
                    out.append(Float(v))
                }
            }
        }
        read(2, 16, &x); read(4, 32, &y)
    }

    /// How many bytes the coordinates of a point take, by its flags.
    private static let sizes: InlineArray<64, UInt8> = InlineArray { f in
        UInt8((f & 2 != 0 ? 1 : f & 16 != 0 ? 0 : 2) + (f & 4 != 0 ? 1 : f & 32 != 0 ? 0 : 2))
    }

    /// Where the data of a simple glyph really ends.
    static func end(_ b: borrowing FontBytes, _ r: Range<Int>) -> Int? {
        let n = b.i16(r.lowerBound)
        if n == 0 { return r.lowerBound &+ 10 }
        // What follows are zeros, so without one at the end there is nothing.
        if b.u8(r.upperBound &- 1) != 0 { return r.upperBound }
        var p = r.lowerBound &+ 10 &+ n &* 2
        let count = b.u16(p &- 2) &+ 1
        p &+= 2 &+ b.u16(p)
        var i = 0, size = 0
        while i < count, p < r.upperBound {
            let f = b.u8(p); p &+= 1
            if f & 8 == 0 { size &+= Int(sizes[f & 63]); i &+= 1; continue }
            let k = b.u8(p) &+ 1
            p &+= 1; size &+= k &* Int(sizes[f & 63]); i &+= k
        }
        return i == count && p &+ size <= r.upperBound ? p &+ size : nil
    }

    /// Writes the glyph with its points where they are now.
    mutating func write(_ b: borrowing FontBytes, _ glyphs: GlyphMap, _ out: inout [UInt8]) {
        var d = Draft()
        if isComposite {
            d.u16(-1); d.u32(0); d.u32(0)
            for (i, p) in parts.enumerated() {
                var flags = b.u16(p)
                let isWord = flags & 1 != 0, isOffset = flags & 2 != 0, isLast = i &+ 1 == parts.count
                if !keepsHints { flags &= ~0x100 }
                var a = (isWord ? b.u16(p &+ 4) : b.u8(p &+ 4), isWord ? b.u16(p &+ 6) : b.u8(p &+ 5))
                if isOffset {
                    a = (Int(x[i]), Int(y[i]))
                    if Int8(exactly: a.0) != nil, Int8(exactly: a.1) != nil { flags &= ~1 } else { flags |= 1 }
                }
                if isLast { flags &= ~0x20 }
                d.u16(flags); d.u16(glyphs[old: b.u16(p &+ 2)] ?? 0)
                if flags & 1 != 0 { d.u16(a.0); d.u16(a.1) } else { d.u8(a.0); d.u8(a.1) }
                let size = flags & 8 != 0 ? 2 : flags & 0x40 != 0 ? 4 : flags & 0x80 != 0 ? 8 : 0
                d.copy(b, p &+ (isWord ? 8 : 6)..<p &+ (isWord ? 8 : 6) &+ size)
                if isLast, flags & 0x100 != 0 { d.u16(code.count); d.copy(b, code) }
            }
            out += d.bytes
            return
        }
        let n = flags.count
        if n == 0 { return }
        var bounds = (Int.max, Int.max, Int.min, Int.min)
        for i in 0..<n { let (px, py) = (Int(x[i]), Int(y[i])); bounds = (min(bounds.0, px), min(bounds.1, py), max(bounds.2, px), max(bounds.3, py)) }
        box = bounds
        d.u16(ends.count); d.u16(bounds.0); d.u16(bounds.1); d.u16(bounds.2); d.u16(bounds.3)
        for e in ends { d.u16(e) }
        d.u16(code.count); d.copy(b, code)
        out += d.bytes
        Self.write(&flags, x, y, &out)
    }

    /// Writes the points themselves. Only whether they are on the curve matters in `flags`, and whether contours overlap, which is noted at the first.
    package static func write(_ flags: inout [UInt8], _ x: [Float], _ y: [Float], _ out: inout [UInt8]) {
        let n = flags.count
        @inline(__always) func step(_ v: [Float], _ i: Int) -> Int { Int(i > 0 ? v[i] - v[i &- 1] : v[i]) }
        @inline(__always) func kind(_ v: Int, _ short: UInt8, _ same: UInt8) -> UInt8 { v == 0 ? same : v.magnitude < 256 ? (v > 0 ? short | same : short) : 0 }
        for i in 0..<n { flags[i] = flags[i] & 0x41 | kind(step(x, i), 2, 16) | kind(step(y, i), 4, 32) }
        out.append(addingCapacity: n &* 5) { out in
            var i = 0
            while i < n {
                var k = i
                while k &+ 1 < n, flags[k &+ 1] == flags[i], k &- i < 255 { k &+= 1 }
                if k == i { out.append(flags[i]) } else { out.append(flags[i] | 8); out.append(UInt8(k &- i)) }
                i = k &+ 1
            }
            func put(_ v: [Float]) {
                for i in 0..<n {
                    let s = step(v, i)
                    if s == 0 { continue }
                    if s.magnitude < 256 { out.append(UInt8(s.magnitude)) } else { out.append(UInt8(truncatingIfNeeded: s &>> 8)); out.append(UInt8(truncatingIfNeeded: s)) }
                }
            }
            put(x); put(y)
        }
    }
}

/// Leaves out deltas that follow from others.
package struct DeltaOptimizer {
    private var cost: [Int32] = [], from: [Int32] = [], needed: [Bool] = [], keep: [Int] = []
    package init() {}

    /// Drops points whose deltas come out right to within half a unit when they are inferred.
    package mutating func shorten(_ v: inout TupleVariation, _ x: [Float], _ y: [Float], _ ends: [Int]) {
        guard v.points == nil, v.x.count == x.count else { return }
        for i in v.x.indices { v.x[i] = Float(rounded(v.x[i])); v.y[i] = Float(rounded(v.y[i])) }
        keep.removeAll(keepingCapacity: true)
        var start = 0
        for end in ends {
            if start <= end, end < x.count { contour(start, end, v.x, v.y, x, y) }
            start = end &+ 1
        }
        for i in start..<x.count where v.x[i] != 0 || v.y[i] != 0 { keep.append(i) }
        // Naming points costs a byte or so each.
        if keep.count &* 3 &+ 2 < x.count &* 2 || keep.count &* 2 < x.count {
            // Points only move towards the front.
            for (k, i) in keep.enumerated() { v.x[k] = v.x[i]; v.y[k] = v.y[i] }
            v.x.removeLast(v.x.count &- keep.count); v.y.removeLast(v.y.count &- keep.count)
            v.points = keep
        }
    }

    private mutating func contour(_ start: Int, _ end: Int, _ dx: [Float], _ dy: [Float], _ x: [Float], _ y: [Float]) {
        let n = end &- start &+ 1
        @inline(__always) func at(_ i: Int) -> Int { start &+ (i < n ? i : i < 2 &* n ? i &- n : i % n) }
        if (start...end).allSatisfy({ dx[$0] == 0 && dy[$0] == 0 }) { return }
        if (start...end).allSatisfy({ dx[$0] == dx[start] && dy[$0] == dy[start] }) { keep.append(start); return }
        func fits(_ a: Int, _ c: Int) -> Bool {
            let p = at(a), q = at(c)
            var i = a &+ 1
            while i < c {
                let k = at(i)
                let ex = TrueTypeOutlines.between(x[k], x[p], x[q], dx[p], dx[q]) - dx[k], ey = TrueTypeOutlines.between(y[k], y[p], y[q], dy[p], dy[q]) - dy[k]
                if ex * ex + ey * ey > 0.25 { return false }
                i &+= 1
            }
            return true
        }
        // Points that no neighbours can stand in for, whichever they are. No chain skips them, which saves much trying.
        func isNeeded(_ i: Int, _ v: [Float], _ d: [Float]) -> Bool {
            let k = at(i), p = at(i &+ n &- 1), q = at(i &+ 1), swaps = v[p] > v[q]
            let c1 = swaps ? v[q] : v[p], c2 = swaps ? v[p] : v[q], d1 = swaps ? d[q] : d[p], d2 = swaps ? d[p] : d[q], c = v[k], e = d[k]
            if c1 == c2 { return (d1 - d2).magnitude > 0.5 && e.magnitude > 0.5 }
            if c1 <= c, c <= c2 { return !(min(d1, d2) - 0.5 <= e && e <= max(d1, d2) + 0.5) }
            if d1 == d2 { return false }
            if c < c1 { return e.magnitude > 0.5 && (e - d1).magnitude > 0.5 && (e - 0.5 < d1) != (d1 < d2) }
            return e.magnitude > 0.5 && (e - d2).magnitude > 0.5 && (d2 < e + 0.5) != (d1 < d2)
        }
        needed.removeAll(keepingCapacity: true)
        for i in 0..<n { needed.append(isNeeded(i, x, dx) || isNeeded(i, y, dy)) }
        // The shortest chain of kept points around the contour, starting from one that has to be kept if there is one.
        let first = needed.firstIndex(of: true) ?? 0
        cost.removeAll(keepingCapacity: true); cost.append(contentsOf: repeatElement(.max, count: n &+ 1))
        from.removeAll(keepingCapacity: true); from.append(contentsOf: repeatElement(0, count: n &+ 1))
        cost[0] = 0
        for i in 1...n {
            var j = i &- 1
            while j >= max(0, i &- 10) {
                if cost[j] != .max, cost[j] &+ 1 < cost[i], j == i &- 1 || fits(first &+ j, first &+ i) { cost[i] = cost[j] &+ 1; from[i] = Int32(j) }
                if needed[at(first &+ j) &- start] { break }
                j &-= 1
            }
        }
        let head = keep.count
        var i = n
        while i > 0 { i = Int(from[i]); keep.append(at(first &+ i)) }
        keep[head...].sort()
    }
}
