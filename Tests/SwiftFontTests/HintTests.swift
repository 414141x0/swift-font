// What designers say about stems and heights.

import Foundation
import Testing
import FontBuilding
import FontCore
import FontGraphics
import FontParser
import FontSubsetter

private typealias Tag = FontCore.Tag

private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> Rect2D { Rect2D(minX: x, minY: y, maxX: x + w, maxY: y + h) }
/// An m of three legs under a bar.
private func m(_ leg: Float) -> Path {
    var p = Path()
    for x in [Float(60), 260, 460] { p.addRect(rect(x, 0, leg, 430)) }
    p.addRect(rect(60, 430, 400 + leg, 70))
    return p
}
private struct Drawn: OutlineSink {
    var all: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { all.append(p) }
    mutating func lineTo(_ p: Point2D) { all.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { all += [control, to] }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { all += [c1, c2, to] }
    mutating func close() {}
}
private func has(_ bytes: [UInt8], _ file: [UInt8], _ tag: Tag = .cff) throws -> Bool {
    let face = try FontFace(data: file), table = Array(face.data[face.range(of: tag)!])
    return (0...table.count - bytes.count).contains { i in bytes.indices.allSatisfy { table[i + $0] == bytes[$0] } }
}
private func drawn(_ file: [UInt8], _ g: UInt32 = 1, at place: Float = 0) throws -> [Point2D] {
    let face = try FontFace(data: file)
    var o = GlyphOutliner(face, coordinates: face.axes.map { _ in F2Dot14(float: place) }), d = Drawn()
    o.draw(g, into: &d)
    return d.all
}

@Suite("Hints of the designer")
struct HintTests {
    private static func design(_ hints: GlyphHints?) -> FontDesign {
        var d = FontDesign("Hints"), g = GlyphDesign("m", characters: ["m"], GlyphShape(advance: 600, path: m(70)))
        g.hints = hints
        d.outlines = .postScript; d.sharesOutlines = false; d.fitsOutlines = false
        d.glyphs = [g]
        return d
    }

    @Test func `stems and counters`() throws {
        // Given in any order.
        let hints = GlyphHints(level: [.top(500), .bottom(0)], upright: [Stem(460, 530), Stem(60, 130), Stem(260, 330)], counters: [[2, 3, 4]])
        let file = try Self.design(hints).build(), plain = try Self.design(nil).build()
        // 21 -21 500 -20 hstemhm 60 70 130 70 130 70 cntrmask, for the last three of five stems.
        #expect(try has([160, 118, 248, 136, 119, 18, 199, 209, 247, 22, 209, 247, 22, 209, 20, 0x38], file))
        #expect(try drawn(file) == drawn(plain) && !drawn(plain).isEmpty)
        // Smaller fonts keep them.
        let small = try FontSubsetter.subset(FontFace(data: file), SubsetRequest("m")).data
        #expect(try drawn(small) == drawn(plain) && has([20, 0x38], small))
    }

    @Test func `stems that take turns`() throws {
        let hints = GlyphHints(level: [Stem(430, 500), Stem(400, 500)], upright: [Stem(60, 130)], changes: [.init(at: 0, [0, 2]), .init(at: 8, [1, 2])])
        let file = try Self.design(hints).build()
        // 400 100 -70 70 hstemhm 60 70 hintmask: the one that starts higher comes second.
        #expect(try has([248, 36, 239, 69, 209, 18, 199, 209, 19, 0x60], file) && has([19, 0xA0], file))
        #expect(try drawn(file) == drawn(Self.design(nil).build()))
        // If the first change is later, all count until then.
        #expect(try has([19, 0xE0], Self.design(GlyphHints(level: hints.level, upright: hints.upright, changes: [.init(at: 4, [0])])).build()))
    }

    @Test func `more stems than go into one operator`() throws {
        let many = (0..<48).map { Stem(DesignNumber(Float($0 * 20)), DesignNumber(Float($0 * 20 + 9))) }
        let plain = try drawn(Self.design(nil).build())
        for counters in [[], [Set([0, 47, 95])]] {
            let file = try Self.design(GlyphHints(level: many, upright: many, counters: counters)).build()
            #expect(try drawn(file) == plain)
        }
        #expect(throws: FontDesignError.badHints("m")) { try Self.design(GlyphHints(level: many + many, upright: [Stem(0, 1)])).build() }
        #expect(throws: FontDesignError.badHints("m")) { try Self.design(GlyphHints(level: many, counters: [[48]])).build() }
    }

    @Test func `stems that grow with the weight`() throws {
        func design(_ hints: GlyphHints?) -> FontDesign {
            var d = Self.design(hints)
            d.axes = [DesignAxis(.wght, "Weight", 400...900, default: 400)]
            d.glyphs[0].others = [[.wght: 900]: GlyphShape(advance: 600, path: m(130))]
            return d
        }
        let hints = GlyphHints(upright: [Stem(60, DesignNumber(130, [[.wght: 900]: 190])), Stem(260, DesignNumber(330, [[.wght: 900]: 390]))], counters: [[0, 1]])
        let file = try design(hints).build(), cff2 = Tag("CFF2")
        // 60, then 70 130 70 that change by 60 -60 60, 3 blend cntrmask: the second one starts closer to the end of the first.
        #expect(try has([199, 209, 247, 22, 209, 199, 79, 199, 142, 16, 20, 0xC0], file, cff2))
        for place in [Float(0), 0.5, 1] { #expect(try drawn(file, at: place) == drawn(design(nil).build(), at: place)) }
    }

    @Test func `heights and thicknesses`() throws {
        var d = Self.design(nil), s = SharedStems(heights: [.init(500, 512), .init(-12, 0), .init(700, 710)], depths: [.init(-210, -200)], level: 66, upright: 84)
        s.uprights = [90, 84]; s.isBold = true; s.fuzz = 1; s.familyHeights = [.init(-10, 0)]
        d.stems = s
        let file = try d.build()
        // -12 12 500 12 188 10 BlueValues, -210 10 OtherBlues, -10 10 FamilyBlues.
        #expect(try has([127, 151, 248, 136, 151, 247, 80, 149, 6, 251, 102, 149, 7, 129, 149, 8], file))
        // BlueFuzz, StdHW, StdVW, StemSnapV and ForceBold.
        #expect(try has([140, 12, 11, 205, 10, 223, 11, 223, 145, 12, 13, 140, 12, 14], file))
        #expect(try drawn(file) == drawn(Self.design(nil).build()))
        s.heights = Array(repeating: .init(0, 0), count: 8); d.stems = s
        #expect(throws: FontDesignError.tooMuch(.cff)) { try d.build() }
    }
}
