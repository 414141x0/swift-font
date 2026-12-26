// Draws a page of text to pixels and PDF, to look at, and times drawing it.

import Foundation
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontUnicode
import ImageCodecs

func writePageDemo(to folder: String) {
    guard let cascade = SystemFonts.shared.cascade(["Helvetica Neue"]), let serif = SystemFonts.shared.cascade(["New York", "Georgia"]) else { return }
    let palette: [RGBA] = [[0.13, 0.13, 0.15, 1], [0.8, 0.2, 0.2, 1], [0.1, 0.4, 0.8, 1], [0.5, 0.5, 0.5, 1]]
    let color: (Int) -> RGBA = { palette[$0] }
    var text = StyledText("Typography, justly ", TextStyle(serif, size: 30))
    text.append("quirky", TextStyle(serif, size: 30, tag: 1))
    text.append("\nLatin, Ελληνικά, Кириллица, العربية الجميلة, עברית, हिन्दी क्षत्रिय, ภาษาไทย, 日本語のテキスト, 한국어 and emoji 👩🏽‍🚀🏳️‍🌈👨‍👩‍👧‍👦🎉 in one line, ", TextStyle(cascade, size: 17))
    text.append("with a link going gently by", TextStyle(cascade, size: 17, tag: 2))
    text.append(" and some struck text.", TextStyle(cascade, size: 17))
    text.append("\nSmall print is hard to draw well; glyphs should be spaced evenly at every size, whatever the pixels are.", TextStyle(cascade, size: 11, tag: 3))
    var layouts = LayoutCache(), painter = TextPainter()
    let layout = layouts.layout(text, width: 440), scale: Float = 2, margin: Float = 20
    let plain = String(decoding: text.utf8, as: UTF8.self)
    func range(_ s: String) -> Range<Int> {
        let r = plain.range(of: s)!
        return plain.utf8.distance(from: plain.startIndex, to: r.lowerBound)..<plain.utf8.distance(from: plain.startIndex, to: r.upperBound)
    }
    let title = range("Typography, justly quirky"), link = range("link going gently by"), struck = range("struck text")
    var bars: [(LayoutRect, RGBA)] = []
    for r in painter.decoration(.underline, title, of: layout) { bars.append((r, palette[0])) }
    for r in painter.decoration(.underline, link, of: layout) { bars.append((r, palette[2])) }
    for r in painter.decoration(.strikethrough, struck, of: layout) { bars.append((r, palette[1])) }
    let heart = Picture(svg: Array("<svg viewBox='0 0 24 24'><path fill='currentColor' d='M12 21l-1.5-1.3C5.4 15 2 12 2 8.300A5.300 5.300 0 0 1 7.400 3c1.800 0 3.500.8 4.600 2.100A6 6 0 0 1 16.600 3 5.300 5.300 0 0 1 22 8.300c0 3.700-3.400 6.700-8.500 11.400z'/></svg>".utf8))!

    let corner = LayoutPoint(x: Double(margin), y: Double(margin)), w = Int((440 + 2 * margin) * scale), h = Int((Float(layout.height) + 2 * margin + 30) * scale)
    for (name, above) in [("sprites", Float.infinity), ("distances", 0)] {
        var options = GlyphCacheOptions()
        options.distancesAbove = above
        var cache = GlyphCache(options)
        func draw() -> Bitmap {
            var page = Bitmap(width: w, height: h, filledWith: [1, 1, 1, 1])
            page.draw(layout, at: LayoutPoint(corner.placed(at: .zero, scale: scale)), scale: scale, color: color, with: &cache)
            for i in 0..<4 {
                let side = Float(12 + i * 8) * scale, x = Float(40 + i * 60), y = Float(h) - 60
                if let s = cache.sprite(heart, in: Rect2D(minX: x, minY: y, maxX: x + side, maxY: y + side), color: palette[1]) { page.draw(s, from: cache) }
            }
            cache.nextFrame()
            return page
        }
        let clock = ContinuousClock()
        var page = Bitmap(width: 0, height: 0, pixels: [])
        let first = clock.measure { page = draw() }
        var again = Duration.seconds(10), sprites = Duration.seconds(10), n = 0
        for _ in 0..<50 { again = min(again, clock.measure { page = draw() }) }
        for _ in 0..<50 { n = 0; sprites = min(sprites, clock.measure { cache.forEachSprite(of: layout, scale: scale, color: color) { _ in n += 1 } }) }
        print("\(name): first \(first), again \(again); finding \(n) sprites \(sprites), \(cache.misses) drawn")
        var canvas = Canvas(PixelRect(x: 0, y: 0, width: w, height: h), transform: .scale(sx: scale, sy: scale))
        canvas.draw(page, .scale(sx: 1 / scale, sy: 1 / scale))
        for (r, c) in bars { canvas.fill(Path(r.placed(at: corner)), .nonZero, .color(c)) }
        try? Data(PNG.encode(canvas.bitmap())).write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        cache.masks.withPage(0) { p in
            var rgba: [UInt8] = []
            for i in 0..<p.count { rgba += [p[i], p[i], p[i], 255] }
            try? Data(PNG.encode(Bitmap(width: 1024, height: 1024, pixels: rgba))).write(to: URL(fileURLWithPath: "\(folder)/\(name)-atlas.png"))
        }
    }
    let size = Float(h) / scale
    var pdf = PDFWriter(width: Float(w) / scale, height: size, transform: AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: 0, dy: size))
    painter.draw(layout, at: corner, scale: 4, color: color, into: &pdf)
    for (r, c) in bars { pdf.fill(Path(r.placed(at: corner)), .nonZero, .color(c)) }
    try? Data(pdf.document()).write(to: URL(fileURLWithPath: "\(folder)/page.pdf"))

    let style = TextStyle(cascade, size: 17), clock = ContinuousClock()
    _ = layouts.layout("A label that stays the same", style)
    let t = clock.measure { for _ in 0..<1000 { _ = layouts.layout("A label that stays the same", style) } }
    print("layout found again in \(t / 1000)")
}

/// Times drawing each glyph by itself.
func measureDrawing(font path: String, _ first: UInt32, _ last: UInt32, only: Float? = nil) {
    guard let data = FileManager.default.contents(atPath: path), let face = try? FontFace(data: Array(data)) else { print("Can't read the font"); return }
    var r = GlyphRenderer(face)
    let clock = ContinuousClock(), n = Double(last - first + 1)
    for size in only.map({ [$0] }) ?? [Float(12), 16, 32, 64, 200] {
        var best = Duration.seconds(10), field = best, bytes = 0
        for _ in 0..<(only == nil ? 100 : 20000) {
            best = min(best, clock.measure { for g in first...last { if case .mask(let p) = r.image(of: g, ppem: size).pixels { bytes &+= p.count } } })
        }
        let k = size / r.unitsPerEm
        if size == 32 {
            for _ in 0..<5 {
                field = min(field, clock.measure { for g in first...last { bytes &+= DistanceField.make(r.outline(of: g), .scale(sx: k, sy: -k), range: 6).pixels.count } })
            }
        }
        func us(_ d: Duration) -> Double { (d / .nanoseconds(10) / n).rounded() / 100 }
        print("\(Int(size)) px: \(us(best)) us\(size == 32 ? ", distances \(us(field)) us" : "") \(bytes == 0 ? "nothing" : "")")
    }
}
