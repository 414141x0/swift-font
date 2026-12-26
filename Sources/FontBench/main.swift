// FontBench/main.swift
// Speed of shaping, and how closely GPU and CPU rendering agree.
//
//   FontBench shape <font> <text> [iterations]    one font on one text, line by line
//   FontBench start <font> <text>                 from a font's bytes to the glyphs of the first line
//   FontBench shape                               several fonts and texts
//   FontBench phrases <model> <text> [iterations] phrases with ▁ between them, or how long finding them takes
//   FontBench glyph <font> <first-last> <ppem> <folder> [tag=value ...] [bold=ems] [slant=ratio]  pictures of glyphs
//   FontBench pixels                              Metal against the CPU rasterizer

import ByteCodecs
import Foundation
import FontCore
import FontUnicode
import FontParser
import FontShaper
import FontHinting
import FontGraphics
import GPU
import FontGPU
import FontSubsetter
import GPUMetal

/// Fonts and texts to measure with.
let samples = String(#filePath.dropLast("/Sources/FontBench/main.swift".utf8.count)) + "/Tests/Samples"

func loadFile(_ path: String) -> [UInt8]? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
    return Array(data)
}

// MARK: - Shaping

/// Best time of several runs over all lines. The first two runs warm up caches and don't count.
func measureShaping(font path: String, text: String, iterations: Int) {
    guard let data = loadFile(path), let face = try? FontFace(data: data), let bytes = loadFile(text) else {
        print("cannot read \(path) or \(text)")
        return
    }
    let loading = ContinuousClock.now
    let font = ShapingFont(ShapingFace(face)), load = (ContinuousClock.now - loading) / .milliseconds(1)
    var lines: [Range<Int>] = [], start = 0
    for i in 0...bytes.count where i == bytes.count || bytes[i] == 0x0A {
        if i > start { lines.append(start..<i) }
        start = i + 1
    }
    var buffer = ShapeBuffer(capacity: 256), best = Double.infinity, glyphs = 0
    let span = bytes.span
    for run in 0..<iterations + 2 {
        glyphs = 0
        let begin = ContinuousClock.now
        for line in lines {
            buffer.clear()
            buffer.addUTF8(span.extracting(line))
            buffer.guessSegmentProperties()
            buffer.shape(with: font)
            glyphs += buffer.count
        }
        let time = (ContinuousClock.now - begin) / .milliseconds(1)
        if run >= 2 { best = min(best, time) }
    }
    func name(_ p: String) -> Substring { p.split(separator: "/").last ?? "" }
    print("\(name(path)) | \(name(text)) | best \(best.formatted(.number.precision(.fractionLength(2)).grouping(.never))) ms | \(glyphs) glyphs | font ready in \(load.formatted(.number.precision(.fractionLength(2)))) ms | \((Double(glyphs) / best / 1000).formatted(.number.precision(.fractionLength(2)))) M glyphs/s")
}

/// Best time from the bytes of a font to the glyphs of a text's first line.
func measureStart(font path: String, text: String, iterations: Int, lines: Int = 1) {
    guard let data = loadFile(path), let bytes = loadFile(text) else { print("cannot read \(path) or \(text)"); return }
    let text = bytes.split(separator: 0x0A).prefix(lines).map { Array($0) }
    var best = Double.infinity, glyphs = 0
    for _ in 0..<iterations {
        let begin = ContinuousClock.now
        guard let face = try? FontFace(data: data) else { print("not a font"); return }
        let font = ShapingFont(ShapingFace(face))
        var buffer = ShapeBuffer(capacity: 256)
        glyphs = 0
        for line in text {
            buffer.clear()
            buffer.addUTF8(line.span)
            buffer.shape(with: font)
            glyphs += buffer.count
        }
        best = min(best, (ContinuousClock.now - begin) / .milliseconds(1))
    }
    var index = Double.infinity
    if let face = try? FontFace(data: data) {
        for _ in 0..<min(iterations, 200) {
            let shaping = ShapingFace(face), begin = ContinuousClock.now
            shaping.prepare()
            index = min(index, (ContinuousClock.now - begin) / .milliseconds(1))
        }
    }
    print("start \(best) ms | \(glyphs) glyphs | index \(index) ms")
}

func measureCorpora(iterations: Int) {
    let fonts = "\(samples)/Fonts"
    for (font, text) in [
        ("\(fonts)/Roboto-Regular.ttf", "en-thelittleprince"), ("\(fonts)/Roboto-Regular.ttf", "en-words"),
        ("\(fonts)/Roboto-Regular.ttf", "react-dom"), ("\(fonts)/Subset/SourceSerifVariable-Roman.ttf", "react-dom"),
        ("\(fonts)/Subset/NotoSansDevanagari-Regular.ttf", "hi-words"), ("\(fonts)/Amiri-Regular.ttf", "fa-thelittleprince"),
        ("\(fonts)/NotoNastaliqUrdu-Regular.ttf", "fa-thelittleprince"), ("\(fonts)/NotoNastaliqUrdu-Regular.ttf", "fa-words"),
        ("\(fonts)/Gulzar-Regular.ttf", "fa-thelittleprince"), ("\(fonts)/Gulzar-Regular.ttf", "fa-words"),
        ("\(fonts)/NotoSansDuployan-Regular.otf", "duployan"),
    ] { measureShaping(font: font, text: "\(samples)/Texts/\(text).txt", iterations: iterations) }
}

// MARK: - Main

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "shape" where arguments.count >= 3:
    let a = Array(arguments)
    measureShaping(font: a[1], text: a[2], iterations: a.count > 3 ? Int(a[3]) ?? 10 : 10)
case "start" where arguments.count >= 3:
    let a = Array(arguments)
    measureStart(font: a[1], text: a[2], iterations: a.count > 3 ? Int(a[3]) ?? 30 : 30, lines: a.count > 4 ? Int(a[4]) ?? 1 : 1)
case "wrap" where arguments.count >= 4:
    let a = Array(arguments)
    measureLayout(font: a[1], text: a[2], width: Float(a[3]) ?? 400, iterations: a.count > 4 ? Int(a[4]) ?? 10 : 10)
case "phrases" where arguments.count >= 3:
    let a = Array(arguments)
    showPhrases(a[1], a[2], iterations: a.count > 3 ? Int(a[3]) ?? 0 : 0)
case "glyph" where arguments.count >= 5:
    let a = Array(arguments)
    writeGlyph(font: a[1], glyphs: a[2], ppem: Float(a[3]) ?? 100, to: a[4], options: Array(a.dropFirst(5)))
case "raster" where arguments.count >= 4: measureRaster(Array(arguments.dropFirst()))
case "fonts": showFallbacks()
case "discover": timeDiscovery()
case "features" where arguments.count >= 4: addFeatures(Array(arguments.dropFirst()))
case "rules" where arguments.count >= 2: showRules(Array(arguments.dropFirst()))
case "layout" where arguments.count == 2:
    do { try writeLayoutDemo(to: arguments.last ?? "") } catch { print("Can't draw the page: \(error)") }
case "page" where arguments.count == 2: writePageDemo(to: arguments.last ?? "")
case "draw" where arguments.count >= 4:
    let a = Array(arguments)
    measureDrawing(font: a[1], UInt32(a[2]) ?? 0, UInt32(a[3]) ?? 0, only: a.count > 4 ? Float(a[4]) : nil)
case "hint" where arguments.count >= 5: dumpHinted(Array(arguments.dropFirst()))
case "autohint" where arguments.count >= 6: dumpAutoHinted(Array(arguments.dropFirst()))
case "gpu" where arguments.count >= 2: measureGPU(Array(arguments)[1]); measureOutlines(Array(arguments)[1])
case "picture" where arguments.count >= 3: convertPicture(Array(arguments.dropFirst()))
case "words": compareWords(Array(arguments.dropFirst()))
case "speed": measureLayout(Array(arguments.dropFirst()))
case "long" where arguments.count >= 4: measureLongText(Array(arguments.dropFirst()))
case "digest": digestLayouts(Array(arguments.dropFirst()))
case "outlines" where arguments.count >= 2: dumpOutlines(Array(arguments.dropFirst()))
case "open" where arguments.count == 3: if let f = loadFile(arguments[2]), let face = try? FontFace(data: f) { try? Data(face.data).write(to: URL(fileURLWithPath: arguments[3])) } else { print("not a font"); exit(1) }
case "build" where arguments.count >= 2: measureBuilding(Array(arguments.dropFirst()))
case "woff" where arguments.count == 3:
    if let f = loadFile(arguments[2]) { try? Data(FontFile.woff(f)).write(to: URL(fileURLWithPath: arguments[3])) }
case "woff2" where arguments.count == 3:
    if let f = loadFile(arguments[2]) { try? Data(FontFile.woff2(f)).write(to: URL(fileURLWithPath: arguments[3])) }
case "split" where arguments.count >= 4:
    // split <font> <folder> <text to start with> [axis=value to start with] [more text, whose rules come later]...
    if let face = loadFile(arguments[2]).flatMap({ try? FontFace(data: $0) }) {
        var r = IncrementalRequest(start: arguments[4]), t = ContinuousClock.now
        for a in arguments.dropFirst(4) {
            let p = a.split(separator: "=")
            if p.count == 2, let v = Float(p[1]) { r.axes.append((Tag(ascii: String(p[0])), .pinned(v))) } else { r.stages.append(a.unicodeScalars.map { $0.value }) }
        }
        r.whole.features = .all
        if let n = ProcessInfo.processInfo.environment["COLORS"].flatMap({ Int($0) }) { r.colorStages = n }
        do throws(FontError) {
            let files = try FontSubsetter.split(face, r), folder = URL(fileURLWithPath: arguments[3])
            print("\(face.data.count) -> \(files.font.count) and \(files.patches.count) patches of \(files.patches.map { $0.data.count }.reduce(0, +)), \(ContinuousClock.now - t)")
            t = .now
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(files.font).write(to: folder.appendingPathComponent("font.woff2"))
            for p in files.patches { try? Data(p.data).write(to: folder.appendingPathComponent(p.url)) }
        } catch { print("failed: \(error)") }
    }
case "pack" where arguments.count >= 3:
    // pack <file> <packed file> [what comes before]
    if let f = loadFile(arguments[2]) {
        let before = arguments.count > 3 ? loadFile(arguments[4]) ?? [] : [], t = ContinuousClock.now, out = Brotli.compress(f, after: before), u = ContinuousClock.now
        try? Data(out).write(to: URL(fileURLWithPath: arguments[3]))
        let back = try? Brotli.decompress(out.span, after: before.span, expecting: f.count)
        print(f.count, "->", out.count, "in", u - t, back == f ? "" : "WRONG")
    }
case "unpack": measureUnpacking(Array(arguments.dropFirst()))
case "subset": makeSubset(Array(arguments.dropFirst()))
case "shape": measureCorpora(iterations: 10)
default: measureCorpora(iterations: 10)
}
