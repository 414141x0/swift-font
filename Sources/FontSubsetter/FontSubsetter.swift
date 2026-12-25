// FontSubsetter/FontSubsetter.swift
// Makes smaller fonts out of big ones: fewer characters, fewer axes, or both.

import FontCore
import FontParser
import FontUnicode

/// What to keep of a font.
///
///     var request = SubsetRequest("Hello")
///     request.axes = [(.wght, .pinned(650))]
///     let small = try FontSubsetter.subset(face, request)
public struct SubsetRequest: Sendable {
    public enum Characters: Sendable {
        /// All characters, and also glyphs that no character leads to.
        case everything
        case all
        case only([UInt32])
    }
    public enum Features: Sendable {
        /// What shapers use by themselves, but not what has to be asked for, such as small capitals.
        case standard
        case all
        /// The standard ones and these.
        case standardAnd([Tag])
        case only([Tag])
    }
    public enum Names: Sendable {
        /// What the font is called, and what menus show for its axes and features.
        case essential
        /// Also licence, copyright and so on, in all languages.
        case all
    }

    public var characters: Characters
    /// Glyphs to keep in addition to those of the characters.
    public var glyphs: [UInt32] = []
    /// Axes to fix or to shorten. The others stay as they are.
    public var axes: [(Tag, AxisLimit)] = []
    public var features = Features.standard
    /// OpenType scripts whose rules to keep; `nil` for all.
    public var scripts: [Tag]?
    /// Whether to keep kerning, ligatures and so on at all.
    public var keepsLayout = true
    /// Apple's own layout tables, such as `morx` and `kerx`. Some of its fonts have no others. Only Apple's systems and
    /// shapers that know them have a use for them.
    public var keepsAppleLayout = true
    public var keepsHints = true
    /// Whether glyphs keep their numbers. What goes leaves empty glyphs behind.
    public var keepsGlyphNumbers = false
    public var keepsGlyphNames = false
    public var names = Names.essential
    /// Whether outlines in `CFF ` and `CFF2` may have parts in common.
    var sharesOutlines = true

    public init(_ characters: Characters = .everything) { self.characters = characters }
    /// Keeps what it takes to write `text`, and all that can be written with the same characters.
    public init(_ text: String) { characters = .only(text.unicodeScalars.map { $0.value }) }
}

public struct FontSubset: Sendable {
    /// An OpenType font.
    public let data: [UInt8]
    /// The number each glyph had in the original. `nil` where a missing glyph left a gap.
    public let glyphs: [UInt32?]
}

public enum FontSubsetter {
    public static func subset(_ face: FontFace, _ request: SubsetRequest) throws(FontError) -> FontSubset {
        var job = try SubsetJob(face, request)
        return try job.run()
    }

    /// The glyphs that text can turn into, if its characters have the glyphs given: ligatures, alternates, small capitals and so on, with
    /// any features on. That is what to draw ahead of time.
    public static func glyphs(of face: FontFace, reachableFrom glyphs: [UInt32]) throws(FontError) -> [UInt32] {
        var request = SubsetRequest(.only([]))
        request.features = .all
        var job = try SubsetJob(face, request), all = Bits(max(job.glyphCount, 1))
        for g in glyphs where Int(g) < job.glyphCount { all.insert(Int(g)) }
        _ = try job.follow(face.bytes, &all)
        return (0..<job.glyphCount).filter { all.contains($0) }.map { UInt32($0) }
    }
}

/// Features that shapers turn on by themselves.
let standardFeatures: Set<Tag> = {
    let list = """
    rvrn ccmp liga locl mark mkmk rlig frac numr dnom calt clig curs kern rclt valt vert vkrn vpal vrt2 ltra ltrm rtla rtlm rand jalt chws vchw \
    halt vhal palt Harf HARF Buzz BUZZ init medi fina isol med2 fin2 fin3 cswh mset stch ljmo vjmo tjmo abvs blws abvm blwm nukt akhn rphf rkrf \
    pref blwf half abvf pstf cfar vatu cjct pres psts haln dist
    """
    var set = Set<Tag>()
    for t in list.split(whereSeparator: { $0 == " " || $0 == "\n" }) { set.insert(Tag(ascii: String(t))) }
    return set
}()

struct SubsetJob {
    let face: FontFace
    var request: SubsetRequest { didSet { selectors = Self.selectors(request) } }
    /// The variation selectors among the characters to keep, or `nil` for all.
    private var selectors: [UInt32]?
    private(set) var limits: AxisLimits
    private var accents: (seen: Bits, parts: [Int: [Int]])
    /// How axes move each other, if they do and that has changed.
    private var moves: AxisMoves?
    let glyphCount: Int
    private var tables: [(tag: Tag, data: ArraySlice<UInt8>)] = []
    /// Names that other tables mention.
    private var nameIDs: Set<Int> = []

    init(_ face: FontFace, _ request: SubsetRequest) throws(FontError) {
        self.face = face.whole; self.request = request; selectors = Self.selectors(request)
        limits = try AxisLimits(face, request.axes)
        glyphCount = face.glyphCount
        accents = (Bits(max(glyphCount, 1)), [:])
        let b = face.bytes
        let isVersion2 = range(.avar).map { b.u16($0.lowerBound) == 2 } ?? false
        var ownAxes = Set<Int>()
        if let r = range(.varc), let t = VariableComposites(b, r) { ownAxes = CompositeSubsetter.axes(t, b) }
        if limits.isChanged {
            if face.hasTable(.hvgl) { limits.straighten() }
            // Parts of glyphs that set axes themselves count on the whole of them.
            if isVersion2 || ownAxes.contains(where: { $0 < limits.axes.count && limits.axes[$0].isChanged }) {
                moves = AxisMoves(face, b, isVersion2 ? range(.avar) : nil, &limits, whole: ownAxes)
            }
        }
        if face.hasTable(.varc) {
            if let last = ownAxes.max() { limits.addHidden(upTo: last &+ 1) }
            if let r = range(.gvar) { limits.addHidden(upTo: b.u16(r.lowerBound &+ 4)) }
            if let r = range(.cff2) {
                let top = r.lowerBound &+ b.u8(r.lowerBound &+ 2)
                if let at = CFFDict.find(b, top..<min(top &+ b.u16(r.lowerBound &+ 3), r.upperBound), 24)?.1, at > 0 {
                    let store = r.lowerBound &+ at &+ 2
                    limits.addHidden(upTo: b.u16(store &+ b.u32(store &+ 2)))
                }
            }
        }
    }

    private func range(_ tag: Tag) -> Range<Int>? { face.range(of: tag) }
    private mutating func put(_ tag: Tag, _ data: [UInt8]?) { if let data, !data.isEmpty { tables.append((tag, data[...])) } }
    /// Puts a table there as it is.
    private mutating func keep(_ tag: Tag) { if let r = range(tag), !r.isEmpty { tables.append((tag, face.data[r])) } }
    /// The start of a table, which is all of the small ones. `post` has names behind it.
    private func copy(_ tag: Tag) -> Draft? { range(tag).map { Draft(Array(face.data[$0].prefix(128))) } }

    /// Adds everything that glyphs can turn into, and says which rules do that.
    func follow(_ b: borrowing FontBytes, _ glyphs: inout Bits) throws(FontError) -> (plans: [LayoutPlan], reached: [(Bits, GlyphSets)], apple: AppleSubstitutions?) {
        let keepsFeature = featureFilter(), scripts = request.scripts
        var plans: [LayoutPlan] = [], reached: [(Bits, GlyphSets)] = [], apple: AppleSubstitutions?
        if request.keepsLayout {
            // Text goes through one kind of table or the other, never both.
            if request.keepsAppleLayout, let r = range(.morx) {
                apple = AppleSubstitutions(b, r, glyphCount: glyphCount, glyphs)
                try apple?.close(b)
            }
            for (tag, isGPOS) in [(Tag.gsub, false), (.gpos, true)] {
                guard let r = range(tag) else { continue }
                plans.append(LayoutPlan(b, r, isGPOS: isGPOS, limits, keeps: keepsFeature, keepsScript: { t in scripts?.contains(t) ?? true }))
            }
            for p in plans where !p.table.isGPOS {
                var c = LayoutClosure(p.table, glyphs, glyphCount: glyphCount)
                c.run(b, p.roots(b))
                glyphs = c.glyphs
                trim(&glyphs)
                // Its last round has seen all of the glyphs.
                reached.append((c.reached, c.sets))
            }
        }
        apple?.add(to: &glyphs)
        return (plans, reached, apple)
    }

    /// All that some characters and glyphs need.
    private struct Reach {
        var glyphs: Bits
        /// Without parts of glyphs, which are never in text themselves.
        var text: Bits
        var map: [Mapping] = [], plans: [LayoutPlan] = [], reached: [(Bits, GlyphSets)] = [], apple: AppleSubstitutions?
        var color: ColorSubsetter?, composites: CompositeSubsetter?, outlines: TrueTypeOutlines?
    }

    /// The glyphs that will be there.
    mutating func glyphs() throws(FontError) -> Bits { let data = face.data; return try reach(FontBytes(data.span.bytes), rules: false).glyphs }

    /// `rules` also finds out which rules for places of glyphs are needed, which bring in none.
    private mutating func reach(_ b: borrowing FontBytes, rules: Bool) throws(FontError) -> Reach {
        var glyphs = Bits(max(glyphCount, 1))
        glyphs.insert(0)
        let map = try characters(b, &glyphs)
        for g in request.glyphs where Int(g) < glyphCount { glyphs.insert(Int(g)) }

        // 1. Everything that those glyphs can turn into.
        var (plans, reached, apple) = try follow(b, &glyphs)
        let text = glyphs
        var color = range(.colr).map { ColorSubsetter(b, $0) }
        color?.close(b, &glyphs)
        if let r = range(.math) { MathSubsetter.close(b, r, &glyphs) }
        if let r = range(.sbix) { BitmapSubsetter.closeSbix(b, r, glyphCount, &glyphs) }
        trim(&glyphs)
        if rules { for p in plans {
            if p.table.isGPOS {
                var c = LayoutClosure(p.table, text, glyphCount: glyphCount)
                c.run(b, p.roots(b))
                reached.append((c.reached, c.sets))
            }
            nameIDs.formUnion(p.names(b))
        } }
        var composites = range(.varc).flatMap { CompositeSubsetter(b, $0) }
        try composites?.close(b, &glyphs, count: glyphCount)
        let headRange = range(.head), isLongLoca = headRange.map { b.u16($0.lowerBound &+ 50) != 0 } ?? false
        var outlines: TrueTypeOutlines?
        if let glyf = range(.glyf), let loca = range(.loca) {
            outlines = TrueTypeOutlines(glyf: glyf, loca: loca, isLong: isLongLoca, gvar: range(.gvar), axes: limits.axes.count)
            outlines?.close(b, &glyphs)
        }
        let cff = range(.cff).map { ($0, false) } ?? range(.cff2).map { ($0, true) }
        if let cff, !cff.1 { CFFSubsetter.closeAccents(b, cff.0, &glyphs, &accents) }
        trim(&glyphs)
        return Reach(glyphs: glyphs, text: text, map: map, plans: plans, reached: reached, apple: apple, color: color, composites: composites, outlines: outlines)
    }

    mutating func run() throws(FontError) -> FontSubset {
        let data = face.data
        let b = FontBytes(data.span.bytes)
        var all = try reach(b, rules: true)
        let (glyphs, text, map, plans, reached) = (all.glyphs, all.text, all.map, all.plans, all.reached)
        let mathRange = range(.math), cff = range(.cff).map { ($0, false) } ?? range(.cff2).map { ($0, true) }
        let numbers = GlyphMap(glyphs, count: glyphCount, keepsNumbers: request.keepsGlyphNumbers), textNumbers = GlyphMap(numbers, only: text)

        // 2. Outlines and metrics.
        let hhea = range(.hhea), vhea = range(.vhea)
        var horizontal = SubsetMetrics(b, table: range(.hmtx)?.lowerBound ?? 0, length: range(.hmtx)?.count ?? 0, long: hhea.map { b.u16($0.lowerBound &+ 34) } ?? 0, numbers)
        var vertical = vhea.flatMap { v in range(.vmtx).map { SubsetMetrics(b, table: $0.lowerBound, length: $0.count, long: b.u16(v.lowerBound &+ 34), numbers) } }
        var isLong = false, box: Rect2D?
        if let outlines = all.outlines {
            let r = outlines.write(b, numbers, limits, keepsHints: request.keepsHints, &horizontal, &vertical)
            put(.glyf, r.glyf.isEmpty ? [0] : r.glyf); put(.loca, r.loca); put(.gvar, r.gvar)
            isLong = r.isLong
            if limits.movesDefault { box = r.box }
        }
        if let (r, isCFF2) = cff {
            let s = try CFFSubsetter(b, r, isCFF2: isCFF2, limits, coordinates: limits.coordinates)
            put(isCFF2 ? .cff2 : .cff, try s.write(b, numbers, keepsHints: request.keepsHints, keepsNames: request.keepsGlyphNames, shares: request.sharesOutlines))
        }
        if let d = try all.composites?.write(b, numbers, limits) { put(.varc, d) }
        if let r = range(.hvgl) { put(.hvgl, try HierarchySubsetter.write(b, r, mapping: range(.hvpm) ?? 0..<0, numbers, limits)) }
        metricVariations(b, .hvar, numbers, &horizontal, bearings: 1)
        if vertical != nil { metricVariations(b, .vvar, numbers, &vertical!, bearings: 3) }

        // 3. Characters.
        put(.cmap, CharacterMapWriter.write(map.compactMap { m in numbers[old: Int(m.glyph)].map { (m.scalar, $0) } }, selectors: selectors(b, map, numbers), isSymbol: isSymbolFont(b)))

        // 4. Rules, whose deltas are kept together in GDEF.
        if request.keepsLayout {
            let gdef = range(.gdef), store = gdef.map { b.u16($0.lowerBound &+ 2) >= 3 ? b.u32($0.lowerBound &+ 14) : 0 } ?? 0
            var variations = VariationRows(b, store: store > 0 ? gdef!.lowerBound &+ store : 0, limits), sets: [Int] = []
            for (p, r) in zip(plans, reached) {
                let data = try p.write(b, textNumbers, r.0, r.1, limits, keepsHints: request.keepsHints, &variations, &sets)
                put(p.table.isGPOS ? .gpos : .gsub, data)
                // Shapers that find both of these tables leave `kerx` alone, and with `GSUB` they don't use `morx` for vertical
                // text. That must stay so.
                let isGuard = data == nil && request.keepsAppleLayout
                    && (plans.count == 2 && range(.kerx) != nil || !p.table.isGPOS && range(.morx) != nil)
                if isGuard { put(p.table.isGPOS ? .gpos : .gsub, [0, 1, 0, 0, 0, 10, 0, 10, 0, 10, 0, 0]) }
                // Without `GPOS`, shapers would place marks where they see fit, which they didn't before.
                if data == nil, !isGuard, p.table.isGPOS, map.contains(where: { BuiltInUnicodeProvider().shapingProperties(of: $0.scalar).generalCategory.isMark }) { put(.gpos, [0, 1, 0, 0, 0, 10, 0, 10, 0, 10, 0, 0]) }
            }
            // Its changing numbers are in `GDEF` too, so it goes first.
            if let mathRange { put(.math, MathSubsetter.write(b, mathRange, numbers, keepsHints: request.keepsHints, &variations)) }
            if let gdef { put(.gdef, LayoutPlan.writeGDEF(b, gdef, textNumbers, keepsHints: request.keepsHints, &variations, sets)) }
            put(.kern, kern(b, textNumbers))
            if request.keepsAppleLayout {
                if let d = try all.apple?.write(b, textNumbers) {
                    put(.morx, d)
                    if let r = range(.feat) { keep(.feat); nameIDs.formUnion(AppleKerning.names(b, r)) }
                    keep(.ltag)
                }
                if let r = range(.kerx) {
                    let kerx = try AppleKerning.write(b, r, textNumbers, glyphCount: glyphCount)
                    put(.kerx, kerx.data)
                    if kerx.usesAnchors, let a = range(.ankr) { put(.ankr, AppleKerning.anchors(b, a, textNumbers, glyphCount: glyphCount)) }
                }
            }
            if let r = range(.base) { put(.base, BaseSubsetter.write(b, r, numbers, limits)) }
        }

        // 5. Colour and pictures.
        if let c = all.color { let r = c.write(b, numbers, limits, palettes: range(.cpal), keepsColors: range(.svg) != nil); put(.colr, r.colr); put(.cpal, r.cpal) }
        if all.color == nil, range(.svg) != nil { keep(.cpal) }
        if let r = range(.cpal) {
            if b.u16(r.lowerBound) == 1 {
                let p = r.lowerBound, at = p &+ 12 &+ b.u16(p &+ 4) &* 2
                for (field, n) in [(4, b.u16(p &+ 4)), (8, b.u16(p &+ 2))] where b.u32(at &+ field) != 0 { for i in 0..<n { nameIDs.insert(b.u16(p &+ b.u32(at &+ field) &+ i &* 2)) } }
            }
        }
        for (loc, dat) in [(Tag.cblc, Tag.cbdt), (Tag("EBLC"), Tag("EBDT"))] {
            if let l = range(loc), let d = range(dat), let r = BitmapSubsetter.strikes(b, l, d, numbers) { put(loc, r.places); put(dat, r.pictures) }
        }
        if let r = range(.sbix) { put(.sbix, BitmapSubsetter.sbix(b, r, glyphCount, numbers)) }
        if let r = range(.svg) { put(.svg, BitmapSubsetter.svg(b, r, numbers)) }

        // 6. Variations of everything else.
        axisTables(b)
        var os2 = copy(.os2), post = copy(.post), hheaDraft = copy(.hhea), vheaDraft = copy(.vhea)
        metricsVariations(b, &os2, &hheaDraft, &vheaDraft, &post)
        controlValues(b)

        // 7. The small ones.
        if var head = copy(.head), head.count >= 54 {
            head.set32(0, at: 8); head.set16(isLong ? 1 : 0, at: 50)
            if let box, !box.isEmpty { for (i, v) in [box.minX, box.minY, box.maxX, box.maxY].enumerated() { head.set16(rounded(v), at: 36 &+ i &* 2) } }
            put(.head, head.bytes)
        }
        if var h = hheaDraft, h.count >= 36 { let (t, long) = horizontal.write(); h.set16(long, at: 34); put(.hhea, h.bytes); put(.hmtx, t) }
        if var h = vheaDraft, h.count >= 36, let vertical { let (t, long) = vertical.write(); h.set16(long, at: 34); put(.vhea, h.bytes); put(.vmtx, t) }
        if var m = copy(.maxp), m.count >= 6 {
            m.set16(numbers.count, at: 4)
            if m.count >= 32, !request.keepsHints { m.set16(1, at: 14); for i in stride(from: 16, to: 28, by: 2) { m.set16(0, at: i) } }
            put(.maxp, m.bytes)
        }
        if var o = os2, o.count >= 68 { updateOS2(&o, map.map { $0.scalar }); put(.os2, o.bytes) }
        if var p = post, p.count >= 32 {
            p.bytes.removeLast(p.count &- 32)
            if request.keepsGlyphNames, cff == nil, let names = glyphNames(numbers) { p.set32(0x20000, at: 0); p.bytes += names } else { p.set32(0x30000, at: 0) }
            put(.post, p.bytes)
        }
        if let r = range(.vorg) { put(.vorg, verticalOrigins(b, r, numbers)) }
        var carried: [Tag] = [.gasp, Tag("meta")]
        if request.keepsHints { carried += [.fpgm, .prep, Tag("VDMX")] }
        // How tightly text of some size is set.
        if let r = range(.trak) {
            carried.append(Tag.trak)
            for o in [b.u16(r.lowerBound &+ 6), b.u16(r.lowerBound &+ 8)] where o != 0 {
                let p = r.lowerBound &+ o
                for i in 0..<b.fit(b.u16(p), p &+ 8, 8) { nameIDs.insert(b.u16(p &+ 12 &+ i &* 8)) }
            }
        }
        for t in carried { keep(t) }

        if let r = range(.name) { put(.name, NameSubsetter.write(b, r, all: request.names == .all, also: nameIDs)) }

        return FontSubset(data: FontFile.write(face.version, tables), glyphs: numbers.old.map { $0 < 0 ? nil : UInt32($0) })
    }

    /// Lookups can name glyphs that don't exist.
    private func trim(_ g: inout Bits) { g.limit(to: glyphCount) }

    private static func selectors(_ r: SubsetRequest) -> [UInt32]? {
        guard case .only(let list) = r.characters else { return nil }
        return list.filter { 0x180B...0x180F ~= $0 || 0xFE00...0xFE0F ~= $0 || 0xE0100...0xE01EF ~= $0 }
    }

    /// The characters that the font has glyphs for, with the selectors that make variants of them.
    func allCharacters() -> [UInt32] {
        var out: [UInt32] = []
        CharacterMap(face, findsSymbols: false).forEach { if Int($1) < glyphCount { out.append($0) } }
        for s in Set(variationSequences(face.bytes).map { UInt32($0.selector) }) where !out.contains(s) { out.append(s) }
        return out.sorted()
    }

    func featureFilter() -> (Tag) -> Bool {
        switch request.features {
        case .all: return { _ in true }
        case .standard: return { standardFeatures.contains($0) }
        case .standardAnd(let more): return { standardFeatures.contains($0) || more.contains($0) }
        case .only(let list): return { list.contains($0) }
        }
    }

    // MARK: - Characters

    private typealias Mapping = (scalar: UInt32, glyph: UInt32)

    private func characters(_ b: borrowing FontBytes, _ glyphs: inout Bits) throws(FontError) -> [Mapping] {
        // A few characters are found quicker by searching than by reading all of the table.
        var isSmall = false
        if case .only(let list) = request.characters { isSmall = list.count < 2000 }
        let characters = CharacterMap(face, findsSymbols: false, isSpreadOut: !isSmall), table = CharacterMap.View(characters, b)
        var map: [Mapping] = []
        if case .everything = request.characters { for g in 0..<glyphCount { glyphs.insert(g) } }
        switch request.characters {
        case .everything, .all: characters.forEach { if Int($1) < glyphCount { map.append(($0, $1)) } }
        case .only(let list):
            // Right-to-left text shows brackets and the like mirrored.
            var wanted = list
            for c in list { let m = CanonicalMappings.mirror(c); if m != c { wanted.append(m) } }
            // Khmer vowels around a consonant are taken apart, with this one in front.
            if list.contains(where: { $0 >= 0x17BE && $0 <= 0x17C5 }) { wanted.append(0x17C1) }
            // Without a glyph of its own, or if it can't be put together again, a letter with accents is shown as its parts.
            for c in list {
                guard let (a, b) = CanonicalMappings.decompose(c), !table.has(c) || CanonicalMappings.compose(a, b) != c else { continue }
                wanted += CanonicalMappings.parts(of: c); wanted.append(a)
            }
            wanted.sort()
            map.reserveCapacity(wanted.count)
            for (i, c) in wanted.enumerated() where i == 0 || wanted[i &- 1] != c {
                let g = table.glyph(c)
                if g != 0, Int(g) < glyphCount { map.append((c, g)) }
            }
        }
        var unique: [Mapping] = []
        unique.reserveCapacity(map.count)
        for m in map where unique.last?.scalar != m.scalar { unique.append(m); glyphs.insert(Int(m.glyph)) }
        for s in variationSequences(b) { if s.glyph != 0, keeps(s, unique) { glyphs.insert(s.glyph) } }
        return unique
    }

    private struct Sequence { var selector: Int; var base: Int; var last: Int; /** 0 for the usual glyph. */ var glyph: Int }
    private func variationSequences(_ b: borrowing FontBytes) -> [Sequence] {
        guard let r = range(.cmap) else { return [] }
        var out: [Sequence] = []
        for i in 0..<b.u16(r.lowerBound &+ 2) {
            let at = r.lowerBound &+ b.u32(r.lowerBound &+ 8 &+ i &* 8)
            guard b.u16(at) == 14 else { continue }
            for k in 0..<min(b.fit(b.u32(at &+ 6), at &+ 10, 11), 256) {
                let p = at &+ 10 &+ k &* 11, usual = b.u32(p &+ 3), others = b.u32(p &+ 7)
                if usual != 0 { for x in 0..<b.fit(min(b.u32(at &+ usual), 65536), at &+ usual &+ 4, 4) { let q = at &+ usual &+ 4 &+ x &* 4; out.append(Sequence(selector: b.u24(p), base: b.u24(q), last: b.u24(q) &+ b.u8(q &+ 3), glyph: 0)) } }
                if others != 0 { for x in 0..<b.fit(min(b.u32(at &+ others), 65536), at &+ others &+ 4, 5) { let q = at &+ others &+ 4 &+ x &* 5; out.append(Sequence(selector: b.u24(p), base: b.u24(q), last: b.u24(q), glyph: b.u16(q &+ 3))) } }
            }
            return out
        }
        return out
    }
    private func has(_ map: [Mapping], _ c: Int) -> Bool {
        let lo = partitionPoint(map.count) { Int(map[$0].scalar) < c }
        return lo < map.count && Int(map[lo].scalar) == c
    }
    private func keeps(_ s: Sequence, _ map: [Mapping]) -> Bool {
        if let selectors, !selectors.contains(UInt32(s.selector)) { return false }
        return s.glyph == 0 || has(map, s.base)
    }
    private func selectors(_ b: borrowing FontBytes, _ map: [Mapping], _ numbers: GlyphMap) -> [(selector: Int, base: Int, glyph: Int?)] {
        var out: [(selector: Int, base: Int, glyph: Int?)] = []
        for s in variationSequences(b) where keeps(s, map) {
            if s.glyph != 0 { if let g = numbers[old: s.glyph] { out.append((s.selector, s.base, g)) }; continue }
            if s.base <= s.last { for c in s.base...s.last where has(map, c) { out.append((s.selector, c, nil)) } }
        }
        return out
    }
    private func isSymbolFont(_ b: borrowing FontBytes) -> Bool {
        guard let r = range(.cmap) else { return false }
        var symbol = false
        for i in 0..<b.u16(r.lowerBound &+ 2) {
            let p = r.lowerBound &+ 4 &+ i &* 8, platform = b.u16(p), encoding = b.u16(p &+ 2)
            if platform == 3, encoding == 0 { symbol = true } else if platform == 3 || platform == 0 && encoding != 5 { return false }
        }
        return symbol
    }

    // MARK: - Metrics

    /// `HVAR` and `VVAR`. `bearings` is how many tables of bearings follow that of advances.
    private mutating func metricVariations(_ b: borrowing FontBytes, _ tag: Tag, _ glyphs: GlyphMap, _ metrics: inout SubsetMetrics, bearings: Int) {
        guard let r = range(tag) else { return }
        let at = r.lowerBound
        if limits.isStatic, face.hasTable(.glyf) { return }
        var rows = VariationRows(b, store: at &+ b.u32(at &+ 4), limits), maps: [[Int?]?] = []
        for k in 0...bearings &+ (tag == .vvar ? 0 : 1) {
            let map = b.u32(at &+ 8 &+ k &* 4)
            if k > 0, map == 0 { maps.append(nil); continue }
            var list: [Int?] = []
            for (n, g) in glyphs.old.enumerated() {
                if g < 0 { list.append(nil); continue }
                let (outer, inner) = map == 0 ? (0, Int(g)) : Self.entry(b, at &+ map, Int(g))
                let (index, shift) = rows.take(b, outer: outer, inner: inner)
                // Outlines in `glyf` carry their own, more exact metrics.
                if shift != 0, !face.hasTable(.glyf) { if k == 0 { metrics.advance[n] &+= shift } else if k == 1 { metrics.bearing[n] &+= shift } }
                list.append(index)
            }
            maps.append(list)
        }
        if limits.isStatic || rows.isEmpty { return }
        // Glyphs that don't vary could do without a row, but saying so takes four bytes each.
        if maps.contains(where: { $0?.contains(where: { $0 == nil }) ?? false }) {
            let zero = rows.zero()
            maps = maps.map { $0.map { $0.map { $0 ?? zero } } }
        }
        var graph = TableGraph(), d = Draft()
        d.u32(0x10000)
        d.link(rows.write(&graph), width: 4)
        for (k, m) in maps.enumerated() {
            // Without a map, a glyph's number is that of its row.
            if k == 0, let m, m.enumerated().allSatisfy({ $0.element == $0.offset }) { d.u32(0); continue }
            d.link(m.map { graph.add(writeIndexMap($0)) }, width: 4)
        }
        put(tag, graph.pack(d, usesSpaces: false))
    }
    static func entry(_ b: borrowing FontBytes, _ map: Int, _ i: Int) -> (Int, Int) {
        let format = b.u8(map &+ 1), isLong = b.u8(map) == 1, n = isLong ? b.u32(map &+ 2) : b.u16(map &+ 2)
        if n == 0 { return (0xFFFF, 0xFFFF) }
        let size = (format &>> 4 & 3) &+ 1, bits = (format & 15) &+ 1, p = map &+ (isLong ? 6 : 4) &+ min(i, n &- 1) &* size
        var v = 0
        for k in 0..<size { v = v &<< 8 | b.u8(p &+ k) }
        return (v &>> bits, v & ((1 &<< bits) &- 1))
    }

    /// `MVAR`: ascenders, underlines and so on.
    private mutating func metricsVariations(_ b: borrowing FontBytes, _ os2: inout Draft?, _ hhea: inout Draft?, _ vhea: inout Draft?, _ post: inout Draft?) {
        guard let r = range(.mvar) else { return }
        if limits.isUntouched { keep(.mvar); return }
        let at = r.lowerBound, size = b.u16(at &+ 6), n = b.u16(at &+ 8), store = b.u16(at &+ 10)
        guard store > 0 else { return }
        var rows = VariationRows(b, store: at &+ store, limits), records: [(Int, Int)] = []
        func shift(_ d: inout Draft?, _ field: Int, _ by: Int) {
            guard let t = d, field &+ 2 <= t.count else { return }
            d!.set16((Int(t.bytes[field]) &<< 8 | Int(t.bytes[field &+ 1])) &+ by, at: field)
        }
        for i in 0..<n {
            let p = at &+ 12 &+ i &* size, tag = b.u32(p), (index, by) = rows.take(b, outer: b.u16(p &+ 4), inner: b.u16(p &+ 6))
            if let index { records.append((tag, index)) }
            if by == 0 { continue }
            switch Tag(rawValue: UInt32(truncatingIfNeeded: tag)) {
            case Tag("hasc"): shift(&os2, 68, by)
            case Tag("hdsc"): shift(&os2, 70, by)
            case Tag("hlgp"): shift(&os2, 72, by)
            case Tag("hcla"): shift(&os2, 74, by)
            case Tag("hcld"): shift(&os2, 76, by)
            case Tag("xhgt"): shift(&os2, 86, by)
            case Tag("cpht"): shift(&os2, 88, by)
            case Tag("sbxs"): shift(&os2, 10, by)
            case Tag("sbys"): shift(&os2, 12, by)
            case Tag("sbxo"): shift(&os2, 14, by)
            case Tag("sbyo"): shift(&os2, 16, by)
            case Tag("spxs"): shift(&os2, 18, by)
            case Tag("spys"): shift(&os2, 20, by)
            case Tag("spxo"): shift(&os2, 22, by)
            case Tag("spyo"): shift(&os2, 24, by)
            case Tag("strs"): shift(&os2, 26, by)
            case Tag("stro"): shift(&os2, 28, by)
            case Tag("hcrs"): shift(&hhea, 18, by)
            case Tag("hcrn"): shift(&hhea, 20, by)
            case Tag("hcof"): shift(&hhea, 22, by)
            case Tag("vasc"): shift(&vhea, 4, by)
            case Tag("vdsc"): shift(&vhea, 6, by)
            case Tag("vlgp"): shift(&vhea, 8, by)
            case Tag("vcrs"): shift(&vhea, 18, by)
            case Tag("vcrn"): shift(&vhea, 20, by)
            case Tag("vcof"): shift(&vhea, 22, by)
            case Tag("undo"): shift(&post, 8, by)
            case Tag("unds"): shift(&post, 10, by)
            default: break
            }
        }
        if records.isEmpty { return }
        var graph = TableGraph(), d = Draft()
        guard let id = rows.write(&graph) else { return }
        d.u32(0x10000); d.u16(0); d.u16(8); d.u16(records.count); d.link(id)
        for r in records { d.u32(r.0); d.u32(r.1) }
        put(.mvar, graph.pack(d, usesSpaces: false))
    }

    /// `cvt ` and `cvar`.
    private mutating func controlValues(_ b: borrowing FontBytes) {
        guard request.keepsHints, let cvt = range(.cvt) else { return }
        guard let r = range(.cvar), !limits.isUntouched else {
            keep(.cvt); keep(.cvar)
            return
        }
        let n = cvt.count / 2
        var regions = VariationRegions(limits, axes: limits.axes.count, sharedTuples: 0, count: 0)
        var shifts = [Float](repeating: 0, count: n), none: [Float] = []
        let rest = TupleVariations.read(b, r.lowerBound &+ 4, base: r.lowerBound, end: r.upperBound, count: n, is2D: false, &regions, &shifts, &none) { v in
            var x = [Float](repeating: 0, count: n)
            for (k, i) in v.points!.enumerated() where i < n { x[i] = v.x[k] }
            v.points = nil; v.x = x
        }
        var d = Draft()
        for i in 0..<n { d.u16(b.i16(cvt.lowerBound &+ i &* 2) &+ rounded(shifts[i])) }
        put(.cvt, d.bytes)
        if rest.isEmpty || limits.isStatic { return }
        put(.cvar, [0, 1, 0, 0] + TupleVariations.write(rest, regions.new, peaks: [], prefix: 4))
    }

    // MARK: - Axes

    private mutating func axisTables(_ b: borrowing FontBytes) {
        if let r = range(.stat) {
            let s = AxisTables.stat(b, r, limits)
            put(.stat, s.data); nameIDs.formUnion(s.names)
        }
        guard let r = range(.fvar) else { return }
        if !limits.isStatic {
            let f = AxisTables.fvar(b, r, limits)
            put(.fvar, f.data); nameIDs.formUnion(f.names)
            if !limits.isChanged { keep(.avar) }
            else if let moves { put(.avar, AxisTables.avar(b, range(.avar), moves.inputs, second: moves.write())) }
            else { put(.avar, AxisTables.avar(b, range(.avar), limits)) }
        }
    }

    private func updateOS2(_ o: inout Draft, _ characters: [UInt32]) {
        for a in limits.axes where a.isChanged {
            if a.tag == Tag.wght { o.set16(max(1, min(1000, rounded(a.new.y))), at: 4) }
            if a.tag == Tag.wdth {
                let widths: [Float] = [50, 62.5, 75, 87.5, 100, 112.5, 125, 150, 200]
                var best = 0
                for i in widths.indices where (widths[i] - a.new.y).magnitude < (widths[best] - a.new.y).magnitude { best = i }
                o.set16(best &+ 1, at: 6)
            }
        }
        guard let first = characters.first, let last = characters.last else { return }
        o.set16(Int(min(first, 0xFFFF)), at: 64); o.set16(Int(min(last, 0xFFFF)), at: 66)
        // Bits of blocks that have lost all their characters.
        var bits = [UInt32](repeating: 0, count: 4)
        for c in characters { if let i = UnicodeRangeBits.bit(of: c) { bits[i &>> 5] |= 1 &<< UInt32(i & 31) } }
        for i in 0..<4 {
            let at = 42 &+ i &* 4
            var old: UInt32 = 0
            for k in 0..<4 { old = old &<< 8 | UInt32(o.bytes[at &+ k]) }
            o.set32(Int(old & bits[i]), at: at)
        }
    }

    // MARK: - Small tables

    /// `kern` tables with pairs of glyphs.
    private func kern(_ b: borrowing FontBytes, _ glyphs: GlyphMap) -> [UInt8]? {
        guard let r = range(.kern) else { return nil }
        if b.u16(r.lowerBound) == 1 { return request.keepsAppleLayout ? AppleKerning.writeOld(b, r, glyphs) : nil }
        guard b.u16(r.lowerBound) == 0 else { return nil }
        var p = r.lowerBound &+ 4, out = Draft(), n = 0
        for _ in 0..<b.u16(r.lowerBound &+ 2) {
            let kind = b.u16(p &+ 4), count = b.u16(p &+ 6)
            // The length doesn't hold for big tables, and some fonts count on that.
            let next = kind &>> 8 == 0 ? p &+ 14 &+ count &* 6 : p &+ b.u16(p &+ 2)
            defer { p = next }
            guard kind &>> 8 == 0, next <= r.upperBound else { if next <= p { break }; continue }
            var pairs: [(Int, Int)] = []
            for i in 0..<count {
                let q = p &+ 14 &+ i &* 6
                if let x = glyphs[old: b.u16(q)], let y = glyphs[old: b.u16(q &+ 2)] { pairs.append((x &<< 16 | y, b.i16(q &+ 4))) }
            }
            if pairs.isEmpty { continue }
            pairs.sort { $0.0 < $1.0 }
            var d = Draft()
            let log = pairs.count.bitWidth &- 1 &- pairs.count.leadingZeroBitCount, search = 6 &<< log
            d.u16(0); d.u16(min(0xFFFF, 14 &+ pairs.count &* 6)); d.u16(kind); d.u16(pairs.count); d.u16(search); d.u16(log); d.u16(pairs.count &* 6 &- search)
            for x in pairs { d.u32(x.0); d.u16(x.1) }
            out.bytes += d.bytes; n &+= 1
        }
        if n == 0 { return nil }
        return [0, 0, UInt8(n &>> 8), UInt8(n & 0xFF)] + out.bytes
    }

    private func verticalOrigins(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap) -> [UInt8] {
        var d = Draft(), n = 0
        d.copy(b, r.lowerBound..<r.lowerBound &+ 6); d.u16(0)
        for i in 0..<b.u16(r.lowerBound &+ 6) { let p = r.lowerBound &+ 8 &+ i &* 4; if let g = glyphs[old: b.u16(p)] { d.u16(g); d.u16(b.u16(p &+ 2)); n &+= 1 } }
        d.set16(n, at: 6)
        return d.bytes
    }

    private func glyphNames(_ glyphs: GlyphMap) -> [UInt8]? {
        guard let r = range(.post), [1, 2].contains(Int(face.data[r.lowerBound &+ 1])) else { return nil }
        let names = GlyphNames(face)
        var d = Draft(), list = Draft(), next = 258
        d.u16(glyphs.count)
        for g in glyphs.old {
            let name = g < 0 ? [] : Array(names[UInt32(g)].utf8)
            if name.elementsEqual(".notdef".utf8) { d.u16(0); continue }
            d.u16(next); next &+= 1
            list.u8(min(255, name.count)); list.bytes += name.prefix(255)
        }
        return d.bytes + list.bytes
    }
}
