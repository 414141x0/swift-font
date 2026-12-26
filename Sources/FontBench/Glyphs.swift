// FontBench/Glyphs.swift
// Writes glyphs as pictures, to compare with those of other programs.

import Foundation
import FontCore
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import ImageCodecs

func writeGlyph(font: String, glyphs: String, ppem: Float, to folder: String, options: [String]) {
    guard let bytes = loadFile(font), let face = try? ShapingFace(data: bytes) else { print("can't read font"); return }
    var axes: [(FontCore.Tag, Float)] = [], bold: Float = 0, slant: Float = 0, format: GlyphRenderer.Format?
    for o in options {
        let parts = o.split(separator: "=")
        if o == "svg" { format = .svg }
        guard parts.count == 2, let v = Float(parts[1]) else { continue }
        switch parts[0] {
        case "bold": bold = v
        case "slant": slant = v
        default: axes.append((FontCore.Tag(ascii: String(parts[0])), v))
        }
    }
    let shaping = TextFont(face, axes: axes).shaping
    var renderer = GlyphRenderer(face.font, coordinates: shaping.coordinates)
    renderer.boldness = Point2D(x: bold, y: bold)
    renderer.slant = slant
    renderer.preferredFormat = format
    let range = glyphs.split(separator: "-").compactMap { UInt32($0) }
    guard let first = range.first, let last = range.last else { return }
    var time = Duration.zero
    for g in first...last {
        var image = GlyphImage.empty
        time += ContinuousClock().measure { image = renderer.image(of: g, ppem: ppem) }
        if options.contains("export") {
            try? Data(renderer.svg(of: g)).write(to: URL(fileURLWithPath: "\(folder)/\(g).svg"))
            try? Data(renderer.pdf(of: g, size: ppem)).write(to: URL(fileURLWithPath: "\(folder)/\(g).pdf"))
        }
        var rgba: [UInt8]
        switch image.pixels {
        case .color(let p): rgba = p
        case .mask(let m): rgba = m.flatMap { [0, 0, 0, $0] }
        }
        if rgba.isEmpty { rgba = [0, 0, 0, 0]; image.rect.width = 1; image.rect.height = 1 }
        let png = PNG.encode(Bitmap(width: image.rect.width, height: image.rect.height, pixels: rgba))
        try? Data(png).write(to: URL(fileURLWithPath: "\(folder)/\(g).\(image.rect.x).\(image.rect.y).png"))
    }
    print("\(last - first + 1) glyphs in \(time)")
}
