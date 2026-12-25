// FontRules/FontMatching.swift
// Finds the fonts that come closest to a request.

import FontCore
import FontShaper

extension FontSet {
    /// The best font for a request that `rules` have prepared, as it is to be used: with what was asked for where the font leaves a choice, and the rules for fonts applied.
    public func match(_ request: FontPattern, _ rules: FontRules) -> FontPattern? {
        if isEmpty { return nil }
        // What matters most decides. Only between fonts that are equally good does the next count.
        var left = Array(0..<UInt32(truncatingIfNeeded: count)), next: [UInt32] = [], scores: [Int: Double] = [:]
        for p in parts(of: request) {
            guard let c = column(p.property) else { continue }
            var known = [Double](repeating: .nan, count: columns[c].values.count), best = Double.infinity
            next.removeAll(keepingCapacity: true)
            let families = p.property == .family ? familyDistances(request, isWeak: p.isWeak, known.count) : []
            for i in left {
                let n = Int(columns[c].numbers[Int(i)])
                var d = known[n]
                if d.isNaN { d = n == 0 ? 0 : families.isEmpty ? p.distance(columns[c].values[n]) : families[n]; known[n] = d }
                if d < best { best = d; next.removeAll(keepingCapacity: true) }
                if d == best { next.append(i) }
            }
            scores[p.rank] = best
            swap(&left, &next)
        }
        var font = self[Int(left[0])]
        for e in font.elements where e.property.comparison != .none {
            let binding = scores[e.property.rank, default: 0] < 1000 ? ValueBinding.strong : .weak
            font[entries: e.property] = e.entries.map { .init(value: $0.value, binding: binding) }
        }
        return Self.render(font, for: request, rules)
    }

    /// All fonts, best first, as descriptions of what there is. `render` makes them ready for use.
    ///
    /// Each language that was asked for moves the first font that has it to the front.
    /// If `isTrimmed`, only those that have characters which none before them has.
    public func sorted(for request: FontPattern, isTrimmed: Bool = true) -> [FontPattern] {
        let order = ranking(for: request)
        guard isTrimmed, let c = column(.characters) else { return order.map { self[$0.index] } }
        var out: [FontPattern] = [], seen = CharacterCoverage(), isDone = [Bool](repeating: false, count: columns[c].values.count)
        for r in order {
            let n = Int(columns[c].numbers[r.index])
            if isDone[n] { continue }
            isDone[n] = true
            guard case .characters(let new)? = columns[c].values[n].first?.value, out.isEmpty || !new.isSubset(of: seen) else { continue }
            seen.formUnion(new)
            out.append(self[r.index])
        }
        return out
    }

    /// All fonts, best first. Those that fit equally well have the same `place`.
    package func ranking(for request: FontPattern) -> [(index: Int, place: Int)] {
        // Languages and the order matter below, even if nobody asked for them.
        var parts = parts(of: request)
        for p in [FontProperty.languages, .order] where !parts.contains(where: { $0.property == p }) {
            parts.insert(Part(property: p, rank: p.rank, isWeak: false, wanted: []), at: partitionPoint(parts.count) { parts[$0].rank < p.rank })
        }
        let width = parts.count, language = parts.firstIndex { $0.property == .languages }!, order = parts.firstIndex { $0.property == .order }!
        /// A row for each font.
        var scores = [Double](repeating: 0, count: count * width)
        for (k, p) in parts.enumerated() {
            guard let c = column(p.property) else { continue }
            let all = p.property == .family ? familyDistances(request, isWeak: p.isWeak, columns[c].values.count) : columns[c].values.map { $0.isEmpty || p.wanted.isEmpty ? 0 : p.distance($0) }
            for i in 0..<count { scores[i &* width &+ k] = all[Int(columns[c].numbers[i])] }
        }
        if prefersOwn { for i in 0..<systemCount { scores[i * width + order] += 1000 } }
        func isLess(_ a: Int, _ b: Int) -> Bool? {
            for k in 0..<width { let x = scores[a &* width &+ k], y = scores[b &* width &+ k]; if x != y { return x < y } }
            return nil
        }
        var all = Array(0..<count)
        all.sort { isLess($0, $1) ?? ($0 < $1) }
        var missing = request[.languages]
        for i in all {
            var isUseful = false
            if !missing.isEmpty, scores[i * width + language] < 2000, let c = column(.languages), let v = columns[c].values[Int(columns[c].numbers[i])].first?.value,
               let k = missing.firstIndex(where: { compare(.languages, $0, v).distance < 2 }) { missing.remove(at: k); isUseful = true }
            if !isUseful { scores[i * width + language] = 10000 }
        }
        all.sort { isLess($0, $1) ?? ($0 < $1) }
        var place = 0
        return all.indices.map { k in
            if k > 0, isLess(all[k - 1], all[k]) != nil { place = k }
            return (all[k], place)
        }
    }

    // MARK: - Making it ready

    /// What to do with a font to get what was asked for: the best of its values, settings for its axes, and what else the request
    /// says, with the rules for fonts applied.
    public static func render(_ font: FontPattern, for request: FontPattern, _ rules: FontRules) -> FontPattern {
        var out = FontPattern(), variations = ""
        let isVariable = font.flag(.variable) == true
        for e in font.elements where e.property.namedProperty == nil || !font.has(e.property.namedProperty!) {
            let p = e.property
            if let l = p.languageProperty, font.has(l) {
                var names = e.entries, languages = font[entries: l]
                if request.has(l) {
                    let i = bestValue(.languages, request[entries: l], languages).index
                    if i < names.count { names.insert(names.remove(at: i), at: 0) }
                    if i < languages.count { var v = languages.remove(at: i); v.binding = .strong; languages.insert(v, at: 0) }
                }
                out[entries: p] = names; out[entries: l] = languages
            } else if request.has(p) {
                let v = p.comparison == .none ? e.entries[0].value : bestValue(p.comparison, request[entries: p], e.entries).value
                out[p] = [v]
                if isVariable, case .range = e.entries[0].value, let n = v.number, let tag = p == .weight ? "wght" : p == .width ? "wdth" : p == .size ? "opsz" : nil {
                    if !variations.isEmpty { variations += "," }
                    variations += tag + "=" + shortText(p == .weight ? (RuleWeight.toOpenType(n.rounded(.towardZero)) + 0.5).rounded(.down) : n)
                }
            } else { out[entries: p] = e.entries }
        }
        for e in request.elements where !font.has(e.property) && e.property.namedProperty == nil { out[entries: e.property] = e.entries }
        if !variations.isEmpty { out[.fontVariations] = [.text(out.text(.fontVariations).map { variations + "," + $0 } ?? variations)] }
        rules.apply(to: &out, .font, request: request)
        return out
    }
}

// MARK: - Distances

private let farAway = 1e99

/// Something that a request asks for, and how much it matters.
private struct Part {
    let property: FontProperty, rank: Int, isWeak: Bool
    let wanted: [FontPattern.Entry]

    func distance(_ theirs: [FontPattern.Entry]) -> Double {
        let isPlain = property.rank == property.weakRank, b = bestValue(property.comparison, wanted, theirs, stopsEarly: isPlain)
        return isPlain ? b.best : isWeak ? b.weak : b.strong
    }
}

extension FontSet {
    /// What to compare, most important first.
    private func parts(of request: FontPattern) -> [Part] {
        var out: [Part] = []
        for e in request.elements where e.property.comparison != .none {
            let p = e.property
            out.append(Part(property: p, rank: p.rank, isWeak: false, wanted: e.entries))
            if p.weakRank != p.rank { out.append(Part(property: p, rank: p.weakRank, isWeak: true, wanted: e.entries)) }
        }
        return out.sorted { $0.rank < $1.rank }
    }

    /// For each value of families, where in the request the first of them is that is asked for as strongly.
    private func familyDistances(_ request: FontPattern, isWeak: Bool, _ count: Int) -> [Double] {
        var out = [Double](repeating: farAway, count: count)
        out[0] = 0
        for (i, e) in request[entries: .family].enumerated() where (e.binding == .weak) == isWeak {
            guard case .text(let s) = e.value, let all = families[FoldedText(s, skipsBlanks: true)] else { continue }
            for n in all { out[Int(n)] = Swift.min(out[Int(n)], Double(i)) }
        }
        return out
    }
}

/// The value of a font that is closest to one of the values asked for, and how close.
private func bestValue(
    _ comparison: FontProperty.Comparison, _ wanted: [FontPattern.Entry], _ theirs: [FontPattern.Entry], stopsEarly: Bool = true
) -> (value: PatternValue, index: Int, best: Double, strong: Double, weak: Double) {
    var out = (value: theirs.first?.value ?? .none, index: 0, best: farAway, strong: farAway, weak: farAway)
    for (j, w) in wanted.enumerated() {
        for (k, t) in theirs.enumerated() {
            let c = compare(comparison, w.value, t.value)
            var v = c.distance * 1000 + Double(j * 100)
            if case .text = t.value { v += Double(k) }
            if v < out.best { out.value = c.value; out.best = v; out.index = k }
            if stopsEarly { if out.best < 1000 { return out } }
            else if w.binding == .strong { out.strong = min(out.strong, v) } else { out.weak = min(out.weak, v) }
        }
    }
    return out
}

/// How far apart two values are, and what to use of the second.
private func compare(_ comparison: FontProperty.Comparison, _ a: PatternValue, _ b: PatternValue) -> (distance: Double, value: PatternValue) {
    switch (comparison, a, b) {
    case (.equal, _, _): if let x = a.number, let y = b.number { return (x == y ? 0 : 1, b) }
    case (.number, _, _): if let x = a.number, let y = b.number { return (abs(x - y), b) }
    case (.text, .text(let x), .text(let y)): return (isSame(x, y) ? 0 : 1, b)
    case (.family, .text(let x), .text(let y)): return (isSame(x, y, skipsBlanks: true) ? 0 : 1, b)
    case (.postScript, .text(let x), .text(let y)):
        // How much of the names is the same from the start.
        func plain(_ s: String) -> [UInt8] { Array(s.utf8.lazy.map { $0 &- 0x41 < 26 ? $0 | 0x20 : $0 }) }
        let x = plain(x), y = plain(y), length = max(x.count, y.count)
        func isMark(_ c: UInt8) -> Bool { c == 0x20 || c == 0x2D || c == 0x2C }
        if length == 0 { return (0, b) }
        if let p = x.first, let q = y.first, p != q, p != 0x20, q != 0x20 { return (1, b) }
        var i = 0, k = 0
        while true {
            while i < x.count, isMark(x[i]) { i += 1 }
            while k < y.count, isMark(y[k]) { k += 1 }
            guard i < x.count, k < y.count, x[i] == y[k] else { break }
            i += 1; k += 1
        }
        return (Double(length - i) / Double(length), b)
    case (.languages, .languages(let x), .languages(let y)): return (Double(x.match(y).rawValue), b)
    case (.languages, .languages(let x), .text(let y)): return (Double(x.match(y).rawValue), b)
    case (.languages, .text(let x), .languages(let y)): return (Double(y.match(x).rawValue), b)
    case (.languages, .text(let x), .text(let y)): return (Double(LanguageSet.compare(x, y).rawValue), b)
    case (.flag, .flag(let x), .flag(let y)): return ((x.rawValue ^ y.rawValue) == 1 ? 1 : 0, .flag(y == .any ? x : y))
    case (.characters, .characters(let x), .characters(let y)): return (Double(x.count - y.count(in: x)), b)
    case (.range, _, _), (.size, _, _):
        guard let x = a.range, let y = b.range else { break }
        let isApart = x.high < y.low || y.high < x.low, distance = isApart ? min(abs(y.low - x.high), abs(x.low - y.high)) : 0
        // The size that was asked for is what one gets. Of two ranges that meet there, the one that starts with it fits better.
        if comparison == .size { return (!isApart && y.low != y.high && x.low == y.high ? 1e-15 : distance, .number((x.low + x.high) / 2)) }
        return (distance, .number(x.high < y.low ? y.low : y.high < x.low ? y.high : (max(x.low, y.low) + min(x.high, y.high)) / 2))
    case (.file, .text(let x), .text(let y)): return (x == y ? 0 : isSame(x, y) ? 1 : isMatch(y, glob: x) ? 2 : 3, b)
    default: break
    }
    return (0, b)
}
