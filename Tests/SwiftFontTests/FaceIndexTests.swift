import FontParser
@testable import FontShaper
import Foundation
import Testing

/// A face searches the font's own tables until it has shaped enough to make an index. When that happens must not show.
struct FaceIndexTests {

    private func shape(_ text: [Substring], _ font: FontFace, patience: Int?) -> [String] {
        let face = ShapingFace(font, patience: patience), sized = ShapingFont(face)
        return text.map { line in
            var buffer = ShapeBuffer()
            buffer.addUTF8(Array(line.utf8).span)
            buffer.shape(with: sized)
            return (0..<buffer.count).map { i in
                let g = buffer.infos[i], p = buffer.positions[i]
                return "\(g.codepoint)@\(g.cluster):\(p.xAdvance),\(p.xOffset),\(p.yOffset)"
            }.joined(separator: " ")
        }
    }

    @Test(arguments: [("Roboto-Regular.ttf", "en-thelittleprince"), ("Amiri-Regular.ttf", "fa-thelittleprince"), ("NotoNastaliqUrdu-Regular.ttf", "fa-thelittleprince")])
    func `Text looks the same with and without an index`(_ name: String, _ text: String) throws {
        let font = try FontFace(data: Samples.bytes("Fonts/\(name)"))
        let lines = try Array(String(contentsOf: Samples.url("Texts/\(text).txt"), encoding: .utf8).split(separator: "\n").prefix(12))
        let expected = shape(lines, font, patience: .max / 2)
        for patience in [0, 7, 50, 333, 1000, 4000] { #expect(shape(lines, font, patience: patience) == expected) }
    }

    @Test func `An index is made once it is worth it`() throws {
        let face = ShapingFace(try FontFace(data: Samples.bytes("Fonts/Roboto-Regular.ttf")))
        let font = ShapingFont(face)
        func shape(_ text: String) { var b = ShapeBuffer(); b.addUTF8(Array(text.utf8).span); b.shape(with: font) }
        shape("Hello")
        #expect(face.index == nil)
        for _ in 0..<2000 { shape("Hello, world") }
        #expect(face.index != nil)
        // Characters are found either way.
        let other = ShapingFace(face.font)
        for c in 0..<0x3000 as Range<UInt32> { #expect(other.glyph(for: c) == face.glyph(for: c)) }
    }
}
