// FontLayout/LanguageCharacters.swift
// The characters that languages are written with, to tell which fonts can write them.

import FontCore
import FontShaper

/// What it takes to write a language: letters, vowel signs and the like, but no digits or punctuation.
public struct LanguageCharacters: Sendable {
    public let characters: CharacterCoverage

    /// `nil` for languages that nothing is known about. `sr-Latn-RS` is as good as `sr-Latn`.
    public init?(_ language: LanguageTag) {
        // Where Chinese is written in traditional characters, tags often leave that out.
        let isTraditional = ["zh-tw", "zh-hk", "zh-mo"].contains { language.isOrRefines(LanguageTag($0)) }
        let wanted = isTraditional ? LanguageTag("zh-hant") : language
        var best: (index: Int, length: Int)?
        Self.forEachName { i, name, length in if wanted.isOrRefines(name), length > best?.length ?? 0 { best = (i, length) } }
        guard let best else { return nil }
        self.init(at: best.index)
    }

    private init(at index: Int) {
        let start = Int(LanguageData.starts[index])
        characters = CharacterCoverage(packed: LanguageData.characters.span.extracting(start..<start &+ Int(LanguageData.lengths[index])))
    }

    /// All languages that something is known about.
    public static var languages: [LanguageTag] {
        var out: [LanguageTag] = []
        forEachName { _, name, _ in out.append(name) }
        return out
    }
    /// The languages whose characters are all there.
    public static func languages(writtenWith coverage: CharacterCoverage) -> [LanguageTag] {
        var out: [LanguageTag] = []
        forEachName { i, name, _ in if Self(at: i).characters.isSubset(of: coverage) { out.append(name) } }
        return out
    }

    private static func forEachName(_ body: (_ index: Int, _ name: LanguageTag, _ length: Int) -> Void) {
        var i = 0, name: [UInt8] = []
        for k in 0...LanguageData.names.count {
            let c = k < LanguageData.names.count ? LanguageData.names[k] : 0x20
            if c != 0x20 { name.append(c); continue }
            body(i, LanguageTag(name.span), name.count)
            i &+= 1; name.removeAll(keepingCapacity: true)
        }
    }
}

extension FontLibrary {
    /// A small set of fonts that together can write all the `languages`, and the characters that none has.
    ///
    /// The font that adds most comes first. One of `preferred` is taken if it adds as much as any other. The smallest set
    /// of all would take forever to find; this one is rarely larger.
    public func fonts(
        covering languages: [LanguageTag], _ query: FontQuery = FontQuery(), preferred: [String] = [], coverage: (Int) -> CharacterCoverage
    ) -> (fonts: [FontMatch], missing: CharacterCoverage) {
        var missing = CharacterCoverage()
        for l in languages { if let c = LanguageCharacters(l) { missing.formUnion(c.characters) } }
        // One font of each family, which has what the others have.
        var candidates: [(match: FontMatch, rank: Int, coverage: CharacterCoverage)] = [], seen: Set<Int> = []
        for i in fonts.indices where fonts[i].isDrawable && !fonts[i].hasColor && !fonts[i].isHidden {
            guard let m = match(family: fonts[i].family, query), seen.insert(m.index).inserted else { continue }
            let names = fonts[m.index].names
            candidates.append((m, preferred.firstIndex { names.contains(FamilyName($0)) } ?? preferred.count, coverage(m.index)))
        }
        var chosen: [FontMatch] = []
        while !missing.isEmpty {
            var best: (index: Int, gain: Int)?
            for (i, c) in candidates.enumerated() {
                let gain = c.coverage.count(in: missing)
                guard gain > 0 else { continue }
                // Among equals, the plainest wins: the one closest to the wanted style, and then with the fewest extras.
                if let b = best {
                    let o = candidates[b.index]
                    if gain != b.gain { if gain < b.gain { continue } }
                    else if c.rank != o.rank { if c.rank > o.rank { continue } }
                    else {
                        let d = distance(c.match, query), e = distance(o.match, query)
                        if d != e ? d > e : c.coverage.count >= o.coverage.count { continue }
                    }
                }
                best = (i, gain)
            }
            guard let best else { break }
            missing.subtract(candidates[best.index].coverage)
            chosen.append(candidates[best.index].match)
        }
        return (chosen, missing)
    }
}
