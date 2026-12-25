// Tests/SwiftFontTests/HintingTests.swift

import FontCore
import FontGraphics
import FontHinting
import FontParser
import FontSubsetter
import Foundation
import Testing

@Suite("Fitting outlines to pixels")
struct HintingTests {
    private let roboto = "Fonts/Roboto-Regular.ttf"

    private func face(_ path: String) throws -> FontFace {
        try FontFace(data: Samples.bytes(path))
    }
    private func glyph(_ c: Character, _ face: FontFace) throws -> UInt32 {
        let g = CharacterMap(face)[c.unicodeScalars.first!.value]
        #expect(g != 0)
        return g
    }

    @Test("Letters begin and end on whole rows, and keep their width")
    func automatic() throws {
        let face = try face(roboto)
        var hinter = AutoHinter(face), plain = GlyphOutliner(face)
        for ppem in [9, 11, 12, 13, 16, 21] as [Float] {
            var heights: Set<Float> = []
            for c in "HExzEFTLIKv" {
                let g = try glyph(c, face)
                var fitted = Path(), usual = Path()
                let isDrawn = hinter.draw(g, ppem: ppem, into: &fitted)
                #expect(isDrawn)
                plain.draw(g, into: &usual)
                let scale = ppem / hinter.unitsPerEm, a = fitted.bounds(), b = usual.bounds(.scale(sx: scale, sy: scale))
                #expect(abs(a.minY) < 0.01 && abs(a.maxY - a.maxY.rounded()) < 0.01, "\(c) at \(ppem): \(a)")
                #expect(abs(a.minX - b.minX) < 0.01 && abs(a.maxX - b.maxX) < 0.01)
                #expect(abs(a.maxY - b.maxY) < 1)
                heights.insert(a.maxY.rounded())
            }
            #expect(heights.count == 2)
        }
    }

    @Test("Heights stay in order in any font")
    func order() throws {
        for path in [roboto, "Fonts/Amiri-Regular.ttf", "Fonts/NotoSansJP-Light.otf", "Fonts/NotoSansDevanagari-Regular.ttf"] {
            let face = try face(path), count = face.glyphCount
            var hinter = AutoHinter(face), plain = GlyphOutliner(face)
            for g in stride(from: 0, to: count, by: max(1, count / 200)) {
                var a = Heights(), b = Heights()
                hinter.draw(UInt32(g), ppem: 13, into: &a)
                plain.draw(UInt32(g), into: &b)
                try #require(a.all.count == b.all.count)
                let order = b.all.indices.sorted { b.all[$0] < b.all[$1] }
                let isInOrder = zip(order, order.dropFirst()).allSatisfy { a.all[$0] <= a.all[$1] + 0.001 }
                #expect(isInOrder, "glyph \(g) of \(path)")
            }
        }
    }

    private struct Heights: OutlineSink {
        var all: [Float] = []
        mutating func moveTo(_ p: Point2D) { all.append(p.y) }
        mutating func lineTo(_ p: Point2D) { all.append(p.y) }
        mutating func quadTo(control: Point2D, to: Point2D) { all += [control.y, to.y] }
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { all += [c1.y, c2.y, to.y] }
        mutating func close() {}
    }

    @Test("A font's own programs move every point to where it belongs")
    func programs() throws {
        let face = try face("Fonts/JetBrainsMono-Bold.ttf"), count = UInt32(face.glyphCount)
        let expected: [(Float, GlyphHinter.Style, UInt64)] = [(9, .smooth, 0x43912CCB3F9BB7BE), (13, .smooth, 0xE12740768B037E3E), (20, .smooth, 0xAAA05C24611F6D1D), (13, .monochrome, 0x8D9F9A6E5FBB89A1)]
        for (ppem, style, hash) in expected {
            let made = GlyphHinter(GlyphOutlines(face), ppem: ppem, style: style)
            guard var hinter = made else { Issue.record("no programs"); return }
            var h: UInt64 = 0xCBF2_9CE4_8422_2325
            for g in 0..<count where hinter.load(g) {
                for p in hinter.points { for v in [p.x, p.y] { h = (h ^ UInt64(UInt32(bitPattern: Int32(v * 64)))) &* 0x100_0000_01B3 } }
            }
            #expect(h == hash, "\(ppem) \(style)")
        }
    }

    @Test("Fitted pictures of glyphs")
    func images() throws {
        var r = GlyphRenderer(try face(roboto))
        let g = try glyph("E", r.face)
        // How much of the ink lies in rows' full darkness.
        func sharpness(_ i: GlyphImage) -> Float {
            guard case .mask(let p) = i.pixels else { return 0 }
            var a: Float = 0, b: Float = 0
            for x in 0..<i.rect.width {
                var last: Float = 0
                for y in 0...i.rect.height {
                    let v = y < i.rect.height ? Float(p[y * i.rect.width + x]) / 255 : 0
                    a += (v - last) * (v - last); b += abs(v - last); last = v
                }
            }
            return a / b
        }
        let plain = r.image(of: g, ppem: 12)
        r.fitting = .automatic
        let fitted = r.image(of: g, ppem: 12)
        #expect(sharpness(fitted) > sharpness(plain) + 0.05)
        r.slant = 0.2
        let slanted = r.image(of: g, ppem: 12)
        r.fitting = .none
        #expect(slanted == r.image(of: g, ppem: 12))
    }
}

@Suite("Glyphs made of other glyphs at other design-space positions")
struct VariableCompositeTests {
    private struct Contours: OutlineSink {
        var count = 0, first = Point2D.zero
        mutating func moveTo(_ p: Point2D) { if count == 0 { first = p }; count += 1 }
        mutating func lineTo(_ p: Point2D) {}
        mutating func quadTo(control: Point2D, to: Point2D) {}
        mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) {}
        mutating func close() {}
    }

    @Test("Contours", arguments: [
        ("varc-ac00-ac01.ttf", 0xAC00, 0, 3), ("varc-ac00-ac01.ttf", 0xAC01, 800, 4), ("varc-6868.ttf", 0x6868, 800, 11),
        ("varc-ac01-conditional.ttf", 0xAC01, 0, 2), ("varc-ac01-conditional.ttf", 0xAC01, 800, 4), ("varc-static-gvar.ttf", 0x61, 0, 1),
    ] as [(String, UInt32, Float, Int)])
    func contours(_ font: String, _ scalar: UInt32, _ weight: Float, _ expected: Int) throws {
        let face = try FontFace(data: Samples.bytes("Fonts/Features/" + font))
        let g = CharacterMap(face)[scalar]
        var outliner = GlyphOutliner(face, coordinates: weight > 0 ? face.normalizedCoordinates(for: [(.wght, weight)]) : [])
        var contours = Contours()
        let isDrawn = outliner.draw(g, into: &contours)
        #expect(isDrawn && contours.count == expected)
        if font.contains("static") { #expect(contours.first.x == 50) }

        // A font with only this glyph and what it is made of draws the same.
        let subset = try FontSubsetter.subset(face, SubsetRequest(.only([scalar])))
        let small = try FontFace(data: subset.data), new = try #require(subset.glyphs.firstIndex(of: g))
        for w in [Float(0), 200, 650, 800] {
            func path(_ face: FontFace, _ glyph: UInt32) -> Path {
                var o = GlyphOutliner(face, coordinates: w > 0 ? face.normalizedCoordinates(for: [(.wght, w)]) : []), path = Path()
                o.draw(glyph, into: &path)
                return path
            }
            #expect(path(small, UInt32(new)) == path(face, g))
        }
        if !font.contains("static") {
            var pinned = SubsetRequest(.only([scalar]))
            pinned.axes = [(.wght, .pinned(500))]
            let left = try FontFace(data: FontSubsetter.subset(face, pinned).data).axes
            #expect(!left.contains { $0.tag == .wght })
        }
    }
}

@Suite("Hierarchical variation fonts")
struct HierarchicalGlyphTests {
    /// Little-endian numbers.
    private struct Writer {
        var bytes: [UInt8] = []
        mutating func put<T: FixedWidthInteger>(_ values: T...) { for v in values { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } } }
        mutating func put(_ values: Float...) { for v in values { put(v.bitPattern) } }
        mutating func put(_ values: [Double]) { for v in values { put(v.bitPattern) } }
        mutating func align(_ n: Int) { while bytes.count % n != 0 { bytes.append(0) } }
    }

    /// Glyph 0 is a square of 100 units that gets 50 wider with its axis. Glyph 1 has it at (200, 0), and its own axis moves it by
    /// (0, 100), turns it by a quarter turn and widens it. Part 2 is a triangle to replace it.
    private func font(replacing: Bool) throws -> FontFace {
        func shape(_ corners: [(Double, Double)], wider: [Double]) -> [UInt8] {
            var w = Writer(), master: [Double] = [], delta: [Double] = []
            w.put(UInt16(0), 1, 1, UInt16(corners.count), UInt16(corners.count))
            for _ in corners { w.bytes.append(1) }
            w.align(8)
            for (i, c) in corners.enumerated() {
                let n = (i + 1) % corners.count, d = corners[n]
                master += [c.0, c.1, (c.0 + d.0) / 2, (c.1 + d.1) / 2]
                delta += [wider[i], 0, (wider[i] + wider[n]) / 2, 0]
            }
            w.put(master); w.put(Array(repeating: 0, count: master.count)); w.put(delta)
            return w.bytes
        }
        var c = Writer()
        c.put(UInt16(1), 1, 1, 2, 2, 2, 0, 1, 1, 0, 1, 1)
        c.put(UInt16(9), 11, 13, 13, 14, 20)              // offsets / 4
        c.put(UInt32(0)); c.put(UInt16(0), 0)             // the only subpart
        c.put(UInt16(0), 0, 1, 0)                         // column starts, row index
        c.put(Float(1))                                   // the square's axis follows
        c.put(Float(200), 0, 0, 100); c.put(UInt16(0), 1, 0, 0) // master move, move by axis, their indices
        c.align(4)
        precondition(c.bytes.count == 20 * 4)
        c.put(Float.pi / 2); c.put(UInt16(0), 1)
        c.align(8)
        let parts = [shape([(0, 0), (100, 0), (100, 100), (0, 100)], wider: [0, 50, 50, 0]), c.bytes, shape([(0, 0), (100, 0), (0, 100)], wider: [0, 50, 0])]
        var t = Writer()
        t.put(UInt16(3), 1); t.put(UInt32(0), 3, 24, 2, 0)
        var at = UInt32(16)
        for p in parts { t.put(at); at += UInt32(p.count) }
        t.put(at)
        for p in parts { t.bytes += p }
        var map = Writer()
        map.put(UInt16(1), 0); map.put(UInt32(8), 1, 0, 0, 2)

        func big(_ v: UInt32, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(truncatingIfNeeded: v >> UInt32($0 * 8)) } }
        var head = [UInt8](repeating: 0, count: 54); head.replaceSubrange(0..<4, with: [0, 1, 0, 0]); head.replaceSubrange(18..<20, with: big(1000, 2))
        var maxp = [UInt8](repeating: 0, count: 32); maxp.replaceSubrange(0..<6, with: [0, 1, 0, 0, 0, 2])
        var tables = [("head", head), ("hvgl", t.bytes), ("maxp", maxp)]
        if replacing { tables.insert(("hvpm", map.bytes), at: 2) }
        var file: [UInt8] = [0, 1, 0, 0] + big(UInt32(tables.count), 2) + [0, 0, 0, 0, 0, 0], body: [UInt8] = []
        let start = (12 + tables.count * 16 + 7) / 8 * 8
        for (tag, bytes) in tables {
            while body.count % 8 != 0 { body.append(0) }
            file += Array(tag.utf8) + big(0, 4) + big(UInt32(start + body.count), 4) + big(UInt32(bytes.count), 4)
            body += bytes
        }
        while file.count < start { file.append(0) }
        return try FontFace(data: file + body)
    }

    private func bounds(_ g: UInt32, _ axis: Float, replacing: Bool = false) throws -> Rect2D {
        var o = GlyphOutliner(try font(replacing: replacing), coordinates: [F2Dot14(float: axis)]), path = Path()
        let isDrawn = o.draw(g, into: &path)
        #expect(isDrawn)
        return path.bounds()
    }

    @Test("Shapes, composites, and turns about a centre")
    func outlines() throws {
        #expect(try bounds(0, 0) == Rect2D(minX: 0, minY: 0, maxX: 100, maxY: 100))
        #expect(try bounds(0, 0.5) == Rect2D(minX: 0, minY: 0, maxX: 125, maxY: 100))
        #expect(try bounds(1, 0) == Rect2D(minX: 200, minY: 0, maxX: 300, maxY: 100))
        // A quarter turn, up by 100, and 150 wide.
        let turned = try bounds(1, 1)
        #expect(abs(turned.minX - 100) < 0.01 && abs(turned.maxX - 200) < 0.01 && abs(turned.minY - 100) < 0.01 && abs(turned.maxY - 250) < 0.01)
        // Half way it has gone along an arc around (-50, 50), not along a line.
        let half = try bounds(1, 0.5), far = 225 * Float(0.5).squareRoot()
        #expect(abs(half.minX - 150) < 0.01 && abs(half.maxX - 150 - far) < 0.01 && abs(half.minY - 50) < 0.01 && abs(half.maxY - 50 - far) < 0.01)
    }

    @Test("Parts replaced by others")
    func mapping() throws {
        #expect(try bounds(0, 0, replacing: true) == Rect2D(minX: 0, minY: 0, maxX: 100, maxY: 100))
        var o = GlyphOutliner(try font(replacing: true)), path = Path()
        o.draw(0, into: &path)
        let triangle = path
        path.removeAll()
        o = GlyphOutliner(try font(replacing: false))
        o.draw(0, into: &path)
        #expect(triangle != path)
    }

    @Test("A subset draws the same and leaves the rest out", arguments: [false, true])
    func subset(replacing: Bool) throws {
        let whole = try font(replacing: replacing)
        var request = SubsetRequest(.only([]))
        request.glyphs = [1]
        let subset = try FontSubsetter.subset(whole, request), small = try FontFace(data: subset.data)
        #expect(subset.glyphs == [0, 1] && !small.hasTable(.hvpm))
        for g in [UInt32(0), 1] {
            for axis in [Float(-1), 0, 0.5, 1] {
                var a = GlyphOutliner(whole, coordinates: [F2Dot14(float: axis)]), b = GlyphOutliner(small, coordinates: [F2Dot14(float: axis)])
                var before = Path(), after = Path()
                a.draw(g, into: &before); b.draw(g, into: &after)
                #expect(before == after && !before.bounds().isEmpty)
            }
        }
        // The triangle isn't used unless it takes the square's place.
        let size = { (f: FontFace) in f.range(of: .hvgl)?.count ?? 0 }
        #expect(size(small) < size(whole))
    }
}
