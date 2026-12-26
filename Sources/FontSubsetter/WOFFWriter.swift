// FontSubsetter/WOFFWriter.swift

import ByteCodecs
import FontCore
import FontParser

extension FontFile {
    /// Packs a font for the web in the older way, as WOFF. It gets larger than with `woff2`, but everything knows it.
    public static func woff(_ data: [UInt8]) throws(FontError) -> [UInt8] {
        let face = try FontFace(data: data)
        // Offsets and sums are those of the file that comes out again. Signatures don't hold for it.
        let file = write(face.version, face.tables.filter { $0.tag != Tag(ascii: "DSIG") }.map { ($0.tag, face.data[$0.range]) }), f = FontBytes(file.span.bytes), count = f.u16(4)
        var directory: [UInt8] = [], all: [UInt8] = []
        for i in 0..<count {
            let r = 12 &+ i &* 16, size = f.u32(r &+ 12), table = Array(file[f.u32(r &+ 8)..<f.u32(r &+ 8) &+ size]), packed = Deflate.zlib(table), isSmaller = packed.count < size
            for v in [f.u32(r), 44 &+ count &* 20 &+ all.count, isSmaller ? packed.count : size, size, f.u32(r &+ 4)] { directory.put32(v) }
            all += isSmaller ? packed : table
            all.pad(to: 4)
        }
        var out: [UInt8] = []
        out.put32(Int(Tag(ascii: "wOFF").rawValue)); out.put32(Int(face.version)); out.put32(44 &+ directory.count &+ all.count)
        // How large the file was, without a version of its own, a description and private data.
        out.put16(count); out.put16(0); out.put32(file.count)
        for _ in 0..<6 { out.put32(0) }
        return out + directory + all
    }

    /// Packs a font for the web, as WOFF 2. Any font that can be opened will do; of a collection the first is taken.
    public static func woff2(_ data: [UInt8]) throws(FontError) -> [UInt8] {
        let face = try FontFace(data: data), b = face.bytes
        // `loca` has to come right after `glyf`. Signatures don't hold for the new file.
        var tags = face.tables.map { $0.tag }.filter { $0 != Tag(ascii: "DSIG") && $0 != .loca || $0 == .loca && !face.hasTable(.glyf) }
        let outlines = face.range(of: .loca).flatMap { l in face.range(of: .glyf).map { PackedOutlines(b, glyf: $0, loca: l.lowerBound, count: face.glyphCount, isLong: b.u16(face.offset(of: .head, atLeast: 54) &+ 50) != 0) } }
        if let i = tags.firstIndex(of: .glyf), face.hasTable(.loca) { tags.insert(.loca, at: i &+ 1) }

        var directory: [UInt8] = [], all: [UInt8] = [], size = 12 &+ tags.count &* 16
        for tag in tags {
            var table = Array(face.data[face.range(of: tag) ?? 0..<0]), packed: [UInt8]?
            size &+= (table.count &+ 3) & ~3
            let count = table.count
            switch tag {
            case .glyf: packed = outlines?.bytes
            case .loca: packed = outlines.map { _ in [] }
            case .hmtx: packed = outlines.flatMap { $0.metrics(b, face.range(of: .hmtx)!, long: b.u16(face.offset(of: .hhea, atLeast: 36) &+ 34)) }
            // Says that the file was packed without a loss.
            case .head where table.count > 17: table[16] |= 8
            default: break
            }
            var number = 63
            for i in 0..<63 where WOFF.known[i] == tag { number = i }
            // Outlines that aren't packed in their own way need to say so; everything else that is.
            directory.put8(number | (packed == nil ? (tag == .glyf || tag == .loca ? 0xC0 : 0) : tag == .hmtx ? 0x40 : 0))
            if number == 63 { directory.put32(Int(tag.rawValue)) }
            directory.putLong(count)
            if let packed { directory.putLong(packed.count) }
            all += packed ?? table
        }
        let text = Brotli.compress(all)
        var out: [UInt8] = []
        out.reserveCapacity(48 &+ directory.count &+ text.count &+ 3)
        out.put32(Int(Tag(ascii: "wOF2").rawValue)); out.put32(Int(face.version))
        out.put32((48 &+ directory.count &+ text.count &+ 3) & ~3)
        out.put16(tags.count); out.put16(0); out.put32(size); out.put32(text.count); out.put32(0)
        for _ in 0..<5 { out.put32(0) }
        out += directory; out += text
        out.pad(to: 4)
        return out
    }
}

/// `glyf` and `loca` as streams of similar things.
private struct PackedOutlines {
    var bytes: [UInt8] = []
    /// The left edge of each glyph.
    private var left: [Int] = []

    init(_ b: borrowing FontBytes, glyf: Range<Int>, loca: Int, count: Int, isLong: Bool) {
        var contours: [UInt8] = [], points: [UInt8] = [], flags: [UInt8] = [], glyphs: [UInt8] = [], parts: [UInt8] = [], boxes: [UInt8] = [], hints: [UInt8] = []
        var hasBox = [UInt8](repeating: 0, count: (count &+ 31) / 32 &* 4), overlaps = [UInt8](repeating: 0, count: (count &+ 7) / 8), anyOverlap = false
        var bits: [UInt8] = []
        left.reserveCapacity(count)
        func start(_ g: Int) -> Int { glyf.lowerBound &+ (isLong ? b.u32(loca &+ g &* 4) : b.u16(loca &+ g &* 2) &* 2) }
        for g in 0..<count {
            let at = start(g), end = min(start(g &+ 1), glyf.upperBound), n = at &+ 10 <= end ? b.i16(at) : 0
            contours.put16(n)
            if n == 0 { left.append(0); continue }
            left.append(b.i16(at &+ 2))
            func keepBox() { hasBox[g &>> 3] |= 0x80 &>> UInt8(g & 7); boxes.append(b, at &+ 2..<at &+ 10) }
            var p = at &+ 10
            if n < 0 {
                keepBox()
                var more = 0x20, hasHints = false
                while more & 0x20 != 0, p &+ 4 <= end {
                    more = b.u16(p)
                    p &+= 4 &+ (more & 1 != 0 ? 4 : 2) &+ (more & 8 != 0 ? 2 : more & 0x40 != 0 ? 4 : more & 0x80 != 0 ? 8 : 0)
                    hasHints = hasHints || more & 0x100 != 0
                }
                parts.append(b, at &+ 10..<p)
                if hasHints { let size = max(0, min(b.u16(p), end &- p &- 2)); glyphs.putSmall(size); hints.append(b, p &+ 2..<p &+ 2 &+ size) }
                continue
            }
            var last = -1
            for i in 0..<n { let e = b.u16(p &+ i &* 2); points.putSmall(max(0, e &- last)); last = max(last, e) }
            p &+= n &* 2
            let size = max(0, min(b.u16(p), end &- p &- 2)), code = p &+ 2..<p &+ 2 &+ size
            p = code.upperBound
            bits.removeAll(keepingCapacity: true)
            while bits.count <= last {
                let f = p < end ? UInt8(b.u8(p)) : 0x30
                p &+= 1
                bits.append(f)
                if f & 8 != 0 { for _ in 0..<b.u8(p) where bits.count <= last { bits.append(f) }; p &+= 1 }
            }
            if let f = bits.first, f & 0x40 != 0 { overlaps[g &>> 3] |= 0x80 &>> UInt8(g & 7); anyOverlap = true }
            var atX = p, atY = p, x = 0, y = 0, box = (Int.max, Int.max, Int.min, Int.min)
            for f in bits { atY &+= f & 2 != 0 ? 1 : f & 16 != 0 ? 0 : 2 }
            func step(_ p: inout Int, _ f: UInt8, _ short: UInt8, _ same: UInt8) -> Int {
                if f & short != 0 { p &+= 1; let v = b.u8(p &- 1); return f & same != 0 ? v : -v }
                if f & same != 0 { return 0 }
                p &+= 2
                return b.i16(p &- 2)
            }
            for f in bits {
                let dx = step(&atX, f, 2, 16), dy = step(&atY, f, 4, 32)
                x &+= dx; y &+= dy
                box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
                Self.put(dx, dy, isOn: f & 1 != 0, &flags, &glyphs)
            }
            if box != (b.i16(at &+ 2), b.i16(at &+ 4), b.i16(at &+ 6), b.i16(at &+ 8)) { keepBox() }
            glyphs.putSmall(size); hints.append(b, code)
        }
        bytes.put16(0); bytes.put16(anyOverlap ? 1 : 0); bytes.put16(count); bytes.put16(isLong ? 1 : 0)
        for n in [contours.count, points.count, flags.count, glyphs.count, parts.count, hasBox.count &+ boxes.count, hints.count] { bytes.put32(n) }
        for s in [contours, points, flags, glyphs, parts, hasBox, boxes, hints] { bytes += s }
        if anyOverlap { bytes += overlaps }
    }

    /// One step between points: a flag for its size and direction, and up to four bytes.
    private static func put(_ dx: Int, _ dy: Int, isOn: Bool, _ flags: inout [UInt8], _ out: inout [UInt8]) {
        let x = abs(dx), y = abs(dy), on = isOn ? 0 : 128, sx = dx < 0 ? 0 : 1, sy = dy < 0 ? 0 : 1, signs = sx &+ 2 &* sy
        if dx == 0, y < 1280 { flags.put8(on &+ (y &>> 8) &<< 1 &+ sy); out.put8(y & 255) }
        else if dy == 0, x < 1280 { flags.put8(on &+ 10 &+ (x &>> 8) &<< 1 &+ sx); out.put8(x & 255) }
        else if x < 65, y < 65, x > 0, y > 0 { flags.put8(on &+ 20 &+ (x &- 1) & 0x30 &+ ((y &- 1) & 0x30) &>> 2 &+ signs); out.put8(((x &- 1) & 15) &<< 4 | (y &- 1) & 15) }
        else if x < 769, y < 769, x > 0, y > 0 { flags.put8(on &+ 84 &+ 12 &* ((x &- 1) &>> 8) &+ ((y &- 1) &>> 8) &<< 2 &+ signs); out.put8((x &- 1) & 255); out.put8((y &- 1) & 255) }
        else if x < 4096, y < 4096 { flags.put8(on &+ 120 &+ signs); out.put8(x &>> 4); out.put8((x & 15) &<< 4 | y &>> 8); out.put8(y & 255) }
        else { flags.put8(on &+ 124 &+ signs); out.put16(x); out.put16(y) }
    }

    /// `hmtx` without the bearings that are the same as the left edges of glyphs, if there are any.
    func metrics(_ b: borrowing FontBytes, _ r: Range<Int>, long: Int) -> [UInt8]? {
        guard long > 0, long <= left.count, r.count >= long &* 4 &+ (left.count &- long) &* 2 else { return nil }
        func bearing(_ g: Int) -> Int { b.i16(r.lowerBound &+ (g < long ? g &* 4 &+ 2 : long &* 2 &+ g &* 2)) }
        let first = (0..<long).allSatisfy { bearing($0) == left[$0] }, rest = (long..<left.count).allSatisfy { bearing($0) == left[$0] }
        if !first, !rest || long == left.count { return nil }
        var out: [UInt8] = []
        out.put8((first ? 1 : 0) | (rest ? 2 : 0))
        for g in 0..<long { out.append(b, r.lowerBound &+ g &* 4..<r.lowerBound &+ g &* 4 &+ 2) }
        if !first { for g in 0..<long { out.put16(bearing(g)) } }
        if !rest { for g in long..<left.count { out.put16(bearing(g)) } }
        return out
    }
}

extension [UInt8] {
    /// In as many bytes as it needs, seven bits in each.
    fileprivate mutating func putLong(_ v: Int) {
        var shift = 28
        while shift > 0, v &>> shift == 0 { shift &-= 7 }
        while shift >= 0 { put8(v &>> shift & 127 | (shift > 0 ? 128 : 0)); shift &-= 7 }
    }
    /// One byte below 253, and up to three otherwise.
    fileprivate mutating func putSmall(_ v: Int) {
        if v < 253 { put8(v) } else if v < 506 { put8(255); put8(v &- 253) } else if v < 762 { put8(254); put8(v &- 506) } else { put8(253); put16(v) }
    }
}
