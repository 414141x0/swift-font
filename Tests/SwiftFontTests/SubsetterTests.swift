import Foundation
import Testing
import FontCore
import FontParser
import FontShaper
import FontGraphics
import FontSubsetter

private typealias Tag = FontCore.Tag

private func open(_ path: String) throws -> FontFace { try FontFace(data: Samples.bytes(path)) }

private struct Points: OutlineSink {
    var all: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { all.append(p) }
    mutating func lineTo(_ p: Point2D) { all.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { all += [control, to] }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { all += [c1, c2, to] }
    mutating func close() {}
}

/// How far any point of any glyph is from where it was. Infinite if the outlines aren't alike.
private func distance(_ old: FontFace, _ oldPlace: [(Tag, Float)], _ subset: FontSubset, _ place: [(Tag, Float)]) throws -> Float {
    let new = try FontFace(data: subset.data)
    var a = GlyphOutliner(old, coordinates: old.normalizedCoordinates(for: oldPlace)), b = GlyphOutliner(new, coordinates: new.normalizedCoordinates(for: place)), far: Float = 0
    for (n, o) in subset.glyphs.enumerated() {
        guard let o else { continue }
        var x = Points(), y = Points()
        a.draw(o, into: &x); b.draw(UInt32(n), into: &y)
        if x.all.count != y.all.count { return .infinity }
        for (p, q) in zip(x.all, y.all) { far = max(far, abs(p.x - q.x), abs(p.y - q.y)) }
    }
    return far
}

private func shaped(_ text: String, _ face: FontFace, _ number: (UInt32) -> UInt32?) -> [[Int]] {
    let whole = ShapingFace(face), font = ShapingFont(whole), utf8 = Array(text.utf8)
    var b = ShapeBuffer()
    b.addUTF8(utf8.span)
    b.guessSegmentProperties()
    b.shape(with: font)
    var out: [[Int]] = []
    for i in 0..<b.count { let g = b.infos[i], p = b.positions[i]; out.append([number(g.codepoint).map { Int($0) } ?? -1, Int(g.cluster), Int(p.xAdvance), Int(p.xOffset), Int(p.yOffset)]) }
    return out
}

@Suite("Subsetter")
struct SubsetterTests {
    static let variable = "Fonts/Subset/SourceSerifVariable-Roman.ttf", cff2 = "Fonts/Subset/AdobeVFPrototype.otf"

    @Test("Text looks the same in a subset", arguments: [
        ("Fonts/Roboto-Regular.ttf", "AVAW fi ffl To. Ångström"), ("Fonts/Amiri-Regular.ttf", "الحمد لله رب العالمين"),
        ("Fonts/Subset/NotoNastaliqUrdu-Regular.ttf", "ہمیں یہ خوبصورت ہے"), (variable, "Typography (fi) 1/2"), (cff2, "AVA $100"),
    ])
    func text(_ path: String, _ text: String) throws {
        let face = try open(path), subset = try FontSubsetter.subset(face, SubsetRequest(text))
        #expect(subset.data.count < face.data.count / 2)
        #expect(FontFile.checksum(subset.data) == 0xB1B0_AFBA)
        #expect(try distance(face, [], subset, []) < 0.01)
        var numbers: [UInt32: UInt32] = [:]
        for (n, o) in subset.glyphs.enumerated() { if let o { numbers[o] = UInt32(n) } }
        #expect(shaped(text, face) { numbers[$0] } == shaped(text, try FontFace(data: subset.data)) { $0 })
    }

    @Test("Glyphs can keep their numbers")
    func numbers() throws {
        let face = try open("Fonts/Roboto-Regular.ttf")
        var request = SubsetRequest("Hello")
        request.keepsGlyphNumbers = true
        let subset = try FontSubsetter.subset(face, request)
        for (n, o) in subset.glyphs.enumerated() { #expect(o == nil || o == UInt32(n)) }
        #expect(shaped("Hello", face) { $0 } == shaped("Hello", try FontFace(data: subset.data)) { $0 })
    }

    @Test("Axes can be pinned", arguments: [variable, cff2])
    func pinned(_ path: String) throws {
        let face = try open(path)
        var request = SubsetRequest()
        request.axes = face.axes.map { ($0.tag, $0.tag == .wght ? .pinned(650) : .pinnedToDefault) }
        let subset = try FontSubsetter.subset(face, request)
        #expect(try !FontFace(data: subset.data).isVariable)
        #expect(try distance(face, [(.wght, 650)], subset, []) < 1.5)
    }

    @Test("Axes can be shortened", arguments: [variable, cff2])
    func limited(_ path: String) throws {
        let face = try open(path)
        var request = SubsetRequest("Hamburgefonstiv")
        request.axes = [(.wght, .limited(300...600, default: nil))]
        let subset = try FontSubsetter.subset(face, request)
        for w in [Float(300), 350, 400, 512, 600] { #expect(try distance(face, [(.wght, w)], subset, [(.wght, w)]) < 3.5) }
        // Beyond its end, the axis stands still.
        #expect(try distance(face, [(.wght, 600)], subset, [(.wght, 900)]) < 3.5)
    }

    @Test("Axes that depend on each other or move parts of glyphs can be changed", arguments: [
        "Fonts/Features/TestAvar2Instance.ttf", "Fonts/Features/varc-6868.ttf", "Fonts/Features/varc-ac01-conditional.ttf", "Fonts/Features/varc-unrelated-axis-avar2.ttf",
    ])
    func newFormats(_ path: String) throws {
        let face = try open(path)
        let axes = face.axes
        let axis = try #require(axes.first(where: { $0.maximum > $0.minimum }))
        let least = axis.minimum, most = axis.maximum, low = least + (most - least) * 0.25, high = least + (most - least) * 0.75
        var request = SubsetRequest()
        request.axes = [(axis.tag, .pinned(high))]
        #expect(try distance(face, [(axis.tag, high)], FontSubsetter.subset(face, request), []) < 3.5)
        request.axes = [(axis.tag, .limited(low...high, default: nil))]
        let subset = try FontSubsetter.subset(face, request)
        for i in 0...4 {
            let v = low + (high - low) * Float(i) / 4
            #expect(try distance(face, [(axis.tag, v)], subset, [(axis.tag, v)]) < 3.5)
        }
    }

    @Test("Apple's layout tables are kept", arguments: [
        ("Fonts/Apple/MORXTwentyeight.ttf", "EAEB x"), ("Fonts/Apple/TestAATMorx.ttf", "AEZ6GEFX"),
    ])
    func apple(_ path: String, _ text: String) throws {
        let face = try open(path)
        let subset = try FontSubsetter.subset(face, SubsetRequest(text)), new = try FontFace(data: subset.data)
        var numbers: [UInt32: UInt32] = [:]
        for (n, o) in subset.glyphs.enumerated() { if let o { numbers[o] = UInt32(n) } }
        #expect(shaped(text, face) { numbers[$0] } == shaped(text, new) { $0 })
        // A ligature that needs all of its letters is gone with one of them.
        #expect(try FontSubsetter.subset(face, SubsetRequest("E")).glyphs.count < subset.glyphs.count)
    }

    @Test("Damaged fonts are refused or subset, but never crash", arguments: ["Fonts/Roboto-Regular.ttf", variable, cff2])
    func damaged(_ path: String) throws {
        let data = try open(path).data
        var random = UInt64(1)
        func next(_ n: Int) -> Int { random ^= random << 13; random ^= random >> 7; random ^= random << 17; return Int(random >> 1) % n }
        var usable = 0
        for _ in 0..<25 {
            var bytes = data
            for _ in 0..<40 { bytes[12 + next(bytes.count - 12)] = UInt8(next(256)) }
            guard let face = try? FontFace(data: bytes) else { continue }
            if let s = try? FontSubsetter.subset(face, SubsetRequest("Hello")), (try? FontFace(data: s.data)) != nil { usable += 1 }
        }
        #expect(usable > 0)
    }
}
