import Foundation
import Testing
import FontCore
import FontGraphics
import FontParser
import FontSubsetter

@Suite struct WebFontTests {
    @Test(arguments: ["Roboto-Regular.abc.ttf", "SourceSansPro-Regular.otf", "Comfortaa-Regular-new.ttf"])
    func `fonts for the web are the same font`(name: String) throws {
        let data = try Samples.bytes("Fonts/Subset/" + name)
        // The older kind gives back every table as it was.
        let old = try FontFile.woff(data), whole = try FontFace(data: data), again = try FontFace(data: old)
        #expect(old.count < data.count * 9 / 10 && old.count % 4 == 0 && FontBytes(old.span.bytes).u32(8) == old.count)
        for t in whole.tables where t.tag != .head && t.tag != Tag(ascii: "DSIG") { #expect(again.range(of: t.tag).map { Array(again.data[$0]) } == Array(whole.data[t.range]), "\(t.tag)") }
        #expect(FontFile.checksum(again.data) == 0xB1B0_AFBA)
        let packed = try FontFile.woff2(data), a = try FontFace(data: data), b = try FontFace(data: packed)
        #expect(packed.count < data.count * 2 / 3)
        #expect(a.glyphCount == b.glyphCount)
        for t in a.tables where ![Tag.glyf, .loca, .head, Tag(ascii: "DSIG")].contains(t.tag) {
            #expect(b.range(of: t.tag).map { Array(b.data[$0]) } == Array(a.data[t.range]), "\(t.tag)")
        }
        var one = GlyphOutliner(GlyphOutlines(a)), two = GlyphOutliner(GlyphOutlines(b))
        for g in 0..<UInt32(a.glyphCount) {
            var x = Path(), y = Path()
            one.draw(g, into: &x); two.draw(g, into: &y)
            #expect(x == y)
        }
    }
}
