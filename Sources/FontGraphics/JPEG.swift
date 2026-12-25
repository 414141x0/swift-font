// FontGraphics/JPEG.swift
// Reads JPEG pictures, sequential and progressive, to the same pixels as the reference decoder.

import FontCore
import FontParser
import SIMDKit

public enum JPEG {
    /// Where a coefficient goes, in the order they are written.
    private static let order: InlineArray<80, UInt8> = [
        0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
        35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
        // Broken files count too far.
        63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63,
    ]

    private struct Component {
        var id = 0, h = 1, v = 1, table = 0
        /// Samples there really are, and the blocks around them, up to whole units of the picture.
        var width = 0, height = 0, across = 0, down = 0
        var blocks: [Int16] = []
        var dc = 0, ac = 0, last: Int32 = 0
    }

    /// A Huffman code.
    private struct Code {
        /// For the next nine bits: the length of the code they start with, and what it stands for. 0 for longer ones.
        var short = [UInt16](repeating: 0, count: 512)
        var values: [UInt8] = []
        /// By length: the first code that is too large, moved to 16 bits, and what to add for its place among the values.
        var limit = InlineArray<18, Int32>(repeating: 0), shift = InlineArray<17, Int32>(repeating: 0)

        init() {}
        init?(_ data: Span<UInt8>, at: Int, end: Int) {
            guard at &+ 16 <= end else { return nil }
            var code: Int32 = 0, count: Int32 = 0
            for n in 1...16 {
                let these = Int32(data[at &+ n &- 1])
                shift[n] = count &- code
                if n <= 9 {
                    for i in 0..<these where at &+ 16 &+ Int(count &+ i) < end {
                        let first = Int(code &+ i) &<< (9 &- n), v = UInt16(n) &<< 8 | UInt16(data[at &+ 16 &+ Int(count &+ i)])
                        for k in first..<first &+ 1 &<< (9 &- n) where k < 512 { short[k] = v }
                    }
                }
                code &+= these; count &+= these
                guard code <= 1 &<< Int32(n) else { return nil }
                limit[n] = code &<< Int32(16 &- n)
                code &<<= 1
            }
            limit[17] = .max
            guard count <= 256, at &+ 16 &+ Int(count) <= end else { return nil }
            values.reserveCapacity(Int(count))
            for i in 0..<Int(count) { values.append(data[at &+ 16 &+ i]) }
        }
    }

    /// The bits of a scan. After its end there are only zeros.
    private struct Bits: ~Escapable {
        let data: Span<UInt8>
        var at: Int
        var bits: UInt64 = 0
        var count = 0
        @_lifetime(copy data)
        init(_ data: Span<UInt8>, at: Int) { self.data = data; self.at = at }

        @inline(__always) @_lifetime(self: copy self)
        mutating func fill() {
            while count <= 48 {
                var v: UInt64 = 0
                if at < data.count {
                    v = UInt64(data[at])
                    if v == 0xFF {
                        if at &+ 1 < data.count, data[at &+ 1] == 0 { at &+= 2 } else { v = 0 }
                    } else { at &+= 1 }
                }
                bits |= v &<< UInt64(56 &- count)
                count &+= 8
            }
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func skip(_ n: Int) { bits &<<= UInt64(n); count &-= n }
        /// `n` bits, at most 16.
        @inline(__always) @_lifetime(self: copy self)
        mutating func take(_ n: Int) -> Int32 {
            if n == 0 { return 0 }
            if count < n { fill() }
            let v = Int32(truncatingIfNeeded: bits &>> UInt64(64 &- n))
            skip(n)
            return v
        }
        /// A number whose first bit tells its sign.
        @inline(__always) @_lifetime(self: copy self)
        mutating func number(_ n: Int) -> Int32 {
            let v = take(n)
            return n > 0 && v < 1 &<< Int32(n &- 1) ? v &- (1 &<< Int32(n)) &+ 1 : v
        }
        @inline(__always) @_lifetime(self: copy self)
        mutating func symbol(_ code: borrowing Code) -> Int {
            if count < 16 { fill() }
            let s = code.short[Int(truncatingIfNeeded: bits &>> 55)]
            if s != 0 { skip(Int(s &>> 8)); return Int(s & 0xFF) }
            let next = Int32(truncatingIfNeeded: bits &>> 48)
            var n = 10
            while n < 17, next >= code.limit[n] { n &+= 1 }
            guard n < 17 else { skip(16); return 0 }
            skip(n)
            let i = Int(next &>> Int32(16 &- n) &+ code.shift[n])
            return i >= 0 && i < code.values.count ? Int(code.values[i]) : 0
        }
        /// Goes on after the next restart marker, if there is one.
        @_lifetime(self: copy self)
        mutating func restart() {
            bits = 0; count = 0
            while at &+ 1 < data.count {
                if data[at] == 0xFF, data[at &+ 1] != 0, data[at &+ 1] != 0xFF {
                    if data[at &+ 1] & 0xF8 == 0xD0 { at &+= 2 }
                    return
                }
                at &+= 1
            }
        }
    }

    private struct Scan { var first = 0, last = 63, high = 0, low = 0, isProgressive = false, runLeft = 0 }

    public static func decode(_ data: Span<UInt8>) throws(FontError) -> Bitmap {
        let b = FontBytes(data.bytes)
        guard data.count > 4, b.u16(0) == 0xFFD8 else { throw .decompressionFailed }
        var tables = [[Int32]](repeating: [Int32](repeating: 1, count: 64), count: 4)
        var codes = [Code](repeating: Code(), count: 8)
        var parts: [Component] = [], width = 0, height = 0, interval = 0, isProgressive = false, adobe = -1, hasScan = false
        var hMax = 1, vMax = 1

        var at = 2
        while at &+ 4 <= data.count {
            guard data[at] == 0xFF else { at &+= 1; continue }
            let marker = data[at &+ 1]
            if marker == 0xFF { at &+= 1; continue }
            if marker == 0 || marker == 1 || marker & 0xF8 == 0xD0 { at &+= 2; continue }
            if marker == 0xD9 { break }
            let start = at &+ 4, end = min(at &+ 2 &+ max(2, b.u16(at &+ 2)), data.count)
            at = end
            switch marker {
            case 0xDB:
                var p = start
                while p < end {
                    let wide = b.u8(p) &>> 4 != 0, id = b.u8(p) & 3
                    p &+= 1
                    guard p &+ (wide ? 128 : 64) <= end else { break }
                    for i in 0..<64 { tables[id][Int(order[i])] = Int32(wide ? b.u16(p &+ i &* 2) : b.u8(p &+ i)) }
                    p &+= wide ? 128 : 64
                }
            case 0xC4:
                var p = start
                while p &+ 17 <= end {
                    let id = b.u8(p)
                    guard id & 0xEC == 0, let c = Code(data, at: p &+ 1, end: end) else { throw .decompressionFailed }
                    codes[(id &>> 4) &* 4 &+ (id & 3)] = c
                    p &+= 17 &+ c.values.count
                }
            case 0xC0, 0xC1, 0xC2:
                guard parts.isEmpty, b.u8(start) == 8 else { throw .decompressionFailed }
                height = b.u16(start &+ 1); width = b.u16(start &+ 3); isProgressive = marker == 0xC2
                let n = b.u8(start &+ 5)
                guard 1...16384 ~= width, 1...16384 ~= height, n == 1 || n == 3 || n == 4, start &+ 6 &+ n &* 3 <= end else { throw .decompressionFailed }
                for i in 0..<n {
                    let p = start &+ 6 &+ i &* 3
                    var c = Component()
                    c.id = b.u8(p); c.h = b.u8(p &+ 1) &>> 4; c.v = b.u8(p &+ 1) & 15; c.table = b.u8(p &+ 2) & 3
                    guard 1...4 ~= c.h, 1...4 ~= c.v else { throw .decompressionFailed }
                    // One component by itself has no units of several blocks.
                    if n == 1 { c.h = 1; c.v = 1 }
                    hMax = max(hMax, c.h); vMax = max(vMax, c.v)
                    parts.append(c)
                }
                let unitsAcross = (width &+ 8 &* hMax &- 1) / (8 &* hMax), unitsDown = (height &+ 8 &* vMax &- 1) / (8 &* vMax)
                var total = 0
                for i in parts.indices {
                    parts[i].width = (width &* parts[i].h &+ hMax &- 1) / hMax; parts[i].height = (height &* parts[i].v &+ vMax &- 1) / vMax
                    parts[i].across = unitsAcross &* parts[i].h; parts[i].down = unitsDown &* parts[i].v
                    total &+= parts[i].across &* parts[i].down
                }
                // Every block takes at least a bit. Broken files shouldn't cost memory.
                guard total <= data.count &* 8 else { throw .decompressionFailed }
                for i in parts.indices { parts[i].blocks = [Int16](repeating: 0, count: parts[i].across &* parts[i].down &* 64) }
            case 0xC3, 0xC5...0xC7, 0xC9...0xCB, 0xCD...0xCF: throw .decompressionFailed
            case 0xDD: interval = b.u16(start)
            case 0xEE: if end &- start >= 12, b.u32(start) == 0x4164_6F62 { adobe = b.u8(start &+ 11) }
            case 0xDA:
                guard !parts.isEmpty else { throw .decompressionFailed }
                let n = b.u8(start)
                guard 1...4 ~= n, start &+ 1 &+ n &* 2 &+ 3 <= end else { throw .decompressionFailed }
                var chosen: [Int] = []
                for i in 0..<n {
                    let id = b.u8(start &+ 1 &+ i &* 2), t = b.u8(start &+ 2 &+ i &* 2)
                    guard let k = parts.firstIndex(where: { $0.id == id }), !chosen.contains(k) else { throw .decompressionFailed }
                    parts[k].dc = t &>> 4 & 3; parts[k].ac = t & 3
                    chosen.append(k)
                }
                let p = start &+ 1 &+ n &* 2
                var scan = Scan()
                if isProgressive {
                    scan = Scan(first: b.u8(p), last: b.u8(p &+ 1), high: b.u8(p &+ 2) &>> 4, low: b.u8(p &+ 2) & 15, isProgressive: true)
                    guard scan.first <= scan.last, scan.last < 64, scan.low < 14, scan.first == 0 || n == 1 else { throw .decompressionFailed }
                }
                at = read(data, at: end, scan, chosen, &parts, codes, interval: interval, hMax: hMax, vMax: vMax, width: width, height: height)
                hasScan = true
            default: break
            }
        }
        guard hasScan else { throw .decompressionFailed }

        var planes: [[UInt8]] = []
        for i in parts.indices {
            planes.append(enlarged(samples(parts[i], tables[parts[i].table]), parts[i], hMax: hMax, vMax: vMax, width: width, height: height))
            parts[i].blocks = []
        }
        let isRGB = parts.count == 3 && (adobe == 0 || parts[0].id == 0x52 && parts[1].id == 0x47 && parts[2].id == 0x42)
        return Bitmap(width: width, height: height, pixels: colored(planes, count: width &* height, isRGB: isRGB, adobe: adobe))
    }

    // MARK: - Coefficients

    /// Returns where the scan ends.
    private static func read(_ data: Span<UInt8>, at: Int, _ scan: Scan, _ chosen: [Int], _ parts: inout [Component], _ codes: [Code],
                             interval: Int, hMax: Int, vMax: Int, width: Int, height: Int) -> Int {
        var bits = Bits(data, at: at), scan = scan
        for k in chosen { parts[k].last = 0 }
        func unit(_ i: Int) -> Bool { interval > 0 && i > 0 && i % interval == 0 }
        if chosen.count == 1 {
            // Only blocks that hold some of the picture.
            let k = chosen[0], dc = codes[parts[k].dc], ac = codes[4 &+ parts[k].ac], across = parts[k].across
            let w = (parts[k].width &+ 7) / 8, h = (parts[k].height &+ 7) / 8
            var blocks: [Int16] = [], last: Int32 = 0
            swap(&blocks, &parts[k].blocks)
            var m = blocks.mutableSpan
            for i in 0..<w &* h {
                if unit(i) { bits.restart(); last = 0; scan.runLeft = 0 }
                block(&bits, &m, ((i / w) &* across &+ i % w) &* 64, &scan, dc, ac, &last)
            }
            swap(&blocks, &parts[k].blocks)
        } else {
            let w = (width &+ 8 &* hMax &- 1) / (8 &* hMax), h = (height &+ 8 &* vMax &- 1) / (8 &* vMax)
            for i in 0..<w &* h {
                if unit(i) { bits.restart(); scan.runLeft = 0; for k in chosen { parts[k].last = 0 } }
                for k in chosen {
                    var last = parts[k].last
                    let across = parts[k].across, ph = parts[k].h, pv = parts[k].v, dc = parts[k].dc, ac = 4 &+ parts[k].ac
                    var m = parts[k].blocks.mutableSpan
                    for y in 0..<pv {
                        for x in 0..<ph {
                            block(&bits, &m, (((i / w) &* pv &+ y) &* across &+ (i % w) &* ph &+ x) &* 64, &scan, codes[dc], codes[ac], &last)
                        }
                    }
                    parts[k].last = last
                }
            }
        }
        // Bits may have been taken from beyond the end, but never past a marker.
        var end = bits.at
        while end &+ 1 < data.count, data[end] != 0xFF || data[end &+ 1] == 0 || data[end &+ 1] & 0xF8 == 0xD0 { end &+= 1 }
        return end
    }

    @inline(__always)
    private static func block(_ bits: inout Bits, _ out: inout MutableSpan<Int16>, _ at: Int, _ scan: inout Scan, _ dc: borrowing Code, _ ac: borrowing Code, _ last: inout Int32) {
        if !scan.isProgressive {
            last &+= bits.number(min(bits.symbol(dc), 16))
            out[at] = Int16(truncatingIfNeeded: last)
            var k = 1
            while k < 64 {
                let s = bits.symbol(ac), run = s &>> 4, size = s & 15
                if size == 0 { if run == 15 { k &+= 16; continue } else { break } }
                k &+= run
                out[at &+ Int(order[min(k, 79)])] = Int16(truncatingIfNeeded: bits.number(size))
                k &+= 1
            }
            return
        }
        let low = Int32(scan.low)
        if scan.first == 0 {
            if scan.high == 0 {
                last &+= bits.number(min(bits.symbol(dc), 16))
                out[at] = Int16(truncatingIfNeeded: last &<< low)
            } else if bits.take(1) != 0 { out[at] |= 1 &<< Int16(low) }
            return
        }
        var k = scan.first
        if scan.high == 0 {
            if scan.runLeft > 0 { scan.runLeft &-= 1; return }
            while k <= scan.last {
                let s = bits.symbol(ac), run = s &>> 4, size = s & 15
                if size == 0 {
                    if run == 15 { k &+= 16; continue }
                    scan.runLeft = 1 &<< run &- 1 &+ Int(bits.take(run))
                    break
                }
                k &+= run
                out[at &+ Int(order[min(k, 79)])] = Int16(truncatingIfNeeded: bits.number(size) &<< low)
                k &+= 1
            }
            return
        }
        // One more bit for every number that is there already, and new ones in between.
        let bit = Int16(truncatingIfNeeded: 1 &<< low)
        @inline(__always) func refine(_ i: Int, _ bits: inout Bits, _ out: inout MutableSpan<Int16>) {
            if bits.take(1) != 0, out[i] & bit == 0 { out[i] &+= out[i] >= 0 ? bit : 0 &- bit }
        }
        if scan.runLeft == 0 {
            while k <= scan.last {
                let s = bits.symbol(ac), size = s & 15
                var run = s &>> 4, new: Int16 = 0
                if size == 0 {
                    if run < 15 { scan.runLeft = 1 &<< run &+ Int(bits.take(run)); break }
                } else { new = bits.take(1) != 0 ? bit : 0 &- bit }
                while k <= scan.last {
                    let i = at &+ Int(order[k])
                    k &+= 1
                    if out[i] != 0 { refine(i, &bits, &out) }
                    else if run == 0 { if new != 0 { out[i] = new }; break }
                    else { run &-= 1 }
                }
            }
        }
        if scan.runLeft > 0 {
            while k <= scan.last {
                let i = at &+ Int(order[k])
                if out[i] != 0 { refine(i, &bits, &out) }
                k &+= 1
            }
            scan.runLeft &-= 1
        }
    }

    // MARK: - Samples

    private typealias Row = SIMD8<Int32>

    /// One pass of the inverse transform, over eight columns at once, as Loeffler, Ligtenberg and Moschytz arranged it.
    @inline(__always)
    private static func pass(_ r: inout InlineArray<8, Row>, _ shift: Int32) {
        let round = Row(repeating: 1 &<< (shift &- 1)), shifts = Row(repeating: shift)
        let z1 = (r[2] &+ r[6]) &* 4433
        let t2 = z1 &- r[6] &* 15137, t3 = z1 &+ r[2] &* 6270
        let t0 = (r[0] &+ r[4]) &<< 13, t1 = (r[0] &- r[4]) &<< 13
        let a0 = t0 &+ t3 &+ round, a3 = t0 &- t3 &+ round, a1 = t1 &+ t2 &+ round, a2 = t1 &- t2 &+ round
        let y5 = (r[7] &+ r[3] &+ r[5] &+ r[1]) &* 9633
        let y1 = (r[7] &+ r[1]) &* -7373, y2 = (r[5] &+ r[3]) &* -20995
        let y3 = (r[7] &+ r[3]) &* -16069 &+ y5, y4 = (r[5] &+ r[1]) &* -3196 &+ y5
        let b0 = r[7] &* 2446 &+ y1 &+ y3, b1 = r[5] &* 16819 &+ y2 &+ y4
        let b2 = r[3] &* 25172 &+ y2 &+ y3, b3 = r[1] &* 12299 &+ y1 &+ y4
        r[0] = (a0 &+ b3) &>> shifts; r[7] = (a0 &- b3) &>> shifts
        r[1] = (a1 &+ b2) &>> shifts; r[6] = (a1 &- b2) &>> shifts
        r[2] = (a2 &+ b1) &>> shifts; r[5] = (a2 &- b1) &>> shifts
        r[3] = (a3 &+ b0) &>> shifts; r[4] = (a3 &- b0) &>> shifts
    }

    @inline(__always)
    private static func transpose(_ r: inout InlineArray<8, Row>) {
        @inline(__always) func pairs(_ a: Row, _ b: Row) -> (Row, Row) {
            (Row(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3]), Row(a[4], b[4], a[5], b[5], a[6], b[6], a[7], b[7]))
        }
        // Three rounds of shuffling cards.
        for _ in 0..<3 {
            let (a, b) = pairs(r[0], r[4]), (c, d) = pairs(r[1], r[5]), (e, f) = pairs(r[2], r[6]), (g, h) = pairs(r[3], r[7])
            r[0] = a; r[1] = b; r[2] = c; r[3] = d; r[4] = e; r[5] = f; r[6] = g; r[7] = h
        }
    }

    /// The samples of a component, `across * 8` in a row.
    private static func samples(_ c: borrowing Component, _ table: [Int32]) -> [UInt8] {
        let stride = c.across &* 8
        var out = [UInt8](repeating: 0, count: stride &* c.down &* 8)
        var m = out.mutableSpan
        let blocks = c.blocks.span
        var scale = InlineArray<8, Row>(repeating: .zero)
        for y in 0..<8 { for x in 0..<8 { scale[y][x] = table[y &* 8 &+ x] } }
        for by in 0..<c.down {
            for bx in 0..<c.across {
                let at = (by &* c.across &+ bx) &* 64, to = by &* 8 &* stride &+ bx &* 8
                var r = InlineArray<8, Row>(repeating: .zero), others = SIMD8<Int16>()
                for y in 0..<8 {
                    var v = SIMD8<Int16>()
                    for x in 0..<8 { v[x] = blocks[at &+ y &* 8 &+ x] }
                    r[y] = Row(truncatingIfNeeded: v) &* scale[y]
                    if y == 0 { v[0] = 0 }
                    others |= v
                }
                if others == .zero {
                    // Nothing but the average.
                    let v = UInt8(truncatingIfNeeded: min(max((r[0][0] &+ 4) &>> 3 &+ 128, 0), 255))
                    for y in 0..<8 { for x in 0..<8 { m[to &+ y &* stride &+ x] = v } }
                    continue
                }
                pass(&r, 11)
                transpose(&r)
                pass(&r, 18)
                transpose(&r)
                for y in 0..<8 {
                    let v = (r[y] &+ 128).greater(.zero).lesser(Row(repeating: 255))
                    for x in 0..<8 { m[to &+ y &* stride &+ x] = UInt8(truncatingIfNeeded: v[x]) }
                }
            }
        }
        return out
    }

    /// A component in the picture's size. Half as many samples are interpolated, other shares repeated.
    private static func enlarged(_ s: [UInt8], _ c: borrowing Component, hMax: Int, vMax: Int, width: Int, height: Int) -> [UInt8] {
        let stride = c.across &* 8, sx = hMax / c.h, sy = vMax / c.v, w = c.width, h = c.height, s = s.span
        var out: [UInt8] = []
        out.reserveCapacity(width &* height)
        let isExact = hMax % c.h == 0 && vMax % c.v == 0
        if isExact, sx == 1, sy == 1 {
            for y in 0..<height { for x in 0..<width { out.append(s[y &* stride &+ x]) } }
        } else if isExact, sx == 1, sy == 2 {
            for y in 0..<height {
                let near = min(y / 2, h &- 1) &* stride, far = min(max(y / 2 &+ (y & 1 == 0 ? -1 : 1), 0), h &- 1) &* stride
                for x in 0..<width { out.append(UInt8((Int(s[near &+ x]) &* 3 &+ Int(s[far &+ x]) &+ 1 &+ (y & 1)) &>> 2)) }
            }
        } else if isExact, sx == 2, sy <= 2, w > 2 {
            var line = [Int32](repeating: 0, count: w)
            for y in 0..<height {
                let near = min(y / sy, h &- 1) &* stride
                // The row on the other side of the new one.
                let far = sy == 1 ? near : min(max(y / 2 &+ (y & 1 == 0 ? -1 : 1), 0), h &- 1) &* stride
                let scale: Int32 = sy == 1 ? 1 : 4
                if sy == 1 { for x in 0..<w { line[x] = Int32(s[near &+ x]) } }
                else { for x in 0..<w { line[x] = Int32(s[near &+ x]) &* 3 &+ Int32(s[far &+ x]) } }
                let line = line.span
                let left = sy == 1 ? Int32(1) : 8, right = sy == 1 ? Int32(2) : 7, shift: Int32 = sy == 1 ? 2 : 4
                for x in 0..<width {
                    let k = x / 2
                    let v: Int32 = if x & 1 == 0 { k == 0 ? sy == 1 ? line[0] : (line[0] &* scale &+ 8) &>> 4 : (line[k] &* 3 &+ line[k &- 1] &+ left) &>> shift }
                        else { k == w &- 1 ? sy == 1 ? line[k] : (line[k] &* scale &+ 7) &>> 4 : (line[k] &* 3 &+ line[k &+ 1] &+ right) &>> shift }
                    out.append(UInt8(truncatingIfNeeded: v))
                }
            }
        } else {
            for y in 0..<height { for x in 0..<width { out.append(s[min(y &* c.v / vMax, h &- 1) &* stride &+ min(x &* c.h / hMax, w &- 1)]) } }
        }
        return out
    }

    @inline(__always)
    private static func color(_ y: UInt8, _ u: UInt8, _ v: UInt8) -> SIMD4<UInt8> {
        let y = Int32(y), u = Int32(u) &- 128, v = Int32(v) &- 128
        let c = SIMD4(y &+ (91881 &* v &+ 32768) &>> 16, y &+ (-22554 &* u &- 46802 &* v &+ 32768) &>> 16, y &+ (116130 &* u &+ 32768) &>> 16, 255)
        return SIMD4(truncatingIfNeeded: c.greater(.zero).lesser(SIMD4(repeating: 255)))
    }

    private static func colored(_ planes: [[UInt8]], count: Int, isRGB: Bool, adobe: Int) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: count &* 4)
        var m = out.mutableSpan
        let first = planes[0]
        let a = first.span
        if planes.count == 1 {
            for i in 0..<count { let v = a[i]; m[i &* 4] = v; m[i &* 4 &+ 1] = v; m[i &* 4 &+ 2] = v }
            return out
        }
        let second = planes[1], third = planes[2]
        let b = second.span, c = third.span
        if planes.count == 3 {
            for i in 0..<count {
                let v = isRGB ? SIMD4(a[i], b[i], c[i], 255) : color(a[i], b[i], c[i])
                m[i &* 4] = v.x; m[i &* 4 &+ 1] = v.y; m[i &* 4 &+ 2] = v.z
            }
            return out
        }
        // Four inks. Adobe writes them the other way round.
        let fourth = planes[3]
        let k = fourth.span
        for i in 0..<count {
            var v = SIMD4(a[i], b[i], c[i], 255), black = Int(k[i])
            if adobe == 2 { v = SIMD4(repeating: 255) &- color(a[i], b[i], c[i]) }
            if adobe < 0 { v = SIMD4(repeating: 255) &- v; black = 255 &- black }
            for n in 0..<3 { m[i &* 4 &+ n] = UInt8((Int(v[n]) &* black &+ 127) / 255) }
        }
        return out
    }
}
