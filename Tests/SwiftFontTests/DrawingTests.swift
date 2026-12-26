// Pixels, colours, pictures, atlases and documents.

import Foundation
import FontGPU
import GPUMetal
import GPU
import ImageCodecs
import Testing
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper

private func load(_ path: String) throws -> [UInt8] { try Samples.bytes(path) }
private func font(_ path: String) throws -> TextFont { try TextFont(data: load(path)) }
private let roboto = "Fonts/Roboto-Regular.ttf"
private let colors = "Fonts/test_glyphs-glyf_colr_1.ttf"

private func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Path { Path(Rect2D(minX: x, minY: y, maxX: x + w, maxY: y + h)) }

@Suite("Drawing")
struct DrawingTests {
    @Test("Pictures in JPEG files", arguments: [
        ("dog.jpg", 0x5C4A6F43663103F9),
        ("progressive_kitten_missing_eof.jpg", 0xCD71314907E11B9E),
        ("CMYK.jpg", 0xA982A86657D3F),
        ("non_interleaved_420_64x64.jpg", 0xC7CDB99F6DE4E425),
        ("mandrill_h2v1.jpg", 0xE920BDB748F61591)
    ])
    func jpeg(file: String, hash: UInt64) throws {
        // The sums are those of what libjpeg makes of the same files, with the opacity added.
        let data = try Samples.bytes("Images/" + file), image = try Bitmap(decoding: data.span)
        #expect(image.pixels.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 } == hash)
    }

    @Test("Pictures in TIFF files", arguments: [
        "SUkqAKAAAACAAATE48H5CIpIJZOKJUK5aLpgMZmNJsN5yOp4PZ+AJgBw9BoQCYWDIcD4iEooFYuGI0G46HpAIZGJJMJ5SDJiFheMJkM5qNpwOZ2PJ8P4CAoIBYOCIUC4aDogEYrB50F4yGo4HY+IJEI5KJpQKZWLJcL5iMpoNZuOJ0CwVCoAAYGBIMB4SCoYDYeEIkE4qFowGY2HKCweAgsAAAEDAAEAAAAJAAAAAQEDAAEAAAAFAAAAAgEDAAMAAAAqAQAAAwEDAAEAAAAFAAAABgEDAAEAAAACAAAAEQEEAAEAAAAIAAAAFQEDAAEAAAADAAAAFgEDAAEAAAAFAAAAFwEEAAEAAACYAAAAHAEDAAEAAAABAAAAPQEDAAEAAAACAAAAAAAAAAgACAAIAA==",
        "SUkqAJQAAAAaACZOeKTSAjRontYQTIrKDFCW3ih0whJkuA5mGsAceto8oAZu2ESyIpQIfvZw7GrqbPB2/ogUohoyxFjuhiC8WvqcQOaOOOSSQvSoXhbQjEoKzJAaVh7otIJSJPjOpoBcOhr84MaumIRyYlRIPjYwGiwqKiwwNj5IVGJyhJiuxuD8GjpcgKbO+CRSggoAAAEDAAEAAAAJAAAAAQEDAAEAAAAFAAAAAgEDAAMAAAASAQAAAwEDAAEAAAAFgAAABgEDAAEAAAACAAAAEQEEAAEAAAAIAAAAFQEDAAEAAAADAAAAFgEDAAEAAAAFAAAAFwEEAAEAAACMAAAAHAEDAAEAAAABAAAAAAAAAAgACAAIAA==",
        "SUkqAJoAAAB4nAGHAHj/ACZOeH6EipCWnKKorrS6wMbM0tje5Orw9vwCwBx6GiAmLDI4PkRKUFZcYmhudHqAhoySmJ6kMsRYvMLIztTa4Obs8vj+BAoQFhwiKC40OkBGVh7oXmRqcHZ8goiOlJqgpqyyuL7EytDW3OLoLCoqAAYMEhgeJCowNjxCSE5UWmBmbHJ4foSKRrVAbQsAAAEDAAEAAAAJAAAAAQEDAAEAAAAFAAAAAgEDAAMAAAAkAQAAAwEDAAEAAAAIAAAABgEDAAEAAAACAAAAEQEEAAEAAAAIAAAAFQEDAAEAAAADAAAAFgEDAAEAAAAFAAAAFwEEAAEAAACSAAAAHAEDAAEAAAABAAAAPQEDAAEAAAACAAAAAAAAAAgACAAIAA=="
    ])
    func tiff(file: String) throws {
        let image = try Bitmap(decoding: Array(try #require(Data(base64Encoded: file))).span)
        #expect(image.width == 9 && image.height == 5)
        for i in 0..<135 { #expect(Int(image.pixels[i / 3 * 4 + i % 3]) == (i * 37 + i * i) % 256) }
    }

    @Test("Masks and patterns")
    func masksAndPatterns() throws {
        func pixels(_ content: String) throws -> (Int, Int) -> [UInt8] {
            let p = try #require(Picture(svg: Array("<svg viewBox='0 0 10 10'>\(content)</svg>".utf8)))
            var canvas = Canvas(PixelRect(x: 0, y: 0, width: 10, height: 10))
            p.draw(into: &canvas)
            let b = canvas.bitmap()
            return { x, y in Array(b.pixels[(y * 10 + x) * 4..<(y * 10 + x) * 4 + 4]) }
        }
        let shape = "<path d='M0 0h10v10H0z' fill='blue' mask='url(#m)'/>"
        // Green is brighter than red, and black hides everything unless only the opacity counts.
        let bright = try pixels("<mask id='m'><path d='M0 0h5v10H0z' fill='lime'/><path d='M5 0h3v10H5z' fill='red'/><path d='M8 0h2v10H8z'/></mask>" + shape)
        #expect(bright(2, 2) == [0, 0, 182, 182] && bright(6, 2) == [0, 0, 54, 54] && bright(9, 2) == [0, 0, 0, 0])
        let opaque = try pixels("<mask id='m' mask-type='alpha'><path d='M0 0h5v10H0z'/></mask>" + shape)
        #expect(opaque(2, 2) == [0, 0, 255, 255] && opaque(6, 2) == [0, 0, 0, 0])
        let tiles = try pixels("<pattern id='p' x='1' width='4' height='4' patternUnits='userSpaceOnUse'><path d='M0 0h2v2H0z' fill='red'/></pattern><path d='M0 0h10v10H0z' fill='url(#p)'/>")
        #expect(tiles(1, 0) == [255, 0, 0, 255] && tiles(0, 0) == [0, 0, 0, 0] && tiles(6, 5) == [255, 0, 0, 255] && tiles(3, 1) == [0, 0, 0, 0])
        // One that is in itself must not go on for ever.
        _ = try pixels("<pattern id='p' width='.1' height='.1'><path d='M0 0h1v1H0z' fill='url(#p)'/></pattern><path d='M0 0h10v10H0z' fill='url(#p)'/><mask id='m'><g mask='url(#m)'><path d='M0 0h9v9z'/></g></mask>" + shape)
    }

    @Test("Coverage is exact")
    func coverage() {
        var b = CoverageBuilder()
        b.begin(PixelRect(x: 0, y: 0, width: 4, height: 3))
        box(0.5, 0.25, 2, 1.75).draw(into: &b)
        #expect(b.finish().pixels == [96, 191, 96, 0, 128, 255, 128, 0, 0, 0, 0, 0])
        // Shapes that hang out on all sides are cut, not squeezed in.
        b.begin(PixelRect(x: 0, y: 0, width: 2, height: 2))
        box(-100, -100, 200, 200).draw(into: &b)
        #expect(b.finish().pixels == [255, 255, 255, 255])
        // A square in a square, both the same way round.
        for (rule, middle) in [(FillRule.nonZero, UInt8(255)), (.evenOdd, 0)] {
            b.begin(PixelRect(x: 0, y: 0, width: 3, height: 3))
            box(0, 0, 3, 3).draw(into: &b)
            box(1, 1, 1, 1).draw(into: &b)
            #expect(b.finish(rule).pixels[4] == middle)
        }
    }

    @Test("Every way to draw a glyph gives what thousands of tiny lines give", arguments: [roboto, "Fonts/Amiri-Regular.ttf", "Fonts/NotoSansDuployan-Regular.otf"])
    func accuracy(_ name: String) throws {
        let face = try font(name).shaping.face.font
        var renderer = GlyphRenderer(face), outliner = GlyphOutliner(face), fine = CoverageBuilder(), b = CoverageBuilder()
        fine.tolerance = 0.0005
        var worst = [0, 0, 0], total = [0, 0, 0], count = 0
        for (i, ppem) in [Float(7), 10, 13.5, 20, 40, 63, 64, 90, 200].enumerated() {
            for glyph in stride(from: UInt32(i + 1), to: 600, by: 7) {
                let scale = ppem / renderer.unitsPerEm
                let t = AffineTransform2D(xx: scale, yx: 0, xy: 0, yy: -scale, dx: 0.3, dy: 0.1)
                let image = renderer.image(of: glyph, t, ppem: ppem)
                guard case .mask(let pixels) = image.pixels, !image.rect.isEmpty else { continue }
                var path = Path()
                outliner.draw(glyph, into: &path)
                fine.begin(image.rect); fine.draw(path, t)
                let truth = fine.finish().pixels
                b.begin(image.rect, isInside: true); b.draw(path, t)
                let whole = b.finish().pixels
                b.begin(image.rect); b.draw(path, t)
                let cut = b.finish().pixels
                #expect(pixels.count == truth.count)
                for (k, p) in [pixels, whole, cut].enumerated() {
                    for (x, y) in zip(p, truth) { let d = abs(Int(x) - Int(y)); worst[k] = max(worst[k], d); total[k] += d }
                }
                count += truth.count
            }
        }
        #expect(count > 100_000)
        for k in 0..<3 {
            let mean = Double(total[k]) / Double(count), most = worst[k]
            #expect(most <= 18 && mean < 0.2, "\(name), way \(k): worst \(most), mean \(mean)")
        }
    }

    @Test("Outlines that were kept draw the same as fresh ones")
    func recent() throws {
        let face = try font("Fonts/Amiri-Regular.ttf").shaping.face.font
        var kept = GlyphRenderer(face)
        // More glyphs than there is room for, and pairs that want the same place.
        for round in 0..<2 {
            for glyph in stride(from: UInt32(0), to: 3000, by: 1) { _ = kept.image(of: glyph, ppem: 8 + Float(round)) }
            for glyph in [UInt32(5), 517, 5, 1029, 517, 2999, 5, 70_000, 5] {
                var fresh = GlyphRenderer(face)
                #expect(kept.image(of: glyph, ppem: 17) == fresh.image(of: glyph, ppem: 17))
            }
        }
    }

    @Test("Curves may lie on the bottom edge")
    func bottom() {
        for (w, h) in [(60, 20), (200, 200)] as [(Int32, Int32)] {
            let x = Float(w), y = Float(h)
            var path = Path()
            path.moveTo(Point2D(x: 0, y: 0)); path.lineTo(Point2D(x: x, y: 0)); path.lineTo(Point2D(x: x, y: y))
            // Flat, and too far along to be one line.
            path.quadTo(control: Point2D(x: x * 0.9, y: y), to: Point2D(x: 0, y: y))
            path.close()
            for isInside in [true, false] {
                var b = CoverageBuilder()
                b.begin(PixelRect(x: 0, y: 0, width: Int(w), height: Int(h)), isInside: isInside)
                b.draw(path)
                #expect(b.finish().pixels.allSatisfy { $0 == 255 })
                // Nothing may be left for the next shape.
                b.begin(PixelRect(x: 0, y: 0, width: Int(w), height: Int(h)), isInside: isInside)
                #expect(b.finish().pixels.allSatisfy { $0 == 0 })
            }
        }
    }

    @Test("Circles have the right area")
    func area() {
        func sum(_ p: [UInt8]) -> Float { Float(p.reduce(0) { $0 + Int($1) }) }
        var circle = Path(), total: Float = 0
        circle.addEllipse(center: Point2D(x: 20.3, y: 20.7), rx: 15, ry: 15)
        var b = CoverageBuilder()
        b.begin(PixelRect(x: 0, y: 0, width: 40, height: 40))
        circle.draw(into: &b)
        total = sum(b.finish().pixels)
        #expect(abs(total - Float.pi * 225 * 255) < 700)
        // The same as a stroke: a ring.
        b.begin(PixelRect(x: 0, y: 0, width: 40, height: 40))
        circle.stroked(StrokeStyle(width: 4)).draw(into: &b)
        total = sum(b.finish().pixels)
        #expect(abs(total - Float.pi * 120 * 255) < 1200)
    }

    @Test("Strokes: caps, joins and dashes")
    func strokes() {
        var line = Path()
        line.moveTo(Point2D(x: 10, y: 10)); line.lineTo(Point2D(x: 30, y: 10))
        func bounds(_ s: StrokeStyle) -> Rect2D { line.stroked(s).bounds() }
        #expect(bounds(StrokeStyle(width: 4)) == Rect2D(minX: 10, minY: 8, maxX: 30, maxY: 12))
        #expect(bounds(StrokeStyle(width: 4, cap: .square)) == Rect2D(minX: 8, minY: 8, maxX: 32, maxY: 12))
        #expect(abs(bounds(StrokeStyle(width: 4, cap: .round)).minX - 8) < 0.05)
        #expect(bounds(StrokeStyle(width: 4, dashes: [5, 3], dashOffset: 5)).minX == 13)
        line.lineTo(Point2D(x: 30, y: 30))
        let corner = bounds(StrokeStyle(width: 4))
        #expect(corner.maxX == 32 && corner.minY == 8)
    }

    @Test("PNG: what is written can be read")
    func png() throws {
        var pixels: [UInt8] = []
        for i in 0..<35 { let a = UInt8(i * 7); pixels += [a / 2, a / 3, a, a] }
        let image = Bitmap(width: 7, height: 5, pixels: pixels)
        let back = try PNG.decode(PNG.encode(image).span)
        #expect(back.width == 7 && back.height == 5)
        #expect(zip(back.pixels, pixels).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // Broken files are errors, never crashes.
        let good = PNG.encode(image)
        for n in stride(from: 0, to: good.count, by: 3) { _ = try? PNG.decode(Array(good[..<n]).span) }
        for i in good.indices { var bad = good; bad[i] ^= 0x55; _ = try? PNG.decode(bad.span) }
    }

    @Test("Porter and Duff")
    func compositing() {
        func pixel(_ mode: ColorCompositeMode) -> [UInt8] {
            var c = Canvas(PixelRect(x: 0, y: 0, width: 1, height: 1))
            c.fill(box(0, 0, 1, 1), .nonZero, .color([1, 0, 0, 1]))
            c.pushGroup()
            c.fill(box(0, 0, 1, 1), .nonZero, .color([0, 0, 1, 0.5]))
            c.popGroup(mode, opacity: 1)
            return c.bitmap().pixels
        }
        #expect(pixel(.srcOver) == [127, 0, 128, 255])
        #expect(pixel(.src) == [0, 0, 128, 128])
        #expect(pixel(.dest) == [255, 0, 0, 255])
        #expect(pixel(.destOut) == [127, 0, 0, 127])
        #expect(pixel(.clear) == [0, 0, 0, 0])
        #expect(pixel(.multiply) == [127, 0, 0, 255])
    }

    @Test("Colour glyphs, whatever they are made of, and broken ones")
    func colorGlyphs() throws {
        var bytes = try load(colors)
        let face = try FontFace(data: bytes)
        var r = GlyphRenderer(face), colored = 0
        for g in 0..<UInt32(220) { if case .color(let p) = r.image(of: g, ppem: 24).pixels, p.contains(where: { $0 != 0 }) { colored += 1 } }
        #expect(colored == 182)
        // Any bytes at all have to be survived.
        let table = try #require(face.range(of: .colr))
        var seed: UInt64 = 7
        for _ in 0..<60 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let at = table.lowerBound + Int(seed >> 33) % table.count, old = bytes[at]
            bytes[at] = UInt8(truncatingIfNeeded: seed >> 20)
            if let broken = try? FontFace(data: bytes) {
                var r = GlyphRenderer(broken)
                for g in stride(from: UInt32(1), to: 220, by: 23) { _ = r.image(of: g, ppem: 12) }
            }
            bytes[at] = old
        }
    }

    @Test("Icons")
    func pictures() throws {
        let icon = try #require(Picture(svg: Array("<svg viewBox='0 0 10 10'><path fill='currentColor' d='M1 1h8v8H1z'/></svg>".utf8)))
        #expect(icon.shape?.bounds() == Rect2D(minX: 1, minY: 1, maxX: 9, maxY: 9) && icon.usesForeground)
        let mixed = try #require(Picture(svg: Array("<svg width='10' height='20'><rect width='5' height='5' fill='red'/><g fill='currentColor'><circle r='3'/></g></svg>".utf8)))
        #expect(mixed.shape == nil && mixed.usesForeground && mixed.width == 10 && mixed.height == 20)
        #expect(Picture(svg: Array("nothing".utf8)) == nil)
        var cache = GlyphCache()
        let drawn = cache.sprite(icon, in: Rect2D(minX: 5, minY: 5, maxX: 25, maxY: 45), color: [1, 0, 0, 1]), a = try #require(drawn)
        #expect(a.kind == .mask && a.frame == Rect2D(minX: 7, minY: 17, maxX: 23, maxY: 33))
        // Another colour needs no new pixels, unless the picture mixes it with others.
        _ = cache.sprite(icon, in: Rect2D(minX: 0, minY: 0, maxX: 20, maxY: 40), color: [0, 1, 0, 1])
        let misses = cache.misses, other = cache.sprite(mixed, in: Rect2D(minX: 0, minY: 0, maxX: 20, maxY: 40), color: [0, 1, 0, 1])
        #expect(misses == 1 && other?.kind == .color)
    }

    @Test("Distances are distances")
    func distances() {
        let m = DistanceField.make(box(0, 0, 20, 20), .identity, range: 4)
        #expect(m.rect == PixelRect(x: -4, y: -4, width: 28, height: 28))
        let row = Array(m.pixels[14 * 28..<15 * 28])
        // Half a pixel outside, half a pixel inside, and too deep inside to tell.
        #expect(row[3] == 112 && row[4] == 144 && row[14] == 255 && row[0] == 17)
    }

    @Test("Documents")
    func documents() throws {
        var r = GlyphRenderer(try FontFace(data: load(colors)))
        for g in [UInt32(5), 60, 127, 149] {
            let svg = String(decoding: r.svg(of: g), as: UTF8.self), pdf = r.pdf(of: g, size: 100)
            #expect(svg.hasPrefix("<svg") && svg.hasSuffix("</svg>") && XMLParser(data: Data(svg.utf8)).parse())
            #expect(String(decoding: pdf.prefix(8), as: UTF8.self) == "%PDF-1.7" && String(decoding: pdf.suffix(6), as: UTF8.self) == "%%EOF\n")
        }
    }
}

@Suite("Atlas")
struct AtlasTests {
    @Test("Pictures never overlap, and old ones make room")
    func packing() {
        var atlas = ImageAtlas(width: 128, height: 128, channels: 1, maximumPages: 2)
        var live: [(ImageAtlas.Handle, UInt8, Int, Int)] = [], seed: UInt64 = 1, lost = 0
        for step in 0..<3000 {
            if step % 10 == 0 { atlas.nextFrame() }
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let w = 1 + Int(seed >> 40) % 30, h = 1 + Int(seed >> 50) % 30, value = UInt8(1 + step % 255)
            guard let handle = atlas.insert(width: w, height: h, pixels: Array(repeating: value, count: w * h)) else { Issue.record("no room"); return }
            live.append((handle, value, w, h))
            if step % 7 == 0, let first = live.first { atlas.remove(first.0) }
            if step % 50 == 0 {
                live = live.filter { item in
                    guard atlas.contains(item.0) else { lost += 1; return false }
                    // Reading doesn't have to count as use here, but the place is what matters.
                    var copy = atlas
                    guard let p = copy.place(of: item.0) else { return false }
                    #expect(p.rect.width == item.2 && p.rect.height == item.3)
                    var isWhole = true
                    atlas.withPage(p.page) { s in
                        for y in 0..<item.3 { for x in 0..<item.2 where s[(p.rect.y + y) * 128 + p.rect.x + x] != item.1 { isWhole = false } }
                    }
                    #expect(isWhole)
                    return true
                }
            }
        }
        #expect(lost > 1000 && atlas.pageCount == 2 && atlas.count > 50)
    }

    @Test("What a frame uses stays")
    func frames() {
        var atlas = ImageAtlas(width: 32, height: 32, channels: 1, maximumPages: 1)
        func add(_ w: Int, _ h: Int) -> ImageAtlas.Handle? { atlas.insert(width: w, height: h, pixels: Array(repeating: 1, count: w * h)) }
        let a = add(31, 31), b = add(5, 5)
        #expect(a != nil && b == nil)
        atlas.nextFrame()
        let c = add(5, 5), place = atlas.place(of: a!), d = add(40, 5)
        #expect(c != nil && place == nil && d == nil)
        let changes = atlas.takeChanges(ofPage: 0), more = atlas.takeChanges(ofPage: 0)
        #expect(changes != nil && more == nil)
    }

    @Test("Text is drawn once and found afterwards; sprites and shapes look the same")
    func text() throws {
        let f = try font(roboto), layout = TextLayout(StyledText("Hello, hello world", TextStyle(f, size: 20)))
        var cache = GlyphCache(), first: [Sprite] = [], second: [Sprite] = []
        cache.forEachSprite(of: layout, color: { _ in [0, 0, 0, 1] }) { first.append($0) }
        let misses = cache.misses
        cache.nextFrame()
        cache.forEachSprite(of: layout, color: { _ in [0, 0, 0, 1] }) { second.append($0) }
        // Spaces have nothing to draw.
        let after = cache.misses
        #expect(first == second && first.count == 16 && after == misses)

        let w = 180, h = 30
        var page = Bitmap(width: w, height: h, filledWith: [1, 1, 1, 1]), painter = TextPainter()
        page.draw(layout, with: &cache)
        var canvas = Canvas(PixelRect(x: 0, y: 0, width: w, height: h))
        canvas.paint(.color([1, 1, 1, 1]))
        painter.draw(layout, into: &canvas)
        let shapes = canvas.bitmap().pixels
        // Glyphs move by at most an eighth of a pixel along the line, and half a pixel across.
        let ink = { (p: [UInt8]) in p.reduce(0) { $0 + 255 - Int($1) } }
        #expect(abs(ink(page.pixels) - ink(shapes)) < ink(shapes) / 50 && ink(shapes) > 100_000)

        var options = GlyphCacheOptions(); options.distancesAbove = 0
        var fields = GlyphCache(options), big = Bitmap(width: w * 4, height: h * 4, filledWith: [1, 1, 1, 1]), exact = big
        big.draw(layout, scale: 4, with: &fields)
        exact.draw(layout, scale: 4, with: &cache)
        #expect(abs(ink(big.pixels) - ink(exact.pixels)) < ink(exact.pixels) / 40)
    }

    @Test("Underlines leave room for descenders")
    func underline() throws {
        let f = try font(roboto), layout = TextLayout(StyledText("aaagaaa", TextStyle(f, size: 40)))
        var painter = TextPainter()
        let parts = painter.decoration(.underline, 0..<7, of: layout)
        #expect(parts.count == 2 && parts[0].maxX < parts[1].x && parts[0].x == 0 && abs(parts[1].maxX - layout.lines[0].end) < 0.01)
        let struck = painter.decoration(.strikethrough, 0..<7, of: layout)
        #expect(struck.count == 1)
        #expect(parts[0].y > layout.lines[0].baseline)
    }

    @Test("Layouts are kept for as long as they are used")
    func layouts() throws {
        let f = try font(roboto), text = StyledText("Some words that need two lines", TextStyle(f, size: 20))
        var cache = LayoutCache()
        cache.patience = 20
        var n = 0
        let wide = cache.layout(text), narrow = cache.layout(text, width: 150)
        n = cache.count; #expect(n == 2 && wide.lines.count == 1 && narrow.lines.count > 1)
        #expect(narrow.lines.map(\.range) == TextLayout(text, width: 150).lines.map(\.range))
        _ = cache.layout("Some words that need two lines", TextStyle(f, size: 20))
        n = cache.count; #expect(n == 2)
        _ = cache.layout("Some words that need two lines", TextStyle(f, size: 21))
        _ = cache.layout("Some words that need two lines", TextStyle(f, size: 20, tag: 1))
        n = cache.count; #expect(n == 4)
        for _ in 0..<64 { cache.nextFrame(); _ = cache.layout(text) }
        n = cache.count; #expect(n == 1)
    }
}

@Suite("Bitmap glyphs")
struct BitmapGlyphTests {
    @Test("Every size and every kind of entry in Apple's emoji", .enabled(if: FileManager.default.fileExists(atPath: "/System/Library/Fonts/Apple Color Emoji.ttc")))
    func appleEmoji() throws {
        let f = try TextFont(data: Array(Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Apple Color Emoji.ttc"))))
        var r = GlyphRenderer(f.shaping.face.font)
        for text in ["👨‍👩‍👧‍👦", "🚶‍➡️", "🏃🏽‍♀️‍➡️", "😀"] {
            for size in [Float(17), 34, 45, 68, 160] {
                TextLayout(StyledText(text, TextStyle(f, size: size))).forEachGlyph { g in
                    if case .color(let p) = r.image(of: g.glyph.rawValue, ppem: size).pixels { #expect(p.count > 400, "\(text) at \(size)") } else { Issue.record("\(text) at \(size) isn't coloured") }
                }
            }
        }
    }

    #if canImport(Metal)
    /// The same text drawn from the same atlases by the processor and by the GPU.
    @Test("Sprites on the GPU", arguments: [Float.infinity, 0])
    func spritesOnGPU(_ distancesAbove: Float) throws {
        guard var gpu = try? MetalDevice() else { return }
        let f = try font(roboto)
        var text = StyledText("Sprites on the GPU, 0123456789 ", TextStyle(f, size: 19, tag: 1))
        text.append("and more", TextStyle(f, size: 31, tag: 2))
        let layout = TextLayout(text, width: 300)
        let flag = try #require(Picture(svg: Array("<svg width='20' height='20'><rect width='20' height='20' rx='4' fill='red'/><circle cx='10' cy='10' r='6' fill='gold' opacity='.6'/></svg>".utf8)))
        func color(_ tag: Int) -> RGBA { tag == 1 ? [0.1, 0.2, 0.6, 1] : [0.8, 0.1, 0.1, 0.7] }
        var options = GlyphCacheOptions()
        options.distancesAbove = distancesAbove
        options.pageSize = 512
        var cache = GlyphCache(options), renderer = try SpriteRenderer(&gpu, pageSize: 512, target: .rgba8), batch = SpriteBatch()
        let width = 320, height = 120, origin = LayoutPoint(x: 10, y: 10)
        let target = try gpu.makeTexture(width: width, height: height, format: .rgba8)
        // The second time everything is there already.
        for _ in 0..<2 {
            batch.removeAll()
            let isComplete = batch.append(layout, at: origin, color: color, from: &cache)
            let found = cache.sprite(flag, in: Rect2D(minX: 280, minY: 80, maxX: 310, maxY: 110), color: [0, 0, 0, 0.8]), icon = try #require(found)
            batch.append(icon)
            #expect(isComplete && batch.count > 20 && icon.kind == .color)
            try renderer.update(from: &cache, with: &gpu)
            let draw = try renderer.command(for: batch, width: width, height: height, with: &gpu)
            let drawn = try gpu.render([draw], to: target, clearColor: [1, 1, 1, 1])
            var page = Bitmap(width: width, height: height, filledWith: [1, 1, 1, 1])
            page.draw(layout, at: origin, color: color, with: &cache)
            page.draw(icon, from: cache)
            #expect(page.pixels.contains { $0 < 100 })
            let most = zip(drawn, page.pixels).map { abs(Int($0) - Int($1)) }.max() ?? 255
            #expect(most <= (distancesAbove == 0 ? 6 : 1), "differs by \(most)")
            cache.nextFrame()
        }
    }
    #endif
}
