// How fast glyphs become pixels.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import Foundation

/// `raster <font> <text file> <size>…`: draws each character of the text once, best of many.
func measureRaster(_ a: [String]) {
    let loops = ProcessInfo.processInfo.environment["LOOP"] != nil ? 20_000 : 400
    guard a.count >= 3, let data = loadFile(a[0]), let bytes = loadFile(a[1]), let font = try? TextFont(data: data) else { print("can't read"); return }
    let glyphs = String(decoding: bytes, as: UTF8.self).unicodeScalars.filter { $0 != "\n" }.map { font.glyph(for: $0.value) }
    var renderer = GlyphRenderer(font.shaping.face.font)
    let clock = ContinuousClock()
    // Reading the font and drawing every glyph for the first time, with nothing prepared.
    var first = Duration.seconds(100), seen = 0
    for _ in 0..<40 {
        first = min(first, clock.measure {
            guard let font = try? FontFace(data: data) else { return }
            var renderer = GlyphRenderer(font)
            for g in glyphs { seen &+= renderer.image(of: g, ppem: 10).rect.width }
        })
    }
    print("read and drawn once at 10: \(Double(first.components.attoseconds) / 1e12) µs\(seen == 42 ? " " : "")")
    for size in a.dropFirst(2).compactMap({ Float($0) }) {
        var best = Duration.seconds(100), n = 0
        // For counting instructions with `time -l`.
        if let c = ProcessInfo.processInfo.environment["COUNT"].flatMap({ Int($0) }) { for _ in 0..<c { for g in glyphs { n &+= renderer.image(of: g, ppem: size).rect.width } }; print(n); return }
        let start = clock.now
        while clock.now - start < .milliseconds(loops) {
            best = min(best, clock.measure { for g in glyphs { n &+= renderer.image(of: g, ppem: size).rect.width } })
        }
        let us = Double(best.components.attoseconds) / 1e12
        print("\("\(size) ours \(us)") µs\(n == 42 ? " " : "")")
    }
}
