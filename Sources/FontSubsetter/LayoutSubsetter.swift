// FontSubsetter/LayoutSubsetter.swift
// The frame around lookups: scripts, languages, features and their variations.

import FontCore
import FontParser

/// What is needed of a layout table before glyphs are numbered.
struct LayoutPlan: Sendable {
    /// `features` is a part of `languageFeatures`.
    struct Language: Sendable { var tag: Int; var required: Int; var features: Range<Int> }
    struct Script: Sendable { var tag: Int; var standard: Language?; var languages: [Language] }
    /// Offsets by the number of the feature, in order.
    struct Features: Sendable {
        private var offsets: [Int]
        init(_ count: Int) { offsets = [Int](repeating: -1, count: count) }
        subscript(f: Int) -> Int? { get { f < offsets.count && offsets[f] >= 0 ? offsets[f] : nil } set { if f < offsets.count { offsets[f] = newValue ?? -1 } } }
        @inline(__always) func forEach(_ body: (_ feature: Int, _ offset: Int) -> Void) { for f in offsets.indices where offsets[f] >= 0 { body(f, offsets[f]) } }
    }
    struct Variant: Sendable { var conditions: [(axis: Int, range: ClosedRange<Int>)]; var features: [Int: Int] }

    let table: LayoutTable
    var scripts: [Script] = [], languageFeatures: [Int] = []
    /// Offsets of the features that stay, by number. Each may be a variant that now always holds.
    var features = Features(0)
    var variants: [Variant] = []

    init(_ b: borrowing FontBytes, _ range: Range<Int>, isGPOS: Bool, _ limits: AxisLimits, keeps: (Tag) -> Bool, keepsScript: (Tag) -> Bool) {
        table = LayoutTable(b, range, isGPOS: isGPOS)
        let at = range.lowerBound, scriptList = at &+ b.u16(at &+ 4), featureList = at &+ b.u16(at &+ 6), count = b.u16(featureList)
        func tag(_ p: Int) -> Tag { Tag(rawValue: UInt32(truncatingIfNeeded: b.u32(p))) }
        guard scriptList > at, featureList > at else { return }
        features = Features(count)
        let wanted = (0..<count).map { keeps(tag(featureList &+ 2 &+ $0 &* 6)) }
        var budget = 500_000
        func language(_ p: Int, _ tag: Int) -> Language {
            let required = b.u16(p &+ 2), first = languageFeatures.count
            let n = min(b.fit(b.u16(p &+ 4), p &+ 6, 2), budget)
            budget &-= n &+ 1
            for i in 0..<max(0, n) { let f = b.u16(p &+ 6 &+ i &* 2); if f < count, wanted[f] { languageFeatures.append(f) } }
            return Language(tag: tag, required: required < count ? required : 0xFFFF, features: first..<languageFeatures.count)
        }
        for i in 0..<b.fit(b.u16(scriptList), scriptList &+ 2, 6) where budget > 0 {
            let r = scriptList &+ 2 &+ i &* 6, p = scriptList &+ b.u16(r &+ 4)
            guard keepsScript(tag(r)) else { continue }
            var s = Script(tag: b.u32(r), standard: b.u16(p) == 0 ? nil : language(p &+ b.u16(p), 0), languages: [])
            for k in 0..<b.fit(b.u16(p &+ 2), p &+ 4, 6) where budget > 0 { let q = p &+ 4 &+ k &* 6; s.languages.append(language(p &+ b.u16(q &+ 4), b.u32(q))) }
            scripts.append(s)
        }
        for s in scripts {
            func note(_ f: Int) { features[f] = featureList &+ b.u16(featureList &+ 6 &+ f &* 6) }
            func note(_ l: Language) { for f in languageFeatures[l.features] { note(f) }; if l.required != 0xFFFF { note(l.required) } }
            if let l = s.standard { note(l) }
            for l in s.languages { note(l) }
        }
        // Later variants matter only where none of the earlier ones holds.
        let v = b.u16(at &+ 2) >= 1 ? b.u32(at &+ 10) : 0
        guard v > 0, !limits.isStatic || !limits.isUntouched else { return }
        records: for i in 0..<min(b.fit(b.u32(at &+ v &+ 4), at &+ v &+ 8, 8), 1000) {
            let r = at &+ v &+ 8 &+ i &* 8, set = at &+ v &+ b.u32(r), change = at &+ v &+ b.u32(r &+ 4)
            var x = Variant(conditions: [], features: [:])
            if b.u32(r) != 0 {
                for k in 0..<b.u16(set) {
                    let c = set &+ b.u32(set &+ 2 &+ k &* 4), axis = b.u16(c &+ 2), lo = b.i16(c &+ 4), hi = b.i16(c &+ 6)
                    guard b.u16(c) == 1, axis < limits.axes.count else { continue records }
                    switch limits.condition(axis, lo, limits.axes[axis].limit == nil ? max(lo, hi) : hi) {
                    case .always: break
                    case .never: continue records
                    case .range(let r): x.conditions.append((axis, r))
                    }
                }
            }
            for k in 0..<b.u16(change &+ 4) {
                let f = b.u16(change &+ 6 &+ k &* 6)
                if features[f] != nil { x.features[f] = change &+ b.u32(change &+ 8 &+ k &* 6) }
            }
            if x.conditions.isEmpty {
                // It always holds. If others come first, it still has to be a variant.
                if variants.isEmpty { for (f, o) in x.features { features[f] = o } } else { variants.append(x) }
                break
            }
            variants.append(x)
        }
    }

    /// Lookups that some feature uses.
    func roots(_ b: borrowing FontBytes) -> [Int] {
        var all = Bits(table.lookups.count)
        func add(_ f: Int) { for i in 0..<b.u16(f &+ 2) { all.insert(b.u16(f &+ 4 &+ i &* 2)) } }
        features.forEach { _, at in add(at) }
        for v in variants { for f in v.features.values { add(f) } }
        return all.elements
    }

    /// Names that features refer to.
    func names(_ b: borrowing FontBytes) -> [Int] {
        let list = table.at &+ b.u16(table.at &+ 6)
        var out: [Int] = []
        features.forEach { f, at in
            guard b.u16(at) != 0 else { return }
            let p = at &+ b.u16(at), tag = b.u32(list &+ 2 &+ f &* 6)
            if tag &>> 16 == 0x7373 { out.append(b.u16(p &+ 2)) } // ss01 and so on
            else if tag &>> 16 == 0x6376 { // cv01 and so on
                out += [b.u16(p &+ 2), b.u16(p &+ 4), b.u16(p &+ 6)]
                for i in 0..<b.u16(p &+ 8) { out.append(b.u16(p &+ 10) &+ i) }
            }
        }
        return out
    }

    // MARK: - Writing

    /// Writes the table. `markSets` gets the numbers of the mark sets that lookups use, in the order of their new numbers.
    func write(_ b: borrowing FontBytes, _ glyphs: GlyphMap, _ reached: Bits, _ sets: GlyphSets, _ limits: AxisLimits, keepsHints: Bool,
               _ variations: inout VariationRows, _ markSets: inout [Int]) throws(FontError) -> [UInt8]? {
        var w = LayoutWriter(glyphs: glyphs, sets: sets, isGPOS: table.isGPOS, keepsHints: keepsHints, variations: variations)
        // Which lookups are left has to be known before those that call others can be written.
        var written: [TableGraph.ID] = [], places = [Range<Int>](repeating: 0..<0, count: table.lookups.count)
        func writeAll(_ w: inout LayoutWriter, _ i: Int, _ l: LayoutLookup, _ kind: (isContext: Bool, isChained: Bool)) {
            let first = written.count
            for s in table.subtables[l.subtables] { if let id = w.subtable(b, s, l, kind) { written.append(id) } }
            places[i] = first..<written.count
        }
        for i in reached.elements where i < table.lookups.count {
            let l = table.lookups[i], kind = table.contextKind(l)
            writeAll(&w, i, l, kind)
        }
        w.lookupNumbers = Array(repeating: -1, count: table.lookups.count)
        let kept = places.indices.filter { !places[$0].isEmpty }
        for (n, i) in kept.enumerated() { w.lookupNumbers[i] = n }
        w.isTrial = false
        for i in kept {
            let l = table.lookups[i], kind = table.contextKind(l)
            if kind.isContext { writeAll(&w, i, l, kind) }
        }
        variations = w.variations
        let numbers = w.lookupNumbers

        // Features with the same name that do the same are one.
        let list = table.at &+ b.u16(table.at &+ 6)
        func feature(_ w: inout LayoutWriter, _ at: Int, tag: Int) -> TableGraph.ID? {
            var params: TableGraph.ID?
            if b.u16(at) != 0 {
                var p = at &+ b.u16(at), size = 0
                switch tag &>> 16 {
                case 0x7373: size = 4
                case 0x6376: size = 14 &+ b.u16(p &+ 12) &* 3
                default:
                    if tag == 0x7369_7A65 { // size
                        size = 10
                        // Early versions of a font tool counted from the wrong place.
                        if b.u16(p) == 0 || b.u16(p &+ 2) != 0 && b.u16(p &+ 4) < 256 { p = list &+ b.u16(at) }
                    }
                }
                if size > 0 { let d = w.graph.begin(); w.graph.copy(b, p..<p &+ size); params = w.graph.end(d) }
            }
            let d = w.graph.begin()
            w.graph.link(params); w.graph.u16(0)
            for i in 0..<b.u16(at &+ 2) { let l = b.u16(at &+ 4 &+ i &* 2); if l < numbers.count, numbers[l] >= 0 { w.graph.u16(numbers[l]) } }
            // The shaper looks for `pref` by name.
            if w.graph.written == 4, params == nil, tag != 0x7072_6566 { w.graph.drop(d); return nil }
            w.graph.set16(w.graph.written / 2 &- 2, at: 2)
            return w.graph.end(d)
        }
        var records: [(tag: Int, id: TableGraph.ID, isVaried: Bool)] = []
        var newFeature = [Int](repeating: 0xFFFF, count: b.u16(list) &+ 1)
        // One that a variant changes can't be merged with one that it doesn't.
        let varied = Set(variants.flatMap { $0.features.keys })
        features.forEach { f, at in
            let tag = b.u32(list &+ 2 &+ f &* 6)
            var id = feature(&w, at, tag: tag)
            if id == nil, varied.contains(f), variants.contains(where: { v in v.features[f].map { feature(&w, $0, tag: tag) != nil } ?? false }) {
                var d = Draft()
                d.u32(0)
                id = w.graph.add(d)
            }
            guard let id else { return }
            if !varied.contains(f), let old = records.lastIndex(where: { $0.tag == tag && $0.id == id && !$0.isVaried }) { newFeature[f] = old; return }
            newFeature[f] = records.count
            records.append((tag, id, varied.contains(f)))
        }
        if records.isEmpty { return nil }

        var used = Bits(records.count)
        func language(_ w: inout LayoutWriter, _ l: Language) -> TableGraph.ID {
            used.removeAll()
            for f in languageFeatures[l.features] where newFeature[f] != 0xFFFF { used.insert(newFeature[f]) }
            let d = w.graph.begin()
            w.graph.u16(0); w.graph.u16(l.required == 0xFFFF ? 0xFFFF : newFeature[l.required]); w.graph.u16(used.count)
            used.forEach { w.graph.u16($0) }
            return w.graph.end(d)
        }
        var scriptRecords: [(Int, TableGraph.ID)] = []
        for s in scripts {
            let d = w.graph.begin(), standard = s.standard.map { language(&w, $0) }
            var others = 0
            w.graph.link(standard); w.graph.u16(0)
            // Languages that are no different from the rest needn't be listed.
            for l in s.languages { let id = language(&w, l); if id != standard { w.graph.u32(l.tag); w.graph.link(id); others &+= 1 } }
            if standard == nil, others == 0 { w.graph.drop(d); continue }
            w.graph.set16(others, at: 2)
            scriptRecords.append((s.tag, w.graph.end(d)))
        }
        func tagged(_ w: inout LayoutWriter, _ n: Int, _ record: (Int) -> (tag: Int, id: TableGraph.ID)) -> TableGraph.ID {
            let d = w.graph.begin()
            w.graph.u16(n)
            for i in 0..<n { let r = record(i); w.graph.u32(r.tag); w.graph.link(r.id) }
            return w.graph.end(d)
        }
        let scriptsID = tagged(&w, scriptRecords.count) { scriptRecords[$0] }, featuresID = tagged(&w, records.count) { (records[$0].tag, records[$0].id) }

        var change: TableGraph.ID?
        var changes: [(TableGraph.ID?, TableGraph.ID)] = []
        for v in variants {
            var set = Draft(), alternatives: [(Int, TableGraph.ID)] = []
            set.u16(v.conditions.count)
            for c in v.conditions {
                var d = Draft()
                d.u16(1); d.u16(limits.kept.firstIndex(of: c.axis) ?? 0); d.u16(c.range.lowerBound); d.u16(c.range.upperBound)
                set.link(w.graph.add(d), width: 4)
            }
            for (f, at) in v.features.sorted(by: { $0.key < $1.key }) {
                let n = newFeature[f]
                guard n != 0xFFFF else { continue }
                var none = Draft()
                none.u32(0)
                alternatives.append((n, feature(&w, at, tag: b.u32(list &+ 2 &+ f &* 6)) ?? w.graph.add(none)))
            }
            var d = Draft()
            d.u32(0x10000); d.u16(alternatives.count)
            for a in alternatives { d.u16(a.0); d.link(a.1, width: 4) }
            changes.append((v.conditions.isEmpty ? nil : w.graph.add(set), w.graph.add(d)))
        }
        if !changes.isEmpty {
            var d = Draft()
            d.u32(0x10000); d.u32(changes.count)
            for c in changes { d.link(c.0, width: 4); d.link(c.1, width: 4) }
            change = w.graph.add(d)
        }

        let drafts = kept.map { i in
            let l = table.lookups[i]
            var set: Int?
            if l.markSet >= 0 { set = markSets.firstIndex(of: l.markSet) ?? markSets.count; if set == markSets.count { markSets.append(l.markSet) } }
            return LookupDraft(type: l.type, flags: l.flags & ~0x10, markSet: set, subtables: written[places[i]])
        }
        if let out = LookupDraft.write(drafts, isGPOS: table.isGPOS, scripts: scriptsID, features: featuresID, variations: change, &w.graph) { return out }
        throw .tooComplex
    }

    // MARK: - GDEF

    static func writeGDEF(_ b: borrowing FontBytes, _ range: Range<Int>, _ glyphs: GlyphMap, keepsHints: Bool, _ variations: inout VariationRows, _ markSets: [Int]) -> [UInt8]? {
        let at = range.lowerBound, minor = b.u16(at &+ 2)
        var w = LayoutWriter(glyphs: glyphs, isGPOS: true, keepsHints: keepsHints, variations: variations)
        func classTable(_ w: inout LayoutWriter, _ field: Int) -> TableGraph.ID? {
            guard b.u16(at &+ field) != 0 else { return nil }
            var pairs: [(glyph: Int, class: Int)] = []
            var walk = ClassWalk(b, at &+ b.u16(at &+ field))
            for g in glyphs.kept { let c = walk.next(Int(g)); if c != 0 { pairs.append((Int(glyphs.new[Int(g)]), c)) } }
            // Without any classes of glyphs, shapers would work them out by themselves.
            return pairs.isEmpty && field != 4 ? nil : w.graph.classes(pairs.count) { pairs[$0] }
        }
        let kinds = classTable(&w, 4), attach = classTable(&w, 10)
        var points: TableGraph.ID?, carets: TableGraph.ID?, sets: TableGraph.ID?
        if keepsHints, b.u16(at &+ 6) != 0 { points = w.glyphList(b, at &+ b.u16(at &+ 6)) { b, p, _ in var d = Draft(); d.copy(b, p..<p &+ 2 &+ b.u16(p) &* 2); return d } }
        if b.u16(at &+ 8) != 0 {
            carets = w.glyphList(b, at &+ b.u16(at &+ 8)) { b, p, w in
                var d = Draft(), list: [TableGraph.ID] = []
                for i in 0..<b.u16(p) {
                    let c = p &+ b.u16(p &+ 2 &+ i &* 2)
                    var e = Draft()
                    if b.u16(c) == 3 {
                        let (id, shift) = w.device(b, c &+ b.u16(c &+ 4))
                        if let id { e.u16(3); e.u16(b.i16(c &+ 2) &+ shift); e.link(id) } else { e.u16(1); e.u16(b.i16(c &+ 2) &+ shift) }
                    } else { e.copy(b, c..<c &+ 4) }
                    list.append(w.graph.add(e))
                }
                d.u16(list.count)
                for l in list { d.link(l) }
                return d
            }
        }
        if minor >= 2, b.u16(at &+ 12) != 0, !markSets.isEmpty {
            let p = at &+ b.u16(at &+ 12)
            var d = Draft()
            d.u16(1); d.u16(markSets.count)
            for s in markSets {
                var list: [Int] = []
                if s < b.u16(p &+ 2) { forEachCovered(b, p &+ b.u32(p &+ 4 &+ s &* 4)) { g, _ in if let n = glyphs[old: g] { list.append(n) } } }
                d.link(w.graph.add(coverage(list.sorted())), width: 4)
            }
            sets = w.graph.add(d)
        }
        variations = w.variations
        let store = variations.write(&w.graph)
        if kinds == nil, points == nil, carets == nil, attach == nil, sets == nil, store == nil { return nil }
        var d = Draft()
        d.u16(1); d.u16(store != nil ? 3 : sets != nil ? 2 : 0)
        d.link(kinds); d.link(points); d.link(carets); d.link(attach)
        if store != nil || sets != nil { d.link(sets) }
        if store != nil { d.link(store, width: 4) }
        return w.graph.pack(d)
    }
}

extension LayoutWriter {
    /// A coverage table and something for each glyph in it.
    fileprivate mutating func glyphList(_ b: borrowing FontBytes, _ at: Int, _ write: (borrowing FontBytes, Int, inout LayoutWriter) -> Draft) -> TableGraph.ID? {
        var list: [(Int, Int)] = []
        forEachCovered(b, at &+ b.u16(at)) { g, i in if let n = glyphs[old: g], i < b.u16(at &+ 2) { list.append((n, at &+ b.u16(at &+ 4 &+ i &* 2))) } }
        if list.isEmpty { return nil }
        list.sort { $0.0 < $1.0 }
        var d = Draft()
        d.link(graph.add(coverage(list.map { $0.0 }))); d.u16(list.count)
        for l in list { d.link(graph.add(write(b, l.1, &self))) }
        return graph.add(d)
    }
}

/// A lookup whose subtables are written.
package struct LookupDraft: Sendable {
    package var type: Int, flags: Int, markSet: Int?, subtables: ArraySlice<TableGraph.ID>
    package init(type: Int, flags: Int, markSet: Int?, subtables: ArraySlice<TableGraph.ID>) { self.type = type; self.flags = flags; self.markSet = markSet; self.subtables = subtables }

    /// Puts `GSUB` or `GPOS` together, with short offsets as long as they fit.
    package static func write(_ lookups: [LookupDraft], isGPOS: Bool, scripts: TableGraph.ID, features: TableGraph.ID, variations: TableGraph.ID?, _ graph: inout TableGraph) -> [UInt8]? {
        var sizes: [(Int, Int)] = []
        for limit in [Int.max, 48_000, 24_000, -1] {
            var far = Set<Int>()
            if limit != .max {
                if sizes.isEmpty {
                    let each = graph.sizes(lookups.flatMap { $0.subtables })
                    var k = 0
                    for (i, l) in lookups.enumerated() { sizes.append((i, each[k..<k &+ l.subtables.count].reduce(0, &+))); k &+= l.subtables.count }
                }
                var total = sizes.reduce(0) { $0 &+ $1.1 }
                for (i, n) in sizes.sorted(by: { $0.1 > $1.1 }) where total > limit || limit < 0 { far.insert(i); total &-= n }
            }
            let list = graph.begin()
            graph.u16(lookups.count)
            for (i, l) in lookups.enumerated() {
                let isFar = far.contains(i)
                let d = graph.begin()
                graph.u16(isFar ? (isGPOS ? 9 : 7) : l.type); graph.u16(l.markSet == nil ? l.flags : l.flags | 0x10); graph.u16(l.subtables.count)
                for s in l.subtables {
                    if isFar {
                        let e = graph.begin()
                        graph.u16(1); graph.u16(l.type); graph.link(s, width: 4)
                        graph.link(graph.end(e))
                    } else { graph.link(s) }
                }
                if let set = l.markSet { graph.u16(set) }
                graph.link(graph.end(d))
            }
            let lookupList = graph.end(list), head = graph.begin()
            graph.u16(1); graph.u16(variations == nil ? 0 : 1)
            graph.link(scripts); graph.link(features); graph.link(lookupList)
            if variations != nil { graph.link(variations, width: 4) }
            if let out = graph.pack(graph.end(head)) { return out }
        }
        return nil
    }
}
