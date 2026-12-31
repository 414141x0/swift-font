// FontCoreText/Attributes.swift
// Attributed strings, and the styles they refer to.

import CG
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontText
import FontUnicode

/// Goes from UTF-16 positions, as Core Text counts them, to UTF-8 ones and back.
struct Positions {
    /// Empty when all characters are ASCII and both are the same.
    private var bytes: [Int32] = []
    let count: Int
    init(_ text: String) {
        count = text.utf16.count
        if text.utf8.count == count { return }
        bytes.reserveCapacity(count + 1)
        var at: Int32 = 0
        for c in text.unicodeScalars {
            for _ in 0..<UTF16.width(c) { bytes.append(at) }
            at += Int32(UTF8.width(c))
        }
        bytes.append(at)
    }
    func byte(_ i: Int) -> Int { bytes.isEmpty ? min(max(i, 0), count) : Int(bytes[min(max(i, 0), bytes.count - 1)]) }
    func unit(_ byte: Int) -> Int {
        if bytes.isEmpty { return byte }
        return partitionPoint(bytes.count) { bytes[$0] < byte }
    }
    func range(_ r: Range<Int>) -> CFRange { let a = unit(r.lowerBound); return CFRange(location: a, length: unit(r.upperBound) - a) }
    /// A length of 0 means everything from there on.
    func bytes(_ r: CFRange) -> Range<Int> {
        let a = min(max(r.location, 0), count), b = r.length == 0 ? count : min(max(a, a + r.length), count)
        return byte(a)..<byte(b)
    }
}

/// An attributed string as the rest of SwiftFont sees it.
struct Source {
    var text: AttributedText
    let positions: Positions
    /// What each run was given, by its tag.
    var dictionaries: [[String: Any]]

    init(_ s: CFAttributedString) {
        let string = s.string, runs = s.runs
        if runs.count < 2 {
            // Most texts look the same from start to end.
            let all = runs.first?.attributes ?? [:], (look, paragraph) = Self.attributes(all, tag: 0)
            self = Source(text: AttributedText(string, look, paragraph: paragraph.style), positions: Positions(string), dictionaries: [all])
        } else { self = Source(string, runs) }
    }
    private init(text: consuming AttributedText, positions: consuming Positions, dictionaries: consuming [[String: Any]]) {
        self.text = text; self.positions = positions; self.dictionaries = dictionaries
    }
    private init(_ string: String, _ runs: [(end: Int, attributes: [String: Any])]) {
        positions = Positions(string)
        text = AttributedText("", TextAttributes(defaultFont.font))
        var paragraphs: [(Range<Int>, CTParagraphStyle)] = []
        let bytes = Array(string.utf8)
        dictionaries = []
        var at = 0
        for run in runs {
            let range = at..<positions.byte(run.end)
            at = range.upperBound
            let (look, paragraph) = Self.attributes(run.attributes, tag: dictionaries.count)
            dictionaries.append(run.attributes)
            text.append(String(decoding: bytes[range], as: UTF8.self), look)
            paragraphs.append((range, paragraph))
        }
        for (range, style) in paragraphs { text.updateParagraphs(range) { $0 = style.style } }
    }

    static func color(_ v: Any?) -> RGBA? {
        guard let c = (v as? CGColor)?.converted(to: .init(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, c.count == 4 else { return nil }
        return RGBA(Float(c[0]), Float(c[1]), Float(c[2]), Float(c[3]))
    }

    /// What attributes can be about. Texts have few of them, so it is quicker to ask what each one is than to look for all that there could be.
    private enum Kind {
        case font, color, contextColor, background, kern, tracking, ligature, strokeWidth, strokeColor, underline, underlineColor, strikethrough, strikethroughColor, superscript, baseline
        case verticalForms, horizontalInVertical, language, directions, glyph, ruby, delegate, paragraph
    }
    private static let kinds: [String: Kind] = [
        kCTFontAttributeName: .font, kCTForegroundColorAttributeName: .color, kCTForegroundColorFromContextAttributeName: .contextColor, kCTBackgroundColorAttributeName: .background,
        kCTKernAttributeName: .kern, kCTTrackingAttributeName: .tracking, kCTLigatureAttributeName: .ligature, kCTStrokeWidthAttributeName: .strokeWidth, kCTStrokeColorAttributeName: .strokeColor,
        kCTUnderlineStyleAttributeName: .underline, kCTUnderlineColorAttributeName: .underlineColor,
        // AppKit's and UIKit's names for what Core Text leaves to them.
        "NSStrikethrough": .strikethrough, "NSStrikethroughColor": .strikethroughColor,
        kCTSuperscriptAttributeName: .superscript, kCTBaselineOffsetAttributeName: .baseline, kCTVerticalFormsAttributeName: .verticalForms, kCTHorizontalInVerticalFormsAttributeName: .horizontalInVertical,
        kCTLanguageAttributeName: .language, kCTWritingDirectionAttributeName: .directions, kCTGlyphInfoAttributeName: .glyph, kCTRubyAnnotationAttributeName: .ruby, kCTRunDelegateAttributeName: .delegate,
        kCTParagraphStyleAttributeName: .paragraph,
    ]

    private static func attributes(_ all: [String: Any], tag: Int) -> (TextAttributes, CTParagraphStyle) {
        let font = all[kCTFontAttributeName] as? CTFont
        var a = TextAttributes((font ?? defaultFont).font), paragraph = CTParagraphStyle.standard, isContextColor = false, tracking: Float?
        a.orientation = .sideways
        a.tag = tag
        // Much text has a font and nothing else.
        if all.count == (font == nil ? 0 : 1) { return (a, paragraph) }
        for (name, v) in all {
            guard let kind = kinds[name] else { continue }
            switch kind {
            case .font: break
            case .color: a.foregroundColor = color(v)
            case .contextColor: isContextColor = number(v) ?? 0 != 0
            case .background: a.backgroundColor = color(v)
            case .kern: if let k = number(v) { a.tracking = Float(k); a.isKerned = k != 0 }
            case .tracking: tracking = number(v).map { Float($0) }
            case .ligature: if let l = number(v) { a.ligatures = l == 0 ? .none : l == 1 ? .standard : .all }
            case .strokeWidth: a.strokeWidth = Float(number(v) ?? 0)
            case .strokeColor: a.strokeColor = color(v)
            case .underline: if let u = number(v), u != 0 { a.underline = underline(Int(u)) }
            case .underlineColor: a.underlineColor = color(v)
            case .strikethrough: if let u = number(v), u != 0 { a.strikethrough = underline(Int(u)) }
            case .strikethroughColor: a.strikethroughColor = color(v)
            // Only for fonts that have such glyphs; others stay as they are.
            case .superscript: if let s = number(v), s != 0 { a.features.append(FontFeature(Tag(ascii: s > 0 ? "sups" : "subs"))) }
            case .baseline: a.baselineOffset = Float(number(v) ?? 0)
            case .verticalForms: if number(v) ?? 0 != 0 { a.orientation = .mixed }
            case .horizontalInVertical: a.horizontalInVertical = Int(number(v) ?? 0)
            case .language: if let l = v as? String { a.language = LanguageTag(l) }
            case .directions:
                guard let w = v as? [Any] else { break }
                a.directions = w.compactMap { number($0) }.map { switch Int($0) & 3 { case 0: .leftToRight; case 1: .rightToLeft; case 2: .leftToRightOverride; default: .rightToLeftOverride } }
            case .glyph: if let g = v as? CTGlyphInfo { a.glyph = GlyphID(rawValue: UInt32(g.glyph)) }
            case .ruby: if let r = v as? CTRubyAnnotation { a.ruby = r.ruby }
            case .delegate: if let r = v as? CTRunDelegate { a.delegate = RunDelegate(r.box) }
            case .paragraph: if let p = v as? CTParagraphStyle { paragraph = p }
            }
        }
        if let tracking { a.tracking = tracking }
        if isContextColor { a.foregroundColor = contextColor }
        return (a, paragraph)
    }

    private static func underline(_ v: Int) -> UnderlineStyle {
        let lines: UnderlineStyle.Lines = v & 0xF == 9 ? .double : v & 0xF == 2 ? .thick : .single
        let pattern: UnderlineStyle.Pattern = switch v >> 8 & 7 { case 1: .dot; case 2: .dash; case 3: .dashDot; case 4: .dashDotDot; default: .solid }
        return UnderlineStyle(lines, pattern)
    }
}

// MARK: - Paragraph styles

/// A setting for `CTParagraphStyleCreate`. The value is a number, one of the enumerations, or an array of `CTTextTab`.
public struct CTParagraphStyleSetting {
    public var spec: CTParagraphStyleSpecifier
    public var value: Any
    public init(spec: CTParagraphStyleSpecifier, value: Any) { self.spec = spec; self.value = value }
}

extension CTParagraphStyle {
    /// What text without a style gets: twelve tab stops, 28 points apart.
    static let standard: CTParagraphStyle = {
        var s = ParagraphStyle()
        s.tabStops = (1...12).map { TabStop(at: Float($0) * 28) }
        s.tabInterval = 0
        return CTParagraphStyle(s, .natural, .byWordWrapping, [])
    }()

    func value(_ spec: CTParagraphStyleSpecifier) -> Any {
        let s = style
        return switch spec {
        case .alignment: alignment
        case .firstLineHeadIndent: CGFloat(s.firstLineIndent + s.startIndent)
        case .headIndent: CGFloat(s.startIndent)
        case .tailIndent: CGFloat(s.endIndent == 0 ? 0 : -s.endIndent)
        case .tabStops: s.tabStops.map { t in CTTextTab(t.alignment == .start ? .left : t.alignment == .center ? .center : .right, Double(t.position), [:]) }
        case .defaultTabInterval: CGFloat(s.tabInterval)
        case .lineBreakMode: lineBreakMode
        case .lineHeightMultiple: CGFloat(s.lineHeightMultiple)
        case .maximumLineHeight: CGFloat(s.maximumLineHeight)
        case .minimumLineHeight: CGFloat(s.minimumLineHeight)
        case .lineSpacing, .lineSpacingAdjustment: CGFloat(s.lineSpacing)
        case .paragraphSpacing: CGFloat(s.spacingAfter)
        case .paragraphSpacingBefore: CGFloat(s.spacingBefore)
        case .baseWritingDirection: s.direction == .rightToLeft ? CTWritingDirection.rightToLeft : s.direction == .leftToRight ? .leftToRight : .natural
        case .maximumLineSpacing: s.maximumLineSpacing == .infinity ? CGFloat(10_000_000) : CGFloat(s.maximumLineSpacing)
        case .minimumLineSpacing: CGFloat(s.minimumLineSpacing)
        case .lineBoundsOptions: lineBounds
        }
    }
}

public func CTParagraphStyleCreate(_ settings: [CTParagraphStyleSetting]? = nil, _ settingCount: Int? = nil) -> CTParagraphStyle {
    var s = CTParagraphStyle.standard.style, alignment = CTTextAlignment.natural, mode = CTLineBreakMode.byWordWrapping, bounds: CTLineBoundsOptions = [], first: Float?
    for v in (settings ?? []).prefix(settingCount ?? .max) {
        let n = number(v.value).map { Float($0) } ?? 0, code = number(v.value).map { Int($0) }
        switch v.spec {
        case .alignment: alignment = v.value as? CTTextAlignment ?? code.flatMap { CTTextAlignment(rawValue: UInt8(clamping: $0)) } ?? .natural
        case .firstLineHeadIndent: first = n
        case .headIndent: s.startIndent = n
        case .tailIndent: s.endIndent = -n
        case .tabStops:
            s.tabStops = (v.value as? [CTTextTab] ?? []).map {
                let ends = $0.options[kCTTabColumnTerminatorsAttributeName] != nil
                return TabStop(at: Float($0.location), $0.alignment == .right ? (ends ? .decimal : .end) : $0.alignment == .center ? .center : .start)
            }.sorted { $0.position < $1.position }
        case .defaultTabInterval: s.tabInterval = n
        case .lineBreakMode: mode = v.value as? CTLineBreakMode ?? code.flatMap { CTLineBreakMode(rawValue: UInt8(clamping: $0)) } ?? .byWordWrapping
        case .lineHeightMultiple: s.lineHeightMultiple = n
        case .maximumLineHeight: s.maximumLineHeight = n
        case .minimumLineHeight: s.minimumLineHeight = n
        case .lineSpacing, .lineSpacingAdjustment: s.lineSpacing = n
        case .paragraphSpacing: s.spacingAfter = n
        case .paragraphSpacingBefore: s.spacingBefore = n
        case .baseWritingDirection:
            let d = v.value as? CTWritingDirection ?? code.flatMap { CTWritingDirection(rawValue: Int8(clamping: $0)) } ?? .natural
            s.direction = d == .rightToLeft ? .rightToLeft : d == .leftToRight ? .leftToRight : .invalid
        case .maximumLineSpacing: s.maximumLineSpacing = n
        case .minimumLineSpacing: s.minimumLineSpacing = n
        case .lineBoundsOptions: bounds = v.value as? CTLineBoundsOptions ?? code.map { CTLineBoundsOptions(rawValue: UInt(clamping: $0)) } ?? []
        }
    }
    // Ours counts from the other lines, theirs from the edge.
    s.firstLineIndent = (first ?? 0) - s.startIndent
    switch alignment { case .left: s.alignment = .left; case .right: s.alignment = .right; case .center: s.alignment = .center; case .justified: s.alignment = .justified; case .natural: s.alignment = .start }
    switch mode {
    case .byWordWrapping: s.wrapping = .greedy
    case .byCharWrapping: s.wrapping = .characters
    case .byClipping: s.wrapping = .none
    case .byTruncatingHead: s.wrapping = .none; s.truncation = .start
    case .byTruncatingTail: s.wrapping = .none; s.truncation = .end
    case .byTruncatingMiddle: s.wrapping = .none; s.truncation = .middle
    }
    return CTParagraphStyle(s, alignment, mode, bounds)
}
public func CTParagraphStyleCreateCopy(_ style: CTParagraphStyle) -> CTParagraphStyle {
    let copy = CTParagraphStyle(style.style, style.alignment, style.lineBreakMode, style.lineBounds)
    CTParagraphStyleSetCompositionLanguage(copy, CTParagraphStyleGetCompositionLanguage(style))
    return copy
}
/// Whose rules the paragraph's punctuation is set by. This changes the style itself, for all who have it. The value is only kept: lines look the same with each.
public func CTParagraphStyleSetCompositionLanguage(_ style: CTParagraphStyle, _ language: CTCompositionLanguage) { style.composition.withLock { $0 = language } }
public func CTParagraphStyleGetCompositionLanguage(_ style: CTParagraphStyle) -> CTCompositionLanguage { style.composition.withLock { $0 } }
/// The value of a setting, in the type that suits it.
public func CTParagraphStyleGetValueForSpecifier(_ style: CTParagraphStyle, _ spec: CTParagraphStyleSpecifier) -> Any { style.value(spec) }
/// Puts the value into `value` if it has the right type, and says whether it did.
@discardableResult
public func CTParagraphStyleGetValueForSpecifier<T>(_ style: CTParagraphStyle, _ spec: CTParagraphStyleSpecifier, _ valueBufferSize: Int = MemoryLayout<T>.size, _ value: inout T) -> Bool {
    let v = style.value(spec)
    if let v = v as? T { value = v; return true }
    guard let n = number(v), let t = (Float(n) as? T) ?? (n as? T) else { return false }
    value = t
    return true
}

public func CTTextTabCreate(_ alignment: CTTextAlignment, _ location: Double, _ options: [String: Any]? = nil) -> CTTextTab { CTTextTab(alignment, location, options ?? [:]) }
public func CTTextTabGetAlignment(_ tab: CTTextTab) -> CTTextAlignment { tab.alignment }
public func CTTextTabGetLocation(_ tab: CTTextTab) -> Double { tab.location }
public func CTTextTabGetOptions(_ tab: CTTextTab) -> [String: Any]? { tab.options.isEmpty ? nil : tab.options }

// MARK: - Glyphs, delegates and annotations

public func CTGlyphInfoCreateWithGlyphName(_ glyphName: String, _ font: CTFont, _ baseString: String) -> CTGlyphInfo? {
    font.font.glyph(named: glyphName).map { CTGlyphInfo(CGGlyph($0.rawValue), glyphName, 0, .identityMapping, baseString) }
}
public func CTGlyphInfoCreateWithGlyph(_ glyph: CGGlyph, _ font: CTFont, _ baseString: String) -> CTGlyphInfo? {
    CTGlyphInfo(glyph, font.font.name(of: GlyphID(rawValue: UInt32(glyph))), 0, .identityMapping, baseString)
}
/// The number is taken for a glyph's, which is right in fonts made for that collection with all of its glyphs.
public func CTGlyphInfoCreateWithCharacterIdentifier(_ cid: CGFontIndex, _ collection: CTCharacterCollection, _ baseString: String) -> CTGlyphInfo? {
    CTGlyphInfo(cid, nil, cid, collection, baseString)
}
public func CTGlyphInfoGetGlyphName(_ info: CTGlyphInfo) -> String? { info.name }
public func CTGlyphInfoGetGlyph(_ info: CTGlyphInfo) -> CGGlyph { info.glyph }
public func CTGlyphInfoGetCharacterIdentifier(_ info: CTGlyphInfo) -> CGFontIndex { info.identifier }
public func CTGlyphInfoGetCharacterCollection(_ info: CTGlyphInfo) -> CTCharacterCollection { info.collection }

public func CTRunDelegateCreate(_ callbacks: CTRunDelegateCallbacks, _ refCon: Any? = nil) -> CTRunDelegate? { CTRunDelegate(callbacks, refCon) }
public func CTRunDelegateCreate(_ callbacks: inout CTRunDelegateCallbacks, _ refCon: Any? = nil) -> CTRunDelegate? { CTRunDelegate(callbacks, refCon) }
public func CTRunDelegateGetRefCon(_ delegate: CTRunDelegate) -> Any? { delegate.refCon }

private func ruby(_ a: CTRubyAlignment, _ o: CTRubyOverhang) -> RubyAnnotation {
    RubyAnnotation("", alignment: RubyAnnotation.Alignment(rawValue: a.rawValue) ?? .automatic, overhang: RubyAnnotation.Overhang(rawValue: o.rawValue) ?? .automatic)
}
/// `text` holds the annotations for each `CTRubyPosition`, in order.
public func CTRubyAnnotationCreate(_ alignment: CTRubyAlignment, _ overhang: CTRubyOverhang, _ sizeFactor: CGFloat, _ text: [String?]) -> CTRubyAnnotation {
    var r = ruby(alignment, overhang)
    r.sizeFactor = Float(sizeFactor)
    for p in RubyAnnotation.Position.allCases { r[p] = Int(p.rawValue) < text.count ? text[Int(p.rawValue)] : nil }
    return CTRubyAnnotation(r)
}
public func CTRubyAnnotationCreateWithAttributes(_ alignment: CTRubyAlignment, _ overhang: CTRubyOverhang, _ position: CTRubyPosition, _ string: String, _ attributes: [String: Any]) -> CTRubyAnnotation {
    var r = ruby(alignment, overhang)
    for p in RubyAnnotation.Position.allCases { r[p] = p.rawValue == position.rawValue ? string : nil }
    if let f = number(attributes[kCTRubyAnnotationSizeFactorAttributeName]) { r.sizeFactor = Float(f) }
    r.scalesToFit = number(attributes[kCTRubyAnnotationScaleToFitAttributeName]) ?? 0 != 0
    r.font = (attributes[kCTFontAttributeName] as? CTFont)?.font
    r.color = Source.color(attributes[kCTForegroundColorAttributeName])
    return CTRubyAnnotation(r)
}
public func CTRubyAnnotationCreateCopy(_ ruby: CTRubyAnnotation) -> CTRubyAnnotation { ruby }
public func CTRubyAnnotationGetAlignment(_ ruby: CTRubyAnnotation) -> CTRubyAlignment { CTRubyAlignment(rawValue: ruby.ruby.alignment.rawValue) ?? .auto }
public func CTRubyAnnotationGetOverhang(_ ruby: CTRubyAnnotation) -> CTRubyOverhang { CTRubyOverhang(rawValue: ruby.ruby.overhang.rawValue) ?? .auto }
public func CTRubyAnnotationGetSizeFactor(_ ruby: CTRubyAnnotation) -> CGFloat { CGFloat(ruby.ruby.sizeFactor) }
public func CTRubyAnnotationGetTextForPosition(_ ruby: CTRubyAnnotation, _ position: CTRubyPosition) -> String? { ruby.ruby[RubyAnnotation.Position(rawValue: position.rawValue)!] }
