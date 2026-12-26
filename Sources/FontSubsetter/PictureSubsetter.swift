// FontSubsetter/PictureSubsetter.swift
// Glyphs that are pictures: `CBDT`, `EBDT`, `sbix` and `SVG `.

import ByteCodecs
import FontCore
import FontParser

enum BitmapSubsetter {
    /// The glyphs that have colours or pictures of their own, in tables of any kind, and how much room these tables take.
    static func colored(_ face: FontFace) -> (glyphs: Bits, size: Int) {
        let b = face.bytes, n = face.glyphCount
        var out = Bits(65536), size = 0
        func range(_ t: Tag) -> Range<Int>? { let r = face.range(of: t); size &+= r?.count ?? 0; return r }
        func add(_ first: Int, _ last: Int) { if first <= last { for g in first...min(last, n) { out.insert(g) } } }
        if let r = range(.colr) {
            let at = r.lowerBound, flat = at &+ b.u32(at &+ 4)
            for i in 0..<b.fit(b.u16(at &+ 2), flat, 6) { out.insert(b.u16(flat &+ i &* 6)) }
            if b.u16(at) > 0, b.u32(at &+ 14) != 0 { let list = at &+ b.u32(at &+ 14); for i in 0..<b.fit(b.u32(list), list &+ 4, 6) { out.insert(b.u16(list &+ 4 &+ i &* 6)) } }
        }
        if let r = range(.svg) {
            let list = r.lowerBound &+ b.u32(r.lowerBound &+ 2)
            for i in 0..<b.fit(b.u16(list), list &+ 2, 12) { add(b.u16(list &+ 2 &+ i &* 12), b.u16(list &+ 4 &+ i &* 12)) }
        }
        _ = range(.cbdt)
        if let r = range(.cblc) {
            for s in 0..<b.fit(b.u32(r.lowerBound &+ 4), r.lowerBound &+ 8, 48) {
                let p = r.lowerBound &+ 8 &+ s &* 48, list = r.lowerBound &+ b.u32(p)
                for i in 0..<b.fit(b.u32(p &+ 8), list, 8) { add(b.u16(list &+ i &* 8), b.u16(list &+ i &* 8 &+ 2)) }
            }
        }
        if let r = range(.sbix) {
            for s in 0..<b.fit(b.u32(r.lowerBound &+ 4), r.lowerBound &+ 8, 4) {
                let strike = r.lowerBound &+ b.u32(r.lowerBound &+ 8 &+ s &* 4) &+ 4
                for g in 0..<b.fit(n, strike, 4) where b.u32(strike &+ g &* 4 &+ 4) > b.u32(strike &+ g &* 4) { out.insert(g) }
            }
        }
        return (out, size)
    }

    // MARK: - Strikes

    private struct Picture { var glyph: Int; var format: Int; var data: Range<Int>; /** Size and metrics that several glyphs share. */ var shared: Range<Int>? }

    static func strikes(_ b: borrowing FontBytes, _ places: Range<Int>, _ pictures: Range<Int>, _ glyphs: GlyphMap) -> (places: [UInt8], pictures: [UInt8])? {
        let at = places.lowerBound
        var body = Draft(), heads = Draft(), lists: [[UInt8]] = [], sizes: [Int] = [], copied: [[UInt8]: Int] = [:]
        body.copy(b, pictures.lowerBound..<pictures.lowerBound &+ 4)
        // Each size may have each glyph once.
        for s in 0..<min(b.fit(b.u32(at &+ 4), at &+ 8, 48), 256) {
            let size = at &+ 8 &+ s &* 48, array = at &+ b.u32(size)
            var list: [Picture] = [], budget = 1 &<< 18
            for i in 0..<b.fit(b.u32(size &+ 8), array, 8) where budget > 0 {
                let e = array &+ i &* 8, t = array &+ b.u32(e &+ 4), first = b.u16(e), last = b.u16(e &+ 2)
                let format = b.u16(t), image = b.u16(t &+ 2), data = pictures.lowerBound &+ b.u32(t &+ 4)
                // Pictures made of other pictures aren't in use.
                guard first <= last, image != 8, image != 9 else { continue }
                budget &-= last &- first &+ 1
                func add(_ g: Int, _ from: Int, _ to: Int, _ shared: Range<Int>?) {
                    if let n = glyphs[old: g], from < to, data &+ to <= pictures.upperBound { list.append(Picture(glyph: n, format: image, data: data &+ from..<data &+ to, shared: shared)) }
                }
                switch format {
                case 1: for g in first...last { add(g, b.u32(t &+ 8 &+ (g &- first) &* 4), b.u32(t &+ 12 &+ (g &- first) &* 4), nil) }
                case 2: let n = b.u32(t &+ 8); for g in first...last { add(g, (g &- first) &* n, (g &- first &+ 1) &* n, t &+ 8..<t &+ 20) }
                case 3: for g in first...last { add(g, b.u16(t &+ 8 &+ (g &- first) &* 2), b.u16(t &+ 10 &+ (g &- first) &* 2), nil) }
                case 4: for k in 0..<min(b.u32(t &+ 8), 65536) { let p = t &+ 12 &+ k &* 4; add(b.u16(p), b.u16(p &+ 2), b.u16(p &+ 6), nil) }
                case 5: let n = b.u32(t &+ 8); for k in 0..<min(b.u32(t &+ 20), 65536) { add(b.u16(t &+ 24 &+ k &* 2), k &* n, (k &+ 1) &* n, t &+ 8..<t &+ 20) }
                default: break
                }
            }
            if list.isEmpty { continue }
            list.sort { $0.glyph < $1.glyph }
            // Runs of neighbours. A few missing ones are cheaper than a new run.
            var tables: [(first: Int, last: Int, data: [UInt8])] = [], i = 0
            while i < list.count {
                var k = i &+ 1
                let isShared = list[i].shared != nil
                while k < list.count, list[k].format == list[i].format, list[k].shared == list[i].shared, list[k].glyph &- list[k &- 1].glyph <= (isShared ? 1 : 4) { k &+= 1 }
                let first = list[i].glyph, last = list[k &- 1].glyph
                var t = Draft(), offsets: [Int] = [], size = 0
                for x in i..<k {
                    while offsets.count <= list[x].glyph &- first { offsets.append(size) }
                    size &+= list[x].data.count
                }
                offsets.append(size)
                // Several sizes may use the same pictures.
                var pictures = Draft()
                for x in i..<k { pictures.copy(b, list[x].data) }
                let start = copied[pictures.bytes] ?? body.count, isShort = size <= 0xFFFF
                if copied.updateValue(start, forKey: pictures.bytes) == nil { body.bytes += pictures.bytes }
                t.u16(isShared ? 2 : isShort ? 3 : 1); t.u16(list[i].format); t.u32(start)
                if let r = list[i].shared { t.copy(b, r) } else { for o in offsets { isShort ? t.u16(o) : t.u32(o) } }
                while t.count & 3 != 0 { t.u8(0) }
                tables.append((first, last, t.bytes))
                i = k
            }
            var array8 = Draft(), o = tables.count &* 8
            for t in tables { array8.u16(t.first); array8.u16(t.last); array8.u32(o); o &+= t.data.count }
            for t in tables { array8.bytes += t.data }
            lists.append(array8.bytes); sizes.append(o)
            let start = heads.count
            heads.copy(b, size..<size &+ 48)
            heads.set32(o, at: start &+ 4); heads.set32(tables.count, at: start &+ 8)
            heads.set16(list[0].glyph, at: start &+ 40); heads.set16(list[list.count &- 1].glyph, at: start &+ 42)
        }
        if lists.isEmpty { return nil }
        var d = Draft(), o = 8 &+ lists.count &* 48
        for i in lists.indices { heads.set32(o, at: i &* 48); o &+= sizes[i] }
        d.copy(b, at..<at &+ 4); d.u32(lists.count)
        d.bytes += heads.bytes
        for l in lists { d.bytes += l }
        return (d.bytes, body.bytes)
    }

    // MARK: - sbix

    private static func picture(_ b: borrowing FontBytes, _ strike: Int, _ g: Int) -> Range<Int>? {
        let start = b.u32(strike &+ 4 &+ g &* 4), end = b.u32(strike &+ 8 &+ g &* 4)
        return end > start &+ 8 && strike &+ end <= b.count ? strike &+ start..<strike &+ end : nil
    }
    private static func pointsElsewhere(_ b: borrowing FontBytes, _ r: Range<Int>) -> Bool { let t = b.u32(r.lowerBound &+ 4); return t == 0x6475_7065 || t == 0x666C_6970 }

    /// Some pictures are those of another glyph, perhaps mirrored.
    static func closeSbix(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphCount: Int, _ glyphs: inout Bits) {
        for i in 0..<min(b.fit(b.u32(r.lowerBound &+ 4), r.lowerBound &+ 8, 4), 256) {
            let strike = r.lowerBound &+ b.u32(r.lowerBound &+ 8 &+ i &* 4)
            var stack = glyphs.elements
            while let g = stack.popLast() {
                guard g < glyphCount, let p = picture(b, strike, g), pointsElsewhere(b, p) else { continue }
                if glyphs.insert(b.u16(p.lowerBound &+ 8)) { stack.append(b.u16(p.lowerBound &+ 8)) }
            }
        }
    }

    static func sbix(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphCount: Int, _ glyphs: GlyphMap) -> [UInt8]? {
        var strikes: [[UInt8]] = []
        for i in 0..<min(b.fit(b.u32(r.lowerBound &+ 4), r.lowerBound &+ 8, 4), 256) {
            let strike = r.lowerBound &+ b.u32(r.lowerBound &+ 8 &+ i &* 4), start = 4 &+ (glyphs.count &+ 1) &* 4
            var head = Draft(), body = Draft()
            head.u32(b.u32(strike))
            for g in glyphs.old {
                head.u32(start &+ body.count)
                guard g >= 0, Int(g) < glyphCount, let p = picture(b, strike, Int(g)) else { continue }
                if pointsElsewhere(b, p) { body.copy(b, p.lowerBound..<p.lowerBound &+ 8); body.u16(glyphs[old: b.u16(p.lowerBound &+ 8)] ?? 0) } else { body.copy(b, p) }
            }
            head.u32(start &+ body.count)
            if body.count > 0 { strikes.append(head.bytes + body.bytes) }
        }
        if strikes.isEmpty { return nil }
        var d = Draft(), at = 8 &+ strikes.count &* 4
        d.u32(b.u32(r.lowerBound)); d.u32(strikes.count)
        for s in strikes { d.u32(at); at &+= s.count }
        for s in strikes { d.bytes += s }
        return d.bytes
    }

    // MARK: - SVG

    static func svg(_ b: borrowing FontBytes, _ r: Range<Int>, _ glyphs: GlyphMap) -> [UInt8]? {
        let list = r.lowerBound &+ b.u32(r.lowerBound &+ 2)
        var records: [(first: Int, last: Int, document: Int)] = [], documents: [[UInt8]] = [], known: [Int: Int] = [:], old: [Range<Int>] = [], members: [[Int]] = []
        for i in 0..<b.u16(list) {
            let p = list &+ 2 &+ i &* 12, start = list &+ b.u32(p &+ 4), length = b.u32(p &+ 8)
            guard b.u16(p) <= b.u16(p &+ 2), start &+ length <= r.upperBound else { continue }
            for g in b.u16(p)...b.u16(p &+ 2) {
                guard let n = glyphs[old: g] else { continue }
                let d: Int
                if let k = known[start] { d = k } else { d = old.count; known[start] = d; old.append(start..<start &+ length); members.append([]) }
                members[d].append(g)
                records.append((n, n, d))
            }
        }
        if records.isEmpty { return nil }
        for (r, m) in zip(old, members) {
            var d = Draft()
            d.copy(b, r)
            documents.append(SVGRenumbering.apply(d.bytes, glyphs, Set(m)))
        }
        records.sort { $0.first < $1.first }
        var merged: [(first: Int, last: Int, document: Int)] = []
        for x in records { if let l = merged.last, l.document == x.document, l.last &+ 1 == x.first { merged[merged.count &- 1].last = x.first } else { merged.append(x) } }
        var d = Draft(), at = 2 &+ merged.count &* 12, starts: [Int] = []
        for x in documents { starts.append(at); at &+= x.count }
        d.u16(0); d.u32(10); d.u32(0); d.u16(merged.count)
        for m in merged { d.u16(m.first); d.u16(m.last); d.u32(starts[m.document]); d.u32(documents[m.document].count) }
        for x in documents { d.bytes += x }
        return d.bytes
    }
}

/// Glyphs find their picture in an SVG document by an `id` with their number in it.
private enum SVGRenumbering {
    static func apply(_ data: [UInt8], _ glyphs: GlyphMap, _ members: Set<Int>) -> [UInt8] {
        var text = data
        if data.count > 18, data[0] == 0x1F, data[1] == 0x8B {
            guard let plain = try? Inflate.gzip(data.span) else { return data }
            text = plain
        }
        text = removeUnused(text, members)
        if glyphs.isIdentity { return text }
        // `glyph12` after a quote or a hash is a reference. Those that are left without a glyph must not take another's place.
        let word = Array("glyph".utf8)
        var out: [UInt8] = [], i = 0
        out.reserveCapacity(text.count)
        while i < text.count {
            if text[i] == word[0], i > 0, text[i &- 1] == 0x22 || text[i &- 1] == 0x27 || text[i &- 1] == 0x23, i &+ 5 < text.count, text[i..<i &+ 5].elementsEqual(word) {
                var k = i &+ 5, n = 0
                while k < text.count, text[k] >= 0x30, text[k] <= 0x39, n < 65536 { n = n &* 10 &+ Int(text[k] &- 0x30); k &+= 1 }
                let isWhole = k > i &+ 5 && k < text.count && (text[k] == 0x22 || text[k] == 0x27 || text[k] == 0x29)
                if isWhole {
                    if let new = glyphs[old: n] { out += word; out += Array(String(new).utf8) } else { out += Array("part".utf8); out += text[i &+ 5..<k] }
                    i = k
                    continue
                }
            }
            out.append(text[i]); i &+= 1
        }
        return out
    }

    /// Takes out the pictures of glyphs that are gone, unless others use parts of them.
    private static func removeUnused(_ text: [UInt8], _ members: Set<Int>) -> [UInt8] {
        struct Element { var range: Range<Int>; var glyph: Int }
        var elements: [Element] = [], stack: [(start: Int, glyph: Int)] = [], ids: [(name: [UInt8], at: Int)] = [], uses: [(name: [UInt8], at: Int)] = [], i = 0
        func name(_ from: Int) -> [UInt8] {
            var k = from
            while k < text.count, text[k] != 0x22, text[k] != 0x27, text[k] != 0x29 { k &+= 1 }
            return Array(text[from..<k])
        }
        while i < text.count {
            guard text[i] == 0x3C, i &+ 1 < text.count else { i &+= 1; continue }
            let start = i, next = text[i &+ 1]
            if next == 0x21 || next == 0x3F {
                // Comments, declarations; what they hold isn't looked at. Documents with style sheets stay whole.
                if next == 0x21, i &+ 3 < text.count, text[i &+ 2] == 0x2D { i &+= 4; while i &+ 2 < text.count, !(text[i] == 0x2D && text[i &+ 1] == 0x2D && text[i &+ 2] == 0x3E) { i &+= 1 } }
                else if next == 0x21, i &+ 2 < text.count, text[i &+ 2] == 0x5B { return text }
                while i < text.count, text[i] != 0x3E { i &+= 1 }
                continue
            }
            if next == 0x2F {
                while i < text.count, text[i] != 0x3E { i &+= 1 }
                guard let open = stack.popLast() else { return text }
                if open.glyph >= 0 { elements.append(Element(range: open.start..<i &+ 1, glyph: open.glyph)) }
                continue
            }
            if text[start...].starts(with: "<style".utf8) { return text }
            var quote: UInt8 = 0, glyph = -1
            i &+= 1
            while i < text.count, quote != 0 || text[i] != 0x3E {
                let c = text[i]
                if quote != 0 { if c == quote { quote = 0 } } else if c == 0x22 || c == 0x27 {
                    quote = c
                    if text[i &- 1] == 0x3D, text[i &- 2] == 0x64, text[i &- 3] == 0x69, text[i &- 4] <= 0x20 {
                        let id = name(i &+ 1)
                        ids.append((id, i))
                        if id.starts(with: "glyph".utf8), let n = Int(String(decoding: id.dropFirst(5), as: UTF8.self)) { glyph = n }
                    }
                }
                if c == 0x23, quote != 0 { uses.append((name(i &+ 1), i)) }
                i &+= 1
            }
            if i < text.count, text[i &- 1] == 0x2F { if glyph >= 0 { elements.append(Element(range: start..<i &+ 1, glyph: glyph)) } } else { stack.append((start, glyph)) }
        }
        var gone = elements.filter { !members.contains($0.glyph) }.map { $0.range }
        if gone.isEmpty { return text }
        // An element stays if something outside what goes refers to it or to a part of it. That may save further ones.
        gone.sort { $0.lowerBound < $1.lowerBound }
        func find(_ p: Int) -> Int? {
            let lo = partitionPoint(gone.count) { gone[$0].upperBound <= p }
            return lo < gone.count && gone[lo].contains(p) ? lo : nil
        }
        // Only the outermost.
        var outer: [Range<Int>] = []
        for r in gone where outer.last.map({ r.lowerBound >= $0.upperBound }) ?? true { outer.append(r) }
        gone = outer
        var home: [[UInt8]: Int] = [:]
        for x in ids { if let g = find(x.at) { home[x.name] = g } }
        var isSaved = [Bool](repeating: false, count: gone.count), hasMore = true
        while hasMore {
            hasMore = false
            for u in uses {
                guard let g = home[u.name], !isSaved[g] else { continue }
                let from = find(u.at)
                if from == nil || from != g && isSaved[from!] { isSaved[g] = true; hasMore = true }
            }
        }
        var out: [UInt8] = [], at = 0
        for (k, r) in gone.enumerated() where !isSaved[k] { out += text[at..<r.lowerBound]; at = r.upperBound }
        return out + text[at...]
    }
}
