// FontParser/Inflate.swift

import FontCore

/// Deflate (RFC 1951) and the two wrappers it comes in: zlib (RFC 1950) and gzip (RFC 1952).
public enum Inflate {
    private static let lengths: InlineArray<29, UInt16> = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    package static let order: InlineArray<19, Int> = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    public static func zlib(_ input: Span<UInt8>, expecting size: Int = 0) throws(FontError) -> [UInt8] {
        let b = FontBytes(input.bytes), header = b.u16(0)
        guard input.count >= 6, header &>> 8 & 15 == 8, header % 31 == 0 else { throw .decompressionFailed }
        return try raw(input.extracting((header & 0x20 == 0 ? 2 : 6)...), expecting: size)
    }

    public static func gzip(_ input: Span<UInt8>) throws(FontError) -> [UInt8] {
        let b = FontBytes(input.bytes), flags = b.u8(3)
        var p = 10
        if flags & 4 != 0 { p &+= 2 &+ b.u8(10) &+ b.u8(11) &<< 8 }
        for bit in [8, 16] where flags & bit != 0 { while b.u8(p) != 0 { p &+= 1 }; p &+= 1 }
        if flags & 2 != 0 { p &+= 2 }
        guard b.u16(0) == 0x1F8B, p < input.count else { throw .decompressionFailed }
        return try raw(input.extracting(p...))
    }

    /// `size` is how much is expected to come out, if that is known.
    public static func raw(_ input: Span<UInt8>, expecting size: Int = 0) throws(FontError) -> [UInt8] {
        // Nothing gets more than 1032 times as large. There is always space for one more repeat.
        var out = [UInt8](repeating: 0, count: max(4096, min(size, input.count &* 1032)) &+ 280), n = 0
        var b = BitSource(input.bytes), codes = PrefixCodes(), isLast = false
        while !isLast {
            isLast = b.take(1) == 1
            switch b.take(2) {
            case 0:
                b.drop(b.count & 7)
                let count = b.take(16)
                guard b.take(16) == count ^ 0xFFFF else { throw .decompressionFailed }
                if n &+ count &+ 280 > out.count { grow(&out, count) }
                var span = out.mutableSpan, place = span.mutableBytes
                guard b.copy(count, to: &place, at: n) else { throw .decompressionFailed }
                n &+= count
                continue
            case 1:
                codes.removeAll()
                let fixed = [UInt8](repeating: 8, count: 144) + [UInt8](repeating: 9, count: 112) + [UInt8](repeating: 7, count: 24) + [UInt8](repeating: 8, count: 8)
                _ = codes.add(fixed[...]); _ = codes.add([UInt8](repeating: 5, count: 32)[...])
            case 2: try readCodes(&b, &codes)
            default: throw .decompressionFailed
            }
            while true {
                var span = out.mutableSpan, place = span.mutableBytes
                let isDone = try block(&b, codes, &place, &n)
                guard !b.isShort else { throw .decompressionFailed }
                if isDone { break }
                grow(&out, 0)
            }
        }
        out.removeLast(out.count &- n)
        return out
    }
    private static func grow(_ out: inout [UInt8], _ n: Int) { out.append(contentsOf: repeatElement(0, count: out.count &+ n)) }

    private static func readCodes(_ b: inout BitSource, _ codes: inout PrefixCodes) throws(FontError) {
        let literals = b.take(5) &+ 257, all = literals &+ b.take(5) &+ 1, count = b.take(4) &+ 4
        var lengths = [UInt8](repeating: 0, count: 19), i = 0
        for k in 0..<count { lengths[order[k]] = UInt8(b.take(3)) }
        codes.removeAll()
        guard codes.add(lengths[...]) else { throw .decompressionFailed }
        lengths = [UInt8](repeating: 0, count: all)
        while i < all {
            let s = codes.next(0, &b)
            if 0..<16 ~= s { lengths[i] = UInt8(s); i &+= 1; continue }
            guard s >= 0, s != 16 || i > 0 else { throw .decompressionFailed }
            let value = s == 16 ? lengths[i &- 1] : 0, n = s == 16 ? b.take(2) &+ 3 : s == 17 ? b.take(3) &+ 3 : b.take(7) &+ 11
            guard i &+ n <= all else { throw .decompressionFailed }
            for _ in 0..<n { lengths[i] = value; i &+= 1 }
        }
        codes.removeAll()
        guard codes.add(lengths[..<literals]), codes.add(lengths[literals...]) else { throw .decompressionFailed }
    }

    /// Returns false when `out` is full before the block ends.
    private static func block(_ b: inout BitSource, _ codes: borrowing PrefixCodes, _ out: inout MutableRawSpan, _ n: inout Int) throws(FontError) -> Bool {
        while n &+ 270 <= out.byteCount {
            b.fill()
            let s = codes.next(0, &b)
            if 0..<256 ~= s { out.storeBytes(of: UInt8(s), toByteOffset: n, as: UInt8.self); n &+= 1; continue }
            if s == 256 { return true }
            guard 257..<286 ~= s else { throw .decompressionFailed }
            let k = s &- 257, length = Int(lengths[k]) &+ b.take(k < 8 || k == 28 ? 0 : (k &- 4) &>> 2), d = codes.next(1, &b)
            guard 0..<30 ~= d else { throw .decompressionFailed }
            // Two steps for every doubling.
            let bits = max(0, d &>> 1 &- 1), distance = (d < 2 ? d : (2 | d & 1) &<< bits) &+ b.take(bits) &+ 1
            guard distance <= n else { throw .decompressionFailed }
            out.repeatBytes(length, from: distance, at: n)
            n &+= length
        }
        return false
    }
}
