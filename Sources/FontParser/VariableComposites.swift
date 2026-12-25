// FontParser/VariableComposites.swift
// Glyphs made of other glyphs, each at its own design-space position (the `VARC` table).

import FontCore

package struct VariableComposites: Sendable {
    /// One glyph of `glyf` or `CFF2` to draw.
    struct Leaf: Sendable {
        var glyph: Int
        var transform: AffineTransform2D
        var coordinates: [F2Dot14]
    }

    let end: Int
    private let coverage: Int
    package let store: Int
    private let conditions: Int
    package let axisLists: CFFIndex
    package let records: CFFIndex
    /// Axes that components may set. Some aren't in `fvar`.
    private static let maximumAxes = 4096

    package init?(_ whole: borrowing FontBytes, _ range: Range<Int>) {
        guard range.count >= 24, whole.u16(range.lowerBound) == 1 else { return nil }
        let b = FontBytes(whole.raw, end: range.upperBound), at = range.lowerBound
        func offset(_ i: Int) -> Int { let o = b.u32(at &+ 4 &+ i &* 4); return o == 0 ? 0 : at &+ o }
        guard offset(0) != 0, offset(4) != 0 else { return nil }
        end = range.upperBound
        coverage = offset(0); store = offset(1); conditions = offset(2)
        axisLists = offset(3) == 0 ? CFFIndex() : CFFIndex(b, offset(3), wide: true)
        records = CFFIndex(b, offset(4), wide: true)
    }

    func covers(_ g: Int, _ b: borrowing FontBytes) -> Bool { index(of: g, b) != nil }

    package func index(of g: Int, _ b: borrowing FontBytes) -> Int? { b.coverage(coverage, g) }

    // MARK: - Taking a glyph apart

    /// Everything a glyph is made of, or `nil` if it isn't a variable composite. Damaged fonts may lose some parts.
    func leaves(of glyph: Int, _ b: borrowing FontBytes, coordinates: [F2Dot14]) -> [Leaf]? {
        guard let first = index(of: glyph, b) else { return nil }
        var walk = Walk(base: coordinates)
        visit(glyph, first, b, coordinates, .identity, &walk)
        return walk.leaves
    }

    private struct Walk {
        let base: [F2Dot14]
        var leaves: [Leaf] = []
        var path: [Int] = []
        var budget = 1 << 20
        var values: [Double] = []
        var axes: [Int] = []
    }
    private typealias Scalars = [Float]

    private func visit(_ glyph: Int, _ index: Int, _ b: borrowing FontBytes, _ coordinates: [F2Dot14], _ transform: AffineTransform2D, _ walk: inout Walk) {
        guard walk.path.count < 64, !walk.path.contains(glyph), let record = records.range(b, index) else { return }
        walk.path.append(glyph)
        // The share of each region of the variation store at these coordinates, once it is known.
        var scalars = Scalars()
        var at = record.lowerBound
        while at < record.upperBound, walk.budget > 0, let c = component(b, &at, record.upperBound, coordinates, &scalars, &walk) {
            guard c.isShown else { continue }
            let t = transform.concatenated(c.transform)
            if c.glyph != glyph, let next = self.index(of: c.glyph, b) {
                visit(c.glyph, next, b, c.coordinates, t, &walk)
            } else {
                walk.budget &-= 256
                walk.leaves.append(Leaf(glyph: c.glyph, transform: t, coordinates: c.coordinates))
            }
        }
        walk.path.removeLast()
    }

    private struct Component { var glyph = 0; var isShown = true; var transform = AffineTransform2D.identity; var coordinates: [F2Dot14] = [] }

    /// Reads a component at `at` and moves on to the next. `nil` if the bytes make no sense.
    private func component(
        _ b: borrowing FontBytes, _ at: inout Int, _ end: Int, _ coordinates: [F2Dot14], _ scalars: inout Scalars, _ walk: inout Walk
    ) -> Component? {
        walk.budget &-= 64
        var c = Component()
        guard let flags = Self.number(b, &at, end), at &+ (flags &>> 12 & 1 != 0 ? 3 : 2) <= end else { return nil }
        func has(_ bit: Int) -> Bool { flags &>> bit & 1 != 0 }
        if has(12) { c.glyph = b.u16(at) &<< 8 | b.u8(at &+ 2); at &+= 3 } else { c.glyph = b.u16(at); at &+= 2 }
        if has(7) {
            guard let i = Self.number(b, &at, end) else { return nil }
            if conditions != 0, i < b.u32(conditions) {
                let o = b.u32(conditions &+ 4 &+ i &* 4)
                c.isShown = o == 0 || holds(b, conditions &+ o, coordinates, &scalars, &walk, depth: 0)
            }
        }
        walk.axes.removeAll(keepingCapacity: true)
        var axisValues: [Double] = []
        if has(1) {
            guard let i = Self.number(b, &at, end), let list = axisLists.range(b, i) else { return nil }
            var reader = PackedNumbers(at: list.lowerBound, end: list.upperBound)
            while walk.budget > 0, let axis = reader.next(b) { walk.axes.append(axis); walk.budget &-= 2 }
            reader = PackedNumbers(at: at, end: end)
            for _ in walk.axes { guard let v = reader.next(b) else { return nil }; axisValues.append(Double(v)) }
            at = reader.at
        }
        if has(2) {
            guard let v = Self.number(b, &at, end) else { return nil }
            if c.isShown { add(b, v, to: &axisValues, coordinates, &scalars, &walk) }
        }
        var transformVariation = 0xFFFF_FFFF
        if has(3) { guard let v = Self.number(b, &at, end) else { return nil }; transformVariation = v }
        // Translation, rotation, scale, skew and centre, with the bits that say whether they are there and by what they are divided.
        let bits: InlineArray<9, Int> = [4, 5, 6, 8, 9, 13, 14, 10, 11], divisors: InlineArray<9, Double> = [1, 1, 4096, 1024, 1024, 4096, 4096, 1, 1]
        walk.values.removeAll(keepingCapacity: true)
        for i in 0..<9 where has(bits[i]) { guard at &+ 2 <= end else { return nil }; walk.values.append(Double(b.i16(at))); at &+= 2 }
        for bit in 15..<32 where has(bit) { guard Self.number(b, &at, end) != nil else { return nil } }
        guard c.isShown else { return c }

        c.coordinates = has(0) ? walk.base : coordinates
        if !walk.axes.isEmpty {
            walk.budget &-= c.coordinates.count
            for (i, axis) in walk.axes.enumerated() where axis >= 0 && axis < Self.maximumAxes {
                while c.coordinates.count <= axis { c.coordinates.append(.zero); walk.budget &-= 1 }
                let v = axisValues[i].rounded()
                c.coordinates[axis] = F2Dot14(rawValue: Int16(min(max(v, -32768), 32767)))
            }
        }
        if transformVariation != 0xFFFF_FFFF {
            var values: [Double] = []
            swap(&values, &walk.values)
            add(b, transformVariation, to: &values, coordinates, &scalars, &walk)
            swap(&values, &walk.values)
        }
        var parts: InlineArray<9, Double> = [0, 0, 0, 1, 1, 0, 0, 0, 0], k = 0
        for i in 0..<9 where has(bits[i]) { parts[i] = walk.values[k] / divisors[i]; k &+= 1 }
        if !has(9) { parts[4] = parts[3] }
        var t = AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: 1, dx: Float(parts[0] + parts[7]), dy: Float(parts[1] + parts[8]))
        let angle = Float(parts[2]) * .pi
        if angle != 0 { let (s, c) = FloatMath.sincos(angle); t = t.concatenated(AffineTransform2D(xx: c, yx: s, xy: -s, yy: c, dx: 0, dy: 0)) }
        let isSkewed = parts[5] != 0 || parts[6] != 0
        t = t.concatenated(AffineTransform2D(xx: Float(parts[3]), yx: 0, xy: 0, yy: Float(parts[4]), dx: 0, dy: 0))
        if isSkewed {
            func tangent(_ v: Double) -> Float { let (s, c) = FloatMath.sincos(Float(v) * .pi); return s / c }
            t = t.concatenated(AffineTransform2D(xx: 1, yx: tangent(parts[6]), xy: tangent(-parts[5]), yy: 1, dx: 0, dy: 0))
        }
        c.transform = t.concatenated(AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: 1, dx: Float(-parts[7]), dy: Float(-parts[8])))
        return c
    }

    // MARK: - For subsetting

    /// The parts of a component as they are stored.
    package struct Fields {
        package var flags = 0, glyph = 0
        package var condition: Int?, axes: Int?, valueRow: Int?, transformRow: Int?
        package var axisCount = 0
        /// Bytes of the axis values, and of everything after `transformRow`.
        package var values = 0..<0, rest = 0..<0
    }

    /// Reads the same as `component`, without working anything out.
    package func fields(_ b: borrowing FontBytes, _ at: inout Int, _ end: Int) -> Fields? {
        var f = Fields()
        guard let flags = Self.number(b, &at, end), at &+ (flags &>> 12 & 1 != 0 ? 3 : 2) <= end else { return nil }
        func has(_ bit: Int) -> Bool { flags &>> bit & 1 != 0 }
        f.flags = flags
        if has(12) { f.glyph = b.u16(at) &<< 8 | b.u8(at &+ 2); at &+= 3 } else { f.glyph = b.u16(at); at &+= 2 }
        if has(7) { guard let v = Self.number(b, &at, end) else { return nil }; f.condition = v }
        if has(1) {
            guard let i = Self.number(b, &at, end), let list = axisLists.range(b, i) else { return nil }
            f.axes = i
            var axes = PackedNumbers(at: list.lowerBound, end: list.upperBound), values = PackedNumbers(at: at, end: end)
            while axes.next(b) != nil { guard values.next(b) != nil else { return nil }; f.axisCount &+= 1 }
            f.values = at..<values.at
            at = values.at
        }
        if has(2) { guard let v = Self.number(b, &at, end) else { return nil }; f.valueRow = v }
        if has(3) { guard let v = Self.number(b, &at, end) else { return nil }; f.transformRow = v }
        let rest = at
        for bit in [4, 5, 6, 8, 9, 10, 11, 13, 14] where has(bit) { at &+= 2 }
        guard at <= end else { return nil }
        for bit in 15..<32 where has(bit) { guard Self.number(b, &at, end) != nil else { return nil } }
        f.rest = rest..<at
        return f
    }

    /// The axes that list `i` names.
    package func axes(inList i: Int, _ b: borrowing FontBytes) -> [Int] {
        guard let list = axisLists.range(b, i) else { return [] }
        var reader = PackedNumbers(at: list.lowerBound, end: list.upperBound), out: [Int] = []
        while out.count < Self.maximumAxes, let axis = reader.next(b) { out.append(axis) }
        return out
    }
    /// All numbers that are packed in some bytes.
    package func numbers(in r: Range<Int>, _ b: borrowing FontBytes, limit: Int) -> [Int] {
        var reader = PackedNumbers(at: r.lowerBound, end: r.upperBound), out: [Int] = []
        while out.count < limit, let v = reader.next(b) { out.append(v) }
        return out
    }

    package func hasCondition(_ i: Int, _ b: borrowing FontBytes) -> Bool { conditions != 0 && i < b.u32(conditions) }
    /// Where a condition is, or 0 if it is always met.
    package func condition(_ i: Int, _ b: borrowing FontBytes) -> Int { let o = b.u32(conditions &+ 4 &+ i &* 4); return o == 0 ? 0 : conditions &+ o }
    /// Whether the variation store has this row.
    package func hasRow(_ index: Int, _ b: borrowing FontBytes) -> Bool {
        let outer = index &>> 16
        guard store != 0, b.u16(store) == 1, outer < b.u16(store &+ 6) else { return false }
        let data = store &+ b.u32(store &+ 8 &+ outer &* 4), count = b.fit(b.u16(data &+ 1), data &+ 3, 2)
        return b.u8(data) == 1 && CFFIndex(b, data &+ b.u32(data &+ 3 &+ count &* 2), wide: true).range(b, index & 0xFFFF) != nil
    }

    // MARK: - Variations

    /// Adds what the variation store says for `index` to all `values`.
    private func add(
        _ b: borrowing FontBytes, _ index: Int, to values: inout [Double], _ coordinates: [F2Dot14], _ scalars: inout Scalars, _ walk: inout Walk
    ) {
        let outer = index &>> 16
        guard index != 0xFFFF_FFFF, store != 0, !values.isEmpty, b.u16(store) == 1, outer < b.u16(store &+ 6) else { return }
        let regions = store &+ b.u32(store &+ 2), data = store &+ b.u32(store &+ 8 &+ outer &* 4), count = b.fit(b.u16(data &+ 1), data &+ 3, 2)
        guard b.u8(data) == 1, let row = CFFIndex(b, data &+ b.u32(data &+ 3 &+ count &* 2), wide: true).range(b, index & 0xFFFF) else { return }
        if scalars.isEmpty {
            let n = b.fit(b.u32(regions), regions &+ 4, 4)
            walk.budget &-= n / 4
            guard walk.budget > 0 else { return }
            scalars = Array(repeating: .nan, count: n)
        }
        var reader = PackedNumbers(at: row.lowerBound, end: row.upperBound)
        for i in 0..<count {
            let r = b.u16(data &+ 3 &+ i &* 2)
            var s: Float = 0
            if r < scalars.count {
                s = scalars[r]
                if s.isNaN { s = scalar(b, regions, r, coordinates, &walk); scalars[r] = s }
            }
            walk.budget &-= values.count
            guard walk.budget > 0 else { return }
            for k in values.indices {
                guard let d = reader.next(b) else { return }
                values[k] += Double(s) * Double(d)
            }
        }
    }

    private func scalar(_ b: borrowing FontBytes, _ regions: Int, _ r: Int, _ coordinates: [F2Dot14], _ walk: inout Walk) -> Float {
        let region = regions &+ b.u32(regions &+ 4 &+ r &* 4)
        var s: Float = 1
        for i in 0..<b.fit(b.u16(region), region &+ 2, 4) {
            walk.budget &-= 1
            guard walk.budget > 0 else { return 0 }
            let p = region &+ b.u32(region &+ 2 &+ i &* 4), axis = b.u16(p)
            let c = axis < coordinates.count ? Int(coordinates[axis].rawValue) : 0
            let from = b.i16(p &+ 2), peak = b.i16(p &+ 4), to = b.i16(p &+ 6)
            if peak == 0 || c == peak || from > peak || peak > to || from < 0 && to > 0 { continue }
            if c == 0 || c <= from || c >= to { return 0 }
            s *= c < peak ? Float(c &- from) / Float(peak &- from) : Float(to &- c) / Float(to &- peak)
        }
        return s
    }

    private func holds(
        _ b: FontBytes, _ at: Int, _ coordinates: [F2Dot14], _ scalars: inout Scalars, _ walk: inout Walk, depth: Int
    ) -> Bool {
        walk.budget &-= 16
        guard depth < 16, walk.budget > 0 else { return false }
        func child(_ o: Int) -> Int { let v = b.u8(o) &<< 16 | b.u16(o &+ 1); return v == 0 ? 0 : at &+ v }
        switch b.u16(at) {
        case 1:
            let axis = b.u16(at &+ 2), c = axis < coordinates.count ? Int(coordinates[axis].rawValue) : 0
            return b.i16(at &+ 4) <= c && c <= b.i16(at &+ 6)
        case 2:
            var v = [Double(b.i16(at &+ 2))]
            add(b, b.u32(at &+ 4), to: &v, coordinates, &scalars, &walk)
            return v[0] > 0
        case 3, 4:
            let isAnd = b.u16(at) == 3
            for i in 0..<b.u8(at &+ 2) {
                let o = child(at &+ 3 &+ i &* 3)
                if (o == 0 || holds(b, o, coordinates, &scalars, &walk, depth: depth &+ 1)) != isAnd { return !isAnd }
            }
            return isAnd
        case 5:
            let o = child(at &+ 2)
            return !(o == 0 || holds(b, o, coordinates, &scalars, &walk, depth: depth &+ 1))
        default: return false
        }
    }

    // MARK: - Numbers

    /// A number of one to five bytes. The first bits say how many.
    private static func number(_ b: borrowing FontBytes, _ at: inout Int, _ end: Int) -> Int? {
        let first = b.u8(at), more = first < 0x80 ? 0 : first < 0xC0 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
        guard at < end, at &+ more < end else { return nil }
        var v = more == 4 ? 0 : first & (0xFF &>> (more &+ 1))
        for i in 0..<more { v = v &<< 8 | b.u8(at &+ 1 &+ i) }
        at &+= 1 &+ more
        return v
    }

    /// Numbers in runs that share a size.
    private struct PackedNumbers {
        var at: Int
        let end: Int
        private var left = 0
        private var size = 0

        init(at: Int, end: Int) { self.at = at; self.end = end }

        mutating func next(_ b: borrowing FontBytes) -> Int? {
            if left == 0 {
                guard at < end else { return nil }
                let c = b.u8(at)
                at &+= 1
                left = (c & 0x3F) &+ 1
                size = c & 0xC0 == 0x80 ? 0 : c & 0xC0 == 0xC0 ? 4 : c & 0xC0 == 0x40 ? 2 : 1
            }
            guard at &+ size <= end else { return nil }
            left &-= 1
            let p = at
            at &+= size
            return size == 0 ? 0 : size == 1 ? b.i8(p) : size == 2 ? b.i16(p) : b.i32(p)
        }
    }
}

/// Remembers an outline to draw it somewhere else.
struct OutlineRecording: OutlineSink {
    private enum Verb: UInt8 { case move, line, quad, cubic, close }
    private var verbs: [Verb] = []
    private var points: [Point2D] = []

    mutating func removeAll() { verbs.removeAll(keepingCapacity: true); points.removeAll(keepingCapacity: true) }
    mutating func moveTo(_ p: Point2D) { verbs.append(.move); points.append(p) }
    mutating func lineTo(_ p: Point2D) { verbs.append(.line); points.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { verbs.append(.quad); points.append(control); points.append(to) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { verbs.append(.cubic); points.append(c1); points.append(c2); points.append(to) }
    mutating func close() { verbs.append(.close) }

    func draw<S: OutlineSink>(_ t: AffineTransform2D, into sink: inout S) {
        var k = 0
        for v in verbs {
            switch v {
            case .move: sink.moveTo(t.apply(points[k])); k &+= 1
            case .line: sink.lineTo(t.apply(points[k])); k &+= 1
            case .quad: sink.quadTo(control: t.apply(points[k]), to: t.apply(points[k &+ 1])); k &+= 2
            case .cubic: sink.cubicTo(c1: t.apply(points[k]), c2: t.apply(points[k &+ 1]), to: t.apply(points[k &+ 2])); k &+= 3
            case .close: sink.close()
            }
        }
    }
}
