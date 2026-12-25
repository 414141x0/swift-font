// FontBench/Phrases.swift
// Prints phrases, and how long finding them takes.

import FontPhrases
import FontUnicode

func showPhrases(_ name: String, _ path: String, iterations: Int) {
    let models: [String: PhraseModel] = [
        "ja": .japanesePhrases, "ja_word": .japaneseWords, "zh-hans": .simplifiedChinese, "zh-hant": .traditionalChinese, "th": .thai,
    ]
    if name == "words" { showWords(path, iterations: iterations); return }
    guard let model = models[name], let bytes = loadFile(path) else { print("no such model or file"); return }
    let lines = bytes.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self).unicodeScalars.map(\.value) }
    if iterations > 0 {
        var best = Duration.seconds(1000), found = 0
        for _ in 0..<iterations {
            best = min(best, ContinuousClock().measure {
                found = 0
                for line in lines { let s = line.span; model.forEachBoundary(in: s, 0..<s.count) { _ in found += 1 } }
            })
        }
        let n = lines.reduce(0) { $0 + $1.count }
        print("\(n) characters, \(found) boundaries, \(Double(best.components.attoseconds) / 1e9 / Double(n)) ns per character")
        return
    }
    for line in lines {
        let graphemes = TextSegmentation.boundaries(in: line.span, .grapheme)
        var out = String.UnicodeScalarView(), at = 0
        func copy(to end: Int) { while at < end { out.append(Unicode.Scalar(line[at])!); at += 1 } }
        model.forEachBoundary(in: line.span, 0..<line.count) { if graphemes[$0].contains(.grapheme) { copy(to: $0); out.append("▁") } }
        copy(to: line.count)
        print(String(out))
    }
}

/// Where lines can break according to everything we have, or how long finding that takes.
private func showWords(_ path: String, iterations: Int) {
    guard let bytes = loadFile(path) else { print("no such file"); return }
    let lines = bytes.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self).unicodeScalars.map(\.value) }
    func find(_ line: [UInt32]) -> [TextBoundary] {
        var out = TextSegmentation.boundaries(in: line.span, [.grapheme, .line])
        PhraseModels.standard.refine(&out, in: line.span, .line) { _ in nil }
        return out
    }
    if iterations > 0 {
        var best = Duration.seconds(1000)
        for _ in 0..<iterations { best = min(best, ContinuousClock().measure { for line in lines { _ = find(line) } }) }
        let n = lines.reduce(0) { $0 + $1.count }
        print("\(n) characters, \(Double(best.components.attoseconds) / 1e9 / Double(n)) ns per character")
        return
    }
    for line in lines { print(find(line).enumerated().filter { $0.offset > 0 && $0.element.contains(.line) }.map { "\($0.offset)" }.joined(separator: " ")) }
}
