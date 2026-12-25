// FontBench/Features.swift
// features <rules.fea> <font, or list of glyph names> <new font> [var | cff | cffplain | cffbare [axis]]

import FontBuilding
import FontCore
import FontParser
import Foundation

func addFeatures(_ a: [String]) {
    do {
        let file = URL(fileURLWithPath: a[0]), bytes = try [UInt8](Data(contentsOf: URL(fileURLWithPath: a[1])))
        var design: FontDesign
        if let face = try? FontFace(data: bytes) {
            design = FontDesign(face)
            // The first axis from its default to its end.
            if a.count > 4, let axis = face.axes.first {
                let far = FontDesign(face, at: [axis.tag: axis.maximum])
                design.axes = [DesignAxis(axis.tag, "Axis", axis.defaultValue...axis.maximum, default: axis.defaultValue)]
                for i in design.glyphs.indices { design.glyphs[i].others = [[axis.tag: axis.maximum]: far.glyphs[i].shape] }
            }
            if a.count > 3 { design.outlines = .postScript; design.sharesOutlines = a[3] != "cffplain"; design.fitsOutlines = a[3] != "cffbare" }
        } else {
            // Boxes of different widths, for tests.
            design = FontDesign("Test")
            for (i, n) in String(decoding: bytes, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }).enumerated() {
                design.glyphs.append(GlyphDesign(String(n), characters: i == 0 ? [] : [Unicode.Scalar(0xF0000 + UInt32(i))!], advance: Float(500 + i)) { $0.addRect(Rect2D(minX: 50, minY: 0, maxX: 400, maxY: 500)) })
            }
            if a.count > 3 { design.axes = [DesignAxis("wght", "Weight", 200...1000, default: 200), DesignAxis("wdth", "Width", 100...200, default: 100)] }
        }
        try design.addFeatures(String(contentsOf: file, encoding: .utf8)) { try? String(contentsOf: URL(fileURLWithPath: $0, relativeTo: file), encoding: .utf8) }
        let start = ContinuousClock.now, file2 = try design.build()
        if a.count > 3 { print("\(file2.count) bytes in \(ContinuousClock.now - start)") }
        try Data(file2).write(to: URL(fileURLWithPath: a[2]))
    } catch let e as FeatureFileError { print("\(e.file ?? a[0]):\(e.line): \(e.message)"); exit(1) } catch { print("\(error)"); exit(1) }
}

/// `build <font> [file]`: the same outlines again as CFF, with hints and shared parts.
func measureBuilding(_ a: [String]) {
    guard let f = loadFile(a[0]), let face = try? FontFace(data: f) else { return }
    var design = FontDesign(face), out: [UInt8] = [], times: [Double] = []
    design.outlines = .postScript
    for _ in 0..<3 { times.append(ContinuousClock().measure { out = (try? design.build()) ?? [] } / .milliseconds(1)) }
    print("\(face.glyphCount) glyphs, \(out.count) bytes, \(Int(times.min()!)) ms")
    if a.count > 1 { try? Data(out).write(to: URL(fileURLWithPath: a[1])) }
}
