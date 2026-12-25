// FontBuilding/ContextWriter.swift
// Rules that depend on the glyphs around, in whichever of three formats is the smallest.

import FontSubsetter

/// Rules of one lookup, first come, first served.
///
/// Each can be a subtable that says which glyphs can be at each place. Several that follow each other can also share a subtable, in
/// which places are glyphs, or classes of glyphs that don't overlap.
struct ContextWriter {
    typealias ID = TableGraph.ID
    /// Glyphs before, at and after the place, each as the number of a list in `sets`. Those before are listed from the place on.
    private struct Rule {
        var sides: [[Int]], steps: [(place: Int, lookup: Int)]
        var count: Int { sides[0].count &+ sides[1].count &+ sides[2].count }
    }
    private let isChained: Bool
    private var rules: [Rule] = []
    /// Lists of glyphs, and how many bytes one takes as a coverage table and as a class.
    private var sets: [(glyphs: [Int], coverage: Int, ranges: Int)] = [], numbers: [[Int]: Int] = [:]

    /// `isChained` says whether some rule of the lookup looks at what is before or after.
    init(isChained: Bool) { self.isChained = isChained }

    mutating func add(before: [[Int]], _ glyphs: [[Int]], after: [[Int]], _ steps: [(place: Int, lookup: Int)]) {
        func number(_ g: [Int]) -> Int {
            if let n = numbers[g] { return n }
            let ranges = g.indices.count { $0 == 0 || g[$0 &- 1] &+ 1 != g[$0] } &* 6
            sets.append((g, 4 &+ min(ranges, g.count &* 2), ranges)); numbers[g] = sets.count &- 1
            return sets.count &- 1
        }
        rules.append(Rule(sides: [before, glyphs, after].map { $0.map(number) }, steps: steps))
    }

    /// The subtables. Those with one rule each are the measure: nothing else may take more.
    func write(_ graph: inout TableGraph) -> [ID] {
        let plain = rules.map { single($0, &graph) }
        var best: [ID] = [], i = 0
        while i < rules.count {
            var end = i &+ 1, format = 3, saved = 0
            for f in [1, 2] {
                var run = Run(format: f, isChained: isChained), k = i
                while k < rules.count, k &- end < 100, run.add(rules[k], sets), run.size < 40_000 {
                    k &+= 1
                    if run.saved > saved { saved = run.saved; end = k; format = f }
                }
            }
            switch format {
            case 1: best.append(byGlyph(rules[i..<end], &graph))
            case 2: best.append(byClass(rules[i..<end], &graph))
            default: best.append(plain[i])
            }
            i = end
        }
        // Subtables can share what they point to, which only shows once they are written.
        func root(_ all: [ID]) -> ID { var d = Draft(); for s in all { d.link(s) }; return graph.add(d) }
        let sizes = graph.sizes([root(plain), root(best)])
        return sizes[1] < sizes[0] ? best : plain
    }

    // MARK: - Sizes

    /// How much room rules take together, and how much one by one.
    private struct Run {
        let format: Int, isChained: Bool
        private(set) var size: Int
        private var apart = 0, seen = Set<Int>(), firsts = Set<Int>(), owners: [[Int: Int]] = [[:], [:], [:]]
        private var covered = 0, ranges = [0, 0, 0], low = [Int.max, .max, .max], high = [-1, -1, -1]
        init(format: Int, isChained: Bool) { self.format = format; self.isChained = isChained; size = format == 1 ? 12 : isChained ? 20 : 14 }

        /// Class tables come in two forms.
        private var classes: Int { (isChained ? 0..<3 : 1..<2).reduce(0) { $0 &+ 4 &+ min(ranges[$1], high[$1] < 0 ? 0 : 2 &+ (high[$1] &- low[$1] &+ 1) &* 2) } }
        var saved: Int { apart &- size &- (format == 2 ? classes : 0) }

        /// Adds a rule, if it can be in the same subtable.
        mutating func add(_ r: Rule, _ sets: [(glyphs: [Int], coverage: Int, ranges: Int)]) -> Bool {
            let own = (isChained ? 8 : 4) &+ (r.count &- 1) &* 2 &+ r.steps.count &* 4, first = r.sides[1][0]
            for s in r.sides { for n in s where sets[n].glyphs.isEmpty { return false } }
            if format == 1 {
                // A place with several glyphs takes a rule for each. At the first one, they share it.
                var ways = 1
                for (k, s) in r.sides.enumerated() { for (i, n) in s.enumerated() where k != 1 || i > 0 { ways &*= sets[n].glyphs.count; if ways > 16 { return false } } }
                for g in sets[first].glyphs { if firsts.insert(g).inserted { size &+= 6 }; size &+= ways &* 2 }
                size &+= ways &* own
            } else {
                for (k, s) in r.sides.enumerated() {
                    for n in s where owners[k][sets[n].glyphs[0]] != n {
                        for g in sets[n].glyphs where owners[k].updateValue(n, forKey: g) != nil { return false }
                        ranges[k] &+= sets[n].ranges; low[k] = min(low[k], sets[n].glyphs.first!); high[k] = max(high[k], sets[n].glyphs.last!)
                    }
                }
                if firsts.insert(first).inserted { size &+= 4 &+ sets[first].coverage &- 4 }
                size &+= 2 &+ own
            }
            apart &+= (isChained ? 12 : 8) &+ r.count &* 2 &+ r.steps.count &* 4
            for s in r.sides { for n in s where seen.insert(n).inserted { apart &+= sets[n].coverage } }
            return true
        }
    }

    // MARK: - Formats

    private func put(_ steps: [(place: Int, lookup: Int)], _ d: inout Draft) { for s in steps { d.u16(s.place); d.u16(s.lookup) } }

    private func single(_ r: Rule, _ graph: inout TableGraph) -> ID {
        var d = Draft()
        d.u16(3)
        for (k, s) in r.sides.enumerated() where isChained || k == 1 {
            d.u16(s.count)
            if !isChained { d.u16(r.steps.count) }
            for n in s { d.link(graph.add(coverage(sets[n].glyphs))) }
        }
        if isChained { d.u16(r.steps.count) }
        put(r.steps, &d)
        return graph.add(d)
    }

    /// A rule of format 1 or 2, whose first place is known from where it is.
    private func rule(_ sides: [[Int]], _ steps: [(place: Int, lookup: Int)], _ graph: inout TableGraph) -> ID {
        var d = Draft()
        for (k, s) in sides.enumerated() where isChained || k == 1 {
            d.u16(s.count)
            if !isChained { d.u16(steps.count) }
            for v in k == 1 ? s.dropFirst() : s[...] { d.u16(v) }
        }
        if isChained { d.u16(steps.count) }
        put(steps, &d)
        return graph.add(d)
    }
    private func list(_ rules: [ID], _ graph: inout TableGraph) -> ID {
        var d = Draft()
        d.u16(rules.count)
        for r in rules { d.link(r) }
        return graph.add(d)
    }

    private func byGlyph(_ rules: ArraySlice<Rule>, _ graph: inout TableGraph) -> ID {
        var byFirst: [Int: [ID]] = [:]
        for r in rules {
            // One for each way to choose a glyph at each place but the first.
            var ways: [[[Int]]] = [[[], [], []]]
            for (k, s) in r.sides.enumerated() {
                for (i, n) in s.enumerated() {
                    let choices = k == 1 && i == 0 ? [0] : sets[n].glyphs
                    ways = ways.flatMap { w in choices.map { var x = w; x[k].append($0); return x } }
                }
            }
            let ids = ways.map { rule($0, r.steps, &graph) }
            for g in sets[r.sides[1][0]].glyphs { byFirst[g, default: []] += ids }
        }
        var d = Draft()
        d.u16(1); d.link(graph.add(coverage(byFirst.keys.sorted()))); d.u16(byFirst.count)
        for (_, ids) in byFirst.sorted(by: { $0.key < $1.key }) { d.link(list(ids, &graph)) }
        return graph.add(d)
    }

    private func byClass(_ rules: ArraySlice<Rule>, _ graph: inout TableGraph) -> ID {
        // Classes that rules start with get the first numbers, since there is a list of rules for each up to the last of them.
        var numbers: [[Int: Int]] = [[:], [:], [:]]
        func note(_ n: Int, _ k: Int) { if numbers[k][n] == nil { numbers[k][n] = numbers[k].count &+ 1 } }
        for r in rules { note(r.sides[1][0], 1) }
        let firsts = numbers[1].count
        for r in rules { for (k, s) in r.sides.enumerated() { for n in s { note(n, k) } } }
        var lists = [[ID]](repeating: [], count: firsts &+ 1)
        for r in rules { lists[numbers[1][r.sides[1][0]]!].append(rule(r.sides.enumerated().map { k, s in s.map { numbers[k][$0]! } }, r.steps, &graph)) }
        var d = Draft()
        d.u16(2); d.link(graph.add(coverage(numbers[1].filter { $0.value <= firsts }.flatMap { sets[$0.key].glyphs }.sorted())))
        for k in isChained ? 0..<3 : 1..<2 {
            d.link(graph.add(classes(numbers[k].flatMap { n, c in sets[n].glyphs.map { (glyph: $0, class: c) } }.sorted { $0.glyph < $1.glyph })))
        }
        d.u16(lists.count)
        for l in lists { d.link(l.isEmpty ? nil : list(l, &graph)) }
        return graph.add(d)
    }
}
