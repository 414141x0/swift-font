// FontSubsetter/IncrementalFontWriter.swift
// Splits a font into a small one and patches that add the rest as text needs it (W3C Incremental Font Transfer).

import ByteCodecs
import FontCore
import FontParser
import FontUnicode

/// How to split a font.
///
///     var request = IncrementalRequest(start: (0x20...0x7E).map { $0 })
///     let files = try FontSubsetter.split(face, request)
///     // Put files.font and all of files.patches into the same folder.
public struct IncrementalRequest: Sendable {
    /// The characters that are there from the start.
    public var start: [UInt32]
    /// What the font has once everything is loaded.
    public var whole = SubsetRequest(.all)
    /// Characters whose outlines are loaded together. Those that are in none, and all if this is `nil`, are put together by script, up to
    /// `groupSize`. For Chinese, Japanese and Korean it pays to put those together that are often used in the same text.
    public var groups: [[UInt32]] = []
    /// About how many bytes the outlines of a group take before they are packed.
    public var groupSize = 32_768
    /// Characters whose kerning, forms and so on come only when they are used, too. Those of the others are there from the start.
    /// Each doubles how much has to be made, so there can be five at most.
    public var stages: [[UInt32]] = []
    /// Into how many parts the colours and pictures of a font are divided, as if their characters were in `stages`. Those of characters in `groups`
    /// come first, in that order. Small ones are divided less. The parts can be loaded in any order, for which one more takes about twice the
    /// room on a server.
    public var colorStages = 3
    /// Limits for axes, which are lifted when that is asked for.
    public var axes: [(Tag, AxisLimit)] = []
    /// What the addresses of patches begin with, relative to where the font is.
    public var prefix = ""

    public init(start: [UInt32]) { self.start = start }
    public init(start: String) { self.start = start.unicodeScalars.map { $0.value } }
}

/// A font that starts small, and all that can be added to it.
public struct IncrementalFiles: Sendable {
    /// As WOFF 2.
    public let font: [UInt8]
    public let patches: [(url: String, data: [UInt8])]
}

extension FontSubsetter {
    /// Splits a font so that it can be loaded piece by piece. `IncrementalFont` and browsers put it together again.
    public static func split(_ face: FontFace, _ request: IncrementalRequest) throws(FontError) -> IncrementalFiles {
        var job = try IncrementalJob(face, request)
        return try job.run()
    }
}

/// The tables whose data is kept glyph by glyph.
private struct GlyphTables {
    private struct Table {
        var tag: Tag, head: [UInt8], data: [UInt8], starts: [Int], tail: [UInt8] = []
        /// What stands for a glyph that isn't there.
        var none: [UInt8] = []
    }
    private var tables: [Table] = []
    /// Where the list of charstrings starts.
    private(set) var charstrings: (isCFF2: Bool, at: Int)?
    var tags: [Tag] { tables.map { $0.tag } }

    init(_ face: FontFace, count n: Int) throws(FontError) {
        let b = face.bytes
        for tag in [Tag.cff, .cff2, .glyf, .gvar] {
            guard let r = face.range(of: tag) else { continue }
            var starts: [Int] = [], data = 0, head: [UInt8] = []
            switch tag {
            case .glyf:
                let isLong = b.u16(face.offset(of: .head, atLeast: 54) &+ 50) != 0, loca = face.offset(of: .loca, atLeast: (n &+ 1) &* (isLong ? 4 : 2))
                guard loca != 0 else { throw .missingTable(.loca) }
                data = r.lowerBound
                for g in 0...n { starts.append(isLong ? b.u32(loca &+ g &* 4) : b.u16(loca &+ g &* 2) &* 2) }
            case .gvar:
                let at = r.lowerBound, isLong = b.u16(at &+ 14) & 1 != 0, shared = at &+ b.u32(at &+ 8)
                guard b.u16(at &+ 12) == n else { throw .damaged }
                data = at &+ b.u32(at &+ 16)
                for g in 0...n { starts.append(isLong ? b.u32(at &+ 20 &+ g &* 4) : b.u16(at &+ 20 &+ g &* 2) &* 2) }
                head.append(b, at..<at &+ 20)
                head.append(b, shared..<shared &+ b.u16(at &+ 4) &* b.u16(at &+ 6) &* 2)
            default:
                guard let t = CFFTable(b, r, isCFF2: tag == .cff2), t.charstrings.count == n else { throw .damaged }
                let size = tag == .cff ? 2 : 4, width = t.charstrings.offsetSize, index = t.charstrings.offsets &- 1 &- size
                data = t.charstrings.offsets &+ (n &+ 1) &* width
                for g in 0...n { let p = t.charstrings.offsets &+ g &* width; starts.append((width == 1 ? b.u8(p) : width == 2 ? b.u16(p) : width == 3 ? b.u24(p) : b.u32(p)) &- 1) }
                head.append(b, r.lowerBound..<index &+ size)
                charstrings = (tag == .cff2, index &- r.lowerBound)
            }
            guard data &+ starts[n] <= r.upperBound, zip(starts, starts.dropFirst()).allSatisfy({ $0 <= $1 }) else { throw .damaged }
            var all: [UInt8] = []
            all.append(b, data..<data &+ starts[n])
            tables.append(Table(tag: tag, head: head, data: all, starts: starts, none: tag == .cff ? [14] : []))
        }
    }

    func size(_ g: Int) -> Int { tables.reduce(0) { $0 &+ $1.starts[g &+ 1] &- $1.starts[g] } }

    /// The tables with the outlines of only some glyphs. Offsets are as long as they can get.
    func write(_ glyphs: Bits) -> [(tag: Tag, data: [UInt8])] {
        var out: [(tag: Tag, data: [UInt8])] = []
        for t in tables {
            var data: [UInt8] = [], offsets: [UInt8] = []
            for g in 0..<t.starts.count &- 1 {
                offsets.put32(data.count &+ (t.tag == .cff || t.tag == .cff2 ? 1 : 0))
                if glyphs.contains(g) { data += t.data[t.starts[g]..<t.starts[g &+ 1]] } else { data += t.none }
                if t.tag == .glyf { data.pad(to: 4) }
            }
            offsets.put32(data.count &+ (t.tag == .cff || t.tag == .cff2 ? 1 : 0))
            switch t.tag {
            case .glyf: out.append((.loca, offsets)); out.append((.glyf, data.isEmpty ? [0] : data))
            case .gvar:
                var head = Array(t.head[..<20])
                head.set32(20 &+ offsets.count, at: 8); head.set32(t.head.count &+ offsets.count, at: 16); head[15] |= 1
                out.append((.gvar, head + offsets + t.head[20...] + data))
            default: out.append((t.tag, t.head + [4] + offsets + data))
            }
        }
        return out
    }

    /// What a patch says about some glyphs.
    func patch(_ glyphs: [Int]) -> [UInt8] {
        var out: [UInt8] = []
        out.put32(glyphs.count); out.put8(tables.count)
        for g in glyphs { out.put16(g) }
        for t in tables { out.put32(Int(t.tag.rawValue)) }
        var at = out.count &+ (glyphs.count &* tables.count &+ 1) &* 4
        for t in tables { for g in glyphs { out.put32(at); at &+= t.starts[g &+ 1] &- t.starts[g] } }
        out.put32(at)
        for t in tables { for g in glyphs { out += t.data[t.starts[g]..<t.starts[g &+ 1]] } }
        return out
    }
}

/// The table that lists patches, `IFT ` or `IFTX`.
private struct PatchMap {
    enum Kind: Int { case everything = 1, tables, glyphs }
    private var entries: [UInt8] = [], last = 0
    private(set) var count = 0
    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    /// Adds an entry and returns its place. `number` is that of the patch; those without one only stand for a condition of others.
    @discardableResult mutating func add(_ number: Int?, features: [Tag] = [], axes: [(tag: Tag, from: Int, to: Int)] = [], parts: [Int] = [], all: Bool = false, kind own: Kind? = nil, characters: [UInt32] = []) -> Int {
        var parts = parts
        // An entry can name 127 others.
        while parts.count > 127 {
            var next: [Int] = []
            for i in stride(from: 0, to: parts.count, by: 127) { next.append(add(nil, parts: Array(parts[i..<min(i &+ 127, parts.count)]), all: all)) }
            parts = next
        }
        // Each entry counts on by itself.
        let step = (number ?? last &+ 1) &- last &- 1
        let bias = characters.first.map { Int($0) } ?? 0
        entries.put8((features.isEmpty && axes.isEmpty ? 0 : 1) | (parts.isEmpty ? 0 : 2) | (step == 0 ? 0 : 4) | (own == nil ? 0 : 8) | (characters.isEmpty ? 0 : bias < 256 ? 0x10 : bias < 65536 ? 0x20 : 0x30) | (number == nil ? 0x40 : 0))
        if !features.isEmpty || !axes.isEmpty {
            entries.put8(features.count)
            for f in features { entries.put32(Int(f.rawValue)) }
            entries.put16(axes.count)
            for a in axes { entries.put32(Int(a.tag.rawValue)); entries.put32(a.from); entries.put32(a.to) }
        }
        if !parts.isEmpty { entries.put8(parts.count | (all ? 0x80 : 0)); for p in parts { entries.put24(p) } }
        if step != 0 { entries.put24(step &* 2) }
        if let own { entries.put8(own.rawValue) }
        if !characters.isEmpty {
            if bias >= 65536 { entries.put24(bias) } else if bias >= 256 { entries.put16(bias) }
            entries += Self.set(characters.map { Int($0) &- (bias < 256 ? 0 : bias) })
        }
        last &+= 1 &+ step
        count &+= 1
        return count &- 1
    }

    /// Sorted numbers as a tree of bits, with as many branches as take the least room.
    private static func set(_ list: [Int]) -> [UInt8] {
        var best: [UInt8] = []
        for (kind, branches) in [2, 4, 8, 32].enumerated() {
            // From the leaves up: which branches there are, and which have everything.
            var levels: [[(place: Int, bits: Int, isFull: Bool)]] = [], now = list.map { (place: $0, bits: 0, isFull: true) }
            repeat {
                var up: [(place: Int, bits: Int, isFull: Bool)] = [], full = 0
                for n in now {
                    if up.last?.place != n.place / branches { up.append((n.place / branches, 0, false)); full = 0 }
                    up[up.count &- 1].bits |= 1 &<< (n.place % branches)
                    if n.isFull { full &+= 1; if full == branches { up[up.count &- 1].isFull = true } }
                }
                levels.append(up); now = up
            } while now.count > 1 || now[0].place > 0
            var out = [UInt8(kind | levels.count &<< 2)], bit = 0, hidden: Set<Int> = []
            for level in levels.reversed() {
                var below: Set<Int> = []
                for n in level {
                    let isHidden = hidden.contains(n.place / branches)
                    // Of something full nothing more is said.
                    if isHidden || n.isFull { below.insert(n.place) }
                    if isHidden { continue }
                    let bits = n.isFull ? 0 : n.bits
                    if branches == 32 { for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: bits &>> (k &* 8))) } } else {
                        if bit & 7 == 0 { out.append(0) }
                        out[out.count &- 1] |= UInt8(truncatingIfNeeded: bits &<< (bit & 7))
                        bit &+= branches
                    }
                }
                hidden = below
            }
            if best.isEmpty || out.count < best.count { best = out }
        }
        return best
    }

    func write(_ id: [UInt8], _ template: [UInt8], _ charstrings: (isCFF2: Bool, at: Int)?) -> [UInt8] {
        var out: [UInt8] = [2, 0, 0, 0, UInt8(charstrings == nil ? 0 : charstrings!.isCFF2 ? 2 : 1)]
        out += id
        out.put8(kind.rawValue); out.put24(count)
        out.put32(35 &+ template.count &+ (charstrings == nil ? 0 : 4)); out.put32(0)
        out.put16(template.count)
        out += template
        if let charstrings { out.put32(charstrings.at) }
        return out + entries
    }
}

private struct IncrementalJob {
    private typealias Tables = [(tag: Tag, data: [UInt8])]
    private let face: FontFace, request: IncrementalRequest
    private var job: SubsetJob
    /// All characters, and those that need no more than what is there from the start.
    private let characters: [UInt32], common: [UInt32]
    private let features: [Tag]
    private let stages: [[UInt32]]
    /// Characters that text turns into, although others are in it: letters with accents, and all ways to write them.
    private var composed: [(character: UInt32, ways: [[UInt32]])] = []
    /// Characters that aren't in the font but show as others that are.
    private var decomposed: [(character: UInt32, parts: [UInt32])] = []

    /// What some patches are for: characters that come together, or a feature.
    private struct Segment { var characters: [UInt32] = [], feature: Tag? }
    /// When a patch is needed.
    private struct Condition: Hashable { var all: Bool, segments: [Int] }

    init(_ face: FontFace, _ request: IncrementalRequest) throws(FontError) {
        self.face = face.whole
        var r = request
        r.whole.keepsGlyphNumbers = true
        // Parts that glyphs share would have to be there from the start, for glyphs that may never come.
        r.whole.sharesOutlines = false
        if case .everything = r.whole.characters { r.whole.characters = .all }
        job = try SubsetJob(face, r.whole)
        var all = job.allCharacters()
        if case .only(let list) = r.whole.characters { let wanted = Set(list); all = all.filter { wanted.contains($0) } }
        characters = all
        // Each character comes with the first of the stages that has it.
        var left = Set(all).subtracting(r.start), stages: [[UInt32]] = []
        for s in r.stages { let own = s.filter { left.remove($0) != nil }.sorted(); if !own.isEmpty { stages.append(own) } }
        guard stages.count <= 5 else { throw .tooComplex }
        let colored = BitmapSubsetter.colored(face), count = min(r.colorStages, 5 &- stages.count, colored.size / 32768)
        if count > 0 {
            // The letters that flags are made of stay together, since nearly every flag would need two parts otherwise.
            let map = CharacterMap(face, findsSymbols: false), flags: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
            var list: [UInt32] = [], seen: Set<UInt32> = [], weights = 0, sum = 0, parts = [[UInt32]](repeating: [], count: count), last = 0
            for c in r.groups.joined() + all where left.contains(c) && (colored.glyphs.contains(Int(map[c])) || flags ~= c) && seen.insert(c).inserted { list.append(c) }
            func weight(_ c: UInt32) -> Int { flags ~= c ? 10 : 1 }
            for c in list { weights &+= weight(c) }
            for c in list {
                if !(flags ~= c) || c == flags.lowerBound { last = min(sum &* count / weights, count &- 1) }
                parts[last].append(c); sum &+= weight(c); left.remove(c)
            }
            stages += parts.filter { !$0.isEmpty }.map { $0.sorted() }
        }
        self.stages = stages
        left.formUnion(r.start)
        common = all.filter { left.contains($0) }

        // Features that shapers turn on by themselves always are there.
        let keeps = job.featureFilter(), b = face.bytes
        var found: Set<Tag> = []
        if r.whole.keepsLayout, let g = face.range(of: .gsub) {
            let list = g.lowerBound &+ b.u16(g.lowerBound &+ 6)
            for i in 0..<b.fit(b.u16(list), list &+ 2, 6) { let t = b.tag(list &+ 2 &+ i &* 6); if keeps(t), !standardFeatures.contains(t) { found.insert(t) } }
        }
        features = found.sorted()
        self.request = r

        var there = Bits(0x110000), byParts: [[UInt32]: UInt32] = [:]
        for c in all { there.insert(Int(c)) }
        for c: UInt32 in 0xC0..<0x30000 where CanonicalMappings.decompose(c) != nil {
            let parts = CanonicalMappings.parts(of: c)
            guard parts.allSatisfy({ there.contains(Int($0)) }) else { continue }
            if there.contains(Int(c)) { if parts.count > 1 { byParts[parts] = c } } else { decomposed.append((c, parts)) }
        }
        for (parts, c) in byParts.sorted(by: { $0.value < $1.value }) {
            // Some of the marks can be on the letter already.
            var ways: [[UInt32]] = []
            let marks = parts.dropFirst()
            for some in 0..<1 &<< marks.count &- 1 {
                var on = [parts[0]], off: [UInt32] = []
                for (i, m) in marks.enumerated() { if some &>> i & 1 != 0 { on.append(m) } else { off.append(m) } }
                if on.count == 1 { ways.append(on + off) } else if let l = byParts[on] { ways.append([l] + off) }
            }
            composed.append((c, ways))
        }
    }

    /// The characters of a list, and those that aren't in the font but show as some of it.
    private func names(_ list: [UInt32]) -> [UInt32] {
        if list.isEmpty { return [] }
        let own = Set(list)
        return (list + decomposed.lazy.filter { $0.parts.contains { own.contains($0) } }.map { $0.character }).sorted()
    }

    private mutating func closure(_ list: [UInt32], _ extra: [Tag]) throws(FontError) -> Bits {
        let keeps = job.featureFilter()
        var there = Bits(0x110000)
        for c in list { there.insert(Int(c)) }
        let c = list + composed.lazy.filter { !there.contains(Int($0.character)) && $0.ways.contains { $0.allSatisfy { there.contains(Int($0)) } } }.map { $0.character }
        var r = request.whole
        r.characters = .only(c); r.features = .only(standardFeatures.filter(keeps) + extra)
        let before = job.request
        job.request = r
        defer { job.request = before }
        return try job.glyphs()
    }

    /// Characters that aren't there from the start, put together.
    private func segments(_ sizes: (UInt32) -> Int) -> [Segment] {
        var left = Set(characters).subtracting(request.start), out: [Segment] = []
        for g in request.groups { let own = g.filter { left.remove($0) != nil }.sorted(); if !own.isEmpty { out.append(Segment(characters: own)) } }
        let properties = BuiltInUnicodeProvider(), rest = characters.filter { left.contains($0) }
        func isSelector(_ c: UInt32) -> Bool { 0xFE00...0xFE0F ~= c || 0xE0100...0xE01EF ~= c || 0x180B...0x180F ~= c }
        let list = rest.filter { !isSelector($0) }.map { (script: properties.shapingProperties(of: $0).script, character: $0) }
        var order: [Script] = []
        for l in list where !order.contains(l.script) { order.append(l.script) }
        for s in order {
            var size = Int.max
            for l in list where l.script == s {
                // Capital and small letters often are neighbours, so an even one starts.
                if size >= request.groupSize, size == .max || l.character & 1 == 0 { out.append(Segment()); size = 0 }
                out[out.count &- 1].characters.append(l.character)
                size &+= sizes(l.character)
            }
        }
        // Those that go with everything come last.
        let selectors = rest.filter(isSelector)
        if !selectors.isEmpty { out.append(Segment(characters: selectors)) }
        return out + features.map { Segment(feature: $0) }
    }

    /// What is in the font from the start, and which other glyphs come when.
    private mutating func plan(_ segments: [Segment], count n: Int, size: (Int) -> Int) throws(FontError) -> (start: Bits, patches: [(when: Condition, glyphs: [Int])]) {
        let first = characters.filter(Set(request.start).contains)
        func text(_ keeps: (Int) -> Bool) -> ([UInt32], [Tag]) {
            var c = first, f: [Tag] = []
            for (i, s) in segments.enumerated() where keeps(i) { c += s.characters; if let t = s.feature { f.append(t) } }
            return (c.sorted(), f)
        }
        func reach(_ t: ([UInt32], [Tag]), _ me: inout Self) throws(FontError) -> Bits { try me.closure(t.0, t.1) }
        var start = try closure(first, [])
        for g in request.whole.glyphs where Int(g) < n { start.insert(Int(g)) }
        let whole = try reach(text { _ in true }, &self)
        var enough: [Bits] = [], without: [Bits] = []
        for s in segments.indices {
            enough.append(try reach(text { $0 == s }, &self))
            without.append(try reach(text { $0 != s }, &self))
        }
        var groups: [Condition: [Int]] = [:], order: [Condition] = []
        func add(_ g: Int, _ c: Condition) { if groups[c] == nil { order.append(c) }; groups[c, default: []].append(g) }
        let always = Condition(all: false, segments: Array(segments.indices))
        for g in whole.elements where !start.contains(g) {
            // Without any of these it can't be there. Loading it with all of them may be too early, but never too late.
            let needed = segments.indices.filter { !without[$0].contains(g) }
            if !needed.isEmpty { add(g, Condition(all: needed.count > 1, segments: needed)); continue }
            add(g, Condition(all: false, segments: segments.indices.filter { enough[$0].contains(g) }))
        }
        // Each of these brings it in, but others may do so together.
        for c in order where !c.all && c.segments.count != 1 && c != always {
            var glyphs = groups[c]!, late = glyphs
            if !c.segments.isEmpty, c.segments.count <= max(8, segments.count / 4) {
                let others = try reach(text { !c.segments.contains($0) }, &self)
                late = glyphs.filter { others.contains($0) }
                glyphs.removeAll { others.contains($0) }
            } else { glyphs = [] }
            groups[c] = glyphs
            for g in late { add(g, always) }
        }
        // What is tiny isn't worth a file of its own.
        for c in order where c.segments.count > 1 && c != always {
            let glyphs = groups[c]!, bytes = glyphs.reduce(0) { $0 &+ size($1) }
            if bytes > 1024 || !c.all && bytes &* c.segments.count > 4096 { continue }
            groups[c] = []
            for s in c.all ? c.segments.suffix(1) : c.segments[...] { for g in glyphs { add(g, Condition(all: false, segments: [s])) } }
        }
        return (start, order.compactMap { c in groups[c].flatMap { $0.isEmpty ? nil : (c, $0.sorted()) } })
    }

    /// Some bytes that no other version of the font has.
    private static func name(_ tables: Tables, _ salt: Int) -> [UInt8] {
        var a: UInt64 = 0xCBF2_9CE4_8422_2325 ^ UInt64(salt), b: UInt64 = 0x9E37_79B9_7F4A_7C15 &* UInt64(salt &+ 1)
        for t in tables {
            for byte in t.data { a = (a ^ UInt64(byte)) &* 0x100_0000_01B3; b = (b &<< 7 | b &>> 57) &+ a }
            a = (a ^ UInt64(t.tag.rawValue)) &* 0x100_0000_01B3
        }
        var out: [UInt8] = []
        for v in [a, b] { out.put32(Int(v &>> 32)); out.put32(Int(v & 0xFFFF_FFFF)) }
        return out
    }

    private func template(_ ending: String) -> [UInt8] {
        var out: [UInt8] = []
        let prefix = Array(request.prefix.utf8)
        for i in stride(from: 0, to: prefix.count, by: 127) { let part = prefix[i..<min(i &+ 127, prefix.count)]; out.append(UInt8(part.count)); out += part }
        return out + [128, UInt8(ending.utf8.count)] + Array(ending.utf8)
    }

    mutating func run() throws(FontError) -> IncrementalFiles {
        let hasAxes = !request.axes.isEmpty, steps = stages.count &+ (hasAxes ? 1 : 0), short = Tag(ascii: "IFT "), extra = Tag(ascii: "IFTX")
        var patches: [(url: String, data: [UInt8])] = [], patchCount = 0
        let glyphNames = template(".gk"), tableNames = template(".tk")

        // 1. Outlines, for each state of the axes, and the patches that add them.
        var outlines: [Tables] = [], places: [(isCFF2: Bool, at: Int)?] = [], maps: [(map: PatchMap, id: [UInt8])] = []
        var plan: (start: Bits, patches: [(when: Condition, glyphs: [Int])])?, segments: [Segment] = []
        let n = (try closure(characters, features).elements.last ?? 0) &+ 1
        for axes in hasAxes ? [request.axes, request.whole.axes] : [request.whole.axes] {
            var r = request.whole
            r.axes = axes; r.characters = .only(characters); r.glyphs.append(UInt32(n &- 1))
            let whole = try FontFace(data: FontSubsetter.subset(face, r).data), tables = try GlyphTables(whole, count: n)
            if plan == nil {
                let map = CharacterMap(face, findsSymbols: false)
                segments = self.segments { let g = Int(map[$0]); return g < n ? tables.size(g) : 0 }
                plan = try self.plan(segments, count: n) { tables.size($0) }
            }
            var map = PatchMap(.glyphs)
            let own = plan!.patches, id = Self.name(tables.write(plan!.start), maps.count &+ 100)
            var numbers: [Int: Int] = [:]
            func write(_ glyphs: [Int]) throws(FontError) -> Int {
                let data = tables.patch(glyphs)
                var out: [UInt8] = []
                out.put32(Int(Tag(ascii: "ifgk").rawValue)); out.put32(0); out.put8(0); out += id; out.put32(data.count)
                patchCount &+= 1
                patches.append((try IncrementalFont.address(patchCount, glyphNames), out + Brotli.compress(data)))
                return patchCount
            }
            if !tables.tags.isEmpty { for p in own where p.when.segments.count == 1 { numbers[p.when.segments[0]] = try write(p.glyphs) } }
            for (i, s) in segments.enumerated() { map.add(numbers[i], features: s.feature.map { [$0] } ?? [], characters: names(s.characters)) }
            if !tables.tags.isEmpty { for p in own where p.when.segments.count > 1 { map.add(try write(p.glyphs), parts: p.when.segments, all: p.when.all) } }
            maps.append((map, id)); outlines.append(tables.write(plan!.start)); places.append(tables.charstrings)
        }

        // 2. All other tables, for each of the states that the font can be in.
        var states: [Tables] = []
        let isWide = face.hasTable(.glyf)
        for state in 0..<1 &<< steps {
            let isFull = hasAxes && state &>> stages.count != 0, k = hasAxes && isFull ? 1 : 0
            var r = request.whole, c = common
            for (i, s) in stages.enumerated() where state &>> i & 1 != 0 { c += s }
            r.axes = hasAxes && !isFull ? request.axes : r.axes
            r.characters = .only(c.sorted()); r.glyphs.append(UInt32(n &- 1))
            let font = try FontFace(data: FontSubsetter.subset(face, r).data)
            guard font.glyphCount == n else { throw .damaged }
            var tables = outlines[k]
            for t in font.tables where t.tag != .loca && !tables.contains(where: { $0.tag == t.tag }) {
                var data = Array(font.data[t.range])
                if t.tag == .head, data.count >= 54 { data[16] |= 8; data.set32(0, at: 8); if isWide { data.set16(1, at: 50) } }
                tables.append((t.tag, data))
            }
            if steps == 0 { tables.append((short, maps[0].map.write(maps[0].id, glyphNames, places[0]))) }
            else { tables.append((extra, maps[k].map.write(maps[k].id, glyphNames, nil))) }
            states.append(tables)
        }

        // 3. The ways from each state to the next ones.
        if steps > 0 {
            var number = 0
            let ids = states.enumerated().map { Self.name($1, $0) }
            for state in states.indices {
                let k = hasAxes && state &>> stages.count != 0 ? 1 : 0
                var map = PatchMap(.tables)
                for s in 0..<steps where state &>> s & 1 == 0 {
                    number &+= 1
                    if s < stages.count { map.add(number, characters: names(stages[s])) } else { map.add(number, axes: missingAxes(), kind: .everything) }
                }
                states[state].append((short, map.write(ids[state], tableNames, places[k])))
            }
            number = 0
            for state in states.indices {
                for s in 0..<steps where state &>> s & 1 == 0 {
                    number &+= 1
                    patches.append((try IncrementalFont.address(number, tableNames), Self.difference(states[state], states[state | 1 &<< s], ids[state], replaces: s == stages.count)))
                }
            }
        }
        return IncrementalFiles(font: try FontFile.woff2(FontFile.write(face.version, states[0])), patches: patches)
    }

    /// The parts of axes that aren't there at first.
    private func missingAxes() -> [(tag: Tag, from: Int, to: Int)] {
        var out: [(tag: Tag, from: Int, to: Int)] = []
        for a in face.axes {
            guard let limit = request.axes.first(where: { $0.0 == a.tag })?.1 else { continue }
            let low, high: Float
            switch limit { case .pinned(let v): low = v; high = v; case .limited(let r, _): low = r.lowerBound; high = r.upperBound; case .pinnedToDefault: low = a.defaultValue; high = low }
            if low > a.minimum { out.append((a.tag, Int(a.minimum * 65536), Int(low * 65536) &- 1)) }
            if high < a.maximum { out.append((a.tag, Int(high * 65536) &+ 1, Int(a.maximum * 65536))) }
        }
        return out
    }

    /// A patch from one state of the font to another. When axes change, all outlines that are there already are of no use.
    private static func difference(_ old: Tables, _ new: Tables, _ id: [UInt8], replaces: Bool) -> [UInt8] {
        let outlines: [Tag] = [.glyf, .loca, .gvar, .cff, .cff2, Tag(ascii: "IFTX")]
        var parts: [[UInt8]] = []
        for t in new.sorted(by: { $0.tag < $1.tag }) {
            let before = old.first { $0.tag == t.tag }, isOutline = outlines.contains(t.tag)
            if isOutline ? !replaces : before?.data == t.data { continue }
            // Outlines may have grown by now, and `head` has a sum in it that depends on everything else.
            let isNew = before == nil || isOutline || t.tag == .head || t.tag == Tag(ascii: "IFT ")
            var p: [UInt8] = []
            p.put32(Int(t.tag.rawValue)); p.put8(isNew ? 1 : 0); p.put32(t.data.count)
            parts.append(p + Brotli.compress(t.data, after: isNew ? [] : before!.data))
        }
        for t in old where !new.contains(where: { $0.tag == t.tag }) { var p: [UInt8] = []; p.put32(Int(t.tag.rawValue)); p.put8(2); p.put32(0); parts.append(p) }
        var out: [UInt8] = []
        out.put32(Int(Tag(ascii: "iftk").rawValue)); out.put32(0); out += id
        out.put16(parts.count)
        var at = 26 &+ (parts.count &+ 1) &* 4
        for p in parts { out.put32(at); at &+= p.count }
        out.put32(at)
        for p in parts { out += p }
        return out
    }
}
