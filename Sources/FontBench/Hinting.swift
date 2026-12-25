import Foundation
import FontCore
import FontGraphics
import FontHinting
import FontParser

/// `hint <font> <size in 1/64 pixels> smooth|mono <out> <iterations> [axis=value]`: fitted outlines of all glyphs, to compare with others.
func dumpHinted(_ a: [String]) {
    guard let data = loadFile(a[0]), let face = try? FontFace(data: data), let size = Float(a[1]) else { print("can't read"); return }
    var position: [(Tag, Float)] = []
    for s in a.dropFirst(5) { let p = s.split(separator: "="); position.append((Tag(ascii: String(p[0])), Float(p[1]) ?? 0)) }
    let source = GlyphOutlines(face, coordinates: position.isEmpty ? [] : face.normalizedCoordinates(for: position))
    let style: GlyphHinter.Style = a[2] == "mono" ? .monochrome : .smooth
    let times = Int(a[4]) ?? 0
    if times > 0 {
        guard var h = GlyphHinter(source, ppem: size / 64, style: style) else { print("no hinting"); return }
        var best = Duration.seconds(1000), setup = best
        let list: [UInt32] = ProcessInfo.processInfo.environment["GLYPHS"].flatMap { loadFile($0) }.map { String(decoding: $0, as: UTF8.self).split(separator: " ").compactMap { UInt32($0) } } ?? Array(0..<UInt32(source.glyphCount))
        for _ in 0..<times {
            setup = min(setup, ContinuousClock().measure { _ = GlyphHinter(source, ppem: size / 64, style: style) })
            best = min(best, ContinuousClock().measure { for g in list { _ = h.load(g) } })
        }
        print("SwiftFont \(list.count) glyphs best \(Double(best.components.attoseconds) / 1e15) ms, setup \(Double(setup.components.attoseconds) / 1e15) ms")
        return
    }
    var out = Data()
    func put(_ v: Int32) { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: v >> (k * 8))) } }
    if var h = GlyphHinter(source, ppem: size / 64, style: style) {
        for g in 0..<source.glyphCount {
            guard h.load(UInt32(g)) else { put(-1); continue }
            put(Int32(h.points.count))
            for p in h.points { put(Int32((p.x * 64).rounded())); put(Int32((p.y * 64).rounded())); put(p.isOnCurve ? 1 : 0) }
        }
    } else { print("no hinting") }
    try? out.write(to: URL(fileURLWithPath: a[3]))
}

/// `autohint <font> <pixels per em> none|auto|font <out> <text> [time]`: coverage of each character, fitted or not.
func dumpAutoHinted(_ a: [String]) {
    guard let data = loadFile(a[0]), let face = try? FontFace(data: data), let ppem = Float(a[1]) else { print("can't read"); return }
    var auto = AutoHinter(face), plain = GlyphOutliner(face), builder = CoverageBuilder()
    var own = GlyphHinter(GlyphOutlines(face), ppem: ppem)
    if a.count > 5 {
        let n = face.glyphCount
        var path = Path(), best = Duration.seconds(1000)
        let first = ContinuousClock().measure { for g in 0..<n { path.removeAll(); auto.draw(UInt32(g), ppem: ppem, into: &path) } }
        for _ in 0..<9 { best = min(best, ContinuousClock().measure { for g in 0..<n { path.removeAll(); auto.draw(UInt32(g), ppem: ppem, into: &path) } }) }
        print("SwiftFont auto \(n) glyphs \(Double(best.components.attoseconds) / 1e15) ms, first time \(Double(first.components.attoseconds) / 1e15) ms")
        return
    }
    var out = Data()
    func put(_ v: Int) { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: v >> (k * 8))) } }
    let scale = ppem / Float(face.unitsPerEm), map = CharacterMap(face)
    for c in a[4].unicodeScalars {
        let g = map[c.value]
        var path = Path(), t = AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: 0, dy: 0)
        switch a[2] {
        case "auto": auto.draw(g, ppem: ppem, into: &path)
        case "font": own?.draw(g, into: &path)
        default: plain.draw(g, into: &path); t = AffineTransform2D(xx: scale, yx: 0, xy: 0, yy: -scale, dx: 0, dy: 0)
        }
        let r = PixelRect(around: path.bounds(t))
        if r.isEmpty { put(0); put(0); put(0); put(0); continue }
        builder.begin(r); builder.draw(path, t)
        put(r.width); put(r.height); put(r.x); put(-r.y)
        out.append(contentsOf: builder.finish().pixels)
    }
    try? out.write(to: URL(fileURLWithPath: a[3]))
}

/// `outlines <font> [n] [axis=value]`: the outline of every glyph, or of every nth, as text. Just the time if n is negative.
func dumpOutlines(_ a: [String]) {
    guard let data = loadFile(a[0]), let face = try? FontFace(data: data) else { print("can't read"); return }
    var axes: [(FontCore.Tag, Float)] = [], every = 1
    if a.count > 1, let n = Int(a[1]) { every = n }
    for o in a.dropFirst() { let p = o.split(separator: "="); if p.count == 2, let v = Float(p[1]) { axes.append((FontCore.Tag(ascii: String(p[0])), v)) } }
    struct Writer: OutlineSink {
        var text = ""
        mutating func put(_ c: String, _ p: Point2D...) { text += c; for q in p { text += " \(q.x) \(q.y)" }; text += ";" }
        mutating func moveTo(_ p: Point2D) { put("M", p) }
        mutating func lineTo(_ p: Point2D) { put("L", p) }
        mutating func quadTo(control: Point2D, to: Point2D) { put("Q", control, to) }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { put("C", c1, c2, to) }
        mutating func close() { put("Z") }
    }
    var outliner = GlyphOutliner(face, coordinates: face.normalizedCoordinates(for: axes))
    let count = UInt32(face.glyphCount), glyphs = stride(from: UInt32(0), to: count, by: abs(every))
    if every < 0 {
        var path = Path()
        let time = ContinuousClock().measure { for _ in 0..<(a.contains("loop") ? 40 : 1) { for g in glyphs { path.removeAll(); outliner.draw(g, into: &path) } } }
        print("SwiftFont \(glyphs.underestimatedCount) glyphs \(Double(time.components.attoseconds) / 1e15) ms")
        return
    }
    for g in glyphs { var w = Writer(); outliner.draw(g, into: &w); print("\(g) \(w.text)") }
}
