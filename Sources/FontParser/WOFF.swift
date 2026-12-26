// FontParser/WOFF.swift

import ByteCodecs
import FontCore

/// Fonts compressed for the web.
package enum WOFF {
    static func unpack(_ b: borrowing FontBytes) throws(FontError) -> [UInt8] {
        var tables: [(tag: Tag, data: [UInt8])] = []
        for i in 0..<b.fit(b.u16(12), 44, 20) {
            let r = 44 &+ i &* 20, at = b.u32(r &+ 4), packed = b.u32(r &+ 8), size = b.u32(r &+ 12)
            guard at &+ packed <= b.count, packed <= size else { throw .damaged }
            var data: [UInt8] = []
            if packed < size { data = try unpacking { () throws(CodecError) in try Inflate.zlib(bytes(b, at..<at &+ packed).span, expecting: size) } } else { data.append(b, at..<at &+ size) }
            guard data.count == size else { throw .damaged }
            tables.append((b.tag(r), data))
        }
        return FontFile.write(UInt32(b.u32(4)), tables)
    }
    private static func bytes(_ b: borrowing FontBytes, _ r: Range<Int>) -> [UInt8] { var out: [UInt8] = []; out.append(b, r); return out }

    // MARK: - WOFF 2

    /// Tables that a number is enough for.
    package static let known: InlineArray<63, Tag> = [
        .cmap, .head, .hhea, .hmtx, .maxp, .name, .os2, .post, .cvt, .fpgm, .glyf, .loca, .prep, .cff, .vorg, "EBDT", "EBLC", .gasp, "hdmx", .kern, "LTSH",
        "PCLT", "VDMX", .vhea, .vmtx, .base, .gdef, .gpos, .gsub, "EBSC", "JSTF", .math, .cbdt, .cblc, .colr, .cpal, .svg, .sbix, "acnt", .avar, "bdat", "bloc",
        "bsln", .cvar, "fdsc", .feat, "fmtx", .fvar, .gvar, "hsty", "just", "lcar", .mort, .morx, "opbd", "prop", .trak, "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill",
    ]
    private struct Entry { var tag: Tag; var isTransformed: Bool; var range: Range<Int> }
    private struct Directory {
        var entries: [Entry] = [], size = 0
        /// The tables of each font.
        var fonts: [(version: UInt32, tables: [Int])] = []
        var packed = 0..<0

        init(_ b: borrowing FontBytes) throws(FontError) {
            var c = FontCursor(b, at: 48)
            for _ in 0..<b.u16(12) {
                let flags = c.u8(), tag = flags & 63 == 63 ? Tag(UInt32(c.u32())) : known[flags & 63]
                let isTransformed = (flags &>> 6 == 0) == (tag == .glyf || tag == .loca), size = try c.long()
                let end = self.size &+ (isTransformed ? try c.long() : size)
                entries.append(Entry(tag: tag, isTransformed: isTransformed, range: self.size..<end))
                self.size = end
            }
            if b.tag(4) == "ttcf" {
                _ = c.u32()
                for _ in 0..<c.small() {
                    let n = c.small(), version = UInt32(c.u32())
                    var tables: [Int] = []
                    for _ in 0..<n { tables.append(c.small()); guard tables[tables.count &- 1] < entries.count else { throw .damaged } }
                    fonts.append((version, tables))
                }
            } else { fonts = [(UInt32(b.u32(4)), Array(entries.indices))] }
            packed = c.at..<c.at &+ b.u32(20)
            guard packed.upperBound <= b.count else { throw .damaged }
        }
    }

    static func count(_ b: borrowing FontBytes) -> Int { (try? Directory(b))?.fonts.count ?? 0 }

    static func unpack2(_ b: borrowing FontBytes, _ index: Int) throws(FontError) -> [UInt8] {
        let list = try Directory(b)
        guard list.fonts.indices.contains(index) else { throw .noSuchFont(index) }
        let all = try unpacking { () throws(CodecError) in try Brotli.decompress(bytes(b, list.packed).span, expecting: list.size) }, font = list.fonts[index]
        guard all.count >= list.size else { throw .damaged }
        var tables: [(tag: Tag, data: [UInt8])] = [], outlines: Outlines?
        for i in font.tables where list.entries[i].tag != .loca || !list.entries[i].isTransformed {
            let e = list.entries[i]
            if e.isTransformed, e.tag == .glyf {
                let o = try Outlines(FontBytes(all.span.bytes.extracting(e.range)))
                tables.append((.glyf, o.glyf)); tables.append((.loca, o.loca))
                outlines = o
            } else { tables.append((e.tag, Array(all[e.range]))) }
        }
        func place(_ tag: Tag) -> Int? { tables.firstIndex { $0.tag == tag } }
        if let outlines, let head = place(.head), tables[head].data.count >= 54 { tables[head].data.set16(outlines.isLong ? 1 : 0, at: 50) }
        if let m = place(.hmtx), font.tables.contains(where: { list.entries[$0].tag == .hmtx && list.entries[$0].isTransformed }) {
            guard let outlines, let hhea = place(.hhea), tables[hhea].data.count >= 36 else { throw .damaged }
            let header = tables[hhea].data, long = Int(header[34]) &<< 8 | Int(header[35])
            tables[m].data = try metrics(tables[m].data, long: long, outlines.left)
        }
        return FontFile.write(font.version, tables)
    }

    /// `hmtx` without the bearings that are the same as the left edges of glyphs.
    private static func metrics(_ data: [UInt8], long: Int, _ left: [Int16]) throws(FontError) -> [UInt8] {
        let b = FontBytes(data.span.bytes), flags = b.u8(0), long = min(long, left.count)
        var out: [UInt8] = [], bearings = FontCursor(b, at: 1 &+ long &* 2)
        out.reserveCapacity((long &+ left.count) &* 2)
        for g in left.indices {
            if g < long { out.put16(b.u16(1 &+ g &* 2)) }
            out.put16(flags & (g < long ? 1 : 2) != 0 ? Int(left[g]) : bearings.i16())
        }
        guard !bearings.isPastEnd else { throw .damaged }
        return out
    }

    /// `glyf` and `loca`, put together from streams of similar things.
    private struct Outlines {
        var glyf: [UInt8] = [], loca: [UInt8] = [], isLong = false
        /// The left edge of each glyph.
        var left: [Int16] = []

        init(_ b: borrowing FontBytes) throws(FontError) {
            let count = b.u16(4), hasOverlaps = b.u16(2) & 1 != 0
            var starts: InlineArray<8, Int> = .init(repeating: 36)
            for i in 0..<7 { starts[i &+ 1] = starts[i] &+ b.u32(8 &+ i &* 4) }
            guard starts[7] <= b.count, starts[7] &+ (hasOverlaps ? (count &+ 7) / 8 : 0) <= b.count else { throw .damaged }
            var contours = FontCursor(b, at: starts[0]), points = FontCursor(b, at: starts[1]), flags = FontCursor(b, at: starts[2]), glyphs = FontCursor(b, at: starts[3])
            var parts = FontCursor(b, at: starts[4]), boxes = FontCursor(b, at: starts[5] &+ (count &+ 31) / 32 &* 4), hints = FontCursor(b, at: starts[6])
            var offsets: [Int] = [], bits: [UInt8] = [], xs: [UInt8] = [], ys: [UInt8] = []
            glyf.reserveCapacity(b.count &* 3 / 2); offsets.reserveCapacity(count &+ 1); left.reserveCapacity(count)

            for g in 0..<count {
                offsets.append(glyf.count)
                let n = contours.i16(), bit = 0x80 &>> (g & 7), hasBox = b.u8(starts[5] &+ g &>> 3) & bit != 0, start = glyf.count
                if n == 0 { left.append(0); continue }
                glyf.put16(n)
                for _ in 0..<4 { glyf.put16(hasBox ? boxes.i16() : 0) }
                var hasHints = n > 0
                if n > 0 {
                    var last = -1
                    for _ in 0..<n { last &+= points.small(); glyf.put16(last) }
                    guard last < b.count else { throw .damaged }
                    var x = 0, y = 0, box = (Int.max, Int.max, Int.min, Int.min)
                    bits.removeAll(keepingCapacity: true); xs.removeAll(keepingCapacity: true); ys.removeAll(keepingCapacity: true)
                    for i in 0..<max(0, last &+ 1) {
                        let f = flags.u8(), (dx, dy) = Self.step(f & 127, &glyphs)
                        x &+= dx; y &+= dy
                        box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
                        let overlaps = i == 0 && hasOverlaps && b.u8(starts[7] &+ g &>> 3) & bit != 0
                        bits.put8((f < 128 ? 1 : 0) | Self.put(dx, &xs) &<< 1 | Self.put(dy, &ys) &<< 2 | (overlaps ? 0x40 : 0))
                    }
                    if !hasBox, last >= 0 { for (i, v) in [box.0, box.1, box.2, box.3].enumerated() { glyf.set16(v, at: start &+ 2 &+ i &* 2) } }
                } else {
                    let first = parts.at
                    var more = 0x20
                    while more & 0x20 != 0, !parts.isPastEnd {
                        more = parts.u16()
                        parts.at &+= 2 &+ (more & 1 != 0 ? 4 : 2) &+ (more & 8 != 0 ? 2 : more & 0x40 != 0 ? 4 : more & 0x80 != 0 ? 8 : 0)
                        hasHints = hasHints || more & 0x100 != 0
                    }
                    glyf.append(b, first..<parts.at)
                }
                if hasHints {
                    let size = glyphs.small()
                    glyf.put16(size); glyf.append(b, hints.at..<hints.at &+ size)
                    hints.at &+= size
                }
                if n > 0 { glyf += bits; glyf += xs; glyf += ys }
                glyf.pad(to: 4)
                left.append(Int16(truncatingIfNeeded: Int(glyf[start &+ 2]) &<< 8 | Int(glyf[start &+ 3])))
            }
            guard !contours.isPastEnd, !points.isPastEnd, !flags.isPastEnd, !glyphs.isPastEnd, !parts.isPastEnd, !boxes.isPastEnd, !hints.isPastEnd else { throw .damaged }
            offsets.append(glyf.count)
            isLong = b.u16(6) != 0 || glyf.count > 0x1FFFE
            for o in offsets { if isLong { loca.put32(o) } else { loca.put16(o &>> 1) } }
        }

        /// Adds a step in one direction, and returns its flags: 1 for one byte, and 8 for up or the same place.
        private static func put(_ v: Int, _ out: inout [UInt8]) -> Int {
            if v == 0 { return 8 }
            if v.magnitude < 256 { out.put8(abs(v)); return v > 0 ? 9 : 1 }
            out.put16(v)
            return 0
        }

        /// How far it is from one point to the next.
        private static func step(_ f: Int, _ c: inout FontCursor) -> (Int, Int) {
            let a = c.u8()
            func x(_ v: Int) -> Int { f & 1 == 0 ? -v : v }
            func y(_ v: Int) -> Int { f & 2 == 0 ? -v : v }
            switch f {
            case ..<10: return (0, x((f & 14) &<< 7 &+ a))
            case ..<20: return (x(((f &- 10) & 14) &<< 7 &+ a), 0)
            case ..<84: return (x(1 &+ (f &- 20) & 0x30 &+ a &>> 4), y(1 &+ ((f &- 20) & 12) &<< 2 &+ a & 15))
            case ..<120: return (x(1 &+ (f &- 84) / 12 &* 256 &+ a), y(1 &+ (f &- 84) % 12 / 4 &* 256 &+ c.u8()))
            case ..<124: let b = c.u8(); return (x(a &<< 4 | b &>> 4), y((b & 15) &<< 8 | c.u8()))
            default: let b = c.u8(); return (x(a &<< 8 | b), y(c.u16()))
            }
        }
    }
}

extension FontCursor {
    /// A number in as many bytes as it needs, seven bits in each.
    @_lifetime(self: copy self)
    fileprivate mutating func long() throws(FontError) -> Int {
        var v = 0
        for _ in 0..<5 { let x = u8(); v = v &<< 7 | x & 127; if x < 128 { return v } }
        throw .damaged
    }
    /// A number that takes one byte if it is below 253, and up to three otherwise.
    @_lifetime(self: copy self)
    fileprivate mutating func small() -> Int {
        let v = u8()
        return v == 253 ? u16() : v == 254 ? u8() &+ 506 : v == 255 ? u8() &+ 253 : v
    }
}

/// Bytes that can't be unpacked are a mistake in the font.
@inline(__always) func unpacking(_ body: () throws(CodecError) -> [UInt8]) throws(FontError) -> [UInt8] {
    do { return try body() } catch { throw .decompressionFailed }
}
