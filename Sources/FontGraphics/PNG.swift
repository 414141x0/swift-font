// FontGraphics/PNG.swift
// Reads PNG pictures of every kind, and writes simple ones.

import FontCore
import FontParser

public enum PNG {
    /// Largest width or height we are willing to read.
    private static let limit = 1 << 14

    public static func decode(_ data: Span<UInt8>) throws(FontError) -> Bitmap {
        let b = FontBytes(data.bytes)
        guard data.count > 57, b.u32(0) == 0x8950_4E47, b.u32(4) == 0x0D0A_1A0A, b.u32(12) == 0x4948_4452 else { throw .decompressionFailed }
        let width = b.u32(16), height = b.u32(20), depth = b.u8(24), kind = b.u8(25), isInterlaced = b.u8(28) == 1
        guard 1...limit ~= width, 1...limit ~= height, b.u8(26) == 0, b.u8(27) == 0 else { throw .decompressionFailed }
        let channels: Int
        switch (kind, depth) {
        case (0, 1), (0, 2), (0, 4), (0, 8), (0, 16), (3, 1), (3, 2), (3, 4), (3, 8): channels = 1
        case (2, 8), (2, 16): channels = 3
        case (4, 8), (4, 16): channels = 2
        case (6, 8), (6, 16): channels = 4
        default: throw .decompressionFailed
        }

        var packed: [UInt8] = [], palette: [SIMD4<UInt8>] = [], transparent = SIMD3<Int>(repeating: -1), at = 8
        while at &+ 12 <= data.count {
            let n = b.u32(at), body = at &+ 8
            guard n <= data.count &- body &- 4 else { break }
            switch b.u32(at &+ 4) {
            case 0x504C_5445: // PLTE
                for i in 0..<min(n / 3, 256) { palette.append(SIMD4(data[body &+ i &* 3], data[body &+ i &* 3 &+ 1], data[body &+ i &* 3 &+ 2], 255)) }
            case 0x7452_4E53: // tRNS
                if kind == 3 { for i in 0..<min(n, palette.count) { palette[i].w = data[body &+ i] } }
                else if kind == 0, n >= 2 { transparent = SIMD3(repeating: b.u16(body)) }
                else if kind == 2, n >= 6 { transparent = SIMD3(b.u16(body), b.u16(body &+ 2), b.u16(body &+ 4)) }
            case 0x4944_4154: // IDAT
                for i in body..<body &+ n { packed.append(data[i]) }
            case 0x4945_4E44: at = data.count // IEND
            default: break
            }
            at = at >= data.count ? at : body &+ n &+ 4
        }

        let bits = channels &* depth, bytesPerPixel = max(1, bits / 8)
        // Interlaced pictures are seven small ones that fill in each other's gaps.
        let passes: [(x: Int, y: Int, dx: Int, dy: Int)] = isInterlaced
            ? [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)] : [(0, 0, 1, 1)]
        var total = 0
        for p in passes {
            let w = (width &- p.x &+ p.dx &- 1) / p.dx, h = (height &- p.y &+ p.dy &- 1) / p.dy
            if w > 0, h > 0 { total &+= ((w &* bits &+ 7) / 8 &+ 1) &* h }
        }
        var raw = try Inflate.zlib(packed.span, expecting: total)
        guard raw.count >= total else { throw .decompressionFailed }

        var out = [UInt8](repeating: 0, count: width &* height &* 4)
        var start = 0
        for p in passes {
            let w = (width &- p.x &+ p.dx &- 1) / p.dx, h = (height &- p.y &+ p.dy &- 1) / p.dy
            guard w > 0, h > 0 else { continue }
            let stride = (w &* bits &+ 7) / 8
            for y in 0..<h {
                let row = start &+ 1
                unfilter(&raw, row: row, stride: stride, above: y == 0 ? nil : row &- stride &- 1, bytesPerPixel: bytesPerPixel, raw[start])
                for x in 0..<w {
                    var c: SIMD4<UInt8>
                    if depth == 8 {
                        let i = row &+ x &* channels
                        switch kind {
                        case 6: c = SIMD4(raw[i], raw[i &+ 1], raw[i &+ 2], raw[i &+ 3])
                        case 2:
                            c = SIMD4(raw[i], raw[i &+ 1], raw[i &+ 2], 255)
                            if transparent.x >= 0, SIMD3(Int(c.x), Int(c.y), Int(c.z)) == transparent { c.w = 0 }
                        case 3: c = Int(raw[i]) < palette.count ? palette[Int(raw[i])] : SIMD4(0, 0, 0, 255)
                        case 4: c = SIMD4(raw[i], raw[i], raw[i], raw[i &+ 1])
                        default: c = SIMD4(raw[i], raw[i], raw[i], Int(raw[i]) == transparent.x ? 0 : 255)
                        }
                    } else if depth == 16 {
                        let i = row &+ x &* channels &* 2
                        func word(_ k: Int) -> Int { Int(raw[i &+ k &* 2]) &<< 8 | Int(raw[i &+ k &* 2 &+ 1]) }
                        let gray = channels < 3
                        c = SIMD4(raw[i], raw[gray ? i : i &+ 2], raw[gray ? i : i &+ 4], 255)
                        if channels & 1 == 0 { c.w = raw[i &+ (channels &- 1) &* 2] }
                        else if transparent.x >= 0, word(0) == transparent.x, gray || word(1) == transparent.y && word(2) == transparent.z { c.w = 0 }
                    } else {
                        let bit = x &* depth, v = Int(raw[row &+ bit / 8]) &>> (8 &- depth &- bit % 8) & (1 &<< depth &- 1)
                        if kind == 3 { c = v < palette.count ? palette[v] : SIMD4(0, 0, 0, 255) }
                        else { let g = UInt8(v &* 255 / (1 &<< depth &- 1)); c = SIMD4(g, g, g, v == transparent.x ? 0 : 255) }
                    }
                    let o = ((p.y &+ y &* p.dy) &* width &+ p.x &+ x &* p.dx) &* 4
                    if c.w == 255 { out[o] = c.x; out[o &+ 1] = c.y; out[o &+ 2] = c.z }
                    else {
                        func times(_ v: UInt8) -> UInt8 { UInt8((Int(v) &* Int(c.w) &+ 127) / 255) }
                        out[o] = times(c.x); out[o &+ 1] = times(c.y); out[o &+ 2] = times(c.z)
                    }
                    out[o &+ 3] = c.w
                }
                start = row &+ stride
            }
        }
        return Bitmap(width: width, height: height, pixels: out)
    }

    private static func unfilter(_ raw: inout [UInt8], row: Int, stride: Int, above: Int?, bytesPerPixel n: Int, _ filter: UInt8) {
        var s = raw.mutableSpan
        switch filter {
        case 1: for i in row &+ n..<max(row &+ n, row &+ stride) { s[i] &+= s[i &- n] }
        case 2: if let above { for i in 0..<stride { s[row &+ i] &+= s[above &+ i] } }
        case 3:
            for i in 0..<stride {
                let a = i >= n ? Int(s[row &+ i &- n]) : 0, b = above.map { Int(s[$0 &+ i]) } ?? 0
                s[row &+ i] &+= UInt8((a &+ b) / 2)
            }
        case 4:
            for i in 0..<stride {
                let a = i >= n ? Int(s[row &+ i &- n]) : 0, b = above.map { Int(s[$0 &+ i]) } ?? 0
                var c = 0
                if i >= n, let above { c = Int(s[above &+ i &- n]) }
                // Whichever of the three is closest to where a straight line through them would go.
                let pa = abs(b &- c), pb = abs(a &- c), pc = abs(a &+ b &- 2 &* c)
                s[row &+ i] &+= UInt8(pa <= pb && pa <= pc ? a : pb <= pc ? b : c)
            }
        default: break
        }
    }

    /// Writes a picture without compressing it.
    public static func encode(_ image: Bitmap) -> [UInt8] {
        var raw: [UInt8] = []
        raw.reserveCapacity((image.width &* 4 &+ 1) &* image.height)
        for y in 0..<image.height {
            raw.append(0)
            for x in 0..<image.width {
                let i = (y &* image.width &+ x) &* 4, a = Int(image.pixels[i &+ 3])
                for k in 0..<3 { raw.append(a == 0 ? 0 : UInt8(min(255, (Int(image.pixels[i &+ k]) &* 255 &+ a / 2) / a))) }
                raw.append(UInt8(a))
            }
        }
        var z: [UInt8] = [0x78, 0x01], at = 0
        repeat {
            let n = min(65535, raw.count &- at)
            z += [at &+ n == raw.count ? 1 : 0, UInt8(n & 255), UInt8(n &>> 8), UInt8(~n & 255), UInt8(~n &>> 8 & 255)]
            z += raw[at..<at &+ n]
            at &+= n
        } while at < raw.count
        var s1: UInt32 = 1, s2: UInt32 = 0
        for v in raw { s1 = (s1 &+ UInt32(v)) % 65521; s2 = (s2 &+ s1) % 65521 }
        z += bytes(s2 &<< 16 | s1)

        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func chunk(_ tag: UInt32, _ body: [UInt8]) {
            let checked = bytes(tag) + body
            var crc: UInt32 = 0xFFFF_FFFF
            for v in checked {
                crc ^= UInt32(v)
                for _ in 0..<8 { crc = crc &>> 1 ^ (crc & 1 == 0 ? 0 : 0xEDB8_8320) }
            }
            out += bytes(UInt32(body.count)) + checked + bytes(~crc)
        }
        chunk(0x4948_4452, bytes(UInt32(image.width)) + bytes(UInt32(image.height)) + [8, 6, 0, 0, 0])
        chunk(0x4944_4154, z)
        chunk(0x4945_4E44, [])
        return out
    }
    private static func bytes(_ v: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v &>> $0) } }
}
