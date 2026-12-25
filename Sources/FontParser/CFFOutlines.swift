// FontParser/CFFOutlines.swift
// Where things are in a `CFF ` or `CFF2` table, and the interpreter for Type 2 charstrings.

import FontCore

/// An INDEX: a list of byte strings.
package struct CFFIndex: BitwiseCopyable, Sendable {
    package private(set) var count = 0
    package private(set) var offsetSize = 0
    /// Where the numbers are that say where each part starts, counted from 1.
    package private(set) var offsets = 0
    /// End of the whole structure, or 0 if it is broken.
    package private(set) var end = 0

    package init() {}
    package init(_ b: borrowing FontBytes, _ at: Int, wide: Bool) {
        guard at > 0 else { return }
        count = wide ? b.u32(at) : b.u16(at)
        let p = at &+ (wide ? 4 : 2)
        if count == 0 { end = p; return }
        offsetSize = b.u8(p)
        offsets = p &+ 1
        guard offsetSize >= 1, offsetSize <= 4, offsets &+ (count &+ 1) &* offsetSize <= b.count else { self = CFFIndex(); return }
        end = base &+ offset(b, count)
    }
    private var base: Int { offsets &+ (count &+ 1) &* offsetSize &- 1 }
    private func offset(_ b: borrowing FontBytes, _ i: Int) -> Int {
        var v = 0
        for k in 0..<offsetSize { v = v &<< 8 | b.u8(offsets &+ i &* offsetSize &+ k) }
        return v
    }
    package func range(_ b: borrowing FontBytes, _ i: Int) -> Range<Int>? {
        guard i >= 0, i < count else { return nil }
        let start = base &+ offset(b, i), stop = base &+ offset(b, i &+ 1)
        return start <= stop && stop <= b.count ? start..<stop : nil
    }
    /// Subroutine numbers are stored with this much subtracted.
    package var bias: Int { count < 1240 ? 107 : count < 33900 ? 1131 : 32768 }
}

/// Integer operands of one operator in a DICT.
package enum CFFDict {
    /// The last two operands of `op`, or `nil` if the DICT doesn't have it.
    package static func find(_ b: borrowing FontBytes, _ range: Range<Int>, _ op: Int) -> (Int, Int)? {
        var p = range.lowerBound, last = 0, before = 0
        while p < range.upperBound {
            let v = b.u8(p); p &+= 1
            var n = 0
            switch v {
            case 0...27:
                var o = v
                if v == 12 { o = 1200 &+ b.u8(p); p &+= 1 }
                if o == op { return (before, last) }
                last = 0; before = 0
                continue
            case 28: n = b.i16(p); p &+= 2
            case 29: n = b.i32(p); p &+= 4
            case 30:
                while p < range.upperBound { let c = b.u8(p); p &+= 1; if c & 15 == 15 || c &>> 4 == 15 { break } }
            case 32...246: n = v &- 139
            case 247...250: n = (v &- 247) &* 256 &+ b.u8(p) &+ 108; p &+= 1
            case 251...254: n = -(v &- 251) &* 256 &- b.u8(p) &- 108; p &+= 1
            default: continue
            }
            before = last; last = n
        }
        return nil
    }
}

/// Where everything is in the table.
package struct CFFTable: Sendable {
    package struct Font: Sendable { package let dict, data: Range<Int>, subrs: CFFIndex, variation: Int }
    package let range: Range<Int>, isCFF2: Bool, isCID: Bool
    package let top: Range<Int>, names: CFFIndex, strings: CFFIndex, globals: CFFIndex, charstrings: CFFIndex
    /// Just one unless the font is CID-keyed.
    package private(set) var fonts: [Font] = []
    /// Where the table of deltas for `blend` is, or 0.
    package let variations: Int
    private let charset: Int, selector: Int

    package init?(_ whole: borrowing FontBytes, _ range: Range<Int>, isCFF2: Bool) {
        let b = FontBytes(whole.raw, end: range.upperBound), at = range.lowerBound, header = at &+ b.u8(at &+ 2)
        self.range = range; self.isCFF2 = isCFF2
        names = isCFF2 ? CFFIndex() : CFFIndex(b, header, wide: false)
        let tops = isCFF2 ? CFFIndex() : CFFIndex(b, names.end, wide: false)
        guard let first = isCFF2 ? header..<header &+ b.u16(at &+ 3) : tops.range(b, 0) else { return nil }
        let top = first
        self.top = top
        strings = isCFF2 ? CFFIndex() : CFFIndex(b, tops.end, wide: false)
        globals = CFFIndex(b, isCFF2 ? top.upperBound : strings.end, wide: isCFF2)
        /// What an operator without its offset, or with 0, points to is absent.
        func place(_ op: Int) -> Int { CFFDict.find(b, top, op).map { $0.1 > 0 ? at &+ $0.1 : 0 } ?? 0 }
        charstrings = CFFIndex(b, place(17), wide: isCFF2)
        guard charstrings.count > 0 else { return nil }
        isCID = !isCFF2 && CFFDict.find(b, top, 1230) != nil
        charset = CFFDict.find(b, top, 15)?.1 ?? 0
        selector = place(1237)
        variations = isCFF2 && place(24) > 0 ? place(24) &+ 2 : 0

        func font(_ dict: Range<Int>) -> Font {
            guard let (size, offset) = CFFDict.find(b, dict, 18), size >= 0, offset > 0, at &+ offset &+ size <= b.count else {
                return Font(dict: dict, data: 0..<0, subrs: CFFIndex(), variation: 0)
            }
            let r = at &+ offset..<at &+ offset &+ size, subrs = CFFDict.find(b, r, 19)?.1 ?? 0
            return Font(dict: dict, data: r, subrs: subrs > 0 ? CFFIndex(b, r.lowerBound &+ subrs, wide: isCFF2) : CFFIndex(), variation: CFFDict.find(b, r, 22)?.1 ?? 0)
        }
        if place(1236) > 0 {
            let list = CFFIndex(b, place(1236), wide: isCFF2)
            for i in 0..<min(list.count, 65536) { fonts.append(font(list.range(b, i) ?? 0..<0)) }
        } else { fonts = [font(top)] }
    }

    /// Which of `fonts` a glyph belongs to.
    package func font(of g: Int, _ b: borrowing FontBytes) -> Int {
        guard selector != 0 else { return 0 }
        let format = b.u8(selector), wide = format == 4, size = wide ? 6 : 3, first = selector &+ (wide ? 5 : 3)
        if format == 0 { return b.u8(selector &+ 1 &+ g) }
        guard format == 3 || wide else { return 0 }
        let i = max(0, partitionPoint(wide ? b.u32(selector &+ 1) : b.u16(selector &+ 1)) { (wide ? b.u32(first &+ $0 &* size) : b.u16(first &+ $0 &* size)) <= g } &- 1)
        return wide ? b.u16(first &+ i &* size &+ 4) : b.u8(first &+ i &* size &+ 2)
    }

    /// Names of all glyphs as numbers, or their CIDs.
    package func names(_ b: borrowing FontBytes) -> [Int] {
        let n = charstrings.count, at = range.lowerBound &+ charset, format = b.u8(at)
        // The character sets for experts, 1 and 2, aren't worth having.
        if charset <= 2 { return charset == 0 || isCID ? Array(0..<n) : Array(repeating: 0, count: n) }
        var out = [0], p = at &+ 1
        if format == 0 { while out.count < n { out.append(b.u16(p)); p &+= 2 }; return out }
        while out.count < n, p < b.count {
            let first = b.u16(p), more = format == 2 ? b.u16(p &+ 2) : b.u8(p &+ 2)
            for k in 0...more where out.count < n { out.append(first &+ k) }
            p &+= format == 2 ? 4 : 3
        }
        while out.count < n { out.append(0) }
        return out
    }

    /// The name, as a number, of a character of Adobe's standard encoding.
    package static func standardName(_ code: Int) -> Int? {
        switch code {
        case 32...126: return code &- 31
        case 161...175: return code &- 65
        case 177...180: return code &- 66
        case 182...189: return code &- 67
        case 191: return 123
        case 193...200: return code &- 69
        case 202, 203: return code &- 70
        case 205...208: return code &- 71
        case 225: return 138
        case 227: return 139
        case 232...235: return code &- 92
        case 241: return 144
        case 245: return 145
        case 248...251: return code &- 102
        default: return nil
        }
    }

    /// The glyph for such a character, for accented letters built by `endchar`.
    fileprivate func standardGlyph(_ b: borrowing FontBytes, _ code: Int) -> Range<Int>? {
        guard let id = Self.standardName(code) else { return nil }
        return names(b).firstIndex(of: id).flatMap { charstrings.range(b, $0) }
    }
}

/// The table at one design-space position, ready to draw.
struct CFFOutlines: Sendable {
    let table: CFFTable
    /// Scalars of the regions each set of deltas refers to.
    private var blends: [[Float]] = []

    init?(_ b: borrowing FontBytes, _ range: Range<Int>, isCFF2: Bool, coordinates: [F2Dot14]) {
        guard let t = CFFTable(b, range, isCFF2: isCFF2) else { return nil }
        table = t
        guard t.variations != 0 else { return }
        let scalars = ItemVariations(b, t.variations, coordinates: coordinates).scalars
        for i in 0..<b.u16(t.variations &+ 6) {
            let data = t.variations &+ b.u32(t.variations &+ 8 &+ i &* 4)
            blends.append((0..<b.u16(data &+ 4)).map { let r = b.u16(data &+ 6 &+ $0 &* 2); return r < scalars.count ? scalars[r] : 0 })
        }
    }

    func draw<S: OutlineSink>(_ b: borrowing FontBytes, _ g: Int, into sink: inout S) -> Bool {
        let k = table.font(of: g, b)
        guard let code = table.charstrings.range(b, g), k < table.fonts.count else { return false }
        let subrs = table.fonts[k].subrs, v = table.fonts[k].variation
        var run = Charstring(subrs: subrs, globals: table.globals, isCFF2: table.isCFF2)
        guard run.execute(b, code, blends, variation: v, into: &sink) else { return false }
        if let (dx, dy, base, accent) = run.accent {
            guard let base = table.standardGlyph(b, base), let accent = table.standardGlyph(b, accent) else { return false }
            for (code, x, y) in [(base, Float(0), Float(0)), (accent, dx, dy)] {
                var part = Charstring(subrs: subrs, globals: table.globals, isCFF2: false)
                part.x = x; part.y = y
                guard part.execute(b, code, blends, variation: v, into: &sink) else { return false }
            }
        }
        return true
    }
}

/// Operands used as indices. Nonsense becomes an index nothing has.
private func whole(_ v: Float) -> Int { abs(v) < 1e9 ? Int(v) : -1 << 40 }

private struct Charstring {
    let subrs: CFFIndex
    let globals: CFFIndex
    let isCFF2: Bool
    var x: Float = 0
    var y: Float = 0
    /// Set when the glyph turns out to be two others on top of each other.
    var accent: (Float, Float, Int, Int)? = nil

    private var stack = InlineArray<514, Float>(repeating: 0)
    private var n = 0
    private var stems = 0
    private var hasWidth = false
    private var isOpen = false
    private var budget = 1 << 18

    init(subrs: CFFIndex, globals: CFFIndex, isCFF2: Bool) {
        self.subrs = subrs; self.globals = globals; self.isCFF2 = isCFF2
        hasWidth = isCFF2
    }

    private mutating func push(_ v: Float) { if n < 513 { stack[n] = v; n &+= 1 } }
    private mutating func pop() -> Float { if n == 0 { return 0 }; n &-= 1; return stack[n] }

    /// Starts a contour. `operands` is how many the operator takes; an extra one in front is the advance width.
    private mutating func move<S: OutlineSink>(_ operands: Int, horizontal: Bool, _ sink: inout S) {
        let first = !hasWidth && n > operands ? 1 : 0
        hasWidth = true
        if horizontal { x += stack[first] }
        if operands == 2 { y += stack[first &+ 1] } else if !horizontal { y += stack[first] }
        if isOpen { sink.close() }
        isOpen = true
        sink.moveTo(Point2D(x: x, y: y))
    }
    private mutating func line<S: OutlineSink>(_ dx: Float, _ dy: Float, _ sink: inout S) {
        x += dx; y += dy
        sink.lineTo(Point2D(x: x, y: y))
    }
    private mutating func curve<S: OutlineSink>(
        _ x1: Float, _ y1: Float, _ x2: Float, _ y2: Float, _ x3: Float, _ y3: Float, _ sink: inout S
    ) {
        let a = Point2D(x: x + x1, y: y + y1), b = Point2D(x: a.x + x2, y: a.y + y2)
        x = b.x + x3; y = b.y + y3
        sink.cubicTo(c1: a, c2: b, to: Point2D(x: x, y: y))
    }

    mutating func execute<S: OutlineSink>(
        _ b: borrowing FontBytes, _ code: Range<Int>, _ blends: [[Float]], variation: Int, into sink: inout S
    ) -> Bool {
        var p = code.lowerBound, end = code.upperBound
        var frames = InlineArray<16, (Int, Int)>(repeating: (0, 0)), depth = 0
        var variation = variation
        var storage = InlineArray<32, Float>(repeating: 0)
        while true {
            if p >= end {
                // CFF2 leaves out `return` and `endchar`.
                if depth == 0 { break }
                depth &-= 1
                (p, end) = frames[depth]
                continue
            }
            budget &-= 1
            guard budget > 0 else { return false }
            let op = b.u8(p); p &+= 1
            switch op {
            case 28: push(Float(b.i16(p))); p &+= 2; continue
            case 32...246: push(Float(op &- 139)); continue
            case 247...250: push(Float((op &- 247) &* 256 &+ b.u8(p) &+ 108)); p &+= 1; continue
            case 251...254: push(Float(-(op &- 251) &* 256 &- b.u8(p) &- 108)); p &+= 1; continue
            case 255: push(Float(b.i32(p)) / 65536); p &+= 4; continue
            case 10, 29:
                let list = op == 10 ? subrs : globals
                guard depth < 16, let r = list.range(b, whole(pop()) &+ list.bias) else { return false }
                frames[depth] = (p, end); depth &+= 1
                p = r.lowerBound; end = r.upperBound
                continue
            case 11: p = end; continue
            case 14:
                if !isCFF2, n >= 4 {
                    accent = (x + stack[n &- 4], y + stack[n &- 3], whole(stack[n &- 2]), whole(stack[n &- 1]))
                }
                if isOpen { sink.close(); isOpen = false }
                return true
            case 15 where isCFF2:
                variation = whole(pop()); continue
            case 16 where isCFF2:
                let count = whole(pop())
                let scalars = variation >= 0 && variation < blends.count ? blends[variation] : []
                let k = scalars.count, base = n &- count &* (k &+ 1)
                guard count >= 0, count <= 513, base >= 0 else { return false }
                for i in 0..<count {
                    var v = stack[base &+ i]
                    for j in 0..<k { v += stack[base &+ count &+ i &* k &+ j] * scalars[j] }
                    stack[base &+ i] = v
                }
                n = base &+ count
                continue
            case 1, 3, 18, 23:
                stems &+= n / 2; hasWidth = true
            case 19, 20:
                stems &+= n / 2; hasWidth = true
                p &+= (stems &+ 7) / 8
            case 21: move(2, horizontal: true, &sink)
            case 22: move(1, horizontal: true, &sink)
            case 4: move(1, horizontal: false, &sink)
            case 5, 25:
                var i = 0
                let lines = op == 5 ? n : n &- 6
                while i &+ 2 <= lines { line(stack[i], stack[i &+ 1], &sink); i &+= 2 }
                if op == 25, i &+ 6 <= n {
                    curve(stack[i], stack[i &+ 1], stack[i &+ 2], stack[i &+ 3], stack[i &+ 4], stack[i &+ 5], &sink)
                }
            case 6, 7:
                for i in 0..<n { if (op == 6) == (i & 1 == 0) { line(stack[i], 0, &sink) } else { line(0, stack[i], &sink) } }
            case 8, 24:
                var i = 0
                while i &+ 6 <= n {
                    curve(stack[i], stack[i &+ 1], stack[i &+ 2], stack[i &+ 3], stack[i &+ 4], stack[i &+ 5], &sink)
                    i &+= 6
                }
                if op == 24, i &+ 2 <= n { line(stack[i], stack[i &+ 1], &sink) }
            case 26, 27:
                var i = n & 1, extra: Float = n & 1 == 1 ? stack[0] : 0
                while i &+ 4 <= n {
                    if op == 26 { curve(extra, stack[i], stack[i &+ 1], stack[i &+ 2], 0, stack[i &+ 3], &sink) }
                    else { curve(stack[i], extra, stack[i &+ 1], stack[i &+ 2], stack[i &+ 3], 0, &sink) }
                    extra = 0; i &+= 4
                }
            case 30, 31:
                var i = 0, isHorizontal = op == 31
                while i &+ 4 <= n {
                    let last = n &- i == 5 ? stack[i &+ 4] : 0
                    if isHorizontal { curve(stack[i], 0, stack[i &+ 1], stack[i &+ 2], last, stack[i &+ 3], &sink) }
                    else { curve(0, stack[i], stack[i &+ 1], stack[i &+ 2], stack[i &+ 3], last, &sink) }
                    isHorizontal.toggle(); i &+= 4
                }
            case 12:
                let escape = b.u8(p); p &+= 1
                switch escape {
                case 34:
                    let s = stack, y0 = y
                    curve(s[0], 0, s[1], s[2], s[3], 0, &sink)
                    curve(s[4], 0, s[5], y0 - y, s[6], 0, &sink)
                case 35:
                    let s = stack
                    curve(s[0], s[1], s[2], s[3], s[4], s[5], &sink)
                    curve(s[6], s[7], s[8], s[9], s[10], s[11], &sink)
                case 36:
                    // The curve ends at the height it started from.
                    let s = stack
                    curve(s[0], s[1], s[2], s[3], s[4], 0, &sink)
                    curve(s[5], 0, s[6], s[7], s[8], -(s[1] + s[3] + s[7]), &sink)
                case 37:
                    let s = stack
                    let dx = s[0] + s[2] + s[4] + s[6] + s[8], dy = s[1] + s[3] + s[5] + s[7] + s[9]
                    curve(s[0], s[1], s[2], s[3], s[4], s[5], &sink)
                    if abs(dx) > abs(dy) { curve(s[6], s[7], s[8], s[9], s[10], -dy, &sink) }
                    else { curve(s[6], s[7], s[8], s[9], -dx, s[10], &sink) }
                default:
                    guard !isCFF2, compute(escape, &storage) else { return false }
                    continue
                }
            default: break
            }
            n = 0
            // Operators read operands without checking how many there are; missing ones count as 0.
            for i in 0..<12 { stack[i] = 0 }
        }
        if isOpen { sink.close(); isOpen = false }
        return true
    }

    /// Arithmetic and storage operators.
    private mutating func compute(_ op: Int, _ storage: inout InlineArray<32, Float>) -> Bool {
        switch op {
        case 3: let b = pop(), a = pop(); push(a != 0 && b != 0 ? 1 : 0)
        case 4: let b = pop(), a = pop(); push(a != 0 || b != 0 ? 1 : 0)
        case 5: push(pop() == 0 ? 1 : 0)
        case 9: push(abs(pop()))
        case 10: let b = pop(), a = pop(); push(a + b)
        case 11: let b = pop(), a = pop(); push(a - b)
        case 12: let b = pop(), a = pop(); push(b == 0 ? 0 : a / b)
        case 14: push(-pop())
        case 15: let b = pop(), a = pop(); push(a == b ? 1 : 0)
        case 18: _ = pop()
        case 20: let i = whole(pop()), v = pop(); if i >= 0, i < 32 { storage[i] = v }
        case 21: let i = whole(pop()); push(i >= 0 && i < 32 ? storage[i] : 0)
        case 22: let v2 = pop(), v1 = pop(), b = pop(), a = pop(); push(v1 <= v2 ? a : b)
        case 23: push(0.5)
        case 24: let b = pop(), a = pop(); push(a * b)
        case 26: push(max(0, pop()).squareRoot())
        case 27: let a = pop(); push(a); push(a)
        case 28: let b = pop(), a = pop(); push(b); push(a)
        case 29: let i = max(0, whole(pop())); push(i < n ? stack[n &- 1 &- i] : 0)
        case 30:
            let j = whole(pop()), count = whole(pop())
            guard count >= 0, count <= n else { return false }
            if count < 2 { return true }
            let base = n &- count, copy = stack, shift = (j % count &+ count) % count
            for i in 0..<count { stack[base &+ (i &+ shift) % count] = copy[base &+ i] }
        default: return false
        }
        return true
    }
}
