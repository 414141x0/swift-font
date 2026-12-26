// FontBench/Speed.swift
// Times layout of whole texts, of one endless paragraph, and after edits.

import FontCore
import FontGraphics
import FontLayout
import FontShaper
import FontSystem
import Foundation
import ImageCodecs

private func best(_ times: Int, _ body: () -> Void) -> Double {
    var t = Duration.seconds(1000)
    for _ in 0..<times { t = min(t, ContinuousClock().measure(body)) }
    return Double(t.components.attoseconds) / 1e15 + Double(t.components.seconds) * 1000
}

/// Six words in each style: two colours, and larger text now and then.
private func manyStyles(_ joined: String, _ style: TextStyle) -> StyledText {
    var many = StyledText("", style)
    var words = 0, piece = ""
    for w in joined.split(separator: " ", omittingEmptySubsequences: false) {
        piece += w + " "; words += 1
        if words % 6 == 0 { var s = style; s.tag = words / 6 % 2; if words % 30 == 0 { s.size += 4 }; many.append(piece, s); piece = "" }
    }
    return many
}

/// `speed <text> <font> [width]`
func measureLayout(_ a: [String]) {
    guard a.count >= 2, let bytes = loadFile(a[0]), let data = loadFile(a[1]), let face = try? ShapingFace(data: data) else { print("can't read"); return }
    let width = a.count > 2 ? Float(a[2]) ?? 400 : 400, style = TextStyle(TextFont(face), size: 14)
    let whole = String(decoding: bytes, as: UTF8.self), joined = String(decoding: bytes.map { $0 == 10 || $0 == 13 ? 32 : $0 }, as: UTF8.self)
    if a.contains("loop") {
        let text = a.contains("many") ? manyStyles(joined, style) : StyledText(whole, style)
        var shaper = TextShaper()
        let pool = ShaperPool()
        for _ in 0..<100000 { if a.contains("all") { _ = TextLayout(text, width: width, shapers: pool) } else { _ = TextLayout(text, width: width, shaper: &shaper) } }
    }
    if a.contains("type") {
        var text = StyledText(joined, style), shaper = TextShaper()
        var layout = TextLayout(text, width: width, shaper: &shaper)
        let middle = text.count / 2 - (0..<4).first { text.utf8[text.count / 2 - $0] & 0xC0 != 0x80 }!
        for i in 0..<1_000_000 {
            let change = i % 2 == 0 ? text.replace(middle..<middle, with: "x") : text.replace(middle..<middle + 1, with: "")
            layout.update(to: text, change, shaper: &shaper)
        }
    }
    for (name, text) in [("as it is", StyledText(whole, style)), ("one paragraph", StyledText(joined, style)), ("one paragraph, many styles", manyStyles(joined, style))] {
        let n = Double(text.count) / 1000
        var shaper = TextShaper(), layout = TextLayout(text, width: width, shaper: &shaper)
        let times = n > 300 ? 5 : 30
        let all = best(times) { layout = TextLayout(text, width: width, shaper: &shaper) }
        let shaping = best(times) { _ = shaper.paragraphs(of: text) }
        let lines = best(times) { layout.resize(to: width, shaper: &shaper) }
        let pool = ShaperPool()
        let together = best(times) { layout = TextLayout(text, width: width, shapers: pool) }
        // Typing in the middle of the text.
        var typed = text, change = TextChange(0..<0, count: 0)
        let middle = typed.count / 2 - (0..<4).first { typed.utf8[typed.count / 2 - $0] & 0xC0 != 0x80 }!
        change = typed.replace(middle..<middle, with: "x")
        var isIn = true
        layout.update(to: typed, change, shaper: &shaper)
        let typing = best(times) {
            change = isIn ? typed.replace(middle..<middle + 1, with: "") : typed.replace(middle..<middle, with: "x")
            isIn.toggle()
            layout.update(to: typed, change, shaper: &shaper)
        }
        print("  on all processors \(together) ms, after typing a letter \(typing) ms")
        print("\(name): \(Int(n)) KB, \(layout.paragraphs.count) paragraphs, \(layout.lines.count) lines; all \(all) ms (\(all / n * 1000) ns per byte), shaping \(shaping), lines \(lines)")
    }
}

/// `words <text> <font>…`: lays out text with and without the shaper's memory of words. Nothing may differ.
func compareWords(_ a: [String]) {
    guard let bytes = loadFile(a[0]) else { print("can't read the text"); return }
    let string = String(decoding: bytes, as: UTF8.self)
    var fonts = 0, wrong = 0, given = 0
    for path in a.dropFirst() {
        guard let data = loadFile(path) else { continue }
        for index in 0..<64 {
            guard let font = try? TextFont(data: data, index: index) else { break }
            fonts += 1
            var plain = TextShaper(), quick = TextShaper()
            plain.remembersWords = false
            for (size, spacing, isJustified) in [(Float(14), Float(0), false), (31.5, 1.25, true)] {
                var style = TextStyle(font, size: size), paragraph = ParagraphStyle()
                style.wordSpacing = spacing
                if isJustified { paragraph.alignment = .justified; paragraph.stretchesArabic = true }
                let text = StyledText(string, style, paragraph: paragraph)
                func glyphs(_ shaper: inout TextShaper) -> [(UInt32, Double, Double, Int)] {
                    var out: [(UInt32, Double, Double, Int)] = []
                    TextLayout(text, width: 300, shaper: &shaper).forEachGlyph { out.append(($0.glyph.rawValue, $0.x, $0.y, $0.textOffset)) }
                    return out
                }
                let x = glyphs(&plain), y = glyphs(&quick)
                if let k = zip(x, y).enumerated().first(where: { pair in
                    // Sums in another order are rounded differently.
                    let (a, b) = pair.element
                    return a.0 != b.0 || a.3 != b.3 || abs(a.1 - b.1) > 0.001 || abs(a.2 - b.2) > 0.001
                })?.offset ?? (x.count == y.count ? nil : min(x.count, y.count)) {
                    wrong += 1
                    let at = k < x.count ? x[k].3 : 0
                    print("DIFFERS \(path) #\(index) size \(size) glyph \(k) of \(x.count) / \(y.count):", k < x.count ? x[k] : (0, 0, 0, 0), k < y.count ? y[k] : (0, 0, 0, 0),
                          "\u{201C}" + String(decoding: bytes[max(0, at - 24)..<min(bytes.count, at + 24)], as: UTF8.self).replacingOccurrences(of: "\n", with: "|") + "\u{201D}")
                }
            }
            if quick.remembersWordsOf(font) { given += 1 }
        }
    }
    print("\(fonts) fonts, \(given) with independent words, \(wrong) differences")
}

/// `picture <file> <out.rgba> [times]`: decodes a picture, or draws an SVG at its own size, and writes `width height` and the pixels.
func convertPicture(_ a: [String]) {
    guard let data = loadFile(a[0]) else { print("can't read it"); return }
    let times = a.count > 2 ? Int(a[2]) ?? 1 : 1
    var image: Bitmap?
    let start = ContinuousClock.now
    for _ in 0..<times {
        if a[0].hasSuffix(".svg") {
            guard let p = Picture(svg: data), p.width < 4096, p.height < 4096 else { break }
            var canvas = Canvas(PixelRect(x: 0, y: 0, width: Int(p.width.rounded(.up)), height: Int(p.height.rounded(.up))))
            p.draw(into: &canvas)
            image = canvas.bitmap()
        } else { image = try? Bitmap(decoding: data.span) }
    }
    let time = ContinuousClock.now - start
    guard let image else { print("can't decode it"); exit(1) }
    if times > 1 { print("\(image.width) x \(image.height): \(time / times)") }
    try? Data(Array("\(image.width) \(image.height)\n".utf8) + image.pixels).write(to: URL(fileURLWithPath: a[1]))
}

/// `long <text> <font> <MB> [width]`: a text repeated until it is so long, laid out at once and at another width. Its parts for `time -l` are the text by itself
/// (width 0), and with its layout.
func measureLongText(_ a: [String]) {
    guard let bytes = loadFile(a[0]), let data = loadFile(a[1]), let face = try? ShapingFace(data: data), let mb = Double(a[2]) else { print("can't read"); return }
    let width = a.count > 3 ? Float(a[3]) ?? 600 : 600
    var all: [UInt8] = []
    let count = Int(mb * 1_000_000)
    all.reserveCapacity(count + bytes.count)
    while all.count < count { all += bytes }
    let text = StyledText(String(decoding: all, as: UTF8.self), TextStyle(TextFont(face), size: 14))
    all = []
    guard width > 0 else { print("\(text.count) bytes"); return }
    let pool = ShaperPool()
    var layout: TextLayout?, shaper = TextShaper()
    let time = best(1) { layout = TextLayout(text, width: width, shapers: pool) }
    if a.contains("once") { print("laid out in \(time) ms"); return }
    let again = best(a.contains("many") ? 100 : 5) { layout?.resize(to: width / 2, shaper: &shaper); layout?.resize(to: width, shaper: &shaper) } / 2
    let together = best(5) { layout?.resize(to: width / 2, shapers: pool); layout?.resize(to: width, shapers: pool) } / 2
    print("\(text.count) bytes, \(layout?.paragraphs.count ?? 0) paragraphs, \(layout?.lines.count ?? 0) lines; laid out in \(time) ms, another width \(again) ms, or \(together) ms on all processors")
    if a.contains("wait") { Thread.sleep(forTimeInterval: 20); print(layout?.height ?? 0) }
}

/// `digest <out> <width> <font> <text>…`: writes down all numbers of layouts, to compare two versions.
func digestLayouts(_ a: [String]) {
    guard a.count >= 4, let width = Float(a[1]), let data = loadFile(a[2]), let face = try? ShapingFace(data: data) else { print("can't read"); return }
    var shaper = TextShaper(), out: [Float] = []
    for path in a.dropFirst(3) {
        guard let bytes = loadFile(path) else { continue }
        let whole = String(decoding: bytes.prefix(200_000), as: UTF8.self)
        for k in 0..<6 {
            var s = StyledText(k == 1 ? String(whole.prefix(20_000)).replacingOccurrences(of: "\n", with: " ") : whole, TextStyle(TextFont(face), size: 14))
            _ = s.restyleParagraphs(0..<s.count) {
                if k == 2 { $0.alignment = .justified; $0.stretchesArabic = true }
                if k == 3 { $0.wrapping = .optimal; $0.firstLineIndent = 20 }
                if k == 4 { $0.wrapping = .characters }
            }
            if k == 5 { _ = s.restyle(min(101, s.count)..<s.count) { $0.letterSpacing = 1; $0.wordSpacing = 2; $0.size = 17 } }
            var options = LayoutOptions()
            options.isVertical = k == 4
            var layout = TextLayout(s, width: width, options: options, shaper: &shaper)
            if k == 0 { layout.resize(to: width / 2, shaper: &shaper) }
            for (i, line) in layout.lines.enumerated() {
                out += [Float(line.x), line.width, line.ascent, line.descent, Float(line.range.lowerBound), Float(line.range.upperBound), Float(line.baseline)]
                layout.forEachGlyph(inLine: i) { g in
                    out += [Float(g.glyph.rawValue), Float(g.x), Float(g.y), Float(g.textOffset)]
                }
                if i < 300 {
                    var at = line.range.lowerBound
                    while at < line.range.upperBound { let r = layout.caret(at: TextPosition(at)).frame; out += [Float(r.x), Float(r.y), Float(r.height)]; at += 7; while at < s.count, s.utf8[at] & 0xC0 == 0x80 { at += 1 } }
                }
            }
        }
    }
    var bytes = Data()
    for v in out { let b = v.bitPattern; bytes.append(contentsOf: [UInt8(truncatingIfNeeded: b), UInt8(truncatingIfNeeded: b >> 8), UInt8(truncatingIfNeeded: b >> 16), UInt8(truncatingIfNeeded: b >> 24)]) }
    try? bytes.write(to: URL(fileURLWithPath: a[0]))
}
