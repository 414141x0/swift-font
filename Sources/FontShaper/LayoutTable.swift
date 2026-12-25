// FontShaper/LayoutTable.swift
// The parts of GSUB and GPOS that are only read when a plan is made: scripts, languages, features and their variations.

import FontCore
import FontParser
import FontUnicode

struct LayoutTable: BitwiseCopyable, Sendable {
    /// Absolute offset of the table, 0 if the font has none.
    let at: Int
    let features: Int
    let lookupCount: Int
    let variations: Int
    var script = 0
    var language = 0
    var chosenScript = Tag(rawValue: 0)
    var foundScript = false
    /// Matching FeatureVariations record, or -1.
    var variation = -1

    init(_ b: borrowing FontBytes, at table: Int) {
        at = table
        guard table != 0 else { features = 0; lookupCount = 0; variations = 0; return }
        let f = b.u16(table &+ 6), l = b.u16(table &+ 8)
        features = f == 0 ? 0 : table &+ f
        lookupCount = l == 0 ? 0 : b.u16(table &+ l)
        let v = b.u16(table &+ 2) >= 1 ? b.u32(table &+ 10) : 0
        variations = v == 0 ? 0 : table &+ v
    }

    // MARK: Script and language

    private func findScript(_ b: borrowing FontBytes, _ tag: Tag) -> Int {
        let rel = b.u16(at &+ 4)
        guard at != 0, rel != 0 else { return 0 }
        let list = at &+ rel
        for i in 0..<b.u16(list) where b.u32(list &+ 2 &+ i &* 6) == Int(tag.rawValue) {
            return list &+ b.u16(list &+ 6 &+ i &* 6)
        }
        return 0
    }

    mutating func select(_ b: borrowing FontBytes, scripts: TagList, languages: TagList) {
        for i in 0..<scripts.count {
            script = findScript(b, scripts.tags[i])
            if script != 0 { chosenScript = scripts.tags[i]; foundScript = true; break }
        }
        if script == 0 {
            // Some fonts register under `dflt`, and old ones only under `latn`.
            for t: Tag in [.dflt, .dfltLanguage, .latn] as InlineArray<3, Tag> {
                script = findScript(b, t)
                if script != 0 { chosenScript = t; break }
            }
        }
        guard script != 0 else { return }
        func find(_ tag: Tag) -> Int {
            for i in 0..<b.u16(script &+ 2) where b.u32(script &+ 4 &+ i &* 6) == Int(tag.rawValue) {
                return script &+ b.u16(script &+ 8 &+ i &* 6)
            }
            return 0
        }
        for i in 0..<languages.count {
            language = find(languages.tags[i])
            if language != 0 { return }
        }
        language = find(.dfltLanguage)
        if language == 0 {
            let rel = b.u16(script)
            language = rel == 0 ? 0 : script &+ rel
        }
    }

    // MARK: Features

    func featureTag(_ b: borrowing FontBytes, _ i: Int) -> Tag {
        features != 0 && i < b.u16(features) ? Tag(rawValue: UInt32(b.u32(features &+ 2 &+ i &* 6))) : Tag(rawValue: 0)
    }
    /// Feature index every glyph gets regardless of settings, or -1.
    func requiredFeature(_ b: borrowing FontBytes) -> Int {
        guard language != 0 else { return -1 }
        let i = b.u16(language &+ 2)
        return i == 0xFFFF ? -1 : i
    }
    /// Index of a feature in the selected language system, or -1.
    func find(_ b: borrowing FontBytes, _ tag: Tag) -> Int {
        guard language != 0 else { return -1 }
        for i in 0..<b.u16(language &+ 4) {
            let f = b.u16(language &+ 6 &+ i &* 2)
            if featureTag(b, f) == tag { return f }
        }
        return -1
    }
    /// Index of a feature anywhere in the table, or -1.
    func findAnywhere(_ b: borrowing FontBytes, _ tag: Tag) -> Int {
        guard features != 0 else { return -1 }
        for i in 0..<b.u16(features) where featureTag(b, i) == tag { return i }
        return -1
    }

    // MARK: Variations

    mutating func selectVariation(_ b: borrowing FontBytes, store: Int, regions: Span<Float>, at coordinates: [F2Dot14]) {
        guard variations != 0 else { return }
        for i in 0..<b.fit(b.u32(variations &+ 4), variations &+ 8, 8) {
            let r = variations &+ 8 &+ i &* 8
            guard r &+ 8 <= b.count else { return }
            let rel = b.u32(r)
            var ok = true
            if rel != 0 {
                let set = variations &+ rel
                for k in 0..<b.u16(set) {
                    let c = b.u32(set &+ 2 &+ k &* 4)
                    if c != 0, !Self.holds(b, set &+ c, store: store, regions: regions, coordinates, depth: 0) { ok = false; break }
                }
            }
            if ok { variation = i; return }
        }
    }

    static func holds(_ b: borrowing FontBytes, _ c: Int, store: Int, regions: Span<Float>, _ coordinates: [F2Dot14], depth: Int) -> Bool {
        guard depth < 16 else { return false }
        switch b.u16(c) {
        case 0: return true
        case 1:
            let axis = b.u16(c &+ 2), v = axis < coordinates.count ? Int(coordinates[axis].rawValue) : 0
            return b.i16(c &+ 4) <= v && v <= b.i16(c &+ 6)
        case 2:
            let outer = b.u16(c &+ 4), inner = b.u16(c &+ 6)
            let d = store == 0 || (outer == 0xFFFF && inner == 0xFFFF) ? 0
                : ItemVariations.delta(b, store: store, scalars: regions, outer: outer, inner: inner)
            return Float(b.i16(c &+ 2)) + d > 0
        case 3, 4:
            let all = b.u16(c) == 3
            for i in 0..<b.u8(c &+ 2) {
                let rel = b.u8(c &+ 3 &+ i &* 3) &<< 16 | b.u16(c &+ 4 &+ i &* 3)
                let v = rel == 0 || holds(b, c &+ rel, store: store, regions: regions, coordinates, depth: depth &+ 1)
                if v != all { return v }
            }
            return all
        case 5:
            let rel = b.u8(c &+ 2) &<< 16 | b.u16(c &+ 3)
            return !(rel == 0 || holds(b, c &+ rel, store: store, regions: regions, coordinates, depth: depth &+ 1))
        default: return false
        }
    }

    /// Calls `body` with every lookup of a feature at the selected place in the design space.
    func forEachLookup(
        _ b: borrowing FontBytes, feature: Int, store: Int, regions: Span<Float>, at coordinates: [F2Dot14], _ body: (Int) -> Void
    ) {
        guard feature >= 0, features != 0, feature < b.u16(features) else { return }
        var f = features &+ b.u16(features &+ 6 &+ feature &* 6)
        if variation >= 0 {
            let rel = b.u32(variations &+ 12 &+ variation &* 8)
            if rel != 0 {
                let t = variations &+ rel
                for i in 0..<b.u16(t &+ 4) where b.u16(t &+ 6 &+ i &* 6) == feature {
                    let s = b.u32(t &+ 8 &+ i &* 6)
                    if s != 0 { f = t &+ s }
                    break
                }
            }
        }
        // Version 1.1 adds conditions per lookup instead of per feature table.
        if variations != 0, b.u32(variations) >= 0x0001_0001 {
            let list = variations &+ 8 &+ b.u32(variations &+ 4) &* 8
            for i in 0..<b.fit(b.u32(list), list &+ 4, 6) {
                let r = list &+ 4 &+ i &* 6
                guard r &+ 6 <= b.count else { break }
                guard b.u16(r) == feature else { continue }
                let rel = b.u32(r &+ 2)
                guard rel != 0 else { return }
                let t = variations &+ rel
                if b.u16(t &+ 4) & 1 != 0 { for k in 0..<b.u16(f &+ 2) { body(b.u16(f &+ 4 &+ k &* 2)) } }
                for k in 0..<b.fit(b.u32(t &+ 6), t &+ 10, 8) {
                    let e = t &+ 10 &+ k &* 8
                    guard e &+ 8 <= b.count else { break }
                    let c = b.u32(e), l = b.u32(e &+ 4)
                    guard l != 0, c == 0 || Self.holds(b, t &+ c, store: store, regions: regions, coordinates, depth: 0) else { continue }
                    for m in 0..<b.u16(t &+ l) { body(b.u16(t &+ l &+ 2 &+ m &* 2)) }
                }
                return
            }
        }
        for k in 0..<b.u16(f &+ 2) { body(b.u16(f &+ 4 &+ k &* 2)) }
    }
}
