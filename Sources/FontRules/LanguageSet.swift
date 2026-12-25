// FontRules/LanguageSet.swift
// Languages that a font can write or that a text is in.

import FontCore
import FontShaper

/// How well two languages fit together, best first.
enum LanguageMatch: Int, Comparable {
    case same, otherTerritory, different
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Some languages. Those that have an orthography are only a bit each.
public struct LanguageSet: Hashable, Sendable {
    var bits: InlineArray<6, UInt64> = .init(repeating: 0)
    var others: [String] = []

    public init() {}
    public init(_ names: [String]) { for n in names { insert(n) } }
    /// Reads names with `|` between them.
    init(text: String) { for part in text.split(separator: "|", omittingEmptySubsequences: false) { insert(String(part)) } }

    /// The languages whose characters are all there. If the font says that it is only for one of the languages that share Han
    /// characters, that is taken for the truth.
    public init(writtenWith coverage: CharacterCoverage, only language: String? = nil) {
        for (i, o) in Orthographies.all.enumerated() {
            if let language, Orthographies.sharesHan.contains(o.name), !(o.name == language) { continue }
            if o.characters.isSubset(of: coverage) { self[i] = true }
        }
    }

    private subscript(_ i: Int) -> Bool {
        get { bits[i &>> 6] &>> UInt64(i & 63) & 1 != 0 }
        set { if newValue { bits[i &>> 6] |= 1 &<< UInt64(i & 63) } else { bits[i &>> 6] &= ~(1 &<< UInt64(i & 63)) } }
    }

    public static func == (a: Self, b: Self) -> Bool { a.bits.indices.allSatisfy { a.bits[$0] == b.bits[$0] } && a.others.count == b.others.count && a.others.allSatisfy(b.others.contains) }
    public func hash(into h: inout Hasher) { for i in bits.indices { h.combine(bits[i]) }; h.combine(others.count) }
    public var isEmpty: Bool { others.isEmpty && bits.indices.allSatisfy { bits[$0] == 0 } }

    public mutating func insert(_ name: String) {
        if let i = Orthographies.index(name) { self[i] = true } else if !others.contains(name) { others.append(name) }
    }
    public mutating func remove(_ name: String) {
        if let i = Orthographies.index(name) { self[i] = false } else { others.removeAll { $0 == name } }
    }
    public mutating func formUnion(_ o: Self) { for i in bits.indices { bits[i] |= o.bits[i] }; for n in o.others { insert(n) } }
    public mutating func subtract(_ o: Self) { for i in bits.indices { bits[i] &= ~o.bits[i] }; others.removeAll(where: o.others.contains) }

    public var names: [String] { known.map { Orthographies.all[$0].name } + others }
    /// The names in the order in which font patterns have them.
    var text: String {
        let order = OrthographyData.order
        return (order.indices.compactMap { let i = Int(order[$0]); return self[i] ? Orthographies.all[i].name : nil } + others).joined(separator: "|")
    }
    private var known: [Int] {
        var out: [Int] = []
        for k in bits.indices { var b = bits[k]; while b != 0 { out.append(k &<< 6 | b.trailingZeroBitCount); b &= b &- 1 } }
        return out
    }

    /// How well the best of the languages fits.
    func match(_ name: String) -> LanguageMatch {
        if let i = Orthographies.index(name), self[i] { return .same }
        var best = LanguageMatch.different
        for i in Orthographies.relatives(of: name) where self[i] { best = min(best, Self.compare(name, Orthographies.all[i].name)) }
        for o in others { best = min(best, Self.compare(name, o)) }
        return best
    }
    func match(_ o: Self) -> LanguageMatch {
        if bits.indices.contains(where: { bits[$0] & o.bits[$0] != 0 }) { return .same }
        var best = LanguageMatch.different
        for i in known {
            let name = Orthographies.all[i].name
            if name.utf8.contains(0x2D), Orthographies.relatives(of: name).contains(where: { o[$0] && Orthographies.all[$0].name.utf8.contains(0x2D) }) { best = .otherTerritory; break }
        }
        for n in others { best = min(best, o.match(n)) }
        for n in o.others { best = min(best, match(n)) }
        return best
    }

    /// Whether the language is there, even if only one of the two says for which country.
    public func contains(_ name: String) -> Bool {
        if let i = Orthographies.index(name), self[i] { return true }
        return Orthographies.relatives(of: name).contains { i in
            let known = Orthographies.all[i].name
            return self[i] && Self.compare(known, name) != .different && Self.contains(known, name)
        } || others.contains { Self.contains($0, name) }
    }
    public func isSuperset(of o: Self) -> Bool { o.known.allSatisfy { self[$0] || contains(Orthographies.all[$0].name) } && o.others.allSatisfy(contains) }

    private static func lower(_ c: UInt8) -> UInt8 { c &- 0x41 < 26 ? c | 0x20 : c }

    static func compare(_ a: String, _ b: String) -> LanguageMatch {
        let a = Array(a.utf8), b = Array(b.utf8)
        func at(_ s: [UInt8], _ i: Int) -> UInt8 { i < s.count ? lower(s[i]) : 0 }
        // Nothing is known about an undetermined language, unless something follows.
        var isUnknown = at(a, 0) == 0x75 && at(a, 1) == 0x6E && at(a, 2) == 0x64 && (at(a, 3) == 0 || at(a, 3) == 0x2D), i = 0, result = LanguageMatch.different
        while true {
            let c = at(a, i), d = at(b, i)
            i &+= 1
            if c != d { return !isUnknown && (c == 0 || c == 0x2D) && (d == 0 || d == 0x2D) ? .otherTerritory : result }
            if c == 0 { return isUnknown ? result : .same }
            if c == 0x2D, !isUnknown { result = .otherTerritory }
            if i == 4 { isUnknown = false }
        }
    }

    private static func contains(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8), n = min(a.count, b.count)
        for i in 0..<n where lower(a[i]) != lower(b[i]) { return false }
        return a.count == b.count || (a.count > n ? a[n] : b[n]) == 0x2D
    }
}

/// What languages are written with.
enum Orthographies {
    static let all: [(name: String, characters: CharacterCoverage)] = {
        var out: [(name: String, characters: CharacterCoverage)] = [], name: [UInt8] = []
        for k in 0...OrthographyData.names.count {
            let c = k < OrthographyData.names.count ? OrthographyData.names[k] : 0x20
            if c != 0x20 { name.append(c); continue }
            let start = Int(OrthographyData.starts[out.count]), end = start &+ Int(OrthographyData.lengths[out.count])
            out.append((String(decoding: name, as: UTF8.self), CharacterCoverage(packed: OrthographyData.characters.span.extracting(start..<end))))
            name.removeAll(keepingCapacity: true)
        }
        return out
    }()
    static let sharesHan = ["ja", "zh-cn", "ko", "zh-tw"]

    private static let numbers: [String: Int] = {
        var out: [String: Int] = [:]
        for (i, o) in all.enumerated() { out[o.name] = i }
        return out
    }()
    private static func small(_ name: some Collection<UInt8>) -> String { String(decoding: name.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }, as: UTF8.self) }

    static func index(_ name: String) -> Int? { numbers[small(name.utf8)] }
    /// The same language in all countries.
    static func relatives(of name: String) -> Range<Int> {
        let first = small(name.utf8.prefix { $0 != 0x2D }), n = first.utf8.count
        func primary(_ i: Int) -> Substring.UTF8View { all[i].name.utf8.prefix { $0 != 0x2D } }
        let start = partitionPoint(all.count) { primary($0).lexicographicallyPrecedes(first.utf8) }
        var end = start
        while end < all.count, primary(end).count == n, primary(end).elementsEqual(first.utf8) { end &+= 1 }
        return start..<end
    }
}
