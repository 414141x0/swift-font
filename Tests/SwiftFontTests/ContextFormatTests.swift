import FontBuilding
import FontCore
import FontParser
import FontShaper
import Testing

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 0x5851_F42D_4C95_7F2D &+ 0x1405_7B7E_F767_814F; return state ^ state >> 29 }
}

/// Rules in context can be written in three formats. Whichever it is must not show.
struct ContextFormatTests {
    private static let letters = (0..<12).map { String(UnicodeScalar(UInt8(97 + $0))) }

    private func font(_ lookup: GlyphLookup) throws -> FontFace {
        var d = FontDesign("Context")
        for (i, l) in Self.letters.enumerated() {
            d.glyphs.append(GlyphDesign(l, characters: [l.unicodeScalars.first!], advance: Float(500 + i)))
            for x in ["x", "y"] { d.glyphs.append(GlyphDesign(l + "." + x, advance: Float(700 + i))) }
        }
        d.features = [LayoutFeature(.calt, [lookup])]
        return try FontFace(data: d.build())
    }
    private func shape(_ text: String, _ font: ShapingFont) -> [UInt32] {
        var b = ShapeBuffer()
        b.addUTF8(Array(text.utf8).span)
        b.shape(with: font)
        return (0..<b.count).map { b.infos[$0].codepoint }
    }
    /// The formats of the subtables of the first lookup of type 5 or 6.
    private func formats(_ face: FontFace) -> [Int] {
        guard let r = face.range(of: .gsub) else { return [] }
        let d = Array(face.data[r]), u = { (i: Int) in Int(d[i]) << 8 | Int(d[i + 1]) }, list = u(8)
        for i in 0..<u(list) {
            let l = list + u(list + 2 + i * 2)
            if u(l) == 5 || u(l) == 6 { return (0..<u(l + 4)).map { u(l + u(l + 6 + $0 * 2)) } }
        }
        return []
    }

    @Test(arguments: 0..<40) func `formats don't show`(_ seed: Int) throws {
        var r = Random(state: UInt64(seed) &* 977 &+ 5)
        let looksAround = seed % 3 != 0, mostlySingle = seed % 2 == 0
        // Groups that overlap keep rules apart.
        var groups: [[String]] = [Array(Self.letters[0..<4]), Array(Self.letters[4..<7]), Array(Self.letters[7..<12])]
        if seed % 5 == 0 { groups.append(Array(Self.letters[2..<8])) }
        func place() -> [String] { Int.random(in: 0..<10, using: &r) < (mostlySingle ? 9 : 2) ? [Self.letters.randomElement(using: &r)!] : groups.randomElement(using: &r)! }
        func places(_ n: ClosedRange<Int>) -> [[String]] { (0..<Int.random(in: n, using: &r)).map { _ in place() } }
        let rules = (0..<Int.random(in: 1...40, using: &r)).map { _ in
            let input = places(1...3)
            let steps = input.indices.filter { _ in Bool.random(using: &r) }.map { i in
                let x = Bool.random(using: &r) ? ".x" : ".y"
                return ContextRule.Step(at: i, GlyphLookup(.replace(Dictionary(uniqueKeysWithValues: Self.letters.map { ($0, $0 + x) }))))
            }
            return ContextRule(before: looksAround ? places(0...2) : [], input, after: looksAround ? places(0...2) : [], steps)
        }
        var apart = GlyphLookup(.inContext([rules[0]]))
        apart.more = rules.dropFirst().map { .inContext([$0]) }
        let one = try font(GlyphLookup(.inContext(rules))), many = try font(apart)
        #expect(one.data.count <= many.data.count)
        let a = ShapingFont(ShapingFace(one)), b = ShapingFont(ShapingFace(many))
        for _ in 0..<50 {
            let text = (0..<30).map { _ in Self.letters.randomElement(using: &r)! }.joined()
            #expect(shape(text, a) == shape(text, b))
        }
    }

    @Test func `the smallest format is taken`() throws {
        func to(_ s: String) -> [ContextRule.Step] { [.init(at: 0, GlyphLookup(.replace(["a": s, "b": s])))] }
        let pairs = Self.letters.dropFirst(2).map { ContextRule([["a"], [$0]], to("a.x")) }
        #expect(formats(try font(GlyphLookup(.inContext(pairs)))) == [1])
        let l = Self.letters, classes = [Array(l[0..<3]), Array(l[3..<6]), Array(l[6..<9]), Array(l[9..<12])]
        let grid = classes.flatMap { a in classes.flatMap { b in classes.map { ContextRule(before: [b, a], [["a", "b"]], after: [$0], to("a.x")) } } }
        #expect(formats(try font(GlyphLookup(.inContext(grid)))) == [2])
        #expect(formats(try font(GlyphLookup(.inContext([ContextRule([l, l, l], to("a.x"))])))) == [3])
    }
}
