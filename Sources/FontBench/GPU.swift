// FontBench/GPU.swift
// Compares sprites drawn by the GPU with those drawn by the processor.

#if canImport(Metal)
import FontCore
import FontDrawing
import FontGPU
import FontGraphics
import FontLayout
import FontSystem
import GPUMetal
import GPU

/// `gpu <text file>`
func measureGPU(_ path: String) {
    guard let bytes = loadFile(path), let cascade = SystemFonts.shared.cascade(["Helvetica Neue"]) else { print("can't read"); return }
    let layout = TextLayout(StyledText(String(decoding: bytes.prefix(12000), as: UTF8.self), TextStyle(cascade, size: 13)), width: 1000)
    do {
        var gpu = try MetalDevice()
        var options = GlyphCacheOptions()
        options.fitting = .automatic
        let width = 2048, height = min(4096, Int(layout.height * 2) + 1), color: (Int) -> RGBA = { _ in [0, 0, 0, 1] }
        var cache = GlyphCache(options), renderer = try SpriteRenderer(&gpu, pageSize: options.pageSize, target: .rgba8), batch = SpriteBatch()
        let target = try gpu.makeTexture(width: width, height: height, format: .rgba8), clock = ContinuousClock()
        var drawn: [UInt8] = []
        for round in 0..<4 {
            let start = clock.now
            batch.removeAll()
            batch.append(layout, scale: 2, color: color, from: &cache)
            let listed = clock.now
            try renderer.update(from: &cache, with: &gpu)
            let sent = clock.now
            let draw = try renderer.command(for: batch, width: width, height: height, with: &gpu)
            let ready = clock.now
            drawn = try gpu.render([draw], to: target, clearColor: [1, 1, 1, 1])
            print("frame \(round): \(batch.count) sprites listed in \(listed - start), atlas sent in \(sent - listed), buffer in \(ready - sent), drawn and read back in \(clock.now - ready)")
            cache.nextFrame()
        }
        var page = Bitmap(width: width, height: height, filledWith: [1, 1, 1, 1])
        let time = clock.measure { page.draw(layout, scale: 2, color: color, with: &cache) }
        print("processor: \(time); most any pixel differs: \(zip(drawn, page.pixels).map { abs(Int($0) - Int($1)) }.max() ?? 255)")
    } catch { print("no GPU: \(error)") }
}

private func ms(_ d: Duration) -> Double { (Double(d.components.attoseconds) / 1e15 * 100).rounded() / 100 + Double(d.components.seconds) * 1000 }

/// Sprites against outlines: a page that stays, and one that is zoomed into.
func measureOutlines(_ path: String) {
    guard let bytes = loadFile(path), let cascade = SystemFonts.shared.cascade(["Helvetica Neue"]) else { return }
    let text = String(decoding: bytes.prefix(400_000), as: UTF8.self), clock = ContinuousClock(), width = 3840, height = 2160
    let ink: (Int) -> RGBA = { _ in [0, 0, 0, 1] }
    do {
        var gpu = try MetalDevice()
        let target = try gpu.makeTexture(width: width, height: height, format: .rgba8)
        for size in [Float(5), 13, 20, 40, 100, 300] {
            // As much text as there is room for, at two pixels per point.
            let room = Int(Float(width * height) / (size * size * 4 * 0.5)), layout = TextLayout(StyledText(String(text.prefix(room)), TextStyle(cascade, size: size)), width: Float(width) / 2)
            func best(_ body: () throws -> Void) rethrows -> Double { var b = Double.infinity; for _ in 0..<150 { try body(); b = min(b, gpu.lastDuration * 1000) }; return (b * 1000).rounded() / 1000 }

            var cache = GlyphCache(), sprites = try SpriteRenderer(&gpu, pageSize: GlyphCacheOptions().pageSize, target: .rgba8), batch = SpriteBatch(), isComplete = true
            func list() throws { batch.removeAll(); isComplete = batch.append(layout, scale: 2, color: ink, from: &cache); try sprites.update(from: &cache, with: &gpu); cache.nextFrame() }
            let first = try clock.measure(list), again = try clock.measure(list)
            let drawn = try best { try gpu.wait(for: gpu.submit([GPUPass(target: target, clearColor: [1, 1, 1, 1], draws: [sprites.command(for: batch, width: width, height: height, with: &gpu)])])) }

            var outlines = try OutlineRenderer(&gpu, target: .rgba8), places = OutlineBatch()
            func place() { places.removeAll(); outlines.append(layout, scale: 2, color: ink, to: &places) }
            let first2 = clock.measure(place), again2 = clock.measure(place)
            let drawn2 = try best { try gpu.wait(for: gpu.submit([GPUPass(target: target, clearColor: [1, 1, 1, 1], draws: [outlines.command(for: places, width: width, height: height, with: &gpu)])])) }
            print("\(size) pt: \(batch.count) sprites\(isComplete ? "" : ", NOT ALL"): first \(ms(first)) ms, then \(ms(again)), GPU \(drawn)  |  \(places.count) outlines: first \(ms(first2)) ms, then \(ms(again2)), GPU \(drawn2), \(outlines.byteCount / 1024) kB for \(outlines.glyphCount) glyphs")
        }
        // Zooming in from 13 to 52 points in 60 steps: each frame has another size.
        let layout = TextLayout(StyledText(String(text.prefix(12_000)), TextStyle(cascade, size: 13)), width: 1900)
        var cache = GlyphCache(), sprites = try SpriteRenderer(&gpu, pageSize: GlyphCacheOptions().pageSize, target: .rgba8), batch = SpriteBatch()
        var outlines = try OutlineRenderer(&gpu, target: .rgba8), places = OutlineBatch(), cpu = [0.0, 0.0], busy = [0.0, 0.0], most = [0.0, 0.0]
        outlines.append(layout, scale: 2, color: ink, to: &places)
        for i in 0..<60 {
            let zoom = Float(1 + Double(i) / 20)
            var time = try clock.measure {
                batch.removeAll()
                batch.append(layout, scale: 2 * zoom, color: ink, from: &cache)
                try sprites.update(from: &cache, with: &gpu)
                let t = try gpu.submit([GPUPass(target: target, clearColor: [1, 1, 1, 1], draws: [sprites.command(for: batch, width: width, height: height, with: &gpu)])])
                cache.nextFrame()
                try gpu.wait(for: t)
            }
            func note(_ k: Int) { let g = gpu.lastDuration * 1000, c = ms(time) - g; cpu[k] += c / 60; busy[k] += g / 60; most[k] = max(most[k], ms(time)) }
            note(0)
            time = try clock.measure {
                let camera = AffineTransform2D(xx: zoom, yx: 0, xy: 0, yy: zoom, dx: 0, dy: 0)
                try gpu.wait(for: gpu.submit([GPUPass(target: target, clearColor: [1, 1, 1, 1], draws: [outlines.command(for: places, width: width, height: height, camera: camera, with: &gpu)])]))
            }
            note(1)
        }
        for (k, name) in ["sprites", "outlines"].enumerated() { print("zooming \(places.count) glyphs with \(name): processor and waiting \(cpu[k]) ms a frame, GPU \(busy[k]), slowest frame \(most[k])") }
    } catch { print("no GPU: \(error)") }
}
#endif
