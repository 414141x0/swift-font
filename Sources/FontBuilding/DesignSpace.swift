// FontBuilding/DesignSpace.swift
// From what something is at some places of the design space to how it changes on the way there.

import FontCore
import FontSubsetter

/// How much each master counts everywhere else. The default is always the first one.
struct VariationModel: Sendable {
    /// The masters in the order in which they are taken off, by their number in the list that this was made for.
    let order: [Int]
    let regions: [[Tent]]
    /// For each master the earlier ones that already do something where it is.
    private let weights: [[(master: Int, scale: Float)]]

    /// `places` are sorted and none is the default. The first number of each master is that of the default.
    init(_ places: [[Int]]) {
        let axes = places.first?.count ?? 0
        // Places that lie on an axis alone.
        var points = [Set<Int>](repeating: [0], count: axes)
        for p in places where p.count(where: { $0 != 0 }) == 1 { for a in 0..<axes { points[a].insert(p[a]) } }
        func key(_ p: [Int]) -> [Int] {
            let used = (0..<axes).filter { p[$0] != 0 }
            return [used.count, -used.count { points[$0].contains(p[$0]) }] + used + used.map { p[$0].signum() } + used.map { abs(p[$0]) }
        }
        let keys = places.map(key), order = places.indices.sorted { keys[$0].lexicographicallyPrecedes(keys[$1]) }
        let least = (0..<axes).map { a in places.reduce(0) { min($0, $1[a]) } }, most = (0..<axes).map { a in places.reduce(0) { max($0, $1[a]) } }
        func f(_ v: Int) -> Float { Float(v) / 16384 }
        var regions: [[Tent]] = [], weights: [[(master: Int, scale: Float)]] = []
        for i in order {
            let p = places[i]
            var region = (0..<axes).map { a in p[a] == 0 ? Tent.everywhere : p[a] > 0 ? Tent(0, f(p[a]), f(most[a])) : Tent(f(least[a]), f(p[a]), 0) }
            for old in regions where (0..<axes).allSatisfy({ a in
                old[a].isEverywhere == region[a].isEverywhere && (old[a].peak == region[a].peak || region[a].start < old[a].peak && old[a].peak < region[a].end)
            }) {
                // Another master is inside. The region ends there, along the axis on which that leaves the most.
                var best: Float = -1, cuts: [(Int, Tent)] = []
                for a in 0..<axes where old[a].peak != region[a].peak {
                    let v = old[a].peak, t = region[a], isBelow = v < t.peak
                    let ratio = isBelow ? (v - t.peak) / (t.start - t.peak) : (v - t.peak) / (t.end - t.peak)
                    if ratio > best { best = ratio; cuts = [] }
                    if ratio == best { cuts.append((a, isBelow ? Tent(v, t.peak, t.end) : Tent(t.start, t.peak, v))) }
                }
                for (a, t) in cuts { region[a] = t }
            }
            var list: [(master: Int, scale: Float)] = []
            for (k, r) in regions.enumerated() { let s = Self.scalar(r, p); if s != 0 { list.append((k, s)) } }
            regions.append(region); weights.append(list)
        }
        self.order = order; self.regions = regions; self.weights = weights
    }

    private static func scalar(_ r: [Tent], _ place: [Int]) -> Float {
        var s: Float = 1
        for (a, t) in r.enumerated() where !t.isEverywhere { s *= t.scalar(at: Float(place[a]) / 16384) }
        return s
    }

    /// What each region adds to the default. `values` holds the default and then all masters as they were given.
    func deltas(_ values: [[Float]]) -> [[Float]] {
        var out: [[Float]] = []
        out.reserveCapacity(order.count)
        for (k, i) in order.enumerated() {
            var d = values[i &+ 1]
            for j in d.indices { d[j] -= values[0][j] }
            for w in weights[k] { for j in d.indices { d[j] -= out[w.master][j] * w.scale } }
            // Later ones make up for the rounding of earlier ones.
            for j in d.indices { d[j] = Float(rounded(d[j])) }
            out.append(d)
        }
        return out
    }
    /// The values at another place.
    func value(_ values: [[Float]], at place: [Int]) -> [Float] {
        var out = values[0]
        for (k, d) in deltas(values).enumerated() { let s = Self.scalar(regions[k], place); if s != 0 { for j in out.indices { out[j] += d[j] * s } } }
        return out
    }
}

struct DesignSpace: Sendable {
    let axes: [DesignAxis]
    private var numbers: [[[Int]]: Int] = [:]
    private(set) var models: [VariationModel] = []

    init(_ axes: [DesignAxis]) { self.axes = axes }

    /// How an axis bends, from -1 to 1 before and after. Empty if it doesn't.
    func bends(_ a: DesignAxis) -> [(from: Int, to: Int)] {
        if a.map.isEmpty { return [] }
        let map = a.map.sorted { $0.key < $1.key }
        func at(_ v: Float) -> Float {
            guard let i = map.firstIndex(where: { $0.key >= v }) else { return v + map[map.count &- 1].value - map[map.count &- 1].key }
            if map[i].key == v || i == 0 { return v + map[i].value - map[i].key }
            let (p, q) = (map[i &- 1], map[i])
            return p.value + (v - p.key) / (q.key - p.key) * (q.value - p.value)
        }
        let old = (a.range.lowerBound, a.defaultValue, a.range.upperBound), new = (at(old.0), at(old.1), at(old.2))
        var out = [(-16384, -16384), (0, 0), (16384, 16384)]
        for m in map where m.key > old.0 && m.key < old.2 && m.key != old.1 {
            out.append((Self.scale(m.key, old), Self.scale(m.value, new)))
        }
        return out.sorted { $0.0 < $1.0 }.map { (from: $0.0, to: $0.1) }
    }
    private static func scale(_ v: Float, _ a: (Float, Float, Float)) -> Int {
        let v = min(max(v, a.0), a.2), n = v < a.1 ? (v - a.1) / (a.1 - a.0) : v > a.1 ? (v - a.1) / (a.2 - a.1) : 0
        return Int((n * 16384).rounded())
    }
    /// A value of an axis from -1 to 1, in 2.14.
    func place(_ v: Float, on a: DesignAxis) -> Int {
        let n = Self.scale(v, (a.range.lowerBound, a.defaultValue, a.range.upperBound)), bends = bends(a)
        guard let i = bends.firstIndex(where: { $0.from >= n }) else { return n }
        if bends[i].from == n { return bends[i].to }
        let (p, q) = (bends[i &- 1], bends[i])
        return p.to &+ Int((Float(n &- p.from) * Float(q.to &- p.to) / Float(q.from &- p.from)).rounded())
    }
    func place(_ l: DesignLocation) throws(FontDesignError) -> [Int] {
        for t in l.keys where !axes.contains(where: { $0.tag == t }) { throw .unknownAxis(t) }
        return axes.map { a in l[a.tag].map { place($0, on: a) } ?? 0 }
    }

    /// Sorts masters by their place.
    func sorted<V>(_ others: [DesignLocation: V]) throws(FontDesignError) -> [(place: [Int], value: V)] {
        var out: [(place: [Int], value: V)] = []
        for (l, v) in others { out.append((try place(l), v)) }
        out.sort { $0.place.lexicographicallyPrecedes($1.place) }
        for i in out.indices where i > 0 && out[i].place == out[i &- 1].place || !out[i].place.contains(where: { $0 != 0 }) { throw .sameLocation }
        return out
    }
    /// The number of the model for these places.
    mutating func model(_ places: [[Int]]) -> Int {
        if let n = numbers[places] { return n }
        numbers[places] = models.count
        models.append(VariationModel(places))
        return models.count &- 1
    }
    mutating func model(for places: [[Int]]) -> VariationModel { let n = model(places); return models[n] }
}

/// Numbers whose changes are in an item variation store.
struct DesignRows: Sendable {
    private var rows: VariationRows
    private(set) var isEmpty = true
    init(axes: Int) { rows = VariationRows(axes: axes) }

    /// A number at the default, and its row in the store if it varies. `scale` turns it into a whole number.
    mutating func row(_ n: DesignNumber, scale: Float = 1, _ space: inout DesignSpace) throws(FontDesignError) -> (value: Int, row: Int?) {
        let value = rounded(n.value * scale)
        if n.others.isEmpty { return (value, nil) }
        let others = try space.sorted(n.others)
        return (value, row([n.value * scale] + others.map { $0.value * scale }, model: space.model(others.map { $0.place }), space))
    }
    mutating func row(_ values: [Float], model: Int, _ space: DesignSpace) -> Int? {
        let model = space.models[model]
        let n = rows.add(zip(model.regions, model.deltas(values.map { [Float(rounded($0))] })).map { (region: $0, value: Int($1[0])) })
        if n != nil { isEmpty = false }
        return n
    }
    func write(_ graph: inout TableGraph) -> TableGraph.ID? { isEmpty ? nil : rows.write(&graph) }
}
