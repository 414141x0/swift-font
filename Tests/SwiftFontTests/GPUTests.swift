// Outlines drawn by shaders.

#if canImport(Metal)
import Foundation
import FontCore
import FontDrawing
import FontGPU
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import GPUMetal
import GPU
import Testing

private func font(_ path: String) throws -> TextFont { try TextFont(data: Samples.bytes(path)) }
private let fonts = "Fonts/"

@Suite("GPU")
struct GPUTests {
    @Test func `fonts that aren't used any more are forgotten`() throws {
        let face = try font("Fonts/SourceSerifVariable-Roman.ttf").shaping.face
        var all = FontRenderers(), kept = TextFont(face), numbers: Set<Int> = [], forgotten: Set<Int> = []
        let first = all.number(of: kept)
        for frame in 0..<600 {
            all.nextFrame { forgotten.insert($0) }
            for i in 0..<4 {
                let n = all.number(of: TextFont(face, axes: [(.wght, 200 + Float(frame * 4 + i) / 4)]))
                #expect(numbers.insert(n).inserted && n != first)
                all.with(n) { #expect($0.unitsPerEm == 1000) }
            }
            #expect(all.number(of: kept) == first)
        }
        #expect(all.count < 400 && forgotten.isSubset(of: numbers) && forgotten.count > 2000)
        kept = TextFont(face)
        #expect(all.number(of: kept) != first)
    }

    @Test("Outlines cover what they should", arguments: [fonts + "Roboto-Regular.ttf", fonts + "Amiri-Regular.ttf", fonts + "NotoSansDuployan-Regular.otf"], [Float(0), 0.4])
    func outlines(_ name: String, _ angle: Float) throws {
        let font = try font(name), side = 1024
        var gpu: MetalDevice
        do { gpu = try MetalDevice() } catch { return }
        var renderer = try OutlineRenderer(&gpu, target: .r8)
        let target = try gpu.makeTexture(width: side, height: side, format: .r8)
        var glyphs = GlyphRenderer(font.shaping.face.font), fine = CoverageBuilder()
        fine.tolerance = 0.001
        for size in [Float(5), 9, 16, 40, 100, 300] {
            let cell = max(size * 2, 16).rounded(), across = Int(Float(side) / cell)
            var batch = OutlineBatch(), sheet = [UInt8](repeating: 0, count: side * side), glyph: UInt32 = 1
            for i in 0..<min(across * across, 400) {
                let corner = Point2D(x: Float(i % across) * cell, y: Float(i / across) * cell)
                var t = AffineTransform2D.identity, outline = Path()
                // Glyphs that would reach into the next cell are left out.
                repeat {
                    glyph = glyph % 1000 + 7
                    outline = glyphs.outline(of: glyph)
                    let s = size, c = cos(angle), n = sin(angle)
                    t = AffineTransform2D(xx: s * c, yx: s * n, xy: s * n, yy: -s * c, dx: corner.x + cell * 0.25 + 0.3, dy: corner.y + cell * 0.7 + 0.6)
                    let k = 1 / glyphs.unitsPerEm, b = outline.bounds(AffineTransform2D(xx: t.xx * k, yx: t.yx * k, xy: t.xy * k, yy: t.yy * k, dx: t.dx, dy: t.dy))
                    if !b.isEmpty, b.minX > corner.x + 1, b.minY > corner.y + 1, b.maxX < corner.x + cell - 1, b.maxY < corner.y + cell - 1 { break }
                } while true
                renderer.append(glyph, font, t, color: [1, 1, 1, 1], to: &batch)
                let k = 1 / glyphs.unitsPerEm
                fine.begin(PixelRect(x: Int(corner.x), y: Int(corner.y), width: Int(cell), height: Int(cell)))
                fine.draw(outline, AffineTransform2D(xx: t.xx * k, yx: t.yx * k, xy: t.xy * k, yy: t.yy * k, dx: t.dx, dy: t.dy))
                let mask = fine.finish().pixels, w = Int(cell)
                for y in 0..<w { for x in 0..<w { sheet[(Int(corner.y) + y) * side + Int(corner.x) + x] = mask[y * w + x] } }
            }
            let command = try renderer.command(for: batch, width: side, height: side, with: &gpu)
            let drawn = try gpu.render([command], to: target, clearColor: .zero)
            var worst = 0, total = 0, ink = 0
            for i in 0..<side * side { let d = abs(Int(drawn[i]) - Int(sheet[i])); worst = max(worst, d); total += d; ink += Int(sheet[i]) }
            // How much of the ink is somewhere else.
            let off = Double(total) / Double(max(ink, 1))
            #expect(ink > 10_000)
            // Turned, a pixel is a square that is turned as well: a slightly different one.
            let (mostWorst, mostOff) = angle == 0 ? (size < 16 ? 35 : 6, size < 16 ? 0.004 : 0.0015) : (30, max(0.6 / Double(size), 0.004))
            #expect(worst <= mostWorst && off < mostOff, "\(name.suffix(12)) angle \(angle) size \(size): worst \(worst), \(off) of the ink")
        }
    }

    @Test("Sprites, outlines and both together show the same text")
    func together() throws {
        var gpu: MetalDevice
        do { gpu = try MetalDevice() } catch { return }
        let cascade = try FontCascade([font(fonts + "Roboto-Regular.ttf")]), target = try gpu.makeTexture(width: 700, height: 400, format: .rgba8)
        let layout = TextLayout(StyledText("The quick brown fox jumps over the lazy dog.", TextStyle(cascade, size: 40)), width: 600)
        var pictures: [[UInt8]] = []
        for limit in [Float.infinity, 0] {
            var renderer = try TextRenderer(&gpu, target: .rgba8)
            renderer.outlinesAbove = limit
            for _ in 0..<2 {
                renderer.begin()
                renderer.add(layout, at: LayoutPoint(x: 20, y: 20), color: { _ in [0, 0, 0, 1] })
                let draws = try renderer.commands(width: 700, height: 400, with: &gpu)
                #expect(draws.count == 1)
                pictures.append(try gpu.render(draws, to: target, clearColor: [1, 1, 1, 1]))
            }
        }
        #expect(pictures[0] == pictures[1] && pictures[2] == pictures[3])
        // Sprites are on quarters of a pixel, outlines anywhere.
        let ink = pictures.map { $0.reduce(0.0) { $0 + Double(255 - $1) } }
        #expect(ink[0] > 1e6 && abs(ink[2] / ink[0] - 1) < 0.01)
    }

    @Test("Outlines are thrown away when there are too many, and zooming needs no new ones")
    func memory() throws {
        let font = try font(fonts + "Roboto-Regular.ttf")
        var gpu: MetalDevice
        do { gpu = try MetalDevice() } catch { return }
        var renderer = try OutlineRenderer(&gpu, target: .r8, memoryLimit: 100_000), batch = OutlineBatch()
        let target = try gpu.makeTexture(width: 200, height: 200, format: .r8)
        let place = AffineTransform2D(xx: 50, yx: 0, xy: 0, yy: -50, dx: 20, dy: 80)
        for round in 0..<3 {
            batch.removeAll()
            #expect(renderer.append(40, font, place, color: [1, 1, 1, 1], to: &batch))
            let once = try gpu.render([try renderer.command(for: batch, width: 200, height: 200, with: &gpu)], to: target, clearColor: .zero)
            let count = renderer.glyphCount, camera = AffineTransform2D(xx: 2, yx: 0, xy: 0, yy: 2, dx: -10, dy: -20)
            let twice = try gpu.render([try renderer.command(for: batch, width: 200, height: 200, camera: camera, with: &gpu)], to: target, clearColor: .zero)
            #expect(renderer.glyphCount == count)
            func ink(_ p: [UInt8]) -> Double { p.reduce(0.0) { $0 + Double($1) } }
            #expect(abs(ink(twice) / ink(once) - 4) < 0.01)
            #expect(renderer.generation == round)
            var other = OutlineBatch()
            for g in UInt32(100)..<1100 { renderer.append(g, font, place, color: [1, 1, 1, 1], to: &other) }
            #expect(renderer.byteCount > 100_000)
            renderer.trim()
            #expect(renderer.glyphCount == 0)
        }
    }
}
#endif
