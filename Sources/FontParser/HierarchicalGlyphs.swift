// FontParser/HierarchicalGlyphs.swift
// Apple's Hierarchical Variation Fonts: `hvgl` and `hvpm`. PingFang is one.
//
// A glyph is a tree of parts. The leaves are shapes made of quadratic curves; the other parts are composites, which turn
// and move everything below them and set its axes. Unlike the rest of a font these tables are little-endian.

import FontCore

package struct HierarchicalGlyphs: Sendable {
    /// Working memory: axes and transforms of all parts of a glyph, in depth-first order.
    struct Workspace {
        fileprivate var axes: [Float] = []
        fileprivate var transforms: [AffineTransform2D] = []
        /// How much of each column of deltas applies to the composite at hand. There are two for each axis: for values below and above 0.
        fileprivate var shares: [Float] = []
        /// On-curve and off-curve point of each segment.
        fileprivate var segments: [SIMD4<Double>] = []
        fileprivate var budget = 0
    }

    /// Where the table is if it wasn't loaded with the font. Then only the parts of the glyph at hand are read.
    private let outside: OutsideTable?
    private let tableEnd: Int
    private let index: Int
    private let partCount: Int
    /// Ranges of parts to be replaced by others.
    private let mapping: Int
    private let mappingCount: Int

    package init?(_ b: borrowing FontBytes, _ table: Range<Int>, mapping map: Range<Int>, outside: OutsideTable? = nil) {
        guard table.count >= 24 else { return nil }
        let isOutside = outside?.range == table, head = isOutside ? outside?.part(table.lowerBound..<table.lowerBound &+ 24) ?? [] : []
        /// The number that is `i` bytes into the table.
        func value(_ i: Int) -> Int { isOutside ? FontBytes(head.span.bytes).littleU32(i) : b.littleU32(table.lowerBound &+ i) }
        guard value(0) & 0xFFFF == 0x0003 else { return nil }
        self.outside = isOutside ? outside : nil
        tableEnd = table.upperBound
        index = table.lowerBound &+ value(12)
        partCount = min(value(8), (tableEnd &- index) / 4 &- 1)
        guard partCount > 0 else { return nil }
        let at = map.isEmpty || b.littleU16(map.lowerBound) != 1 ? 0 : map.lowerBound &+ b.littleU32(map.lowerBound &+ 4)
        mapping = at &+ 4
        mappingCount = at == 0 ? 0 : min(b.littleU32(at), max(0, map.upperBound &- at &- 4) / 12)
    }

    /// The part that is used where part `i` is asked for.
    package func number(of i: Int, _ b: borrowing FontBytes) -> Int? {
        var i = i, lo = 0, hi = mappingCount
        while lo < hi {
            let mid = (lo &+ hi) &>> 1, p = mapping &+ mid &* 12, first = b.littleU32(p)
            if i < first { hi = mid } else if i > b.littleU32(p &+ 4) { lo = mid &+ 1 } else { i = i &- first &+ b.littleU32(p &+ 8); break }
        }
        return i < partCount ? i : nil
    }

    package func bytes(of part: Int, _ b: borrowing FontBytes) -> Range<Int>? {
        let at = index &+ part &* 4, from: Int, to: Int
        if let outside {
            guard let pair = outside.part(at..<at &+ 8) else { return nil }
            from = index &+ FontBytes(pair.span.bytes).littleU32(0); to = index &+ FontBytes(pair.span.bytes).littleU32(4)
        } else { from = index &+ b.littleU32(at); to = index &+ b.littleU32(at &+ 4) }
        return from <= to && to <= tableEnd ? from..<to : nil
    }

    /// Finds a part, wherever it is, and passes on the bytes it is in and where in them.
    private func withPart(_ i: Int, _ b: borrowing FontBytes, _ body: (borrowing FontBytes, Range<Int>) -> Bool) -> Bool {
        guard let r = number(of: i, b).flatMap({ bytes(of: $0, b) }) else { return false }
        guard let outside else { return body(b, r) }
        guard let part = outside.part(r) else { return false }
        return body(FontBytes(part.span.bytes), 0..<part.count)
    }

    /// Draws a glyph. Returns `false`, having drawn nothing or only some of it, if the data makes no sense.
    func draw<S: OutlineSink>(_ glyph: Int, _ file: borrowing FontBytes, coordinates: [F2Dot14], _ w: inout Workspace, into sink: inout S) -> Bool {
        withPart(glyph, file) { b, whole in begin(whole, b, file, coordinates, &w, into: &sink) }
    }
    private func begin<S: OutlineSink>(
        _ whole: Range<Int>, _ b: borrowing FontBytes, _ file: borrowing FontBytes, _ coordinates: [F2Dot14], _ w: inout Workspace, into sink: inout S
    ) -> Bool {
        let isComposite = b.littleU16(whole.lowerBound) & 1 != 0
        let own = b.littleU16(whole.lowerBound &+ 2)
        let axes = isComposite ? max(own, b.littleU16(whole.lowerBound &+ 8)) : own, parts = isComposite ? max(1, b.littleU16(whole.lowerBound &+ 6)) : 1
        w.axes.removeAll(keepingCapacity: true)
        w.axes.append(contentsOf: repeatElement(0, count: axes))
        for i in 0..<min(own, coordinates.count) { w.axes[i] = Float(coordinates[i].rawValue) / 16384 }
        w.transforms.removeAll(keepingCapacity: true)
        w.transforms.append(contentsOf: repeatElement(.identity, count: parts))
        w.budget = 1 << 20
        return draw(whole, b, file, axis: 0, node: 0, depth: 0, &w, into: &sink)
    }

    /// `axis` is where the part's axes are in the workspace, `node` where its transform is. Those of everything below it follow.
    private func draw<S: OutlineSink>(
        _ part: Range<Int>, _ b: borrowing FontBytes, _ file: borrowing FontBytes, axis: Int, node: Int, depth: Int, _ w: inout Workspace, into sink: inout S
    ) -> Bool {
        let at = part.lowerBound, axisCount = b.littleU16(at &+ 2)
        w.budget &-= 16 &+ axisCount
        guard w.budget > 0, depth < 32, axis &+ axisCount <= w.axes.count, node < w.transforms.count else { return false }
        if b.littleU16(at) & 1 == 0 { return drawShape(part, b, axis: axis, w.transforms[node], &w, into: &sink) }
        guard part.count >= 36 else { return false }
        func offset(_ i: Int) -> Int { at &+ b.littleU16(at &+ 24 &+ i &* 2) &* 4 }
        w.shares.removeAll(keepingCapacity: true)
        for a in 0..<axisCount { let v = w.axes[axis &+ a]; w.shares.append(max(-v, 0)); w.shares.append(max(v, 0)) }
        Self.setAxes(b, at, starts: offset(1), master: offset(2), extrema: offset(3), first: axis &+ axisCount, end: part.upperBound, w.shares, &w.axes, &w.budget)
        setTransforms(b, at, moves: offset(4), turns: offset(5), node: node &+ 1, end: part.upperBound, &w)
        let list = offset(0), own = w.transforms[node]
        for i in 0..<b.fit(b.littleU16(at &+ 4), list, 8) {
            let p = list &+ i &* 8, child = node &+ 1 &+ b.littleU16(p &+ 4)
            guard child < w.transforms.count else { return false }
            w.transforms[child] = own.concatenated(w.transforms[child])
            let first = axis &+ axisCount &+ b.littleU16(p &+ 6)
            guard withPart(b.littleU32(p), file, { draw($1, $0, file, axis: first, node: child, depth: depth &+ 1, &w, into: &sink) }) else { return false }
        }
        return true
    }

    // MARK: - Composites

    /// Adds to the axes of the parts below.
    private static func setAxes(
        _ b: borrowing FontBytes, _ at: Int, starts: Int, master: Int, extrema: Int, first: Int, end: Int, _ shares: [Float], _ all: inout [Float], _ budget: inout Int
    ) {
        let masters = b.littleU16(at &+ 12), count = b.littleU16(at &+ 14)
        let masterRows = starts &+ (shares.count &+ 1) &* 2, rows = masterRows &+ masters &* 2
        guard rows &+ count &* 2 <= end, master &+ masters &* 4 <= end, extrema &+ count &* 4 <= end else { return }
        budget &-= masters
        var axes = all.mutableSpan
        for i in 0..<masters {
            let row = first &+ b.littleU16(masterRows &+ i &* 2)
            if row < axes.count { axes[row] += b.littleFloat(master &+ i &* 4) }
        }
        for column in shares.indices {
            let share = shares[column]
            if share == 0 { continue }
            let from = b.littleU16(starts &+ column &* 2), to = min(count, b.littleU16(starts &+ column &* 2 &+ 2))
            guard from < to else { continue }
            budget &-= to &- from
            for i in from..<to {
                let row = first &+ b.littleU16(rows &+ i &* 2)
                if row < axes.count { axes[row] += share * b.littleFloat(extrema &+ i &* 4) }
            }
        }
    }

    /// Turns and moves the parts below.
    private func setTransforms(
        _ b: FontBytes, _ at: Int, moves: Int, turns: Int, node: Int, end: Int, _ w: inout Workspace
    ) {
        let masterMoves = b.littleU16(at &+ 16), masterTurns = b.littleU16(at &+ 18), moveCount = b.littleU16(at &+ 20), turnCount = b.littleU16(at &+ 22)
        let moveKeys = moves &+ (masterMoves &+ moveCount) &* 8, turnKeys = turns &+ (masterTurns &+ turnCount) &* 4
        guard moveKeys &+ moveCount &* 4 &+ masterMoves &* 2 <= end, turnKeys &+ turnCount &* 4 &+ masterTurns &* 2 <= end else { return }
        w.budget &-= masterMoves &+ masterTurns &+ moveCount &+ turnCount
        if masterTurns == 0, turnCount == 0 {
            // The order of moves doesn't matter.
            Self.move(b, masterMoves, moveCount, moves, keys: moveKeys, node: node, w.shares, &w.transforms)
            return
        }
        func turn(_ angle: Float) -> AffineTransform2D {
            let (s, c) = FloatMath.sincos(angle)
            return AffineTransform2D(xx: c, yx: s, xy: -s, yy: c, dx: 0, dy: 0)
        }
        // A part's movement is that of all axes, one inside the other, and then the one that is always there: a turn and a move.
        // All lists are sorted by row, and those of the axes then by column. Where an axis both turns and moves, it's a turn around some point.
        var m = 0, t = 0, masterMove = 0, masterTurn = 0
        while true {
            func key(_ p: Int) -> Int { b.littleU16(p) &<< 16 | b.littleU16(p &+ 2) }
            let moveKey = m < moveCount ? key(moveKeys &+ m &* 4) : Int.max, turnKey = t < turnCount ? key(turnKeys &+ t &* 4) : Int.max
            let nextMove = masterMove < masterMoves ? b.littleU16(moveKeys &+ moveCount &* 4 &+ masterMove &* 2) : Int.max
            let nextTurn = masterTurn < masterTurns ? b.littleU16(turnKeys &+ turnCount &* 4 &+ masterTurn &* 2) : Int.max
            let row = min(min(moveKey, turnKey) &>> 16, min(nextMove, nextTurn))
            if row > 0xFFFF { return }
            var change = AffineTransform2D.identity
            while m < moveCount || t < turnCount {
                let moveKey = m < moveCount ? key(moveKeys &+ m &* 4) : Int.max, turnKey = t < turnCount ? key(turnKeys &+ t &* 4) : Int.max
                let k = min(moveKey, turnKey), column = k & 0xFFFF
                // Unsorted lists have lower rows later on. They count for this one.
                if k &>> 16 > row { break }
                let share = column < w.shares.count ? w.shares[column] : 0
                var by = Point2D.zero, angle: Float = 0
                if moveKey == k { let p = moves &+ (masterMoves &+ m) &* 8; by = Point2D(x: b.littleFloat(p), y: b.littleFloat(p &+ 4)); m &+= 1 }
                if turnKey == k { angle = b.littleFloat(turns &+ (masterTurns &+ t) &* 4); t &+= 1 }
                if share == 0 { continue }
                let (sine, cosine) = FloatMath.sincos(angle)
                if angle == 0 || cosine == 1 {
                    change = change.concatenated(.translation(dx: by.x * share, dy: by.y * share))
                } else {
                    let k = sine / (1 - cosine), center = Point2D(x: (by.x - by.y * k) / 2, y: (by.x * k + by.y) / 2)
                    change = change.concatenated(.translation(dx: center.x, dy: center.y)).concatenated(turn(angle * share))
                        .concatenated(.translation(dx: -center.x, dy: -center.y))
                }
            }
            if nextTurn == row { change = turn(b.littleFloat(turns &+ masterTurn &* 4)).concatenated(change); masterTurn &+= 1 }
            if nextMove == row { let p = moves &+ masterMove &* 8; change.dx += b.littleFloat(p); change.dy += b.littleFloat(p &+ 4); masterMove &+= 1 }
            let i = node &+ row
            if i < w.transforms.count { w.transforms[i] = change.concatenated(w.transforms[i]) }
        }
    }

    private static func move(
        _ b: borrowing FontBytes, _ masters: Int, _ count: Int, _ moves: Int, keys: Int, node: Int, _ shares: [Float], _ all: inout [AffineTransform2D]
    ) {
        var transforms = all.mutableSpan
        for i in 0..<count {
            let row = node &+ b.littleU16(keys &+ i &* 4), column = b.littleU16(keys &+ i &* 4 &+ 2)
            guard row < transforms.count, column < shares.count, shares[column] != 0 else { continue }
            let p = moves &+ (masters &+ i) &* 8, share = shares[column]
            transforms[row].dx += b.littleFloat(p) * share
            transforms[row].dy += b.littleFloat(p &+ 4) * share
        }
        for i in 0..<masters {
            let row = node &+ b.littleU16(keys &+ count &* 4 &+ i &* 2), p = moves &+ i &* 8
            guard row < transforms.count else { continue }
            transforms[row].dx += b.littleFloat(p)
            transforms[row].dy += b.littleFloat(p &+ 4)
        }
    }

    // MARK: - Shapes

    private func drawShape<S: OutlineSink>(
        _ part: Range<Int>, _ b: borrowing FontBytes, axis: Int, _ transform: AffineTransform2D, _ w: inout Workspace, into sink: inout S
    ) -> Bool {
        let at = part.lowerBound, axisCount = b.littleU16(at &+ 2), pathCount = b.littleU16(at &+ 4), count = b.littleU16(at &+ 6)
        let sizes = at &+ 8, blends = sizes &+ pathCount &* 2
        // Aligned to 8 bytes from the start of the part, as parts are themselves.
        let master = at &+ ((blends &+ count &- at &+ 7) & ~7), size = count &* 32
        w.budget &-= count &* 4
        guard w.budget > 0, master &+ size &* (1 &+ axisCount &* 2) <= part.upperBound else { return false }
        w.segments.removeAll(keepingCapacity: true)
        for i in 0..<count { w.segments.append(b.littleDoubles(master &+ i &* 32)) }
        for a in 0..<axisCount {
            let v = w.axes[axis &+ a]
            if v == 0 { continue }
            let share = Double(abs(v)), column = master &+ size &* (v > 0 ? 2 &+ a &* 2 : 1 &+ a &* 2)
            w.budget &-= count
            Self.add(b, column, share, &w.segments)
        }
        var first = 0
        for p in 0..<pathCount {
            let n = b.littleU16(sizes &+ p &* 2)
            guard first &+ n <= count else { return false }
            defer { first &+= n }
            if n < 3 { continue }
            Self.placePoints(&w.segments, first..<first &+ n, b, blends)
            func point(_ x: Double, _ y: Double) -> Point2D { transform.apply(Point2D(x: Float(x), y: Float(y))) }
            let start = point(w.segments[first].x, w.segments[first].y)
            sink.moveTo(start)
            for i in first..<first &+ n {
                let s = w.segments[i], isLast = i == first &+ n &- 1, e = w.segments[isLast ? first : i &+ 1]
                sink.quadTo(control: point(s.z, s.w), to: isLast ? start : point(e.x, e.y))
            }
            sink.close()
        }
        return true
    }

    private static func add(_ b: borrowing FontBytes, _ column: Int, _ share: Double, _ all: inout [SIMD4<Double>]) {
        var segments = all.mutableSpan
        for i in segments.indices { segments[i] += share * b.littleDoubles(column &+ i &* 32) }
    }

    /// Works out the points on the curve that depend on the points beside them.
    private static func placePoints(_ s: inout [SIMD4<Double>], _ path: Range<Int>, _ b: borrowing FontBytes, _ blends: Int) {
        /// The closest place to `p` between `from` and `to`.
        func project(_ p: SIMD4<Double>, _ from: SIMD4<Double>, _ to: SIMD4<Double>) -> SIMD2<Double> {
            let a = from.highHalf, d = to.highHalf - a, length = (d * d).sum()
            let t = length == 0 ? 0 : min(max(((p.lowHalf - a) * d).sum() / length, 0), 1)
            return a + t * d
        }
        var before = path.upperBound &- 1
        for i in path {
            defer { before = i }
            switch b.u8(blends &+ i) {
            case 0: s[i].lowHalf = s[before].highHalf + min(max(s[i].x, 0), 1) * (s[i].highHalf - s[before].highHalf)
            case 2: s[i].lowHalf = project(s[i], s[before], s[i])
            case 3:
                let next = i &+ 1 == path.upperBound ? path.lowerBound : i &+ 1
                let p = project(s[i], s[before], s[next]), q = project(s[next], s[before], s[next])
                s[i].lowHalf = p; s[next].lowHalf = q
            default: break
            }
        }
    }
}

extension FontBytes {
    @inline(__always) package func littleU16(_ at: Int) -> Int { at >= 0 && at <= count &- 2 ? Int(raw.load(fromByteOffset: at, as: UInt16.self, .littleEndian)) : 0 }
    @inline(__always) package func littleU32(_ at: Int) -> Int { at >= 0 && at <= count &- 4 ? Int(raw.load(fromByteOffset: at, as: UInt32.self, .littleEndian)) : 0 }
    @inline(__always) fileprivate func littleFloat(_ at: Int) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: littleU32(at))) }
    @inline(__always) fileprivate func littleDoubles(_ at: Int) -> SIMD4<Double> {
        guard at >= 0, at <= count &- 32 else { return .zero }
        let bits = raw.load(fromByteOffset: at, as: SIMD4<Double>.self)
        #if _endian(big)
        func swapped(_ v: Double) -> Double { Double(bitPattern: v.bitPattern.byteSwapped) }
        return SIMD4(swapped(bits.x), swapped(bits.y), swapped(bits.z), swapped(bits.w))
        #else
        return bits
        #endif
    }
}
