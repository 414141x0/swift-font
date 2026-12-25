// FontGraphics/DocumentText.swift
// What the writers of SVG and PDF have in common.

import FontCore
import FontParser

/// Text of a document. Numbers have no more decimals than are needed.
struct DocumentText: ExpressibleByStringInterpolation, Sendable {
    var bytes: [UInt8] = []

    init() {}
    init(stringLiteral s: String) { bytes = Array(s.utf8) }
    init(stringInterpolation s: StringInterpolation) { self = s.text }
    static func += (a: inout DocumentText, b: DocumentText) { a.bytes.append(contentsOf: b.bytes) }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var text = DocumentText()

        init(literalCapacity n: Int, interpolationCount: Int) { text.bytes.reserveCapacity(n &+ interpolationCount &* 12) }
        mutating func appendLiteral(_ s: String) { text.bytes.append(contentsOf: s.utf8) }
        mutating func appendInterpolation(_ s: String) { text.bytes.append(contentsOf: s.utf8) }
        mutating func appendInterpolation(_ t: DocumentText) { text += t }
        mutating func appendInterpolation(_ v: Int) {
            if v < 0 { text.bytes.append(0x2D) }
            var digits: [UInt8] = [], m = v.magnitude
            repeat { digits.append(UInt8(0x30 &+ m % 10)); m /= 10 } while m > 0
            text.bytes.append(contentsOf: digits.reversed())
        }
        /// Numbers with spaces between them, each with up to `places` decimals.
        mutating func appendInterpolation(_ numbers: Float..., places: Int = 3) {
            for (i, v) in numbers.enumerated() { if i > 0 { text.bytes.append(0x20) }; add(v, places) }
        }
        mutating func appendInterpolation(_ t: AffineTransform2D) { appendInterpolation(t.xx, t.yx, t.xy, t.yy, t.dx, t.dy, places: 6) }

        private mutating func add(_ v: Float, _ places: Int) {
            var unit = 1
            for _ in 0..<places { unit &*= 10 }
            let scaled = (Double(v) * Double(unit)).rounded()
            guard scaled.magnitude < 1e17 else { text.bytes.append(0x30); return }
            var n = Int(scaled.magnitude)
            if scaled < 0 { text.bytes.append(0x2D) }
            appendInterpolation(n / unit)
            n %= unit
            if n == 0 { return }
            text.bytes.append(0x2E)
            while n > 0 { unit /= 10; text.bytes.append(UInt8(0x30 &+ n / unit)); n %= unit }
        }
    }
}

/// What has been written so far, and where it goes.
struct DocumentBody: Sendable {
    private struct Group { var text = DocumentText(), open = 0 }
    let page: Rect2D
    private var groups = [Group()], transforms: [AffineTransform2D]

    init(_ page: Rect2D, _ transform: AffineTransform2D) { self.page = page; transforms = [transform] }

    /// Of the innermost group. Setting it needs that no element in it is open.
    var text: DocumentText {
        get { groups[groups.count &- 1].text }
        set { groups[groups.count &- 1].text = newValue }
    }
    /// Whether what is in the group can be taken out and changed.
    var canRework: Bool { groups.count > 1 && groups[groups.count &- 1].open == 0 }
    var transform: AffineTransform2D { transforms[transforms.count &- 1] }
    /// Everything that can be seen, in current units.
    var visible: Path {
        guard let inverse = transform.inverse else { return Path() }
        var p = Path()
        Path(page).draw(into: &p, inverse)
        return p
    }

    mutating func write(_ s: DocumentText) { groups[groups.count &- 1].text += s }
    mutating func open(_ s: DocumentText) { write(s); groups[groups.count &- 1].open &+= 1 }
    mutating func close(_ s: DocumentText) { write(s); groups[groups.count &- 1].open &-= 1 }
    mutating func push(_ t: AffineTransform2D) { transforms.append(transform.concatenated(t)) }
    mutating func popTransform() { transforms.removeLast() }
    mutating func pushGroup() { groups.append(Group()) }
    mutating func popGroup() -> DocumentText { groups.removeLast().text }
}

extension ColorCompositeMode {
    /// The name in CSS of modes that mix colours. The others cut one layer by the other.
    var blendName: String? {
        let names: [String] = ["screen", "overlay", "darken", "lighten", "color-dodge", "color-burn", "hard-light", "soft-light", "difference", "exclusion", "multiply", "hue", "saturation", "color", "luminosity"]
        return rawValue < Self.screen.rawValue ? nil : names[Int(rawValue &- Self.screen.rawValue)]
    }
    /// What is left of the new layer and the one below, from bottom to top: whole, inside of the other, or outside of it.
    var parts: [(isTop: Bool, isCut: Bool, isOutside: Bool)] {
        let top = (true, false, false), below = (false, false, false)
        return switch self {
        case .clear: []
        case .src: [top]
        case .dest: [below]
        case .destOver: [top, below]
        case .srcIn: [(true, true, false)]
        case .destIn: [(false, true, false)]
        case .srcOut: [(true, true, true)]
        case .destOut: [(false, true, true)]
        case .srcAtop: [below, (true, true, false)]
        case .destAtop: [top, (false, true, false)]
        case .xor: [(true, true, true), (false, true, true)]
        default: [below, top]
        }
    }
}

extension PaintSink {
    /// Neither format has gradients around a point, so they are drawn in slices. `false` if it is another gradient.
    mutating func fillSlices(_ path: Path, _ rule: FillRule, _ g: Gradient) -> Bool {
        guard case .sweep(let c, _, _) = g.shape else { return false }
        let area = path.bounds(g.transform.inverse ?? .identity)
        let far = max((area.minX - c.x).magnitude, (area.maxX - c.x).magnitude) + max((area.minY - c.y).magnitude, (area.maxY - c.y).magnitude)
        pushClip(path, rule); push(g.transform)
        for s in g.slices(center: c, radius: far * 1.1 + 1) { fill(s.path, .nonZero, .color(s.color)) }
        popTransform(); popClip()
        return true
    }
}

extension Gradient {
    /// The points or circles where the colours of these two offsets are.
    func ends(_ from: Float, _ to: Float) -> (isRadial: Bool, a: Point2D, ra: Float, b: Point2D, rb: Float) {
        switch shape {
        case .linear(let a, let b): (false, a + (b - a) * from, 0, a + (b - a) * to, 0)
        case .radial(let a, let r0, let b, let r1): (true, a + (b - a) * from, max(0, r0 + (r1 - r0) * from), a + (b - a) * to, max(0, r0 + (r1 - r0) * to))
        case .sweep: (false, .zero, 0, .zero, 0)
        }
    }

    /// The same gradient with colours that mix without regard to opacity, as SVG and PDF do it.
    var plainStops: [GradientStop] {
        guard mixesPremultiplied else { return stops }
        var out: [GradientStop] = []
        for s in stops {
            if let last = out.last, last.color.w != s.color.w, last.offset < s.offset {
                let a = last.color.premultiplied, b = s.color.premultiplied
                for i in 1..<16 {
                    let u = Float(i) / 16, c = a + (b - a) * u
                    out.append(GradientStop(offset: last.offset + (s.offset - last.offset) * u, color: c.w > 0 ? RGBA(c.x / c.w, c.y / c.w, c.z / c.w, c.w) : .zero))
                }
            }
            out.append(s)
        }
        return out
    }

    /// Slices that look like a sweep gradient around `center`, reaching out to `radius`.
    func slices(center: Point2D, radius: Float) -> [(path: Path, color: RGBA)] {
        var plain = self
        plain.transform = .identity
        guard let shader = GradientShader(plain, .identity) else { return [] }
        let n = 360, step = 2 * Float.pi / Float(n), isOpaque = !stops.contains { $0.color.w < 1 }
        return (0..<n).map { i in
            // Each reaches under all that follow, so that no gaps show, or a little under the next if one could see it.
            let a = Float(i) * step, end = isOpaque ? 2 * Float.pi : min(a + step * 1.5, 2 * .pi)
            let (sm, cm) = FloatMath.sincos(a + step / 2)
            var path = Path()
            path.moveTo(center)
            var angle = a
            while true {
                let (s, c) = FloatMath.sincos(angle)
                path.lineTo(Point2D(x: center.x + c * radius, y: center.y + s * radius))
                if angle >= end { break }
                angle = min(angle + 0.5, end)
            }
            path.close()
            let c = shader.color(center.x + cm * radius / 2, center.y + sm * radius / 2)
            return (path, c.w > 0 ? RGBA(c.x / c.w, c.y / c.w, c.z / c.w, c.w) : .zero)
        }
    }
}
