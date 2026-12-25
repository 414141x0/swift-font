// The conformance files that Unicode publishes, run in full.

import Foundation
import Testing
import FontCore
import FontUnicode

private func lines(_ file: String) throws -> [Substring] {
    try String(contentsOf: Samples.url("Unicode/" + file), encoding: .utf8)
        .split(separator: "\n").filter { !$0.hasPrefix("#") }
}

private func scalars(_ field: Substring) -> [UInt32] {
    field.split(separator: " ").compactMap { UInt32($0, radix: 16) }
}

@Suite("Unicode conformance")
struct UnicodeConformanceTests {
    @Test("Boundaries", arguments: [
        ("GraphemeBreakTest.txt", TextBoundary.grapheme), ("WordBreakTest.txt", .word),
        ("SentenceBreakTest.txt", .sentence), ("LineBreakTest.txt", .line),
    ])
    func boundaries(file: String, kind: TextBoundary) throws {
        var count = 0
        for line in try lines(file) {
            var text: [UInt32] = [], expected: [Bool] = []
            for token in line.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace) {
                if token == "÷" { expected.append(true) } else if token == "×" { expected.append(false) }
                else if let u = UInt32(token, radix: 16) { text.append(u) }
            }
            let actual = TextSegmentation.boundaries(in: text.span, kind).map { $0.contains(kind) }
            #expect(actual == expected, "\(file): \(line)")
            count += 1
        }
        #expect(count > 100)
    }

    /// Compares levels and visual order with a test's, in which `x` marks characters that rule X9 removes.
    private func matches(_ paragraph: BidiParagraph, _ levels: [Substring], _ order: [Int]) -> Bool {
        guard levels.count == paragraph.levels.count else { return false }
        let visible = levels.indices.filter { levels[$0] != "x" }
        guard visible.allSatisfy({ UInt8(levels[$0]) == paragraph.levels[$0] }) else { return false }
        let kept = visible.map { paragraph.levels[$0] }
        return BidiParagraph.visualOrder(levels: kept.span).map { visible[$0] } == order
    }

    @Test("Bidirectional classes")
    func bidiClasses() throws {
        let names = "L R AL EN ES ET AN CS NSM BN B S WS ON LRE LRO RLE RLO PDF LRI RLI FSI PDI".split(separator: " ")
        var levels: [Substring] = [], order: [Int] = [], failures = 0, count = 0
        var paragraph = BidiParagraph()
        for line in try lines("BidiTest.txt") {
            if line.hasPrefix("@Levels:") { levels = line.dropFirst(8).split(whereSeparator: \.isWhitespace); continue }
            if line.hasPrefix("@Reorder:") {
                order = line.dropFirst(9).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
                continue
            }
            let fields = line.split(separator: ";")
            let bits = try #require(Int(fields[1].trimmingCharacters(in: .whitespaces), radix: 16))
            let classes = fields[0].split(separator: " ").compactMap { name in
                names.firstIndex(of: name).flatMap { BidiClass(rawValue: UInt8($0)) }
            }
            for (bit, direction) in [(1, Direction.invalid), (2, .leftToRight), (4, .rightToLeft)] where bits & bit != 0 {
                paragraph.resolve(classes: classes.span, baseDirection: direction)
                if !matches(paragraph, levels, order) { failures += 1 }
                count += 1
            }
        }
        #expect(failures == 0 && count > 700_000)
    }

    @Test("Bidirectional characters")
    func bidiCharacters() throws {
        var paragraph = BidiParagraph(), failures = 0, count = 0
        for line in try lines("BidiCharacterTest.txt") {
            let f = line.split(separator: ";", omittingEmptySubsequences: false)
            let text = scalars(f[0])
            paragraph.resolve(text.span, baseDirection: f[1] == "0" ? .leftToRight : f[1] == "1" ? .rightToLeft : .invalid)
            let order = f[4].split(separator: " ").compactMap { Int($0) }
            if !matches(paragraph, f[3].split(separator: " "), order) || UInt8(f[2]) != paragraph.baseLevel { failures += 1 }
            count += 1
        }
        #expect(failures == 0 && count > 90_000)
    }

    @Test("Normalization")
    func normalization() throws {
        func decomposed(_ text: [UInt32]) -> [UInt32] {
            var out: [UInt32] = []
            func add(_ c: UInt32) {
                guard ShapingProperties(c).hasCanonicalDecomposition, let d = CanonicalMappings.decompose(c) else { return out.append(c) }
                add(d.first)
                if d.second != 0 { add(d.second) }
            }
            text.forEach(add)
            for i in out.indices.dropFirst() {
                let k = ShapingProperties(out[i]).combiningClass
                var j = i
                while k != 0, j > 0, ShapingProperties(out[j - 1]).combiningClass > k { out.swapAt(j, j - 1); j -= 1 }
            }
            return out
        }
        func composed(_ text: [UInt32]) -> [UInt32] {
            var out: [UInt32] = [], starter: Int?, last: UInt8 = 0
            for c in decomposed(text) {
                let k = ShapingProperties(c).combiningClass
                if let s = starter, last < k || last == 0 && s == out.count - 1, let both = CanonicalMappings.compose(out[s], c) {
                    out[s] = both
                    continue
                }
                if k == 0 { starter = out.count }
                last = k
                out.append(c)
            }
            return out
        }
        for line in try lines("NormalizationTest.txt") where !line.hasPrefix("@") {
            let f = line.split(separator: ";").prefix(3).map(scalars)
            #expect(composed(f[0]) == f[1] && decomposed(f[0]) == f[2], "\(line.prefix(60))")
        }
    }
}
