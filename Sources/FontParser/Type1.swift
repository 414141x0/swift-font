// FontParser/Type1.swift
// Fonts of PostScript printers. They become OpenType fonts when they are opened, so that everything works with them.

import FontCore

enum Type1 {
    /// What one `Private` dictionary holds: numbers for the new one, and subroutines.
    private struct Part {
        var numbers: [Int: [Double]] = [:]
        var subrs: [[UInt8]] = []
        /// How many random bytes are before each charstring, or less than 0 if these are readable.
        var padding = 4
        var matrix: [Double] = []
        /// Where the subroutines of fonts with numbered glyphs are.
        var subrMap = 0, subrBytes = 0, subrCount = 0
    }
    private struct Glyph { var name = "", number = 0, part = 0, code: [UInt8] = [] }
    private static let operators: [String: Int] = ["BlueValues": 6, "OtherBlues": 7, "FamilyBlues": 8, "FamilyOtherBlues": 9, "BlueScale": 1209, "BlueShift": 1210, "BlueFuzz": 1211,
                                                   "StdHW": 10, "StdVW": 11, "StemSnapH": 1212, "StemSnapV": 1213, "LanguageGroup": 1217]

    /// Everything about the font as a whole.
    private struct Facts {
        var strings: [String: String] = [:], numbers: [String: [Double]] = [:]
        /// Names of glyphs by their code. Empty for the standard encoding.
        var encoding: [Int: String] = [:]
        var isStandard = true, isFixed = false
        var parts: [Part] = [], glyphs: [Glyph] = []
        var isNumbered = false
    }

    static func isFont(_ b: borrowing FontBytes) -> Bool { b.u16(0) == 0x2521 || b.u16(0) == 0x8001 }

    static func unpack(_ file: [UInt8]) throws(FontError) -> [UInt8] {
        // On PCs, parts come with their length.
        var text = file
        if file.first == 0x80 {
            var at = 0
            text = []
            while at &+ 6 <= file.count, file[at] == 0x80, file[at &+ 1] == 1 || file[at &+ 1] == 2 {
                let size = Int(file[at &+ 2]) | Int(file[at &+ 3]) &<< 8 | Int(file[at &+ 4]) &<< 16 | Int(file[at &+ 5]) &<< 24
                guard size <= file.count &- at &- 6 else { throw .damaged }
                text += file[at &+ 6 ..< at &+ 6 &+ size]
                at &+= 6 &+ size
            }
        }
        var facts = Facts(), s = PostScriptScanner(text), found = false
        readFacts(&s, &facts) { s, facts in
            if s.isAt("eexec") {
                var secret = s.rest
                if secret.count >= 4, secret.prefix(4).allSatisfy({ digit($0) != nil }) { secret = hex(secret)[...] }
                var t = PostScriptScanner(decrypt(secret, 55665, skipping: 4))
                var part = facts.parts.first ?? Part()
                readPrivate(&t, &part, &facts)
                facts.parts = [part]
                found = true
                return true
            }
            if s.isAt("StartData") {
                facts.isNumbered = true
                readNumbered(facts.strings["StartData"] == "Hex" ? hex(s.restAsItIs)[...] : s.restAsItIs, &facts)
                found = true
                return true
            }
            return false
        }
        guard found, !facts.glyphs.isEmpty, !facts.parts.isEmpty else { throw .damaged }
        return try write(&facts)
    }

    // MARK: - Reading

    private static func digit(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: c &- 0x30
        case 0x41...0x46: c &- 0x37
        case 0x61...0x66: c &- 0x57
        default: nil
        }
    }
    private static func hex(_ s: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = [], high: UInt8?
        out.reserveCapacity(s.count / 2)
        for c in s {
            guard let d = digit(c) else { if c > 32 { break }; continue }
            if let h = high { out.append(h &<< 4 | d); high = nil } else { high = d }
        }
        return out
    }
    private static func decrypt(_ s: ArraySlice<UInt8>, _ key: UInt16, skipping n: Int) -> [UInt8] {
        if n < 0 { return Array(s) }
        var key = key, out: [UInt8] = []
        out.reserveCapacity(s.count)
        for (i, c) in s.enumerated() {
            if i >= n { out.append(c ^ UInt8(key &>> 8)) }
            key = (UInt16(c) &+ key) &* 52845 &+ 22719
        }
        return out
    }

    /// Reads names and numbers until `isEnd` says so.
    private static func readFacts(_ s: inout PostScriptScanner, _ f: inout Facts, _ isEnd: (inout PostScriptScanner, inout Facts) -> Bool) {
        // From `FDArray` on, everything is about one of the parts.
        var isInPart = false, matrix: [Double] = []
        while s.next() {
            if s.first == 0x28 { f.strings["StartData"] = s.string; continue }
            guard s.first == 0x2F else {
                if isEnd(&s, &f) { return }
                continue
            }
            let key = s.name
            switch key {
            case "FontName", "CIDFontName", "FullName", "FamilyName", "Weight", "Notice", "Copyright", "version", "Registry", "Ordering":
                let before = s
                guard s.next(), s.first == 0x28 || s.first == 0x2F else { s = before; continue }
                if f.strings[key] == nil { f.strings[key] = s.first == 0x28 ? s.string : s.name }
            case "FontMatrix":
                let m = s.numbers()
                if m.count == 6 { if isInPart { matrix = m } else if f.numbers[key] == nil { f.numbers[key] = m } }
            case "FontBBox", "ItalicAngle", "UnderlinePosition", "UnderlineThickness", "WeightVector", "Supplement", "CIDMapOffset", "FDBytes", "GDBytes", "CIDCount":
                let v = s.numbers()
                if f.numbers[key] == nil, !v.isEmpty { f.numbers[key] = v }
            case "isFixedPitch": f.isFixed = s.next() && s.isAt("true")
            case "Encoding": readEncoding(&s, &f)
            case "FDArray": isInPart = true
            case "Private":
                if isInPart { f.parts.append(Part(matrix: matrix)); matrix = [] }
            case "SubrMapOffset", "SDBytes", "SubrCount", "lenIV":
                guard isInPart, !f.parts.isEmpty, let v = s.numbers().first, abs(v) < 1e9 else { continue }
                let i = f.parts.count &- 1
                switch key {
                case "SubrMapOffset": f.parts[i].subrMap = Int(v)
                case "SDBytes": f.parts[i].subrBytes = Int(v)
                case "SubrCount": f.parts[i].subrCount = Int(v)
                default: f.parts[i].padding = Int(v)
                }
            default:
                if let op = operators[key], isInPart, !f.parts.isEmpty { f.parts[f.parts.count &- 1].numbers[op] = s.numbers() }
            }
        }
    }

    private static func readEncoding(_ s: inout PostScriptScanner, _ f: inout Facts) {
        guard s.next(), !s.isAt("StandardEncoding") else { return }
        f.isStandard = false
        if s.first == 0x5B {
            var code = 0
            while s.next(), s.first == 0x2F { f.encoding[code] = s.name; code &+= 1 }
            return
        }
        // `dup 65 /A put`, up to `def`.
        while s.next(), !s.isAt("def"), !s.isAt("eexec") {
            guard s.isAt("dup"), s.next(), let code = s.integer, s.next(), s.first == 0x2F else { continue }
            f.encoding[code] = s.name
        }
    }

    private static func readPrivate(_ s: inout PostScriptScanner, _ p: inout Part, _ f: inout Facts) {
        while s.next() {
            guard s.first == 0x2F else { continue }
            let key = s.name
            switch key {
            case "lenIV": p.padding = Int(s.numbers().first ?? 4)
            case "Subrs":
                guard s.next(), let n = s.integer, 0...100_000 ~= n else { continue }
                // Fonts for coarse and for fine printers have two lists, of which the first will do.
                var list = [[UInt8]](repeating: [], count: n), before = s
                while s.next(), s.first != 0x2F {
                    if s.isAt("dup"), s.next(), let i = s.integer, s.next(), let size = s.integer, s.next(), let code = s.bytes(size) {
                        if list.indices.contains(i) { list[i] = decrypt(code, 4330, skipping: p.padding) }
                    } else if s.isAt("ND") || s.isAt("|-") || s.isAt("def") { before = s; break }
                    before = s
                }
                s = before
                if p.subrs.isEmpty { p.subrs = list }
            case "CharStrings":
                guard s.next(), s.integer != nil else { continue }
                var glyphs: [Glyph] = []
                while s.next(), !s.isAt("end") {
                    guard s.first == 0x2F else { continue }
                    let name = s.name
                    guard s.next(), let size = s.integer, s.next(), let code = s.bytes(size) else { continue }
                    glyphs.append(Glyph(name: name, code: decrypt(code, 4330, skipping: p.padding)))
                }
                if f.glyphs.isEmpty { f.glyphs = glyphs }
            default: if let op = operators[key] { p.numbers[op] = s.numbers() }
            }
        }
    }

    /// Glyphs with numbers instead of names, found by a table.
    private static func readNumbered(_ data: ArraySlice<UInt8>, _ f: inout Facts) {
        func value(_ at: Int, _ n: Int) -> Int? {
            guard at >= 0, 0...4 ~= n, at <= data.count &- n else { return nil }
            return (0..<n).reduce(0) { $0 &<< 8 | Int(data[data.startIndex &+ at &+ $1]) }
        }
        func bytes(_ from: Int?, _ to: Int?) -> ArraySlice<UInt8>? {
            guard let from, let to, from <= to, to <= data.count else { return nil }
            return data[data.startIndex &+ from ..< data.startIndex &+ to]
        }
        func number(_ key: String) -> Int { f.numbers[key]?.first.flatMap { 0..<1e9 ~= $0 ? Int($0) : nil } ?? 0 }
        for i in f.parts.indices {
            let p = f.parts[i]
            guard p.subrMap >= 0, 1...4 ~= p.subrBytes, p.subrCount > 0, p.subrCount <= data.count else { continue }
            f.parts[i].subrs = (0..<p.subrCount).map { k in
                let at = p.subrMap &+ k &* p.subrBytes
                return bytes(value(at, p.subrBytes), value(at &+ p.subrBytes, p.subrBytes)).map { decrypt($0, 4330, skipping: p.padding) } ?? []
            }
        }
        let map = number("CIDMapOffset"), partBytes = number("FDBytes"), size = number("GDBytes")
        for i in 0..<min(number("CIDCount"), 65_535, data.count) {
            let at = map &+ i &* (partBytes &+ size)
            guard let part = value(at, partBytes), f.parts.indices.contains(part), let code = bytes(value(at &+ partBytes, size), value(at &+ 2 &* partBytes &+ size, size)), !code.isEmpty else { continue }
            f.glyphs.append(Glyph(number: i, part: part, code: decrypt(code, 4330, skipping: f.parts[part].padding)))
        }
    }

    // MARK: - Writing

    private static func write(_ f: inout Facts) throws(FontError) -> [UInt8] {
        // The empty glyph is the first one.
        if let i = f.glyphs.firstIndex(where: { f.isNumbered ? $0.number == 0 : $0.name == ".notdef" }) { f.glyphs.insert(f.glyphs.remove(at: i), at: 0) } else { f.glyphs.insert(Glyph(name: ".notdef", code: [139, 139, 13, 14]), at: 0) }
        guard f.glyphs.count <= 0xFFFF else { throw .tooComplex }

        // Fonts are nearly always 1000 units high, and the same in both directions.
        func product(_ a: [Double], _ b: [Double]) -> [Double] {
            if a.count != 6 { return b.count == 6 ? b : [0.001, 0, 0, 0.001, 0, 0] }
            if b.count != 6 { return a }
            return [a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3], a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]]
        }
        let outer = f.numbers["FontMatrix"] ?? [], matrices = f.parts.map { product($0.matrix, outer) }
        let up = abs(matrices[0][3]), em = up > 0 ? (1 / up).rounded() : 1000
        guard 16...16384 ~= em else { throw .damaged }

        var charstrings: [[UInt8]] = [], widths: [Double] = []
        let names = Dictionary(f.glyphs.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { a, _ in a })
        var standard: [Int: [UInt8]] = [:]
        if !f.isNumbered { for c in 32..<256 { if let id = CFFTable.standardName(c), let g = names[GlyphNames.standardName(id)] { standard[c] = f.glyphs[g].code } } }
        var machines = f.parts.indices.map { i in
            var t = Type1Interpreter(subrs: f.parts[i].subrs)
            t.standard = standard
            t.weights = f.numbers["WeightVector"] ?? []
            // What is nearly 1 because of few decimals is 1.
            let m = matrices[i].map { v in let r = v * em; return Float(abs(r - r.rounded()) < 0.001 ? r.rounded() : r) }
            t.matrix = AffineTransform2D(xx: m[0], yx: m[1], xy: m[2], yy: m[3], dx: m[4], dy: m[5])
            return t
        }
        for g in f.glyphs { charstrings.append(machines[g.part].convert(g.code)); widths.append(machines[g.part].width * Double(machines[g.part].matrix.xx)) }

        let characters = characters(f)
        var tables: [(tag: Tag, data: [UInt8])] = [(.cff, outlines(f, charstrings, em)), (.cmap, characterMap(characters))]
        // What the glyphs really fill.
        let probe = FontFile.write(Tag("OTTO").rawValue, tables), b = FontBytes(probe.span.bytes)
        var box = Rect2D.empty, heights = [0, 0]
        let letters = [UInt32(0x78), 0x48].map { c in characters.first { $0.0 == c }?.1 }
        if let at = (0..<2).map({ 12 &+ $0 &* 16 }).first(where: { b.tag($0) == .cff }), let cff = CFFOutlines(b, b.u32(at &+ 8)..<b.u32(at &+ 8) &+ b.u32(at &+ 12), isCFF2: false, coordinates: []) {
            for g in f.glyphs.indices {
                var sink = BoundsSink()
                _ = cff.draw(b, g, into: &sink)
                box.include(sink.box)
                if let i = letters.firstIndex(of: g), sink.box.maxY > 0 { heights[i] = Int(min(32767, sink.box.maxY.rounded())) }
            }
        }
        let given = f.numbers["FontBBox"] ?? []
        if given.count == 4, given[3] > given[1] { box = Rect2D(minX: Float(given[0]), minY: Float(given[1]), maxX: Float(given[2]), maxY: Float(given[3])) }
        if box.maxX < box.minX { box = Rect2D(minX: 0, minY: 0, maxX: 0, maxY: 0) }
        func whole(_ v: Float) -> Int { Int(max(-32768, min(32767, v.rounded()))) }
        func fact(_ key: String, _ other: Double) -> Double { let v = f.numbers[key]?.first ?? other; return abs(v) < 32768 ? v : other }

        let family = f.strings["FamilyName"] ?? f.strings["FontName"] ?? f.strings["CIDFontName"] ?? "", full = f.strings["FullName"] ?? family
        let style = style(family, full, f.strings["Weight"] ?? ""), weight = weight(f.strings["Weight"] ?? style), angle = fact("ItalicAngle", 0)
        let isBold = weight >= 700, isItalic = angle != 0, wide = widths.map { max(0, min(65535, Int($0.rounded()))) }

        var head: [UInt8] = []
        for v in [0x10000, 0x10000, 0, 0x5F0F3CF5] { head.put32(v) }
        head.put16(3); head.put16(Int(em)); for _ in 0..<4 { head.put32(0) }
        for v in [box.minX, box.minY, box.maxX, box.maxY] { head.put16(whole(v)) }
        for v in [(isBold ? 1 : 0) | (isItalic ? 2 : 0), 3, 2, 0, 0] { head.put16(v) }
        tables.append((.head, head))
        let ascender = whole(box.maxY), descender = whole(box.minY), gap = (ascender &- descender) / 5
        var hhea: [UInt8] = [], hmtx: [UInt8] = [], maxp: [UInt8] = [], os2: [UInt8] = [], post: [UInt8] = []
        hhea.put32(0x10000)
        for v in [ascender, descender, gap, wide.max() ?? 0, 0, 0, whole(box.maxX), 1, 0, 0, 0, 0, 0, 0, 0, wide.count] { hhea.put16(v) }
        for w in wide { hmtx.put16(w); hmtx.put16(0) }
        maxp.put32(0x5000); maxp.put16(wide.count)
        let codes = characters.map { $0.0 }.sorted()
        os2.put16(4); os2.put16(wide.reduce(0, +) / wide.count); os2.put16(weight); os2.put16(5); os2.put16(0)
        for _ in 0..<10 { os2.put16(0) }
        os2.put16(0); for _ in 0..<10 { os2.put8(0) }
        for _ in 0..<4 { os2.put32(0) }
        os2.put32(0x20202020)
        os2.put16((isBold ? 32 : 0) | (isItalic ? 1 : 0) | (!isBold && !isItalic ? 64 : 0)); os2.put16(Int(min(0xFFFF, codes.first ?? 0))); os2.put16(Int(min(0xFFFF, codes.last ?? 0)))
        for v in [ascender, descender, gap, max(0, ascender), max(0, -descender)] { os2.put16(v) }
        os2.put32(1); os2.put32(0)
        for v in heights + [0, 32, 0] { os2.put16(v) }
        post.put32(0x30000); post.put32(Int(angle * 65536)); post.put16(whole(Float(fact("UnderlinePosition", -100)))); post.put16(whole(Float(fact("UnderlineThickness", 50))))
        post.put32(f.isFixed ? 1 : 0); for _ in 0..<4 { post.put32(0) }
        tables += [(.hhea, hhea), (.hmtx, hmtx), (.maxp, maxp), (.os2, os2), (.post, post)]
        tables.append((.name, nameTable([(0, f.strings["Notice"] ?? f.strings["Copyright"]), (1, family), (2, style), (4, full), (5, f.strings["version"]), (6, f.strings["FontName"] ?? f.strings["CIDFontName"])])))
        return FontFile.write(Tag("OTTO").rawValue, tables)
    }

    /// What the full name adds to that of the family.
    private static func style(_ family: String, _ full: String, _ weight: String) -> String {
        let a = Array(family.utf8), b = Array(full.utf8)
        var i = 0, k = 0
        while k < b.count {
            if i < a.count, a[i] == b[k] { i &+= 1; k &+= 1 } else if b[k] == 0x20 || b[k] == 0x2D { k &+= 1 } else if i < a.count, a[i] == 0x20 || a[i] == 0x2D { i &+= 1 } else { break }
        }
        if i == a.count, k < b.count { return String(decoding: b[k...], as: UTF8.self) }
        return i == a.count && k == b.count || weight.isEmpty ? "Regular" : weight
    }
    private static func weight(_ name: String) -> Int {
        let s = Array(name.lowercased().utf8.filter { $0 != 0x20 && $0 != 0x2D })
        func has(_ word: String) -> Bool { let w = Array(word.utf8); return s.count >= w.count && (0...s.count &- w.count).contains { s[$0..<$0 &+ w.count].elementsEqual(w) } }
        let words: [(String, Int)] = [("thin", 100), ("extralight", 200), ("ultralight", 200), ("demibold", 600), ("semibold", 600), ("extrabold", 800), ("ultrabold", 800), ("light", 300),
                                      ("book", 380), ("medium", 500), ("demi", 600), ("bold", 700), ("black", 900), ("heavy", 900)]
        return words.first { has($0.0) }?.1 ?? 400
    }

    /// Characters by the names of glyphs. Where no name says anything, the codes of the font are private ones.
    private static func characters(_ f: Facts) -> [(UInt32, Int)] {
        if f.isNumbered { return [] }
        var map: [UInt32: Int] = [:]
        let names = Dictionary(f.glyphs.enumerated().map { ($0.element.name, $0.offset) }, uniquingKeysWith: { a, _ in a })
        for (g, x) in f.glyphs.enumerated() { if let c = GlyphNames.character(named: x.name), map[c.value] == nil { map[c.value] = g } }
        // Characters that share a letter form with another.
        for (c, other) in [(0x394, 0x2206), (0x3A9, 0x2126), (0x2215, 0x2044), (0xAD, 0x2D), (0x2C9, 0xAF), (0x3BC, 0xB5), (0x2219, 0xB7), (0xA0, 0x20), (0x21A, 0x162), (0x21B, 0x163)] as [(UInt32, UInt32)] where map[c] == nil {
            if let g = map[other] { map[c] = g }
        }
        for (code, name) in f.encoding where 0..<256 ~= code { if let g = names[name], g != 0, GlyphNames.character(named: name) == nil { map[0xF000 &+ UInt32(code)] = g } }
        return map.map { ($0.key, $0.value) }
    }
    private static func characterMap(_ list: [(UInt32, Int)]) -> [UInt8] {
        var d: [UInt8] = [], runs: [(first: Int, last: Int, glyph: Int)] = []
        for (c, g) in list.sorted(by: { $0.0 < $1.0 }) { if let r = runs.last, r.last &+ 1 == Int(c), r.glyph &+ r.last &- r.first &+ 1 == g { runs[runs.count &- 1].last &+= 1 } else { runs.append((Int(c), Int(c), g)) } }
        for v in [0, 1, 3, 10, 0, 12, 12, 0] { d.put16(v) }
        d.put32(16 &+ runs.count &* 12); d.put32(0); d.put32(runs.count)
        for r in runs { d.put32(r.first); d.put32(r.last); d.put32(r.glyph) }
        return d
    }
    private static func nameTable(_ list: [(Int, String?)]) -> [UInt8] {
        let list = list.compactMap { id, s in s.flatMap { $0.isEmpty ? nil : (id, $0) } }
        var d: [UInt8] = [], text: [UInt8] = []
        d.put16(0); d.put16(list.count); d.put16(6 &+ list.count &* 12)
        for (id, s) in list {
            let at = text.count
            for u in s.utf16.prefix(16_000) { text.put16(Int(u)) }
            for v in [3, 1, 0x409, id, text.count &- at, at] { d.put16(v) }
        }
        return d + text
    }

    private static func outlines(_ f: Facts, _ charstrings: [[UInt8]], _ em: Double) -> [UInt8] {
        var strings: [[UInt8]] = []
        func string(_ s: String) -> Int {
            if let id = GlyphNames.standardCFF[s] { return id }
            strings.append(Array(s.utf8))
            return 390 &+ strings.count
        }
        var head: [UInt8] = []
        if f.isNumbered {
            CFFWriter.number(string(f.strings["Registry"] ?? "Adobe"), &head); CFFWriter.number(string(f.strings["Ordering"] ?? "Identity"), &head)
            CFFWriter.number(Int(max(0, min(1000, f.numbers["Supplement"]?.first ?? 0))), &head); CFFWriter.put(1230, &head)
            CFFWriter.number((f.glyphs.map { $0.number }.max() ?? 0) &+ 1, &head); CFFWriter.put(1234, &head)
        }
        if em != 1000 { for i in 0..<6 { CFFWriter.real(i == 0 || i == 3 ? 1 / em : 0, &head) }; CFFWriter.put(1207, &head) }
        let set = CFFWriter.charset(f.glyphs.dropFirst().map { f.isNumbered ? $0.number : string($0.name) }[...])
        let glyphs = CFFWriter.index(charstrings, wide: false), stringIndex = CFFWriter.index(strings, wide: false)
        let privates = f.parts.map { p in
            var d: [UInt8] = []
            for (op, v) in p.numbers.sorted(by: { $0.key < $1.key }) where !v.isEmpty && v.count <= 14 && v.allSatisfy({ abs($0) < 32000 }) {
                // Zones and stems are told by steps.
                if op < 10 || op == 1212 || op == 1213 { for i in v.indices { CFFWriter.real(i == 0 ? v[0] : v[i] - v[i &- 1], &d) } } else { CFFWriter.real(v[0], &d) }
                CFFWriter.put(op, &d)
            }
            return d
        }
        let name = CFFWriter.index([Array((f.strings["FontName"] ?? f.strings["CIDFontName"] ?? "Font").utf8.filter { $0 > 0x20 && $0 < 0x7F }.prefix(127))], wide: false)
        var select: [UInt8] = []
        if f.isNumbered {
            var runs: [(Int, Int)] = []
            for (i, g) in f.glyphs.enumerated() where runs.last?.1 != g.part { runs.append((i, g.part)) }
            select.put8(3); select.put16(runs.count); for r in runs { select.put16(r.0); select.put8(r.1) }; select.put16(f.glyphs.count)
        }
        func top(_ at: Int) -> [UInt8] {
            var t = head, at = at
            CFFWriter.offset(at, &t); CFFWriter.put(15, &t); at &+= set.count
            CFFWriter.offset(at, &t); CFFWriter.put(17, &t); at &+= glyphs.count
            if f.isNumbered { CFFWriter.offset(at, &t); CFFWriter.put(1237, &t); CFFWriter.offset(at &+ select.count, &t); CFFWriter.put(1236, &t) }
            else { CFFWriter.number(privates[0].count, &t); CFFWriter.offset(at, &t); CFFWriter.put(18, &t) }
            return CFFWriter.index([t], wide: false)
        }
        func fonts(_ at: Int) -> [UInt8] {
            var at = at
            return CFFWriter.index(privates.map { p in
                var d: [UInt8] = []
                CFFWriter.offset(p.count, &d); CFFWriter.offset(at, &d); CFFWriter.put(18, &d)
                at &+= p.count
                return d
            }, wide: false)
        }
        let start = 4 &+ name.count &+ top(0).count &+ stringIndex.count &+ 2, size = f.isNumbered ? fonts(0).count : 0
        var out: [UInt8] = [1, 0, 4, 4]
        out += name; out += top(start); out += stringIndex; out.put16(0); out += set; out += glyphs; out += select
        if f.isNumbered { out += fonts(start &+ set.count &+ glyphs.count &+ select.count &+ size) }
        for p in privates { out += p }
        return out
    }
}

/// The box around all control points.
private struct BoundsSink: OutlineSink {
    var box = Rect2D.empty
    mutating func moveTo(_ p: Point2D) { box.include(p) }
    mutating func lineTo(_ p: Point2D) { box.include(p) }
    mutating func quadTo(control: Point2D, to: Point2D) { box.include(control); box.include(to) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { box.include(c1); box.include(c2); box.include(to) }
    mutating func close() {}
}
