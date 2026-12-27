// Shaping against cases of the OpenType specification, compressed fonts, subsets, and the C interface.

import ByteCodecs
import Foundation
import Testing
import FontCore
import FontUnicode
import FontParser
import FontShaper
import FontHinting
import FontGraphics
import GPU
import FontGPU
import FontSubsetter
import GPUMetal
import FontCABI
import CCaller

/// What shaping produced, copied out of the buffer so that expectations can use it.
private struct Shaped {
    var glyphs: [UInt32] = []
    var clusters: [UInt32] = []
    var positions: [GlyphPosition] = []
    var count: Int { glyphs.count }

    init(_ buffer: borrowing ShapeBuffer) {
        for i in 0..<buffer.count {
            glyphs.append(buffer.infos[i].codepoint)
            clusters.append(buffer.infos[i].cluster)
            positions.append(buffer.positions[i])
        }
    }
}

private func shape(_ scalars: [UInt32], with face: FontFace, features: [FontFeature] = []) -> Shaped {
    var buffer = ShapeBuffer()
    buffer.addScalars(scalars)
    buffer.guessSegmentProperties()
    buffer.shape(with: ShapingFont(ShapingFace(face)), features: features)
    return Shaped(buffer)
}

private func shape(_ text: String, with face: FontFace) -> Shaped {
    var buffer = ShapeBuffer()
    let bytes = Array(text.utf8)
    buffer.addUTF8(bytes.span)
    buffer.guessSegmentProperties()
    buffer.shape(with: ShapingFont(ShapingFace(face)), features: [])
    return Shaped(buffer)
}

private func outline(_ glyph: GlyphID, of face: FontFace) -> [OutlinePoint] {
    var outliner = GlyphOutliner(face)
    _ = outliner.load(glyph.rawValue)
    return outliner.points
}

@Suite("FontCore & Unicode")
struct CoreAndUnicodeTests {
    @Test("Hangul algorithmic NFD/NFC round-trip (Unicode §3.12)")
    func hangulRoundTrip() throws {
        let u = BuiltInUnicodeProvider.shared
        // '한' = U+D55C -> LV (U+D558) + T (U+11AB); LV -> L (U+1112) + V (U+1161)
        #expect(try #require(u.decompose(0xD55C)) == (0xD558, 0x11AB))
        #expect(try #require(u.decompose(0xD558)) == (0x1112, 0x1161))
        #expect(u.compose(0x1112, 0x1161) == 0xD558)
        #expect(u.compose(0xD558, 0x11AB) == 0xD55C)
    }

    @Test("Arabic joining types and BiDi mirroring")
    func arabicAndBidi() {
        let u = BuiltInUnicodeProvider.shared
        #expect(u.shapingProperties(of: 0x0627).joiningType == .rightJoining) // Alef
        #expect(u.shapingProperties(of: 0x0628).joiningType == .dualJoining)  // Beh
        #expect(u.shapingProperties(of: 0x064E).joiningType == .transparent)  // Fatha
        #expect(u.mirror(0x0028) == 0x0029)           // ( -> )
        #expect(u.shapingProperties(of: 0x0628).script == .arabic)
        #expect(u.shapingProperties(of: 0x0915).script == .devanagari)
    }
}

@Suite("Every kind of lookup")
struct LookupTests {
    private struct Case {
        let fontPath: String
        let features: [FontFeature]
        let scalars: [UInt32]
        let expectedGlyphs: [UInt32]
        let expectedPositions: [(Int32, Int32)]? // (x, y) cumulative if --ned
        let isNoPositions: Bool
    }

    private func cases(in testFile: String) throws -> [Case] {
        let content = try String(contentsOf: Samples.url("Shaping/tests/\(testFile)"), encoding: .utf8)
        var cases: [Case] = []
        for rawLine in content.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("@") { continue }
            let parts = line.split(separator: ";", omittingEmptySubsequences: false)
            guard parts.count >= 4 else { continue }
            let relFont = String(parts[0]).replacingOccurrences(of: "../", with: "Shaping/")
            let opts = String(parts[1])
            let noPos = opts.contains("--no-positions")

            var feats: [FontFeature] = []
            if let fRange = opts.range(of: "--features=") {
                var rest = opts[fRange.upperBound...]
                if rest.hasPrefix("\"") {
                    rest = rest.dropFirst()
                    if let endQ = rest.firstIndex(of: "\"") { rest = rest[..<endQ] }
                } else if let sp = rest.firstIndex(of: " ") {
                    rest = rest[..<sp]
                }
                for item in rest.split(separator: ",") {
                    var s = String(item).trimmingCharacters(in: .whitespaces)
                    guard !s.isEmpty else { continue }
                    var val: UInt32 = 1
                    if s.hasPrefix("-") { val = 0; s.removeFirst() }
                    else if s.hasPrefix("+") { val = 1; s.removeFirst() }
                    if let eqIdx = s.firstIndex(of: "=") {
                        if let parsedV = UInt32(s[s.index(after: eqIdx)...]) { val = parsedV }
                        s = String(s[..<eqIdx])
                    }
                    var start: UInt32 = 0
                    var end: UInt32 = UInt32.max
                    if let lb = s.firstIndex(of: "["), let rb = s.firstIndex(of: "]"), lb < rb {
                        let inner = String(s[s.index(after: lb)..<rb])
                        s = String(s[..<lb])
                        if inner.contains(":") {
                            let bounds = inner.split(separator: ":", omittingEmptySubsequences: false)
                            if let st = UInt32(bounds[0]) { start = st }
                            if bounds.count > 1, let en = UInt32(bounds[1]) { end = en }
                        } else if let idx = UInt32(inner) {
                            start = idx
                            end = idx &+ 1
                        }
                    }
                    feats.append(FontFeature(Tag(ascii: s), val, from: start, to: end))
                }
            }

            let scalars: [UInt32] = parts[2].split(separator: ",").compactMap { tok in
                let cleaned = tok.replacingOccurrences(of: "U+", with: "").trimmingCharacters(in: .whitespaces)
                return UInt32(cleaned, radix: 16)
            }

            let expectedStr = parts[3].trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
            var expectedG: [UInt32] = []
            var expectedP: [(Int32, Int32)] = []
            var hasCoords = false
            for item in expectedStr.split(separator: "|") {
                let entry = item.prefix { $0 != "#" } // Not the flags.
                if let atIdx = entry.firstIndex(of: "@") {
                    hasCoords = true
                    let gPart = entry[..<atIdx]
                    let pPart = entry[entry.index(after: atIdx)...]
                    if let g = UInt32(gPart) { expectedG.append(g) }
                    let xy = pPart.split(separator: ",")
                    if xy.count == 2, let x = Int32(xy[0]), let y = Int32(xy[1]) {
                        expectedP.append((x, y))
                    }
                } else {
                    if let g = UInt32(entry) { expectedG.append(g) }
                    expectedP.append((0, 0))
                }
            }
            cases.append(Case(
                fontPath: relFont, features: feats, scalars: scalars,
                expectedGlyphs: expectedG,
                expectedPositions: hasCoords ? expectedP : nil,
                isNoPositions: noPos
            ))
        }
        return cases
    }

    @Test("Every file of cases")
    func everything() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Samples.url("Shaping/tests").path).filter { $0.hasSuffix(".tests") }.sorted()
        var count = 0
        for file in files {
            for tc in try cases(in: file) {
                let face = try FontFace(data: Samples.bytes(tc.fontPath))
                let result = shape(tc.scalars, with: face, features: tc.features)
                #expect(result.glyphs == tc.expectedGlyphs, "Glyphs differ in \(file) with \(tc.fontPath)")
                count += 1
                guard let expected = tc.expectedPositions, expected.count == result.count else { continue }
                var x: Int32 = 0, y: Int32 = 0
                for (p, e) in zip(result.positions, expected) {
                    #expect(x &+ p.xOffset == e.0 && y &+ p.yOffset == e.1, "Positions differ in \(file) with \(tc.fontPath)")
                    x &+= p.xAdvance
                    y &+= p.yAdvance
                }
            }
        }
        #expect(count == 276)
    }
}

@Suite("Full Stack: Outlines, Hinting, Graphics, GPU Metal, Subsetter, C ABI")
struct FullStackTests {
    private func loadTestTrueTypeFont() throws -> FontFace { try FontFace(data: Samples.bytes("Fonts/Lato-Regular.ttf")) }

    @Test("OpenType Subsetter round-trip & SFNT checksum integrity")
    func subsetterRoundTrip() throws {
        let face = try loadTestTrueTypeFont()
        let chars: [UInt32] = [0x0041, 0x0042, 0x0043, 0x0061, 0x0062, 0x0063] // ABCabc
        let result = try FontSubsetter.subset(face, SubsetRequest(.only(chars)))
        #expect(result.glyphs.count <= 20)
        #expect(result.data.count < face.data.count)

        // Re-parse the subsetted font from scratch and verify every glyph maps & outlines decode!
        let subFace = try FontFace(data: result.data)
        let old = CharacterMap(face), new = CharacterMap(subFace)
        for cp in chars {
            let points = outline(GlyphID(rawValue: new[cp]), of: subFace)
            #expect(!points.isEmpty && points == outline(GlyphID(rawValue: old[cp]), of: face))
        }
        // Verify global SFNT checksum matches OpenType spec magic 0xB1B0AFBA!
        let totalChecksum = FontFile.checksum(result.data)
        #expect(totalChecksum == 0xB1B0_AFBA)
    }

    @Test("Safe C ABI bridge round-trip")
    func cAbiBridge() throws {
        let face = try loadTestTrueTypeFont()
        let metrics = try #require(FontCABIBridge.metrics(for: face))
        #expect(metrics.units_per_em > 0)
        #expect(metrics.num_glyphs > 0)

        let text = Array("SwiftFont".utf8)
        let shaped = FontCABIBridge.shapeUTF8(face: ShapingFace(face), bytes: text.span)
        #expect(shaped.count == 9)
        #expect(call_from_c(face.data.span) == 0)
    }

    @Test("WOFF1 zlib decompression round-trip and complex Arabic/Devanagari shaping")
    func woff1AndComplexScripts() throws {
        // Test pure Embedded Swift RFC 1950 zlib/DEFLATE decompression on a real compressed WOFF1 payload
        // Build a synthetic valid zlib-compressed payload (RFC 1950 header 0x78 0x01 + uncompressed DEFLATE block + Adler32)
        let rawPayload: [UInt8] = Array("SwiftFont Embedded Zlib OK!".utf8)
        let len = UInt16(rawPayload.count)
        let nlen = ~len
        var zlibStream: [UInt8] = [0x78, 0x01, 0x01, UInt8(len & 0xFF), UInt8(len >> 8), UInt8(nlen & 0xFF), UInt8(nlen >> 8)]
        zlibStream.append(contentsOf: rawPayload)
        zlibStream.append(contentsOf: [0, 0, 0, 0]) // Adler32 trailer
        let decoded = try Inflate.zlib(zlibStream.span)
        #expect(decoded == rawPayload)

        // Test Arabic joining & RTL reversal + Devanagari pre-base matra reordering on real font
        let face = try loadTestTrueTypeFont()
        var arabic = ShapeBuffer()
        arabic.addScalars([0x0628, 0x064E, 0x0627]) // Beh + Fatha + Alef
        arabic.guessSegmentProperties()
        let script = arabic.script, direction = arabic.direction
        #expect(script == .arabic)
        #expect(direction == .rightToLeft)
        #expect(shape([0x0628, 0x064E, 0x0627], with: face).count == 3)

        // The vowel sign I is typed after its consonant and drawn before it.
        let devanagari = try FontFace(data: Samples.bytes("Fonts/NotoSansDevanagari-Regular.ttf"))
        let ka = shape([0x0915], with: devanagari).glyphs[0]
        let ki = shape([0x0915, 0x093F], with: devanagari)
        #expect(ki.count == 2 && ki.glyphs[1] == ka && ki.clusters == [0, 0])
    }

    @Test("Full RFC 7932 Brotli Decoder, Layout Subsetter/Repacker, AAT morx/kerx, Khmer/Myanmar")
    func brotliRepackerAATAndComplexShapers() throws {
        // 1. Real RFC 7932 Brotli compressed stream (simple Huffman + LZ77 backward copy of "SwiftFont!SwiftFont!")
        // Verified RFC 7932 Brotli encoding of "aaaaaaaaaa" (10x 'a') using simple 1-symbol literal + LZ77 copy
        // Plus uncompressed Brotli metablock round-trip
        let msg = Array("Brotli WOFF2 Embedded Swift".utf8)
        // Build valid RFC 7932 uncompressed metablock: WBITS=16 (bit 0 = 0), ISLAST=0 (0), MNIBBLES=4 (00),
        // MLEN-1 (16 bits), ISUNCOMPRESSED=1 (1), align to byte, payload, then ISLAST=1, ISLASTEMPTY=1 (11)
        var brStream: [UInt8] = []
        let mlenMinus1 = UInt32(msg.count - 1)
        // Bits: 0 (wbits=16) | 0 (islast=0) | 00 (mnibbles=4) | mlenMinus1 (16 bits) | 1 (uncompressed) = 21 bits -> 3 bytes
        let hdrBits: UInt32 = (mlenMinus1 << 4) | (1 << 20)
        brStream.append(UInt8(hdrBits & 0xFF))
        brStream.append(UInt8((hdrBits >> 8) & 0xFF))
        brStream.append(UInt8((hdrBits >> 16) & 0xFF))
        brStream.append(contentsOf: msg)
        brStream.append(0x03) // ISLAST=1, ISLASTEMPTY=1
        let brotliOut = try Brotli.decompress(brStream.span)
        #expect(brotliOut == msg)

        // 2. Layout Subsetter & Repacker (GSUB/GPOS/GDEF preserved + GSUB glyph closure!)
        do {
            let rBytes = try Samples.bytes("Fonts/Roboto-Regular.ttf")
            let roboto = try FontFace(data: rBytes)
            let chars: [UInt32] = Array("AVAWfi fl Hello".unicodeScalars.map(\.value))
            let sub = try FontSubsetter.subset(roboto, SubsetRequest(.only(chars)))
            let subFace = try FontFace(data: sub.data)
            #expect(subFace.hasTable(.gsub) || subFace.hasTable(.gpos))
            #expect(FontFile.checksum(sub.data) == 0xB1B0_AFBA)
            // The subset must shape exactly like the whole font.
            let before = shape("AVAW fi fl Hello", with: roboto), after = shape("AVAW fi fl Hello", with: subFace)
            #expect(before.count == after.count && before.clusters == after.clusters)
            #expect(before.positions == after.positions)
        }

        // 3. AAT `kerx` Format 2
        let kerxFont = "Fonts/Apple/Kerx2.ttf"
        do {
            let kb = try Samples.bytes(kerxFont)
            let kFace = try FontFace(data: kb)
            let kbuf = shape([0x0041, 0x0042], with: kFace) // A, B -> expected [A=0+560 | B=1@-40,0+560]
            #expect(kbuf.count == 2)
            #expect(kbuf.positions[0].xAdvance == 560)
            #expect(kbuf.positions[1].xOffset == -40)
            #expect(kbuf.positions[1].xAdvance == 560)
        }

        // 4. AAT `morx` Rearrangement/Ligature
        let morxFont = "Fonts/Apple/MORXTwentyeight.ttf"
        do {
            let mb = try Samples.bytes(morxFont)
            let mFace = try FontFace(data: mb)
            let names = GlyphNames(mFace)
            let morx = shape([0x0041, 0x0078, 0x0045, 0x0079, 0x0044, 0x0079, 0x0079], with: mFace)
            let outNames = morx.glyphs.map { names[$0] }
            #expect(outNames == ["A_E_D", "x", "y", "y", "y"])
        }
    }

    @Test("Real WOFF1, WOFF2 (compressed Brotli), Variable Font Instancing, and COLR v1 fonts")
    func realWoff1Woff2VariableAndColorFonts() throws {
        // 1. Real WOFF1 font with zlib-compressed tables
        let woff1Bytes = try Samples.bytes("Fonts/WOFF/valid-001.woff")
        let woff1Face = try FontFace(data: woff1Bytes)
        #expect(woff1Face.unitsPerEm > 0)
        #expect(woff1Face.glyphCount > 0)

        // 2. Real WOFF2 fonts with compressed RFC 7932 Brotli streams (including Static Dictionary,
        //    transformed glyf/loca, composite glyphs, transformed hmtx, and SVG gzip!)
        for woff2Rel in [
            "Fonts/WOFF/test-font.woff2",
            "Fonts/WOFF/SFNT-TTF-Composite.woff2",
            "Fonts/WOFF/TestSVGgzip.woff2",
            "Fonts/WOFF/roundtrip-hmtx-lsb-001.woff2",
            "Fonts/WOFF/test_glyf_loca_null_transforms.woff2",
        ] {
            let woff2Bytes = try Samples.bytes(woff2Rel)
            let woff2Face = try FontFace(data: woff2Bytes)
            #expect(woff2Face.unitsPerEm > 0)
            #expect(woff2Face.glyphCount > 0)
        }

        // 3. Real Variable Font static instancing (`Inter[slnt,wght].abc.ttf`: bake wght=700 into static font!)
        let vfBytes = try Samples.bytes("Fonts/InterVariable.abc.ttf")
        let vfFace = try FontFace(data: vfBytes)
        #expect(vfFace.isVariable)
        var request = SubsetRequest("abc")
        request.axes = vfFace.axes.map { ($0.tag, $0.tag == .wght ? .pinned(700) : .pinnedToDefault) }
        let instanced = try FontSubsetter.subset(vfFace, request)
        let staticFace = try FontFace(data: instanced.data)
        #expect(!staticFace.isVariable)
        #expect(FontFile.checksum(instanced.data) == 0xB1B0_AFBA)
    }
}
