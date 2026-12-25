// FontGraphics/TIFF.swift
// Reads the first picture of a TIFF file: gray, palette, RGB or CMYK, in strips or tiles.

import FontCore
import FontParser

public enum TIFF {
    public static func decode(_ data: Span<UInt8>) throws(FontError) -> Bitmap {
        let b = FontBytes(data.bytes), isLittle = b.u16(0) == 0x4949
        guard data.count > 16, isLittle || b.u16(0) == 0x4D4D else { throw .decompressionFailed }
        func u16(_ at: Int) -> Int { let v = b.u16(at); return isLittle ? (v & 255) &<< 8 | v &>> 8 : v }
        func u32(_ at: Int) -> Int { isLittle ? u16(at) | u16(at &+ 2) &<< 16 : b.u32(at) }
        guard u16(2) == 42 else { throw .decompressionFailed }
        let directory = u32(4), count = b.fit(u16(directory), directory &+ 2, 12)
        /// All numbers of a field.
        func values(_ tag: Int) -> [Int] {
            for i in 0..<count {
                let at = directory &+ 2 &+ i &* 12
                guard u16(at) == tag else { continue }
                let kind = u16(at &+ 2), n = u32(at &+ 4), size = kind == 3 ? 2 : kind == 4 ? 4 : 1
                guard kind == 1 || kind == 3 || kind == 4 || kind == 7 else { return [] }
                let from = n &* size <= 4 ? at &+ 8 : u32(at &+ 8)
                return (0..<b.fit(n, from, size)).map { k in size == 2 ? u16(from &+ k &* 2) : size == 4 ? u32(from &+ k &* 4) : b.u8(from &+ k) }
            }
            return []
        }
        func value(_ tag: Int, _ other: Int) -> Int { values(tag).first ?? other }

        let width = value(256, 0), height = value(257, 0), depth = value(258, 1), channels = value(277, 1)
        let compression = value(259, 1), kind = value(262, 1), isPlanar = value(284, 1) == 2 && channels > 1, predictor = value(317, 1)
        guard 1...16384 ~= width, 1...16384 ~= height, 1...8 ~= channels, [1, 2, 4, 8, 16].contains(depth), depth >= 8 || channels == 1,
              values(258).allSatisfy({ $0 == depth }) else { throw .decompressionFailed }
        let colors: Int
        switch kind {
        case 0, 1, 3: colors = 1
        case 2: colors = 3
        case 5: colors = 4
        default: throw .decompressionFailed
        }
        guard channels >= colors else { throw .decompressionFailed }
        let extra = channels > colors ? value(338, 0) : 0, palette = kind == 3 ? values(320) : []
        guard kind != 3 || palette.count >= 3 &<< depth else { throw .decompressionFailed }

        // Strips are tiles as wide as the picture.
        let isTiled = !values(324).isEmpty
        let tw = isTiled ? value(322, 0) : width, th = isTiled ? value(323, 0) : min(max(value(278, height), 1), height)
        let offsets = values(isTiled ? 324 : 273), sizes = values(isTiled ? 325 : 279)
        guard 1...32768 ~= tw, 1...32768 ~= th else { throw .decompressionFailed }
        let across = (width &+ tw &- 1) / tw, down = (height &+ th &- 1) / th, layers = isPlanar ? channels : 1
        guard offsets.count >= across &* down &* layers else { throw .decompressionFailed }
        let inside = isPlanar ? 1 : channels, stride = (tw &* inside &* depth &+ 7) / 8
        // LZW, the best of them at it, makes at most some 1,400 bytes of one; Deflate 1,032.
        guard width &* height &* channels &* depth / 8 / 2048 <= data.count else { throw .decompressionFailed }

        var samples = [UInt8](repeating: 0, count: width &* height &* channels)
        for layer in 0..<layers {
            for ty in 0..<down {
                for tx in 0..<across {
                    let i = (layer &* down &+ ty) &* across &+ tx, from = offsets[i]
                    let size = i < sizes.count ? sizes[i] : data.count &- from
                    guard from >= 0, size >= 0, from <= data.count, size <= data.count &- from else { throw .decompressionFailed }
                    let rows = isTiled ? th : min(th, height &- ty &* th), body = data.extracting(from..<from &+ size)
                    var raw: [UInt8]
                    switch compression {
                    case 1: raw = [UInt8](capacity: size) { out in for k in 0..<size { out.append(body[k]) } }
                    case 5: raw = unlzw(body, count: stride &* rows)
                    case 8, 32946: raw = try Inflate.zlib(body, expecting: stride &* rows)
                    case 32773: raw = unpack(body, count: stride &* rows)
                    default: throw .decompressionFailed
                    }
                    guard raw.count >= stride &* rows else { throw .decompressionFailed }
                    if predictor == 2 {
                        for y in 0..<rows {
                            let row = y &* stride
                            if depth == 8 { for x in inside..<max(inside, tw &* inside) { raw[row &+ x] &+= raw[row &+ x &- inside] } }
                            else if depth == 16 {
                                let high = isLittle ? 1 : 0
                                for x in inside..<max(inside, tw &* inside) {
                                    let a = row &+ x &* 2, p = a &- inside &* 2
                                    let v = (Int(raw[a &+ high]) &+ Int(raw[p &+ high])) &<< 8 &+ Int(raw[a &+ 1 &- high]) &+ Int(raw[p &+ 1 &- high])
                                    raw[a &+ high] = UInt8(truncatingIfNeeded: v &>> 8); raw[a &+ 1 &- high] = UInt8(truncatingIfNeeded: v)
                                }
                            }
                        }
                    } else if predictor != 1 { throw .decompressionFailed }
                    for y in 0..<min(rows, height &- ty &* th) {
                        let row = y &* stride
                        for x in 0..<min(tw, width &- tx &* tw) {
                            let o = ((ty &* th &+ y) &* width &+ tx &* tw &+ x) &* channels &+ layer
                            for c in 0..<inside {
                                let k = x &* inside &+ c
                                samples[o &+ c] = switch depth {
                                case 8: raw[row &+ k]
                                case 16: raw[row &+ k &* 2 &+ (isLittle ? 1 : 0)]
                                default: UInt8(Int(raw[row &+ k &* depth / 8]) &>> (8 &- depth &- k &* depth % 8) & (1 &<< depth &- 1))
                                }
                            }
                        }
                    }
                }
            }
        }

        let most = depth < 8 ? 1 &<< depth &- 1 : 255
        var out: [UInt8] = []
        out.reserveCapacity(width &* height &* 4)
        do {
            let s = samples.span
            for i in 0..<width &* height {
                let at = i &* channels
                var c: SIMD3<Int>
                switch kind {
                case 2: c = SIMD3(Int(s[at]), Int(s[at &+ 1]), Int(s[at &+ 2]))
                case 3: let v = Int(s[at]), n = 1 &<< depth; c = SIMD3(palette[v] &>> 8, palette[n &+ v] &>> 8, palette[2 &* n &+ v] &>> 8)
                case 5:
                    let k = 255 &- Int(s[at &+ 3])
                    c = SIMD3(((255 &- Int(s[at])) &* k &+ 127) / 255, ((255 &- Int(s[at &+ 1])) &* k &+ 127) / 255, ((255 &- Int(s[at &+ 2])) &* k &+ 127) / 255)
                default: let v = Int(s[at]) &* 255 / most; c = SIMD3(repeating: kind == 0 ? 255 &- v : v)
                }
                // 1 for colours that have been multiplied by the opacity, 2 for those that haven't.
                let a = extra == 1 || extra == 2 ? Int(s[at &+ colors]) : 255
                for k in 0..<3 { out.append(UInt8(extra == 2 ? (c[k] &* a &+ 127) / 255 : min(c[k], a))) }
                out.append(UInt8(a))
            }
        }
        return Bitmap(width: width, height: height, pixels: out)
    }

    /// Runs of bytes, after a count each.
    private static func unpack(_ data: Span<UInt8>, count: Int) -> [UInt8] {
        var out: [UInt8] = [], at = 0
        while at < data.count, out.count < count {
            let n = Int(Int8(bitPattern: data[at]))
            at &+= 1
            if n >= 0 { for i in at..<min(at &+ n &+ 1, data.count) { out.append(data[i]) }; at &+= n &+ 1 }
            else if n != -128, at < data.count { for _ in 0..<1 &- n { out.append(data[at]) }; at &+= 1 }
        }
        return out
    }

    /// Codes for strings seen before, from 9 to 12 bits long.
    private static func unlzw(_ data: Span<UInt8>, count: Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(count)
        // Where each string was written last, which is where it can be copied from.
        var starts = [Int32](repeating: 0, count: 4097), lengths = [Int32](repeating: 0, count: 4097)
        var next = 258, size = 9, bits: UInt32 = 0, have = 0, at = 0, last = (start: 0, length: 0)
        while out.count < count {
            while have < size, at < data.count { bits = bits &<< 8 | UInt32(data[at]); at &+= 1; have &+= 8 }
            guard have >= size else { break }
            let code = Int(bits &>> UInt32(have &- size)) & (1 &<< size &- 1)
            have &-= size
            if code == 257 { break }
            if code == 256 { next = 258; size = 9; last.length = 0; continue }
            let start = out.count
            if code < 256 { out.append(UInt8(code)) }
            else if code < next { for i in 0..<Int(lengths[code]) { out.append(out[Int(starts[code]) &+ i]) } }
            else {
                // The string this one is about to define: the last one and its own first byte.
                guard code == next, last.length > 0 else { break }
                for i in 0...last.length { out.append(out[last.start &+ i]) }
            }
            if last.length > 0, next < 4096 {
                // It is followed by the first byte of this one.
                starts[next] = Int32(truncatingIfNeeded: last.start); lengths[next] = Int32(truncatingIfNeeded: last.length &+ 1)
                next &+= 1
                // One early, as everyone does it.
                if next &+ 1 >= 1 &<< size, size < 12 { size &+= 1 }
            }
            last = (start, out.count &- start)
        }
        return out
    }
}

extension Bitmap {
    /// Reads a PNG, JPEG or TIFF picture.
    public init(decoding data: Span<UInt8>) throws(FontError) {
        guard data.count > 4 else { throw .decompressionFailed }
        switch (data[0], data[1]) {
        case (0x89, _): self = try PNG.decode(data)
        case (0xFF, 0xD8): self = try JPEG.decode(data)
        case (0x49, 0x49), (0x4D, 0x4D): self = try TIFF.decode(data)
        default: throw .decompressionFailed
        }
    }
}
