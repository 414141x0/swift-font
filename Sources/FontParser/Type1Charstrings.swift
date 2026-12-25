// FontParser/Type1Charstrings.swift

import FontCore

/// Runs Type 1 charstrings, and writes what they draw as Type 2 ones.
struct Type1Interpreter {
    /// Subroutines and glyphs, readable.
    let subrs: [[UInt8]]
    /// The glyph for a character of the standard encoding, for accented letters.
    var standard: [Int: [UInt8]] = [:]
    /// How much there is of each master, for fonts of several.
    var weights: [Double] = []
    /// From the font's units to those of the new font.
    var matrix = AffineTransform2D.identity

    private(set) var width = 0.0
    private var stack: [Double] = [], returned: [Double] = [], x = 0.0, y = 0.0, side = (x: 0.0, y: 0.0), origin = (x: 0.0, y: 0.0)
    /// Points of a flat curve that is being told by moves.
    private var flex: [(Double, Double)]?
    private var isOpen = false, isAccent = false, steps = 0
    /// 0 is a move, 1 a line, and 2 a curve.
    private var verbs: [UInt8] = [], points: [(Double, Double)] = []
    /// Level and upright stems, and which of them count from where on. Bits are their numbers, upright ones from 32 on.
    private var stems: [[(at: Double, size: Double)]] = [[], []], groups: [(at: Int, bits: UInt64)] = [(0, 0)]

    init(subrs: [[UInt8]]) { self.subrs = subrs }

    /// The Type 2 charstring, whose width is told by itself.
    mutating func convert(_ code: [UInt8]) -> [UInt8] {
        width = 0; origin = (0, 0); verbs = []; points = []; stems = [[], []]; groups = [(0, 0)]; isAccent = false; steps = 0
        start()
        _ = run(code[...], 0)
        return write()
    }
    private mutating func start() { stack = []; returned = []; flex = nil; isOpen = false; x = origin.x; y = origin.y }

    private mutating func move() {
        if flex != nil { return }
        if verbs.last == 0 { points[points.count &- 1] = (x, y) } else { verbs.append(0); points.append((x, y)) }
        isOpen = true
    }
    private mutating func line(_ dx: Double, _ dy: Double) { if !isOpen { move() }; x += dx; y += dy; verbs.append(1); points.append((x, y)) }
    private mutating func curve(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) {
        if !isOpen { move() }
        points.append((x + a, y + b)); points.append((x + a + c, y + b + d))
        x += a + c + e; y += b + d + f
        verbs.append(2); points.append((x, y))
    }
    private mutating func stem(_ axis: Int, _ at: Double, _ size: Double) {
        let at = at + (axis == 0 ? side.y : side.x)
        var i = stems[axis].firstIndex { $0.at == at && $0.size == size }
        // As many as there is room for on the stack.
        if i == nil, stems[axis].count < 23 { i = stems[axis].count; stems[axis].append((at, size)) }
        if let i { groups[groups.count &- 1].bits |= 1 &<< UInt64(i &+ axis &* 32) }
    }
    private mutating func newGroup() { if groups.last!.at == verbs.count { groups[groups.count &- 1].bits = 0 } else { groups.append((verbs.count, 0)) } }

    /// Whether the glyph is done.
    private mutating func run(_ code: ArraySlice<UInt8>, _ depth: Int) -> Bool {
        var i = code.startIndex
        func s(_ k: Int) -> Double { k < stack.count ? stack[k] : 0 }
        while i < code.endIndex {
            steps &+= 1
            if steps > 200_000 { return true }
            let c = Int(code[i])
            i &+= 1
            switch c {
            case 32...246: stack.append(Double(c &- 139)); continue
            case 247...254:
                guard i < code.endIndex else { return true }
                stack.append(Double(c < 251 ? (c &- 247) &* 256 &+ Int(code[i]) &+ 108 : -(c &- 251) &* 256 &- Int(code[i]) &- 108)); i &+= 1
                continue
            case 255:
                guard i &+ 4 <= code.endIndex else { return true }
                stack.append(Double(Int32(truncatingIfNeeded: code[i..<i &+ 4].reduce(0) { $0 &<< 8 | Int($1) }))); i &+= 4
                continue
            case 10:
                guard let n = stack.popLast().flatMap({ Int(exactly: $0) }), subrs.indices.contains(n), depth < 16 else { return true }
                if run(subrs[n][...], depth &+ 1) { return true }
                continue
            case 11: return false
            case 1: stem(0, s(0), s(1))
            case 3: stem(1, s(0), s(1))
            case 4: y += s(0); move()
            case 5: line(s(0), s(1))
            case 6: line(s(0), 0)
            case 7: line(0, s(0))
            case 8: curve(s(0), s(1), s(2), s(3), s(4), s(5))
            case 9: isOpen = false
            case 13: begin(s(0), 0, s(1))
            case 14: return true
            case 21: x += s(0); y += s(1); move()
            case 22: x += s(0); move()
            case 30: curve(0, s(0), s(1), s(2), s(3), 0)
            case 31: curve(s(0), 0, s(1), s(2), 0, s(3))
            case 12:
                guard i < code.endIndex else { return true }
                let c = code[i]
                i &+= 1
                switch c {
                case 1: for k in 0..<3 { stem(1, s(k &* 2), s(k &* 2 &+ 1)) }
                case 2: for k in 0..<3 { stem(0, s(k &* 2), s(k &* 2 &+ 1)) }
                case 6: accent(s(0), s(1), s(2), Int(exactly: s(3)) ?? 0, Int(exactly: s(4)) ?? 0); return true
                case 7: begin(s(0), s(1), s(2))
                case 12:
                    let b = stack.popLast() ?? 0, a = stack.popLast() ?? 0
                    stack.append(b == 0 ? 0 : a / b)
                    continue
                case 16: if !call() { return true }; continue
                case 17: stack.append(returned.popLast() ?? 0); continue
                case 33: break
                default: break
                }
            default: break
            }
            stack.removeAll(keepingCapacity: true)
        }
        return false
    }

    private mutating func begin(_ sx: Double, _ sy: Double, _ w: Double) {
        if !isAccent { width = w }
        side = (origin.x + sx, origin.y + sy)
        x = side.x; y = side.y
    }

    /// Draws a letter and what stands over it.
    private mutating func accent(_ bearing: Double, _ dx: Double, _ dy: Double, _ base: Int, _ top: Int) {
        guard !isAccent else { return }
        isAccent = true
        let left = side.x
        for (c, o) in [(base, (x: 0.0, y: 0.0)), (top, (x: left - bearing + dx, y: dy))] {
            guard let code = standard[c] else { continue }
            origin = o
            newGroup(); start()
            _ = run(code[...], 0)
        }
    }

    /// Procedures of the font's own, of which there is a fixed set. False if the charstring makes no sense.
    private mutating func call() -> Bool {
        guard let n = stack.popLast().flatMap({ Int(exactly: $0) }), let count = stack.popLast().flatMap({ Int(exactly: $0) }), count >= 0, count <= stack.count else { return false }
        let args = Array(stack.suffix(count))
        stack.removeLast(count)
        switch n {
        case 1: if !isOpen { move() }; flex = []
        case 2: flex?.append((x, y))
        case 0:
            if let f = flex, f.count >= 7 {
                flex = nil
                verbs.append(2); verbs.append(2); points += f[1..<7]
                (x, y) = f[6]
            }
            flex = nil
            returned = args.count >= 3 ? [args[2], args[1]] : []
        case 3: newGroup(); returned = args
        case 12, 13: returned = []
        case 14...18 where !weights.isEmpty:
            // Sums of what each master has more than the first one.
            let results = n == 18 ? 6 : n &- 13, k = weights.count
            guard args.count == results &* k else { return false }
            returned = (0..<results).map { r in (1..<max(1, k)).reduce(args[r]) { $0 + args[results &+ r &* (k &- 1) &+ $1 &- 1] * weights[$1] } }.reversed()
        default: returned = args.reversed()
        }
        return true
    }

    // MARK: - Writing

    private func write() -> [UInt8] {
        var out: [UInt8] = []
        func round(_ v: Double) -> Int { Int((max(-32000, min(32000, v)) * 65536).rounded()) }
        func number(_ v: Int) { CFFWriter.fixed(v, &out) }
        let m = matrix, isUpright = m.xy == 0 && m.yx == 0
        number(round(width * Double(m.xx)))

        // Stems in order, each from the end of the last one.
        var places: [Int: Int] = [:], total = 0, masks: [(at: Int, bits: UInt64)] = []
        if isUpright {
            let used = groups.reduce(0) { $0 | $1.bits }, isAlways = groups.allSatisfy { $0.bits == used }
            for axis in 0..<2 {
                let scale = Double(axis == 0 ? m.yy : m.xx), shift = axis == 0 ? Double(m.dy) : Double(m.dx)
                let order = stems[axis].indices.sorted { (stems[axis][$0].at, stems[axis][$0].size, $0) < (stems[axis][$1].at, stems[axis][$1].size, $1) }
                if order.isEmpty { continue }
                var end = 0
                for i in order {
                    let s = stems[axis][i], a = round(s.at * scale + shift), isEdge = axis == 0 && (s.size == -20 || s.size == -21), size = round(isEdge ? s.size : s.size * scale)
                    number(a &- end); number(size)
                    end = a &+ size
                    places[i &+ axis &* 32] = total; total &+= 1
                }
                out.put8(axis == 0 ? (isAlways ? 1 : 18) : isAlways ? 3 : 23)
            }
            if !isAlways, total > 0 {
                for g in groups {
                    var bits: UInt64 = 0
                    for (i, p) in places where g.bits >> UInt64(i) & 1 != 0 { bits |= 1 &<< UInt64(63 &- p) }
                    masks.append((g.at, bits))
                }
            }
        }
        var p = 0, mask = 0, last = (0, 0)
        func step(_ point: (Double, Double)) -> (Int, Int) {
            let q = isIdentity ? point : (point.0 * Double(m.xx) + point.1 * Double(m.xy) + Double(m.dx), point.0 * Double(m.yx) + point.1 * Double(m.yy) + Double(m.dy)), at = (round(q.0), round(q.1))
            defer { last = at }
            return (at.0 &- last.0, at.1 &- last.1)
        }
        let isIdentity = m == .identity
        for (i, v) in verbs.enumerated() {
            while mask < masks.count, masks[mask].at <= i {
                out.put8(19)
                for k in 0..<(total &+ 7) / 8 { out.put8(Int(truncatingIfNeeded: masks[mask].bits &>> UInt64(56 &- k &* 8) & 0xFF)) }
                mask &+= 1
            }
            let a = step(points[p])
            if v == 2 {
                let b = step(points[p &+ 1]), c = step(points[p &+ 2])
                p &+= 3
                if a.1 == 0, c.0 == 0 { number(a.0); number(b.0); number(b.1); number(c.1); out.put8(31) }
                else if a.0 == 0, c.1 == 0 { number(a.1); number(b.0); number(b.1); number(c.0); out.put8(30) }
                else { for q in [a, b, c] { number(q.0); number(q.1) }; out.put8(8) }
                continue
            }
            p &+= 1
            if a.1 == 0 { number(a.0); out.put8(v == 0 ? 22 : 6) } else if a.0 == 0 { number(a.1); out.put8(v == 0 ? 4 : 7) } else { number(a.0); number(a.1); out.put8(v == 0 ? 21 : 5) }
        }
        out.put8(14)
        return out
    }
}
