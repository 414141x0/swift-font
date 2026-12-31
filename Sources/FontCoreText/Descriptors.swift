// FontCoreText/Descriptors.swift
// Descriptions and collections of fonts, and the fonts that are installed.

import CG
import FontCore
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontText
import FontUnicode
import Sync

// MARK: - Descriptors

private func descriptor(_ a: [String: Any], over old: FontDescriptor = FontDescriptor()) -> FontDescriptor {
    var d = old
    func text(_ k: String) -> String? { a[k] as? String }
    if let v = text(kCTFontNameAttribute) ?? text(kCTFontDisplayNameAttribute) { d.name = v; d.index = nil; d.own = nil }
    if let v = text(kCTFontFamilyNameAttribute) { d.family = v; d.index = nil; d.own = nil }
    if let v = text(kCTFontStyleNameAttribute) { d.style = v; d.index = nil; d.own = nil }
    if let v = number(a[kCTFontSizeAttribute]) { d.size = Float(v) }
    if let v = a[kCTFontMatrixAttribute] as? CGAffineTransform { d.matrix = AffineTransform2D(v) }
    if let t = a[kCTFontTraitsAttribute] as? [String: Any] {
        if let v = t[kCTFontSymbolicTrait] as? CTFontSymbolicTraits ?? number(t[kCTFontSymbolicTrait]).flatMap({ UInt32(exactly: $0) }).map({ CTFontSymbolicTraits(rawValue: $0) }) {
            d.traits = v
            // What the descriptor said before about its weight doesn't hold any more.
            if v.contains(.bold), let w = d.weight, w < 600 { d.weight = nil }
        }
        if let v = number(t[kCTFontWeightTrait]) { d.weight = NormalizedTrait.weight(fromNormalized: Float(v)).rounded() }
        if let v = number(t[kCTFontWidthTrait]) { d.width = NormalizedTrait.width(fromNormalized: Float(v)).rounded() }
        if let v = number(t[kCTFontSlantTrait]), v > 0 { d.traits.insert(.italic) }
    }
    if let v = a[kCTFontVariationAttribute] as? [AnyHashable: Any] {
        for (k, x) in v { if let tag = number(k.base).flatMap({ UInt32(exactly: $0) }), let x = number(x) { d = d.withVariation(Tag(rawValue: tag), Float(x)) } }
    }
    if let v = number(a[kCTFontOpticalSizeAttribute]) { d = d.withVariation(Tag.opsz, Float(v)) }
    if let v = a[kCTFontFeatureSettingsAttribute] as? [Any] {
        for f in v { if let f = (f as? [String: Any]).flatMap(feature) ?? (f as? String).flatMap({ $0.utf8.count == 4 ? FontFeature(Tag(ascii: $0)) : nil }) { d = d.withFeature(f) } }
    }
    if let v = a[kCTFontCascadeListAttribute] as? [CTFontDescriptor] { d.cascade = v.map(\.descriptor) }
    if let v = a[kCTFontCharacterSetAttribute] as? CFCharacterSet { d.characters = v }
    if let v = a[kCTFontLanguagesAttribute] as? [String] { d.languages = v.map { LanguageTag($0) } }
    if let v = text(kCTFontDescriptorLanguageAttribute) { d.language = LanguageTag(v) }
    return d
}
/// The same with what only Core Text knows of: fonts by their use, and where others may come from.
private func described(_ a: [String: Any], over old: CTFontDescriptor = CTFontDescriptor(FontDescriptor())) -> CTFontDescriptor {
    var a = a, d = old.descriptor, c = old.context
    let names = [kCTFontNameAttribute, kCTFontDisplayNameAttribute, kCTFontFamilyNameAttribute, kCTFontStyleNameAttribute]
    if let use = InterfaceUse(a) {
        d = use.descriptor
        d.size = use.size ?? old.descriptor.size; d.matrix = old.descriptor.matrix; d.language = old.descriptor.language
        d.features = old.descriptor.features; d.capitals = old.descriptor.capitals; d.cascade = old.descriptor.cascade
        c.use = use
        for n in names { a[n] = nil }
    } else if c.use != nil, names.contains(where: { a[$0] != nil }) {
        // Another font altogether, which has a weight of its own.
        d.family = nil; d.weight = nil; d.width = nil; d.traits = []
        c.use = nil
    }
    d = descriptor(a, over: d)
    if let use = c.use {
        c.use = use.with(weight: d.query.weight, isItalic: d.traits.contains(.italic))
        switch (a[kCTFontTraitsAttribute] as? [String: Any])?[kCTFontUIFontDesignTrait] as? String {
        case kCTFontUIFontDesignSerif: d.family = "ui-serif"
        case kCTFontUIFontDesignRounded: d.family = "ui-rounded"
        case kCTFontUIFontDesignMonospaced: d.family = "ui-monospace"
        case kCTFontUIFontDesignDefault: d.family = "system-ui"
        default: break
        }
    }
    let f = a[kCTFontFallbackOptionAttribute]
    if let v = f as? CTFontFallbackOption ?? number(f).flatMap({ UInt(exactly: $0) }).map({ CTFontFallbackOption(rawValue: $0) }) { c.fallback = v }
    return CTFontDescriptor(d, c)
}

public func CTFontDescriptorCreateWithNameAndSize(_ name: String, _ size: CGFloat) -> CTFontDescriptor {
    var a: [String: Any] = [kCTFontNameAttribute: name]
    if size > 0 { a[kCTFontSizeAttribute] = size }
    return described(a)
}
public func CTFontDescriptorCreateWithAttributes(_ attributes: [String: Any]) -> CTFontDescriptor { described(attributes) }
public func CTFontDescriptorCreateCopyWithAttributes(_ original: CTFontDescriptor, _ attributes: [String: Any]) -> CTFontDescriptor { described(attributes, over: original) }
/// `nil` if there is no such family.
public func CTFontDescriptorCreateCopyWithFamily(_ original: CTFontDescriptor, _ family: String) -> CTFontDescriptor? {
    SystemFonts.shared.library.contains(family: family) ? CTFontDescriptor(original.descriptor.withFamily(family)) : nil
}
public func CTFontDescriptorCreateCopyWithSymbolicTraits(_ original: CTFontDescriptor, _ value: CTFontSymbolicTraits, _ mask: CTFontSymbolicTraits) -> CTFontDescriptor? {
    var d = original.descriptor, c = original.context
    if d.family == nil { d.family = Font(d, in: .system)?.familyName }
    d = d.withTraits(value, mask: mask)
    c.use = c.use?.with(weight: d.query.weight, isItalic: d.traits.contains(.italic))
    return Font(d, in: .system) == nil ? nil : CTFontDescriptor(d, c)
}
public func CTFontDescriptorCreateCopyWithVariation(_ original: CTFontDescriptor, _ identifier: UInt32, _ value: CGFloat) -> CTFontDescriptor {
    CTFontDescriptor(original.descriptor.withVariation(Tag(rawValue: identifier), Float(value)), original.context)
}
public func CTFontDescriptorCreateCopyWithFeature(_ original: CTFontDescriptor, _ type: Int, _ selector: Int) -> CTFontDescriptor {
    CTFontDescriptor(original.descriptor.withFeature(.apple(type: type, selector: selector)), original.context)
}

/// All fonts that fit, the closest first. With `mandatoryAttributes`, only those have to be right.
public func CTFontDescriptorCreateMatchingFontDescriptors(_ descriptor: CTFontDescriptor, _ mandatoryAttributes: Set<String>?) -> [CTFontDescriptor]? {
    var wanted = descriptor.descriptor
    if let must = mandatoryAttributes {
        if !must.contains(kCTFontNameAttribute), !must.contains(kCTFontDisplayNameAttribute) { wanted.name = nil }
        if !must.contains(kCTFontFamilyNameAttribute) { wanted.family = nil }
        if !must.contains(kCTFontStyleNameAttribute) { wanted.style = nil }
        if !must.contains(kCTFontTraitsAttribute) { wanted.traits = []; wanted.weight = nil; wanted.width = nil }
        if !must.contains(kCTFontCharacterSetAttribute) { wanted.characters = nil }
        if !must.contains(kCTFontLanguagesAttribute) { wanted.languages = [] }
    }
    var all = wanted.matches(in: .system)
    if all.isEmpty { return nil }
    let query = descriptor.descriptor.query
    if let best = SystemFonts.shared.library.match(among: all.compactMap(\.index), query), let i = all.firstIndex(where: { $0.index == best.index }) { all.insert(all.remove(at: i), at: 0) }
    return all.map { CTFontDescriptor($0) }
}
public func CTFontDescriptorCreateMatchingFontDescriptor(_ descriptor: CTFontDescriptor, _ mandatoryAttributes: Set<String>?) -> CTFontDescriptor? {
    CTFontDescriptorCreateMatchingFontDescriptors(descriptor, mandatoryAttributes)?.first
}
/// Nothing is downloaded: the handler hears about the fonts that are here and those that aren't.
@discardableResult
public func CTFontDescriptorMatchFontDescriptorsWithProgressHandler(_ descriptors: [CTFontDescriptor], _ mandatoryAttributes: Set<String>?, _ progressBlock: CTFontDescriptorProgressHandler) -> Bool {
    if !progressBlock(.didBegin, [:]) { return true }
    for d in descriptors {
        let found = CTFontDescriptorCreateMatchingFontDescriptors(d, mandatoryAttributes)
        var info: [String: Any] = [kCTFontDescriptorMatchingSourceDescriptor: d]
        if let found { info[kCTFontDescriptorMatchingResult] = found } else { info[kCTFontDescriptorMatchingError] = error(.assetNotFound) }
        if !progressBlock(found == nil ? .didFailWithError : .didMatch, info) { return true }
    }
    _ = progressBlock(.didFinish, [:])
    return true
}

/// What a descriptor says itself.
public func CTFontDescriptorCopyAttributes(_ d: CTFontDescriptor) -> [String: Any] {
    let use = d.context.use, fallback = d.context.fallback, d = d.descriptor
    var a: [String: Any] = use?.attributes ?? [:]
    if use == nil { a[kCTFontNameAttribute] = d.name; a[kCTFontFamilyNameAttribute] = d.family; a[kCTFontStyleNameAttribute] = d.style }
    a[kCTFontSizeAttribute] = d.size.map { Double($0) }; a[kCTFontMatrixAttribute] = d.matrix.map { CGAffineTransform($0) }
    var t = a[kCTFontTraitsAttribute] as? [String: Any] ?? [:]
    if use == nil {
        if !d.traits.isEmpty { t[kCTFontSymbolicTrait] = d.traits.rawValue }
        if let w = d.weight { t[kCTFontWeightTrait] = Double(NormalizedTrait.weight(w)) }
    } else if let design = ["ui-serif": kCTFontUIFontDesignSerif, "ui-rounded": kCTFontUIFontDesignRounded, "ui-monospace": kCTFontUIFontDesignMonospaced][d.family] {
        t[kCTFontUIFontDesignTrait] = design
    }
    if let w = d.width { t[kCTFontWidthTrait] = Double(NormalizedTrait.width(w)) }
    if !t.isEmpty { a[kCTFontTraitsAttribute] = t }
    if !d.variation.isEmpty { a[kCTFontVariationAttribute] = variation(d.variation) }
    if !d.features.isEmpty { a[kCTFontFeatureSettingsAttribute] = settings(d.features) }
    if !d.cascade.isEmpty { a[kCTFontCascadeListAttribute] = d.cascade.map { CTFontDescriptor($0) } }
    if let c = d.characters { a[kCTFontCharacterSetAttribute] = c }
    if !d.languages.isEmpty { a[kCTFontLanguagesAttribute] = d.languages.map(\.string) }
    if !d.language.isEmpty { a[kCTFontDescriptorLanguageAttribute] = d.language.string }
    if fallback != .default { a[kCTFontFallbackOptionAttribute] = Int(fallback.rawValue) }
    return a
}
/// What a descriptor says, or else what the font that fits it best is like.
public func CTFontDescriptorCopyAttribute(_ d: CTFontDescriptor, _ attribute: String) -> Any? {
    let key = attribute
    if let v = CTFontDescriptorCopyAttributes(d)[key], key != kCTFontTraitsAttribute { return v }
    guard let f = Font(d.descriptor, in: .system) else { return nil }
    let font = CTFont(f), path = f.descriptor.index.flatMap { SystemFonts.shared.file($0) }.flatMap { $0.path.isEmpty ? nil : $0.path }
    if d.context.use != nil {
        if key == kCTFontFamilyNameAttribute { return InterfaceUse.family }
        if key == kCTFontDisplayNameAttribute { return "System Font " + (f.name(.style) ?? "Regular") }
    }
    switch key {
    case kCTFontNameAttribute: return f.postScriptName
    case kCTFontDisplayNameAttribute: return f.displayName
    case kCTFontFamilyNameAttribute: return f.familyName
    case kCTFontStyleNameAttribute: return f.name(.style)
    case kCTFontTraitsAttribute: return CTFontCopyTraits(font)
    case kCTFontVariationAxesAttribute: return CTFontCopyVariationAxes(font)
    case kCTFontCharacterSetAttribute: return CTFontCopyCharacterSet(font)
    case kCTFontLanguagesAttribute: return CTFontCopySupportedLanguages(font)
    case kCTFontFeaturesAttribute: return CTFontCopyFeatures(font)
    case kCTFontURLAttribute: return path.map { URL(fileURLWithPath: $0) }
    case kCTFontReferenceURLAttribute: return path.map { URL($0, "postscript-name=" + f.postScriptName) }
    case kCTFontPostScriptNameAttribute: return f.postScriptName
    case kCTFontUserInstalledAttribute: return f.descriptor.index.map { SystemFonts.shared.isUserInstalled($0) } ?? false
    case kCTFontCSSWeightAttribute: return Double(f.weight)
    case kCTFontCSSWidthAttribute: return Double(f.width)
    case kCTFontFormatAttribute:
        let isTrueType = f.file.hasTable(.glyf), hasOutlines = isTrueType || f.file.hasTable(.cff) || f.file.hasTable(.cff2)
        let isOpenType = f.file.hasTable(.gsub) || f.file.hasTable(.gpos) || f.file.hasTable(Tag("DSIG"))
        return (!hasOutlines ? CTFontFormat.bitmap : !isTrueType ? .openTypePostScript : isOpenType ? .openTypeTrueType : .trueType).rawValue
    case kCTFontRegistrationScopeAttribute: return (f.descriptor.index.map(isRegistered) == true ? CTFontManagerScope.process : .persistent).rawValue
    case kCTFontEnabledAttribute: return true
    case kCTFontDownloadableAttribute, kCTFontDownloadedAttribute: return false
    case kCTFontOrientationAttribute: return CTFontOrientation.horizontal.rawValue
    case kCTFontSizeAttribute: return Double(f.size)
    default: return nil
    }
}
/// `language` becomes the language that the value is in.
public func CTFontDescriptorCopyLocalizedAttribute(_ d: CTFontDescriptor, _ attribute: String, _ language: inout String?) -> Any? {
    let key: String? = switch attribute { case kCTFontDisplayNameAttribute: kCTFontFullNameKey; case kCTFontFamilyNameAttribute: kCTFontFamilyNameKey; case kCTFontStyleNameAttribute: kCTFontStyleNameKey; default: nil }
    guard let key, let f = Font(d.descriptor, in: .system) else { return CTFontDescriptorCopyAttribute(d, attribute) }
    return CTFontCopyLocalizedName(CTFont(f), key, &language)
}
public func CTFontDescriptorCopyLocalizedAttribute(_ d: CTFontDescriptor, _ attribute: String, _: Never? = nil) -> Any? { var l: String?; return CTFontDescriptorCopyLocalizedAttribute(d, attribute, &l) }

// MARK: - Collections

public typealias CTFontCollectionSortDescriptorsCallback = (CTFontDescriptor, CTFontDescriptor, Any?) -> CFComparisonResult
private func collection(_ q: [CTFontDescriptor]?, _ options: [String: Any]?) -> FontCollection {
    var c = FontCollection(q.map { $0.map(\.descriptor) }, in: .system)
    c.removesDuplicates = number(options?[kCTFontCollectionRemoveDuplicatesOption]) ?? 0 != 0
    return c
}
public func CTFontCollectionCreateFromAvailableFonts(_ options: [String: Any]? = nil) -> CTFontCollection { CTFontCollection(collection(nil, options)) }
public func CTFontCollectionCreateWithFontDescriptors(_ queryDescriptors: [CTFontDescriptor]?, _ options: [String: Any]? = nil) -> CTFontCollection { CTFontCollection(collection(queryDescriptors ?? [], options)) }
public func CTFontCollectionCreateCopyWithFontDescriptors(_ original: CTFontCollection, _ queryDescriptors: [CTFontDescriptor]?, _ options: [String: Any]? = nil) -> CTFontCollection {
    var c = original.collection
    if let q = c.queries { c.queries = q + (queryDescriptors ?? []).map(\.descriptor) }
    return CTFontCollection(c)
}
public func CTFontCollectionCreateMutableCopy(_ original: CTFontCollection) -> CTMutableFontCollection { CTMutableFontCollection(original.collection) }
public func CTFontCollectionCopyQueryDescriptors(_ c: CTFontCollection) -> [CTFontDescriptor]? { c.collection.queries.map { $0.map { CTFontDescriptor($0) } } }
public func CTFontCollectionSetQueryDescriptors(_ c: CTMutableFontCollection, _ descriptors: [CTFontDescriptor]?) { c.collection.queries = descriptors.map { $0.map(\.descriptor) } }
public func CTFontCollectionCopyExclusionDescriptors(_ c: CTFontCollection) -> [CTFontDescriptor]? { c.collection.exclusions.isEmpty ? nil : c.collection.exclusions.map { CTFontDescriptor($0) } }
public func CTFontCollectionSetExclusionDescriptors(_ c: CTMutableFontCollection, _ descriptors: [CTFontDescriptor]?) { c.collection.exclusions = (descriptors ?? []).map(\.descriptor) }
private func list(_ d: [FontDescriptor]) -> [CTFontDescriptor]? { d.isEmpty ? nil : d.map { CTFontDescriptor($0) } }
public func CTFontCollectionCreateMatchingFontDescriptors(_ c: CTFontCollection) -> [CTFontDescriptor]? { list(c.collection.descriptors()) }
public func CTFontCollectionCreateMatchingFontDescriptorsWithOptions(_ c: CTFontCollection, _ options: [String: Any]?) -> [CTFontDescriptor]? {
    var c = c.collection
    if let v = number(options?[kCTFontCollectionRemoveDuplicatesOption]) { c.removesDuplicates = v != 0 }
    return list(c.descriptors())
}
public func CTFontCollectionCreateMatchingFontDescriptorsSortedWithCallback(_ c: CTFontCollection, _ sort: CTFontCollectionSortDescriptorsCallback?, _ refCon: Any? = nil) -> [CTFontDescriptor]? {
    let all = CTFontCollectionCreateMatchingFontDescriptors(c)
    return sort.map { sort in all?.sorted { sort($0, $1, refCon) == .compareLessThan } } ?? all
}
public func CTFontCollectionCreateMatchingFontDescriptorsForFamily(_ c: CTFontCollection, _ family: String, _ options: [String: Any]?) -> [CTFontDescriptor]? { list(c.collection.descriptors(family: family)) }
/// One attribute of each font in the collection; fonts without it have `CFNull`.
public func CTFontCollectionCopyFontAttribute(_ c: CTFontCollection, _ name: String, _ options: CTFontCollectionCopyOptions) -> [Any] {
    var out = c.collection.descriptors().map { CTFontDescriptorCopyAttribute(CTFontDescriptor($0), name) ?? CFNull() }
    if options.contains(.unique) { var seen: Set<AnyHashable> = []; out = out.filter { v in (v as? any Hashable).map { seen.insert(AnyHashable($0)).inserted } ?? true } }
    if options.contains(.standardSort), let names = out as? [String] { out = names.sorted { CTFontManagerCompareFontFamilyNames($0, $1) == .compareLessThan } }
    return out
}
public func CTFontCollectionCopyFontAttributes(_ c: CTFontCollection, _ names: Set<String>, _ options: CTFontCollectionCopyOptions) -> [[String: Any]] {
    c.collection.descriptors().map { d in Dictionary(uniqueKeysWithValues: names.compactMap { k in CTFontDescriptorCopyAttribute(CTFontDescriptor(d), k).map { (k, $0) } }) }
}

// MARK: - Font manager

/// Takes note of fonts that have been installed or removed since the last time, and returns whether there are any. `postFontChangeNotification` tells the others too.
@discardableResult
public func CTFontManagerEnableAllUserFonts(_ postFontChangeNotification: Bool) -> Bool {
    let isNew = SystemFonts.shared.refresh()
    if isNew, postFontChangeNotification { SystemUser.notify(kCTFontManagerRegisteredFontsChangedNotification) }
    return isNew
}

/// Fonts that this program has added: where they came from and their numbers in the library.
private struct Registered: Sendable { var url: URL?; var fonts: [Int] }
private let registered = Mutex<[Registered]>([])
private func isRegistered(_ i: Int) -> Bool { registered.withLock { $0.contains { $0.fonts.contains(i) } } }

private func error(_ e: CTFontManagerError, _ url: URL? = nil) -> CFError {
    CFError(domain: kCTFontManagerErrorDomain, code: e.rawValue, urls: url.map { [$0] } ?? [])
}
private func visible(_ library: FontLibrary) -> [FontDescription] { library.fonts.filter { $0.isDrawable && !FamilyName($0.family).isHidden } }

public func CTFontManagerCopyAvailablePostScriptNames() -> [String] { Set(visible(SystemFonts.shared.library).map(\.postScriptName)).sorted() }
public func CTFontManagerCopyAvailableFontFamilyNames() -> [String] { FontCollection(in: .system).families.sorted { CTFontManagerCompareFontFamilyNames($0, $1) == .compareLessThan } }
public func CTFontManagerCopyAvailableFontURLs() -> [URL] {
    var seen: Set<String> = []
    return SystemFonts.shared.library.fonts.indices.compactMap { SystemFonts.shared.file($0)?.path }.filter { !$0.isEmpty && seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
}
public func CTFontManagerCompareFontFamilyNames(_ a: String, _ b: String, _ context: Any? = nil) -> CFComparisonResult { CFComparisonResult(rawValue: SystemUser.compare(a, b))! }

private func faces(_ data: [UInt8]) -> [Font] {
    var out: [Font] = [], n = 1
    if data.count > 12, data[0..<4].elementsEqual("ttcf".utf8) { n = Int(data[8]) << 24 | Int(data[9]) << 16 | Int(data[10]) << 8 | Int(data[11]) }
    for i in 0..<min(n, 1024) { if let f = try? Font(data: data, index: i) { out.append(f) } }
    return out
}
public func CTFontManagerCreateFontDescriptorsFromURL(_ fileURL: URL) -> [CTFontDescriptor]? {
    guard let data = SystemFile.contents(of: fileURL.path) else { return nil }
    let all = faces(data).map { CTFontDescriptor($0.descriptor.with($0.postScriptName)) }
    return all.isEmpty ? nil : all
}
extension FontDescriptor { fileprivate func with(_ name: String) -> FontDescriptor { with { $0.name = name; $0.size = nil } } }
/// The fonts can be used by their descriptors at once. Nobody else finds them: neither their names nor other fonts lead to them.
public func CTFontManagerCreateFontDescriptorsFromData(_ data: [UInt8]) -> [CTFontDescriptor] { faces(data).map { CTFontDescriptor(FontDescriptor($0.face.shaping.face)) } }
/// For files with several fonts, the first.
public func CTFontManagerCreateFontDescriptorFromData(_ data: [UInt8]) -> CTFontDescriptor? { (try? ShapingFace(data: data)).map { CTFontDescriptor(FontDescriptor($0)) } }
/// The same as `CTFontManagerCreateFontDescriptorFromData`. Core Text has another reader for fonts that come from strangers; here there is only one, and it is memory-safe.
public func CTFontManagerCreateMemorySafeFontDescriptorFromData(_ data: [UInt8]) -> CTFontDescriptor? { CTFontManagerCreateFontDescriptorFromData(data) }

/// Makes the fonts of a file known to this program. Only `.process` is possible: the other scopes belong to the system's own font service.
private func register(_ url: URL, _ scope: CTFontManagerScope) -> CFError? {
    guard scope == .process || scope == .none else { return error(.unsupportedScope, url) }
    if registered.withLock({ $0.contains { $0.url == url } }) { return error(.alreadyRegistered, url) }
    guard let data = SystemFile.contents(of: url.path) else { return error(.fileNotFound, url) }
    let all = faces(data)
    if all.isEmpty { return error(.unrecognizedFormat, url) }
    let numbers = all.enumerated().map { SystemFonts.shared.add($1.face.shaping.face, path: url.path, faceIndex: $0) }
    registered.withLock { $0.append(Registered(url: url, fonts: numbers)) }
    SystemUser.notify(kCTFontManagerRegisteredFontsChangedNotification)
    return nil
}
private func unregister(_ url: URL, _ scope: CTFontManagerScope) -> CFError? {
    guard scope == .process || scope == .none else { return error(.unsupportedScope, url) }
    let found = registered.withLock { r -> Registered? in r.firstIndex { $0.url == url }.map { r.remove(at: $0) } }
    guard let found else { return error(.notRegistered, url) }
    for i in found.fonts { SystemFonts.shared.remove(i) }
    SystemUser.notify(kCTFontManagerRegisteredFontsChangedNotification)
    return nil
}
public func CTFontManagerRegisterFontsForURL(_ fontURL: URL, _ scope: CTFontManagerScope, _ e: inout (any Error)?) -> Bool { e = register(fontURL, scope); return e == nil }
@discardableResult
public func CTFontManagerRegisterFontsForURL(_ fontURL: URL, _ scope: CTFontManagerScope, _: Never? = nil) -> Bool { register(fontURL, scope) == nil }
public func CTFontManagerUnregisterFontsForURL(_ fontURL: URL, _ scope: CTFontManagerScope, _ e: inout (any Error)?) -> Bool { e = unregister(fontURL, scope); return e == nil }
@discardableResult
public func CTFontManagerUnregisterFontsForURL(_ fontURL: URL, _ scope: CTFontManagerScope, _: Never? = nil) -> Bool { unregister(fontURL, scope) == nil }
@discardableResult
public func CTFontManagerRegisterFontsForURLs(_ fontURLs: [URL], _ scope: CTFontManagerScope, _ errors: inout [any Error]?) -> Bool { let all = fontURLs.compactMap { register($0, scope) }; errors = all.isEmpty ? nil : all; return all.isEmpty }
@discardableResult
public func CTFontManagerUnregisterFontsForURLs(_ fontURLs: [URL], _ scope: CTFontManagerScope, _ errors: inout [any Error]?) -> Bool { let all = fontURLs.compactMap { unregister($0, scope) }; errors = all.isEmpty ? nil : all; return all.isEmpty }
/// The handler gets the errors so far and whether that was all; it returns whether to go on.
public func CTFontManagerRegisterFontURLs(_ fontURLs: [URL], _ scope: CTFontManagerScope, _ enabled: Bool, _ handler: (([any Error], Bool) -> Bool)?) {
    for (i, u) in fontURLs.enumerated() { let e = register(u, scope); if handler?(e.map { [$0] } ?? [], i == fontURLs.count - 1) == false { return } }
}
public func CTFontManagerUnregisterFontURLs(_ fontURLs: [URL], _ scope: CTFontManagerScope, _ handler: (([any Error], Bool) -> Bool)?) {
    for (i, u) in fontURLs.enumerated() { let e = unregister(u, scope); if handler?(e.map { [$0] } ?? [], i == fontURLs.count - 1) == false { return } }
}
private func urls(_ d: [CTFontDescriptor]) -> [URL] { d.compactMap { CTFontDescriptorCopyAttribute($0, kCTFontURLAttribute) as? URL } }
public func CTFontManagerRegisterFontDescriptors(_ descriptors: [CTFontDescriptor], _ scope: CTFontManagerScope, _ enabled: Bool, _ handler: (([any Error], Bool) -> Bool)?) { CTFontManagerRegisterFontURLs(urls(descriptors), scope, enabled, handler) }
public func CTFontManagerUnregisterFontDescriptors(_ descriptors: [CTFontDescriptor], _ scope: CTFontManagerScope, _ handler: (([any Error], Bool) -> Bool)?) { CTFontManagerUnregisterFontURLs(urls(descriptors), scope, handler) }
/// Fonts are looked for in a folder, by name with or without an extension; without a folder, among the program's own resources.
public func CTFontManagerRegisterFontsWithAssetNames(_ names: [String], _ folder: URL?, _ scope: CTFontManagerScope, _ enabled: Bool, _ handler: (([any Error], Bool) -> Bool)?) {
    let folder = folder?.path ?? SystemFile.resources
    for (i, n) in names.enumerated() {
        let path = ["", ".ttf", ".otf", ".ttc"].lazy.map { "\(folder)/\(n)\($0)" }.first(where: SystemFile.exists)
        let e = path.map { register(URL(fileURLWithPath: $0), scope) } ?? error(.assetNotFound)
        if handler?(e.map { [$0] } ?? [], i == names.count - 1) == false { return }
    }
}
public func CTFontManagerCopyRegisteredFontDescriptors(_ scope: CTFontManagerScope, _ enabled: Bool) -> [CTFontDescriptor] {
    guard scope == .process, enabled else { return [] }
    let library = SystemFonts.shared.library
    return registered.withLock { $0.flatMap(\.fonts) }.map { CTFontDescriptor(FontDescriptor(name: library.fonts[$0].postScriptName)) }
}
/// Fonts can't be switched off one by one; take them away instead.
public func CTFontManagerEnableFontDescriptors(_ descriptors: [CTFontDescriptor], _ enable: Bool) { if !enable { CTFontManagerUnregisterFontDescriptors(descriptors, .process, nil) } }
public func CTFontManagerGetScopeForURL(_ fontURL: URL) -> CTFontManagerScope {
    if registered.withLock({ $0.contains { $0.url == fontURL } }) { return .process }
    return SystemFonts.shared.library.fonts.indices.contains { SystemFonts.shared.file($0)?.path == fontURL.path } ? .persistent : .none
}
public func CTFontManagerIsSupportedFont(_ fontURL: URL) -> Bool { SystemFile.contents(of: fontURL.path).map { !faces($0).isEmpty } ?? false }
/// Nobody is asked for fonts that are missing; the handler gets those descriptors that nothing fits.
public func CTFontManagerRequestFonts(_ descriptors: [CTFontDescriptor], _ completion: ([CTFontDescriptor]) -> Void) { completion(descriptors.filter { $0.descriptor.matches(in: .system).isEmpty }) }
/// There is no activation: fonts are there as soon as their files are.
public func CTFontManagerSetAutoActivationSetting(_ bundleIdentifier: String?, _ setting: CTFontManagerAutoActivationSetting) {}
public func CTFontManagerGetAutoActivationSetting(_ bundleIdentifier: String?) -> CTFontManagerAutoActivationSetting { .disabled }
public func CTFontManagerRegisterGraphicsFont(_ font: CGFont, _: Never? = nil) -> Bool {
    let f = CTFontCreateWithGraphicsFont(font, 12, nil, nil).font
    guard f.postScriptName == font.postScriptName else { return false }
    if f.descriptor.index != nil { return true }
    let i = SystemFonts.shared.add(f.face.shaping.face)
    registered.withLock { $0.append(Registered(url: nil, fonts: [i])) }
    return true
}
public func CTFontManagerUnregisterGraphicsFont(_ font: CGFont, _: Never? = nil) -> Bool {
    let library = SystemFonts.shared.library, name = font.postScriptName
    let found = registered.withLock { r -> Registered? in r.firstIndex { $0.url == nil && $0.fonts.contains { library.fonts[$0].postScriptName == name } }.map { r.remove(at: $0) } }
    for i in found?.fonts ?? [] { SystemFonts.shared.remove(i) }
    return found != nil
}
