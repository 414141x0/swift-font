// FontShaper/ShapingFace.swift
// A font to shape with, and the index that makes it fast once it has shaped enough text to be worth making.

import FontCore
import FontParser
import FontUnicode
import Sync

/// Characters, glyph classes and rules of a face, spread out so that lookups are array loads.
final class FaceIndex: Sendable {
    let characters: CharacterMap
    let program: LayoutProgram
    let aat: AATProgram
    /// OpenType glyph class in the low byte (as `GlyphInfo.GProps`), mark attachment class in the high byte.
    let glyphProps: [UInt16]

    fileprivate init(_ face: ShapingFace) {
        let font = face.font, data = font.data, b = FontBytes(data.span.bytes), glyphs = face.glyphCount, source = face.rules
        var props = [UInt16](repeating: 0, count: glyphs)
        if source.classes != 0 {
            LayoutCompiler.forEachClass(b, source.classes) { g, c in if g < glyphs { props[g] = c == 1 ? 2 : c == 2 ? 4 : c == 3 ? 8 : 0 } }
            if source.attachments != 0 {
                LayoutCompiler.forEachClass(b, source.attachments) { g, c in if g < glyphs, props[g] == 8 { props[g] |= UInt16(truncatingIfNeeded: c &<< 8) } }
            }
        }
        glyphProps = props
        var compiler = LayoutCompiler(glyphCount: glyphs, fileSize: b.count)
        compiler.compileTable(FontBytes(data.span.bytes, end: face.gsubEnd), at: face.gsub, gpos: false)
        compiler.compileTable(FontBytes(data.span.bytes, end: face.gposEnd), at: face.gpos, gpos: true)
        if source.markSets != 0 {
            for i in 0..<b.u16(source.markSets &+ 2) { compiler.addMarkSet(b, at: b.u32(source.markSets &+ 4 &+ i &* 4), of: source.markSets) }
        }
        let isExtended = face.morx != 0
        var apple = compiler.compileAAT(b, morx: isExtended ? face.morx : face.mort, isExtended: isExtended, kerx: face.kerx, kern: face.kern, glyphCount: glyphs)
        apple.ankr = font.offset(of: Tag.ankr, atLeast: 12)
        apple.feat = font.offset(of: Tag.feat, atLeast: 12)
        apple.ltag = font.offset(of: Tag.ltag, atLeast: 12)
        aat = apple
        program = compiler.finish()
        characters = CharacterMap(font)
    }
    private init() { characters = CharacterMap(); program = LayoutProgram(); aat = AATProgram(); glyphProps = [] }
    /// Stands in for the index of faces that have none.
    static let empty = FaceIndex()
}

/// An immutable, shareable font face prepared for shaping.
///
/// Making one takes a few microseconds. At first text is shaped by searching the font's own tables; after some thousand glyphs, everything is indexed, once,
/// which makes shaping several times as fast. Keep the face for as long as the font is in use; any number of threads can shape with it at once.
public final class ShapingFace: Sendable {
    public let font: FontFace
    public let unitsPerEm: Int
    public let glyphCount: Int

    let gsub: Int
    let gpos: Int
    let gdef: Int
    let gsubEnd: Int
    let gposEnd: Int
    /// Where rules and glyph classes are, for shaping without an index.
    let rules: RuleSource
    private let made = AtomicLazyReference<FaceIndex>()
    /// How much searching is left until an index is worth its time.
    private let patience: Atomic<Int>
    var hasGlyphClasses: Bool { rules.classes != 0 }
    /// Item variation store of GDEF, 0 if absent.
    let layoutVariations: Int

    /// Characters as far as they can be found without an index.
    let characters: CharacterMap

    private let hmtx: Int
    private let longHorizontalMetrics: Int
    let vmtx: Int
    let longVerticalMetrics: Int
    let vorg: Int
    let ascender: Int
    let descender: Int
    let morx: Int
    let mort: Int
    let kerx: Int
    let kern: Int
    let trak: Int
    /// Whether the font spaces its characters differently at each size.
    package let appliesTracking: Bool
    /// What layout asks of a face, whatever its size and weight. Whoever asks first works it out.
    package let layoutFacts = OnceCell<LayoutFacts>()
    package struct LayoutFacts: BitwiseCopyable, Sendable {
        package let coversASCII: Bool, hasColor: Bool, hasOpticalSize: Bool
        /// Whether its lines are further apart than it asks for, or as high as those of the system's own font.
        package let needsRoom: Bool, isForInterface: Bool
        package init(coversASCII: Bool, hasColor: Bool, hasOpticalSize: Bool, needsRoom: Bool, isForInterface: Bool) {
            self.coversASCII = coversASCII; self.hasColor = hasColor; self.hasOpticalSize = hasOpticalSize; self.needsRoom = needsRoom; self.isForInterface = isForInterface
        }
    }
    /// Outlines of the default instance.
    let outlines: GlyphOutlines
    let strikes: BitmapStrikes?
    /// How far below what `extents(of:)` says pictures are drawn, in em.
    public var pictureLowering: Float { strikes?.lowering ?? 0 }
    let hasColorLayers: Bool

    public convenience init(_ font: FontFace) { self.init(font, patience: nil) }
    /// The same without the room that the font's table `trak` puts between its characters.
    package convenience init(untracked font: FontFace) { self.init(font, patience: nil, isTracked: false) }
    /// `steps` is how much searching there may be before there is an index.
    package init(_ font: FontFace, patience steps: Int?, isTracked: Bool = true) {
        self.font = font
        outlines = GlyphOutlines(font)
        strikes = BitmapStrikes(font)
        hasColorLayers = font.hasTable(.colr)
        let b = font.bytes
        func at(_ tag: Tag, _ min: Int) -> Int { font.offset(of: tag, atLeast: min) }
        let em = font.unitsPerEm, glyphs = font.glyphCount
        unitsPerEm = em >= 16 && em <= 16384 ? em : 1000
        glyphCount = glyphs

        let sub = at(.gsub, 10), pos = at(.gpos, 10), whole = { font.range(of: $0) ?? 0..<0 } as (Tag) -> Range<Int>
        let def = Self.isBadGDEF(whole(.gdef).count, whole(.gsub).count, whole(.gpos).count) ? 0 : at(.gdef, 12)
        gsub = b.u16(sub) == 1 ? sub : 0
        gpos = b.u16(pos) == 1 ? pos : 0
        gdef = def
        gsubEnd = whole(.gsub).upperBound; gposEnd = whole(.gpos).upperBound

        var source = RuleSource()
        source.glyphCount = glyphs
        if def != 0 {
            let classes = b.u16(def &+ 4), attach = b.u16(def &+ 10), minor = b.u16(def &+ 2), sets = minor >= 2 ? b.u16(def &+ 12) : 0, store = minor >= 3 ? b.u32(def &+ 14) : 0
            source.classes = classes == 0 ? 0 : def &+ classes
            source.attachments = attach == 0 ? 0 : def &+ attach
            source.markSets = sets != 0 && b.u16(def &+ sets) == 1 ? def &+ sets : 0
            layoutVariations = store == 0 ? 0 : def &+ store
        } else { layoutVariations = 0 }
        rules = source

        // MARK: Metrics
        let hhea = at(.hhea, 36), hm = whole(.hmtx)
        longHorizontalMetrics = hhea == 0 || glyphs == 0 ? 0 : min(b.u16(hhea &+ 34), hm.count / 4)
        hmtx = hm.lowerBound
        let vhea = at(.vhea, 36), vm = vhea == 0 ? 0..<0 : whole(.vmtx)
        longVerticalMetrics = min(b.u16(vhea &+ 34), vm.count / 4)
        vmtx = vhea == 0 || longVerticalMetrics == 0 ? 0 : vm.lowerBound
        vorg = at(Tag.vorg, 8)

        // Ascender and descender: OS/2 typographic values when the font asks for them, else hhea, else OS/2.
        let os2 = at(.os2, 78)
        var up = 0, down = 0
        if os2 != 0, b.u16(os2 &+ 62) & 0x80 != 0 { up = b.i16(os2 &+ 68); down = b.i16(os2 &+ 70) }
        else if hhea != 0, b.i16(hhea &+ 4) != 0 || b.i16(hhea &+ 6) != 0 { up = b.i16(hhea &+ 4); down = b.i16(hhea &+ 6) }
        else if os2 != 0 {
            up = b.i16(os2 &+ 68); down = b.i16(os2 &+ 70)
            if up == 0, down == 0 { up = b.u16(os2 &+ 74); down = -b.u16(os2 &+ 76) }
        }
        if up == 0, down == 0 { up = unitsPerEm &* 4 / 5; down = up &- unitsPerEm }
        ascender = abs(up); descender = -abs(down)

        morx = at(.morx, 8)
        mort = at(Tag.mort, 8)
        kerx = at(.kerx, 8)
        kern = at(.kern, 4)
        trak = at(.trak, 12)
        // Only new fonts mean it, as Core Text sees it.
        appliesTracking = isTracked && trak != 0 && font.hasTable(.stat)

        // Making the index takes about as long as this many looks at a subtable.
        patience = Atomic(steps ?? 500 &+ glyphs / 16 &+ (whole(.gsub).count &+ whole(.gpos).count) / 16)
        characters = CharacterMap(font, isSpreadOut: false)
    }

    // MARK: - Index

    /// The index, if there is one yet.
    @inline(__always) var index: FaceIndex? { made.load() }

    /// Makes the index now, for a face that will shape a lot of text.
    public func prepare() { _ = indexed() }
    func indexed() -> FaceIndex { made.load() ?? made.storeIfNil(FaceIndex(self)) }

    /// How much searching is left until the index should be made.
    var patienceLeft: Int { patience.load(ordering: .relaxed) }
    func lose(patience n: Int) { patience.subtract(n, ordering: .relaxed) }

    /// Glyph class and mark class of a glyph, as in `FaceIndex.glyphProps`.
    func glyphProps(of glyph: Int) -> UInt16 {
        if let i = index { return glyph < i.glyphProps.count ? i.glyphProps[glyph] : 0 }
        let data = font.data
        return rules.props(FontBytes(data.span.bytes), glyph)
    }

    func source(gpos: Bool) -> RuleSource {
        var s = rules
        let data = font.data, b = FontBytes(data.span.bytes), table = gpos ? self.gpos : gsub, list = table == 0 ? 0 : b.u16(table &+ 8)
        if list != 0 { s.list = table &+ list; s.lookupCount = b.u16(s.list) }
        return s
    }

    // MARK: - Metrics

    /// Where advances are, and the last glyph that has one of its own.
    var advanceTable: (at: Int, last: Int)? { longHorizontalMetrics == 0 ? nil : (hmtx, longHorizontalMetrics &- 1) }
    var hasHorizontalMetrics: Bool { longHorizontalMetrics != 0 }
    /// Advance of the default instance.
    @inline(__always) func advance(of glyph: Int, _ b: borrowing FontBytes) -> Int {
        glyph < glyphCount && longHorizontalMetrics != 0 ? b.u16(hmtx &+ min(glyph, longHorizontalMetrics &- 1) &* 4) : 0
    }

    public convenience init(data: [UInt8], index: Int = 0) throws(FontError) {
        self.init(try FontFace(data: data, index: index))
    }

    /// The glyph for a scalar, or 0 when the font has none.
    public func glyph(for scalar: UInt32) -> UInt32 {
        if let i = index { return i.characters[scalar] }
        let data = font.data, map = characters
        return CharacterMap.View(map, FontBytes(data.span.bytes)).glyph(scalar)
    }

    /// Lends the font's map of characters, for many at once.
    @inline(__always) package func withCharacterMap<Result>(_ body: (borrowing CharacterMap.View) -> Result) -> Result {
        let data = font.data, map = index?.characters ?? characters
        return body(CharacterMap.View(map, FontBytes(data.span.bytes)))
    }

    /// Whether the font maps every one of `text`'s visible characters.
    public func covers(_ text: Span<UInt32>) -> Bool {
        for i in 0..<text.count where glyph(for: text[i]) == 0 && !ShapingProperties(text[i]).isDefaultIgnorable { return false }
        return true
    }

    /// Fonts shipped with a GDEF that marks ordinary spacing glyphs as marks (old Times New Roman, Tahoma, Himalaya,
    /// Cantarell and friends), recognised by the sizes of GDEF, GSUB and GPOS.
    private static func isBadGDEF(_ gdef: Int, _ gsub: Int, _ gpos: Int) -> Bool {
        switch (gdef, gsub, gpos) {
        case (442, 2874, 42038), (430, 2874, 40662), (442, 2874, 39116), (430, 2874, 39374), (490, 3046, 41638),
             (478, 3046, 41902), (898, 12554, 46470), (910, 12566, 47732), (928, 23298, 59332), (940, 23310, 60732),
             (964, 23836, 60072), (976, 23832, 61456), (994, 24474, 60336), (1006, 24470, 61740), (1006, 24576, 61346),
             (1018, 24572, 62828), (1006, 24576, 61352), (1018, 24572, 62834), (832, 7324, 47162), (844, 7302, 45474),
             (180, 13054, 7254), (192, 12638, 7254), (192, 12690, 7254), (188, 248, 3852), (188, 264, 3426),
             (1058, 47032, 11818), (1046, 47030, 12600), (1058, 71796, 16770), (1046, 71790, 17862),
             (1046, 71788, 17112), (1058, 71794, 17514), (1330, 109904, 57938), (1330, 109904, 58972),
             (1004, 59092, 14836), (588, 5078, 14418), (588, 5078, 14238), (894, 17162, 33960), (894, 17154, 34472),
             (816, 7868, 17052), (816, 7868, 17138): return true
        default: return false
        }
    }
}
