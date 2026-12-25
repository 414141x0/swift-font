// FontBuilding/LayoutWriter.swift
// `GSUB`, `GPOS`, `GDEF` and `BASE`.

import FontCore
import FontParser
import FontSubsetter
import FontUnicode

private typealias ID = TableGraph.ID

/// One of the two tables with rules.
struct RuleTable: ~Copyable {
    let isGPOS: Bool
    var graph = TableGraph()
    /// All rules, and which numbers they have. Those that others call come last.
    var lookups: [GlyphLookup] = [], numbers: [GlyphLookup: Int] = [:]
    var written: [LookupDraft?] = []
    var features: [(feature: LayoutFeature, lookups: [Int], variants: [[Int]])] = []

    /// The rules that `sameAs` can call.
    var named: [String: Int] = [:]

    mutating func number(_ l: GlyphLookup) throws(FontDesignError) -> Int {
        if case .sameAs(let name) = l.rule { if let n = named[name] { return n } else { throw .unknownLookup(name) } }
        if let n = numbers[l] { return n }
        numbers[l] = lookups.count
        lookups.append(l)
        return lookups.count &- 1
    }
}

extension FontWriter {
    /// What a rule is for, or `nil` if it depends on others or has nothing to do.
    private func isPosition(_ rule: GlyphRule, _ depth: Int) -> Bool? {
        switch rule {
        case .replace, .split, .choose, .join, .replaceFromEnd: return false
        case .move, .kern, .pairs, .connect, .attach, .attachToLigatures, .attachToMarks: return true
        case .inContext(let rules):
            if depth > 8 { return nil }
            for r in rules { for s in r.steps { if let p = isPosition(s.lookup.rule, depth &+ 1) { return p } } }
            return nil
        case .sameAs(let name): return depth > 8 ? nil : design.lookups.first { $0.name == name }.flatMap { isPosition($0.rule, depth &+ 1) }
        }
    }

    // MARK: - Rules that follow from the glyphs

    /// Kerning, and marks that go to anchors.
    private mutating func ownFeatures() throws(FontDesignError) -> [LayoutFeature] {
        var out: [LayoutFeature] = []
        var kerning: [[Kerning]] = [[], []]
        for k in design.kerning {
            var isRTL = k.isRightToLeft ?? false
            if k.isRightToLeft == nil { for g in k.first + k.second { if isRightToLeft[try glyph(g)] { isRTL = true } } }
            kerning[isRTL ? 1 : 0].append(Kerning(k.first, k.second, k.value, isRightToLeft: isRTL))
        }
        let pairs = kerning.filter { !$0.isEmpty }.map { GlyphLookup(.kern($0), skips: .marks) }
        if !pairs.isEmpty { out.append(LayoutFeature(.kern, pairs)) }

        // Where each anchor is, in all masters that have it.
        var marks: [String: [String: MarkAnchor]] = [:], bases: [String: [String: DesignPoint]] = [:], ligatures: [String: [Int: [String: DesignPoint]]] = [:]
        var entry: [String: DesignPoint] = [:], exit: [String: DesignPoint] = [:], isRTL = false
        for (i, g) in glyphs.enumerated() {
            for (name, p) in g.shape.anchors {
                var x = DesignNumber(p.x), y = DesignNumber(p.y)
                for (l, s) in g.others { if let q = s.anchors[name] { x.others[l] = q.x; y.others[l] = q.y } }
                let point = DesignPoint(x: x, y: y)
                if name == "entry" { entry[g.name] = point; if isRightToLeft[i] { isRTL = true }; continue }
                if name == "exit" { exit[g.name] = point; continue }
                if name.hasPrefix("_") { let group = String(name.dropFirst()); marks[group, default: [:]][g.name] = MarkAnchor(group, point); continue }
                if let line = name.lastIndex(of: "_"), let n = Int(name[name.index(after: line)...]), n > 0, n < 64 { ligatures[g.name, default: [:]][n &- 1, default: [:]][String(name[..<line])] = point } else { bases[g.name, default: [:]][name] = point }
            }
        }
        if !entry.isEmpty || !exit.isEmpty { out.append(LayoutFeature(.curs, [GlyphLookup(.connect(entry: entry, exit: exit), skips: .marks, isRightToLeft: isRTL)])) }

        var toBases: [GlyphLookup] = [], toMarks: [GlyphLookup] = []
        // Groups that no mark is in twice can be in one rule.
        var together: [(groups: [String], marks: [String: MarkAnchor])] = []
        for (group, list) in marks.sorted(by: { $0.key < $1.key }) {
            if let k = together.firstIndex(where: { t in !list.keys.contains { t.marks[$0] != nil } }) {
                together[k].groups.append(group); together[k].marks.merge(list) { a, _ in a }
            } else { together.append(([group], list)) }
            let others = bases.filter { !isMark($0.key) ? false : $0.value[group] != nil }.mapValues { [group: $0[group]!] }
            if !others.isEmpty { toMarks.append(GlyphLookup(.attachToMarks(list, to: others), marks: Array(list.keys).sorted())) }
        }
        for t in together {
            let single = bases.filter { !isMark($0.key) }.mapValues { $0.filter { t.groups.contains($0.key) } }.filter { !$0.value.isEmpty }
            if !single.isEmpty { toBases.append(GlyphLookup(.attach(t.marks, to: single))) }
            let several = ligatures.mapValues { parts in (0...(parts.keys.max() ?? 0)).map { i in (parts[i] ?? [:]).filter { t.groups.contains($0.key) } } }.filter { $0.value.contains { !$0.isEmpty } }
            if !several.isEmpty { toBases.append(GlyphLookup(.attachToLigatures(t.marks, to: several))) }
        }
        if !toBases.isEmpty { out.append(LayoutFeature(.mark, toBases)) }
        if !toMarks.isEmpty { out.append(LayoutFeature(.mkmk, toMarks)) }
        return out
    }

    private func isMark(_ name: String) -> Bool { numbers[name].map { kind($0) == .mark } ?? false }

    private func kind(_ g: Int) -> GlyphKind {
        let g = glyphs[g]
        if let k = g.kind { return k }
        if g.shape.anchors.keys.contains(where: { $0.hasPrefix("_") }) { return .mark }
        if let c = g.characters.first { let k = ShapingProperties(c.value).generalCategory; if k == .nonSpacingMark || k == .enclosingMark { return .mark } }
        if !g.carets.isEmpty || g.shape.anchors.keys.contains(where: { $0.hasSuffix("_1") }) { return .ligature }
        return .base
    }

    // MARK: - Tables

    mutating func layout() throws(FontDesignError) {
        let features = design.features + (try ownFeatures())
        // What each name leads to is asked for more than once.
        var kinds: [String: Bool] = [:]
        for l in design.lookups { if let n = l.name, kinds[n] == nil { kinds[n] = isPosition(l.rule, 0) ?? false } }
        for isGPOS in [false, true] {
            var t = RuleTable(isGPOS: isGPOS)
            for l in design.lookups where (isPosition(l.rule, 0) ?? false) == isGPOS {
                let n = try t.number(l)
                if let name = l.name { t.named[name] = n; ruleNumbers[name] = (isGPOS, n) }
            }
            for f in features {
                func own(_ all: [GlyphLookup]) throws(FontDesignError) -> [Int] {
                    var out: [Int] = []
                    for l in all {
                        if case .sameAs(let name) = l.rule { if kinds[name] == !isGPOS { continue } } else if (isPosition(l.rule, 0) ?? false) != isGPOS { continue }
                        out.append(try t.number(l))
                    }
                    return out
                }
                let lookups = try own(f.lookups)
                var variants: [[Int]] = [], isSize = false
                for v in f.variants { variants.append(try own(v.lookups)) }
                if case .size = f.details { isSize = isGPOS }
                if !lookups.isEmpty || isSize || variants.contains(where: { !$0.isEmpty }) { t.features.append((f, lookups, variants)) }
            }
            if t.lookups.isEmpty && t.features.isEmpty { continue }
            var i = 0
            while i < t.lookups.count { let l = try lookup(t.lookups[i], &t); t.written.append(l); i &+= 1 }
            guard let bytes = try assemble(&t) else { throw .tooMuch(isGPOS ? .gpos : .gsub) }
            tables[isGPOS ? .gpos : .gsub] = bytes
        }
    }

    private mutating func assemble(_ t: inout RuleTable) throws(FontDesignError) -> [UInt8]? {
        // A feature without scripts holds for those that others name, and for all others.
        var uses = Set<LayoutFeature.Use>()
        for f in t.features {
            if f.feature.uses.isEmpty { uses.insert(LayoutFeature.Use(.dflt)) }
            for u in f.feature.uses { uses.insert(LayoutFeature.Use(u.script)); if u.language != Self.others { uses.insert(u) } }
        }
        // Features are sorted by name.
        let order = t.features.indices.sorted { (t.features[$0].feature.tag, $0) < (t.features[$1].feature.tag, $1) }
        var list = Draft(), records: [ID] = [], parameters: [ID?] = []
        for i in order {
            let f = t.features[i].feature
            parameters.append(details(f).map { t.graph.add($0) })
            let extra = parameters.last!
            records.append(t.graph.add(Self.feature(t.features[i].lookups, extra)))
        }
        list.u16(order.count)
        for (k, i) in order.enumerated() { list.u32(Int(t.features[i].feature.tag.rawValue)); list.link(records[k]) }

        func system(_ u: LayoutFeature.Use) -> ID {
            var d = Draft(), n: [Int] = [], required = 0xFFFF
            for (k, i) in order.enumerated() {
                let f = t.features[i].feature, own = f.uses
                guard own.isEmpty || own.contains(u) || own.contains(LayoutFeature.Use(u.script)) || u.language == nil && own.contains(LayoutFeature.Use(u.script, Self.others)) else { continue }
                if f.isRequired && required == 0xFFFF { required = k } else { n.append(k) }
            }
            d.u16(0); d.u16(required); d.u16(n.count)
            for k in n { d.u16(k) }
            return t.graph.add(d)
        }
        var scripts = Draft()
        let tags = Set(uses.map { $0.script }).sorted()
        scripts.u16(tags.count)
        for s in tags {
            var d = Draft()
            let languages = uses.filter { $0.script == s }.compactMap { $0.language }.sorted()
            d.link(system(LayoutFeature.Use(s))); d.u16(languages.count)
            for l in languages { d.u32(Int(l.rawValue)); d.link(system(LayoutFeature.Use(s, l))) }
            scripts.u32(Int(s.rawValue)); scripts.link(t.graph.add(d))
        }

        // Where parts of the design space overlap, the rules of all of them hold. The smallest parts come first.
        var areas: [(ranges: [ClosedRange<Int>], members: [(feature: Int, variant: Int)])] = []
        for (f, x) in t.features.enumerated() {
            for (v, lookups) in x.variants.enumerated() where !lookups.isEmpty {
                let r = x.feature.variants[v].ranges
                for tag in r.keys where !design.axes.contains(where: { $0.tag == tag }) { throw .unknownAxis(tag) }
                let box = design.axes.map { a in r[a.tag].map { space.place($0.lowerBound, on: a)...space.place($0.upperBound, on: a) } ?? -16384...16384 }
                var more: [(ranges: [ClosedRange<Int>], members: [(feature: Int, variant: Int)])] = []
                for a in areas {
                    if zip(a.ranges, box).allSatisfy({ $0.overlaps($1) }) { more.append((zip(a.ranges, box).map { $0.clamped(to: $1) }, a.members + [(f, v)])) }
                }
                areas += more + [(box, [(f, v)])]
                if areas.count > 4096 { throw .tooMuch(.gsub) }
            }
        }
        var variations: ID?
        if !areas.isEmpty {
            var d = Draft()
            d.u32(0x10000); d.u32(areas.count)
            for a in areas.enumerated().sorted(by: { ($1.element.members.count, $0.offset) < ($0.element.members.count, $1.offset) }).map({ $0.element }) {
                var set = Draft(), changes = Draft()
                let used = a.ranges.indices.filter { a.ranges[$0] != -16384...16384 }
                set.u16(used.count)
                for i in used { var c = Draft(); c.u16(1); c.u16(i); c.u16(a.ranges[i].lowerBound); c.u16(a.ranges[i].upperBound); set.link(t.graph.add(c), width: 4) }
                let changed = order.enumerated().filter { x in a.members.contains { $0.feature == x.element } }
                changes.u32(0x10000); changes.u16(changed.count)
                for (k, i) in changed {
                    let own = a.members.filter { $0.feature == i }, x = t.features[i]
                    let all = Set(x.lookups + own.prefix(x.feature.usesFirstVariant ? 1 : own.count).flatMap { x.variants[$0.variant] })
                    changes.u16(k); changes.link(t.graph.add(Self.feature(Array(all), parameters[k])), width: 4)
                }
                d.link(t.graph.add(set), width: 4); d.link(t.graph.add(changes), width: 4)
            }
            variations = t.graph.add(d)
        }
        return LookupDraft.write(t.written.compactMap { $0 }, isGPOS: t.isGPOS, scripts: t.graph.add(scripts), features: t.graph.add(list), variations: variations, &t.graph)
    }

    /// The language of all that aren't named.
    private static let others = Tag(ascii: "dflt")

    /// What apps can know about a feature.
    private mutating func details(_ f: LayoutFeature) -> Draft? {
        var d = Draft()
        switch f.details {
        case .size(let size, let group, let above, let upTo):
            d.u16(rounded(size * 10)); d.u16(group); d.u16(f.name.map { names.id($0) } ?? 0); d.u16(rounded(above * 10)); d.u16(rounded(upTo * 10))
        case .variant(let hint, let sample, let choices, let characters):
            d.u16(0)
            for t in [f.name, hint, sample] { d.u16(t.map { names.id($0) } ?? 0) }
            d.u16(choices.count); d.u16(choices.isEmpty ? 0 : names.ids(choices)); d.u16(characters.count)
            for c in characters { d.u8(Int(c &>> 16 & 0xFF)); d.u16(Int(c & 0xFFFF)) }
        case nil:
            guard let name = f.name else { return nil }
            d.u16(0); d.u16(names.id(name))
            if f.tag.rawValue &>> 16 == 0x6376 { for _ in 0..<5 { d.u16(0) } }
        }
        return d
    }

    private static func feature(_ lookups: [Int], _ extra: ID?) -> Draft {
        var d = Draft()
        d.link(extra); d.u16(lookups.count)
        for l in lookups.sorted() { d.u16(l) }
        return d
    }

    /// Something for each covered glyph, in as many subtables as it takes for short offsets to reach everything. `size` is about how
    /// many bytes one takes, and `value` the format of what follows, if the table says so.
    private func list<V>(_ all: [(glyph: Int, value: V)], format: Int, value: Int? = nil, _ graph: inout TableGraph, size: (V) -> Int, _ put: (V, inout Draft, inout TableGraph) throws(FontDesignError) -> Void) throws(FontDesignError) -> [ID] {
        var out: [ID] = [], i = 0
        while i < all.count {
            var k = i, room = 0, d = Draft()
            while k < all.count, k == i || room &+ size(all[k].value) < 48_000 { room &+= size(all[k].value); k &+= 1 }
            d.u16(format); d.link(graph.add(coverage(all[i..<k].map { $0.glyph })))
            if let value { d.u16(value) }
            d.u16(k &- i)
            for x in all[i..<k] { try put(x.value, &d, &graph) }
            out.append(graph.add(d))
            i = k
        }
        return out
    }

    mutating func lookup(_ l: GlyphLookup, _ t: inout RuleTable) throws(FontDesignError) -> LookupDraft {
        var set: Int?
        if let marks = l.marks { let g = try glyphs(marks); set = markSets.firstIndex(of: g) ?? markSets.count; if set == markSets.count { markSets.append(g) } }
        var type = 0, subtables: [ID] = []
        // All subtables of a lookup have to be of the same type, also those that don't look around.
        let isChained = ([l.rule] + l.more).contains { if case .inContext(let rules) = $0 { rules.contains { !$0.glyphs.isEmpty && !($0.before.isEmpty && $0.after.isEmpty) } } else { false } }
        for r in [l.rule] + l.more {
            let (t, s) = try self.subtables(r, isChained: isChained, &t)
            if type == 0 { type = t } else if type != t { throw .contradiction(l.name ?? "GlyphLookup.more") }
            subtables += s
        }
        return LookupDraft(type: type, flags: l.skips.rawValue | (l.isRightToLeft ? 1 : 0), markSet: set, subtables: subtables[...])
    }

    private mutating func subtables(_ rule: GlyphRule, isChained: Bool, _ t: inout RuleTable) throws(FontDesignError) -> (type: Int, [ID]) {
        var type = 1, subtables: [ID] = []
        switch rule {
        case .sameAs(let name): throw .unknownLookup(name)
        case .replace(let map):
            var pairs: [(glyph: Int, value: Int)] = []
            for (g, n) in try sorted(map) { pairs.append((g, try glyph(n))) }
            if let f = pairs.first, pairs.allSatisfy({ $0.value &- $0.glyph == f.value &- f.glyph }) {
                var d = Draft()
                d.u16(1); d.link(t.graph.add(coverage(pairs.map { $0.glyph }))); d.u16(f.value &- f.glyph)
                subtables = [t.graph.add(d)]
            } else { subtables = try list(pairs, format: 2, &t.graph, size: { _ in 2 }) { v, d, _ in d.u16(v) } }
        case .split(let map), .choose(let map):
            if case .split = rule { type = 2 } else { type = 3 }
            subtables = try list(try sorted(map), format: 1, &t.graph, size: { 4 &+ $0.count &* 2 }) { (v: [String], d, graph) throws(FontDesignError) in
                var e = Draft()
                e.u16(v.count)
                for n in v { e.u16(try glyph(n)) }
                d.link(graph.add(e))
            }
        case .join(let map):
            type = 4
            var sets: [Int: [(rest: [Int], result: Int)]] = [:]
            for (names, result) in map {
                var n: [Int] = []
                for x in names { n.append(try glyph(x)) }
                if n.isEmpty { continue }
                sets[n[0], default: []].append((Array(n.dropFirst()), try glyph(result)))
            }
            let all = sets.map { (glyph: $0.key, value: $0.value.sorted { ($1.rest.count, $0.rest.first ?? 0, $0.result) < ($0.rest.count, $1.rest.first ?? 0, $1.result) }) }.sorted { $0.glyph < $1.glyph }
            subtables = try list(all, format: 1, &t.graph, size: { $0.reduce(4) { $0 &+ 6 &+ $1.rest.count &* 2 } }) { v, d, graph in
                var e = Draft()
                e.u16(v.count)
                for x in v { var f = Draft(); f.u16(x.result); f.u16(x.rest.count &+ 1); for g in x.rest { f.u16(g) }; e.link(graph.add(f)) }
                d.link(graph.add(e))
            }
        case .inContext(let rules):
            type = (t.isGPOS ? 7 : 5) &+ (isChained ? 1 : 0)
            var w = ContextWriter(isChained: isChained)
            for r in rules where !r.glyphs.isEmpty {
                func numbers(_ places: [[String]]) throws(FontDesignError) -> [[Int]] { var out: [[Int]] = []; for p in places { out.append(try glyphs(p)) }; return out }
                var steps: [(place: Int, lookup: Int)] = []
                for s in r.steps where s.place >= 0 && s.place < r.glyphs.count && (isPosition(s.lookup.rule, 0) ?? t.isGPOS) == t.isGPOS { steps.append((s.place, try t.number(s.lookup))) }
                w.add(before: try numbers(r.before.reversed()), try numbers(r.glyphs), after: try numbers(r.after), steps)
            }
            subtables = w.write(&t.graph)
        case .replaceFromEnd(let map, let before, let after):
            type = 8
            let pairs = try sorted(map)
            var d = Draft()
            d.u16(1); d.link(t.graph.add(coverage(pairs.map { $0.glyph })))
            for part in [before.reversed(), after] { d.u16(part.count); for g in part { d.link(t.graph.add(coverage(try glyphs(g)))) } }
            d.u16(pairs.count)
            for p in pairs { d.u16(try glyph(p.value)) }
            subtables = [t.graph.add(d)]
        case .move(let map):
            var all: [(glyph: Int, value: MoveDraft)] = [], format = 0
            for (g, m) in try sorted(map) { let v = try move(m); format |= v.format; all.append((g, v)) }
            if format == 0 { format = 4 }
            if let f = all.first, all.allSatisfy({ $0.value == f.value }) {
                var d = Draft()
                d.u16(1); d.link(t.graph.add(coverage(all.map { $0.glyph }))); d.u16(format); f.value.write(format, &d, &t.graph)
                subtables = [t.graph.add(d)]
            } else { subtables = try list(all, format: 2, value: format, &t.graph, size: { _ in format.nonzeroBitCount &* 2 }) { v, d, graph in v.write(format, &d, &graph) } }
        case .kern(let list):
            type = 2
            var rules: [PairDraft] = [], seen: [[Int]: MoveDraft] = [:]
            for k in list {
                // From right to left, a glyph has to move together with its edge.
                let r = PairDraft(first: try glyphs(k.first), second: try glyphs(k.second), move: try move(GlyphMove(dx: k.isRightToLeft == true ? k.value : 0, advance: k.value)), other: nil)
                if r.first.count == 1, r.second.count == 1, let old = seen.updateValue(r.move, forKey: [r.first[0], r.second[0]]), old != r.move {
                    throw .contradiction(self.glyphs[r.first[0]].name + " " + self.glyphs[r.second[0]].name)
                }
                rules.append(r)
            }
            // Rules for single glyphs go before those for groups.
            func rank(_ r: PairDraft) -> Int { r.first.count == 1 ? 0 : r.second.count == 1 ? 1 : 2 }
            subtables = try pairs(rules.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map { $0.element }, &t.graph)
        case .pairs(let list):
            type = 2
            var rules: [PairDraft] = []
            for p in list { rules.append(PairDraft(first: try glyphs(p.first), second: try glyphs(p.second), move: try move(p.move), other: try p.secondMove.map { (m) throws(FontDesignError) in try move(m) })) }
            subtables = try pairs(rules, &t.graph)
        case .connect(let entry, let exit):
            type = 3
            var all: [(glyph: Int, value: (ID?, ID?))] = []
            for (g, name) in try sorted(Dictionary(Set(entry.keys).union(exit.keys).map { ($0, $0) }) { a, _ in a }) {
                all.append((g, (try anchor(entry[name], &t.graph), try anchor(exit[name], &t.graph))))
            }
            subtables = try self.list(all, format: 1, &t.graph, size: { _ in 16 }) { v, d, _ in d.link(v.0); d.link(v.1) }
        case .attach(let marks, let bases):
            type = 4
            subtables = try attach(marks, bases.mapValues { [$0] }, isLigature: false, &t.graph)
        case .attachToLigatures(let marks, let bases):
            type = 5
            subtables = try attach(marks, bases, isLigature: true, &t.graph)
        case .attachToMarks(let marks, let bases):
            type = 6
            subtables = try attach(marks, bases.mapValues { [$0] }, isLigature: false, &t.graph)
        }
        return (type, subtables)
    }

    // MARK: - Positions

    /// How a number changes: with the font's axes, or with the size in pixels.
    private enum Change: Equatable {
        case axes(row: Int), pixels([Int: Int])
        var draft: Draft {
            switch self {
            case .axes(let row): return FontWriter.device(row)
            case .pixels(let all):
                var d = Draft()
                let first = max(0, all.keys.min() ?? 0), last = min(0xFFFF, all.keys.max() ?? 0), values = all.values
                let format = values.allSatisfy { -2...1 ~= $0 } ? 1 : values.allSatisfy { -8...7 ~= $0 } ? 2 : 3, bits = 1 &<< format
                d.u16(first); d.u16(last); d.u16(format)
                var word = 0, used = 0
                for size in first...max(first, last) {
                    word = word &<< bits | max(-128, min(127, all[size] ?? 0)) & (1 &<< bits &- 1); used &+= bits
                    if used == 16 { d.u16(word); word = 0; used = 0 }
                }
                if used > 0 { d.u16(word &<< (16 &- used)) }
                return d
            }
        }
    }
    private mutating func number(_ n: DesignNumber) throws(FontDesignError) -> (Int, Change?) {
        let (v, row) = try layoutRows.row(n, &space)
        return (v, row.map { .axes(row: $0) } ?? (n.pixels.isEmpty ? nil : .pixels(n.pixels)))
    }

    /// A value record: four numbers, and how they change.
    private struct MoveDraft: Equatable {
        var values = [0, 0, 0, 0], changes: [Change?] = [nil, nil, nil, nil]
        var format: Int { (0..<4).reduce(0) { $0 | (values[$1] != 0 || changes[$1] != nil ? 1 &<< $1 : 0) | (changes[$1] != nil ? 16 &<< $1 : 0) } }
        func write(_ format: Int, _ d: inout Draft, _ graph: inout TableGraph) {
            for i in 0..<4 where format &>> i & 1 != 0 { d.u16(values[i]) }
            for i in 0..<4 where format &>> (i &+ 4) & 1 != 0 { d.link(changes[i].map { graph.add($0.draft) }) }
        }
    }
    private struct PairDraft {
        var first: [Int], second: [Int]
        var move: MoveDraft, other: MoveDraft?
    }
    private mutating func move(_ m: GlyphMove) throws(FontDesignError) -> MoveDraft {
        var out = MoveDraft()
        for (i, n) in [m.dx, m.dy, m.advance, m.verticalAdvance].enumerated() { (out.values[i], out.changes[i]) = try number(n) }
        return out
    }
    private mutating func anchor(_ p: DesignPoint?, _ graph: inout TableGraph) throws(FontDesignError) -> ID? {
        guard let p else { return nil }
        let (x, dx) = try number(p.x), (y, dy) = try number(p.y)
        var d = Draft()
        d.u16(dx != nil || dy != nil ? 3 : p.contourPoint != nil ? 2 : 1); d.u16(x); d.u16(y)
        if dx != nil || dy != nil { d.link(dx.map { graph.add($0.draft) }); d.link(dy.map { graph.add($0.draft) }) } else if let c = p.contourPoint { d.u16(c) }
        return graph.add(d)
    }

    private mutating func attach(_ marks: [String: MarkAnchor], _ bases: [String: [[String: DesignPoint]]], isLigature: Bool, _ graph: inout TableGraph) throws(FontDesignError) -> [ID] {
        let marks = try sorted(marks), groups = Array(Set(marks.map { $0.value.group })).sorted()
        // Glyphs that none of these marks can go to only cost room.
        let bases = try sorted(bases).filter { $0.value.contains { $0.keys.contains { groups.contains($0) } } }
        if marks.isEmpty || bases.isEmpty { return [] }
        var array = Draft()
        array.u16(marks.count)
        for m in marks { array.u16(groups.firstIndex(of: m.value.group)!); array.link(try anchor(m.value.point, &graph)) }
        let markCoverage = graph.add(coverage(marks.map { $0.glyph })), markArray = graph.add(array)
        var out: [ID] = [], i = 0
        while i < bases.count {
            var k = i, size = 0, d = Draft(), table = Draft()
            while k < bases.count, k == i || size &+ bases[k].value.count &* groups.count &* 8 < 48_000 { size &+= bases[k].value.count &* groups.count &* 8; k &+= 1 }
            table.u16(k &- i)
            for b in bases[i..<k] {
                var e = Draft()
                e.u16(b.value.count)
                for part in b.value { for g in groups { let a = try anchor(part[g], &graph); if isLigature { e.link(a) } else { table.link(a) } } }
                if isLigature { table.link(graph.add(e)) }
            }
            d.u16(1); d.link(markCoverage); d.link(graph.add(coverage(bases[i..<k].map { $0.glyph }))); d.u16(groups.count); d.link(markArray); d.link(graph.add(table))
            out.append(graph.add(d))
            i = k
        }
        return out
    }

    /// Pairs of glyphs one by one, and then groups in a grid. Of several rules that fit, the first counts, and those for two glyphs before all others.
    private func pairs(_ rules: [PairDraft], _ graph: inout TableGraph) throws(FontDesignError) -> [ID] {
        var single: [Int: [Int: (MoveDraft, MoveDraft?)]] = [:], out: [ID] = []
        for r in rules where r.first.count == 1 && r.second.count == 1 && single[r.first[0]]?[r.second[0]] == nil { single[r.first[0], default: [:]][r.second[0]] = (r.move, r.other) }

        let groups = rules.filter { $0.first.count != 1 || $0.second.count != 1 }
        // Glyphs that the same rules are for belong together.
        func groupsOf(_ sides: [[Int]]) -> [(rules: [Int], glyphs: [Int])] {
            var rules: [Int: [Int]] = [:], out: [[Int]: [Int]] = [:]
            for (i, s) in sides.enumerated() { for g in s { rules[g, default: []].append(i) } }
            for (g, r) in rules { out[r, default: []].append(g) }
            return out.map { (rules: $0.key, glyphs: $0.value.sorted()) }.sorted { $0.glyphs[0] < $1.glyphs[0] }
        }
        let rows = groupsOf(groups.map { $0.first }), columns = groupsOf(groups.map { $0.second })
        // Second glyphs move in all of a grid, or in none.
        var parts: [[(rules: [Int], glyphs: [Int])]] = [[], []]
        for r in rows {
            let moving = r.rules.count { groups[$0].other != nil }
            parts[moving == r.rules.count ? 1 : 0].append(r)
            if moving == 0 || moving == r.rules.count { continue }
            for c in columns {
                guard let n = r.rules.first(where: { c.rules.contains($0) }), groups[n].other != nil else { continue }
                for a in r.glyphs { for b in c.glyphs where single[a]?[b] == nil { single[a, default: [:]][b] = (groups[n].move, groups[n].other) } }
            }
        }

        for isMoving in [false, true] {
            let firsts = single.map { (glyph: $0.key, pairs: $0.value.filter { ($0.value.1 != nil) == isMoving }) }.filter { !$0.pairs.isEmpty }.sorted { $0.glyph < $1.glyph }
            var format = 0, other = 0, i = 0
            for f in firsts { for p in f.pairs.values { format |= p.0.format; other |= p.1?.format ?? 0 } }
            if format == 0 { format = 4 }
            if isMoving && other == 0 { other = 4 }
            let size = (format | other &<< 8).nonzeroBitCount &* 2 &+ 2
            while i < firsts.count {
                var k = i, room = 0, d = Draft()
                while k < firsts.count, k == i || room &+ firsts[k].pairs.count &* size &+ 8 < 48_000 { room &+= firsts[k].pairs.count &* size &+ 8; k &+= 1 }
                d.u16(1); d.link(graph.add(coverage(firsts[i..<k].map { $0.glyph }))); d.u16(format); d.u16(other); d.u16(k &- i)
                for f in firsts[i..<k] {
                    var e = Draft()
                    e.u16(f.pairs.count)
                    for (g, v) in f.pairs.sorted(by: { $0.key < $1.key }) { e.u16(g); v.0.write(format, &e, &graph); (v.1 ?? MoveDraft()).write(other, &e, &graph) }
                    d.link(graph.add(e))
                }
                out.append(graph.add(d))
                i = k
            }
        }

        for (isMoving, rows) in [(false, parts[0]), (true, parts[1])] {
            var format = 0, other = 0, i = 0
            for r in rows { for n in r.rules { format |= groups[n].move.format; other |= groups[n].other?.format ?? 0 } }
            if format == 0 { format = 4 }
            if !isMoving { other = 0 } else if other == 0 { other = 4 }
            let size = (format | other &<< 8).nonzeroBitCount &* 2
            while i < rows.count {
                // Columns that no row of this part has go.
                var k = i, used = Set<Int>()
                while k < rows.count {
                    let more = used.union(rows[k].rules), width = columns.count { c in c.rules.contains { more.contains($0) } } &+ 1
                    if k > i, (k &+ 1 &- i) &* width &* size > 48_000 { break }
                    used = more; k &+= 1
                }
                let kept = columns.filter { c in c.rules.contains { used.contains($0) } }, part = Array(rows[i..<k])
                func definition(_ list: [[Int]]) -> ID { graph.add(classes(list.enumerated().flatMap { c, g in g.map { (glyph: $0, class: c) } }.sorted { $0.glyph < $1.glyph })) }
                var d = Draft()
                d.u16(2); d.link(graph.add(coverage(part.flatMap { $0.glyphs }.sorted()))); d.u16(format); d.u16(other)
                d.link(definition(part.map { $0.glyphs })); d.link(definition([[]] + kept.map { $0.glyphs })); d.u16(part.count); d.u16(kept.count &+ 1)
                for r in part {
                    MoveDraft().write(format, &d, &graph); MoveDraft().write(other, &d, &graph)
                    for c in kept {
                        let rule = r.rules.first { c.rules.contains($0) }.map { groups[$0] }
                        (rule?.move ?? MoveDraft()).write(format, &d, &graph); (rule?.other ?? MoveDraft()).write(other, &d, &graph)
                    }
                }
                out.append(graph.add(d))
                i = k
            }
        }
        return out
    }

    // MARK: - Definitions

    mutating func glyphDefinitions() throws(FontDesignError) -> [UInt8]? {
        var graph = TableGraph(), carets: [(glyph: Int, value: ID)] = []
        for (i, g) in glyphs.enumerated() where !g.carets.isEmpty || !g.caretPoints.isEmpty {
            var d = Draft()
            if g.carets.isEmpty {
                d.u16(g.caretPoints.count)
                for p in g.caretPoints { var e = Draft(); e.u16(2); e.u16(p); d.link(graph.add(e)) }
                carets.append((i, graph.add(d)))
                continue
            }
            d.u16(g.carets.count)
            for c in g.carets {
                let (v, row) = try layoutRows.row(c, &space)
                var e = Draft()
                e.u16(row == nil ? 1 : 3); e.u16(v)
                if let row { e.link(graph.add(Self.device(row))) }
                d.link(graph.add(e))
            }
            carets.append((i, graph.add(d)))
        }
        let kinds = glyphs.indices.dropFirst().map { (glyph: $0, class: kind($0).rawValue) }.filter { $0.class != 0 }
        var points: [(glyph: Int, value: ID)] = []
        for (i, g) in glyphs.enumerated() where !g.attachmentPoints.isEmpty {
            var d = Draft()
            let all = Set(g.attachmentPoints).sorted()
            d.u16(all.count); for p in all { d.u16(p) }
            points.append((i, graph.add(d)))
        }
        func perGlyph(_ all: [(glyph: Int, value: ID)]) -> ID? {
            if all.isEmpty { return nil }
            var d = Draft()
            d.link(graph.add(coverage(all.map { $0.glyph }))); d.u16(all.count)
            for c in all { d.link(c.value) }
            return graph.add(d)
        }
        let caretList = perGlyph(carets), pointList = perGlyph(points)
        var sets: ID?
        if !markSets.isEmpty {
            var d = Draft()
            d.u16(1); d.u16(markSets.count)
            for s in markSets { d.link(graph.add(coverage(s)), width: 4) }
            sets = graph.add(d)
        }
        let store = layoutRows.write(&graph)
        if caretList == nil, pointList == nil, sets == nil, store == nil, !glyphs.contains(where: { $0.kind != nil }), tables[.gsub] == nil, tables[.gpos] == nil { return nil }
        var d = Draft()
        d.u16(1); d.u16(store != nil ? 3 : sets != nil ? 2 : 0)
        d.link(graph.add(classes(kinds))); d.link(pointList); d.link(caretList); d.link(nil)
        if store != nil || sets != nil { d.link(sets) }
        if store != nil { d.link(store, width: 4) }
        return graph.pack(d)
    }

    mutating func baselines() throws(FontDesignError) {
        if design.baselines.isEmpty { return }
        var graph = TableGraph(), rows = DesignRows(axes: design.axes.count), axes: [ID?] = []
        for isVertical in [false, true] {
            let list = design.baselines.filter { $0.isVertical == isVertical }.sorted { $0.script < $1.script }
            if list.isEmpty { axes.append(nil); continue }
            let tags = Array(Set(list.flatMap { Array($0.positions.keys) })).sorted()
            var names = Draft(), scripts = Draft(), d = Draft()
            names.u16(tags.count); for t in tags { names.u32(Int(t.rawValue)) }
            scripts.u16(list.count)
            for s in list {
                var values = Draft(), script = Draft()
                values.u16(tags.firstIndex(of: s.usual) ?? 0); values.u16(tags.count)
                for t in tags {
                    let (v, row) = try rows.row(s.positions[t] ?? 0, &space)
                    var c = Draft()
                    c.u16(row == nil ? 1 : 3); c.u16(v)
                    if let row { c.link(graph.add(Self.device(row))) }
                    values.link(graph.add(c))
                }
                func reach(_ r: ClosedRange<Float>?) -> ID? {
                    guard let r else { return nil }
                    var d = Draft()
                    for v in [r.lowerBound, r.upperBound] { var c = Draft(); c.u16(1); c.u16(rounded(v)); d.link(graph.add(c)) }
                    d.u16(0)
                    return graph.add(d)
                }
                let own = s.extents.filter { $0.key != Self.others }.sorted { $0.key < $1.key }
                script.link(graph.add(values)); script.link(reach(s.extents[Self.others])); script.u16(own.count)
                for (language, r) in own { script.u32(Int(language.rawValue)); script.link(reach(r)) }
                scripts.u32(Int(s.script.rawValue)); scripts.link(graph.add(script))
            }
            d.link(graph.add(names)); d.link(graph.add(scripts))
            axes.append(graph.add(d))
        }
        let store = rows.write(&graph)
        var d = Draft()
        d.u16(1); d.u16(store == nil ? 0 : 1); d.link(axes[0]); d.link(axes[1])
        if store != nil { d.link(store, width: 4) }
        tables[.base] = graph.pack(d)
    }
}
