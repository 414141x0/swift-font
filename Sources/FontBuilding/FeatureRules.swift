// FontBuilding/FeatureRules.swift
// Rules of a feature file while it is being read: which ones go together, and what has to wait for the end.

import FontCore

/// One lookup that is being put together.
struct FeatureRules {
    enum Kind { case substitute, choose, context, contextOfPositions, fromEnd, move, pairs, connect, attach, attachToLigatures, attachToMarks }
    /// Which glyphs the rules see.
    struct Sight: Equatable { var skips: GlyphLookup.Skipped = [], isRightToLeft = false, marks: [String]? }
    /// Groups that go into one grid, as long as they are the same or have nothing in common.
    struct Grid {
        var rules: [GlyphPair] = []
        private var places: [[[String]]: Int] = [:], groups: [Set<[String]>] = [[], []], members: [Set<String>] = [[], []]
        func takes(_ p: GlyphPair) -> Bool {
            for (i, g) in [p.first, p.second].enumerated() where !groups[i].contains(g) { if g.contains(where: { members[i].contains($0) }) { return false } }
            return true
        }
        mutating func add(_ p: GlyphPair) {
            for (i, g) in [p.first, p.second].enumerated() where groups[i].insert(g).inserted { members[i].formUnion(g) }
            if let n = places.updateValue(rules.count, forKey: [p.first, p.second]) { places[[p.first, p.second]] = n; rules[n] = p } else { rules.append(p) }
        }
    }

    var name: String, kind: Kind, sight: Sight
    /// Whether it does something with several glyphs, or makes several.
    var joins = false, splits = false
    var substitutions: [(from: [String], to: [String])] = [], places: [[String]: Int] = [:], breaks: [Int] = []
    var choices: [String: [String]] = [:]
    var contexts: [ContextRule] = [], fromEnd: [GlyphRule] = []
    /// Rules that were made for those in context, and can take more.
    var children: [Int] = []
    var moves: [String: GlyphMove] = [:]
    var pairs: [GlyphPair] = [], known = Set<[String]>(), grids: [[Grid]] = [[]]
    /// Only those of the same part hold on to each other.
    var ends: [(entry: [String: DesignPoint], exit: [String: DesignPoint])] = [([:], [:])]
    var groups: [String] = [], bases: [String: [[String: DesignPoint]]] = [:]

    init(_ name: String, _ kind: Kind, _ sight: Sight) { self.name = name; self.kind = kind; self.sight = sight }

    func has(_ from: [String], _ to: [String]) -> Bool? { places[from].map { substitutions[$0].to == to } }

    mutating func addBreak() {
        children = []
        if breaks.last != substitutions.count { breaks.append(substitutions.count) }
        if !grids.last!.isEmpty { grids.append([]) }
        if !ends.last!.entry.isEmpty || !ends.last!.exit.isEmpty { ends.append(([:], [:])) }
    }

    mutating func add(_ p: GlyphPair, isGroup: Bool) {
        if !isGroup { if known.insert([p.first[0], p.second[0]]).inserted { pairs.append(p) }; return }
        // Two single glyphs written as groups don't go before groups that were there earlier.
        if p.first.count == 1, p.second.count == 1, grids.contains(where: { $0.contains { $0.rules.contains { ($0.first.count > 1 || $0.second.count > 1) && $0.first.contains(p.first[0]) && $0.second.contains(p.second[0]) } } }) { return }
        let n = grids.count &- 1
        if grids[n].isEmpty || !grids[n][grids[n].count &- 1].takes(p) { grids[n].append(Grid()) }
        grids[n][grids[n].count &- 1].add(p)
    }

    /// The finished lookups. Most often it is one.
    func finished(_ marks: [String: [String: MarkAnchor]]) -> [GlyphLookup] {
        var rules: [[GlyphRule]] = []
        switch kind {
        case .substitute:
            // One after the other if there is no way to have all in one.
            func form(_ s: (from: [String], to: [String])) -> Int { s.from.count > 1 ? 4 : s.to.count != 1 ? 2 : 1 }
            let hasMany = substitutions.contains { form($0) == 2 }, hasLigatures = substitutions.contains { form($0) == 4 }
            var last = 0, i = 0
            func kind(_ i: Int) -> Int { hasMany && hasLigatures ? form(substitutions[i]) : hasMany ? 2 : hasLigatures ? 4 : 1 }
            while i < substitutions.count {
                let f = kind(i)
                var k = i &+ 1
                while k < substitutions.count, kind(k) == f, f != 4 || !breaks.contains(k) { k &+= 1 }
                let part = substitutions[i..<k]
                if f != last { rules.append([]); last = f }
                let rule: GlyphRule = switch f {
                case 1: .replace(Dictionary(uniqueKeysWithValues: part.map { ($0.from[0], $0.to[0]) }))
                case 2: .split(Dictionary(uniqueKeysWithValues: part.map { ($0.from[0], $0.to) }))
                default: .join(Dictionary(uniqueKeysWithValues: part.map { ($0.from, $0.to[0]) }))
                }
                rules[rules.count &- 1].append(rule)
                i = k
            }
        case .choose: rules = [[.choose(choices)]]
        case .context, .contextOfPositions: rules = [[.inContext(contexts)]]
        case .fromEnd: rules = [fromEnd]
        case .move: rules = [[.move(moves)]]
        case .pairs:
            var all: [GlyphRule] = pairs.isEmpty ? [] : [.pairs(pairs)]
            for part in grids {
                var list: [GlyphPair] = []
                for g in part {
                    let isMoving = g.rules.contains { $0.secondMove != nil }
                    for var p in g.rules { if isMoving && p.secondMove == nil { p.secondMove = GlyphMove() }; list.append(p) }
                }
                if !list.isEmpty { all.append(.pairs(list)) }
            }
            rules = [all]
        case .connect: rules = [ends.filter { !$0.entry.isEmpty || !$0.exit.isEmpty }.map { .connect(entry: $0.entry, exit: $0.exit) }]
        case .attach, .attachToLigatures, .attachToMarks:
            var own: [String: MarkAnchor] = [:]
            for g in groups { for (glyph, a) in marks[g] ?? [:] { own[glyph] = a } }
            func first() -> [String: [String: DesignPoint]] { bases.mapValues { $0.first ?? [:] } }
            rules = [[kind == .attach ? .attach(own, to: first()) : kind == .attachToMarks ? .attachToMarks(own, to: first()) : .attachToLigatures(own, to: bases)]]
        }
        return rules.enumerated().compactMap { i, r in
            guard let f = r.first else { return nil }
            var l = GlyphLookup(f, skips: sight.skips, marks: sight.marks, isRightToLeft: sight.isRightToLeft)
            l.more = Array(r.dropFirst())
            l.name = i == 0 ? name : name + "/" + String(i &+ 1)
            return l
        }
    }

    /// What people can choose instead of glyphs.
    func alternates(_ all: [FeatureRules], _ numbers: [String: Int], _ found: inout [String: [String]], depth: Int = 0) {
        func add(_ g: String, _ others: [String]) { for o in others where found[g]?.contains(o) != true { found[g, default: []].append(o) } }
        for s in substitutions where s.from.count == 1 && s.to.count == 1 { add(s.from[0], s.to) }
        for (g, c) in choices { add(g, c) }
        for r in contexts where depth < 8 { for s in r.steps { if case .sameAs(let n) = s.lookup.rule, let k = numbers[n] { all[k].alternates(all, numbers, &found, depth: depth &+ 1) } } }
    }
}
