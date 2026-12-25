// FontRules/FontSet.swift
// The fonts to choose from, stored so that thousands of them are compared at once.

import FontCore
import FontShaper

/// Descriptions of fonts to choose from.
///
/// Many fonts have the same weight, maker or characters. So each property is a list of the values that there are, and for each font
/// the number of what it has. To find the best font, every value is looked at only once.
public struct FontSet: Sendable, RandomAccessCollection {
    struct Column: Sendable {
        let property: FontProperty
        /// The first is empty, for fonts that don't have this property.
        var values: [[FontPattern.Entry]] = [[]]
        /// Which of `values` each font has.
        var numbers: [UInt32]
        private var known: [[FontPattern.Entry]: UInt32] = [:]

        init(_ property: FontProperty, count: Int) { self.property = property; numbers = [UInt32](repeating: 0, count: count) }
        init(_ property: FontProperty, values: [[FontPattern.Entry]], numbers: [UInt32]) { self.property = property; self.values = values; self.numbers = numbers }

        mutating func number(_ v: [FontPattern.Entry]) -> UInt32 {
            if known.count != values.count { known = Dictionary(values.enumerated().map { ($1, UInt32($0)) }) { a, _ in a } }
            if let n = known[v] { return n }
            let n = UInt32(values.count)
            known[v] = n; values.append(v)
            return n
        }
    }
    /// In the order of their properties.
    private(set) var columns: [Column] = []
    /// For each name of a family, without capitals and spaces, the values that have it.
    private(set) var families: [FoldedText: [UInt32]] = [:]
    public private(set) var count = 0
    /// How many of the first come from the system. The program's own come after them.
    private(set) var systemCount = 0
    /// Whether the program's own fonts come before others that are as good.
    public var prefersOwn = false

    public init() {}
    public init(_ fonts: some Sequence<FontPattern>) { for f in fonts { append(f) } }
    init(columns: [Column], count: Int) {
        self.columns = columns; self.count = count; systemCount = count
        if let c = column(.family) { for n in columns[c].values.indices { addFamily(n) } }
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    public subscript(_ i: Int) -> FontPattern {
        precondition(i >= 0 && i < count)
        return FontPattern(elements: columns.compactMap { c in let n = Int(c.numbers[i]); return n == 0 ? nil : .init(property: c.property, entries: c.values[n]) })
    }

    func column(_ p: FontProperty) -> Int? {
        let i = partitionPoint(columns.count) { columns[$0].property < p }
        return i < columns.count && columns[i].property == p ? i : nil
    }

    public mutating func append(_ font: FontPattern, isOwn: Bool = false) {
        let at = isOwn ? count : systemCount
        for e in font.elements where column(e.property) == nil {
            columns.insert(Column(e.property, count: count), at: partitionPoint(columns.count) { columns[$0].property < e.property })
        }
        for c in columns.indices {
            let values = font[entries: columns[c].property], old = columns[c].values.count, n = values.isEmpty ? 0 : columns[c].number(values)
            columns[c].numbers.insert(n, at: at)
            if n == old, columns[c].property == .family { addFamily(old) }
        }
        count += 1
        if !isOwn { systemCount += 1 }
    }
    private mutating func addFamily(_ n: Int) {
        guard let c = column(.family) else { return }
        for e in columns[c].values[n] { if case .text(let s) = e.value { families[FoldedText(s, skipsBlanks: true), default: []].append(UInt32(n)) } }
    }

    /// Takes away the program's own fonts.
    public mutating func removeOwn() {
        for c in columns.indices { columns[c].numbers.removeLast(count - systemCount) }
        count = systemCount
    }

    // MARK: - Listing

    /// The fonts that have everything `pattern` says, reduced to some properties. Fonts that then look the same are listed once.
    public func list(_ pattern: FontPattern = FontPattern(), _ properties: [FontProperty]? = nil, language: String = "en") -> [FontPattern] {
        var isListed = [Bool](repeating: true, count: count)
        for e in pattern.elements where e.property != .nameLanguage {
            guard let c = column(e.property) else { return [] }
            let fits = columns[c].values.map { FontPattern.fits(e.entries, $0) }
            for i in 0..<count where !fits[Int(columns[c].numbers[i])] { isListed[i] = false }
        }
        var out: [FontPattern] = [], known: [Int: [Int]] = [:]
        for i in 0..<count where isListed[i] {
            let f = self[i]
            var p = FontPattern(), code = 0
            for q in properties ?? f.properties {
                var entries = f[entries: q]
                // The name in the user's language comes first.
                if let l = q.languageProperty ?? (q.namedProperty == nil ? nil : q), !entries.isEmpty {
                    let i = Self.index(of: language, in: f[l])
                    if i < entries.count { entries.insert(entries.remove(at: i), at: 0) }
                }
                p[entries: q] = entries
                for e in entries { code ^= e.value.hashValue }
            }
            if known[code]?.contains(where: { out[$0].hasSameValues(as: p) }) == true { continue }
            known[code, default: []].append(out.count)
            out.append(p)
        }
        return out
    }

    private static func index(of language: String, in all: [PatternValue]) -> Int {
        var near: Int?, english: Int?
        for (i, v) in all.enumerated() {
            guard case .text(let s) = v else { continue }
            let m = LanguageSet.compare(s, language)
            if m == .same { return i }
            if m == .otherTerritory, near == nil { near = i }
            if english == nil, LanguageSet.compare(s, "en") == .same { english = i }
        }
        return near.flatMap { $0 > 0 ? $0 : nil } ?? english ?? 0
    }
}

extension FontPattern {
    /// Whether this has everything that `pattern` asks for.
    public func isListed(by pattern: FontPattern) -> Bool {
        pattern.elements.allSatisfy { e in e.property == .nameLanguage || Self.fits(e.entries, self[entries: e.property]) }
    }
    static func fits(_ wanted: [Entry], _ mine: [Entry]) -> Bool {
        wanted.allSatisfy { w in mine.contains { $0.value.compare(.lists, w.value, skipsBlanks: true) } }
    }
    /// Whether the values are the same, in whatever order.
    fileprivate func hasSameValues(as o: FontPattern) -> Bool {
        elements.count == o.elements.count && zip(elements, o.elements).allSatisfy { a, b in
            a.property == b.property && a.entries.count == b.entries.count && (a.entries == b.entries || a.entries.allSatisfy { x in b.entries.contains { $0.value == x.value } })
        }
    }
}

// MARK: - Storing

extension FontSet {
    /// Everything in a form that is read much faster than the fonts themselves.
    public var archive: [UInt8] {
        var out = ArchiveWriter()
        out.put(Self.version); out.put(count); out.put(columns.count)
        for c in columns {
            out.put(c.property.name); out.put(c.values.count)
            for v in c.values {
                out.put(v.count)
                for e in v { out.put(e) }
            }
            for n in c.numbers { out.put(Int(n)) }
        }
        return out.bytes
    }
    /// The numbers of languages may change with this.
    private static let version = 1 &<< 32 | OrthographyData.characters.count

    /// `nil` if the archive is broken, or was made by another version.
    public init?(archive: Span<UInt8>) {
        var r = ArchiveReader(archive)
        guard r.number() == Self.version, let count = r.count(), let width = r.count() else { return nil }
        var columns: [Column] = []
        for _ in 0..<width {
            guard let name = r.text(), let n = r.count(), n > 0 else { return nil }
            var values: [[FontPattern.Entry]] = []
            values.reserveCapacity(n)
            for _ in 0..<n {
                guard let k = r.count() else { return nil }
                var v: [FontPattern.Entry] = []
                v.reserveCapacity(k)
                for _ in 0..<k { guard let e = r.entry() else { return nil }; v.append(e) }
                values.append(v)
            }
            var numbers: [UInt32] = []
            numbers.reserveCapacity(count)
            for _ in 0..<count { guard let x = r.number(), x < n else { return nil }; numbers.append(UInt32(x)) }
            let property = FontProperty(name)
            guard columns.last.map({ $0.property < property }) != false, values[0].isEmpty else { return nil }
            columns.append(Column(property, values: values, numbers: numbers))
        }
        self.init(columns: columns, count: count)
    }
}

private struct ArchiveWriter {
    var bytes: [UInt8] = []
    mutating func put(_ v: Int) {
        var v = UInt(bitPattern: v)
        while v > 0x7F { bytes.append(UInt8(truncatingIfNeeded: v) | 0x80); v &>>= 7 }
        bytes.append(UInt8(truncatingIfNeeded: v))
    }
    mutating func put(_ s: String) { put(s.utf8.count); bytes += s.utf8 }
    mutating func put(_ v: Double) { let b = v.bitPattern; for s in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: b &>> UInt64(s &* 8))) } }
    /// The kind of the value and how strong it is in one number, then the value.
    mutating func put(_ e: FontPattern.Entry) {
        let weak = e.binding == .weak ? 16 : 0
        switch e.value {
        case .none: put(weak)
        case .integer(let v): put(weak | 1); put(v)
        case .number(let v): put(weak | 2); put(v)
        case .text(let v): put(weak | 3); put(v)
        case .flag(let v): put(weak | 4); put(Int(v.rawValue))
        case .matrix(let m): put(weak | 5); put(m.xx); put(m.xy); put(m.yx); put(m.yy)
        case .characters(let v): put(weak | 6); let p = v.packed; put(p.count); bytes += p
        case .languages(let v): put(weak | 7); for i in v.bits.indices { put(Int(bitPattern: UInt(v.bits[i]))) }; put(v.others.count); for o in v.others { put(o) }
        case .range(let a, let b): put(weak | 8); put(a); put(b)
        }
    }
}

private struct ArchiveReader: ~Copyable, ~Escapable {
    private let bytes: Span<UInt8>
    private var at = 0
    @_lifetime(copy bytes) init(_ bytes: Span<UInt8>) { self.bytes = bytes }

    @_lifetime(self: copy self) mutating func number() -> Int? {
        var v: UInt = 0, shift: UInt = 0
        while at < bytes.count, shift < 64 {
            let c = bytes[at]
            at &+= 1
            v |= UInt(c & 0x7F) &<< shift
            if c < 0x80 { return Int(bitPattern: v) }
            shift &+= 7
        }
        return nil
    }
    /// A number of things that each take at least a byte.
    @_lifetime(self: copy self) mutating func count() -> Int? { number().flatMap { $0 >= 0 && $0 <= bytes.count ? $0 : nil } }
    @_lifetime(self: copy self) private mutating func part() -> Range<Int>? {
        guard let n = number(), n >= 0, n <= bytes.count &- at else { return nil }
        at &+= n
        return at &- n..<at
    }
    @_lifetime(self: copy self) mutating func text() -> String? {
        guard let r = part() else { return nil }
        return String(decoding: r.map { bytes[$0] }, as: UTF8.self)
    }
    @_lifetime(self: copy self) private mutating func double() -> Double? {
        guard bytes.count &- at >= 8 else { return nil }
        var b: UInt64 = 0
        for s in 0..<8 { b |= UInt64(bytes[at &+ s]) &<< UInt64(s &* 8) }
        at &+= 8
        return Double(bitPattern: b)
    }
    @_lifetime(self: copy self) mutating func entry() -> FontPattern.Entry? {
        guard let head = number() else { return nil }
        let value: PatternValue
        switch head & 15 {
        case 0: value = .none
        case 1: guard let v = number() else { return nil }; value = .integer(v)
        case 2: guard let v = double() else { return nil }; value = .number(v)
        case 3: guard let v = text() else { return nil }; value = .text(v)
        case 4: guard let v = number(), let f = RuleFlag(rawValue: UInt8(truncatingIfNeeded: v)) else { return nil }; value = .flag(f)
        case 5: guard let a = double(), let b = double(), let c = double(), let d = double() else { return nil }; value = .matrix(RuleMatrix(xx: a, xy: b, yx: c, yy: d))
        case 6: guard let r = part() else { return nil }; value = .characters(CharacterCoverage(packed: bytes.extracting(r)))
        case 7:
            var s = LanguageSet()
            for i in s.bits.indices { guard let b = number() else { return nil }; s.bits[i] = UInt64(UInt(bitPattern: b)) }
            guard let n = count() else { return nil }
            for _ in 0..<n { guard let o = text() else { return nil }; s.others.append(o) }
            value = .languages(s)
        case 8: guard let a = double(), let b = double() else { return nil }; value = .range(a, b)
        default: return nil
        }
        return .init(value: value, binding: head & 16 != 0 ? .weak : .strong)
    }
}
