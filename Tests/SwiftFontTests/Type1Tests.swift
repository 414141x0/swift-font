import Foundation
import Testing
import FontBuilding
import FontCore
import FontParser
import FontShaper

private struct PointList: OutlineSink {
    var all: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { all.append(p) }
    mutating func lineTo(_ p: Point2D) { all.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { all += [control, to] }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { all += [c1, c2, to] }
    mutating func close() {}
}
private func shapedAdvance(_ face: FontFace, _ c: UInt8) -> Int {
    var b = ShapeBuffer()
    b.addUTF8([c].span)
    b.guessSegmentProperties()
    b.shape(with: ShapingFont(ShapingFace(face)))
    return Int(b.positions[0].xAdvance)
}

@Suite struct Type1Tests {
    private static func encrypt(_ s: [UInt8], _ key: UInt16) -> [UInt8] {
        var key = key
        return ([0, 0, 0, 0] + s).map { let c = $0 ^ UInt8(key >> 8); key = (UInt16(c) &+ key) &* 52845 &+ 22719; return c }
    }
    private static func number(_ v: Int) -> [UInt8] { [255] + (0..<4).map { UInt8(truncatingIfNeeded: v >> (24 - $0 * 8)) } }
    /// A font whose charstrings are lists of numbers, and of operators as negative ones from -1000 on.
    private static func font(_ glyphs: [(String, [Int])], subrs: [[Int]] = []) -> [UInt8] {
        func code(_ list: [Int]) -> [UInt8] {
            encrypt(list.flatMap { v -> [UInt8] in v <= -1000 ? (v <= -1100 ? [12, UInt8(-v - 1100)] : [UInt8(-v - 1000)]) : number(v) }, 4330)
        }
        var secret = Array("dup /Private 5 dict dup begin /BlueValues [0 0 700 712] def /Subrs \(subrs.count) array\n".utf8)
        for (i, s) in subrs.enumerated() { let c = code(s); secret += Array("dup \(i) \(c.count) RD ".utf8) + c + Array(" NP\n".utf8) }
        secret += Array("ND 2 index /CharStrings \(glyphs.count) dict dup begin\n".utf8)
        for (n, s) in glyphs { let c = code(s); secret += Array("/\(n) \(c.count) RD ".utf8) + c + Array(" ND\n".utf8) }
        secret += Array("end end mark currentfile closefile ".utf8)
        let head = "%!PS-AdobeFont-1.0: Test\n/FontInfo 2 dict dup begin /FamilyName (Te\\163t) def /FullName (Test Bold) def /Weight (Bold) def end def\n/FontName /Test-Bold def /FontMatrix [0.001 0 0 0.001 0 0] def /Encoding 256 array dup 65 /A put dup 66 /odd put readonly def currentdict end currentfile eexec\n"
        return Array(head.utf8) + encrypt(secret, 55665)
    }
    private static func points(_ face: FontFace, _ g: UInt32) -> [Point2D] { var o = GlyphOutliner(face), c = PointList(); o.draw(g, into: &c); return c.all }

    @Test func `accents, flat curves and changing stems`() throws {
        let hsbw = -1013, end = -1014, rmoveto = -1021, rlineto = -1005, close = -1009, seac = -1106, call = -1116, pop = -1117, setPoint = -1133, callSubr = -1010
        let face = try FontFace(data: Self.font([
            (".notdef", [0, 250, hsbw, end]),
            ("A", [50, 600, hsbw, 0, 100, -1001, 0, 0, rmoveto, 100, 0, rlineto, 0, 100, rlineto, close, 4, callSubr, 0, 200, rmoveto, 50, 0, rlineto, 0, 50, rlineto, close, end]),
            ("acute", [10, 300, hsbw, 0, 500, rmoveto, 40, 0, rlineto, 0, 40, rlineto, close, end]),
            // The A is 65 and the acute accent 194 in the standard encoding.
            ("Aacute", [50, 600, hsbw, 10, 200, 150, 65, 194, seac]),
            ("odd", [0, 500, hsbw, 0, 0, rmoveto, 0, 1, call, 100, 0, rmoveto, 0, 2, call, -50, 10, rmoveto, 0, 2, call, 25, 0, rmoveto, 0, 2, call, 25, 0, rmoveto, 0, 2, call,
                     25, 0, rmoveto, 0, 2, call, 50, 0, rmoveto, 0, 2, call, 25, -10, rmoveto, 0, 2, call, 50, 200, 0, 3, 0, call, pop, pop, setPoint, 0, 100, rlineto, close, end]),
        ], subrs: [[-1011], [-1011], [-1011], [-1011], [200, 50, -1001, -1011]]))
        #expect(face.wasType1 && face.glyphCount == 5 && face.name(1) == "Test" && face.name(2) == "Bold" && face.name(6) == "Test-Bold")
        let map = CharacterMap(face), names = GlyphNames(face)
        #expect(names[map[0x41]] == "A" && names[map[0xC1]] == "Aacute" && names[map[0xF042]] == "odd" && map[0x42] == 0)
        #expect(shapedAdvance(face, 0x41) == 600)
        let a = Self.points(face, 1), accent = Self.points(face, 3)
        #expect(a.contains(Point2D(x: 50, y: 0)) && a.contains(Point2D(x: 150, y: 100)))
        // Where the accent goes: its own left side moves to that of the letter, 200 further on, and it goes up by 150.
        #expect(accent.starts(with: a) && accent.contains(Point2D(x: 250, y: 650)) && accent.count > a.count)
        #expect(Self.points(face, 4).contains(Point2D(x: 100, y: 10)) && Self.points(face, 4).contains(Point2D(x: 200, y: 0)))
        #expect(throws: FontError.self) { try FontFace(data: Array("%!PS-AdobeFont-1.0: Test\n".utf8)) }
    }

    @Test func `real fonts`() throws {
        let folder = "Fonts/Type1/"
        let binary = try FontFace(data: Samples.bytes(folder + "notoserif-regular.subset.pfb")), text = try FontFace(data: Samples.bytes(folder + "notoserif-regular.subset.pfa"))
        #expect(binary.data == text.data && binary.glyphCount == 9 && binary.name(1) == "Noto Serif")
        let numbered = try FontFace(data: Samples.bytes(folder + "HangingS.cid")), hex = try FontFace(data: Samples.bytes(folder + "HangingS_hex.cid"))
        #expect(numbered.data == hex.data && numbered.glyphCount == 5 && numbered.unitsPerEm == 2048)
        for face in [binary, numbered] { for g in 1..<UInt32(face.glyphCount) where g != 2 { #expect(!Self.points(face, g).isEmpty) } }
    }

    @Test func `kerning from a metrics file`() throws {
        var d = try FontDesign(FontFace(data: Samples.bytes("Fonts/Type1/Roboto2-Regular.pfb")))
        let names = d.glyphs.map { $0.name }, a = try #require(names.first { $0.utf8.count == 1 }), c = try #require(names.last { $0.utf8.count == 1 })
        d.addMetrics("StartFontMetrics 2.0\nAscender 700\nC 65 ; WX 500 ; N \(a) ; L \(c) \(a) ;\nKPX \(a) \(a) -77\nKPX \(a) nothing -5\n")
        #expect(d.kerning.count == 1 && d.features.count == 1 && d.metrics.ascender == DesignNumber(700))
        let face = try FontFace(data: d.build())
        #expect(face.hasTable(.gpos) && face.hasTable(.gsub))
    }
}
