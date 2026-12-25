import Foundation
import FontBuilding
import FontCore
import FontHinting
import FontParser
import FontLayout
import FontShaper
import FontSubsetter
import FontUnicode

/// Makes a smaller font, says how long that took, and with `--check` compares it with the original.
func makeSubset(_ arguments: [String]) {
    let paths = arguments.filter { !$0.hasPrefix("--") }
    guard paths.count >= 2, let data = loadFile(paths[0]), let face = try? FontFace(data: data) else { print("usage: subset <font> <out> [options]"); exit(2) }
    var request = SubsetRequest(.only([])), isCheck = false, times = 0, fuzz = 0, from = 0, shapes = false, hints = false, builds = false, texts: [[UInt32]] = [], other: [UInt8]?
    func tags(_ s: Substring) -> [Tag] { s.split(separator: ",").map { Tag(ascii: String($0.prefix(4)).padding(toLength: 4, withPad: " ", startingAt: 0)) } }
    for a in arguments where a.hasPrefix("--") {
        let parts = a.dropFirst(2).split(separator: "=", maxSplits: 1), value = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "text": texts.append(value.unicodeScalars.map { $0.value }); request.characters = .only(value.unicodeScalars.map { $0.value })
        case "text-file": request.characters = .only(Array(Set(String(decoding: loadFile(String(value)) ?? [], as: UTF8.self).unicodeScalars.map { $0.value })).sorted())
        case "unicodes":
            if value == "*" { request.characters = .all; break }
            var list: [UInt32] = []
            for r in value.split(separator: ",") {
                let e = r.split(separator: "-").compactMap { UInt32($0, radix: 16) }
                if let first = e.first, let last = e.last { list += Array(first...last) }
            }
            request.characters = .only(list)
        case "gids": for r in value.split(separator: ",") { let e = r.split(separator: "-").compactMap { UInt32($0) }; if let x = e.first, let y = e.last { request.glyphs += Array(x...y) } }
        case "axes":
            for x in value.split(separator: ",") {
                let kv = x.split(separator: "=")
                guard kv.count == 2 else { continue }
                let tag = tags(kv[0])[0], v = kv[1].split(separator: ":").compactMap { Float($0) }
                request.axes.append((tag, kv[1] == "drop" ? .pinnedToDefault : v.count == 1 ? .pinned(v[0]) : v.count == 2 ? .limited(v[0]...v[1], default: nil) : .limited(v[0]...v[2], default: v[1])))
            }
        case "features": request.features = value == "*" ? .all : value == "" ? .only([]) : .only(tags(value))
        case "features+": request.features = .standardAnd(tags(value))
        case "scripts": request.scripts = value == "*" ? nil : tags(value)
        case "no-hints": request.keepsHints = false
        case "no-layout": request.keepsLayout = false
        case "keep-numbers": request.keepsGlyphNumbers = true
        case "names": request.keepsGlyphNames = true
        case "check": isCheck = true
        case "against": other = loadFile(String(value)); isCheck = true
        case "time": times = Int(value) ?? 5
        case "fuzz": fuzz = Int(value) ?? 1000
        case "shape": shapes = true
        case "hint": hints = true
        case "build": builds = true
        case "from": from = Int(value) ?? 0
        case "map": break
        default: print("unknown option \(a)"); exit(2)
        }
    }
    if fuzz > 0 { damage(face.data, request, from..<from + fuzz, shapes: shapes, hints: hints, builds: builds); return }
    let subset: FontSubset
    do { subset = try FontSubsetter.subset(face, request) } catch { print("error \(error)"); exit(3) }
    try? Data(subset.data).write(to: URL(fileURLWithPath: paths[1]))
    if times > 0 {
        var best = Double.infinity
        for _ in 0..<times {
            let start = ContinuousClock.now
            _ = try? FontSubsetter.subset(face, request)
            best = min(best, (ContinuousClock.now - start) / .milliseconds(1))
        }
        print("time \(best)")
    }
    print("size \(subset.data.count) glyphs \(subset.glyphs.count)")
    if arguments.contains("--map") { print("map " + subset.glyphs.map { $0.map { String($0) } ?? "-" }.joined(separator: " ")) }
    if isCheck {
        // Someone else's subset with the same glyphs can be judged in the same way.
        let problems = compare(face, other ?? subset.data, subset.glyphs, request)
        for p in problems.prefix(12) { print("  \(p)") }
        print("problems \(problems.count)")
        exit(problems.isEmpty ? 0 : 1)
    }
}

/// Records an outline as numbers.
private struct Recorder: OutlineSink {
    var kinds: [UInt8] = [], points: [Point2D] = []
    mutating func moveTo(_ p: Point2D) { kinds.append(0); points.append(p) }
    mutating func lineTo(_ p: Point2D) { kinds.append(1); points.append(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { kinds.append(2); points += [control, to] }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { kinds.append(3); points += [c1, c2, to] }
    mutating func close() { kinds.append(4) }
}

private func compare(_ face: FontFace, _ data: [UInt8], _ glyphs: [UInt32?], _ request: SubsetRequest) -> [String] {
    var problems: [String] = []
    guard let small = try? FontFace(data: data) else { return ["can't be read"] }
    // The system must take it too.

    // Several places in what is left of the design space.
    var places: [[(Tag, Float)]] = [[]]
    var pinned: [(Tag, Float)] = [], ranges: [(Tag, Float, Float, Float)] = []
    if face.isVariable {
        for a in face.axes {
            let lo = a.minimum, mid = a.defaultValue, hi = a.maximum
            func inside(_ v: Float) -> Float { min(max(v, lo), hi) }
            switch request.axes.last(where: { $0.0 == a.tag })?.1 {
            case .pinned(let v)?: pinned.append((a.tag, inside(v)))
            case .pinnedToDefault?: pinned.append((a.tag, mid))
            case .limited(let r, let d)?: ranges.append((a.tag, inside(r.lowerBound), min(max(d ?? mid, inside(r.lowerBound)), inside(r.upperBound)), inside(r.upperBound)))
            // Hidden axes are for glyphs made of others, which may break if someone else sets them.
            case nil: ranges.append(a.isHidden || name(a.tag).allSatisfy(\.isNumber) ? (a.tag, mid, mid, mid) : (a.tag, lo, mid, hi))
            }
        }
        for t in [Float(0), 0.35, 1] { places.append(ranges.map { ($0.0, $0.1 + ($0.3 - $0.1) * t) }) }
        for (i, r) in ranges.enumerated().prefix(4) { for v in [r.1, r.3] { places.append(ranges.enumerated().map { ($1.0, $0 == i ? v : $1.2) }) } }
        places[0] = ranges.map { ($0.0, $0.2) }
    }
    var newNumber: [UInt32: UInt32] = [:]
    for (n, o) in glyphs.enumerated() { if let o { newNumber[o] = UInt32(n) } }
    let dotted = CharacterMap(face)[0x25CC]
    let before = ShapingFace(face), after = ShapingFace(small)
    var worst: Float = 0
    for place in places {
        let where_ = place.map { "\(name($0.0))=\($0.1)" }.joined(separator: ",")
        let old = face.normalizedCoordinates(for: pinned + place), new = small.normalizedCoordinates(for: place)
        var a = GlyphOutliner(face, coordinates: old), b = GlyphOutliner(small, coordinates: new), bad = 0
        for (n, o) in glyphs.enumerated() {
            guard let o else { continue }
            var x = Recorder(), y = Recorder()
            a.draw(o, into: &x); b.draw(UInt32(n), into: &y)
            // Rounding of deltas may add up to a bit more than a unit.
            var far: Float = 0
            if x.kinds == y.kinds { for (p, q) in zip(x.points, y.points) { far = max(far, abs(p.x - q.x), abs(p.y - q.y)) } } else { far = .infinity }
            // Kinds differ also if points that were on a line now fall together.
            if far == .infinity, x.points.count == y.points.count { far = 0; for (p, q) in zip(x.points, y.points) { far = max(far, abs(p.x - q.x), abs(p.y - q.y)) } }
            if request.axes.isEmpty ? far > 0.01 : far > 3.5 { bad += 1; if bad == 1 { problems.append("glyph \(o) (now \(n)) at [\(where_)] is off by \(far); \(x.points.count) and \(y.points.count) points") } }
            if far != .infinity { worst = max(worst, far) }
        }
        if bad > 1 { problems.append("\(bad) glyphs differ at [\(where_)]") }

        // Text.
        guard request.keepsLayout, case .only(let list) = request.characters, request.scripts == nil else { continue }
        let known = list.filter { before.glyph(for: $0) != 0 }
        if known.isEmpty { continue }
        let one = ShapingFont(before, coordinates: old), two = ShapingFont(after, coordinates: new)
        var random = UInt64(7), wrong = 0
        for round in 0..<300 {
            var text: [UInt32] = []
            for _ in 0..<(round < known.count ? 1 : 2 + round % 7) { random = random &* 6364136223846793005 &+ 1442695040888963407; text.append(round < known.count ? known[round] : known[Int(random >> 33) % known.count]) }
            let string = String(String.UnicodeScalarView(text.compactMap(Unicode.Scalar.init))), utf8 = Array(string.utf8)
            var p = ShapeBuffer(), q = ShapeBuffer()
            for (k, isVertical) in [(0, false), (1, true)] where k == 0 || round % 4 == 0 {
                _ = k
                p.clear(); q.clear()
                p.addUTF8(utf8.span); q.addUTF8(utf8.span)
                p.guessSegmentProperties(); q.guessSegmentProperties()
                if isVertical { p.direction = .topToBottom; q.direction = .topToBottom }
                p.shape(with: one); q.shape(with: two)
                var same = p.count == q.count
                // Broken text gets a dotted circle, which nobody asked to keep.
                if (0..<p.count).contains(where: { newNumber[p.infos[$0].codepoint] == nil && p.infos[$0].codepoint == dotted }) { continue }
                if same {
                    for i in 0..<p.count {
                        let g = p.infos[i], h = q.infos[i], e = p.positions[i], f = q.positions[i], slack: Int32 = request.axes.isEmpty ? 0 : 2
                        // Parts of a cluster are moved by several rounded numbers.
                        if newNumber[g.codepoint] != h.codepoint || g.cluster != h.cluster || abs(e.xAdvance - f.xAdvance) > slack || abs(e.yAdvance - f.yAdvance) > slack || abs(e.xOffset - f.xOffset) > slack * 2 || abs(e.yOffset - f.yOffset) > slack * 2 { same = false }
                    }
                }
                if !same {
                    wrong += 1
                    if wrong == 1 {
                        func show(_ b: borrowing ShapeBuffer, _ map: Bool) -> String {
                            var s = ""
                            for i in 0..<b.count {
                                let g = b.infos[i].codepoint, p = b.positions[i], new = newNumber[g].map { String($0) } ?? "?\(g)"
                                s += map ? new : String(g)
                                s += "+\(p.xAdvance)\(p.yAdvance == 0 ? "" : ",\(p.yAdvance)")@\(p.xOffset),\(p.yOffset)=\(b.infos[i].cluster) "
                            }
                            return s
                        }
                        let codes = text.map { String($0, radix: 16) }.joined(separator: " ")
                        problems.append("text [\(codes)] at [\(where_)]\(isVertical ? " vertical" : ""): \(show(p, true))| \(show(q, false))")
                    }
                }
            }
        }
        if wrong > 1 { problems.append("\(wrong) of 300 texts differ at [\(where_)]") }
    }
    if worst > 1 { print("  furthest \(worst)") }
    return problems
}

private func name(_ tag: Tag) -> String { String(decoding: (0..<4).map { UInt8(truncatingIfNeeded: tag.rawValue >> (24 - $0 * 8)) }, as: UTF8.self) }

/// Subsets damaged copies of a font. A crash is told by the last number in the output, slowness by a line of its own.
private func damage(_ data: [UInt8], _ request: SubsetRequest, _ rounds: Range<Int>, shapes: Bool, hints: Bool, builds: Bool) {
    // Damage in outlines is all alike, so the other tables get most of it.
    var spots: [Range<Int>] = []
    if let face = try? FontFace(data: data) {
        for tag in ["GSUB", "GPOS", "GDEF", "cmap", "fvar", "avar", "gvar", "glyf", "loca", "hmtx", "HVAR", "VVAR", "MVAR", "CFF ", "CFF2", "COLR", "CPAL", "CBLC", "CBDT", "sbix", "SVG ", "MATH", "BASE", "STAT", "name", "head", "maxp", "hhea", "kern", "cvar", "OS/2", "post", "VORG", "vmtx", "vhea", "morx", "kerx", "trak", "feat", "ankr", "opbd", "prop", "lcar", "just", "bsln", "fpgm", "prep", "cvt ", "gasp", "VARC", "hvgl", "hvpm"] {
            if let r = face.range(of: Tag(ascii: tag)) { spots.append(r) }
        }
    }
    var made = 0, slowest = 0.0
    for round in rounds {
        var random = UInt64(round) &* 0x9E37_79B9_7F4A_7C15 | 1
        func next(_ n: Int) -> Int { random ^= random << 13; random ^= random >> 7; random ^= random << 17; return Int(random >> 1) % max(1, n) }
        var bytes = data
        for _ in 0...next(6) {
            let r = spots[next(spots.count)]
            // Headers matter more than what follows.
            let i = r.lowerBound + next(next(2) == 0 ? min(r.count, 64) : r.count)
            switch next(4) {
            case 0: bytes[i] = UInt8(next(256))
            case 1: bytes[i] = 0xFF
            case 2: bytes[i] ^= 1 << UInt8(next(8))
            default: for k in i..<min(i + 4, bytes.count) { bytes[k] = [0, 0xFF, 0x7F, 0x80][next(4)] }
            }
        }
        if next(8) == 0 { bytes.removeLast(next(bytes.count / 2)) }
        FileHandle.standardError.write(Data("\(round)\n".utf8))
        let start = ContinuousClock.now
        if hints {
            guard let face = try? FontFace(data: bytes) else { continue }
            made += 1
            let axes = face.normalizedCoordinates(for: [(.wght, 620)]), count = face.glyphCount
            for style in [GlyphHinter.Style.smooth, .monochrome] {
                guard var h = GlyphHinter(GlyphOutlines(face, coordinates: axes), ppem: Float(9 + next(40)), style: style) else { continue }
                for g in stride(from: next(7), to: count, by: 1 + count / 150) { var r = Recorder(); h.draw(UInt32(g), into: &r) }
            }
            var a = AutoHinter(face, coordinates: axes)
            for g in stride(from: next(7), to: count, by: 1 + count / 150) { var r = Recorder(); a.draw(UInt32(g), ppem: Float(9 + next(40)), into: &r) }
        } else if builds {
            guard let face = try? FontFace(data: bytes) else { continue }
            var design = FontDesign(face, at: [.wght: 620])
            design.outlines = next(2) == 0 ? .trueType() : .postScript
            guard let new = (try? design.build()).flatMap({ try? FontFace(data: $0) }) else { continue }
            made += 1
            var o = GlyphOutliner(new)
            for g in 0..<min(new.glyphCount, 200) { var r = Recorder(); o.draw(UInt32(g), into: &r) }
        } else if shapes {
            guard let face = try? FontFace(data: bytes) else { continue }
            made += 1
            let whole = ShapingFace(face), font = ShapingFont(whole)
            for text in ["AVA Tofi ffl 1/2 Å\u{301}\u{323}", "السَّلام عليكم ۱۲۳", "हिन्दी क्ष्म्य र्कि", "ہمیں یہ خوبصورت", "မြန်မာ ខ្មែរ ไทยน้ำ 한국어 ᄒᆞᆫ", "👩‍👩‍👧🇮🇳👍🏽 日本語（縦）"] {
                let utf8 = Array(text.utf8)
                for isVertical in [false, true] {
                    var b = ShapeBuffer()
                    b.addUTF8(utf8.span); b.guessSegmentProperties()
                    if isVertical { b.direction = .topToBottom }
                    b.shape(with: font)
                    var o = GlyphOutliner(face, coordinates: face.normalizedCoordinates(for: [(.wght, 620)]))
                    for i in 0..<min(b.count, 100) { var r = Recorder(); o.draw(b.infos[i].codepoint, into: &r) }
                }
            }
            let text = TextFont(whole)
            _ = TextLayout(StyledText("Fuzz العربية हिन्दी 123", TextStyle(FontCascade([text]))), width: 40)
            var long = ParagraphStyle(.justified); long.stretchesArabic = true
            _ = TextLayout(StyledText("كان يا ما كان في قديم الزمان ملك សូមអរគុណ له ثلاث بنات", TextStyle(FontCascade([text])), paragraph: long), width: 120)
        } else if let face = try? FontFace(data: bytes), let small = try? FontSubsetter.subset(face, request) {
            made += 1
            // What comes out must be usable as well.
            if let new = try? FontFace(data: small.data) {
                var o = GlyphOutliner(new, coordinates: [])
                for g in 0..<min(small.glyphs.count, 200) { var r = Recorder(); o.draw(UInt32(g), into: &r) }
            }
        }
        let time = (ContinuousClock.now - start) / .milliseconds(1)
        slowest = max(slowest, time)
        if time > 1000 { print("slow \(round) \(Int(time)) ms") }
    }
    print("made \(made) of \(rounds.count), slowest \(Int(slowest)) ms")
}
