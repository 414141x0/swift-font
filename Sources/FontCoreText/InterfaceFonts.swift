// FontCoreText/InterfaceFonts.swift
// Fonts that are asked for by what they are for: those of the interface, of its text styles, and of CSS's generic families.

import CG
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontText
import FontUnicode

// MARK: - The interface

/// What a font of the interface is for. Descriptors of such fonts say this instead of naming a font, as every system has another one.
struct InterfaceUse: Hashable, Sendable {
    /// `CTFontRegularUsage` and the like, or a text style.
    let usage: String
    /// What it is called where a font's name is expected.
    let name: String
    let category: String?, platform: CTFontTextStylePlatform
    let type: CTFontUIFontType
    /// From 1 to 1000.
    private(set) var weight: Float
    private(set) var isItalic: Bool
    /// `nil` if whoever uses it decides.
    let size: Float?

    static let family = ".AppleSystemUIFont"
    private static let facePrefix = ".AppleSystemUIFace", stylePrefix = "UICTFontTextStyle"
    private static let usages: [(usage: String, suffix: String, weight: Float, type: CTFontUIFontType)] = [
        ("CTFontRegularUsage", "", 400, .system), ("CTFontEmphasizedUsage", "Emphasized", 700, .emphasizedSystem), ("CTFontObliqueUsage", "Italic", 400, .systemItalic),
        ("CTFontUltraLightUsage", "UltraLight", 100, .systemUltraLight), ("CTFontThinUsage", "Thin", 200, .systemThin), ("CTFontLightUsage", "Light", 300, .systemLight),
        ("CTFontMediumUsage", "Medium", 500, .systemMedium), ("CTFontDemiUsage", "Demi", 600, .systemSemibold), ("CTFontBoldUsage", "Bold", 700, .systemBold),
        ("CTFontHeavyUsage", "Heavy", 800, .systemHeavy), ("CTFontBlackUsage", "Black", 900, .systemBlack),
    ]

    private init(usage: String, name: String, category: String?, platform: CTFontTextStylePlatform, type: CTFontUIFontType, weight: Float, isItalic: Bool, size: Float?) {
        self.usage = usage; self.name = name; self.category = category; self.platform = platform
        self.type = type; self.weight = weight; self.isItalic = isItalic; self.size = size
    }
    private init(_ i: Int, _ type: CTFontUIFontType? = nil, size: Float? = nil) {
        let u = Self.usages[i]
        self.init(usage: u.usage, name: Self.family + u.suffix, category: nil, platform: .default, type: type ?? u.type, weight: u.weight, isItalic: u.type == .systemItalic, size: size)
    }
    /// `nil` for the two types that are the user's choice for documents, and for `none`.
    init?(_ type: CTFontUIFontType) {
        if type == .none || type == .user || type == .userFixedPitch { return nil }
        if type == .windowTitle, let title = InterfaceUse(usage: kCTUIFontTextStyleHeadline, platform: .mac) {
            self.init(usage: title.usage, name: title.name, category: title.category, platform: .mac, type: type, weight: title.weight, isItalic: false, size: title.size)
            return
        }
        let usage = switch type {
        case .smallEmphasizedSystem, .miniEmphasizedSystem: 1
        case .alertHeader, .emphasizedSystemDetail: 8
        default: Self.usages.firstIndex { $0.type == type } ?? 0
        }
        self.init(usage, type, size: type.usualSize)
    }
    /// `nil` if there is no such usage or text style.
    init?(usage: String, category: String? = nil, platform: CTFontTextStylePlatform = .default) {
        if let i = Self.usages.firstIndex(where: { $0.usage == usage }) { self.init(i, size: 13); return }
        let category = category.flatMap { TextStyle.hasCategories(platform) && TextStyle.categories.contains($0) ? $0 : nil } ?? kCTFontContentSizeCategoryL
        guard let style = TextStyle(usage, category, platform) else { return nil }
        self.init(usage: usage, name: Self.facePrefix + usage.dropFirst(Self.stylePrefix.utf8.count), category: category, platform: platform, type: .none,
                  weight: NormalizedTrait.weight(fromNormalized: style.weight).rounded(), isItalic: false, size: style.size)
    }
    /// The use that a name such as `.AppleSystemUIFontBold` stands for.
    init?(name: String) {
        // Nearly all names are those of other fonts.
        if name.utf8.first != 0x2E { return nil }
        if let i = Self.usages.firstIndex(where: { Self.family + $0.suffix == name }) { self.init(i); return }
        guard name.hasPrefix(Self.facePrefix) else { return nil }
        self.init(usage: Self.stylePrefix + name.dropFirst(Self.facePrefix.utf8.count))
    }

    /// What a descriptor's attributes ask for. `nil` if they don't ask for a font of the interface.
    init?(_ a: [String: Any]) {
        if let usage = a[kCTFontDescriptorTextStyleAttribute] as? String {
            let c = a[kCTFontSizeCategoryAttribute], p = a[kCTFontTextStylePlatformAttribute]
            let category = c as? String ?? number(c).flatMap { Int(exactly: $0) }.flatMap { TextStyle.categories.indices.contains($0) ? TextStyle.categories[$0] : nil }
            let platform = p as? CTFontTextStylePlatform ?? number(p).flatMap { Int32(exactly: $0) }.flatMap { CTFontTextStylePlatform(rawValue: UInt32(bitPattern: $0)) }
            self.init(usage: usage, category: category, platform: platform ?? .default)
        } else if let name = a[kCTFontNameAttribute] as? String {
            self.init(name: name)
        } else if a[kCTFontFamilyNameAttribute] as? String == Self.family {
            self.init(name: Self.family)
        } else {
            return nil
        }
    }
    /// The same in another style. Usages turn into others, while a text style stays what it is.
    func with(weight: Float, isItalic: Bool) -> InterfaceUse {
        if weight == self.weight, isItalic == self.isItalic { return self }
        var use = self
        if Self.usages.contains(where: { $0.usage == usage }) {
            let near = Self.usages.indices.filter { $0 != 1 && $0 != 2 }.min { abs(Self.usages[$0].weight - weight) < abs(Self.usages[$1].weight - weight) }!
            use = InterfaceUse(isItalic && near == 0 ? 2 : near, size: size)
        }
        use.weight = weight; use.isItalic = isItalic
        return use
    }

    /// What a descriptor of the font says about it.
    var attributes: [String: Any] {
        var a: [String: Any] = [kCTFontNameAttribute: name, kCTFontDescriptorTextStyleAttribute: usage]
        a[kCTFontSizeCategoryAttribute] = category.flatMap { TextStyle.categories.firstIndex(of: $0) }
        if platform != .default { a[kCTFontTextStylePlatformAttribute] = Int(platform.rawValue) }
        let usual = InterfaceUse(a)
        var t: [String: Any] = [:]
        if usual?.weight != weight { t[kCTFontWeightTrait] = Double(NormalizedTrait.weight(weight)) }
        if usual?.isItalic != isItalic { t[kCTFontSymbolicTrait] = (isItalic ? CTFontSymbolicTraits.italic : []).rawValue }
        if !t.isEmpty { a[kCTFontTraitsAttribute] = t }
        return a
    }
    var descriptor: FontDescriptor {
        var d = FontDescriptor(family: "system-ui", size: size)
        d.weight = weight
        if isItalic { d.traits.insert(.italic) }
        return d
    }
}

extension CTFontUIFontType {
    /// In points.
    var usualSize: Float {
        switch self {
        case .user, .views, .controlContent: 12
        case .userFixedPitch, .label, .smallToolbar: 10
        case .smallSystem, .smallEmphasizedSystem, .utilityWindowTitle, .toolbar, .palette, .toolTip: 11
        case .miniSystem, .miniEmphasizedSystem, .systemDetail, .emphasizedSystemDetail: 9
        default: 13
        }
    }
}

/// How large and heavy a text style is, on a device and with the size of text that its user prefers.
private struct TextStyle {
    var size: Float, line: Float, weight: Float = 0

    static let categories = [
        kCTFontContentSizeCategoryXS, kCTFontContentSizeCategoryS, kCTFontContentSizeCategoryM, kCTFontContentSizeCategoryL, kCTFontContentSizeCategoryXL, kCTFontContentSizeCategoryXXL,
        kCTFontContentSizeCategoryXXXL, kCTFontContentSizeCategoryAccessibilityM, kCTFontContentSizeCategoryAccessibilityL, kCTFontContentSizeCategoryAccessibilityXL,
        kCTFontContentSizeCategoryAccessibilityXXL, kCTFontContentSizeCategoryAccessibilityXXXL,
    ]
    static func hasCategories(_ p: CTFontTextStylePlatform) -> Bool { let p = concrete(p); return p != .mac && p != .macTouchBar }
    private static func concrete(_ p: CTFontTextStylePlatform) -> CTFontTextStylePlatform {
        if p != .default { return p }
        #if os(iOS)
        return .phone
        #elseif os(watchOS)
        return .watch
        #elseif os(tvOS)
        return .tv
        #elseif os(visionOS)
        return .vision
        #else
        return .mac
        #endif
    }

    /// Four digits each: the size and the distance between lines. One for each category from the smallest on, and the last for all that follow.
    private typealias Row = (weight: Float, sizes: [Int])
    private static func row(_ name: Substring, _ platform: CTFontTextStylePlatform) -> Row? {
        switch platform {
        case .mac, .default:
            switch name {
            case "Body": (0, [1316]); case "Headline": (0.4, [1316]); case "Subhead": (0, [1114]); case "Footnote", "Caption1": (0, [1013]); case "Caption2": (0.23, [1013])
            case "Title0": (0, [2632]); case "Title1": (0, [2226]); case "Title2": (0, [1722]); case "Title3": (0, [1520]); case "Title4": (0.56, [3848])
            default: nil
            }
        case .macTouchBar:
            switch name {
            case "Body", "Headline", "Title0", "Title1", "Title2", "Title3": (0, [1518])
            case "Subhead", "Footnote", "Caption1", "Caption2": (0, [1214])
            case "Title4": (0.56, [3848])
            default: nil
            }
        case .tv:
            switch name {
            case "Body": (0, [1821, 2024, 2226, 2226, 2530, 2834, 3238, 4048, 5060, 6274])
            case "Headline", "Subhead": (0, [1518, 1619, 1821, 1821, 2024, 2328, 2631, 3238, 4048, 5060])
            case "Footnote", "Caption1", "Caption2": (name == "Footnote" ? 0 : 0.23, [1416, 1518, 1619, 1619, 1821, 2125, 2429, 3036, 3845, 4858])
            case "Title0": (0.3, [3845, 4250, 4655])
            case "Title1": (0, [3238, 3541, 3845, 3845, 4250, 4655, 5060, 5869, 6881, 8095])
            case "Title2": (0, [2631, 2935, 3238, 3238, 3541, 3845, 4250, 5060, 6071, 7286])
            case "Title3": (0, [2328, 2530, 2834, 2834, 3137, 3440, 3845, 4655, 5667, 6881])
            case "Title4": (0.56, [7696])
            default: nil
            }
        case .phone, .watch, .vision, .visionLegacy:
            switch name {
            case "Body": (0, [1419, 1520, 1621, 1722, 1924, 2126, 2329, 2834, 3340, 4048, 4756, 5362])
            case "Headline": (0.3, [1419, 1520, 1621, 1722, 1924, 2126, 2329, 2834, 3340, 4048, 4751, 5362])
            case "Subhead": (0, [1216, 1318, 1419, 1520, 1722, 1924, 2126, 2531, 3036, 3643, 4250, 4958])
            case "Footnote": (0, [1216, 1216, 1216, 1318, 1520, 1722, 1924, 2329, 2733, 3340, 3846, 4452])
            case "Caption1": (0, [1113, 1113, 1113, 1216, 1419, 1621, 1823, 2227, 2632, 3239, 3744, 4351])
            case "Caption2": (0, [1113, 1113, 1113, 1113, 1318, 1520, 1722, 2025, 2429, 2935, 3441, 4048])
            case "Title0": (0, [3138, 3239, 3340, 3441, 3643, 3846, 4048, 4452, 4857, 5261, 5666, 6070])
            case "Title1": (0, [2531, 2632, 2733, 2834, 3036, 3238, 3441, 3846, 4351, 4857, 5361, 5868])
            case "Title2": (0, [1924, 2025, 2126, 2228, 2430, 2632, 2834, 3441, 3947, 4452, 5059, 5666])
            case "Title3": (0, [1722, 1823, 1924, 2025, 2228, 2430, 2632, 3138, 3744, 4351, 4958, 5565])
            case "Title4": (0.56, [3848])
            default: nil
            }
        }
    }

    init?(_ style: String, _ category: String?, _ platform: CTFontTextStylePlatform) {
        guard style.hasPrefix("UICTFontTextStyle") else { return nil }
        var name = style.dropFirst(17), more: Float = 0
        if name.hasPrefix("Short") { name = name.dropFirst(5); more = -2 } else if name.hasPrefix("Tall") { name = name.dropFirst(4); more = 2 }
        guard let row = Self.row(name, Self.concrete(platform)) else { return nil }
        let both = row.sizes[min(category.flatMap { Self.categories.firstIndex(of: $0) } ?? 3, row.sizes.count - 1)]
        size = Float(both / 100); line = Float(both % 100) + more; weight = row.weight
    }
}

/// `nil` for `none`. Without a size, the usual one for the type is taken.
public func CTFontDescriptorCreateForUIType(_ uiType: CTFontUIFontType, _ size: CGFloat, _ language: String?) -> CTFontDescriptor? {
    if uiType == .none { return nil }
    let use = InterfaceUse(uiType)
    var d = use?.descriptor ?? FontDescriptor(name: uiType == .user ? "Helvetica" : "Menlo-Regular")
    d.size = size > 0 ? Float(size) : uiType.usualSize
    if let language { d.language = LanguageTag(language) }
    return CTFontDescriptor(d, FontContext(use: use))
}
public func CTFontCreateUIFontForLanguage(_ uiType: CTFontUIFontType, _ size: CGFloat, _ language: String?) -> CTFont? {
    guard let d = CTFontDescriptorCreateForUIType(uiType, size, language), let f = Font(d.descriptor, in: .system) else { return nil }
    return CTFont(f, d.context, uiType)
}

/// `style` is one of the `kCTUIFontTextStyle…` constants and `size` one of `kCTFontContentSizeCategory…`. An unknown style gets the font of plain text.
public func CTFontDescriptorCreateWithTextStyle(_ style: String, _ size: String?, _ language: String?) -> CTFontDescriptor {
    CTFontDescriptorCreateWithTextStyleAndAttributes(style, size, language.map { [kCTFontDescriptorLanguageAttribute: $0] })
}
/// The attributes come on top of what the style says. `kCTFontTextStylePlatformAttribute` picks another device's sizes.
public func CTFontDescriptorCreateWithTextStyleAndAttributes(_ style: String, _ size: String?, _ attributes: [String: Any]?) -> CTFontDescriptor {
    var a = attributes ?? [:]
    a[kCTFontDescriptorTextStyleAttribute] = style; a[kCTFontSizeCategoryAttribute] = size
    let d = CTFontDescriptorCreateWithAttributes(a)
    return d.context.use == nil && d.descriptor.name == nil && d.descriptor.family == nil ? CTFontDescriptorCreateCopyWithAttributes(d, [kCTFontNameAttribute: "Helvetica"]) : d
}
/// The size of a text style in points, its weight from -1 to 1, and how far apart lines are. An unknown style has size 0 and leaves the others as they were.
public func CTFontDescriptorGetTextStyleSize(_ style: String, _ sizeCategory: String?, _ platform: CTFontTextStylePlatform, _ weight: inout CGFloat, _ lineSpacing: inout CGFloat) -> CGFloat {
    guard let s = TextStyle(style, sizeCategory, platform) else { return 0 }
    weight = CGFloat(s.weight); lineSpacing = CGFloat(s.line)
    return CGFloat(s.size)
}
public func CTFontDescriptorGetTextStyleSize(_ style: String, _ sizeCategory: String?, _ platform: CTFontTextStylePlatform, _: Never?, _: Never?) -> CGFloat {
    CGFloat(TextStyle(style, sizeCategory, platform)?.size ?? 0)
}

public func CTFontDescriptorIsSystemUIFont(_ descriptor: CTFontDescriptor) -> Bool { descriptor.context.use != nil }
public func CTFontIsSystemUIFont(_ font: CTFont) -> Bool { font.context.use != nil }
/// How heavy text of a weight becomes for people who asked for bold text: about one step on the way from ultralight to black.
public func CTFontGetAccessibilityBoldWeightOfWeight(_ weight: CGFloat) -> CGFloat {
    switch weight {
    case ..<kCTFontWeightThin: kCTFontWeightThin
    case ..<kCTFontWeightLight: kCTFontWeightLight
    case ..<kCTFontWeightRegular: kCTFontWeightRegular
    case ..<kCTFontWeightMedium: kCTFontWeightSemibold
    case ..<kCTFontWeightSemibold: kCTFontWeightBold
    case ..<kCTFontWeightBold: kCTFontWeightHeavy
    default: kCTFontWeightBlack
    }
}

/// The font that an interface font really is, which is one like any other. `nil` if `font` is one already.
public func CTFontCopyPhysicalFont(_ font: CTFont) -> CTFont? { font.context.use == nil ? nil : CTFont(font.font, FontContext(fallback: font.context.fallback)) }
public func CTFontGetPhysicalSymbolicTraits(_ font: CTFont) -> CTFontSymbolicTraits { font.font.traits }

// MARK: - Options

/// A descriptor that remembers `options`, for `CTFontDescriptorGetOptions`.
public func CTFontDescriptorCreateWithAttributesAndOptions(_ attributes: [String: Any], _ options: CTFontDescriptorOptions) -> CTFontDescriptor {
    let d = CTFontDescriptorCreateWithAttributes(attributes)
    var c = d.context
    c.options = options
    return CTFontDescriptor(d.descriptor, c)
}
public func CTFontDescriptorGetOptions(_ descriptor: CTFontDescriptor) -> CTFontDescriptorOptions {
    descriptor.context.use == nil ? descriptor.context.options : descriptor.context.options.union(.preferAppleSystemFont)
}

// MARK: - CSS

/// The font for one of CSS's generic families in a language: `serif`, `sans-serif`, `cursive`, `fantasy`, `monospace`, `system-ui` and those that start with `ui-`.
/// If the usual one isn't installed, something like it takes its place. `nil` for other names, which are in lower case.
public func CTFontDescriptorCreateForCSSFamily(_ cssFamily: String, _ language: String?) -> CTFontDescriptor? {
    let tag = language.map { LanguageTag($0) } ?? .none
    if cssFamily == kCTFontCSSFamilySystemUI { return CTFontDescriptorCreateForUIType(.system, 0, language).map { d in CTFontDescriptor(d.descriptor.with { $0.size = nil }, d.context) } }
    guard GenericFamily.names.contains(cssFamily) else { return nil }
    let library = SystemFonts.shared.library
    guard let name = GenericFamily.name(cssFamily, tag, library) else { return nil }
    var d = FontDescriptor(name: name)
    d.language = tag
    return CTFontDescriptor(d)
}

private enum GenericFamily {
    static let names: Set = [
        kCTFontCSSFamilySerif, kCTFontCSSFamilySansSerif, kCTFontCSSFamilyCursive, kCTFontCSSFamilyFantasy, kCTFontCSSFamilyMonospace,
        "ui-serif", "ui-sans-serif", "ui-monospace", "ui-rounded",
    ]
    /// What Apple's systems use for languages whose letters aren't in every font, and a letter to find another font by.
    private static let families: [(language: String, letter: Unicode.Scalar, script: Script, serif: String, sans: String)] = [
        ("ja", "あ", .hiragana, "HiraMinProN-W3", "HiraginoSans-W3"), ("ko", "한", .hangul, "AppleMyungjo", "AppleSDGothicNeo-Regular"), ("zh-HK", "漢", .han, "STSongti-TC-Regular", "PingFangHK-Regular"),
        ("zh-Hant", "漢", .han, "STSongti-TC-Regular", "PingFangTC-Regular"), ("zh-TW", "漢", .han, "STSongti-TC-Regular", "PingFangTC-Regular"), ("zh-MO", "漢", .han, "STSongti-TC-Regular", "PingFangTC-Regular"),
        ("zh", "汉", .han, "STSongti-SC-Regular", "PingFangSC-Regular"), ("ar", "ع", .arabic, "GeezaPro", "GeezaPro"), ("fa", "ع", .arabic, "GeezaPro", "GeezaPro"),
        ("ur", "ع", .arabic, "NotoNastaliqUrdu", "NotoNastaliqUrdu"), ("he", "א", .hebrew, "Times-Roman", "LucidaGrande"), ("th", "ก", .thai, "Thonburi", "Thonburi"),
        ("hi", "क", .devanagari, "ITFDevanagari-Book", "KohinoorDevanagari-Regular"),
    ]
    /// The PostScript name of the font to use.
    static func name(_ generic: String, _ language: LanguageTag, _ library: FontLibrary) -> String? {
        let own = families.first { language.isOrRefines(LanguageTag($0.language)) }
        let isSerif = generic != kCTFontCSSFamilySansSerif && generic != "ui-sans-serif" && generic != "ui-rounded"
        let usual = switch generic {
        case kCTFontCSSFamilySerif: own?.serif ?? "Times-Roman"
        case kCTFontCSSFamilySansSerif: own?.sans ?? "Helvetica"
        case kCTFontCSSFamilyMonospace: own?.language == "he" ? "CourierNewPSMT" : "Menlo-Regular"
        // Where a language has no handwriting to offer, that is its serif font.
        case kCTFontCSSFamilyCursive, kCTFontCSSFamilyFantasy:
            language.isOrRefines(LanguageTag("ru")) ? "SnellRoundhand" : own?.language == "hi" ? "KohinoorDevanagari-Regular" : own?.language == "he" ? "ArialHebrew" : own?.serif ?? (generic == kCTFontCSSFamilyCursive ? "Apple-Chancery" : "Zapfino")
        default: generic == "ui-monospace" ? "" : own.map { isSerif ? $0.serif : $0.sans } ?? ""
        }
        if library.index(named: usual) != nil { return usual }
        if let own, generic != kCTFontCSSFamilyMonospace, generic != "ui-monospace" {
            let request = FallbackRequest(scalars: [own.letter.value], script: own.script, language: language, prefersColor: false)
            if let f = SystemFonts.shared.fallback(for: request, FontQuery(isSerif: isSerif)) { return Font(f, size: 12).postScriptName }
        }
        return library.resolve(family: generic).map { library.fonts[$0.index].postScriptName }
    }
}

// MARK: - When nothing else helps

/// A font that has something to show for every character: a box, which on Apple's systems says what kind of character it is.
public func CTFontDescriptorCreateLastResort() -> CTFontDescriptor {
    let library = SystemFonts.shared.library
    if library.index(named: "LastResort") != nil { return CTFontDescriptor(FontDescriptor(name: "LastResort")) }
    return CTFontDescriptor(lastResort)
}
