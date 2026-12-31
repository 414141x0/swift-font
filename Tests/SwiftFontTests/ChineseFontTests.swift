// PingFang, whose outlines stay in its file, and the names of places on the axes of variable fonts.

#if os(macOS)
import CG
import CoreGraphics
import CoreText
import FontCore
@testable import FontCoreText
import FontLayout
import FontParser
import FontShaper
@testable import FontSystem
import FontText
import Foundation
import Testing

private typealias Ours = FontCoreText.CTFont
private typealias Theirs = CoreText.CTFont
private let pingFang = "/System/Library/PrivateFrameworks/FontServices.framework/Resources/Reserved/PingFangUI.ttc"
private func theirs(_ name: String, _ size: Double = 16) -> Theirs { CoreText.CTFontCreateWithName(name as NSString, size, nil) }
private func name(_ f: Theirs) -> String { CoreText.CTFontCopyPostScriptName(f) as String }
private func name(_ f: Ours) -> String { FontCoreText.CTFontCopyPostScriptName(f) }

/// Counts what is drawn, so that two outlines can be compared.
private struct Trace: OutlineSink, Equatable {
    var points: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { points.append(p) }
    mutating func lineTo(_ p: Point2D) { points.append(p) }
    mutating func quadTo(control c: Point2D, to p: Point2D) { points.append(c); points.append(p) }
    mutating func cubicTo(c1 c: Point2D, c2 d: Point2D, to p: Point2D) { points.append(c); points.append(d); points.append(p) }
    mutating func close() {}
}

@Suite(.enabled(if: FileManager.default.fileExists(atPath: pingFang))) struct ChineseFontTests {
    @Test func `outlines stay in the file`() throws {
        let part = try #require(FontFace(path: pingFang, index: 20)), all = try FontFace(data: Array(Data(contentsOf: URL(fileURLWithPath: pingFang))), index: 20)
        #expect(part.data.count < 2 << 20 && part.outside != nil && part.glyphCount == all.glyphCount)
        for place in [[], [(.wght, 250)], [(.wght, 600), (FontCore.Tag("WDTH"), 800)]] as [[(FontCore.Tag, Float)]] {
            var a = GlyphOutliner(part, coordinates: part.normalizedCoordinates(for: place)), b = GlyphOutliner(all, coordinates: all.normalizedCoordinates(for: place)), drawn = 0
            for g in stride(from: UInt32(0), to: UInt32(all.glyphCount), by: 97) {
                var x = Trace(), y = Trace()
                #expect(a.draw(g, into: &x) == b.draw(g, into: &y) && x == y)
                drawn += x.points.count
            }
            #expect(drawn > 10_000)
        }
        #expect(part.whole.data.count > 50 << 20 && part.whole.range(of: .hvgl)?.count == all.range(of: .hvgl)?.count)
    }

    @Test func `the same fonts by name`() {
        for n in ["PingFang SC", "PingFang TC", "PingFang HK", "PingFang MO", "PingFangSC-Regular", "PingFangSC-Medium", "PingFangTC-Light", "PingFangHK-Semibold", "PingFangMO-Ultralight", "PingFang SC Thin",
                  "Skia-Regular_Black", "Skia-Regular_Light-Condensed", "KefaIII-ExtraBold", "STIXTwoText_SemiBold", "STIXTwoText-Italic_Bold-Italic", "STIXTwoText", "Skia-Regular", "Skia"] {
            let a = FontCoreText.CTFontCreateWithName(n, 16), b = theirs(n)
            #expect(name(a) == name(b))
            #expect(FontCoreText.CTFontCopyFullName(a) == CoreText.CTFontCopyFullName(b) as String, "\(n)")
            #expect(FontCoreText.CTFontCopyFamilyName(a) == CoreText.CTFontCopyFamilyName(b) as String, "\(n)")
            #expect(FontCoreText.CTFontCopyName(a, FontCoreText.kCTFontSubFamilyNameKey) == CoreText.CTFontCopyName(b, CoreText.kCTFontStyleNameKey) as String?, "\(n)")
            let w = (CoreText.CTFontCopyTraits(b) as NSDictionary)[CoreText.kCTFontWeightTrait] as! Double
            // Skia's axes are older than any rule for them.
            #expect(n.hasPrefix("Skia") || abs((FontCoreText.CTFontCopyTraits(a)[FontCoreText.kCTFontWeightTrait] as! Double) - w) < 0.02, "\(n) \(w)")
            #expect(abs(FontCoreText.CTFontGetAscent(a) - CoreText.CTFontGetAscent(b)) < 0.01 && abs(FontCoreText.CTFontGetDescent(a) - CoreText.CTFontGetDescent(b)) < 0.01, "\(n)")
        }
        let ours = Set(FontCoreText.CTFontManagerCopyAvailablePostScriptNames()), missing = (CoreText.CTFontManagerCopyAvailablePostScriptNames() as! [String]).filter { !ours.contains($0) }.filter {
            // One has nothing but pictures of another time, and some are only there for whoever asks for them by name.
            let file = CoreText.CTFontCopyAttribute(theirs($0), CoreText.kCTFontURLAttribute) as? NSURL
            return $0 != "GB18030Bitmap" && file?.path?.contains("/AssetsV2/") != true
        }
        #expect(missing.isEmpty)
    }

    @Test func `places between the names`() {
        for (n, tag, v) in [("PingFangSC-Regular", 0x7767_6874, 450.0), ("PingFangSC-Regular", 0x7767_6874, 600), ("PingFangSC-Regular", 0x7767_6874, 500), ("Skia-Regular", 0x7767_6874, 2)] {
            let a = FontCoreText.CTFontDescriptorCreateWithAttributes([FontCoreText.kCTFontNameAttribute: n, FontCoreText.kCTFontVariationAttribute: [tag: v]])
            let b = CoreText.CTFontDescriptorCreateWithAttributes([CoreText.kCTFontNameAttribute: n, CoreText.kCTFontVariationAttribute: [tag: v]] as NSDictionary)
            let f = FontCoreText.CTFontCreateWithFontDescriptor(a, 16), g = CoreText.CTFontCreateWithFontDescriptor(b, 16, nil)
            #expect(name(f) == name(g))
            #expect(FontCoreText.CTFontCopyFullName(f) == CoreText.CTFontCopyFullName(g) as String)
        }
    }

    @Test func `each region gets its own characters`() {
        for base in ["Helvetica", "Times New Roman", "Menlo-Regular"] {
            let a = FontCoreText.CTFontCreateWithName(base, 16), b = theirs(base)
            for text in ["汉", "漢", "，", "한", "か"] {
                for language in ["zh-Hans", "zh-Hant", "zh-HK", "zh-MO", "ja", "ko", "en"] {
                    // Where the letters have serifs, Core Text takes kana from the Chinese font too.
                    if base.hasPrefix("Times"), text == "か" { continue }
                    let f = FontCoreText.CTFontCreateForStringWithLanguage(a, text, FontCoreText.CFRange(location: 0, length: 1), language)
                    let g = CoreText.CTFontCreateForStringWithLanguage(b, text as NSString, CoreFoundation.CFRange(location: 0, length: 1), language as NSString)
                    #expect(name(f) == name(g), "\(base) \(text) \(language)")
                }
            }
        }
    }

    @Test func `the same shapes and widths`() {
        for n in ["PingFangSC-Regular", "PingFangTC-Semibold", "PingFangHK-Ultralight"] {
            let a = FontCoreText.CTFontCreateWithName(n, 100), b = theirs(n, 100), text = Array("汉漢字體国國骨龍鬱，。Ag".utf16)
            var x = [CG.CGGlyph](repeating: 0, count: text.count), y = x, wide = [CG.CGSize](), wider = [CoreGraphics.CGSize](repeating: .zero, count: text.count)
            FontCoreText.CTFontGetGlyphsForCharacters(a, text, &x, text.count)
            _ = unsafe CoreText.CTFontGetGlyphsForCharacters(b, text, &y, text.count)
            #expect(x == y)
            _ = FontCoreText.CTFontGetAdvancesForGlyphs(a, .horizontal, x, &wide, x.count)
            _ = unsafe CoreText.CTFontGetAdvancesForGlyphs(b, .horizontal, y, &wider, y.count)
            for i in x.indices {
                let p = FontCoreText.CTFontCreatePathForGlyph(a, x[i])?.boundingBoxOfPath, q = CoreText.CTFontCreatePathForGlyph(b, y[i], nil)?.boundingBoxOfPath
                #expect(abs(Double(wide[i].width) - Double(wider[i].width)) < 0.06, "\(n) \(i)")
                #expect(p != nil && q != nil)
                guard let p, let q else { continue }
                #expect(abs(Double(p.minX) - q.minX) < 0.1 && abs(Double(p.maxX) - q.maxX) < 0.1 && abs(Double(p.minY) - q.minY) < 0.1 && abs(Double(p.maxY) - q.maxY) < 0.1, "\(n) \(i) \(p) \(q)")
            }
        }
    }

    @Test func `weights of the interface are where the font has them`() {
        let size = 13.0
        for (weight, wanted) in [(-0.8, ".SFNS-Ultralight"), (-0.4, ".SFNS-Light"), (0, ".SFNS-Regular"), (0.23, ".SFNS-Medium"), (0.3, ".SFNS-Semibold"), (0.4, ".SFNS-Bold"), (0.56, ".SFNS-Heavy"), (0.62, ".SFNS-Black")] {
            let d = FontCoreText.CTFontDescriptorCreateForUIType(.system, size, nil)!
            let styled = FontCoreText.CTFontDescriptorCreateCopyWithAttributes(d, [FontCoreText.kCTFontTraitsAttribute: [FontCoreText.kCTFontWeightTrait: weight]])
            let f = FontCoreText.CTFontCreateWithFontDescriptor(styled, 0)
            #expect(name(f) == wanted)
            #expect(abs((FontCoreText.CTFontCopyTraits(f)[FontCoreText.kCTFontWeightTrait] as? Double ?? 9) - weight) < 0.01)
        }
    }

    @Test func `lines of the interface stay as high as they are`() {
        let texts = [("汉", ["zh-Hans", "zh-Hant", "zh-HK", "zh-MO", "ja", "en"]), ("漢", ["zh-Hans", "zh-Hant", "ja"]), ("か", ["zh-Hans", "zh-Hant", "ja", "ko"]), ("한", ["ko", "zh-Hans"]), ("。", ["zh-Hans", "ja"]), ("ع", ["ar", "fa", "ur"]),
                     ("ש", ["he"]), ("ก", ["th"]), ("क", ["hi"]), ("ক", ["bn"]), ("க", ["ta"]), ("త", ["te"]), ("ક", ["gu"]), ("ਕ", ["pa"]), ("ಕ", ["kn"]), ("ക", ["ml"]), ("କ", ["or"]), ("ա", ["hy"]), ("ა", ["ka"])]
        for size in [13.0, 24] {
            for weight in [-0.4, 0, 0.23, 0.4, 0.56] {
                let a = FontCoreText.CTFontDescriptorCreateCopyWithAttributes(FontCoreText.CTFontDescriptorCreateForUIType(.system, size, nil)!, [FontCoreText.kCTFontTraitsAttribute: [FontCoreText.kCTFontWeightTrait: weight]])
                let b = CoreText.CTFontDescriptorCreateCopyWithAttributes(CoreText.CTFontCopyFontDescriptor(CoreText.CTFontCreateUIFontForLanguage(.system, size, nil)!), [CoreText.kCTFontTraitsAttribute: [CoreText.kCTFontWeightTrait: weight]] as NSDictionary)
                let f = FontCoreText.CTFontCreateWithFontDescriptor(a, 0), g = CoreText.CTFontCreateWithFontDescriptor(b, size, nil)
                #expect(name(f) == name(g))
                for (text, languages) in texts {
                    for language in languages {
                        let x = FontCoreText.CTFontCreateForStringWithLanguage(f, text, FontCoreText.CFRange(location: 0, length: 1), language)
                        let y = CoreText.CTFontCreateForStringWithLanguage(g, text as NSString, CoreFoundation.CFRange(location: 0, length: 1), language as NSString)
                        // Apple takes PingFang for simplified letters in Japanese where Hiragino hasn't the weight, and doesn't know that Thonburi has an axis for it.
                        let isOther = language == "ja" && text == "汉" && [-0.4, 0.23].contains(weight) || language == "th" && weight == 0.23
                        #expect(name(x) == name(y) || isOther, "\(text) \(language) \(size) \(weight): \(name(x)), not \(name(y))")
                        #expect(abs(FontCoreText.CTFontGetAscent(x) - CoreText.CTFontGetAscent(y)) < 0.02 && abs(FontCoreText.CTFontGetDescent(x) - CoreText.CTFontGetDescent(y)) < 0.02, "\(text) \(language) \(size) \(weight)")
                    }
                }
            }
        }
    }

    /// Whoever asks for a bold font by its name gets bold characters from others as well.
    @Test func `fonts that help out are as heavy`() {
        for n in ["Helvetica-Bold", "Helvetica-Light", "Helvetica-Oblique", "HelveticaNeue-Medium", "HelveticaNeue-Thin", "AvenirNext-DemiBoldItalic", "Georgia-Bold", "TimesNewRomanPS-BoldItalicMT", "PingFangSC-Thin", "PingFangTC-Semibold", "PingFangHK-Medium"] {
            let a = FontCoreText.CTFontCreateWithName(n, 16), b = theirs(n)
            for text in ["中", "か", "한", "ש", "س", "न", "ส"] {
                let x = FontCoreText.CTFontCreateForString(a, text, FontCoreText.CFRange(location: 0, length: 1)), y = CoreText.CTFontCreateForString(b, text as NSString, CoreFoundation.CFRange(location: 0, length: 1))
                #expect(name(x) == name(y), "\(n) \(text): \(name(x)), not \(name(y))")
                #expect(x.font.face.shaping.style.slant == 0)
            }
        }
    }

    /// Which font each part of a line is in, and how wide the line is, also for fonts that were made for another size.
    @Test func `lines are as wide as they are`() {
        let texts = ["系统设置 System 简体中文 123，骨直角「门」", "a 中文 中文 b", "夜來風雨聲，花落知多少。", "日本語のかな と 漢字 한국어 中文", "a سلام سلام b", "a नमस्ते नमस्ते b", "a สวัสดี สวัสดี b", "a שלום שלום b", "a 한국 한국 b"]
        for n in [nil, "Helvetica", "PingFangSC-Regular", "PingFangTC-Semibold", "PingFangHK-Ultralight", "PingFang SC", "AvenirNext-Regular"] as [String?] {
            for (start, size) in [(11, 11), (13, 13), (20, 20), (30, 30), (44, 44), (13, 30), (30, 13)] as [(Double, Double)] {
                var a = n.map { FontCoreText.CTFontCreateWithName($0, start) } ?? FontCoreText.CTFontCreateUIFontForLanguage(.system, start, nil)!
                var b = n.map { theirs($0, start) } ?? CoreText.CTFontCreateUIFontForLanguage(.system, start, nil)!
                if start != size { a = FontCoreText.CTFontCreateCopyWithAttributes(a, size, nil, nil); b = CoreText.CTFontCreateCopyWithAttributes(b, size, nil, nil) }
                for text in texts {
                    let x = FontCoreText.CTLineCreateWithAttributedString(FontCoreText.CFAttributedString(string: text, attributes: [FontCoreText.kCTFontAttributeName: a]))
                    let y = CoreText.CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(CoreText.kCTFontAttributeName as String): b]))
                    var fonts: [String] = [], others: [String] = []
                    for r in FontCoreText.CTLineGetGlyphRuns(x) { let f = name(FontCoreText.CTRunGetAttributes(r)[FontCoreText.kCTFontAttributeName] as! Ours); if fonts.last != f { fonts.append(f) } }
                    for r in CoreText.CTLineGetGlyphRuns(y) as! [CoreText.CTRun] { let f = name((CoreText.CTRunGetAttributes(r) as NSDictionary)[CoreText.kCTFontAttributeName] as! Theirs); if others.last != f { others.append(f) } }
                    #expect(fonts == others, "\(n ?? "system") \(start) \(size) \(text): \(fonts), not \(others)")
                    let w = Double(x.line.bounds.width), v = unsafe CoreText.CTLineGetTypographicBounds(y, nil, nil, nil)
                    #expect(abs(w - v) < v * 0.002, "\(n ?? "system") \(start) \(size) \(text): \(w), not \(v)")
                }
            }
        }
    }

    @Test func `the cache knows as much`() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: file) }
        let folders = [(pingFang as NSString).deletingLastPathComponent], fresh = SystemFonts(folders: folders, cacheFile: file), again = SystemFonts(folders: folders, cacheFile: file)
        #expect(fresh.library.fonts.count == 32 && again.library.fonts.count == 32)
        for (a, b) in zip(fresh.library.fonts, again.library.fonts) { #expect(a.instances == b.instances && a.weights == b.weights && a.postScriptName == b.postScriptName) }
        #expect(again.library.named("PingFangSC-Light")?.instance?.axes == [FontAxisSetting(tag: .wght, value: 300)])
    }
}
#endif
