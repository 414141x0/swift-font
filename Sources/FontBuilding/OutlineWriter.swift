// FontBuilding/OutlineWriter.swift
// `glyf` with `gvar`, `CFF ` and `CFF2`.

import FontCore
import FontParser
import FontSubsetter

extension FontWriter {
    // MARK: - TrueType

    /// Writes the outlines, and returns `maxp` and which kind of `loca` it is.
    mutating func trueType(_ tolerance: Float) throws(FontDesignError) -> (Draft, Int) {
        var glyf: [UInt8] = [], offsets = [0], changes: [[TupleVariation]] = [], regions = VariationRegions(axes: design.axes.count), optimizer = DeltaOptimizer()
        var most = (points: 0, contours: 0, partPoints: 0, partContours: 0, code: 0, parts: 0, depth: 0)
        func depth(_ g: Int) -> Int { drafts[g].parts.map(depth).max().map { $0 &+ 1 } ?? 0 }
        let isVarying = !design.axes.isEmpty
        boxes = []
        for g in glyphs.indices {
            let raw = drafts[g], n = raw.coordinateCount
            // Only what can move with the design space, and has no path beside it, can stay a part.
            let hasParts = !isComposite[g] && !raw.parts.isEmpty && raw.kinds.isEmpty && raw.parts.indices.allSatisfy { i in
                let at = n &+ i &* 6, first = raw.masters[0][at..<at &+ 4]
                return first.allSatisfy { abs($0) < 2 } && raw.masters.allSatisfy { $0[at..<at &+ 4] == first }
            }
            let whole = try outline(g), d = hasParts ? raw : whole, outline = QuadraticOutline(whole, tolerance: tolerance)
            func corners(_ p: [Point2D]) -> Box? {
                if p.isEmpty { return nil }
                return p.reduce((Int.max, Int.max, Int.min, Int.min)) { b, p in let x = rounded(p.x), y = rounded(p.y); return (min(b.0, x), min(b.1, y), max(b.2, x), max(b.3, y)) }
            }
            let box = corners(outline.masters[0])
            boxes.append(isComposite[g] ? corners(QuadraticOutline(try flattened(g), tolerance: tolerance).masters[0]) : box)
            var out = Draft(), code = glyphs[g].instructions
            if design.hinting == nil { code = [] }
            // Points, or where parts go, of each master.
            var x: [[Float]], y: [[Float]], ends: [Int] = []
            if hasParts {
                x = raw.masters.map { m in raw.parts.indices.map { Float(rounded(m[n &+ $0 &* 6 &+ 4])) } }
                y = raw.masters.map { m in raw.parts.indices.map { Float(rounded(m[n &+ $0 &* 6 &+ 5])) } }
            } else {
                x = outline.masters.map { $0.map { Float(rounded($0.x)) } }
                y = outline.masters.map { $0.map { Float(rounded($0.y)) } }
                ends = outline.ends
            }
            if let box {
                out.u16(hasParts ? -1 : ends.count)
                for v in [box.0, box.1, box.2, box.3] { out.u16(v) }
                if hasParts {
                    for (i, p) in raw.parts.enumerated() {
                        let t = raw.masters[0][(n &+ i &* 6)...].prefix(4).map { rounded($0 * 16384) }, (dx, dy) = (Int(x[0][i]), Int(y[0][i]))
                        let isWide = Int8(exactly: dx) == nil || Int8(exactly: dy) == nil
                        let scale = t[1] != 0 || t[2] != 0 ? 0x80 : t[0] != t[3] ? 0x40 : t[0] != 16384 ? 8 : 0
                        out.u16(6 | (isWide ? 1 : 0) | scale | (i &+ 1 < raw.parts.count ? 0x20 : code.isEmpty ? 0 : 0x100) | (i == 0 && isVarying ? 0x400 : 0)); out.u16(p)
                        if isWide { out.u16(dx); out.u16(dy) } else { out.u8(dx); out.u8(dy) }
                        for k in scale == 0x80 ? [0, 1, 2, 3] : scale == 0x40 ? [0, 3] : scale == 8 ? [0] : [] { out.u16(min(t[k], 0x7FFF)) }
                    }
                    if !code.isEmpty { out.u16(code.count); out.bytes += code }
                } else {
                    for e in ends { out.u16(e) }
                    out.u16(code.count); out.bytes += code
                    var flags: [UInt8] = outline.isOnCurve.map { $0 ? 1 : 0 }
                    // Strokes of variable fonts may lie over each other.
                    if isVarying { flags[0] |= 0x40 }
                    GlyphPoints.write(&flags, x[0], y[0], &out.bytes)
                }
                if x[0].count > 0x7FFF || ends.count > 0x7FFF { throw .tooMuch(.glyf) }
            }
            most.code = max(most.code, code.count)
            if hasParts {
                most.partPoints = max(most.partPoints, outline.isOnCurve.count); most.partContours = max(most.partContours, outline.ends.count)
                most.parts = max(most.parts, raw.parts.count); most.depth = max(most.depth, depth(g))
            } else { most.points = max(most.points, outline.isOnCurve.count); most.contours = max(most.contours, outline.ends.count) }
            glyf += out.bytes
            if glyf.count & 1 != 0 { glyf.append(0) }
            offsets.append(glyf.count)

            guard isVarying else { continue }
            var list: [TupleVariation] = []
            if !d.places.isEmpty {
                // Four more points hold the glyph's edges.
                for (m, i) in (0..<d.masters.count).enumerated() {
                    let origin = d.verticalOrigin[i]
                    x[m] += [0, d.advance[i], 0, 0]; y[m] += [0, 0, origin, origin - d.verticalAdvance[i]]
                }
                let model = space.model(for: d.places), dx = model.deltas(x), dy = model.deltas(y)
                for (k, r) in model.regions.enumerated() where dx[k].contains(where: { $0 != 0 }) || dy[k].contains(where: { $0 != 0 }) {
                    var v = TupleVariation(region: regions.add(r), points: nil, x: dx[k], y: dy[k])
                    optimizer.shorten(&v, x[0], y[0], ends)
                    list.append(v)
                }
                regions.use(list)
            }
            changes.append(list)
        }
        let isLong = glyf.count > 0x1FFFE
        var loca = Draft()
        for o in offsets { isLong ? loca.u32(o) : loca.u16(o / 2) }
        tables[.glyf] = glyf.isEmpty ? [0] : glyf
        tables[.loca] = loca.bytes
        if isVarying { tables[.gvar] = TrueTypeOutlines.writeVariations(changes, regions) }
        var maxp = Draft()
        let h = design.hinting
        maxp.u32(0x10000)
        for v in [glyphs.count, most.points, most.contours, most.partPoints, most.partContours, h == nil ? 1 : 2, h?.twilightPoints ?? 0, h?.storage ?? 0, h?.functionCount ?? 0, 0, h?.stackDepth ?? 0, most.code, most.parts, most.depth] { maxp.u16(v) }
        return (maxp, isLong ? 1 : 0)
    }

    // MARK: - PostScript

    mutating func postScript() throws(FontDesignError) -> [UInt8] {
        let isCFF2 = !design.axes.isEmpty
        let widths = drafts.map { rounded($0.advance[0]) }, usual = Self.mostCommon(widths)
        var codes: [[UInt8]] = [], stems: [Int] = [], groups: [(model: Int, regions: [Int])] = [], regions: [[Tent]] = []
        func group(_ n: Int) -> Int {
            if let k = groups.firstIndex(where: { $0.model == n }) { return k }
            groups.append((n, space.models[n].regions.map { r in regions.firstIndex(of: r) ?? { regions.append(r); return regions.count &- 1 }() }))
            return groups.count &- 1
        }
        // What letters share is written first: its group of masters is the one that needs no number.
        var finder = StemFinder(design.unitsPerEm), hints = Draft()
        if design.fitsOutlines || design.stems != nil {
            let shared = if let s = design.stems { try shared(s, &finder) } else { try studyStems(&finder) }
            writeStems(shared, &hints)
            if !shared.places.isEmpty { _ = group(space.model(shared.places)) }
        }
        boxes = []
        for g in glyphs.indices {
            let d = try outline(g), (kinds, path) = Self.cubics(d)
            var points = path, plan = StemPlan()
            if let h = glyphs[g].hints, !kinds.isEmpty { plan = try self.plan(h, glyphs[g].name, d.places, &points) }
            else if design.fitsOutlines, !kinds.isEmpty { plan = finder.plan(kinds, points) }
            if isComposite[g] { let (kinds, points) = Self.cubics(try flattened(g)); boxes.append(CharstringEncoder.box(kinds, points[0])) }
            else { boxes.append(CharstringEncoder.box(kinds, points[0])) }
            var changes: [[Float]] = [], number = 0
            if !d.places.isEmpty, !kinds.isEmpty {
                let n = space.model(d.places)
                changes = space.models[n].deltas(points)
                number = group(n)
            }
            var e = CharstringEncoder(kinds, points[0], changes, plan, count: path[0].count, isCFF2: isCFF2)
            if number > 0 { CFFWriter.number(number, &e.out); e.out.u8(15) }
            e.write(width: isCFF2 || widths[g] == usual ? nil : widths[g] &- usual)
            codes.append(e.out.bytes); stems.append(e.stemCount)
        }

        var box = [Int.max, Int.max, Int.min, Int.min], matrix = Draft()
        for b in boxes { if let b { box = [min(box[0], b.0), min(box[1], b.1), max(box[2], b.2), max(box[3], b.3)] } }
        if box[0] == .max { box = [0, 0, 0, 0] }
        if design.unitsPerEm != 1000 {
            for i in 0..<6 { CFFWriter.real(i == 0 || i == 3 ? 1 / Double(design.unitsPerEm) : 0, &matrix) }
            CFFWriter.put(1207, &matrix)
        }
        var parts = Subroutines([], stems: [], isCFF2: isCFF2)
        if design.sharesOutlines { parts = Subroutines(codes, stems: stems, isCFF2: isCFF2); codes = parts.glyphs }
        let glyphIndex = CFFWriter.index(codes, wide: isCFF2), globals = CFFWriter.index(parts.global, wide: isCFF2), locals = parts.local.isEmpty ? [] : CFFWriter.index(parts.local, wide: isCFF2)
        var out = Draft()
        if isCFF2 {
            var store = Draft()
            if !groups.isEmpty {
                var graph = TableGraph(), list = Draft(), d = Draft()
                list.u16(design.axes.count); list.u16(regions.count)
                for r in regions { for t in r { for v in [t.start, t.peak, t.end] { list.u16(VariationRegions.fixed(v)) } } }
                d.u16(1); d.link(graph.add(list), width: 4); d.u16(groups.count)
                for g in groups { var e = Draft(); e.u16(0); e.u16(0); e.u16(g.regions.count); for r in g.regions { e.u16(r) }; d.link(graph.add(e), width: 4) }
                let bytes = graph.pack(d, usesSpaces: false) ?? []
                store.u16(bytes.count); store.bytes += bytes
            }
            func top(_ at: Int) -> Draft {
                var t = matrix
                if store.count > 0 { CFFWriter.offset(at, &t); CFFWriter.put(24, &t) }
                CFFWriter.offset(at &+ store.count, &t); CFFWriter.put(17, &t)
                CFFWriter.offset(at &+ store.count &+ glyphIndex.count, &t); CFFWriter.put(1236, &t)
                return t
            }
            let size = top(0).count, at = 5 &+ size &+ globals.count
            var font = Draft()
            // Counted from the start of the private part.
            if !locals.isEmpty { CFFWriter.offset(hints.count &+ 6, &hints); hints.u8(19) }
            CFFWriter.number(hints.count, &font); CFFWriter.offset(at, &font); CFFWriter.put(18, &font)
            out.u8(2); out.u8(0); out.u8(5); out.u16(size)
            out.bytes += top(at &+ hints.count &+ locals.count).bytes
            out.bytes += globals; out.bytes += hints.bytes; out.bytes += locals
            out.bytes += store.bytes; out.bytes += glyphIndex; out.bytes += CFFWriter.index([font.bytes], wide: true)
            return out.bytes
        }
        var strings: [[UInt8]] = [], ids: [Int] = []
        for g in glyphs.dropFirst() { if let n = GlyphNames.standardCFF[g.name] { ids.append(n) } else { strings.append(Array(g.name.utf8)); ids.append(390 &+ strings.count) } }
        let set = CFFWriter.charset(ids[...])
        if strings.count > 64_600 { throw .tooMuch(.cff) }
        CFFWriter.number(usual, &hints); CFFWriter.put(20, &hints); CFFWriter.number(usual, &hints); CFFWriter.put(21, &hints)
        if !locals.isEmpty {
            // Counted from the start of this.
            CFFWriter.offset(hints.count &+ 6, &hints); hints.u8(19)
        }
        let name = CFFWriter.index([Array((design.names[.postScriptName] ?? design.family + "-" + design.style).utf8.filter { $0 > 0x20 && $0 < 0x7F && !"[](){}<>/%".utf8.contains($0) })], wide: false)
        let stringIndex = CFFWriter.index(strings, wide: false)
        func top(_ at: Int) -> [UInt8] {
            var t = matrix
            for v in box { CFFWriter.number(v, &t) }; CFFWriter.put(5, &t)
            CFFWriter.offset(at, &t); CFFWriter.put(15, &t)
            CFFWriter.offset(at &+ set.count, &t); CFFWriter.put(17, &t)
            CFFWriter.number(hints.count, &t); CFFWriter.offset(at &+ set.count &+ glyphIndex.count, &t); CFFWriter.put(18, &t)
            return CFFWriter.index([t.bytes], wide: false)
        }
        let at = 4 &+ name.count &+ top(0).count &+ stringIndex.count &+ globals.count
        out.u8(1); out.u8(0); out.u8(4); out.u8(4)
        out.bytes += name; out.bytes += top(at); out.bytes += stringIndex
        out.bytes += globals
        out.bytes += set; out.bytes += glyphIndex; out.bytes += hints.bytes; out.bytes += locals
        return out.bytes
    }

    /// Zones and thicknesses, as steps from one to the next.
    private mutating func writeStems(_ s: FoundStems, _ out: inout Draft) {
        func write(_ lists: [[Float]], _ op: Int) {
            guard let first = lists.first, !first.isEmpty else { return }
            let changes = s.places.isEmpty ? [] : space.model(for: s.places).deltas(lists)
            func steps(_ v: [Float]) -> [Int] { v.indices.map { Int($0 == 0 ? v[0] : v[$0] - v[$0 &- 1]) } }
            for v in steps(first) { CFFWriter.number(v, &out) }
            if changes.contains(where: { $0.contains { $0 != 0 } }) {
                let all = changes.map(steps)
                for i in first.indices { for c in all { CFFWriter.number(c[i], &out) } }
                CFFWriter.number(first.count, &out); out.u8(23)
            }
            CFFWriter.put(op, &out)
        }
        write(s.heights, 6); write(s.depths, 7); write(s.family.heights, 8); write(s.family.depths, 9)
        // Up to about 40 pixels round letters are as high as flat ones. That can't be so if a zone is higher than a pixel then.
        let zones = (s.heights + s.depths).flatMap { v in stride(from: 0, to: v.count, by: 2).map { v[$0 &+ 1] - v[$0] } }
        let scale = s.scale ?? min(39.625 / Float(design.unitsPerEm), 0.99 / max(1, zones.max() ?? 0))
        if abs(scale - 0.039625) > 0.00001 {
            CFFWriter.real((Double(scale) * 1_000_000).rounded() / 1_000_000, &out)
            CFFWriter.put(1209, &out)
        }
        let shift = s.shift.map { rounded($0) } ?? max(1, design.unitsPerEm &* 7 / 1000)
        if shift != 7 { CFFWriter.number(shift, &out); CFFWriter.put(1210, &out) }
        CFFWriter.number(rounded(s.fuzz ?? 0), &out); CFFWriter.put(1211, &out)
        write(s.level, 10); write(s.upright, 11)
        if s.places.isEmpty { write([s.levels], 1212); write([s.uprights], 1213) }
        // `CFF2` doesn't have it.
        if s.isBold, design.axes.isEmpty { CFFWriter.number(1, &out); CFFWriter.put(1214, &out) }
        if s.isIdeographic { CFFWriter.number(1, &out); CFFWriter.put(1217, &out) }
    }

    /// Cubic curves only, with whole numbers.
    static func cubics(_ d: GlyphDraft) -> (kinds: [PathRecorder.Kind], points: [[Float]]) {
        let n = d.coordinateCount
        return (d.kinds.map { $0 == .quad ? .cubic : $0 }, d.masters.map { m in
            var out: [Float] = [], at = 0
            out.reserveCapacity(n)
            for k in d.kinds {
                let size = k == .cubic ? 6 : k == .quad ? 4 : 2
                if k == .quad {
                    for e in [at &- 2, at &+ 2] { for i in 0..<2 { out.append(m[e &+ i] + (m[at &+ i] - m[e &+ i]) * (2 / 3)) } }
                    out.append(m[at &+ 2]); out.append(m[at &+ 3])
                } else { out += m[at..<at &+ size] }
                at &+= size
            }
            for i in out.indices { out[i] = Float(rounded(out[i])) }
            return out
        })
    }
}

/// Writes one outline as a charstring, with the shortest operators that there are for it.
private struct CharstringEncoder {
    var out = Draft()
    private let kinds: [PathRecorder.Kind], isCFF2: Bool
    /// Steps from point to point, and how these change in each region.
    private var steps: [Int], changes: [[Int]]
    /// Whether a step is always zero.
    private var isZero: [Bool]
    /// How many of the last steps are about level and upright stems, and which ones count from where on.
    private let levels: Int, uprights: Int
    private var masks: [(at: Int, bits: StemMask)]
    private let counters: [StemMask]
    /// Every value of a blend takes one more place on the stack for each region. The number of a shared part needs one, too.
    private let limit: Int
    var stemCount: Int { (levels &+ uprights) / 2 }

    /// The path has `count` coordinates. Edges of stems may follow.
    init(_ kinds: [PathRecorder.Kind], _ points: [Float], _ changes: [[Float]], _ stems: StemPlan, count: Int, isCFF2: Bool) {
        self.isCFF2 = isCFF2
        limit = isCFF2 ? max(6, 480 / (changes.count &+ 1)) : 47
        func steps(_ v: [Float]) -> [Int] { (0..<count).map { Int($0 < 2 ? v[$0] : v[$0] - v[$0 &- 2]) } }
        var kinds = kinds, all = [steps(points)] + changes.map(steps)
        // A line back to the start goes without saying.
        var at = 0, first = 0, drop: [(kind: Int, at: Int)] = []
        for (i, k) in kinds.enumerated() {
            if k == .move { first = at }
            let isLast = i &+ 1 == kinds.count || kinds[i &+ 1] == .move
            if isLast, k == .line, ([points] + changes).allSatisfy({ $0[at] == $0[first] && $0[at &+ 1] == $0[first &+ 1] }) { drop.append((i, at)) }
            at &+= k == .cubic ? 6 : 2
        }
        masks = stems.masks; counters = stems.counters; levels = stems.level.count &* 2; uprights = stems.upright.count &* 2
        for d in drop.reversed() {
            kinds.remove(at: d.kind)
            for i in masks.indices where masks[i].at > d.kind { masks[i].at &-= 1 }
            for m in all.indices {
                // The next contour starts from where this one ends now.
                if d.at &+ 2 < all[m].count { all[m][d.at &+ 2] &+= all[m][d.at]; all[m][d.at &+ 3] &+= all[m][d.at &+ 1] }
                all[m].removeSubrange(d.at..<d.at &+ 2)
            }
        }
        // Two numbers for each stem: from the end of the last one, and how far. Edges without a partner have a width that says so.
        for (k, m) in ([points] + changes).enumerated() {
            for list in [stems.level, stems.upright] {
                var end = 0
                for (n, s) in list.enumerated() {
                    // Each operator starts anew.
                    if n % (limit / 2) == 0 { end = 0 }
                    let low = s.low < 0 ? Int(m[s.high]) : Int(m[s.low]) &+ (s.high < 0 && k == 0 ? 21 : 0)
                    let high = s.high < 0 ? Int(m[s.low]) : Int(m[s.high]) &- (s.low < 0 && k == 0 ? 20 : 0)
                    all[k].append(low &- end); all[k].append(high &- low)
                    end = high
                }
            }
        }
        self.kinds = kinds
        self.steps = all[0]; self.changes = Array(all.dropFirst())
        isZero = all[0].indices.map { i in all.allSatisfy { $0[i] == 0 } }
    }

    mutating func write(width: Int?) {
        if let width { CFFWriter.number(width, &out) }
        var i = 0, at = 0, mask = 0
        let isPlain = masks.isEmpty && counters.isEmpty, most = limit & ~1
        var stem = steps.count &- levels &- uprights
        let middle = stem &+ levels
        while stem < middle { let next = min(stem &+ most, middle); put(Array(stem..<next), isPlain ? 1 : 18); stem = next }
        while steps.count &- stem > (isPlain ? 0 : most) { let next = min(stem &+ most, steps.count); put(Array(stem..<next), isPlain ? 3 : 23); stem = next }
        // Upright stems right before a mask need no operator of their own.
        for (n, c) in counters.enumerated() { put(n == 0 ? Array(stem..<steps.count) : [], 20); out.bytes += c.bytes; stem = steps.count }
        if !masks.isEmpty { put(Array(stem..<steps.count), 19); out.bytes += masks[0].bits.bytes; mask = 1 }
        while i < kinds.count {
            while mask < masks.count, masks[mask].at <= i {
                if mask &+ 1 == masks.count || masks[mask &+ 1].at > i { out.u8(19); out.bytes += masks[mask].bits.bytes }
                mask &+= 1
            }
            let kinds = kinds[..<(mask < masks.count ? masks[mask].at : kinds.count)]
            switch kinds[i] {
            case .move:
                if isZero[at] { put([at &+ 1], 4) } else if isZero[at &+ 1] { put([at], 22) } else { put([at, at &+ 1], 21) }
                i &+= 1; at &+= 2
            case .line:
                var list: [Int] = [], isAcross = isZero[at &+ 1]
                if isAcross || isZero[at] {
                    let op = isAcross ? 6 : 7
                    while i < kinds.endIndex, kinds[i] == .line, list.count < limit, isAcross ? isZero[at &+ 1] : isZero[at] { list.append(isAcross ? at : at &+ 1); isAcross.toggle(); i &+= 1; at &+= 2 }
                    put(list, op)
                } else {
                    while i < kinds.endIndex, kinds[i] == .line, list.count &+ 2 <= limit, !isZero[at], !isZero[at &+ 1] { list += [at, at &+ 1]; i &+= 1; at &+= 2 }
                    // So can a single curve.
                    var op = 5
                    if i < kinds.endIndex, kinds[i] == .cubic, isSlanted(at), isSlanted(at &+ 4), i &+ 1 == kinds.endIndex || kinds[i &+ 1] != .cubic || !isSlanted(at &+ 6) || !isSlanted(at &+ 10), list.count &+ 6 <= limit { list += at..<at &+ 6; i &+= 1; at &+= 6; op = 25 }
                    put(list, op)
                }
            default:
                var list: [Int] = []
                var op = form(at)
                // Only the first curve of a list can start askew, and only the last one end so.
                if op == 8 { op = isZero[at &+ 1] ? 31 : isZero[at] ? 30 : isZero[at &+ 5] ? 27 : isZero[at &+ 4] ? 26 : 8 }
                if op == 27, !isZero[at &+ 1] { list.append(at &+ 1) } else if op == 26, !isZero[at] { list.append(at) }
                var next = op, isDone = false
                while i < kinds.endIndex, kinds[i] == .cubic, list.count &+ (op == 8 ? 6 : 5) <= limit, !isDone {
                    let own = form(at)
                    switch next {
                    case 31:
                        guard isZero[at &+ 1], own == 31 || own == 8 else { isDone = true; continue }
                        list += [at, at &+ 2, at &+ 3, at &+ 5]; next = 30
                        if own == 8 { list.append(at &+ 4); isDone = true }
                    case 30:
                        guard isZero[at], own == 30 || own == 8 else { isDone = true; continue }
                        list += [at &+ 1, at &+ 2, at &+ 3, at &+ 4]; next = 31
                        if own == 8 { list.append(at &+ 5); isDone = true }
                    case 27:
                        guard own == 27 || list.count == 1 else { isDone = true; continue }
                        list += [at, at &+ 2, at &+ 3, at &+ 4]
                    case 26:
                        guard own == 26 || list.count == 1 else { isDone = true; continue }
                        list += [at &+ 1, at &+ 2, at &+ 3, at &+ 5]
                    default:
                        guard own == 8, list.isEmpty || !isZero[at], list.isEmpty || !isZero[at &+ 1] else { isDone = true; continue }
                        list += at..<at &+ 6
                    }
                    i &+= 1; at &+= 6
                }
                // A single line can go along.
                if op == 8, i < kinds.endIndex, kinds[i] == .line, isSlanted(at), i &+ 1 == kinds.endIndex || kinds[i &+ 1] != .line || !isSlanted(at &+ 2), list.count &+ 2 <= limit { list += [at, at &+ 1]; i &+= 1; at &+= 2; op = 24 }
                put(list, op)
            }
        }
        if !isCFF2 { out.u8(14) }
    }

    /// Which operator fits a curve: by whether it starts and ends level or upright.
    private func form(_ p: Int) -> Int { isZero[p &+ 1] ? (isZero[p &+ 4] ? 31 : isZero[p &+ 5] ? 27 : 8) : isZero[p] ? (isZero[p &+ 5] ? 30 : isZero[p &+ 4] ? 26 : 8) : 8 }
    private func isSlanted(_ p: Int) -> Bool { !isZero[p] && !isZero[p &+ 1] }

    private mutating func put(_ places: [Int], _ op: Int) {
        var i = 0
        while i < places.count {
            func varies(_ i: Int) -> Bool { changes.contains { $0[places[i]] != 0 } }
            if !varies(i) { CFFWriter.number(steps[places[i]], &out); i &+= 1; continue }
            var k = i
            while k < places.count, varies(k), k == i || i &+ (k &+ 1 &- i) &* (changes.count &+ 1) < 500 { k &+= 1 }
            for p in places[i..<k] { CFFWriter.number(steps[p], &out) }
            for p in places[i..<k] { for c in changes { CFFWriter.number(c[p], &out) } }
            CFFWriter.number(k &- i, &out); out.u8(16)
            i = k
        }
        out.u8(op)
    }

    static func box(_ kinds: [PathRecorder.Kind], _ v: [Float]) -> FontWriter.Box? {
        if kinds.isEmpty { return nil }
        var r = Rect2D.empty, at = 0
        for k in kinds {
            if k == .cubic {
                func ends(_ i: Int) -> (Float, Float) {
                    let a = v[at &- 2 &+ i], b = v[at &+ i], c = v[at &+ 2 &+ i], d = v[at &+ 4 &+ i]
                    // Where the slope is zero.
                    let x = d - 3 * c + 3 * b - a, y = c - 2 * b + a, z = b - a, root = y * y - x * z
                    var times: [Float] = [0, 1]
                    if root >= 0 { let s = root.squareRoot(), q = -(y + (y < 0 ? -s : s)); if x != 0 { times.append(q / x) }; if q != 0 { times.append(z / q) } }
                    var lo = Float.infinity, hi = -Float.infinity
                    for t in times where t >= 0 && t <= 1 { let u = 1 - t, p = u * u * u * a + 3 * u * u * t * b + 3 * u * t * t * c + t * t * t * d; lo = min(lo, p); hi = max(hi, p) }
                    return (lo, hi)
                }
                let x = ends(0), y = ends(1)
                r.include(Point2D(x: x.0, y: y.0)); r.include(Point2D(x: x.1, y: y.1))
                at &+= 6
            } else { r.include(Point2D(x: v[at], y: v[at &+ 1])); at &+= 2 }
        }
        return (Int(r.minX.rounded(.down)), Int(r.minY.rounded(.down)), Int(r.maxX.rounded(.up)), Int(r.maxY.rounded(.up)))
    }
}
