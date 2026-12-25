// FontBuilding/FontWriter.swift
// Puts all parts of a design into tables.

import FontCore
import FontGraphics
import FontParser
import FontSubsetter
import FontUnicode

extension FontDesign {
    /// The font as a file.
    public func build() throws(FontDesignError) -> [UInt8] {
        var w = try FontWriter(self)
        return try w.write()
    }
    /// The number that each glyph has in the file.
    public var glyphNumbers: [String: Int] {
        var out = [".notdef": 0]
        for (i, g) in glyphs.enumerated() { out[g.name] = i &+ (hasNotdef ? 0 : 1) }
        return out
    }
    fileprivate var hasNotdef: Bool { glyphs.first?.name == ".notdef" }
}

struct FontWriter {
    typealias Box = (Int, Int, Int, Int)
    let design: FontDesign
    var glyphs: [GlyphDesign]
    let numbers: [String: Int]
    var space: DesignSpace
    /// As they were designed, and without parts.
    private(set) var drafts: [GlyphDraft] = []
    private var flat: [GlyphDraft?] = []
    /// Which glyphs have parts that set axes themselves, or are made of such glyphs.
    private(set) var isComposite: [Bool] = []
    var boxes: [Box?] = [], advances: [Int] = []
    /// What varies in `GPOS`, `GDEF` and `MATH`.
    var layoutRows: DesignRows
    /// The glyphs of each set of marks that some rule looks at.
    var markSets: [[Int]] = []
    /// Where rules with a name are.
    var ruleNumbers: [String: (isGPOS: Bool, number: Int)] = [:]
    var names: NameList
    /// Which glyphs belong to a character that is written from right to left.
    private(set) var isRightToLeft: [Bool] = []
    var tables: [Tag: [UInt8]] = [:]

    init(_ design: FontDesign) throws(FontDesignError) {
        self.design = design
        glyphs = design.glyphs
        names = NameList(design)
        if !design.hasNotdef {
            let h = design.metrics.capHeight?.value ?? design.metrics.ascender.value * 0.875, w = (h * 0.6).rounded(), t = (h * 0.07).rounded()
            glyphs.insert(GlyphDesign(".notdef", advance: w + 2 * t) { p in
                p.addRect(Rect2D(minX: t, minY: 0, maxX: t + w, maxY: h))
                // The other way around, so that it is a hole.
                p.moveTo(Point2D(x: 2 * t, y: t)); p.lineTo(Point2D(x: 2 * t, y: h - t)); p.lineTo(Point2D(x: w, y: h - t)); p.lineTo(Point2D(x: w, y: t)); p.close()
            }, at: 0)
        }
        if glyphs.count > 0xFFFF { throw .tooMuch(.maxp) }
        var numbers: [String: Int] = [:]
        for (i, g) in glyphs.enumerated() { if numbers.updateValue(i, forKey: g.name) != nil { throw .twoGlyphs(g.name) } }
        self.numbers = numbers
        space = DesignSpace(design.axes)
        layoutRows = DesignRows(axes: design.axes.count)
        for g in glyphs { drafts.append(try draft(g)) }
        flat = Array(repeating: nil, count: glyphs.count)
        isComposite = drafts.map { d in d.partAxes.contains { !$0.isEmpty } || d.partConditions.contains { $0 != nil } }
        if isComposite.contains(true) {
            var isDone = false
            while !isDone { isDone = true; for (i, d) in drafts.enumerated() where !isComposite[i] && d.parts.contains(where: { isComposite[$0] }) { isComposite[i] = true; isDone = false } }
        }
        isRightToLeft = glyphs.map { g in g.characters.contains { let c = SegmentationProperties($0.value).bidiClass; return c == .r || c == .al } }
        for (i, g) in glyphs.enumerated() where g.characters.isEmpty {
            // `alef.fina` is an `alef`, and `lam_alef` begins with a `lam`.
            if let end = g.name.firstIndex(where: { $0 == "." || $0 == "_" }), end != g.name.startIndex, let n = numbers[String(g.name[..<end])] { isRightToLeft[i] = isRightToLeft[n] }
        }
    }

    func glyph(_ name: String) throws(FontDesignError) -> Int {
        guard let n = numbers[name] else { throw .unknownGlyph(name) }
        return n
    }
    /// Sorted, each once.
    func glyphs(_ names: [String]) throws(FontDesignError) -> [Int] {
        var out: [Int] = []
        for n in names { out.append(try glyph(n)) }
        return Array(Set(out)).sorted()
    }

    // MARK: - Glyphs

    private func draft(_ g: GlyphDesign) throws(FontDesignError) -> GlyphDraft {
        var d = GlyphDraft()
        func master(_ s: GlyphShape) -> (kinds: [PathRecorder.Kind], values: [Float]) {
            var r = PathRecorder()
            s.path.draw(into: &r)
            r.finish()
            for p in s.parts { let t = p.transform; r.values += [t.xx, t.yx, t.xy, t.yy, t.dx, t.dy] }
            let m = design.metrics
            r.values += [s.advance, s.verticalAdvance ?? m.ascender.value - m.descender.value, s.verticalOrigin ?? m.ascender.value]
            return (r.kinds, r.values)
        }
        let first = master(g.shape)
        d.kinds = first.kinds
        d.masters = [first.values]
        for p in g.shape.parts { d.parts.append(try glyph(p.glyph)); d.partConditions.append(p.condition) }
        for (place, s) in try space.sorted(g.others) {
            let m = master(s)
            if m.kinds != d.kinds || s.parts.count != d.parts.count || zip(s.parts, g.shape.parts).contains(where: { $0.glyph != $1.glyph }) { throw .mastersDiffer(g.name) }
            d.places.append(place); d.masters.append(m.values)
        }
        // Axes that only some masters set are where the glyph is for the others.
        let shapes = [g.shape] + (try space.sorted(g.others)).map { $0.value }
        d.partAxes = d.parts.indices.map { i in design.axes.indices.filter { a in shapes.contains { $0.parts[i].location[design.axes[a].tag] != nil } } }
        for (m, s) in shapes.enumerated() where d.partAxes.contains(where: { !$0.isEmpty }) {
            var row: [Float] = []
            for (i, p) in s.parts.enumerated() {
                let own = try space.place(p.location)
                for a in d.partAxes[i] { row.append(Float(p.location[design.axes[a].tag] != nil ? own[a] : m == 0 ? 0 : d.places[m &- 1][a])) }
            }
            d.partPlaces.append(row)
        }
        for s in shapes { for p in s.parts { _ = try space.place(p.location) } }
        return d
    }

    /// A glyph with what its parts look like in place of these.
    mutating func flattened(_ g: Int, _ outer: [Int] = []) throws(FontDesignError) -> GlyphDraft {
        if let f = flat[g] { return f }
        if outer.contains(g) { throw .circle(glyphs[g].name) }
        let d = drafts[g]
        if d.parts.isEmpty { flat[g] = d; return d }
        var out = GlyphDraft(), parts: [GlyphDraft] = []
        for p in d.parts { parts.append(try flattened(p, outer + [g])) }
        // What isn't there at the default isn't drawn.
        for (i, c) in d.partConditions.enumerated() { if let c, !(try holds(c)) { parts[i] = GlyphDraft(masters: [[0, 0, 0]]) } }
        out.kinds = d.kinds + parts.flatMap { $0.kinds }
        out.places = Array(Set(d.places + parts.flatMap { $0.places })).sorted { $0.lexicographicallyPrecedes($1) }
        let none = design.axes.map { _ in 0 }, n = d.coordinateCount
        for place in [none] + out.places {
            let own = d.values(at: place, &space)
            var v = Array(own[..<n]), set = d.partPlaces.isEmpty ? [] : d.settings(at: place, &space)[...]
            for (i, p) in parts.enumerated() {
                var there = place
                for a in d.partAxes[i] { there[a] = rounded(set.removeFirst()) }
                let t = own[(n &+ i &* 6)...], s = t.startIndex, inner = p.values(at: there, &space)
                let m = AffineTransform2D(xx: t[s], yx: t[s &+ 1], xy: t[s &+ 2], yy: t[s &+ 3], dx: t[s &+ 4], dy: t[s &+ 5])
                for k in stride(from: 0, to: p.coordinateCount, by: 2) { let q = m.apply(Point2D(x: inner[k], y: inner[k &+ 1])); v.append(q.x); v.append(q.y) }
            }
            out.masters.append(v + own.suffix(3))
        }
        flat[g] = out
        return out
    }

    /// What is written as the glyph's outline. Parts of composites are drawn by themselves.
    mutating func outline(_ g: Int) throws(FontDesignError) -> GlyphDraft { isComposite[g] ? drafts[g].withoutParts : try flattened(g) }

    // MARK: - All tables

    mutating func write() throws(FontDesignError) -> [UInt8] {
        let m = design.metrics, hasAxes = !design.axes.isEmpty
        var profile = Draft(), format = 0
        let isPostScript: Bool
        switch design.outlines {
        case .trueType(let tolerance): isPostScript = false; (profile, format) = try trueType(tolerance)
        case .postScript:
            isPostScript = true
            profile.u32(0x5000); profile.u16(glyphs.count)
            tables[hasAxes ? .cff2 : .cff] = try postScript()
        }
        tables[.maxp] = profile.bytes
        tables[.varc] = try composites()
        advances = drafts.map { max(0, min(0xFFFF, rounded($0.advance[0]))) }
        if let h = design.hinting { try hinting(h) }

        // Lines, horizontal and vertical.
        var all: Box?
        for b in boxes { if let b { all = all.map { (min($0.0, b.0), min($0.1, b.1), max($0.2, b.2), max($0.3, b.3)) } ?? b } }
        let box = all ?? (0, 0, 0, 0)
        let left = boxes.map { $0?.0 ?? 0 }, (hmtx, long) = SubsetMetrics(advance: advances, bearing: left).write()
        tables[.hmtx] = hmtx
        func header(_ isVertical: Bool, _ ends: (Int, Int, Int), _ size: [Int], _ start: [Int], _ far: [Int], slope: (Int, Int), _ long: Int) -> [UInt8] {
            var d = Draft()
            let used = boxes.indices.filter { boxes[$0] != nil }
            d.u32(isVertical ? 0x11000 : 0x10000); d.u16(ends.0); d.u16(ends.1); d.u16(ends.2); d.u16(size.max() ?? 0)
            d.u16(used.map { start[$0] }.min() ?? 0); d.u16(used.map { size[$0] &- far[$0] }.min() ?? 0); d.u16(used.map { far[$0] }.max() ?? 0)
            d.u16(slope.0); d.u16(slope.1); for _ in 0..<6 { d.u16(0) }; d.u16(long)
            return d.bytes
        }
        let angle = m.italicAngle * .pi / 180, slope = m.italicAngle == 0 ? (1, 0) : { let (s, c) = FloatMath.sincos(-angle); return (design.unitsPerEm, rounded(s / c * Float(design.unitsPerEm))) }()
        let ascender = rounded(m.ascender.value), descender = rounded(m.descender.value), gap = rounded(m.lineGap.value)
        tables[.hhea] = header(false, (ascender, descender, gap), advances, left, boxes.map { $0?.2 ?? 0 }, slope: slope, long)
        let isVertical = glyphs.contains { $0.shape.verticalAdvance != nil || $0.shape.verticalOrigin != nil }
        if isVertical {
            let size = drafts.map { rounded($0.verticalAdvance[0]) }, origin = drafts.map { rounded($0.verticalOrigin[0]) }
            let top = boxes.indices.map { i in boxes[i].map { origin[i] &- $0.3 } ?? 0 }, (vmtx, long) = SubsetMetrics(advance: size, bearing: top).write(), half = design.unitsPerEm / 2
            tables[.vmtx] = vmtx
            tables[.vhea] = header(true, (half, half &- design.unitsPerEm, 0), size, top, boxes.indices.map { i in boxes[i].map { origin[i] &- $0.1 } ?? 0 }, slope: (0, 1), long)
            if isPostScript {
                var d = Draft()
                let usual = Self.mostCommon(origin), others = origin.indices.filter { origin[$0] != usual }
                d.u32(0x10000); d.u16(usual); d.u16(others.count)
                for g in others { d.u16(g); d.u16(origin[g]) }
                tables[.vorg] = d.bytes
            }
        }
        if hasAxes {
            var h = DesignRows(axes: design.axes.count), v = h
            func rows(_ all: inout DesignRows, _ space: inout DesignSpace, _ pick: (GlyphDraft) -> [Float]) -> [Int?] { drafts.map { $0.places.isEmpty ? nil : all.row(pick($0), model: space.model($0.places), space) } }
            tables[.hvar] = Self.metricVariations([rows(&h, &space) { $0.advance }, [], []], h)
            if isVertical {
                let size = rows(&v, &space) { $0.verticalAdvance }, origin = rows(&v, &space) { $0.verticalOrigin }
                tables[.vvar] = Self.metricVariations([size, [], [], isPostScript ? origin : []], v)
            }
        }

        try characters()
        try layout()
        if let math = design.math { tables[.math] = try self.math(math) }
        try justification()
        try baselines()
        tables[.gdef] = try glyphDefinitions()
        try colors()
        try pictures()

        if hasAxes { try axes() }
        styles()
        information(box, isPostScript: isPostScript)
        var head = Draft()
        head.u32(0x10000); head.u32(Int((design.version * 65536).rounded())); head.u32(0); head.u32(0x5F0F_3CF5); head.u16(design.hinting == nil ? 3 : 0xB); head.u16(design.unitsPerEm)
        for t in [design.dates.created, design.dates.modified] { head.u32(t &>> 32); head.u32(t) }
        for v in [box.0, box.1, box.2, box.3] { head.u16(v) }
        head.u16((design.weight >= 600 ? 1 : 0) | (design.isItalic ? 2 : 0) | (design.width < 5 ? 32 : design.width > 5 ? 64 : 0)); head.u16(6); head.u16(2); head.u16(format); head.u16(0)
        tables[.head] = head.bytes
        // What was taken over from another font goes together, or not at all.
        if tables[.gsub] == nil, tables[.gpos] == nil { for (t, d) in design.takenOver { tables[t] = d } }
        for (t, d) in design.tables { tables[t] = d }
        for (f, v) in design.fields where f.offset >= 0 && 1...4 ~= f.size && f.offset &+ f.size <= tables[f.table]?.count ?? 0 {
            for i in 0..<f.size { tables[f.table]![f.offset &+ i] = UInt8(truncatingIfNeeded: v &>> (8 &* (f.size &- 1 &- i))) }
        }
        return FontFile.write(isPostScript ? Tag("OTTO").rawValue : 0x10000, tables.sorted { $0.key < $1.key }.map { (tag: $0.key, data: $0.value) })
    }

    static func mostCommon(_ list: [Int]) -> Int {
        var counts: [Int: Int] = [:]
        for v in list { counts[v, default: 0] &+= 1 }
        return counts.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key ?? 0
    }

    /// A `VariationIndex` table.
    static func device(_ row: Int) -> Draft { var d = Draft(); d.u16(row &>> 16); d.u16(row); d.u16(0x8000); return d }

    /// `HVAR` or `VVAR`.
    private static func metricVariations(_ maps: [[Int?]], _ rows: DesignRows) -> [UInt8]? {
        var graph = TableGraph(), d = Draft()
        guard let store = rows.write(&graph) else { return nil }
        d.u32(0x10000); d.link(store, width: 4)
        for m in maps { d.link(m.contains { $0 != nil } ? graph.add(writeIndexMap(m)) : nil, width: 4) }
        return graph.pack(d)
    }

    // MARK: - Characters

    private mutating func characters() throws(FontDesignError) {
        var map: [UInt32: Int] = [:], selectors: [(selector: Int, base: Int, glyph: Int?)] = []
        for (i, g) in glyphs.enumerated() { for c in g.characters { if map.updateValue(i, forKey: c.value) != nil { throw .twoGlyphsFor(c.value) } } }
        for (i, g) in glyphs.enumerated() { for v in g.variants { selectors.append((Int(v.selector.value), Int(v.character.value), map[v.character.value] == i ? nil : i)) } }
        tables[.cmap] = CharacterMapWriter.write(map.sorted { $0.key < $1.key }.map { (scalar: $0.key, glyph: $0.value) }, selectors: selectors, isSymbol: false)
    }

    // MARK: - Instructions

    private mutating func hinting(_ h: HintingDesign) throws(FontDesignError) {
        if !h.values.isEmpty {
            var d = Draft(), regions = VariationRegions(axes: design.axes.count), list: [TupleVariation] = []
            for (i, v) in h.values.enumerated() {
                d.u16(rounded(v.value))
                if v.others.isEmpty { continue }
                let others = try space.sorted(v.others), model = space.model(for: others.map { $0.place })
                for (r, x) in zip(model.regions, model.deltas([[v.value]] + others.map { [$0.value] })) where x[0] != 0 {
                    let n = regions.add(r)
                    if let k = list.firstIndex(where: { $0.region == n }) { list[k].points!.append(i); list[k].x.append(x[0]) } else { list.append(TupleVariation(region: n, points: [i], x: x, y: [])) }
                }
            }
            tables[.cvt] = d.bytes
            if !list.isEmpty {
                var c = Draft()
                c.u32(0x10000)
                tables[.cvar] = c.bytes + TupleVariations.write(list, regions.new, peaks: [], prefix: 4)
            }
        }
        if !h.functions.isEmpty { tables[.fpgm] = h.functions }
        if !h.preparation.isEmpty { tables[.prep] = h.preparation }
        var d = Draft()
        d.u16(1); d.u16(h.ranges.count)
        for r in h.ranges.sorted(by: { $0.size < $1.size }) { d.u16(r.size); d.u16(r.flags) }
        tables[.gasp] = d.bytes
    }

    // MARK: - Axes

    private mutating func axes() throws(FontDesignError) {
        func fixed(_ v: Float) -> Int { Int((Double(v) * 65536).rounded()) }
        let list = design.axes, hasNames = design.instances.contains { $0.postScriptName != nil }
        var d = Draft(), bends = Draft(), isBent = false
        d.u32(0x10000); d.u16(16); d.u16(2); d.u16(list.count); d.u16(20); d.u16(design.instances.count); d.u16(list.count &* 4 &+ (hasNames ? 6 : 4))
        bends.u32(0x10000); bends.u16(0); bends.u16(list.count)
        for a in list {
            d.u32(Int(a.tag.rawValue)); d.u32(fixed(a.range.lowerBound)); d.u32(fixed(a.defaultValue)); d.u32(fixed(a.range.upperBound)); d.u16(a.isHidden ? 1 : 0); d.u16(names.id(a.name))
            let b = space.bends(a)
            bends.u16(b.count)
            for p in b { bends.u16(p.from); bends.u16(p.to); if p.from != p.to { isBent = true } }
        }
        for i in design.instances {
            for t in i.location.keys where !list.contains(where: { $0.tag == t }) { throw .unknownAxis(t) }
            d.u16(names.id(i.name)); d.u16(0)
            for a in list { d.u32(fixed(i.location[a.tag] ?? a.defaultValue)) }
            if hasNames { d.u16(i.postScriptName.map { names.id($0) } ?? 0xFFFF) }
        }
        tables[.fvar] = d.bytes
        if isBent { tables[.avar] = bends.bytes }

        let m = design.metrics
        var rows = DesignRows(axes: list.count), found: [(Tag, Int)] = []
        // The line's middle is given, and the table wants its top.
        let x = heights.x, cap = heights.cap, strike = heights.strike
        for (t, n) in [("cpht", cap), ("hasc", m.ascender), ("hdsc", m.descender), ("hlgp", m.lineGap), ("stro", strike), ("strs", m.strikeoutThickness),
                       ("undo", m.underlinePosition), ("unds", m.underlineThickness), ("xhgt", x)] as [(Tag, DesignNumber)] {
            if let r = try rows.row(n, &space).row { found.append((t, r)) }
        }
        if !found.isEmpty {
            var graph = TableGraph(), d = Draft()
            d.u32(0x10000); d.u16(0); d.u16(8); d.u16(found.count); d.link(rows.write(&graph))
            for (t, r) in found { d.u32(Int(t.rawValue)); d.u32(r) }
            tables[.mvar] = graph.pack(d)
        }
    }

    /// What styles are called, so that apps can put names together.
    private mutating func styles() {
        if design.axes.isEmpty && design.styles == nil { return }
        var styles = design.styles ?? StyleNames()
        if design.styles == nil {
            for (i, a) in design.axes.enumerated() {
                styles.axes.append(.init(a.tag, TranslatedText(a.name), order: i))
                for p in a.places {
                    // An end that is the axis' own is no end.
                    var v = StyleNames.Value(TranslatedText(p.name), [.init(a.tag, p.value, range: p.range.map { ($0.lowerBound <= a.range.lowerBound ? -32768 : $0.lowerBound)...($0.upperBound >= a.range.upperBound ? 32768 : $0.upperBound) }, linked: p.linked)])
                    v.isSilent = p.isSilent
                    styles.values.append(v)
                }
            }
        }
        func fixed(_ v: Float) -> Int { max(-0x8000_0000, min(0x7FFF_FFFF, Int((Double(max(-40000, min(40000, v))) * 65536).rounded()))) }
        var records = Draft(), values: [Draft] = []
        for a in styles.axes { records.u32(Int(a.tag.rawValue)); records.u16(names.id(a.name)); records.u16(a.order) }
        for v in styles.values {
            let places = v.places.compactMap { p in styles.axes.firstIndex { $0.tag == p.axis }.map { ($0, p) } }
            guard let (i, p) = places.first else { continue }
            var d = Draft()
            let flags = (v.isOlder ? 1 : 0) | (v.isSilent ? 2 : 0)
            if places.count > 1 {
                d.u16(4); d.u16(places.count); d.u16(flags); d.u16(names.id(v.name))
                for (i, p) in places { d.u16(i); d.u32(fixed(p.value)) }
            } else {
                d.u16(p.range != nil ? 2 : p.linked != nil ? 3 : 1); d.u16(i); d.u16(flags); d.u16(names.id(v.name)); d.u32(fixed(p.value))
                if let r = p.range { d.u32(fixed(r.lowerBound)); d.u32(fixed(r.upperBound)) } else if let l = p.linked { d.u32(fixed(l)) }
            }
            values.append(d)
        }
        var s = Draft(), at = values.count &* 2
        s.u32(styles.values.contains { $0.places.count > 1 } || !design.axes.isEmpty ? 0x10002 : 0x10001); s.u16(8); s.u16(styles.axes.count); s.u32(20); s.u16(values.count)
        s.u32(values.isEmpty ? 0 : 20 &+ records.count); s.u16(styles.fallback.map { names.id($0) } ?? styles.fallbackNumber)
        s.bytes += records.bytes
        for v in values { s.u16(at); at &+= v.count }
        for v in values { s.bytes += v.bytes }
        tables[.stat] = s.bytes
    }

    /// The heights of small and big letters, and of the line through text.
    private var heights: (x: DesignNumber, cap: DesignNumber, strike: DesignNumber) {
        func top(_ c: Unicode.Scalar, _ other: Float) -> DesignNumber {
            glyphs.firstIndex { $0.characters.contains(c) }.flatMap { boxes[$0] }.map { DesignNumber(Float($0.3)) } ?? DesignNumber(other)
        }
        let m = design.metrics, x = m.xHeight ?? top("x", m.ascender.value * 0.6), cap = m.capHeight ?? top("H", m.ascender.value * 0.85)
        return (x, cap, m.strikeoutPosition ?? DesignNumber(x.value * 0.6))
    }

    // MARK: - About the font

    private mutating func information(_ box: Box, isPostScript: Bool) {
        let m = design.metrics, em = design.unitsPerEm
        func whole(_ n: DesignNumber) -> Int { rounded(n.value) }

        // Old systems know four styles only. The others go into the family's name.
        let isPlain = ["regular", "italic", "bold", "bold italic"].contains(design.style.lowercased())
        let isBold = design.weight == 700, full = design.style.lowercased() == "regular" ? design.family : design.family + " " + design.style
        let postScript = full == design.family ? design.family + "-Regular" : design.family + "-" + design.style
        let safe = String(decoding: postScript.utf8.filter { $0 > 0x20 && $0 < 0x7F && !"[](){}<>/%".utf8.contains($0) }.prefix(63), as: UTF8.self)
        let versionText = "Version " + Self.text(design.version)
        var texts: [NameKind: String] = [
            .family: isPlain ? design.family : design.family + " " + design.style, .style: isPlain ? design.style : "Regular",
            .identifier: versionText + ";" + design.vendor.string + ";" + safe, .fullName: full, .version: versionText, .postScriptName: safe,
        ]
        if !isPlain { texts[.typographicFamily] = design.family; texts[.typographicStyle] = design.style }
        for (k, t) in design.names { texts[k] = t }
        tables[.name] = names.write(texts, design.translatedNames)

        // `post`, with names in the order of the glyphs.
        var post = Draft()
        let hasNames = design.keepsGlyphNames && !isPostScript || design.keepsGlyphNames && !design.axes.isEmpty
        post.u32(hasNames ? 0x20000 : 0x30000); post.u32(Int((m.italicAngle * 65536).rounded())); post.u16(whole(m.underlinePosition)); post.u16(whole(m.underlineThickness))
        post.u32(design.isMonospaced ? 1 : 0); for _ in 0..<4 { post.u32(0) }
        if hasNames {
            var own: [UInt8] = [], count = 0
            post.u16(glyphs.count)
            for g in glyphs {
                if let n = GlyphNames.standard[g.name] { post.u16(n) } else { post.u16(258 &+ count); count &+= 1; let t = g.name.utf8.prefix(255); own.append(UInt8(t.count)); own += t }
            }
            post.bytes += own
        }
        tables[.post] = post.bytes

        var ranges = [0, 0, 0, 0], first = 0xFFFF, last = 0, pages = 0
        for g in glyphs { for c in g.characters {
            let v = Int(c.value)
            first = min(first, v); last = max(last, min(v, 0xFFFF))
            if let b = UnicodeRangeBits.bit(of: c.value) { ranges[b / 32] |= 1 &<< (b % 32) }
            if v > 0xFFFF { ranges[1] |= 1 &<< 25 }
            // A letter that only that page has.
            for (bit, letter) in [(0, 0xE6), (1, 0x10D), (2, 0x436), (3, 0x3C9), (4, 0x131), (5, 0x5D0), (6, 0x627), (7, 0x101), (8, 0x1A1), (16, 0xE1A), (17, 0x3044), (18, 0x4E2D), (19, 0xAC00), (20, 0x4E00)] where v == letter { pages |= 1 &<< bit }
        } }
        let wide = advances.filter { $0 > 0 }, (x, cap, strike) = heights
        var d = Draft()
        let sizes = [TableField.smallestSize, .largestSize], hasSizes = sizes.contains { design.fields[$0] != nil }
        d.u16(hasSizes ? 5 : 4); d.u16(wide.isEmpty ? 0 : (wide.reduce(0, +) &+ wide.count / 2) / wide.count); d.u16(design.weight); d.u16(design.width); d.u16(0)
        for v in [em &* 65 / 100, em &* 6 / 10, 0, em &* 75 / 1000, em &* 65 / 100, em &* 6 / 10, 0, em &* 35 / 100] { d.u16(v) }
        d.u16(whole(m.strikeoutThickness)); d.u16(whole(strike)); d.u16(0); for _ in 0..<10 { d.u8(0) }
        for r in ranges { d.u32(r) }
        d.u32(Int(design.vendor.rawValue))
        // Heights as they are here hold for lines, and names are put together from weight and width.
        d.u16((design.isItalic ? 1 : 0) | (isBold ? 32 : 0) | (!design.isItalic && !isBold ? 64 : 0) | 128)
        d.u16(min(first, 0xFFFF)); d.u16(last)
        d.u16(whole(m.ascender)); d.u16(whole(m.descender)); d.u16(whole(m.lineGap)); d.u16(max(0, box.3, whole(m.ascender))); d.u16(max(0, -box.1, -whole(m.descender)))
        d.u32(pages == 0 ? 1 : pages); d.u32(0); d.u16(whole(x)); d.u16(whole(cap)); d.u16(0); d.u16(0x20); d.u16(contextLength)
        if hasSizes { d.u16(0); d.u16(0xFFFF) }
        tables[.os2] = d.bytes
    }

    static func text(_ v: Float) -> String {
        let n = Int((v * 1000).rounded()), f = String(1000 &+ n % 1000).dropFirst()
        return String(n / 1000) + "." + f
    }

    /// How many glyphs any rule looks at.
    private var contextLength: Int {
        func length(_ l: GlyphLookup) -> Int {
            switch l.rule {
            case .sameAs: 0
            case .join(let all): all.keys.map { $0.count }.max() ?? 0
            case .inContext(let rules): rules.map { $0.glyphs.count &+ $0.after.count }.max() ?? 0
            case .replaceFromEnd(_, _, let after): 1 &+ after.count
            case .replace, .split, .choose, .move: 1
            default: 2
            }
        }
        return (design.lookups + design.features.flatMap { $0.lookups + $0.variants.flatMap { $0.lookups } }).map(length).max() ?? (design.kerning.isEmpty ? 0 : 2)
    }
}

/// Texts for `name`, and numbers for those that other tables show.
struct NameList {
    private var own: [TranslatedText] = []
    /// The number of the first text. Those before are the font's names, and what the design has by number.
    private let first: Int
    init(_ design: FontDesign) {
        first = (Array(design.names.keys) + design.translatedNames.values.flatMap { Array($0.keys) }).reduce(256) { max($0, $1.rawValue &+ 1) }
    }
    /// The number of a text, a new one or one that it had before.
    mutating func id(_ text: TranslatedText) -> Int {
        if let n = own.firstIndex(of: text) { return first &+ n }
        own.append(text)
        return first &+ own.count &- 1
    }
    mutating func id(_ text: String) -> Int { id(TranslatedText(text)) }
    /// The first of numbers that follow each other.
    mutating func ids(_ texts: [TranslatedText]) -> Int { own += texts; return first &+ own.count &- texts.count }

    func write(_ texts: [NameKind: String], _ translated: [String: [NameKind: String]]) -> [UInt8] {
        var records: [(language: Int, id: Int, text: String)] = [], tags: [String] = []
        for (k, t) in texts { records.append((0x409, k.rawValue, t)) }
        var translated = translated
        for (i, t) in own.enumerated() {
            records.append((0x409, first &+ i, t.text))
            for (tag, other) in t.others { translated[tag, default: [:]][NameKind(rawValue: first &+ i)] = other }
        }
        for (tag, list) in translated.sorted(by: { $0.key < $1.key }) {
            let known = WindowsLanguage.number(of: tag)
            if known == nil { tags.append(tag) }
            for (k, t) in list { records.append((known ?? 0x7FFF &+ tags.count, k.rawValue, t)) }
        }
        records.sort { ($0.language, $0.id) < ($1.language, $1.id) }
        var d = Draft(), texts: [UInt8] = [], places: [String: Int] = [:]
        func place(_ s: String) -> (Int, Int) {
            let size = s.utf16.count &* 2
            if let p = places[s] { return (size, p) }
            places[s] = texts.count
            for u in s.utf16 { texts.put16(Int(u)) }
            return (size, texts.count &- size)
        }
        d.u16(tags.isEmpty ? 0 : 1); d.u16(records.count); d.u16(6 &+ records.count &* 12 &+ (tags.isEmpty ? 0 : 2 &+ tags.count &* 4))
        for r in records { let p = place(r.text); d.u16(3); d.u16(1); d.u16(r.language); d.u16(r.id); d.u16(p.0); d.u16(p.1) }
        if !tags.isEmpty { d.u16(tags.count); for t in tags { let p = place(t); d.u16(p.0); d.u16(p.1) } }
        return d.bytes + texts
    }
}
