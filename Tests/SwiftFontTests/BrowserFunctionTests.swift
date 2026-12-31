// The functions that aren't in Core Text's headers but that WebKit is built on, next to the real ones.

#if canImport(CoreText)
import CG
import CoreGraphics
import CoreText
import FontCore
@testable import FontCoreText
import FontShaper
import FontSystem
import FontText
import Foundation
import Testing

private typealias CGFloat = Double
private typealias CGSize = CoreGraphics.CGSize
private typealias CGPoint = CoreGraphics.CGPoint
private typealias CGGlyph = CG.CGGlyph
private typealias CFString = CoreFoundation.CFString
private typealias CFDictionary = CoreFoundation.CFDictionary
private typealias CFData = CoreFoundation.CFData
private typealias CFRange = CoreFoundation.CFRange
private typealias Font = CoreText.CTFont
private typealias Descriptor = CoreText.CTFontDescriptor
private typealias Ours = FontCoreText.CTFont

/// A function of Core Text by its name, since no header has it.
private func real<T>(_ name: String, _: T.Type) -> T {
    let at = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)
    return unsafe unsafeBitCast(at!, to: T.self)
}
private func theirFont(_ n: String, _ s: CGFloat) -> Font { CoreText.CTFontCreateWithName(n as NSString, s, nil) }
private func near(_ a: some BinaryFloatingPoint, _ b: some BinaryFloatingPoint, _ slack: Double = 0.02) -> Bool { abs(Double(a) - Double(b)) <= slack }
private func name(_ f: Font) -> String { CoreText.CTFontCopyPostScriptName(f) as String }
private func name(_ f: Ours) -> String { FontCoreText.CTFontCopyPostScriptName(f) }
/// Core Text has names for places on a font's axes. We say how heavy the font is instead.
private func look(_ f: Font) -> String {
    let parts = name(f).split(separator: "-"), names = ["Ultralight": -0.8, "Thin": -0.6, "Light": -0.4, "Regular": 0, "Medium": 0.23, "Semibold": 0.3, "Bold": 0.4, "Heavy": 0.56, "Black": 0.62]
    let w = (parts.count > 1 ? names[String(parts[1])] : nil) ?? ((CoreText.CTFontCopyTraits(f) as NSDictionary)["NSCTFontWeightTrait"] as? NSNumber)?.doubleValue ?? 0
    return "\(parts[0]) \((w * 100).rounded()) \(CoreText.CTFontGetSymbolicTraits(f).contains(.traitItalic))"
}
private func look(_ f: Ours) -> String {
    let w = FontCoreText.CTFontCopyTraits(f)[FontCoreText.kCTFontWeightTrait] as? Double ?? 0
    return "\(name(f).split(separator: "-")[0]) \((w * 100).rounded()) \(FontCoreText.CTFontGetSymbolicTraits(f).contains(.italic))"
}

@Suite struct BrowserFunctionTests {
    // MARK: - The interface

    @Test func interfaceFonts() {
        typealias Create = @convention(c) (UInt32, CoreGraphics.CGFloat, CFString?) -> Unmanaged<Descriptor>?
        typealias Is = @convention(c) (AnyObject) -> Bool
        let create = unsafe real("CTFontDescriptorCreateForUIType", Create.self), isUI = real("CTFontDescriptorIsSystemUIFont", Is.self), isUIFont = real("CTFontIsSystemUIFont", Is.self)
        for type in FontCoreText.CTFontUIFontType.allCases where type != .none {
            for size in [0, 17] as [CGFloat] {
                let a = FontCoreText.CTFontDescriptorCreateForUIType(type, size, nil)!, b = unsafe create(type.rawValue, size, nil)!.takeRetainedValue()
                let f = FontCoreText.CTFontCreateWithFontDescriptor(a, 0), g = CoreText.CTFontCreateWithFontDescriptor(b, 0, nil)
                #expect(FontCoreText.CTFontDescriptorIsSystemUIFont(a) == isUI(b), "\(type)")
                #expect(FontCoreText.CTFontIsSystemUIFont(f) == isUIFont(g), "\(type)")
                // It has only one size for titles of windows, and a font of its own for its keyboard.
                if type == .windowTitle && size != 0 || type == .menuItemCmdKey { continue }
                #expect(near(FontCoreText.CTFontGetSize(f), CoreText.CTFontGetSize(g)), "\(type)")
                #expect(look(f) == look(g), "\(type)")
                #expect(FontCoreText.CTFontDescriptorCopyAttributes(a)[FontCoreText.kCTFontNameAttribute] as? String == CoreText.CTFontDescriptorCopyAttribute(b, CoreText.kCTFontNameAttribute) as? String, "\(type)")
            }
        }
        #expect(FontCoreText.CTFontDescriptorCreateForUIType(.none, 0, nil) == nil)
        let japanese = FontCoreText.CTFontDescriptorCreateForUIType(.system, 0, "ja")!
        #expect(FontCoreText.CTFontDescriptorCopyAttribute(japanese, FontCoreText.kCTFontDescriptorLanguageAttribute) as? String == "ja")
        // Its language decides which of the look-alikes of Japan and China are used.
        let fonts = [FontCoreText.CTFontCreateWithFontDescriptor(japanese, 20), FontCoreText.CTFontCreateUIFontForLanguage(.system, 20, "zh-Hans")!].map { FontCoreText.CTFontCreateForString($0, "直", .init(length: 1)) }
        #expect(name(fonts[0]) != name(fonts[1]))
    }

    static let styles = ["Body", "Headline", "Subhead", "Footnote", "Caption1", "Caption2", "Title0", "Title1", "Title2", "Title3", "Title4", "ShortHeadline", "ShortBody", "ShortSubhead", "ShortFootnote",
                         "ShortCaption1", "TallBody"].map { "UICTFontTextStyle" + $0 }
    static let categories = ["XS", "S", "M", "L", "XL", "XXL", "XXXL", "AccessibilityM", "AccessibilityL", "AccessibilityXL", "AccessibilityXXL", "AccessibilityXXXL"].map { "UICTContentSizeCategory" + $0 }

    @Test func textStyles() {
        typealias Size = @convention(c) (CFString, CFString?, UInt32, UnsafeMutablePointer<CoreGraphics.CGFloat>?, UnsafeMutablePointer<CoreGraphics.CGFloat>?) -> CoreGraphics.CGFloat
        let size = unsafe real("CTFontDescriptorGetTextStyleSize", Size.self)
        for platform in [.default, .phone, .watch, .tv, .mac, .macTouchBar, .vision, .visionLegacy] as [CTFontTextStylePlatform] {
            for style in Self.styles + ["Nothing"] {
                for category in [nil, "Nothing"] + Self.categories {
                    var w = CGFloat(-9), l = CGFloat(-9), v = CoreGraphics.CGFloat(-9), m = CoreGraphics.CGFloat(-9)
                    let s = CTFontDescriptorGetTextStyleSize(style, category, platform, &w, &l), t = unsafe size(style as CFString, category as CFString?, platform.rawValue, &v, &m)
                    #expect(near(s, t) && near(w, v) && near(l, m), "\(style) \(category ?? "") \(platform): \(s) \(w) \(l), not \(t) \(v) \(m)")
                }
            }
        }
        typealias Create = @convention(c) (CFString, CFString?, CFDictionary?) -> Unmanaged<Descriptor>
        let create = unsafe real("CTFontDescriptorCreateWithTextStyleAndAttributes", Create.self)
        for style in Self.styles + ["CTFontEmphasizedUsage", "Nothing"] {
            for more in [[:], ["NSFontSizeAttribute": 31], ["NSCTFontTextStylePlatformAttribute": 0], ["NSCTFontTraitsAttribute": 0], ["NSCTFontTraitsAttribute": ["NSCTFontWeightTrait": 0.56]]] as [[String: Any]] {
                let changesWeight = more["NSCTFontTraitsAttribute"] is [String: Any]
                // Where there is no such style, Core Text doesn't listen to anything else either.
                if style == "Nothing", !more.isEmpty { continue }
                let a = CTFontDescriptorCreateWithTextStyleAndAttributes(style, Self.categories[5], more)
                let b = unsafe create(style as CFString, Self.categories[5] as CFString, more as CFDictionary).takeRetainedValue()
                let f = FontCoreText.CTFontCreateWithFontDescriptor(a, 0), g = CoreText.CTFontCreateWithFontDescriptor(b, 0, nil)
                #expect(look(f) == look(g) && near(FontCoreText.CTFontGetSize(f), CoreText.CTFontGetSize(g)), "\(style) \(more): \(look(f)) \(FontCoreText.CTFontGetSize(f)), not \(look(g)) \(CoreText.CTFontGetSize(g))")
                // Ours say what they have become, theirs what they were.
                if style != "CTFontEmphasizedUsage" || !changesWeight { #expect(FontCoreText.CTFontDescriptorCopyAttributes(a)["NSCTFontUIUsageAttribute"] as? String == (CoreText.CTFontDescriptorCopyAttributes(b) as NSDictionary)["NSCTFontUIUsageAttribute"] as? String) }
                // What it says about itself leads back to it.
                #expect(FontCoreText.CTFontDescriptorCreateWithAttributes(FontCoreText.CTFontDescriptorCopyAttributes(a)) == a, "\(style) \(more)")
            }
        }
        typealias Bold = @convention(c) (CoreGraphics.CGFloat) -> CoreGraphics.CGFloat
        let bold = real("CTFontGetAccessibilityBoldWeightOfWeight", Bold.self)
        for i in -100...100 { let w = Double(i) / 100; #expect(near(CTFontGetAccessibilityBoldWeightOfWeight(w), bold(w), 0.001), "\(w)") }
    }

    @Test func `interface fonts in other styles`() {
        typealias Is = @convention(c) (AnyObject) -> Bool
        typealias Copy = @convention(c) (Font) -> Unmanaged<Font>?
        typealias Traits = @convention(c) (Font) -> UInt32
        let isUI = real("CTFontIsSystemUIFont", Is.self), physical = unsafe real("CTFontCopyPhysicalFont", Copy.self), traits = real("CTFontGetPhysicalSymbolicTraits", Traits.self)
        let a = FontCoreText.CTFontCreateUIFontForLanguage(.system, 13, nil)!, b = CoreText.CTFontCreateUIFontForLanguage(.system, 13, nil)!
        // The bold font of the system and its emphasized one are the same.
        func kind(_ type: UInt32) -> UInt32 { type == 107 ? 3 : type }
        func check(_ x: Ours?, _ y: Font?, _ what: String) {
            guard let x, let y else { #expect(x == nil && y == nil, "\(what)"); return }
            #expect(look(x) == look(y), "\(what)"); #expect(CTFontIsSystemUIFont(x) == isUI(y), "\(what)")
            #expect(kind(FontCoreText.CTFontGetUIFontType(x).rawValue) == kind(CoreText.CTFontGetUIFontType(y).rawValue), "\(what)")
        }
        for (what, more) in [("bold", ["NSCTFontTraitsAttribute": ["NSCTFontWeightTrait": 0.4]]), ("light", ["NSCTFontTraitsAttribute": ["NSCTFontWeightTrait": -0.4]]), ("italic", ["NSCTFontTraitsAttribute": ["NSCTFontSymbolicTrait": 1]]),
                             ("feature", ["NSCTFontFeatureSettingsAttribute": [["CTFeatureTypeIdentifier": 6, "CTFeatureSelectorIdentifier": 0]]])] as [(String, [String: Any])] {
            let d = FontCoreText.CTFontDescriptorCreateWithAttributes(more), e = CoreText.CTFontDescriptorCreateWithAttributes(more as CFDictionary)
            check(FontCoreText.CTFontCreateCopyWithAttributes(a, 0, nil, d), CoreText.CTFontCreateCopyWithAttributes(b, 0, nil, e), what)
            // Fonts that were asked for by name stay the same.
            check(FontCoreText.CTFontCreateCopyWithAttributes(FontCoreText.CTFontCreateWithName("Georgia", 12), 0, nil, d), CoreText.CTFontCreateCopyWithAttributes(theirFont("Georgia", 12), 0, nil, e), "Georgia " + what)
            let f = FontCoreText.CTFontDescriptorCreateCopyWithAttributes(FontCoreText.CTFontCopyFontDescriptor(a), more)
            check(FontCoreText.CTFontCreateWithFontDescriptor(f, 0), CoreText.CTFontCreateWithFontDescriptor(CoreText.CTFontDescriptorCreateCopyWithAttributes(CoreText.CTFontCopyFontDescriptor(b), more as CFDictionary), 0, nil), what)
        }
        check(FontCoreText.CTFontCreateCopyWithSymbolicTraits(a, 0, nil, .bold, .bold), CoreText.CTFontCreateCopyWithSymbolicTraits(b, 0, nil, .boldTrait, .boldTrait), "bold trait")
        check(FontCoreText.CTFontCreateCopyWithAttributes(a, 30, nil, nil), CoreText.CTFontCreateCopyWithAttributes(b, 30, nil, nil), "larger")
        check(FontCoreText.CTFontCreateWithName(".AppleSystemUIFontBold", 12), theirFont(".AppleSystemUIFontBold", 12), "by name")
        check(FontCoreText.CTFontCreateWithFontDescriptor(FontCoreText.CTFontCopyFontDescriptor(a), 0), b, "from its descriptor")
        check(CTFontCopyPhysicalFont(a), unsafe physical(b)?.takeRetainedValue(), "physical")
        check(CTFontCopyPhysicalFont(FontCoreText.CTFontCreateWithName("Georgia", 12)), unsafe physical(theirFont("Georgia", 12))?.takeRetainedValue(), "Georgia, physical")
        let shapes: UInt32 = 0x3 | 1 << 5 | 1 << 6 | 1 << 10
        for n in ["Georgia", "Georgia-BoldItalic", "Menlo-Regular", "HelveticaNeue-CondensedBold"] {
            #expect(CTFontGetPhysicalSymbolicTraits(FontCoreText.CTFontCreateWithName(n, 12)).rawValue & shapes == traits(theirFont(n, 12)) & shapes, "\(n)")
        }
        let designed = FontCoreText.CTFontDescriptorCreateCopyWithAttributes(FontCoreText.CTFontCopyFontDescriptor(a), ["NSCTFontTraitsAttribute": [kCTFontUIFontDesignTrait: kCTFontUIFontDesignSerif]])
        #expect(name(FontCoreText.CTFontCreateWithFontDescriptor(designed, 0)).hasPrefix(".NewYork"))
    }

    // MARK: - Descriptors

    @Test func families() {
        typealias Create = @convention(c) (CFString, CFString?) -> Unmanaged<Descriptor>?
        let create = unsafe real("CTFontDescriptorCreateForCSSFamily", Create.self)
        for family in ["serif", "sans-serif", "cursive", "fantasy", "monospace", "ui-serif", "system-ui", "math", "Georgia", "Serif", ""] {
            for language in [nil, "en", "ja", "zh-Hans", "zh-Hant", "zh-HK", "zh", "zh-TW", "ko", "ar", "th", "ru", "fa", "ur", "hi", "he", "de"] {
                let a = CTFontDescriptorCreateForCSSFamily(family, language), b = unsafe create(family as CFString, language as CFString?)?.takeRetainedValue()
                #expect((a == nil) == (b == nil), "\(family) \(language ?? "")")
                guard let a, let b, family != "system-ui" else { continue }
                // Two families that only Apple's own programs may name.
                if family == "serif" && language == nil || family == "serif" && ["en", "de", "ru", "he"].contains(language) || ["cursive", "fantasy"].contains(family) && language == "he" { continue }
                // Not among the folders that fonts are looked for in, and too large to keep in memory.
                if family == "sans-serif", language?.hasPrefix("zh") == true { continue }
                if family == "ui-serif", ["ar", "th", "fa", "ur", "hi", "he"].contains(language) { continue }
                let x = FontCoreText.CTFontDescriptorCopyAttribute(a, FontCoreText.kCTFontFamilyNameAttribute) as? String, y = CoreText.CTFontDescriptorCopyAttribute(b, CoreText.kCTFontFamilyNameAttribute) as? String
                #expect(x == y, "\(family) \(language ?? "")")
                #expect(name(FontCoreText.CTFontCreateWithFontDescriptor(a, 0)) == name(CoreText.CTFontCreateWithFontDescriptor(b, 0, nil)), "\(family) \(language ?? "")")
            }
        }
        #expect(CTFontIsSystemUIFont(FontCoreText.CTFontCreateWithFontDescriptor(CTFontDescriptorCreateForCSSFamily("system-ui", nil)!, 0)))
        #expect(name(FontCoreText.CTFontCreateWithFontDescriptor(CTFontDescriptorCreateForCSSFamily("serif", nil)!, 0)) == "Times-Roman")
    }

    @Test func options() {
        let a: [String: Any] = ["NSFontNameAttribute": "Georgia", "NSFontSizeAttribute": 14]
        for o in [[], .systemUIFont, .preferAppleSystemFont, [.systemUIFont, .preferAppleSystemFont]] as [CTFontDescriptorOptions] {
            let d = CTFontDescriptorCreateWithAttributesAndOptions(a, o)
            #expect(CTFontDescriptorGetOptions(d) == o)
            #expect(CTFontDescriptorGetOptions(FontCoreText.CTFontDescriptorCreateCopyWithAttributes(d, ["NSFontSizeAttribute": 15])) == o)
            #expect(name(FontCoreText.CTFontCreateWithFontDescriptor(d, 0)) == "Georgia")
            #expect(!CTFontDescriptorIsSystemUIFont(d))
        }
        #expect(CTFontDescriptorGetOptions(FontCoreText.CTFontDescriptorCreateForUIType(.system, 0, nil)!).contains(.preferAppleSystemFont))
    }

    @Test func `last resort`() throws {
        let f = FontCoreText.CTFontCreateWithFontDescriptor(CTFontDescriptorCreateLastResort(), 20)
        #expect(name(f) == "LastResort")
        // The one that is made here, for machines without Apple's.
        let own = FontCoreText.CTFontCreateWithFontDescriptor(FontCoreText.CTFontDescriptor(lastResort), 20)
        #expect(name(own) == "LastResort" && FontCoreText.CTFontCopyFamilyName(own) == "LastResort")
        var glyphs: [CGGlyph] = []
        FontCoreText.CTFontGetGlyphsForCharacters(own, Array("aß漢😀\u{10FFFF}".utf16), &glyphs, 7)
        #expect(glyphs == [1, 1, 1, 1, 0, 1, 0])
        let outline = FontCoreText.CTFontCreatePathForGlyph(own, 1), path = try #require(outline).boundingBox
        #expect(near(path.minX, 1.2) && near(path.maxX, 12.8) && near(path.minY, 0) && near(path.maxY, 15))
        // Core Text can read it too.
        let data = own.font.file.data, theirs = CoreText.CTFontManagerCreateFontDescriptorFromData(Data(data) as CFData)
        #expect(theirs.map { name(CoreText.CTFontCreateWithFontDescriptor($0, 0, nil)) } == "LastResort")
    }

    // MARK: - Web fonts

    @Test func `web fonts`() throws {
        let data = Array(try Data(contentsOf: Foundation.URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Zapfino.ttf"))), before = FontCoreText.CTFontManagerCopyAvailableFontURLs().count
        let d = try #require(CTFontManagerCreateMemorySafeFontDescriptorFromData(data)), f = FontCoreText.CTFontCreateWithFontDescriptor(d, 30)
        #expect(name(f) == "Zapfino" && FontCoreText.CTFontGetSize(f) == 30)
        #expect(CTFontManagerCreateMemorySafeFontDescriptorFromData(Array(data[..<200])) == nil && CTFontManagerCreateMemorySafeFontDescriptorFromData([1, 2, 3]) == nil)
        // It is this one, not the installed one of the same name, and stays it.
        let copy = FontCoreText.CTFontCreateWithFontDescriptor(FontCoreText.CTFontCopyFontDescriptor(f), 0), installed = FontCoreText.CTFontCreateWithName("Zapfino", 30)
        #expect(copy.font.face.shaping.face === f.font.face.shaping.face && installed.font.face.shaping.face !== f.font.face.shaping.face)
        #expect(FontCoreText.CTFontDescriptorCopyAttribute(d, FontCoreText.kCTFontURLAttribute) == nil)
        // Nobody else gets to see it.
        #expect(FontCoreText.CTFontManagerCopyAvailableFontURLs().count == before)
        let collection = Array(try Data(contentsOf: Foundation.URL(fileURLWithPath: "/System/Library/Fonts/HelveticaNeue.ttc")))
        #expect(name(FontCoreText.CTFontCreateWithFontDescriptor(CTFontManagerCreateMemorySafeFontDescriptorFromData(collection)!, 0)) == "HelveticaNeue")
        // Somewhere on its axes, and in a style that it doesn't have.
        let skia = Array(try Data(contentsOf: Foundation.URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Skia.ttf"))), s = CTFontManagerCreateMemorySafeFontDescriptorFromData(skia)!
        let wide = FontCoreText.CTFontCreateWithFontDescriptor(FontCoreText.CTFontDescriptorCreateCopyWithVariation(s, Tag.wght.rawValue, 3), 20), plain = FontCoreText.CTFontCreateWithFontDescriptor(s, 20)
        #expect(FontCoreText.CTFontGetAdvancesForGlyphs(wide, .horizontal, [40], nil, 1) > FontCoreText.CTFontGetAdvancesForGlyphs(plain, .horizontal, [40], nil, 1))
        #expect(!CTFontManagerEnableAllUserFonts(true), "Nothing has been installed since the last look.")
    }

    @Test func `what files fonts came from`() throws {
        for n in ["Georgia", "HelveticaNeue-Bold", "TimesNewRomanPSMT"] {
            let a = FontCoreText.CTFontCopyAttribute(FontCoreText.CTFontCreateWithName(n, 12), kCTFontReferenceURLAttribute) as? FontCoreText.URL
            let b = CoreText.CTFontCopyAttribute(theirFont(n, 12), "NSCTFontReferenceURLAttribute" as CFString) as? Foundation.URL
            #expect(a?.absoluteString == b?.absoluteString)
            #expect(a.flatMap { FontCoreText.URL(string: $0.absoluteString) } == a)
            #expect(FontCoreText.CTFontCopyAttribute(FontCoreText.CTFontCreateWithName(n, 12), kCTFontUserInstalledAttribute) as? Bool == false)
        }
        #expect(FontCoreText.URL(string: "http://a/b") == nil && FontCoreText.URL(string: "file:///a%2") == nil && FontCoreText.URL(string: "file:///a%20b")?.path == "/a b")
    }

    // MARK: - Fonts for characters

    @Test func `fonts for characters`() {
        typealias Create = @convention(c) (Font, UnsafePointer<UInt16>, CFIndex, CFString?, UnsafeMutablePointer<CFIndex>?) -> Unmanaged<Font>?
        typealias CreateWith = @convention(c) (Font, UnsafePointer<UInt16>, CFIndex, CFString?, UInt, UnsafeMutablePointer<CFIndex>?) -> Unmanaged<Font>?
        let create = unsafe real("CTFontCreateForCharactersWithLanguage", Create.self), createWith = unsafe real("CTFontCreateForCharactersWithLanguageAndOption", CreateWith.self)
        let a = FontCoreText.CTFontCreateWithName("Georgia", 20), b = theirFont("Georgia", 20)
        for (text, language) in [("abc", nil), ("", nil), ("漢字", nil), ("漢字a", "ja"), ("漢字a", "zh-Hant"), ("漢ひ", "ja"), ("한글", nil), ("😀👨‍👩‍👧a", nil), ("1️⃣", nil), ("❤️", nil), ("שלום", nil), ("ไทย", nil), ("e\u{301}", nil),
                                 ("\u{10FFFF}", nil), ("\u{E123}", nil), ("🇩🇪x", nil), ("한a", "ko")] as [(String, String?)] {
            let units = Array(text.utf16)
            var n = -1, m = -1
            let x = CTFontCreateForCharactersWithLanguage(a, units, units.count, language, &n), y = unsafe create(b, units, units.count, language as CFString?, &m)?.takeRetainedValue()
            #expect(x.map(name) == y.map(name) && n == m, "\(text) \(language ?? ""): \(x.map(name) ?? "nil") \(n), not \(y.map(name) ?? "nil") \(m)")
            for option in [[], .system] as [CTFontFallbackOption] {
                let x = CTFontCreateForCharactersWithLanguageAndOption(a, units, units.count, language, option, &n)
                let y = unsafe createWith(b, units, units.count, language as CFString?, option.rawValue, &m)?.takeRetainedValue()
                #expect(x.map(name) == y.map(name) && n == m, "\(text) \(option): \(x.map(name) ?? "nil") \(n), not \(y.map(name) ?? "nil") \(m)")
            }
        }
        #expect(CTFontCreateForCharactersWithLanguage(a, Array("abc".utf16), 3, nil) === a)
        // Described as the font that it is.
        let ui = FontCoreText.CTFontCreateUIFontForLanguage(.system, 13, nil)!
        var n = 0
        let d = CTFontCreatePhysicalFontDescriptorForCharactersWithLanguage(ui, Array("abc漢".utf16), 4, nil, &n)
        #expect(n == 3 && d.map { FontCoreText.CTFontDescriptorCopyAttribute($0, FontCoreText.kCTFontNameAttribute) as? String } == ".SFNS-Regular" && d.map(CTFontDescriptorIsSystemUIFont) == false)
        #expect(CTFontCreatePhysicalFontDescriptorForCharactersWithLanguage(ui, [0xDBFF, 0xDFFF], 2, nil, &n) == nil && n == 0)
    }

    @Test func `fonts that somebody added`() throws {
        // The font that has the character is there twice then.
        let a = FontCoreText.CTFontCreateWithName("Georgia", 20), text = Array("\u{1D300}".utf16)
        let system = CTFontCreateForCharactersWithLanguageAndOption(a, text, 2, nil, .system)
        #expect(system != nil && CTFontCreateForCharactersWithLanguageAndOption(a, text, 2, nil, .userInstalled) == nil)
        let i = SystemFonts.shared.add(try ShapingFace(data: Array(try Data(contentsOf: Foundation.URL(fileURLWithPath: "/System/Library/Fonts/Apple Symbols.ttf")))))
        defer { SystemFonts.shared.remove(i) }
        #expect(CTFontCreateForCharactersWithLanguageAndOption(a, text, 2, nil, .userInstalled) != nil)
        // A font can keep the choice for the text that it is used in.
        let shy = FontCoreText.CTFontCreateCopyWithAttributes(a, 0, nil, FontCoreText.CTFontDescriptorCreateWithAttributes([kCTFontFallbackOptionAttribute: 0]))
        #expect(name(FontCoreText.CTFontCreateForString(shy, "漢", .init(length: 1))) == "Georgia" && name(FontCoreText.CTFontCreateForString(a, "漢", .init(length: 1))) != "Georgia")
        #expect(FontCoreText.CTFontCopyAttribute(shy, kCTFontFallbackOptionAttribute) as? Int == 0)
    }

    // MARK: - Glyphs

    @Test func glyphs() {
        typealias Range = @convention(c) (Font, UnsafeMutablePointer<CGGlyph>, CFRange) -> Bool
        typealias Vertical = @convention(c) (Font, UnsafePointer<UInt16>, UnsafeMutablePointer<CGGlyph>, CFIndex) -> Bool
        typealias Unsummed = @convention(c) (Font, UInt32, UInt32, UnsafePointer<CGGlyph>, UnsafeMutablePointer<CGSize>, CFIndex) -> Void
        let range = unsafe real("CTFontGetGlyphsForCharacterRange", Range.self), vertical = unsafe real("CTFontGetVerticalGlyphsForCharacters", Vertical.self), unsummed = unsafe real("CTFontGetUnsummedAdvancesForGlyphsAndStyle", Unsummed.self)
        for n in ["HiraginoSans-W3", "Helvetica", "Georgia", "AppleColorEmoji", "AppleSDGothicNeo-Regular"] {
            let a = FontCoreText.CTFontCreateWithName(n, 16), b = theirFont(n, 16)
            for r in [0x20..<0x120, 0x3000..<0x3100, 0x1F600..<0x1F640, 0xFF00..<0xFF60] {
                var g = [CGGlyph](repeating: 7, count: r.count), h = g
                #expect(CTFontGetGlyphsForCharacterRange(a, &g, .init(location: r.lowerBound, length: r.count)))
                if unsafe range(b, &h, CFRange(location: r.lowerBound, length: r.count)) { #expect(g == h, "\(n) \(r)") }
            }
            let text = Array("「あ」、。…ーa1(縦)！A🈁〜".utf16)
            var g = [CGGlyph](repeating: 7, count: text.count), h = g
            let x = CTFontGetVerticalGlyphsForCharacters(a, text, &g, text.count), y = unsafe vertical(b, text, &h, text.count)
            #expect(x == y && g == h, "\(n): \(g), not \(h)")
            // Core Text draws Apple's emoji larger than the text around them, up to 26 points.
            for size in n == "AppleColorEmoji" ? [28, 40] : [9, 12, 13, 20, 27.5] {
                let a = FontCoreText.CTFontCreateWithName(n, size), b = theirFont(n, size), g = (n == "AppleColorEmoji" ? 200..<230 : 3..<100).map { CGGlyph($0) }
                var s = [CG.CGSize](repeating: .zero, count: g.count), t = [CGSize](repeating: .zero, count: g.count)
                for o in [1, 2] as [UInt32] {
                    CTFontGetUnsummedAdvancesForGlyphsAndStyle(a, .init(rawValue: o)!, .antialiasing, g, &s, g.count); unsafe unsummed(b, o, 1, g, &t, g.count)
                    let wrong = g.indices.filter { !near(s[$0].width, t[$0].width) }
                    #expect(wrong.isEmpty, "\(n) \(size) \(o): \(wrong.map { "\(g[$0]) \(s[$0].width) \(t[$0].width)" }.prefix(5))")
                }
                if n == "AppleColorEmoji" { continue }
                FontCoreText.CTFontGetVerticalTranslationsForGlyphs(a, g, &s, g.count); unsafe CoreText.CTFontGetVerticalTranslationsForGlyphs(b, g, &t, g.count)
                let wrong = g.indices.filter { !near(s[$0].width, t[$0].width) || !near(s[$0].height, t[$0].height) }
                #expect(wrong.isEmpty, "\(n) \(size): \(wrong.map { "\(g[$0]) \(s[$0]) \(t[$0])" }.prefix(5))")
            }
        }
    }

    @Test func `glyphs of a feature`() {
        typealias Coverage = @convention(c) (Font, CFDictionary) -> Unmanaged<CoreFoundation.CFBitVector>?
        let coverage = unsafe real("CTFontCopyGlyphCoverageForFeature", Coverage.self)
        func apple(_ t: Int, _ s: Int) -> [String: Any] { ["CTFeatureTypeIdentifier": t, "CTFeatureSelectorIdentifier": s] }
        func open(_ t: String, _ v: Int = 1) -> [String: Any] { ["CTFeatureOpenTypeTag": t, "CTFeatureOpenTypeValue": v] }
        for (n, features) in [("HelveticaNeue", [open("liga"), apple(1, 2), open("smcp"), open("zzzz")]), ("HoeflerText-Regular", [open("liga"), apple(1, 2), apple(3, 3)]),
                              ("STIXTwoText", [open("smcp"), apple(37, 1), open("c2sc"), apple(38, 1), open("liga"), apple(1, 2), open("sups"), apple(10, 1), open("frac"), open("smcp", 0)]), ("Menlo-Regular", [open("liga")]),
                              ("Zapfino", [open("liga"), open("sups"), open("frac")])] {
            for f in features {
                let a = CTFontCopyGlyphCoverageForFeature(FontCoreText.CTFontCreateWithName(n, 12), f), b = unsafe coverage(theirFont(n, 12), f as CFDictionary)!.takeRetainedValue()
                #expect(FontCoreText.CFBitVectorGetCount(a) == CoreFoundation.CFBitVectorGetCount(b))
                let x = (0..<FontCoreText.CFBitVectorGetCount(a)).filter { FontCoreText.CFBitVectorGetBitAtIndex(a, $0) == 1 }, y = (0..<CoreFoundation.CFBitVectorGetCount(b)).filter { CoreFoundation.CFBitVectorGetBitAtIndex(b, $0) == 1 }
                #expect(x == y, "\(n) \(f): \(x.count), not \(y.count)")
            }
        }
    }

    @Test func colors() {
        typealias Coverage = @convention(c) (Font) -> Unmanaged<CoreFoundation.CFBitVector>?
        typealias IsComplex = @convention(c) (Font, CGGlyph) -> Bool
        typealias ImageSize = @convention(c) (Font, CGGlyph, CoreGraphics.CGFloat) -> CoreGraphics.CGFloat
        let coverage = unsafe real("CTFontCopyColorGlyphCoverage", Coverage.self), isComplex = real("CTFontHasComplexColorFormatForGlyph", IsComplex.self), imageSize = real("CTFontGetSbixImageSizeForGlyphAndContentsScale", ImageSize.self)
        let isEmoji = real("CTFontIsAppleColorEmoji", (@convention(c) (Font) -> Bool).self)
        var fonts = [(FontCoreText.CTFontCreateWithName("AppleColorEmoji", 16), theirFont("AppleColorEmoji", 16)), (FontCoreText.CTFontCreateWithName("Georgia", 16), theirFont("Georgia", 16))]
        for file in ["Fonts/Subset/TwemojiMozilla.subset.ttf", "Fonts/Subset/BungeeColor-Regular_colr_Windows.ttf", "Fonts/Subset/SampleSVG.ttf"] {
            guard let data = try? Samples.bytes(file), let d = CTFontManagerCreateMemorySafeFontDescriptorFromData(data), let e = CoreText.CTFontManagerCreateFontDescriptorFromData(Data(data) as CFData) else { continue }
            fonts.append((FontCoreText.CTFontCreateWithFontDescriptor(d, 16), CoreText.CTFontCreateWithFontDescriptor(e, 16, nil)))
        }
        for (a, b) in fonts {
            let x = CTFontCopyColorGlyphCoverage(a), y = unsafe coverage(b)?.takeRetainedValue(), n = CoreText.CTFontGetGlyphCount(b)
            #expect((x == nil) == (y == nil), "\(a)")
            if let x, let y { #expect((0..<n).allSatisfy { FontCoreText.CFBitVectorGetBitAtIndex(x, $0) == CoreFoundation.CFBitVectorGetBitAtIndex(y, $0) }, "\(a)") }
            let wrong = (0..<min(n, 1000)).filter { CTFontHasComplexColorFormatForGlyph(a, CGGlyph($0)) != isComplex(b, CGGlyph($0)) }
            #expect(wrong.isEmpty, "\(a) \(wrong.prefix(10))")
            #expect(CTFontIsAppleColorEmoji(a) == isEmoji(b))
        }
        for size in [26, 32, 40, 41, 48, 64, 96, 97, 200] as [CGFloat] {
            for scale in [0, 1, 2, 3] as [CGFloat] {
                let a = CTFontGetSbixImageSizeForGlyphAndContentsScale(FontCoreText.CTFontCreateWithName("AppleColorEmoji", size), 200, scale), b = imageSize(theirFont("AppleColorEmoji", size), 200, scale)
                #expect(near(a, b), "\(size) at \(scale)")
            }
        }
    }

    // MARK: - Shaping

    private struct Shaped { var glyphs: [CGGlyph], advances: [CGFloat], places: [CGPoint], indexes: [CFIndex], changes = 0 }

    private func ours(_ font: Ours, _ text: String, _ options: CTFontShapeOptions, _ first: CGGlyph?) -> Shaped {
        let units = Array(text.utf16), n = units.count
        var g = [CGGlyph](repeating: 0, count: n), a = [CG.CGSize](repeating: .zero, count: n), o = [CG.CGPoint](repeating: .zero, count: n), x = Array(0..<n), changes = 0
        FontCoreText.CTFontGetGlyphsForCharacters(font, units, &g, n)
        if let first { g[0] = first }
        FontCoreText.CTFontGetAdvancesForGlyphs(font, .horizontal, g, &a, n)
        #expect(CTFontShapeGlyphs(font, &g, &a, &o, &x, units, n, options, nil) { changes += $0.length } == .zero)
        #expect(g.count == n + changes && a.count == g.count && o.count == g.count && x.count == g.count, "\(text): \(changes)")
        return Shaped(glyphs: g, advances: a.map(\.width), places: places(a.map { CGSize(width: $0.width, height: $0.height) }, o.map { CGPoint(x: $0.x, y: $0.y) }), indexes: x)
    }
    private func theirs(_ font: Font, _ text: String, _ options: CTFontShapeOptions, _ first: CGGlyph?) -> Shaped {
        typealias Change = @convention(block) (CFRange, UnsafeMutablePointer<UnsafeMutablePointer<CGGlyph>>, UnsafeMutablePointer<UnsafeMutablePointer<CGSize>>,
                                               UnsafeMutablePointer<UnsafeMutablePointer<CGPoint>>, UnsafeMutablePointer<UnsafeMutablePointer<CFIndex>>) -> Void
        typealias Shape = @convention(c) (Font, UnsafeMutablePointer<CGGlyph>, UnsafeMutablePointer<CGSize>, UnsafeMutablePointer<CGPoint>, UnsafeMutablePointer<CFIndex>, UnsafePointer<UInt16>, CFIndex, UInt, CFString?, Change) -> CGSize
        let units = Array(text.utf16), n = units.count, room = n + 64
        var count = n
        let g = UnsafeMutablePointer<CGGlyph>.allocate(capacity: room), a = UnsafeMutablePointer<CGSize>.allocate(capacity: room)
        let o = UnsafeMutablePointer<CGPoint>.allocate(capacity: room), x = UnsafeMutablePointer<CFIndex>.allocate(capacity: room)
        defer { unsafe g.deallocate(); unsafe a.deallocate(); unsafe o.deallocate(); unsafe x.deallocate() }
        unsafe g.initialize(repeating: 0, count: room); unsafe a.initialize(repeating: .zero, count: room); unsafe o.initialize(repeating: .zero, count: room); unsafe x.initialize(repeating: 0, count: room)
        for i in 0..<n { unsafe x[i] = i }
        _ = unsafe CoreText.CTFontGetGlyphsForCharacters(font, units, g, n)
        if let first { unsafe g[0] = first }
        _ = unsafe CoreText.CTFontGetAdvancesForGlyphs(font, .horizontal, g, a, n)
        func move<T>(_ p: UnsafeMutablePointer<T>, _ r: CFRange, _ empty: T) {
            if r.length < 0 { for i in r.location..<max(count, r.location) { unsafe p[i + r.length] = p[i] }; return }
            for i in stride(from: count - 1, through: r.location, by: -1) { unsafe p[i + r.length] = p[i] }
            for i in 0..<r.length { unsafe p[r.location + i] = empty }
        }
        let shape = unsafe real("CTFontShapeGlyphs", Shape.self)
        _ = unsafe shape(font, g, a, o, x, units, n, options.rawValue, nil) { r, _, _, _, _ in
            unsafe move(g, r, 0); unsafe move(a, r, .zero); unsafe move(o, r, .zero); unsafe move(x, r, 0)
            count += r.length
        }
        let advances = (0..<count).map { unsafe a[$0] }
        return Shaped(glyphs: (0..<count).map { unsafe g[$0] }, advances: advances.map { CGFloat($0.width) }, places: places(advances, (0..<count).map { unsafe o[$0] }), indexes: (0..<count).map { unsafe x[$0] })
    }
    private func places(_ a: [CGSize], _ o: [CGPoint]) -> [CGPoint] {
        var pen = CGPoint.zero
        return zip(a, o).map { a, o in defer { pen.x += a.width; pen.y += a.height }; return CGPoint(x: pen.x + o.x, y: pen.y + o.y) }
    }

    @Test func shaping() {
        let cases: [(font: String, texts: [String], isBackward: Bool)] = [
            ("HelveticaNeue", ["office AV", "e\u{301}x", "a\u{200B}b\u{AD}c", "\u{E9}", "\u{301}a", "AVATAR To. 1/2", ""], false), ("Georgia", ["Tomorrow, ffi! AV"], false),
            ("AppleColorEmoji", ["😀😁", "👨‍👩‍👧", "🇩🇪👍🏽"], false), ("STIXTwoText", ["q\u{301}\u{302} fi AV To", "𝐀a"], false), ("HiraginoSans-W3", ["漢字かな、。"], false),
            ("GeezaPro", ["\u{628}\u{650}\u{633}\u{652}\u{645}\u{650}", "نستعلیق", "سلام", "مرحبا بالعالم"], true), ("TimesNewRomanPSMT", ["نستعلیق", "سلام", "שלום"], true),
            ("ArialHebrew", ["שָׁלוֹם"], true), ("KohinoorDevanagari-Regular", ["क्षि", "र्को", "कॉ", "नमस्ते दुनिया"], false), ("DevanagariSangamMN", ["क्षि", "कॉ"], false),
            ("Thonburi", ["กำ", "ภาษาไทยที่"], false), ("TamilSangamMN", ["கொ", "தமிழ்"], false), ("AppleSDGothicNeo-Regular", ["한글"], false),
        ]
        for c in cases {
            let size = c.font == "AppleColorEmoji" ? 40.0 : 20, a = FontCoreText.CTFontCreateWithName(c.font, size), b = theirFont(c.font, size)
            for text in c.texts {
                // Without composition nobody promises anything about characters that are made of several.
                for o in (text.count == text.utf16.count ? 0 : 2)..<4 as Range<UInt> {
                    let options = CTFontShapeOptions(rawValue: o | (c.isBackward ? 4 : 0)), x = ours(a, text, options, nil), y = text.isEmpty ? x : theirs(b, text, options, nil)
                    // What can't be seen is of no interest, wherever it is.
                    func shown(_ s: Shaped) -> [Int] { s.glyphs.indices.filter { s.glyphs[$0] != 0xFFFF && !(s.advances[$0] == 0 && s.glyphs[$0] <= 3) } }
                    let i = shown(x), k = shown(y)
                    #expect(i.map { x.glyphs[$0] } == k.map { y.glyphs[$0] } , "\(c.font) \(text) \(o): \(zip(x.glyphs, x.indexes).map { "\($0)@\($1)" }), not \(zip(y.glyphs, y.indexes).map { "\($0)@\($1)" })")
                    #expect(zip(i, k).allSatisfy { near(x.places[$0].x, y.places[$1].x, 0.05) && near(x.places[$0].y, y.places[$1].y, 0.05) }, "\(c.font) \(text) \(o): \(i.map { x.places[$0] }), not \(k.map { y.places[$0] })")
                    #expect(near(x.advances.reduce(0, +), y.advances.reduce(0, +), 0.05), "\(c.font) \(text) \(o)")
                }
            }
        }
        // Glyphs that the caller put there.
        let a = FontCoreText.CTFontCreateWithName("HelveticaNeue", 20), b = theirFont("HelveticaNeue", 20)
        for (text, glyph) in [("fi", 40), ("AV", 57), ("e\u{301}", 40)] as [(String, CGGlyph)] {
            let x = ours(a, text, [.withKerning, .withClusterComposition], glyph), y = theirs(b, text, [.withKerning, .withClusterComposition], glyph)
            #expect(x.glyphs == y.glyphs && zip(x.advances, y.advances).allSatisfy { near($0, $1) }, "\(text): \(x.glyphs) \(x.advances), not \(y.glyphs) \(y.advances)")
        }
        // What the caller added to an advance stays there.
        var g: [CGGlyph] = [72, 73], s = [CG.CGSize(width: 100, height: 0), CG.CGSize(width: 200, height: 0)], o = [CG.CGPoint](repeating: .zero, count: 2), x = [0, 1]
        CTFontShapeGlyphs(a, &g, &s, &o, &x, Array("ab".utf16), 2, .withKerning, nil)
        #expect(g == [72, 73] && near(s[0].width, 100) && near(s[1].width, 200))
    }

    // MARK: - Text in pieces

    @Test func `text in pieces`() {
        let text = "Hello ＡＶ 😀 world, שלום ", units = Array(text.utf16), font = FontCoreText.CTFontCreateWithName("Georgia", 20), a: [String: Any] = [FontCoreText.kCTFontAttributeName: font]
        for size in [1, 3, 100] {
            var asked: [CFIndex] = [], read = 0
            let line = CTLineCreateWithUniCharProvider({ i, count, attributes, mark in
                #expect(mark as? String == "mark")
                asked.append(i)
                if i >= units.count { return nil }
                attributes = a
                // More than what counts, to see that the rest is left alone.
                count = min(size, units.count - i)
                return Array(units[i...])
            }, { _, _ in read += 1 }, "mark")
            let whole = FontCoreText.CTLineCreateWithAttributedString(.init(string: text, attributes: a))
            #expect(FontCoreText.CTLineGetStringRange(line).length == units.count && read == asked.count - 1 && asked == Array(stride(from: 0, to: units.count, by: size)) + [units.count])
            #expect(near(FontCoreText.CTLineGetTypographicBounds(line, nil, nil, nil), FontCoreText.CTLineGetTypographicBounds(whole, nil, nil, nil)))
            // The font that was given is the font that comes back.
            #expect(FontCoreText.CTRunGetAttributes(FontCoreText.CTLineGetGlyphRuns(line)[0])[FontCoreText.kCTFontAttributeName] as? Ours === font)
        }
        #expect(FontCoreText.CTLineGetGlyphRuns(CTLineCreateWithUniCharProvider({ _, _, _, _ in nil })).isEmpty)
        // Each piece has attributes of its own.
        let pieces: [(String, String)] = [("abc", "Georgia"), ("def", "Menlo-Regular")]
        let setter = CTTypesetterCreateWithUniCharProviderAndOptions({ i, _, attributes, _ in
            guard i < 6 else { return nil }
            attributes = [FontCoreText.kCTFontAttributeName: FontCoreText.CTFontCreateWithName(pieces[i / 3].1, 12)]
            return Array(pieces[i / 3].0.utf16)
        }, nil, nil, [FontCoreText.kCTTypesetterOptionForcedEmbeddingLevel: 1])!
        let runs = FontCoreText.CTLineGetGlyphRuns(FontCoreText.CTTypesetterCreateLine(setter, .init()))
        #expect(runs.map { FontCoreText.CTRunGetStringRange($0).location } == [3, 0] && runs.allSatisfy { FontCoreText.CTRunGetStatus($0).contains(.rightToLeft) })
        #expect(runs.map { name(FontCoreText.CTRunGetAttributes($0)[FontCoreText.kCTFontAttributeName] as! Ours) } == ["Menlo-Regular", "Georgia"])
    }

    @Test func `where runs begin`() {
        typealias Initial = @convention(c) (CoreText.CTRun) -> CGSize
        let initial = real("CTRunGetInitialAdvance", Initial.self)
        for (n, text) in [("GeezaPro", "\u{628}\u{650}\u{633}\u{652}\u{645}\u{650}"), ("GeezaPro", "مرحبا بالعالم"), ("NotoNastaliqUrdu", "\u{628}\u{650}\u{633}\u{652}\u{645}\u{650}"), ("Helvetica", "q\u{301}"), ("Georgia", "AV")] {
            let a = FontCoreText.CTLineCreateWithAttributedString(.init(string: text, attributes: [FontCoreText.kCTFontAttributeName: FontCoreText.CTFontCreateWithName(n, 20)]))
            let b = CoreText.CTLineCreateWithAttributedString(Foundation.NSAttributedString(string: text, attributes: [.init(CoreText.kCTFontAttributeName as String): theirFont(n, 20)]))
            let x = FontCoreText.CTLineGetGlyphRuns(a), y = CoreText.CTLineGetGlyphRuns(b) as! [CoreText.CTRun]
            #expect(x.count == y.count)
            for (r, t) in zip(x, y) {
                let i = CTRunGetInitialAdvance(r), k = initial(t)
                #expect(near(i.width, k.width) && near(i.height, k.height), "\(n) \(text): \(i), not \(k)")
                #expect(FontCoreText.CTRunGetStatus(r).rawValue == CoreText.CTRunGetStatus(t).rawValue, "\(n) \(text)")
            }
        }
    }

    @Test func `composition language`() {
        let style = FontCoreText.CTParagraphStyleCreate(), other = FontCoreText.CTParagraphStyleCreateCopy(style)
        #expect(CTParagraphStyleGetCompositionLanguage(style) == .unset && style == other)
        CTParagraphStyleSetCompositionLanguage(style, .japanese)
        #expect(CTParagraphStyleGetCompositionLanguage(style) == .japanese && CTParagraphStyleGetCompositionLanguage(other) == .unset && style != other)
        #expect(CTParagraphStyleGetCompositionLanguage(FontCoreText.CTParagraphStyleCreateCopy(style)) == .japanese)
    }
}
#endif
