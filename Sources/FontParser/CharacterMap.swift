// FontParser/CharacterMap.swift

import FontCore

/// Which glyph a font has for each character, spread out so that finding one takes two loads.
public struct CharacterMap: Sendable {
    /// Where the glyphs of each 64 characters are in `glyphs`, in units of 64. The first 64 there are zeros.
    @usableFromInline var index: [UInt16] = []
    @usableFromInline var glyphs = [UInt32](repeating: 0, count: 64)
    /// The subtable to search as long as the map isn't spread out, or 0.
    @usableFromInline var source = 0
    /// Where the font lists characters with variation selectors, or 0.
    @usableFromInline var sequences = 0

    /// Symbol fonts keep their glyphs in the private use area, but text comes as Latin letters. `finds` makes those find them.
    /// Without `isSpreadOut`, nothing is read until it is looked for, if the font's own table can be searched.
    public init(_ face: FontFace, findsSymbols finds: Bool = true, isSpreadOut: Bool = true) {
        let b = face.bytes, cmap = face.offset(of: .cmap, atLeast: 4), os2 = face.offset(of: .os2, atLeast: 78)
        if cmap == 0 { return }
        func find(_ platform: Int, _ encoding: Int) -> Int {
            for i in 0..<b.u16(cmap &+ 2) {
                let r = cmap &+ 4 &+ i &* 8
                if b.u16(r) == platform, b.u16(r &+ 2) == encoding, b.u32(r &+ 4) != 0 { return cmap &+ b.u32(r &+ 4) }
            }
            return 0
        }
        let special = find(0, 5), symbols = find(3, 0)
        if special != 0, b.u16(special) == 14 { sequences = special }
        if finds, symbols != 0 {
            read(b, symbols)
            switch os2 != 0 && b.u16(os2) == 0 ? b.u16(os2 &+ 62) & 0xFF00 : 0 {
            case 0xB200: for i in arabicSimplifiedPUA.indices { alias(arabicSimplifiedPUA[i]) }
            case 0xB300: for i in arabicTraditionalPUA.indices { alias(arabicTraditionalPUA[i]) }
            case 0: for u in 0...0xFF as ClosedRange<UInt32> { alias(u &<< 16 | 0xF000 | u) }
            default: break
            }
            return
        }
        for (platform, encoding) in [(3, 10), (0, 6), (0, 4), (3, 1), (0, 3), (0, 2), (0, 1), (0, 0), (3, 0)] {
            let at = find(platform, encoding)
            if at != 0 { if isSpreadOut || !Self.isSearchable(b, at) { read(b, at) } else { source = at }; return }
        }
        let old = find(1, 0)
        if old == 0 { return }
        var mac = CharacterMap()
        mac.read(b, old)
        for c in 0..<128 { set(c, Int(mac[UInt32(c)])); set(Int(macRoman[c]), Int(mac[UInt32(c &+ 128)])) }
    }
    /// A map without characters.
    public init() {}

    /// The glyph for a character, or 0. For maps that are spread out.
    @inlinable @inline(__always)
    public subscript(_ character: UInt32) -> UInt32 {
        let p = Int(character &>> 6)
        return p < index.count ? glyphs[Int(index[p]) &<< 6 | Int(character & 63)] : 0
    }

    /// The glyph for a character followed by a variation selector, or `nil` if the font doesn't list the pair.
    public func glyph(for character: UInt32, selector: UInt32, in face: FontFace) -> UInt32? { View(self, face.bytes).glyph(character, selector: selector) }

    /// Calls `body` with the characters that have a glyph, from the lowest to the highest.
    public func forEach(_ body: (_ character: UInt32, _ glyph: UInt32) -> Void) {
        for p in index.indices where index[p] != 0 {
            for i in 0..<64 { let g = glyphs[Int(index[p]) &<< 6 | i]; if g != 0 { body(UInt32(p &<< 6 | i), g) } }
        }
    }

    /// The map, borrowed for a pass.
    @frozen
    public struct View: ~Escapable, BitwiseCopyable {
        public let bytes: FontBytes
        @usableFromInline let index: Span<UInt16>, glyphs: Span<UInt32>, source: Int, sequences: Int
        @_lifetime(borrow map, copy font) @inlinable public init(_ map: borrowing CharacterMap, _ font: borrowing FontBytes) {
            index = map.index.span; glyphs = map.glyphs.span; bytes = copy font; source = map.source; sequences = map.sequences
        }
        @inlinable @inline(__always) public func glyph(_ character: UInt32) -> UInt32 {
            let p = Int(character &>> 6)
            return p < index.count ? glyphs[Int(index[p]) &<< 6 | Int(character & 63)] : source == 0 ? 0 : CharacterMap.search(bytes, source, character)
        }
        /// The glyph for a character followed by a variation selector, or `nil` if the font doesn't list the pair.
        public func glyph(_ character: UInt32, selector: UInt32) -> UInt32? {
            if sequences == 0 { return nil }
            let b = bytes, at = sequences, c = Int(character)
            let list = partitionPoint(b.u32(at &+ 6)) { b.u24(at &+ 10 &+ $0 &* 11) < Int(selector) }, r = at &+ 10 &+ list &* 11
            guard list < b.u32(at &+ 6), b.u24(r) == Int(selector) else { return nil }
            if b.u32(r &+ 3) != 0 {
                let t = at &+ b.u32(r &+ 3), i = partitionPoint(b.u32(t)) { b.u24(t &+ 4 &+ $0 &* 4) <= c } &- 1
                if i >= 0, c <= b.u24(t &+ 4 &+ i &* 4) &+ b.u8(t &+ 7 &+ i &* 4) { let g = glyph(character); return g == 0 ? nil : g }
            }
            if b.u32(r &+ 7) != 0 {
                let t = at &+ b.u32(r &+ 7), i = partitionPoint(b.u32(t)) { b.u24(t &+ 4 &+ $0 &* 5) < c }, g = b.u16(t &+ 7 &+ i &* 5)
                if i < b.u32(t), b.u24(t &+ 4 &+ i &* 5) == c, g != 0 { return UInt32(g) }
            }
            return nil
        }
        @inlinable @inline(__always) public func has(_ character: UInt32) -> Bool { glyph(character) != 0 }
    }

    // MARK: - Searching

    /// Whether the subtable lists characters in ranges, in order, so that searching finds the same as reading all of it.
    private static func isSearchable(_ b: borrowing FontBytes, _ at: Int) -> Bool {
        var last = -1
        switch b.u16(at) {
        case 4:
            let n = b.u16(at &+ 6) / 2
            guard n > 0, at &+ 16 &+ n &* 8 <= b.count else { return false }
            for i in 0..<n {
                let first = b.u16(at &+ 16 &+ (n &+ i) &* 2), end = b.u16(at &+ 14 &+ i &* 2)
                if first <= last || end < first { return false }
                last = end
            }
            return true
        case 12, 13:
            let n = b.u32(at &+ 12)
            guard n > 0, n <= (b.count &- at &- 16) / 12 else { return false }
            for i in 0..<n {
                let r = at &+ 16 &+ i &* 12, first = b.u32(r), end = b.u32(r &+ 4)
                if first <= last || end < first || end > 0x10FFFF || b.u32(r &+ 8) &+ (b.u16(at) == 13 ? 0 : end &- first) >= 1 &<< 24 { return false }
                last = end
            }
            return true
        default: return false
        }
    }
    @usableFromInline @inline(never)
    static func search(_ b: borrowing FontBytes, _ at: Int, _ character: UInt32) -> UInt32 {
        let c = Int(character)
        if b.u16(at) != 4 {
            let n = b.u32(at &+ 12), r = at &+ 16 &+ partitionPoint(n) { b.u32(at &+ 20 &+ $0 &* 12) < c } &* 12
            // In format 13, all characters of a range look the same.
            return r < at &+ 16 &+ n &* 12 && b.u32(r) <= c ? UInt32(truncatingIfNeeded: b.u32(r &+ 8) &+ (b.u16(at) == 13 ? 0 : c &- b.u32(r))) : 0
        }
        let n = b.u16(at &+ 6) / 2, i = partitionPoint(n) { b.u16(at &+ 14 &+ $0 &* 2) < c }, r = at &+ 16 &+ (n &+ i) &* 2
        guard i < n, b.u16(r) <= c else { return 0 }
        let delta = b.u16(r &+ n &* 2), range = b.u16(r &+ n &* 4)
        if range == 0 { return UInt32((c &+ delta) & 0xFFFF) }
        let g = b.u16(r &+ n &* 4 &+ range &+ (c &- b.u16(r)) &* 2)
        return g == 0 ? 0 : UInt32((g &+ delta) & 0xFFFF)
    }

    // MARK: - Reading

    private mutating func set(_ u: Int, _ g: Int) {
        guard g != 0, u <= 0x10FFFF else { return }
        let p = u &>> 6
        while index.count <= p { index.append(0) }
        if index[p] == 0 {
            index[p] = UInt16(truncatingIfNeeded: glyphs.count &>> 6)
            glyphs.append(contentsOf: repeatElement(0, count: 64))
        }
        glyphs[Int(index[p]) &<< 6 | u & 63] = UInt32(truncatingIfNeeded: g)
    }
    /// Makes the character in the upper half find the glyph of the one in the lower half.
    private mutating func alias(_ pair: UInt32) { if self[pair &>> 16] == 0 { set(Int(pair &>> 16), Int(self[pair & 0xFFFF])) } }

    private mutating func read(_ b: borrowing FontBytes, _ at: Int) {
        switch b.u16(at) {
        case 0: for c in 0..<256 { set(c, b.u8(at &+ 6 &+ c)) }
        case 4:
            // Trust the data over an oversized header.
            let n = max(0, min(b.u16(at &+ 6) / 2, (b.count &- at &- 16) / 8))
            let ends = at &+ 14, starts = ends &+ n &* 2 &+ 2, deltas = starts &+ n &* 2, ranges = deltas &+ n &* 2
            for i in 0..<n {
                let first = b.u16(starts &+ i &* 2), last = b.u16(ends &+ i &* 2), delta = b.u16(deltas &+ i &* 2), range = b.u16(ranges &+ i &* 2)
                guard first <= last else { continue }
                for u in first...last {
                    if range == 0 { set(u, (u &+ delta) & 0xFFFF); continue }
                    let g = b.u16(ranges &+ i &* 2 &+ range &+ (u &- first) &* 2)
                    if g != 0 { set(u, (g &+ delta) & 0xFFFF) }
                }
            }
        case 6: for i in 0..<b.u16(at &+ 8) { set(b.u16(at &+ 6) &+ i, b.u16(at &+ 10 &+ i &* 2)) }
        case 10: for i in 0..<min(b.u32(at &+ 16), 0x110000) { set(b.u32(at &+ 12) &+ i, b.u16(at &+ 20 &+ i &* 2)) }
        case 12, 13:
            let step = b.u16(at) == 12 ? 1 : 0
            for i in 0..<b.fit(b.u32(at &+ 12), at &+ 16, 12) {
                let r = at &+ 16 &+ i &* 12, first = b.u32(r), last = min(b.u32(r &+ 4), 0x10FFFF), g = b.u32(r &+ 8)
                if first <= last, g &+ (last &- first) &* step < 1 &<< 24 { for u in first...last { set(u, g &+ (u &- first) &* step) } }
            }
        default: break
        }
    }
}
