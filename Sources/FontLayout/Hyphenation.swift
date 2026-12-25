// FontLayout/Hyphenation.swift
// Where words may be divided at the end of a line.

import FontCore
import FontShaper
import FontUnicode

/// Finds places in a language's words where a hyphen may go. Give it to paragraphs with `ParagraphStyle.hyphenators`.
public final class Hyphenator: Sendable, Equatable {
    public let language: LanguageTag
    /// Letters that stay together at the start and the end of a word.
    public let leastBefore: Int, leastAfter: Int
    private let find: @Sendable ([UInt32]) -> [Int]

    /// With a rule of your own: for a word's characters in lower case, it returns the places as counts of characters before them.
    public init(_ language: LanguageTag, leastBefore: Int = 2, leastAfter: Int = 3, find: @escaping @Sendable ([UInt32]) -> [Int]) {
        self.language = language; self.leastBefore = max(1, leastBefore); self.leastAfter = max(1, leastAfter); self.find = find
    }

    /// With patterns in the format of TeX, such as `hy3ph he2n`, and exceptions such as `ta-ble`, all separated by white space.
    public convenience init(_ language: LanguageTag, patterns: String, exceptions: String = "", leastBefore: Int = 2, leastAfter: Int = 3) {
        let p = HyphenationPatterns(patterns, exceptions)
        self.init(language, leastBefore: leastBefore, leastAfter: leastAfter) { p.places(in: $0) }
    }

    /// Where a word may be divided, in any case.
    public func places(in word: [UInt32]) -> [Int] {
        if word.count < leastBefore &+ leastAfter { return [] }
        return find(word.map { Self.lowercase($0) }).filter { $0 >= leastBefore && $0 <= word.count &- leastAfter }
    }

    /// The small letter of a capital in the alphabets whose words are divided: Latin, Greek, Cyrillic, Armenian and Coptic.
    static func lowercase(_ c: UInt32) -> UInt32 {
        switch c {
        case 0x41...0x5A, 0xC0...0xD6, 0xD8...0xDE, 0x391...0x3A1, 0x3A3...0x3AB, 0x410...0x42F: c &+ 32
        case ..<0x100: c
        case 0x130: 0x69
        case 0x178: 0xFF
        case 0x139...0x148, 0x179...0x17E, 0x1CD...0x1DC, 0x4C1...0x4CE: c &+ (c & 1)
        case 0x100...0x12F, 0x132...0x137, 0x14A...0x177, 0x1DE...0x1EF, 0x1F8...0x21F, 0x222...0x233, 0x370...0x373, 0x3D8...0x3EF,
             0x460...0x481, 0x48A...0x4BF, 0x4D0...0x52F, 0x1E00...0x1E95, 0x1EA0...0x1EFF, 0x2C80...0x2CE3: c | 1
        case 0x386: 0x3AC
        case 0x388...0x38A: c &+ 37
        case 0x38C: 0x3CC
        case 0x38E, 0x38F: c &+ 63
        case 0x400...0x40F: c &+ 80
        case 0x4C0: 0x4CF
        case 0x531...0x556: c &+ 48
        default: c
        }
    }

    public static func == (a: Hyphenator, b: Hyphenator) -> Bool { a === b }
}

/// Liang's algorithm: patterns say how good or bad it is to divide between their letters, and the strongest opinion counts.
/// Odd numbers allow it.
struct HyphenationPatterns: Sendable {
    /// Children lie next to each other, in the order of their letters' bits.
    private struct Node { var letters = SIMD2<UInt64>(), first: UInt32 = 0, points: UInt32 = 0 }
    private var nodes = [Node()]
    /// For each pattern that has any: how many numbers, the numbers. The first is that of the place before the first letter.
    private var points: [UInt8] = [0]
    private var numbers: [UInt32: UInt8] = [:]
    private var exceptions: [[UInt32]: [Int]] = [:]

    init(_ patterns: String, _ exceptions: String) {
        var list: [(letters: [UInt8], points: [UInt8])] = []
        words: for word in patterns.unicodeScalars.split(whereSeparator: { $0.value <= 0x20 || $0.value == 0xA0 }) {
            var letters: [UInt8] = [], points: [UInt8] = [0]
            for c in word {
                if 0x30...0x39 ~= c.value { points[points.count &- 1] = UInt8(c.value &- 0x30); continue }
                if numbers[c.value] == nil {
                    // More letters than any alphabet has.
                    if numbers.count == 128 { continue words }
                    numbers[c.value] = UInt8(numbers.count)
                }
                letters.append(numbers[c.value] ?? 0); points.append(0)
            }
            if !letters.isEmpty { list.append((letters, points)) }
        }
        list.sort { $0.letters.lexicographicallyPrecedes($1.letters) }
        // Level by level, so that children are neighbours.
        var level = [(node: 0, words: 0..<list.count)], depth = 0
        while !level.isEmpty {
            var next: [(node: Int, words: Range<Int>)] = []
            for (node, words) in level {
                var i = words.lowerBound
                while i < words.upperBound, list[i].letters.count == depth {
                    if depth > 0 {
                        nodes[node].points = UInt32(points.count)
                        points.append(UInt8(truncatingIfNeeded: list[i].points.count)); points.append(contentsOf: list[i].points)
                    }
                    i &+= 1
                }
                nodes[node].first = UInt32(nodes.count)
                while i < words.upperBound {
                    let c = list[i].letters[depth], start = i
                    while i < words.upperBound, list[i].letters[depth] == c { i &+= 1 }
                    nodes[node].letters[Int(c &>> 6)] |= 1 &<< UInt64(c & 63)
                    next.append((nodes.count, start..<i))
                    nodes.append(Node())
                }
            }
            level = next; depth &+= 1
        }
        for word in exceptions.unicodeScalars.split(whereSeparator: { $0.value <= 0x20 || $0.value == 0xA0 }) {
            var letters: [UInt32] = [], places: [Int] = []
            for c in word { if c == "-" { places.append(letters.count) } else { letters.append(c.value) } }
            self.exceptions[letters] = places
        }
    }

    func places(in word: [UInt32]) -> [Int] {
        if !exceptions.isEmpty, let known = exceptions[word] { return known }
        let text = [numbers[0x2E]] + word.map { numbers[$0] } + [numbers[0x2E]]
        var best = [UInt8](repeating: 0, count: text.count &+ 1)
        for start in text.indices {
            var node = 0, i = start
            while i < text.count, let c = text[i] {
                let n = nodes[node], word = Int(c &>> 6), bit: UInt64 = 1 &<< UInt64(c & 63)
                if n.letters[word] & bit == 0 { break }
                node = Int(n.first) &+ (n.letters[word] & (bit &- 1)).nonzeroBitCount &+ (word == 1 ? n.letters[0].nonzeroBitCount : 0)
                i &+= 1
                let p = Int(nodes[node].points)
                if p != 0 { for k in 0..<Int(points[p]) { best[start &+ k] = max(best[start &+ k], points[p &+ 1 &+ k]) } }
            }
        }
        return (1..<max(word.count, 1)).filter { best[$0 &+ 1] & 1 == 1 }
    }
}

extension Paragraph {
    /// Calls `found` with the places in a range where words may be divided.
    func forEachDivision(in range: Range<Int>, _ found: (Int) -> Void) {
        var i = range.lowerBound
        func isLetter(_ i: Int) -> Bool { let g = ShapingProperties(text[i]).generalCategory; return g.isLetter || g.isMark }
        while i < range.upperBound {
            if !isLetter(i) { i &+= 1; continue }
            let start = i
            while i < range.upperBound, isLetter(i) { i &+= 1 }
            // Whoever wrote soft hyphens knows better.
            if i < range.upperBound && text[i] == 0xAD || start > 0 && text[start &- 1] == 0xAD { continue }
            let s = styles[styleIndex(at: start)]
            if s.isUnbreakable { continue }
            guard let h = style.hyphenators.first(where: { s.language == .none || s.language.isOrRefines($0.language) }) else { continue }
            for k in h.places(in: text.scalars(start..<i)) where text.boundary(start &+ k).contains(.grapheme) { found(start &+ k) }
        }
    }
}
