// FontParser/BitmapStrikes.swift
// Glyphs stored as pictures: Apple's `sbix` and Google's `CBDT`/`CBLC`.

import FontCore

/// A glyph's picture and where it goes. All measures are in pixels of the strike.
public struct GlyphBitmap: Sendable {
    public enum Format: BitwiseCopyable, Sendable { case png, jpeg, tiff }
    public let format: Format
    /// Where the encoded picture is in the font. `FontFace.part` gets it.
    public let data: Range<Int>
    public let width: Int
    public let height: Int
    /// Left edge, to the right of the origin.
    public let left: Int
    /// Top edge, above the baseline.
    public let top: Int
    /// Pixels per em the picture was drawn for.
    public let xPPEM: Int
    public let yPPEM: Int
    /// Whether left and right have to be swapped.
    public var isMirrored = false
}

public struct BitmapStrikes: Sendable {
    private enum Source { case sbix, cbdt }
    private struct Strike: BitwiseCopyable { var at: Int; var xPPEM: Int; var yPPEM: Int; var size: Int { max(xPPEM, yPPEM) } }

    private let source: Source
    private let table: Range<Int>
    private let index: Range<Int>
    private let glyphCount: Int
    /// Smallest first.
    private let strikes: [Strike]
    /// How far below its place a picture is drawn, in em. Apple moves its emoji down so that they go with letters, but says so nowhere in the font.
    public private(set) var lowering: Float = 0

    /// `nil` if the font has no colour bitmaps.
    public init?(_ face: FontFace) {
        let b = face.bytes
        glyphCount = face.glyphCount
        var list: [Strike] = []
        if let t = face.range(of: .sbix) {
            source = .sbix; table = t; index = t
            let head = face.part(t.lowerBound..<t.lowerBound &+ 8)
            let offsets = face.part(t.lowerBound &+ 8..<t.lowerBound &+ 8 &+ min(FontBytes(head.span.bytes).u32(4), max(0, t.count &- 8) / 4) &* 4)
            for i in 0..<offsets.count / 4 {
                let offset = FontBytes(offsets.span.bytes).u32(i &* 4), at = t.lowerBound &+ offset
                guard offset != 0, at &+ 4 <= t.upperBound else { continue }
                let start = face.part(at..<at &+ 4), size = FontBytes(start.span.bytes).u16(0)
                if size != 0 { list.append(Strike(at: at, xPPEM: size, yPPEM: size)) }
            }
        } else if let t = face.range(of: .cbdt), let x = face.range(of: .cblc) {
            source = .cbdt; table = t; index = x
            for i in 0..<min(b.u32(x.lowerBound &+ 4), x.count / 48) {
                let at = x.lowerBound &+ 8 &+ i &* 48
                guard b.u8(at &+ 44) != 0, b.u8(at &+ 45) != 0 else { continue }
                list.append(Strike(at: at, xPPEM: b.u8(at &+ 44), yPPEM: b.u8(at &+ 45)))
            }
        } else { return nil }
        guard !list.isEmpty else { return nil }
        list.sort { $0.size < $1.size }
        strikes = list
        if source == .sbix, let name = face.name(6), name.hasPrefix("AppleColorEmoji") || name.hasPrefix(".AppleColorEmoji") { lowering = 0.125 }
    }

    /// The glyph's picture from the smallest strike that is at least `ppem` big, or else from the largest.
    /// 0 asks for the largest.
    public func bitmap(for glyph: UInt32, ppem: Int = 0, in face: FontFace) -> GlyphBitmap? {
        let first = ppem > 0 ? strikes.firstIndex { $0.size >= ppem } ?? strikes.count &- 1 : strikes.count &- 1
        let b = FontBytes(face.data.span.bytes, end: max(table.upperBound, index.upperBound))
        // Not every size has every glyph. Bigger ones are the better replacement.
        for k in strikes.indices {
            let i = k < strikes.count &- first ? first &+ k : strikes.count &- 1 &- k
            if let found = source == .sbix ? sbix(face, Int(glyph), strikes[i]) : cbdt(b, Int(glyph), strikes[i]) { return found }
        }
        return nil
    }

    private func sbix(_ face: FontFace, _ glyph: Int, _ strike: Strike) -> GlyphBitmap? {
        var g = glyph, isMirrored = false
        // `dupe` entries point to other glyphs; fonts don't nest them, but broken ones can loop.
        for _ in 0..<9 {
            guard g < glyphCount, strike.at &+ 12 &+ g &* 4 <= table.upperBound else { return nil }
            let place = face.part(strike.at &+ 4 &+ g &* 4..<strike.at &+ 12 &+ g &* 4)
            let start = FontBytes(place.span.bytes).u32(0), end = FontBytes(place.span.bytes).u32(4)
            guard end > start &+ 8, strike.at &+ end <= table.upperBound else { return nil }
            // A PNG says how big it is right at its start; others are read as a whole.
            let at = strike.at &+ start, data = at &+ 8..<strike.at &+ end
            var record = face.part(at..<min(at &+ 32, data.upperBound))
            if ![0x6475_7065, 0x666C_6970, 0x706E_6720].contains(FontBytes(record.span.bytes).u32(4)) { record = face.part(at..<data.upperBound) }
            let b = FontBytes(record.span.bytes), inside = 8..<data.count &+ 8
            let format: GlyphBitmap.Format
            var size = (width: 0, height: 0)
            switch b.u32(4) {
            case 0x6475_7065: g = b.u16(8); continue // dupe
            case 0x666C_6970: g = b.u16(8); isMirrored.toggle(); continue // flip, which only Apple's emoji have
            case 0x706E_6720: format = .png; size = Self.pngSize(b, inside)
            case 0x6A70_6720: format = .jpeg; size = Self.jpegSize(b, inside)
            case 0x7469_6666: format = .tiff; size = Self.tiffSize(b, inside)
            default: return nil
            }
            guard size.width < 65536, size.height < 65536 else { return nil }
            let left = b.i16(0)
            return GlyphBitmap(format: format, data: data, width: size.width, height: size.height,
                               left: isMirrored ? strike.xPPEM &- left &- size.width : left, top: b.i16(2) &+ size.height, xPPEM: strike.xPPEM, yPPEM: strike.yPPEM, isMirrored: isMirrored)
        }
        return nil
    }

    private static func pngSize(_ b: borrowing FontBytes, _ r: Range<Int>) -> (width: Int, height: Int) {
        r.count >= 24 ? (b.u32(r.lowerBound &+ 16), b.u32(r.lowerBound &+ 20)) : (0, 0)
    }
    private static func jpegSize(_ b: borrowing FontBytes, _ r: Range<Int>) -> (width: Int, height: Int) {
        var p = r.lowerBound &+ 2
        while p &+ 9 <= r.upperBound, b.u8(p) == 0xFF {
            let marker = b.u8(p &+ 1)
            // Frame headers, except for the three other tables in the same range.
            if marker >= 0xC0, marker <= 0xCF, marker != 0xC4, marker != 0xC8, marker != 0xCC { return (b.u16(p &+ 7), b.u16(p &+ 5)) }
            p &+= 2 &+ b.u16(p &+ 2)
        }
        return (0, 0)
    }

    private static func tiffSize(_ b: borrowing FontBytes, _ r: Range<Int>) -> (width: Int, height: Int) {
        let at = r.lowerBound, isLittle = b.u16(at) == 0x4949
        func u16(_ p: Int) -> Int { let v = b.u16(p); return isLittle ? (v & 255) &<< 8 | v &>> 8 : v }
        func u32(_ p: Int) -> Int { isLittle ? u16(p) | u16(p &+ 2) &<< 16 : b.u32(p) }
        let directory = at &+ u32(at &+ 4)
        var size = (width: 0, height: 0)
        for i in 0..<b.fit(u16(directory), directory &+ 2, 12) {
            let e = directory &+ 2 &+ i &* 12, value = u16(e &+ 2) == 3 ? u16(e &+ 8) : u32(e &+ 8)
            if u16(e) == 256 { size.width = value } else if u16(e) == 257 { size.height = value }
        }
        return size
    }

    private func cbdt(_ b: borrowing FontBytes, _ g: Int, _ strike: Strike) -> GlyphBitmap? {
        let list = index.lowerBound &+ b.u32(strike.at)
        for i in 0..<min(b.u32(strike.at &+ 8), index.count / 8) {
            let record = list &+ i &* 8, first = b.u16(record)
            guard g >= first, g <= b.u16(record &+ 2) else { continue }
            let sub = list &+ b.u32(record &+ 4), n = g &- first
            var start = 0, end = 0, metrics = 0
            switch b.u16(sub) {
            case 1: start = b.u32(sub &+ 8 &+ n &* 4); end = b.u32(sub &+ 12 &+ n &* 4)
            case 2: start = n &* b.u32(sub &+ 8); end = start &+ b.u32(sub &+ 8); metrics = sub &+ 12
            case 3: start = b.u16(sub &+ 8 &+ n &* 2); end = b.u16(sub &+ 10 &+ n &* 2)
            case 4, 5:
                // Sorted glyph list, with offsets next to the glyphs in format 4.
                let isSparse = b.u16(sub) == 4
                let ids = isSparse ? sub &+ 12 : sub &+ 24, step = isSparse ? 4 : 2
                let lo = partitionPoint(min(b.u32(ids &- 4), index.count / step)) { b.u16(ids &+ $0 &* step) < g }
                guard ids &+ lo &* step < index.upperBound, b.u16(ids &+ lo &* step) == g, lo < b.u32(ids &- 4) else { return nil }
                if isSparse { start = b.u16(ids &+ lo &* 4 &+ 2); end = b.u16(ids &+ lo &* 4 &+ 6) }
                else { start = lo &* b.u32(sub &+ 8); end = start &+ b.u32(sub &+ 8); metrics = sub &+ 12 }
            default: return nil
            }
            guard end > start, metrics &+ 8 <= index.upperBound else { return nil }
            var at = table.lowerBound &+ b.u32(sub &+ 4) &+ start
            let stop = table.lowerBound &+ b.u32(sub &+ 4) &+ end
            guard stop <= table.upperBound else { return nil }
            switch b.u16(sub &+ 2) {
            case 17: metrics = at; at &+= 5
            case 18: metrics = at; at &+= 8
            case 19: if metrics == 0 { return nil }
            default: return nil
            }
            let length = b.u32(at)
            guard at &+ 4 &+ length <= stop else { return nil }
            return GlyphBitmap(format: .png, data: at &+ 4..<at &+ 4 &+ length, width: b.u8(metrics &+ 1), height: b.u8(metrics),
                               left: b.i8(metrics &+ 2), top: b.i8(metrics &+ 3), xPPEM: strike.xPPEM, yPPEM: strike.yPPEM)
        }
        return nil
    }
}
