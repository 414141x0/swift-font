// Fonts that are loaded piece by piece.

import Foundation
import Testing
import FontCore
import FontDrawing
import FontGraphics
import FontParser
import FontShaper
import FontSubsetter


@Suite("Incremental fonts")
struct IncrementalFontTests {
    private func load(_ name: String) throws -> [UInt8] { try Samples.bytes("Fonts/Incremental/" + name) }

    /// Loads all that is needed, and counts the patches.
    private func extend(_ font: inout IncrementalFont, _ needs: IncrementalFont.Needs, in name: String) throws -> Int {
        var count = 0
        while true {
            let urls = try font.extend(for: needs)
            if urls.isEmpty { return count }
            for url in urls { font.add(try load(name + "/" + url), from: url); count += 1 }
        }
    }
    private func missing(_ data: [UInt8], _ text: String) throws -> [Unicode.Scalar] {
        let map = CharacterMap(try FontFace(data: data))
        return text.unicodeScalars.filter { map[$0.value] == 0 }
    }

    @Test(arguments: [("roboto", "Roboto-IFT.woff2", "Ελλάδα, wörld! Привет"), ("notosanshigh", "NotoSansSC-HighFreq-IFT.woff2", "我们的世界很大，人民喜欢读书。Hello")])
    func growing(folder: String, name: String, text: String) throws {
        var font = try IncrementalFont(data: load(folder + "/" + name))
        let before = font.data.count
        #expect(try !missing(font.data, text).isEmpty)
        // A little at a time, then all.
        let some = String(text.prefix(5))
        #expect(try extend(&font, .init(text: some), in: folder) > 0)
        #expect(try missing(font.data, some).isEmpty)
        #expect(try extend(&font, .init(text: some), in: folder) == 0)
        _ = try extend(&font, .init(text: text), in: folder)
        #expect(try missing(font.data, text).isEmpty)
        #expect(font.data.count > before)
        // Every glyph can be drawn, and something is there to see.
        let face = try FontFace(data: font.data), map = CharacterMap(face)
        var outlines = GlyphOutliner(GlyphOutlines(face))
        for c in text.unicodeScalars where c != " " {
            var path = Path()
            outlines.draw(map[c.value], into: &path)
            #expect(!path.isEmpty, "\(c)")
        }
        // The same in one go.
        var other = try IncrementalFont(data: load(folder + "/" + name))
        _ = try extend(&other, .init(text: text), in: folder)
        let a = try FontFace(data: other.data)
        for c in text.unicodeScalars {
            var x = Path(), y = Path(), one = GlyphOutliner(GlyphOutlines(face)), two = GlyphOutliner(GlyphOutlines(a))
            one.draw(map[c.value], into: &x); two.draw(CharacterMap(a)[c.value], into: &y)
            #expect(x == y)
        }
        if let out = ProcessInfo.processInfo.environment["IFT_OUT"] { try Data(font.data).write(to: URL(fileURLWithPath: out + "/" + folder + ".ttf")) }
    }

    @Test func weights() throws {
        var font = try IncrementalFont(data: load("roboto/Roboto-IFT.woff2"))
        #expect(try FontFace(data: font.data).axes.first { $0.tag == .wght }?.maximum != 900)
        #expect(try extend(&font, .init(text: "a", axes: [(.wght, 900...900)]), in: "roboto") > 0)
        #expect(try FontFace(data: font.data).axes.first { $0.tag == .wght }?.maximum == 900)
    }

    @Test func damage() throws {
        let start = try load("roboto/Roboto-IFT.woff2"), needs = IncrementalFont.Needs(text: "Ελλάδα")
        var font = try IncrementalFont(data: start)
        let url = try #require(try font.extend(for: needs).first)
        let patch = try load("roboto/" + url)
        for i in stride(from: 0, to: patch.count, by: 97) {
            var bad = patch
            bad[i] ^= 0x55
            var f = font
            f.add(bad, from: url)
            _ = try? f.extend(for: needs)
            f = font
            f.add(Array(patch[..<i]), from: url)
            #expect(throws: FontError.self) { _ = try f.extend(for: needs) }
        }
        // The list of patches itself.
        let face = try FontFace(data: font.data), table = try #require(face.range(of: Tag(ascii: "IFT ")))
        for i in table {
            var bad = font.data
            bad[i] ^= 0x41
            if var f = try? IncrementalFont(data: bad) { _ = try? f.extend(for: needs) }
        }
        // A font that isn't of this kind has all it will ever have.
        var plain = try IncrementalFont(data: Samples.bytes("Fonts/Roboto-Regular.ttf"))
        #expect(try plain.extend(for: needs).isEmpty)
    }
}

/// Fonts that were split here, and put together again.
@Suite("Splitting fonts")
struct SplitFontTests {
    private func face(_ name: String) throws -> FontFace { try FontFace(data: Samples.bytes(name)) }

    private func grow(_ font: inout IncrementalFont, _ files: IncrementalFiles, _ needs: IncrementalFont.Needs) throws -> Int {
        var count = 0
        while true {
            let urls = try font.extend(for: needs)
            if urls.isEmpty { return count }
            for u in urls { font.add(try #require(files.patches.first { $0.url == u }).data, from: u); count += 1 }
        }
    }
    /// Text has to look the same in both fonts.
    private func compare(_ a: FontFace, _ b: FontFace, _ text: String, _ features: [FontFeature] = [], _ weight: Float? = nil) {
        func shaped(_ f: FontFace) -> (glyphs: [UInt32], places: [GlyphPosition], paths: [Path]) {
            let place = weight.map { f.normalizedCoordinates(for: [(.wght, $0)]) } ?? []
            var buffer = ShapeBuffer()
            let font = ShapingFont(ShapingFace(f), coordinates: place), outlines = GlyphOutlines(f, coordinates: place)
            buffer.addScalars(text.unicodeScalars.map { $0.value })
            buffer.guessSegmentProperties()
            buffer.shape(with: font, features: features)
            var out: ([UInt32], [GlyphPosition], [Path]) = ([], [], []), outliner = GlyphOutliner(outlines)
            for i in 0..<buffer.count {
                var p = Path()
                outliner.draw(buffer.infos[i].codepoint, into: &p)
                out.0.append(buffer.infos[i].codepoint); out.1.append(buffer.positions[i]); out.2.append(p)
            }
            return out
        }
        let x = shaped(a), y = shaped(b)
        #expect(x.glyphs == y.glyphs, "\(text)"); #expect(x.places == y.places, "\(text)"); #expect(x.paths == y.paths, "\(text)")
        #expect(x.paths.contains { !$0.isEmpty })
    }

    @Test(arguments: [("Fonts/Roboto-Regular.ttf", ["Ελλάδα fjord ﬁ", "Привет, мир", "ậ Ǻ ½", "A\u{30A} \u{E2}\u{323}"]), ("Fonts/Amiri-Regular.ttf", ["السلام عليكم", "بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ", "ﷲ ١٢٣", "Ærø"]),
                      ("Fonts/Subset/SourceSerifVariable-Roman.ttf", ["Ελλάδα", "Привет", "ﬁx"]), ("Fonts/Subset/AdobeVFPrototype.otf", ["$ § Ǻ", "ffi €"])])
    func `text looks the same once it is loaded`(name: String, texts: [String]) throws {
        let face = try face(name)
        var request = IncrementalRequest(start: "ABCabc ")
        request.whole.features = .all; request.groupSize = 8000
        request.whole.characters = .only(texts.joined().unicodeScalars.map { $0.value } + Array(0x20...0xFF) + Array(0x300...0x308) + [0x1EA1])
        let files = try FontSubsetter.split(face, request)
        #expect(files.patches.count > 2)
        #expect(files.font.count < face.data.count / 2)
        #expect(Set(files.patches.map { $0.url }).count == files.patches.count)
        var all = try IncrementalFont(data: files.font)
        for t in texts {
            var font = try IncrementalFont(data: files.font)
            #expect(try grow(&font, files, .init(text: t)) > 0)
            compare(try FontFace(data: font.data), face, t)
            _ = try grow(&all, files, .init(text: t))
        }
        for t in texts { compare(try FontFace(data: all.data), face, t) }
        // Small capitals only when they are asked for.
        guard name.contains("Roboto") else { return }
        #expect(try grow(&all, files, .init(text: "abc", features: [Tag(ascii: "smcp")])) > 0)
        compare(try FontFace(data: all.data), face, "abc", [FontFeature(Tag(ascii: "smcp"))])
    }

    @Test func `colours and pictures come with their characters`() throws {
        func load(_ path: String) throws -> FontFace { try FontFace(data: Samples.bytes(path)) }
        /// The pixels of glyphs that have colours.
        func look(_ f: FontFace, _ glyphs: [UInt32]) -> [[UInt32]] {
            var r = GlyphRenderer(f)
            return glyphs.map { if case .color(let p) = r.image(of: $0, ppem: 24).pixels, p.contains(where: { $0 != 0 }) { p.map { UInt32($0) } } else { [] } }
        }
        // Many pictures of one kind, which are divided by themselves.
        let flags = try load("Fonts/noto_color_emoji_flags.ttf"), files = try FontSubsetter.split(flags, IncrementalRequest(start: " "))
        #expect(files.font.count < 5000)
        #expect(try FontSubsetter.split(flags, { var r = IncrementalRequest(start: " "); r.colorStages = 0; return r }()).font.count > files.font.count * 2)
        var font = try IncrementalFont(data: files.font)
        #expect(try grow(&font, files, .init(text: " ")) == 0 && FontFace(data: font.data).range(of: .colr) == nil)
        #expect(try grow(&font, files, .init(text: "🇸🇻")) > 1)
        let now = look(try FontFace(data: font.data), (0..<UInt32(flags.glyphCount)).map { $0 }), there = now.indices.filter { !now[$0].isEmpty }
        #expect(!there.isEmpty && there.map { now[$0] } == look(flags, there.map { UInt32($0) }))

        // Two groups of layered letters, in either order.
        let letters = try load("Fonts/Subset/BungeeColor-Regular.ttf"), map = CharacterMap(letters)
        var request = IncrementalRequest(start: "AB")
        request.stages = ["CDEF".unicodeScalars.map { $0.value }, "WXYZ".unicodeScalars.map { $0.value }]
        request.whole.characters = .only("ABCDEFWXYZ".unicodeScalars.map { $0.value })
        let parts = try FontSubsetter.split(letters, request)
        for texts in [["CD", "XY"], ["XY", "CD"]] {
            var font = try IncrementalFont(data: parts.font), text = "A"
            for t in texts {
                #expect(look(try FontFace(data: font.data), t.unicodeScalars.map { map[$0.value] }).allSatisfy { $0.isEmpty })
                text += t
                _ = try grow(&font, parts, .init(text: text))
                let glyphs = text.unicodeScalars.map { map[$0.value] }, now = try FontFace(data: font.data)
                #expect(look(now, glyphs) == look(letters, glyphs) && !look(now, glyphs).contains([]))
            }
        }
    }

    @Test func `rules and axes can come later`() throws {
        let face = try face("Fonts/Subset/SourceSerifVariable-Roman.ttf"), regular = try #require(face.axes.first { $0.tag == .wght }).defaultValue
        var request = IncrementalRequest(start: "ABCabc ")
        request.stages = [Array(0x370...0x3FF), Array(0x400...0x4FF)]
        request.axes = [(.wght, .pinned(regular))]
        request.prefix = "parts/"
        request.whole.characters = .only(Array(0x20...0x7E) + "ΕλάδαПривет".unicodeScalars.map { $0.value })
        let files = try FontSubsetter.split(face, request)
        #expect(files.patches.allSatisfy { $0.url.hasPrefix("parts/") })
        // In any order.
        for order in [[0, 1, 2], [2, 0, 1], [1, 2, 0]] {
            var font = try IncrementalFont(data: files.font)
            #expect(try FontFace(data: font.data).axes.allSatisfy { $0.tag != .wght })
            var done = ["cab"], isBold = false
            for step in order {
                let text = ["Ελλάδα", "Привет", "cab"][step]
                done.append(text)
                if step == 2 { isBold = true }
                _ = try grow(&font, files, .init(text: done.joined(), axes: isBold ? [(.wght, 700...700)] : []))
                let now = try FontFace(data: font.data)
                for t in done { compare(now, face, t, [], isBold ? 700 : nil) }
            }
            #expect(try FontFace(data: font.data).axes.count == face.axes.count)
        }
    }
}
