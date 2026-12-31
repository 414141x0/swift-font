// FontLayout/FontInstances.swift
// Places on the axes of variable fonts that have names of their own.

import FontCore
import FontParser

/// A place on a font's axes with a name of its own, such as "Light". Where fonts are asked for by name, each counts as a font.
public struct FontInstance: Equatable, Sendable {
    public var style: String
    public var postScriptName: String
    public var fullName: String
    /// Where it is on the axes, leaving out those where it is as the font is by itself.
    public var axes: [FontAxisSetting]
    /// 400 is regular and 700 bold.
    public package(set) var weight: Float = 400
    /// In percent of the normal width.
    public package(set) var width: Float = 100
}

extension FontFace {
    /// All instances that the font's makers gave names to, except those for other sizes of text, since the size of a text decides about these.
    package var instances: [FontInstance] {
        let axes = axes, all = namedInstances
        guard !axes.isEmpty, !all.isEmpty else { return [] }
        let names = InstanceNames(self, all)
        return all.filter { i in axes.indices.allSatisfy { axes[$0].tag != .opsz || i.values[$0] == axes[$0].defaultValue } }.map { names.describe($0, axes) }
    }

    /// What the font is called at a place on its axes. Where its makers had no name for it, the name says where that is. `nil` for fonts that don't vary.
    package func instance(at settings: [FontAxisSetting]) -> FontInstance? {
        let axes = axes
        guard !axes.isEmpty else { return nil }
        let values = axes.map { a in min(max(settings.last { $0.tag == a.tag }?.value ?? a.defaultValue, a.minimum), a.maximum) }
        let known = namedInstances.first { i in axes.indices.allSatisfy { axes[$0].tag == .opsz || abs(i.values[$0] - values[$0]) < 0.01 } }
        if let known { return InstanceNames(self, [known]).describe(known, axes) }
        let names = InstanceNames(self, [])
        var name = names.postScript, style: [String] = []
        for (a, v) in zip(axes, values) {
            name += "_" + a.tag.string + (v == a.defaultValue ? "" : String(Int((v * 65536).rounded()), radix: 16, uppercase: true))
            style.append((self.name(a.nameID) ?? a.tag.string) + " " + (v == v.rounded() ? String(Int(v)) : String(v)))
        }
        let isUsual = zip(axes, values).allSatisfy { $0.tag == .opsz || $0.defaultValue == $1 }
        if isUsual { return FontInstance(style: self.name(17) ?? self.name(2) ?? "", postScriptName: names.postScript, fullName: names.full, axes: []) }
        return FontInstance(style: style.joined(separator: " "), postScriptName: name, fullName: names.full + " " + style.joined(separator: " "), axes: InstanceNames.changes(axes, values))
    }
}

/// The names that instances are put together from.
private struct InstanceNames {
    let postScript: String, full: String
    private var texts: [Int: String] = [:]

    init(_ face: FontFace, _ instances: [NamedInstance]) {
        postScript = face.name(6) ?? ""
        full = face.name(4) ?? face.name(16) ?? face.name(1) ?? ""
        var wanted: Set<Int> = []
        for i in instances { wanted.insert(i.nameID); if let p = i.postScriptNameID { wanted.insert(p) } }
        // One pass over all names, since a font can have hundreds of instances.
        for n in face.names where wanted.contains(n.id) {
            if n.platform == 3 && n.language == 0x409 || texts[n.id] == nil, let text = face.text(of: n), !text.isEmpty { texts[n.id] = text }
        }
    }

    static func changes(_ axes: [VariationAxis], _ values: [Float]) -> [FontAxisSetting] {
        zip(axes, values).compactMap { $1 == $0.defaultValue || $0.tag == .opsz ? nil : FontAxisSetting(tag: $0.tag, value: $1) }
    }
    func describe(_ i: NamedInstance, _ axes: [VariationAxis]) -> FontInstance {
        let style = texts[i.nameID] ?? "", changes = Self.changes(axes, i.values)
        let made = changes.isEmpty ? postScript : postScript + "_" + style.split(separator: " ").joined(separator: "-")
        var out = FontInstance(style: style, postScriptName: i.postScriptNameID.flatMap { texts[$0] } ?? made, fullName: full + " " + style, axes: changes)
        for (a, v) in zip(axes, i.values) { if a.tag == .wght { out.weight = v } else if a.tag == .wdth { out.width = v } }
        return out
    }
}

/// How a font counts weights. Text asks for them in hundreds, but in some fonts the bold isn't at 700 or the black not at 900. The names of the instances tell.
struct WeightScale: Equatable, Sendable {
    /// Pairs of what is asked for and where that is on the axis, both increasing. Empty if they are the same.
    private(set) var stops: [SIMD2<Float>] = []
    init() {}
    init(_ stops: [SIMD2<Float>]) { self.stops = stops }

    init(_ instances: [FontInstance], _ axis: ClosedRange<Float>) {
        func value(_ word: String) -> Float? {
            instances.first { i in (i.style == word || i.style == word + " Italic" || word == "Regular" && i.style == "Italic") && i.axes.allSatisfy { $0.tag == .wght } }?.weight
        }
        // Apple's ultralight is lighter than its thin, while everybody else's extra light is heavier.
        let isUsual = value("ExtraLight") != nil || value("Thin") == 100
        let words: [(String, Float)] = [("Ultralight", 100), ("Thin", isUsual ? 100 : 200), ("ExtraLight", 200), ("Light", 300), ("Regular", 400), ("Medium", 500), ("Semibold", 600), ("SemiBold", 600),
                                        ("Bold", 700), ("Heavy", 800), ("ExtraBold", 800), ("Black", 900)]
        for (word, weight) in words { if let v = value(word) { stops.append(SIMD2(weight, v)) } }
        let isIncreasing = zip(stops, stops.dropFirst()).allSatisfy { $0.x < $1.x && $0.y < $1.y }
        guard isIncreasing, stops.count > 2, stops.contains(where: { $0.x == 400 }), stops.contains(where: { $0.x != $0.y }) else { stops = []; return }
        if axis.lowerBound < stops[0].y { stops.insert(SIMD2(min(1, stops[0].x - 1), axis.lowerBound), at: 0) }
        if axis.upperBound > stops[stops.count &- 1].y, stops[stops.count &- 1].x < 1000 { stops.append(SIMD2(1000, axis.upperBound)) }
    }

    private func map(_ v: Float, _ from: Int, _ to: Int) -> Float {
        guard let first = stops.first, let last = stops.last else { return v }
        if v <= first[from] { return first[to] }
        if v >= last[from] { return last[to] }
        let i = stops.firstIndex { $0[from] >= v }!, a = stops[i &- 1], b = stops[i]
        return a[to] + (b[to] - a[to]) * (v - a[from]) / (b[from] - a[from])
    }
    func axis(_ weight: Float) -> Float { map(weight, 0, 1) }
    func weight(_ axis: Float) -> Float { map(axis, 1, 0) }
}
