// FontParser/FontFace.swift

import FontCore

/// One font of a file, with its tables taken apart but not yet read.
///
/// Opens TrueType and OpenType fonts, collections of them, WOFF, WOFF 2, the suitcases of old Macs, and Type 1 fonts of PostScript printers,
/// which become OpenType fonts.
public struct FontFace: Sendable {
    public struct Table: Sendable {
        public let tag: Tag
        public let range: Range<Int>
    }
    /// The font, unpacked if it was compressed, but without what is `outside`.
    public let data: [UInt8]
    /// The table that wasn't loaded with the rest, if there is one.
    public private(set) var outside: OutsideTable?
    /// What the font calls its format: `OTTO`, `true`, or 1.0.
    public let version: UInt32
    /// Sorted by tag.
    public let tables: [Table]
    /// Whether this was made from a font for PostScript printers.
    public let wasType1: Bool

    /// How many fonts there are in a file.
    public static func count(in file: Span<UInt8>) -> Int {
        let b = FontBytes(file.bytes)
        switch b.tag(0) {
        case "ttcf": return b.u32(8)
        case "wOF2": return WOFF.count(b)
        case Tag(0x100): return max(ResourceFork.fonts(in: file).count, ResourceFork.postScript(in: file).isEmpty ? 0 : 1)
        default: return 1
        }
    }

    /// Opens font number `index` of a file.
    public init(data file: [UInt8], index: Int = 0) throws(FontError) {
        let b = FontBytes(file.span.bytes), magic = b.tag(0)
        switch magic {
        case "wOFF", "wOF2": try self.init(magic == "wOFF" ? WOFF.unpack(b) : WOFF.unpack2(b, index), at: 0)
        case "ttcf":
            guard index >= 0, index < b.u32(8) else { throw .noSuchFont(index) }
            try self.init(file, at: b.u32(12 &+ index &* 4))
        case Tag(0x100):
            let fonts = ResourceFork.fonts(in: file.span)
            if fonts.isEmpty, index == 0 {
                let program = ResourceFork.postScript(in: file.span)
                if !program.isEmpty { try self.init(Type1.unpack(program), at: 0, wasType1: true); return }
            }
            guard fonts.indices.contains(index) else { throw .noSuchFont(index) }
            try self.init(Array(file[fonts[index]]), at: 0)
        case _ where Type1.isFont(b):
            guard index == 0 else { throw .noSuchFont(index) }
            try self.init(Type1.unpack(file), at: 0, wasType1: true)
        default:
            guard index == 0 else { throw .noSuchFont(index) }
            try self.init(file, at: 0)
        }
    }

    /// Opens a font whose last table, `sbix` or `hvgl`, follows after `data` but is read piece by piece. The pictures of an emoji font and the outlines
    /// of PingFang take up to a hundred times as much room as all else in them, and few are ever seen.
    public init(data: [UInt8], outside: OutsideTable) throws(FontError) {
        guard outside.range.lowerBound == data.count else { throw .damaged }
        try self.init(data, at: 0, end: outside.range.upperBound)
        self.outside = outside
    }

    /// This font with everything loaded, as is needed to write it or parts of it.
    public var whole: FontFace {
        guard let outside else { return self }
        return FontFace(data: data + outside.read(outside.range), like: self)
    }
    private init(data: [UInt8], like other: FontFace) { self.data = data; version = other.version; tables = other.tables; wasType1 = other.wasType1 }

    private init(_ font: [UInt8], at start: Int, wasType1: Bool = false, end last: Int = 0) throws(FontError) {
        let b = FontBytes(font.span.bytes)
        data = font; self.wasType1 = wasType1
        version = UInt32(b.u32(start))
        guard version == 0x10000 || version == Tag("OTTO").rawValue || version == Tag("true").rawValue else { throw .unknownFormat(version) }
        guard start &+ 12 &+ b.u16(start &+ 4) &* 16 <= b.count else { throw .damaged }
        var list: [Table] = []
        for i in 0..<b.u16(start &+ 4) {
            let r = start &+ 12 &+ i &* 16, at = b.u32(r &+ 8), end = at &+ b.u32(r &+ 12)
            if end <= max(b.count, last) { list.append(Table(tag: b.tag(r), range: at..<end)) }
        }
        list.sort { $0.tag < $1.tag }
        tables = list
    }

    /// A copy of some of the font, wherever it is. What doesn't exist is 0.
    public func part(_ r: Range<Int>) -> [UInt8] {
        if let got = outside?.part(r) { return got }
        var out: [UInt8] = []
        out.append(bytes, r)
        return out
    }

    /// Reads from anywhere in the font, except from what is `outside`.
    public var bytes: FontBytes { @_lifetime(borrow self) get { FontBytes(data.span.bytes) } }

    /// Where a table is, or `nil` if the font doesn't have it or it is empty.
    public func range(of tag: Tag) -> Range<Int>? {
        let i = partitionPoint(tables.count) { tables[$0].tag < tag }
        return i < tables.count && tables[i].tag == tag && !tables[i].range.isEmpty ? tables[i].range : nil
    }
    /// Where a table starts, or 0 if the font doesn't have it or it is shorter than `size`.
    public func offset(of tag: Tag, atLeast size: Int = 1) -> Int { range(of: tag).map { $0.count >= size ? $0.lowerBound : 0 } ?? 0 }
    /// Whether the font has a table, even an empty one.
    public func hasTable(_ tag: Tag) -> Bool { tables.contains { $0.tag == tag } }

    public var isVariable: Bool { hasTable(.fvar) }
    public var glyphCount: Int { let maxp = offset(of: .maxp, atLeast: 6); return maxp == 0 ? 0 : bytes.u16(maxp &+ 4) }
    /// The size of the square that the font was drawn on. 1000 if the font says nothing sensible.
    public var unitsPerEm: Int {
        let head = offset(of: .head, atLeast: 54), em = head == 0 ? 0 : bytes.u16(head &+ 18)
        return 16...16384 ~= em ? em : 1000
    }
}

/// A table that stays where it is until some of it is needed.
public struct OutsideTable: Sendable {
    /// Where the table would be in the font's data.
    public let range: Range<Int>
    /// Gets some of it. It must give the same bytes each time.
    public let read: @Sendable (Range<Int>) -> [UInt8]
    public init(_ range: Range<Int>, read: @escaping @Sendable (Range<Int>) -> [UInt8]) { self.range = range; self.read = read }
    /// `nil` for what isn't all in the table.
    func part(_ r: Range<Int>) -> [UInt8]? {
        guard r.lowerBound >= range.lowerBound, r.upperBound <= range.upperBound else { return nil }
        let got = read(r)
        return got.count == r.count ? got : nil
    }
}

/// The suitcases of old Macs (`.dfont`), where fonts are resources of type `sfnt`.
public enum ResourceFork {
    public static func fonts(in file: Span<UInt8>) -> [Range<Int>] { resources("sfnt", in: file).map { $0.range } }

    /// The program of a Type 1 font, which is in many pieces of type `POST`.
    static func postScript(in file: Span<UInt8>) -> [UInt8] {
        let b = FontBytes(file.bytes)
        var out: [UInt8] = []
        for r in resources("POST", in: file).sorted(by: { $0.id < $1.id }) where r.range.count > 2 {
            // 1 is text, 2 is binary, and 5 is the end.
            let kind = b.u8(r.range.lowerBound)
            if kind == 5 { break }
            if kind == 1 || kind == 2 { out.append(b, r.range.lowerBound &+ 2 ..< r.range.upperBound) }
        }
        return out
    }

    private static func resources(_ kind: Tag, in file: Span<UInt8>) -> [(id: Int, range: Range<Int>)] {
        let b = FontBytes(file.bytes), data = b.u32(0), map = b.u32(4), types = map &+ b.u16(map &+ 24)
        var found: [(id: Int, range: Range<Int>)] = []
        for t in 0...b.u16(types) where b.tag(types &+ 2 &+ t &* 8) == kind {
            let type = types &+ 2 &+ t &* 8, list = types &+ b.u16(type &+ 6)
            for i in 0...b.u16(type &+ 4) {
                let at = data &+ b.u24(list &+ i &* 12 &+ 5), length = b.u32(at)
                if length > 0, at &+ 4 &+ length <= b.count { found.append((b.i16(list &+ i &* 12), at &+ 4..<at &+ 4 &+ length)) }
            }
        }
        return found
    }
}

/// Puts tables together to a font file.
public enum FontFile {
    public static func write(_ version: UInt32, _ tables: [(tag: Tag, data: [UInt8])]) -> [UInt8] { write(version, tables.map { ($0.tag, $0.data[...]) }) }
    package static func write(_ version: UInt32, _ tables: [(tag: Tag, data: ArraySlice<UInt8>)]) -> [UInt8] {
        let tables = tables.sorted { $0.tag < $1.tag }, n = max(1, tables.count), wide = Tag.hvgl
        let log = n.bitWidth &- 1 &- n.leadingZeroBitCount, search = 16 &<< log
        var out: [UInt8] = [], at = 12 &+ tables.count &* 16, headAt = -1, total: UInt32 = 0
        out.reserveCapacity(tables.reduce(at &+ 8) { $0 &+ ($1.data.count &+ 3) & ~3 })
        out.put32(Int(version)); out.put16(tables.count); out.put16(search); out.put16(log); out.put16(n &* 16 &- search)
        for (tag, data) in tables {
            var sum = checksum(data.span.bytes)
            // The old sum of everything doesn't count.
            if tag == .head, data.count >= 12 { sum &-= UInt32(FontBytes(data.span.bytes).u32(8)) }
            total &+= sum
            // `hvgl` holds numbers of 8 bytes.
            if tag == wide { at = (at &+ 7) & ~7 }
            if tag == .head { headAt = at }
            out.put32(Int(tag.rawValue)); out.put32(Int(sum)); out.put32(at); out.put32(data.count)
            at &+= (data.count &+ 3) & ~3
        }
        total &+= checksum(out)
        for (tag, data) in tables { if tag == wide { out.pad(to: 8) }; out += data; out.pad(to: 4) }
        if headAt >= 0 { out.set32(Int(0xB1B0_AFBA &- total), at: headAt &+ 8) }
        return out
    }

    /// The sum of a table's numbers of 4 bytes.
    public static func checksum(_ bytes: [UInt8]) -> UInt32 { checksum(bytes.span.bytes) }
    static func checksum(_ raw: RawSpan) -> UInt32 {
        let n = raw.byteCount
        // Two numbers at a time: the sum of the pairs has the right sum of the lower ones, and `high` that of the others.
        var pairs: UInt64 = 0, high: UInt64 = 0, i = 0
        while i &+ 8 <= n { let v = raw.load(fromByteOffset: i, as: UInt64.self, .bigEndian); pairs &+= v; high &+= v &>> 32; i &+= 8 }
        while i < n { pairs &+= UInt64(raw.load(fromByteOffset: i, as: UInt8.self)) &<< UInt64(24 &- (i & 3) &* 8); i &+= 1 }
        return UInt32(truncatingIfNeeded: pairs &+ high)
    }
}

// MARK: - Earlier names

@available(*, deprecated, renamed: "OutsideTable")
public typealias OutsidePictures = OutsideTable
extension FontFace {
    @available(*, deprecated, renamed: "outside")
    public var pictures: OutsideTable? { outside }
    @available(*, deprecated, renamed: "init(data:outside:)")
    public init(data: [UInt8], pictures: OutsideTable) throws(FontError) { try self.init(data: data, outside: pictures) }
}
