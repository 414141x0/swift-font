// FontGraphics/SVGReader.swift
// Reads the text of SVG documents: elements, attributes, numbers, colours, transforms and path data.

import FontCore

/// A name or keyword, short enough to be kept as a number.
struct Name: Hashable, BitwiseCopyable, Sendable {
    private var a: UInt64 = 0, b: UInt64 = 0, c: UInt64 = 0
    static let none = Name()
    init() {}
    /// Bytes past the 24th only tell whether two names differ.
    init(_ s: borrowing Span<UInt8>, _ r: Range<Int>) {
        var i = 0
        for k in r { append(s[k], i); i &+= 1 }
    }
    init(_ s: String) {
        var i = 0
        for v in s.utf8 { append(v, i); i &+= 1 }
    }
    private mutating func append(_ v: UInt8, _ i: Int) {
        let bits = UInt64(v) &<< UInt64((i & 7) &* 8)
        if i < 8 { a |= bits } else if i < 16 { b |= bits } else if i < 24 { c |= bits } else { c = c &* 31 ^ UInt64(v) }
    }
}

struct SVGElement: Sendable {
    var name = Name.none
    /// In the order they are written. Values are where they are in the text.
    var attributes: [(name: Name, value: Range<Int>)] = []
    var children: [Int] = []
    var text: Range<Int> = 0..<0

    func value(_ n: Name) -> Range<Int>? { for a in attributes where a.name == n { return a.value }; return nil }
}

/// The elements of a document. The first is its root.
struct SVGDocument: Sendable {
    let text: [UInt8]
    private(set) var elements: [SVGElement] = []
    private(set) var ids: [Name: Int] = [:]
    /// From `style` elements, in order: what they apply to, and their declarations.
    private(set) var rules: [(selector: Name, declarations: Range<Int>)] = []

    init(_ text: [UInt8]) {
        self.text = text
        read(text.span)
    }

    private mutating func read(_ s: Span<UInt8>) {
        var open: [Int] = [], p = 0
        let id = Name("id"), style = Name("style")
        func skip(past end: String) {
            let bytes = Array(end.utf8)
            while p < s.count {
                var k = 0
                while k < bytes.count, p &+ k < s.count, s[p &+ k] == bytes[k] { k &+= 1 }
                if k == bytes.count { p &+= k; return }
                p &+= 1
            }
        }
        func startsWith(_ t: String) -> Bool {
            var k = p
            for v in t.utf8 { if k >= s.count || s[k] != v { return false }; k &+= 1 }
            return true
        }
        while p < s.count {
            guard s[p] == 0x3C else { p &+= 1; continue }
            if startsWith("<!--") { skip(past: "-->"); continue }
            if startsWith("<![CDATA[") { p &+= 9; continue }
            if startsWith("<?") { skip(past: "?>"); continue }
            if startsWith("<!") {
                // A document type, maybe with definitions in brackets.
                var depth = 0
                while p < s.count {
                    if s[p] == 0x5B { depth &+= 1 } else if s[p] == 0x5D { depth &-= 1 } else if s[p] == 0x3E, depth <= 0 { break }
                    p &+= 1
                }
                p &+= 1
                continue
            }
            if startsWith("</") {
                let end = p
                if let e = open.popLast(), elements[e].name == style {
                    elements[e].text = elements[e].text.lowerBound..<end
                    readRules(s, elements[e].text)
                }
                skip(past: ">")
                continue
            }
            p &+= 1
            var element = SVGElement()
            element.name = Self.name(s, &p)
            var isEmpty = false
            while p < s.count {
                while p < s.count, s[p] <= 0x20 { p &+= 1 }
                guard p < s.count else { break }
                if s[p] == 0x3E { p &+= 1; break }
                if s[p] == 0x2F { isEmpty = true; p &+= 1; continue }
                let start = p, n = Self.name(s, &p)
                while p < s.count, s[p] <= 0x20 { p &+= 1 }
                guard p < s.count, s[p] == 0x3D else { if p == start { p &+= 1 }; continue }
                p &+= 1
                while p < s.count, s[p] <= 0x20 { p &+= 1 }
                guard p < s.count, s[p] == 0x22 || s[p] == 0x27 else { continue }
                let quote = s[p], first = p &+ 1
                p = first
                while p < s.count, s[p] != quote { p &+= 1 }
                element.attributes.append((n, first..<p))
                p &+= 1
            }
            element.text = p..<p
            let index = elements.count
            if let r = element.value(id) { ids[Name(s, r)] = index }
            elements.append(element)
            if let parent = open.last { elements[parent].children.append(index) }
            // More nesting than this is no picture.
            if !isEmpty { open.append(index) }
            if open.count > 256 { break }
        }
    }

    /// A name without the namespace in front of it.
    private static func name(_ s: borrowing Span<UInt8>, _ p: inout Int) -> Name {
        var start = p
        while p < s.count, s[p] > 0x20, s[p] != 0x3D, s[p] != 0x3E, s[p] != 0x2F {
            if s[p] == 0x3A { start = p &+ 1 }
            p &+= 1
        }
        return Name(s, start..<p)
    }

    private mutating func readRules(_ s: borrowing Span<UInt8>, _ r: Range<Int>) {
        var p = r.lowerBound
        while p < r.upperBound {
            var selectors: [Name] = [], start = p
            while true {
                let isOver = p >= r.upperBound || s[p] == 0x7B
                if isOver || s[p] == 0x2C {
                    var a = start, b = p
                    while a < b, s[a] <= 0x20 { a &+= 1 }
                    while b > a, s[b &- 1] <= 0x20 { b &-= 1 }
                    if a < b { selectors.append(Name(s, a..<b)) }
                    start = p &+ 1
                }
                if isOver { break }
                p &+= 1
            }
            let body = p &+ 1
            while p < r.upperBound, s[p] != 0x7D { p &+= 1 }
            if body <= p { for n in selectors { rules.append((n, body..<p)) } }
            p &+= 1
        }
    }
}

/// Reads values out of an attribute, one after the other.
struct SVGScanner: ~Escapable {
    private let s: Span<UInt8>
    private(set) var at: Int
    let end: Int

    @_lifetime(copy s)
    init(_ s: Span<UInt8>, _ r: Range<Int>) { self.s = s; at = r.lowerBound; end = r.upperBound }

    var isAtEnd: Bool { at >= end }
    var rest: Range<Int> { at..<max(at, end) }
    func peek() -> UInt8 { at < end ? s[at] : 0 }
    @_lifetime(self: copy self) mutating func advance() { at &+= 1 }
    @_lifetime(self: copy self) mutating func skipSpace(commas: Bool = false) { while at < end, s[at] <= 0x20 || commas && s[at] == 0x2C { at &+= 1 } }
    @_lifetime(self: copy self) mutating func skip(_ c: UInt8) -> Bool {
        skipSpace()
        if peek() == c, at < end { at &+= 1; return true }
        return false
    }

    /// Letters, digits and hyphens.
    @_lifetime(self: copy self) mutating func word() -> Name {
        skipSpace()
        let start = at
        while at < end, (s[at] | 0x20) &- 0x61 < 26 || s[at] &- 0x30 < 10 || s[at] == 0x2D { at &+= 1 }
        return Name(s, start..<at)
    }

    /// The letters right after a number.
    @_lifetime(self: copy self) mutating func suffix() -> Name {
        let start = at
        while at < end, (s[at] | 0x20) &- 0x61 < 26 { at &+= 1 }
        return Name(s, start..<at)
    }

    /// The next number, after white space and commas.
    @_lifetime(self: copy self) mutating func number() -> Float? {
        skipSpace(commas: true)
        let start = at
        var negative = false, digits = 0, mantissa: Double = 0, exponent = 0
        if peek() == 0x2D { negative = true; at &+= 1 } else if peek() == 0x2B { at &+= 1 }
        while at < end, s[at] &- 0x30 < 10 { mantissa = mantissa * 10 + Double(s[at] &- 0x30); digits &+= 1; at &+= 1 }
        if peek() == 0x2E {
            at &+= 1
            while at < end, s[at] &- 0x30 < 10 { mantissa = mantissa * 10 + Double(s[at] &- 0x30); digits &+= 1; exponent &-= 1; at &+= 1 }
        }
        if digits == 0 { at = start; return nil }
        if (peek() | 0x20) == 0x65 {
            // Not the start of a unit such as `em`.
            var k = at &+ 1, minus = false, e = 0
            if k < end, s[k] == 0x2D || s[k] == 0x2B { minus = s[k] == 0x2D; k &+= 1 }
            if k < end, s[k] &- 0x30 < 10 {
                while k < end, s[k] &- 0x30 < 10 { e = min(e &* 10 &+ Int(s[k] &- 0x30), 999); k &+= 1 }
                exponent &+= minus ? -e : e
                at = k
            }
        }
        var power = 1.0, base = 10.0, n = min(exponent.magnitude, 400)
        while n > 0 { if n & 1 == 1 { power *= base }; base *= base; n &>>= 1 }
        let v = exponent < 0 ? mantissa / power : mantissa * power
        return Float(negative ? -v : v)
    }

    /// An opacity, as a number or a percentage.
    @_lifetime(self: copy self) mutating func fraction() -> Float? {
        guard let v = length(1) else { return nil }
        return min(max(v, 0), 1)
    }

    /// A length in user units, or a percentage of `whole`.
    @_lifetime(self: copy self) mutating func length(_ whole: Float) -> Float? {
        guard let v = number() else { return nil }
        if peek() == 0x25 { at &+= 1; return v / 100 * whole }
        switch suffix() {
        case Name("pt"): return v * 4 / 3
        case Name("pc"): return v * 16
        case Name("in"): return v * 96
        case Name("cm"): return v * 96 / 2.54
        case Name("mm"): return v * 96 / 25.4
        default: return v
        }
    }

    /// Flags in arcs may be written without anything between them.
    @_lifetime(self: copy self) mutating func flag() -> Bool? {
        skipSpace(commas: true)
        let c = peek()
        guard c == 0x30 || c == 0x31 else { return nil }
        at &+= 1
        return c == 0x31
    }

    @_lifetime(self: copy self) mutating func transform() -> AffineTransform2D {
        var t = AffineTransform2D.identity
        while !isAtEnd {
            skipSpace(commas: true)
            let kind = word()
            guard kind != .none, skip(0x28) else { break }
            var v: [Float] = []
            while let n = number() { v.append(n); _ = suffix() }
            _ = skip(0x29)
            func value(_ i: Int, _ other: Float = 0) -> Float { i < v.count ? v[i] : other }
            let angle = value(0) * .pi / 180
            switch kind {
            case Name("matrix") where v.count == 6: t = t.concatenated(AffineTransform2D(xx: v[0], yx: v[1], xy: v[2], yy: v[3], dx: v[4], dy: v[5]))
            case Name("translate"): t = t.concatenated(.translation(dx: value(0), dy: value(1)))
            case Name("scale"): t = t.concatenated(.scale(sx: value(0, 1), sy: value(1, value(0, 1))))
            case Name("rotate"): t = t.concatenated(AffineTransform2D.rotation(angle).around(Point2D(x: value(1), y: value(2))))
            case Name("skewX"): t = t.concatenated(AffineTransform2D(xx: 1, yx: 0, xy: FloatMath.tan(angle), yy: 1, dx: 0, dy: 0))
            case Name("skewY"): t = t.concatenated(AffineTransform2D(xx: 1, yx: FloatMath.tan(angle), xy: 0, yy: 1, dx: 0, dy: 0))
            default: break
            }
        }
        return t
    }

    @_lifetime(self: copy self) mutating func path() -> Path {
        var path = Path(), command: UInt8 = 0
        var p = Point2D.zero, start = Point2D.zero, control = Point2D.zero
        // Whether the last command was a curve that smooth ones continue.
        var last: UInt8 = 0
        while true {
            skipSpace(commas: true)
            if isAtEnd { break }
            let c = peek()
            if (c | 0x20) &- 0x61 < 26 { command = c; at &+= 1 } else if command == 0 { break }
            let isRelative = command & 0x20 != 0, kind = command | 0x20
            let o = isRelative ? p : .zero
            func moved(_ x: Float, _ y: Float) -> Point2D { Point2D(x: o.x + x, y: o.y + y) }
            switch kind {
            case 0x7A: // z
                path.close(); p = start; last = kind
                command = 0
                continue
            case 0x6D: // m
                guard let x = number(), let y = number() else { return path }
                p = moved(x, y); start = p
                path.moveTo(p)
                // More pairs are lines.
                command = isRelative ? 0x6C : 0x4C
            case 0x6C: guard let x = number(), let y = number() else { return path }; p = moved(x, y); path.lineTo(p) // l
            case 0x68: guard let x = number() else { return path }; p.x = o.x + x; path.lineTo(p) // h
            case 0x76: guard let y = number() else { return path }; p.y = o.y + y; path.lineTo(p) // v
            case 0x63, 0x73: // c, s
                var c1 = last == 0x63 ? Point2D(x: 2 * p.x - control.x, y: 2 * p.y - control.y) : p
                if kind == 0x63 { guard let x = number(), let y = number() else { return path }; c1 = moved(x, y) }
                guard let x2 = number(), let y2 = number(), let x = number(), let y = number() else { return path }
                control = moved(x2, y2); p = moved(x, y)
                path.cubicTo(c1: c1, c2: control, to: p)
                last = 0x63
                continue
            case 0x71, 0x74: // q, t
                control = last == 0x71 ? Point2D(x: 2 * p.x - control.x, y: 2 * p.y - control.y) : p
                if kind == 0x71 { guard let x = number(), let y = number() else { return path }; control = moved(x, y) }
                guard let x = number(), let y = number() else { return path }
                p = moved(x, y)
                path.quadTo(control: control, to: p)
                last = 0x71
                continue
            case 0x61: // a
                guard let rx = number(), let ry = number(), let angle = number(), let large = flag(), let sweep = flag(),
                      let x = number(), let y = number() else { return path }
                let e = moved(x, y)
                path.addArc(from: p, to: e, rx: rx.magnitude, ry: ry.magnitude, rotation: angle * .pi / 180, isLarge: large, isPositive: sweep)
                p = e
            default: return path
            }
            last = kind
        }
        return path
    }

    // MARK: - Colours

    /// `nil` if it isn't a colour we know.
    @_lifetime(self: copy self) mutating func color() -> RGBA? {
        skipSpace()
        if peek() == 0x23 {
            at &+= 1
            var v: UInt32 = 0, n = 0
            while at < end, let d = Self.hex(s[at]) { v = v &<< 4 | d; n &+= 1; at &+= 1 }
            func part(_ shift: UInt32) -> Float { Float(v &>> shift & 0xFF) / 255 }
            func short(_ shift: UInt32) -> Float { Float((v &>> shift & 0xF) &* 17) / 255 }
            switch n {
            case 3: return RGBA(short(8), short(4), short(0), 1)
            case 4: return RGBA(short(12), short(8), short(4), short(0))
            case 6: return RGBA(part(16), part(8), part(0), 1)
            case 8: return RGBA(part(24), part(16), part(8), part(0))
            default: return nil
            }
        }
        let name = word()
        if skip(0x28) {
            var v: [Float] = []
            for i in 0..<4 {
                skipSpace(commas: true)
                _ = skip(0x2F)
                guard let n = number() else { break }
                let isPercent = peek() == 0x25
                if isPercent { at &+= 1 } else { _ = suffix() }
                v.append(isPercent ? n / 100 : i < 3 && (name == Name("rgb") || name == Name("rgba")) ? n / 255 : n)
            }
            _ = skip(0x29)
            guard v.count >= 3 else { return nil }
            func unit(_ x: Float) -> Float { min(max(x, 0), 1) }
            let a = v.count > 3 ? unit(v[3]) : 1
            if name == Name("rgb") || name == Name("rgba") { return RGBA(unit(v[0]), unit(v[1]), unit(v[2]), a) }
            guard name == Name("hsl") || name == Name("hsla") else { return nil }
            let turn = v[0] / 360, h = (turn - turn.rounded(.down)) * 12, k = unit(v[1]) * min(unit(v[2]), 1 - unit(v[2]))
            func channel(_ n: Float) -> Float {
                let m = (n + h) - ((n + h) / 12).rounded(.down) * 12
                return unit(v[2]) - k * max(-1, min(m - 3, 9 - m, 1))
            }
            return RGBA(channel(0), channel(8), channel(4), a)
        }
        if name == Name("transparent") { return .zero }
        if let v = SVGColors.named[name] {
            return RGBA(Float(v &>> 16) / 255, Float(v &>> 8 & 0xFF) / 255, Float(v & 0xFF) / 255, 1)
        }
        return nil
    }

    static func hex(_ c: UInt8) -> UInt32? {
        c &- 0x30 < 10 ? UInt32(c &- 0x30) : (c | 0x20) &- 0x61 < 6 ? UInt32((c | 0x20) &- 0x57) : nil
    }
}

extension Path {
    /// An elliptical arc between two points, as SVG describes them.
    mutating func addArc(from a: Point2D, to b: Point2D, rx: Float, ry: Float, rotation: Float, isLarge: Bool, isPositive: Bool) {
        if a == b { return }
        guard rx > 0, ry > 0 else { lineTo(b); return }
        // In a space where the ellipse is a unit circle.
        let (s, c) = FloatMath.sincos(rotation), h = (a - b) * 0.5
        let x = (c * h.x + s * h.y) / rx, y = (c * h.y - s * h.x) / ry, d = x * x + y * y
        let grow = max(1, d.squareRoot()), rx = rx * grow, ry = ry * grow
        var k = d >= 1 ? 0 : ((1 - d) / d).squareRoot()
        if isLarge == isPositive { k = -k }
        let ux = x / grow, uy = y / grow, cx = k * uy, cy = -k * ux
        let from = FloatMath.atan2(uy - cy, ux - cx)
        var turn = FloatMath.atan2(-uy - cy, -ux - cx) - from
        if isPositive, turn < 0 { turn += 2 * .pi } else if !isPositive, turn > 0 { turn -= 2 * .pi }
        let middle = a.midpoint(to: b), n = max(1, Int((turn.magnitude / (.pi / 2) - 1e-3).rounded(.up))), step = turn / Float(n)
        let handle = 4 / 3 * FloatMath.tan(step / 4)
        func place(_ px: Float, _ py: Float) -> Point2D {
            let ex = (px + cx) * rx, ey = (py + cy) * ry
            return Point2D(x: middle.x + c * ex - s * ey, y: middle.y + s * ex + c * ey)
        }
        for i in 0..<n {
            let (s0, c0) = FloatMath.sincos(from + step * Float(i)), (s1, c1) = FloatMath.sincos(from + step * Float(i &+ 1))
            cubicTo(c1: place(c0 - handle * s0, s0 + handle * c0), c2: place(c1 + handle * s1, s1 - handle * c1), to: i &+ 1 == n ? b : place(c1, s1))
        }
    }
}

extension RGBA {
    /// A colour as CSS writes it: `#f80`, `rebeccapurple`, `rgb(255 128 0 / 50%)`. Also `#rrrgggbbb` and `#rrrrggggbbbb`, as X11 has them.
    public init?(css: String) {
        var bytes = css.utf8.map { 0x41...0x5A ~= $0 ? $0 | 0x20 : $0 }
        if bytes.first == 0x23, bytes.count == 10 || bytes.count == 13 {
            // Two digits of each are as much as anybody can see.
            let n = (bytes.count &- 1) / 3
            bytes = [0x23] + (0..<3).flatMap { bytes[(1 &+ $0 &* n)..<(3 &+ $0 &* n)] }
        }
        var r = SVGScanner(bytes.span, 0..<bytes.count)
        guard let c = r.color(), r.isAtEnd else { return nil }
        self = c
    }
}

enum SVGColors {
    static let named: [Name: UInt32] = {
        var table: [Name: UInt32] = [:]
        for (n, v) in list { table[Name(n)] = v }
        return table
    }()
    private static let list: [(String, UInt32)] = [
        ("aliceblue", 0xF0F8FF), ("antiquewhite", 0xFAEBD7), ("aqua", 0x00FFFF), ("aquamarine", 0x7FFFD4),
        ("azure", 0xF0FFFF), ("beige", 0xF5F5DC), ("bisque", 0xFFE4C4), ("black", 0x000000),
        ("blanchedalmond", 0xFFEBCD), ("blue", 0x0000FF), ("blueviolet", 0x8A2BE2), ("brown", 0xA52A2A),
        ("burlywood", 0xDEB887), ("cadetblue", 0x5F9EA0), ("chartreuse", 0x7FFF00), ("chocolate", 0xD2691E),
        ("coral", 0xFF7F50), ("cornflowerblue", 0x6495ED), ("cornsilk", 0xFFF8DC), ("crimson", 0xDC143C),
        ("cyan", 0x00FFFF), ("darkblue", 0x00008B), ("darkcyan", 0x008B8B), ("darkgoldenrod", 0xB8860B),
        ("darkgray", 0xA9A9A9), ("darkgreen", 0x006400), ("darkgrey", 0xA9A9A9), ("darkkhaki", 0xBDB76B),
        ("darkmagenta", 0x8B008B), ("darkolivegreen", 0x556B2F), ("darkorange", 0xFF8C00), ("darkorchid", 0x9932CC),
        ("darkred", 0x8B0000), ("darksalmon", 0xE9967A), ("darkseagreen", 0x8FBC8F), ("darkslateblue", 0x483D8B),
        ("darkslategray", 0x2F4F4F), ("darkslategrey", 0x2F4F4F), ("darkturquoise", 0x00CED1),
        ("darkviolet", 0x9400D3), ("deeppink", 0xFF1493), ("deepskyblue", 0x00BFFF), ("dimgray", 0x696969),
        ("dimgrey", 0x696969), ("dodgerblue", 0x1E90FF), ("firebrick", 0xB22222), ("floralwhite", 0xFFFAF0),
        ("forestgreen", 0x228B22), ("fuchsia", 0xFF00FF), ("gainsboro", 0xDCDCDC), ("ghostwhite", 0xF8F8FF),
        ("gold", 0xFFD700), ("goldenrod", 0xDAA520), ("gray", 0x808080), ("green", 0x008000),
        ("greenyellow", 0xADFF2F), ("grey", 0x808080), ("honeydew", 0xF0FFF0), ("hotpink", 0xFF69B4),
        ("indianred", 0xCD5C5C), ("indigo", 0x4B0082), ("ivory", 0xFFFFF0), ("khaki", 0xF0E68C),
        ("lavender", 0xE6E6FA), ("lavenderblush", 0xFFF0F5), ("lawngreen", 0x7CFC00), ("lemonchiffon", 0xFFFACD),
        ("lightblue", 0xADD8E6), ("lightcoral", 0xF08080), ("lightcyan", 0xE0FFFF),
        ("lightgoldenrodyellow", 0xFAFAD2), ("lightgray", 0xD3D3D3), ("lightgreen", 0x90EE90),
        ("lightgrey", 0xD3D3D3), ("lightpink", 0xFFB6C1), ("lightsalmon", 0xFFA07A), ("lightseagreen", 0x20B2AA),
        ("lightskyblue", 0x87CEFA), ("lightslategray", 0x778899), ("lightslategrey", 0x778899),
        ("lightsteelblue", 0xB0C4DE), ("lightyellow", 0xFFFFE0), ("lime", 0x00FF00), ("limegreen", 0x32CD32),
        ("linen", 0xFAF0E6), ("magenta", 0xFF00FF), ("maroon", 0x800000), ("mediumaquamarine", 0x66CDAA),
        ("mediumblue", 0x0000CD), ("mediumorchid", 0xBA55D3), ("mediumpurple", 0x9370DB),
        ("mediumseagreen", 0x3CB371), ("mediumslateblue", 0x7B68EE), ("mediumspringgreen", 0x00FA9A),
        ("mediumturquoise", 0x48D1CC), ("mediumvioletred", 0xC71585), ("midnightblue", 0x191970),
        ("mintcream", 0xF5FFFA), ("mistyrose", 0xFFE4E1), ("moccasin", 0xFFE4B5), ("navajowhite", 0xFFDEAD),
        ("navy", 0x000080), ("oldlace", 0xFDF5E6), ("olive", 0x808000), ("olivedrab", 0x6B8E23), ("orange", 0xFFA500),
        ("orangered", 0xFF4500), ("orchid", 0xDA70D6), ("palegoldenrod", 0xEEE8AA), ("palegreen", 0x98FB98),
        ("paleturquoise", 0xAFEEEE), ("palevioletred", 0xDB7093), ("papayawhip", 0xFFEFD5), ("peachpuff", 0xFFDAB9),
        ("peru", 0xCD853F), ("pink", 0xFFC0CB), ("plum", 0xDDA0DD), ("powderblue", 0xB0E0E6), ("purple", 0x800080),
        ("rebeccapurple", 0x663399), ("red", 0xFF0000), ("rosybrown", 0xBC8F8F), ("royalblue", 0x4169E1),
        ("saddlebrown", 0x8B4513), ("salmon", 0xFA8072), ("sandybrown", 0xF4A460), ("seagreen", 0x2E8B57),
        ("seashell", 0xFFF5EE), ("sienna", 0xA0522D), ("silver", 0xC0C0C0), ("skyblue", 0x87CEEB),
        ("slateblue", 0x6A5ACD), ("slategray", 0x708090), ("slategrey", 0x708090), ("snow", 0xFFFAFA),
        ("springgreen", 0x00FF7F), ("steelblue", 0x4682B4), ("tan", 0xD2B48C), ("teal", 0x008080),
        ("thistle", 0xD8BFD8), ("tomato", 0xFF6347), ("turquoise", 0x40E0D0), ("violet", 0xEE82EE),
        ("wheat", 0xF5DEB3), ("white", 0xFFFFFF), ("whitesmoke", 0xF5F5F5), ("yellow", 0xFFFF00),
        ("yellowgreen", 0x9ACD32),
    ]
}
