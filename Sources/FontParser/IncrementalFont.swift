// FontParser/IncrementalFont.swift
// Fonts that start small and grow as text needs them (W3C Incremental Font Transfer).

import ByteCodecs
import FontCore

/// A font that knows which patches add what to it.
///
///     var font = try IncrementalFont(data: file)
///     let needs = IncrementalFont.Needs(text: "Hello")
///     while case let urls = try font.extend(for: needs), !urls.isEmpty {
///         for url in urls { font.add(try load(url), from: url) }
///     }
///     let face = try FontFace(data: font.data)
public struct IncrementalFont: Sendable {
    /// What the font will be used for.
    public struct Needs: Sendable {
        /// Sorted, and each only once.
        public private(set) var characters: [UInt32]
        /// Layout features apart from those that every font of this kind comes with.
        public var features: [Tag]
        public var axes: [(tag: Tag, values: ClosedRange<Float>)]

        public init(_ characters: some Sequence<UInt32>, features: [Tag] = [], axes: [(tag: Tag, values: ClosedRange<Float>)] = []) {
            var all: [UInt32] = []
            for c in characters.sorted() where c != all.last { all.append(c) }
            self.characters = all; self.features = features; self.axes = axes
        }
        public init(text: String, features: [Tag] = [], axes: [(tag: Tag, values: ClosedRange<Float>)] = []) {
            self.init(text.unicodeScalars.lazy.map { $0.value }, features: features, axes: axes)
        }
    }

    /// The font as it is now.
    public private(set) var data: [UInt8]
    private var waiting: [String: [UInt8]] = [:], applied: Set<String> = []

    /// `data` may be compressed. A font without patches is one that needs none.
    public init(data: [UInt8]) throws(FontError) { let face = try FontFace(data: data); self.data = face.data }

    /// Keeps a patch until its turn comes.
    public mutating func add(_ patch: [UInt8], from url: String) { if !applied.contains(url) { waiting[url] = patch } }

    /// Applies the patches that are there, as far as they are needed. Returns the addresses of those to add before it can go on,
    /// relative to where the font is from; none if the font has everything.
    public mutating func extend(for needs: Needs) throws(FontError) -> [String] {
        // Each patch can ask for others, but not forever.
        for _ in 0..<1000 {
            let face = try FontFace(data: data), next = try Self.select(from: face, needs, isWaiting: { waiting[$0] != nil }, isDone: { applied.contains($0) })
            guard let first = next.first else { return [] }
            let needed = first.kind == .glyphs ? next : [first]
            if needed.contains(where: { waiting[$0.url] == nil }) {
                var urls: [String] = []
                for url in next.map({ $0.url }) + next.flatMap({ $0.alsoLoad }) where waiting[url] == nil && !applied.contains(url) && !urls.contains(url) { urls.append(url) }
                return urls
            }
            if first.kind == .glyphs { data = try Self.addGlyphs(next.map { ($0, waiting[$0.url] ?? []) }, to: face) }
            else { data = try Self.change(face, by: waiting[first.url] ?? [], first.source) }
            for p in needed { waiting[p.url] = nil; applied.insert(p.url) }
        }
        throw .tooComplex
    }

    // MARK: - Which patches

    private enum Kind: Int { case everything = 1, tables, glyphs }

    private struct Patch {
        /// `IFT ` or `IFTX`, which says that this patch is there.
        var source: Tag, kind: Kind, url: String, alsoLoad: [String] = []
        /// The entries to mark as done, as places in that table.
        var entries: [Int]
        var order: Int
        /// How much of what is needed this adds.
        var characters = 0, features = 0, axes: [(tag: Tag, size: Int)] = []

        /// Whether to take this one before the other. Any one that isn't part of another will do, but everybody should choose alike.
        func isBetter(than o: Patch) -> Bool {
            if characters != o.characters { return characters > o.characters }
            if features != o.features { return features > o.features }
            for (a, b) in zip(axes, o.axes) {
                if a.tag != b.tag { return a.tag > b.tag }
                if a.size != b.size { return a.size > b.size }
            }
            return axes.count != o.axes.count ? axes.count > o.axes.count : order < o.order
        }
    }

    /// Patches that can be loaded together. If the first changes whole tables, it has to be applied before the others.
    private static func select(from face: FontFace, _ needs: Needs, isWaiting: (String) -> Bool, isDone: (String) -> Bool) throws(FontError) -> [Patch] {
        let sources: [Tag] = [Tag(ascii: "IFT "), Tag(ascii: "IFTX")]
        var all: [Patch] = []
        for tag in sources { if let table = face.range(of: tag) { all += try patches(face.bytes, table, tag, needs).filter { !isDone($0.url) } } }
        func best(_ list: [Patch]) -> Patch? {
            var best: Patch?
            for p in list { if let b = best, isWaiting(b.url) == isWaiting(p.url) ? !p.isBetter(than: b) : isWaiting(b.url) { continue }; best = p }
            return best
        }
        if let p = best(all.filter { $0.kind == .everything }) { return [p] }
        // Of each table either one that changes its list of patches, or all that don't.
        var chosen: [Patch] = [], rest: [Patch] = []
        for tag in sources {
            let own = all.filter { $0.source == tag }
            if let p = best(own.filter { p in p.kind == .tables && !chosen.contains { $0.url == p.url } }) { chosen.append(p) }
            else { rest += own.filter { $0.kind == .glyphs } }
        }
        for p in rest where !chosen.contains(where: { $0.url == p.url }) { chosen.append(p) }
        return chosen
    }

    /// The patches of a table that have something of what is needed.
    private static func patches(_ b: borrowing FontBytes, _ table: Range<Int>, _ tag: Tag, _ needs: Needs) throws(FontError) -> [Patch] {
        let start = table.lowerBound
        guard b.u8(start) == 2, let usual = Kind(rawValue: b.u8(start &+ 21)) else { throw .damaged }
        let strings = b.u32(start &+ 29), template = start &+ 35..<start &+ 35 &+ b.u16(start &+ 33)
        guard template.upperBound <= table.upperBound else { throw .damaged }
        var c = FontCursor(b, at: start &+ b.u32(start &+ 25)), stringAt = start &+ strings
        var id: [UInt8] = [], number = 0, budget = 1 &<< 24
        /// What each entry has of what is needed.
        var found: [(isNeeded: Bool, characters: [UInt32], features: [Tag], axes: [(tag: Tag, from: Int, to: Int)])] = []
        var out: [Patch] = [], others: [(url: [UInt8], at: Int)] = [], urls: [[UInt8]] = []

        /// The address of the next patch. The number says how far it is from the one before or, if there are names, how long its name is.
        func address(_ v: Int?) throws(FontError) -> [UInt8] {
            if strings == 0 {
                number &+= 1 &+ (v ?? 0)
                guard 0...0xFFFF_FFFF ~= number else { throw .damaged }
                id = []
                id.put32(number)
                while id.count > 1, id[0] == 0 { id.removeFirst() }
            } else if let v {
                guard stringAt &+ v <= table.upperBound else { throw .damaged }
                id = []
                id.append(b, stringAt..<stringAt &+ v)
                stringAt &+= v
            }
            return try expand(b, template, id)
        }

        for order in 0..<b.u24(start &+ 22) {
            let at = c.at, flags = c.u8()
            guard at < table.upperBound else { throw .damaged }
            var kind = usual, features: [Tag] = [], axes: [(tag: Tag, from: Int, to: Int)] = [], isNeeded = true
            if flags & 1 != 0 {
                let n = c.u8()
                for _ in 0..<n { let f = Tag(UInt32(c.u32())); if needs.features.contains(f), !features.contains(f) { features.append(f) } }
                if n > 0, features.isEmpty { isNeeded = false }
                let count = c.u16()
                for _ in 0..<count {
                    let axis = Tag(UInt32(c.u32())), from = Int(Int32(truncatingIfNeeded: c.u32())), to = Int(Int32(truncatingIfNeeded: c.u32()))
                    guard from <= to, !c.isPastEnd else { throw .damaged }
                    for a in needs.axes where a.tag == axis {
                        let low = max(from, Int(a.values.lowerBound * 65536)), high = min(to, Int(a.values.upperBound * 65536))
                        if low <= high { axes.append((axis, low, high)) }
                    }
                }
                if count > 0, axes.isEmpty { isNeeded = false }
            }
            var parts: [Int] = []
            if flags & 2 != 0 {
                let n = c.u8()
                var any = false, all = true
                for _ in 0..<n & 0x7F {
                    let i = c.u16() &<< 8 | c.u8()
                    guard i < order else { throw .damaged }
                    parts.append(i)
                    if found[i].isNeeded { any = true } else { all = false }
                }
                if !parts.isEmpty, !(n & 0x80 != 0 ? all : any) { isNeeded = false }
            }
            var steps: [Int] = []
            while flags & 4 != 0 {
                let v = c.u16() &<< 8 | c.u8()
                steps.append(strings == 0 ? (v ^ 0x80_0000 &- 0x80_0000) / 2 : v & 0x7F_FFFF)
                if v & (strings == 0 ? 1 : 0x80_0000) == 0 { break }
            }
            if flags & 8 != 0 { guard let k = Kind(rawValue: c.u8()) else { throw .damaged }; kind = k }
            let url = try address(steps.first)
            var more: [[UInt8]] = []
            for s in steps.dropFirst() { more.append(try address(s)) }
            var characters: [UInt32] = []
            if flags & 0x30 != 0 {
                let bias = flags & 0x30 == 0x20 ? c.u16() : flags & 0x30 == 0x30 ? c.u16() &<< 8 | c.u8() : 0
                guard c.at < table.upperBound else { throw .damaged }
                var at = c.at, isEmpty = true
                characters = try common(b, &at, bias, needs.characters, &isEmpty)
                c.at = at
                if !isEmpty, characters.isEmpty { isNeeded = false }
            }
            guard c.at <= table.upperBound else { throw .damaged }

            // An entry also stands for all that its parts do.
            if !parts.isEmpty {
                for i in parts {
                    characters += found[i].characters; axes += found[i].axes
                    for f in found[i].features where !features.contains(f) { features.append(f) }
                    budget &-= characters.count &+ axes.count
                    if budget < 0 { throw .tooComplex }
                }
                characters = Needs(characters).characters
            }
            found.append((isNeeded, characters, features, axes))
            if flags & 0x40 != 0 { continue }
            if let known = urls.firstIndex(of: url) {
                // Another entry for the same patch. Of several the first counts.
                out[known].entries.append(at &- start)
            } else if isNeeded {
                urls.append(url)
                out.append(Patch(source: tag, kind: kind, url: String(decoding: url, as: UTF8.self), alsoLoad: more.map { String(decoding: $0, as: UTF8.self) },
                                 entries: [at &- start], order: order, characters: characters.count, features: features.count, axes: total(axes)))
            } else { others.append((url, at &- start)) }
        }
        for o in others { if let k = urls.firstIndex(of: o.url) { out[k].entries.append(o.at) } }
        return out
    }

    /// How much of each axis some ranges cover together.
    private static func total(_ list: [(tag: Tag, from: Int, to: Int)]) -> [(tag: Tag, size: Int)] {
        var out: [(tag: Tag, size: Int)] = [], end = Int.min
        for r in list.sorted(by: { $0.tag != $1.tag ? $0.tag < $1.tag : $0.from < $1.from }) {
            if out.last?.tag != r.tag { out.append((r.tag, 0)); end = r.from }
            out[out.count &- 1].size &+= max(0, r.to &- max(end, r.from))
            end = max(end, r.to)
        }
        return out
    }

    /// Reads a set of characters, stored as a tree of bits, and returns those that are also in `wanted`.
    private static func common(_ b: borrowing FontBytes, _ at: inout Int, _ bias: Int, _ wanted: [UInt32], _ isEmpty: inout Bool) throws(FontError) -> [UInt32] {
        let header = b.u8(at), branches = [2, 4, 8, 32][header & 3], height = header &>> 2 & 31
        guard height <= [31, 16, 11, 7][header & 3] else { throw .damaged }
        at &+= 1
        if height == 0 { return [] }
        var bit = at &* 8, level = [0], size = 1, out: [UInt32] = []
        for _ in 1..<height { size &*= branches }
        /// Adds those from `from` to before `to`.
        func add(_ from: Int, _ to: Int) {
            isEmpty = false
            var i = partitionPoint(wanted.count) { Int(wanted[$0]) < from &+ bias }
            while i < wanted.count, Int(wanted[i]) < to &+ bias { out.append(wanted[i]); i &+= 1 }
        }
        // `size` is how many characters a branch of this level stands for.
        while !level.isEmpty {
            var next: [Int] = []
            for start in level {
                guard bit &+ branches <= b.count &* 8 else { throw .damaged }
                var bits = 0
                if branches == 32 { for k in 0..<4 { bits |= b.u8(bit &>> 3 &+ k) &<< (k &* 8) } } else { bits = b.u8(bit &>> 3) &>> (bit & 7) & (1 &<< branches &- 1) }
                bit &+= branches
                // Nothing at all stands for everything.
                if bits == 0 { add(start, start &+ size &* branches); continue }
                while bits != 0 {
                    let child = start &+ bits.trailingZeroBitCount &* size
                    bits &= bits &- 1
                    if size == 1 { add(child, child &+ 1) } else if child <= 0x10_FFFF { next.append(child) } else { throw .damaged }
                }
            }
            level = next; size /= branches
        }
        at = (bit &+ 7) &>> 3
        return out.sorted()
    }

    /// Fills in a template: literal text, and the patch's name in base 32 or 64, or single digits of it from the end.
    private static func expand(_ b: borrowing FontBytes, _ template: Range<Int>, _ id: [UInt8]) throws(FontError) -> [UInt8] {
        func encode(_ bits: Int) -> [UInt8] {
            var out: [UInt8] = [], buffer = 0, n = 0
            func put(_ v: Int) {
                let digit = v < 10 ? 0x30 &+ v : 0x37 &+ v
                out.append(UInt8(bits == 5 ? digit : v < 26 ? 65 &+ v : v < 52 ? 71 &+ v : v < 62 ? v &- 4 : v == 62 ? 45 : 95))
            }
            for byte in id {
                buffer = buffer &<< 8 | Int(byte); n &+= 8
                while n >= bits { n &-= bits; put(buffer &>> n & (1 &<< bits &- 1)) }
            }
            if n > 0 { put(buffer &<< (bits &- n) & (1 &<< bits &- 1)) }
            return out
        }
        var out: [UInt8] = [], at = template.lowerBound
        while at < template.upperBound {
            let op = b.u8(at)
            at &+= 1
            switch op {
            case 1..<128:
                guard at &+ op <= template.upperBound else { throw .damaged }
                out.append(b, at..<at &+ op); at &+= op
            case 128: out += encode(5)
            case 129...132:
                let s = encode(5), k = s.count &- (op &- 128)
                out.append(k >= 0 ? s[k] : 0x5F)
            case 133:
                out += encode(6)
                for _ in 0..<(3 &- id.count % 3) % 3 { out += Array("%3D".utf8) }
            default: throw .damaged
            }
        }
        return out
    }

    /// The address that a template makes of a patch's number.
    package static func address(_ number: Int, _ template: [UInt8]) throws(FontError) -> String {
        var id: [UInt8] = []
        id.put32(number)
        while id.count > 1, id[0] == 0 { id.removeFirst() }
        return String(decoding: try expand(FontBytes(template.span.bytes), 0..<template.count, id), as: UTF8.self)
    }

    // MARK: - Applying them

    private static func check(_ b: borrowing FontBytes, _ at: Int, _ face: FontFace, _ source: Tag) throws(FontError) {
        let own = face.offset(of: source, atLeast: 35), f = face.bytes
        for i in 0..<16 where own == 0 || at &+ 16 > b.count || b.u8(at &+ i) != f.u8(own &+ 5 &+ i) { throw .damaged }
    }

    /// Applies differences between tables.
    private static func change(_ face: FontFace, by patch: [UInt8], _ source: Tag) throws(FontError) -> [UInt8] {
        let b = FontBytes(patch.span.bytes)
        guard b.tag(0) == Tag(ascii: "iftk") else { throw .unknownFormat(UInt32(truncatingIfNeeded: b.u32(0))) }
        try check(b, 8, face, source)
        var tables: [(tag: Tag, data: [UInt8])] = [], seen: [Tag] = []
        for i in 0..<b.fit(b.u16(24), 30, 4) {
            let at = b.u32(26 &+ i &* 4), end = b.u32(30 &+ i &* 4), tag = b.tag(at), flags = b.u8(at &+ 4)
            guard at &+ 9 <= end, end <= patch.count else { throw .damaged }
            if seen.contains(tag) { continue }
            seen.append(tag)
            if flags & 2 != 0 { continue }
            let old = flags & 1 != 0 ? 0..<0 : face.range(of: tag)
            guard let old else { throw .missingTable(tag) }
            let size = b.u32(at &+ 5)
            tables.append((tag, try unpacking { () throws(CodecError) in try Brotli.decompress(patch.span.extracting(at &+ 9..<end), after: face.data.span.extracting(old), expecting: size, limit: size) }))
        }
        return write(face, tables, without: seen)
    }

    private static func write(_ face: FontFace, _ tables: [(tag: Tag, data: [UInt8])], without seen: [Tag]) -> [UInt8] {
        FontFile.write(face.version, tables + face.tables.lazy.filter { !seen.contains($0.tag) }.map { (tag: $0.tag, data: Array(face.data[$0.range])) })
    }

    /// Where the data of a table's glyphs is.
    private struct GlyphData {
        /// Of the numbers that say where each glyph starts: where they are, how long, what they count in, and what they start from.
        var offsets: Int, width: Int, unit = 1, base = 0
        var data: Int, end: Int
        func start(_ b: borrowing FontBytes, _ g: Int) -> Int {
            let at = offsets &+ g &* width
            return ((width == 1 ? b.u8(at) : width == 2 ? b.u16(at) : width == 3 ? b.u24(at) : b.u32(at)) &- base) &* unit
        }
    }

    /// Puts in glyphs, each as it comes.
    private static func addGlyphs(_ patches: [(patch: Patch, data: [UInt8])], to face: FontFace) throws(FontError) -> [UInt8] {
        let n = face.glyphCount, known: [Tag] = [.glyf, .gvar, .cff, .cff2], b = face.bytes
        var unpacked: [[UInt8]] = []
        /// For each table and glyph, the patch it is in and where.
        var places = [[(patch: Int, range: Range<Int>)?]](repeating: [], count: known.count)
        for (k, p) in patches.enumerated() {
            let head = FontBytes(p.data.span.bytes)
            guard head.tag(0) == Tag(ascii: "ifgk"), p.data.count > 29 else { throw .unknownFormat(UInt32(truncatingIfNeeded: head.u32(0))) }
            try check(head, 9, face, p.patch.source)
            let size = head.u32(25), all = try unpacking { () throws(CodecError) in try Brotli.decompress(p.data.span.extracting(29...), expecting: size, limit: size) }, a = FontBytes(all.span.bytes)
            let isWide = head.u8(8) & 1 != 0, count = a.u32(0), tables = a.u8(4), ids = 5
            let tags = ids &+ count &* (isWide ? 3 : 2), offsets = tags &+ tables &* 4
            let end = offsets &+ (count &* tables &+ 1) &* 4
            guard end <= all.count else { throw .damaged }
            for t in 0..<tables {
                guard t == 0 || a.tag(tags &+ t &* 4) > a.tag(tags &+ t &* 4 &- 4) else { throw .damaged }
                guard let table = known.firstIndex(of: a.tag(tags &+ t &* 4)) else { continue }
                if places[table].isEmpty { places[table] = Array(repeating: nil, count: n) }
                for i in 0..<count {
                    let g = isWide ? a.u24(ids &+ i &* 3) : a.u16(ids &+ i &* 2), o = offsets &+ (t &* count &+ i) &* 4, from = a.u32(o), to = a.u32(o &+ 4)
                    guard g < n, from <= to, to <= all.count else { throw .damaged }
                    if places[table][g] == nil { places[table][g] = (k, from..<to) }
                }
            }
            unpacked.append(all)
        }

        var tables: [(tag: Tag, data: [UInt8])] = []
        for (t, tag) in known.enumerated() where !places[t].isEmpty {
            // A font that starts without outlines has an empty table.
            guard let table = face.range(of: tag) ?? (tag == .glyf && face.hasTable(tag) ? 0..<0 : nil) else { throw .missingTable(tag) }
            let start = table.lowerBound, isCFF = tag == .cff || tag == .cff2, countSize = tag == .cff ? 2 : 4
            var old: GlyphData, index = 0
            switch tag {
            case .glyf:
                let isLong = b.u16(face.offset(of: .head, atLeast: 54) &+ 50) != 0, loca = face.offset(of: .loca, atLeast: (n &+ 1) &* (isLong ? 4 : 2))
                guard loca != 0 else { throw .missingTable(.loca) }
                old = GlyphData(offsets: loca, width: isLong ? 4 : 2, unit: isLong ? 1 : 2, data: start, end: table.upperBound)
            case .gvar:
                let isLong = b.u16(start &+ 14) & 1 != 0
                old = GlyphData(offsets: start &+ 20, width: isLong ? 4 : 2, unit: isLong ? 1 : 2, data: start &+ b.u32(start &+ 16), end: table.upperBound)
                guard b.u16(start &+ 12) == n else { throw .damaged }
            default:
                // The charstrings are at the end of the table, so that they can grow.
                let source = face.offset(of: Tag(ascii: "IFT "), atLeast: 35), fields = b.u8(source &+ 4), at = source &+ 35 &+ b.u16(source &+ 33)
                guard source != 0, fields & (tag == .cff ? 1 : 2) != 0 else { throw .damaged }
                index = start &+ b.u32(tag == .cff2 && fields & 1 != 0 ? at &+ 4 : at)
                let width = b.u8(index &+ countSize), offsets = index &+ countSize &+ 1
                guard 1...4 ~= width, (countSize == 2 ? b.u16(index) : b.u32(index)) == n else { throw .damaged }
                old = GlyphData(offsets: offsets, width: width, base: 1, data: offsets &+ (n &+ 1) &* width, end: table.upperBound)
            }
            guard old.offsets &+ (n &+ 1) &* old.width <= b.count else { throw .damaged }

            // The new data, and where each glyph starts in it.
            var data: [UInt8] = [], starts: [Int] = [], g = 0
            data.reserveCapacity(table.count)
            while g < n {
                if let p = places[t][g] {
                    starts.append(data.count)
                    data += unpacked[p.patch][p.range]
                    if old.unit == 2 { data.pad(to: 2) }
                    g &+= 1
                    continue
                }
                // Those that stay go together.
                let first = g, from = old.start(b, g), shift = data.count &- from
                var to = from
                while g < n, places[t][g] == nil {
                    starts.append(to &+ shift)
                    g &+= 1
                    let next = old.start(b, g)
                    guard next >= to else { throw .damaged }
                    to = next
                }
                guard first < g, from >= 0, old.data &+ to <= old.end else { throw .damaged }
                data.append(b, old.data &+ from..<old.data &+ to)
            }
            starts.append(data.count)

            var width = old.width, unit = old.unit
            if isCFF { while width < 4, data.count &+ 1 >= 1 &<< (width &* 8) { width &+= 1 } }
            else if unit == 2, data.count > 0x1_FFFE {
                // Other tables would have to change along with `glyf`.
                guard tag == .gvar else { throw .unsupported }
                width = 4; unit = 1
            }
            var numbers: [UInt8] = []
            numbers.reserveCapacity(starts.count &* width)
            for s in starts { let v = s / unit &+ old.base; for k in (0..<width).reversed() { numbers.put8(v &>> (k &* 8)) } }

            var out: [UInt8] = []
            out.reserveCapacity(table.count &+ data.count)
            switch tag {
            case .glyf: tables.append((.loca, numbers)); out = data
            case .gvar:
                let shared = start &+ b.u32(start &+ 8), sharedSize = b.u16(start &+ 6) &* b.u16(start &+ 4) &* 2, at = 20 &+ numbers.count
                guard shared &+ sharedSize <= table.upperBound else { throw .damaged }
                out.append(b, start..<start &+ 20)
                out.set32(at, at: 8); out.set32(at &+ sharedSize, at: 16)
                out[15] = out[15] & ~1 | (width == 4 ? 1 : 0)
                out += numbers
                out.append(b, shared..<shared &+ sharedSize)
                out += data
            default:
                out.append(b, start..<index &+ countSize)
                out.put8(width)
                out += numbers; out += data
            }
            tables.append((tag, out))
        }
        // Marks the patches as applied.
        for tag in [Tag(ascii: "IFT "), Tag(ascii: "IFTX")] {
            guard let table = face.range(of: tag) else { continue }
            var list = Array(face.data[table])
            for p in patches where p.patch.source == tag { for at in p.patch.entries { list[at] |= 0x40 } }
            tables.append((tag, list))
        }
        return write(face, tables, without: tables.map { $0.tag })
    }
}
