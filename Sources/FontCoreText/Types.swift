// FontCoreText/Types.swift
// Core Text's types under their own names, so that code written for it needs little more than another `import`.
//
// What takes pointers there takes arrays, optional values and `inout` parameters here, and `&buffer` works as before.
// Strings, dictionaries and numbers are Swift's. Everything works with SwiftFont's own code underneath.

import CG
import FontCore
import FontGraphics
import FontLayout
import FontShaper
import FontText
import FontUnicode

public final class CTFont: Sendable, Hashable, CustomStringConvertible {
    /// The same font for use with the rest of SwiftFont.
    public let font: Font
    public let uiType: CTFontUIFontType
    public init(_ font: Font, uiType: CTFontUIFontType = .none) { self.font = font; self.uiType = uiType }
    public static func == (a: CTFont, b: CTFont) -> Bool { a === b || a.font == b.font }
    public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(font.face)); h.combine(font.size) }
    public var description: String { "CTFont(\(font.postScriptName), \(font.size))" }
}

public final class CTFontDescriptor: Sendable, Hashable, CustomStringConvertible {
    public let descriptor: FontDescriptor
    public init(_ d: FontDescriptor) { descriptor = d }
    public static func == (a: CTFontDescriptor, b: CTFontDescriptor) -> Bool { a === b || a.descriptor == b.descriptor }
    public func hash(into h: inout Hasher) { h.combine(descriptor.name); h.combine(descriptor.family); h.combine(descriptor.size) }
    public var description: String { "CTFontDescriptor(\(CTFontDescriptorCopyAttributes(self)))" }
}

public class CTFontCollection {
    var collection: FontCollection
    init(_ c: FontCollection) { collection = c }
}
public final class CTMutableFontCollection: CTFontCollection {}

public final class CTParagraphStyle: Sendable, Hashable {
    public let style: ParagraphStyle
    let alignment: CTTextAlignment
    let lineBreakMode: CTLineBreakMode
    let lineBounds: CTLineBoundsOptions
    init(_ s: ParagraphStyle, _ a: CTTextAlignment, _ l: CTLineBreakMode, _ b: CTLineBoundsOptions) { style = s; alignment = a; lineBreakMode = l; lineBounds = b }
    public static func == (a: CTParagraphStyle, b: CTParagraphStyle) -> Bool { a === b || a.style == b.style && a.alignment == b.alignment && a.lineBreakMode == b.lineBreakMode && a.lineBounds == b.lineBounds }
    public func hash(into h: inout Hasher) { h.combine(alignment); h.combine(lineBreakMode); h.combine(style.firstLineIndent); h.combine(style.startIndent) }
}

public final class CTTextTab {
    let alignment: CTTextAlignment, location: Double, options: [String: Any]
    init(_ a: CTTextAlignment, _ l: Double, _ o: [String: Any]) { alignment = a; location = l; options = o }
}
public final class CTGlyphInfo: Sendable {
    let glyph: CGGlyph, name: String?, identifier: CGFontIndex, collection: CTCharacterCollection, base: String
    init(_ g: CGGlyph, _ n: String?, _ i: CGFontIndex, _ c: CTCharacterCollection, _ b: String) { glyph = g; name = n; identifier = i; collection = c; base = b }
}
public final class CTRubyAnnotation: Sendable {
    let ruby: RubyAnnotation
    init(_ r: RubyAnnotation) { ruby = r }
}

public typealias CTRunDelegateDeallocateCallback = (Any?) -> Void
public typealias CTRunDelegateGetAscentCallback = (Any?) -> CGFloat
public typealias CTRunDelegateGetDescentCallback = (Any?) -> CGFloat
public typealias CTRunDelegateGetWidthCallback = (Any?) -> CGFloat
public let kCTRunDelegateVersion1 = 1
public let kCTRunDelegateCurrentVersion = 1
/// `refCon` can be any value; there is no pointer to keep alive.
public struct CTRunDelegateCallbacks {
    public var version: Int
    public var dealloc: CTRunDelegateDeallocateCallback
    public var getAscent: CTRunDelegateGetAscentCallback
    public var getDescent: CTRunDelegateGetDescentCallback
    public var getWidth: CTRunDelegateGetWidthCallback
    public init(version: Int = kCTRunDelegateVersion1, dealloc: @escaping CTRunDelegateDeallocateCallback = { _ in }, getAscent: @escaping CTRunDelegateGetAscentCallback,
                getDescent: @escaping CTRunDelegateGetDescentCallback, getWidth: @escaping CTRunDelegateGetWidthCallback) {
        self.version = version; self.dealloc = dealloc; self.getAscent = getAscent; self.getDescent = getDescent; self.getWidth = getWidth
    }
}
public final class CTRunDelegate {
    let callbacks: CTRunDelegateCallbacks, refCon: Any?
    init(_ c: CTRunDelegateCallbacks, _ r: Any?) { callbacks = c; refCon = r }
    deinit { callbacks.dealloc(refCon) }
    var box: InlineBox {
        InlineBox(width: Float(callbacks.getWidth(refCon)), ascent: Float(callbacks.getAscent(refCon)), descent: Float(callbacks.getDescent(refCon)))
    }
}

// MARK: - Choices

public struct CTFontOptions: OptionSet, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let preventAutoActivation = CTFontOptions(rawValue: 1), preventAutoDownload = CTFontOptions(rawValue: 2), preferSystemFont = CTFontOptions(rawValue: 4)
}
public struct CTFontTableOptions: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let excludeSynthetic = CTFontTableOptions(rawValue: 1)
}
public typealias CTFontTableTag = UInt32
public struct CTFontCollectionCopyOptions: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let unique = CTFontCollectionCopyOptions(rawValue: 1), standardSort = CTFontCollectionCopyOptions(rawValue: 2)
}
public enum CTFontOrientation: UInt32, Sendable { case `default` = 0, horizontal = 1, vertical = 2 }
public enum CTFontFormat: UInt32, Sendable { case unrecognized = 0, openTypePostScript = 1, openTypeTrueType = 2, trueType = 3, postScript = 4, bitmap = 5 }
public enum CTFontDescriptorMatchingState: UInt32, Sendable {
    case didBegin, didFinish, willBeginQuerying, stalled, willBeginDownloading, downloading, didFinishDownloading, didMatch, didFailWithError
}
public typealias CTFontDescriptorProgressHandler = (CTFontDescriptorMatchingState, [String: Any]) -> Bool
public enum CTFontManagerScope: UInt32, Sendable {
    case none = 0, process = 1, persistent = 2, session = 3
    public static let user = CTFontManagerScope.persistent
}
public enum CTFontManagerAutoActivationSetting: UInt32, Sendable { case `default` = 0, disabled = 1, enabled = 2, promptUser = 3 }
public enum CTFontManagerError: Int, Error, Sendable {
    case fileNotFound = 101, insufficientPermissions = 102, unrecognizedFormat = 103, invalidFontData = 104, alreadyRegistered = 105, exceededResourceLimit = 106, assetNotFound = 107
    case notRegistered = 201, inUse = 202, systemRequired = 203
    case registrationFailed = 301, missingEntitlement = 302, insufficientInfo = 303, cancelledByUser = 304, duplicatedName = 305, invalidFilePath = 306, unsupportedScope = 307
}
public typealias CTFontSymbolicTraits = FontTraits
extension FontTraits {
    public static let traitItalic = FontTraits.italic, traitBold = FontTraits.bold, traitExpanded = FontTraits.expanded, traitCondensed = FontTraits.condensed
    public static let traitMonoSpace = FontTraits.monospaced, traitVertical = FontTraits.vertical, traitUIOptimized = FontTraits.optimizedForUI
    public static let traitColorGlyphs = FontTraits.colorGlyphs, traitComposite = FontTraits.composite, traitClassMask = FontTraits(rawValue: 15 << 28)
}
public let kCTFontClassMaskShift = 28
public typealias CTFontStylisticClass = FontTraits
public enum CTFrameProgression: UInt32, Sendable { case topToBottom = 0, rightToLeft = 1, leftToRight = 2 }
public enum CTFramePathFillRule: UInt32, Sendable { case evenOdd = 0, windingNumber = 1 }
public enum CTCharacterCollection: UInt16, Sendable { case identityMapping = 0, adobeCNS1 = 1, adobeGB1 = 2, adobeJapan1 = 3, adobeJapan2 = 4, adobeKorea1 = 5 }
public struct CTLineBoundsOptions: OptionSet, Hashable, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let excludeTypographicLeading = CTLineBoundsOptions(rawValue: 1), excludeTypographicShifts = CTLineBoundsOptions(rawValue: 2), useHangingPunctuation = CTLineBoundsOptions(rawValue: 4)
    public static let useGlyphPathBounds = CTLineBoundsOptions(rawValue: 8), useOpticalBounds = CTLineBoundsOptions(rawValue: 16), includeLanguageExtents = CTLineBoundsOptions(rawValue: 32)
}
public enum CTLineTruncationType: UInt32, Sendable { case start = 0, end = 1, middle = 2 }
public enum CTTextAlignment: UInt8, Sendable { case left = 0, right = 1, center = 2, justified = 3, natural = 4 }
public enum CTLineBreakMode: UInt8, Sendable { case byWordWrapping = 0, byCharWrapping = 1, byClipping = 2, byTruncatingHead = 3, byTruncatingTail = 4, byTruncatingMiddle = 5 }
public enum CTWritingDirection: Int8, Sendable { case natural = -1, leftToRight = 0, rightToLeft = 1 }
public let kCTWritingDirectionEmbedding = 0 << 1
public let kCTWritingDirectionOverride = 1 << 1
public enum CTParagraphStyleSpecifier: UInt32, Sendable {
    case alignment = 0, firstLineHeadIndent, headIndent, tailIndent, tabStops, defaultTabInterval, lineBreakMode, lineHeightMultiple, maximumLineHeight, minimumLineHeight
    case lineSpacing, paragraphSpacing, paragraphSpacingBefore, baseWritingDirection, maximumLineSpacing, minimumLineSpacing, lineSpacingAdjustment, lineBoundsOptions
}
public enum CTRubyAlignment: UInt8, Sendable { case invalid = 255, auto = 0, start = 1, center = 2, end = 3, distributeLetter = 4, distributeSpace = 5, lineEdge = 6 }
public enum CTRubyOverhang: UInt8, Sendable { case invalid = 255, auto = 0, start = 1, end = 2, none = 3 }
public enum CTRubyPosition: UInt8, Sendable, CaseIterable { case before = 0, after = 1, interCharacter = 2, inline = 3 }
public struct CTRunStatus: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let rightToLeft = CTRunStatus(rawValue: 1), nonMonotonic = CTRunStatus(rawValue: 2), hasNonIdentityMatrix = CTRunStatus(rawValue: 4)
}
public struct CTUnderlineStyle: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    public static let single = CTUnderlineStyle(rawValue: 1), thick = CTUnderlineStyle(rawValue: 2), double = CTUnderlineStyle(rawValue: 9)
}
public struct CTUnderlineStyleModifiers: OptionSet, Sendable {
    public let rawValue: Int32
    public init(rawValue: Int32) { self.rawValue = rawValue }
    public static let patternDot = CTUnderlineStyleModifiers(rawValue: 0x100), patternDash = CTUnderlineStyleModifiers(rawValue: 0x200)
    public static let patternDashDot = CTUnderlineStyleModifiers(rawValue: 0x300), patternDashDotDot = CTUnderlineStyleModifiers(rawValue: 0x400)
}
public enum CTFontUIFontType: UInt32, Sendable, CaseIterable {
    case none = 0xFFFF_FFFF
    case user = 0, userFixedPitch, system, emphasizedSystem, smallSystem, smallEmphasizedSystem, miniSystem, miniEmphasizedSystem, views, application, label, menuTitle, menuItem, menuItemMark
    case menuItemCmdKey, windowTitle, pushButton, utilityWindowTitle, alertHeader, systemDetail, emphasizedSystemDetail, toolbar, smallToolbar, message, palette, toolTip, controlContent
}

// MARK: - Conversions

extension CGAffineTransform {
    init(_ t: AffineTransform2D) { self.init(a: CGFloat(t.xx), b: CGFloat(t.yx), c: CGFloat(t.xy), d: CGFloat(t.yy), tx: CGFloat(t.dx), ty: CGFloat(t.dy)) }
}
extension AffineTransform2D {
    init(_ t: CGAffineTransform) { self.init(xx: Float(t.a), yx: Float(t.b), xy: Float(t.c), yy: Float(t.d), dx: Float(t.tx), dy: Float(t.ty)) }
}
extension CGRect {
    init(_ r: Rect2D) { self.init(x: CGFloat(r.minX), y: CGFloat(r.minY), width: CGFloat(r.maxX - r.minX), height: CGFloat(r.maxY - r.minY)) }
}
extension CGPoint {
    init(_ p: Point2D) { self.init(x: CGFloat(p.x), y: CGFloat(p.y)) }
}

/// Numbers out of a dictionary, whatever type they have there.
func number(_ v: Any?) -> Double? {
    switch v {
    case let v as Double: v
    case let v as Bool: v ? 1 : 0
    case let v as any BinaryInteger: Double(v)
    case let v as any BinaryFloatingPoint: Double(v)
    default: nil
    }
}
