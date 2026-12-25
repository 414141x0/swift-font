// FontParser/Axes.swift

import FontCore

/// One way in which a variable font can change.
public struct VariationAxis: Hashable, BitwiseCopyable, Sendable {
    public let tag: Tag
    public let minimum, defaultValue, maximum: Float
    public let isHidden: Bool
    /// Which of the font's names it is called by.
    public let nameID: Int
}

extension FontFace {
    /// Empty for fonts that don't vary.
    public var axes: [VariationAxis] {
        let b = bytes, at = offset(of: .fvar, atLeast: 16), size = b.u16(at &+ 10), first = at &+ b.u16(at &+ 4)
        guard at != 0, size >= 20 else { return [] }
        return (0..<b.fit(b.u16(at &+ 8), first, size)).map { i in
            let p = first &+ i &* size
            func value(_ k: Int) -> Float { Float(b.i32(p &+ k)) / 65536 }
            return VariationAxis(tag: b.tag(p), minimum: value(4), defaultValue: value(8), maximum: value(12), isHidden: b.u16(p &+ 16) & 1 != 0, nameID: b.u16(p &+ 18))
        }
    }

    /// Where `settings` are in the font's own space from -1 to 1, with everything `avar` does to them. Axes not mentioned
    /// stay at their default.
    ///
    /// Goes through 16.16 fixed point on the way, as the specification asks: rounding just once gives other instances.
    public func normalizedCoordinates(for settings: [(Tag, Float)]) -> [F2Dot14] { normalizedCoordinates(for: settings, isFinal: true) }

    /// `isFinal` is false to stop before version 2 of `avar` lets axes move each other.
    package func normalizedCoordinates(for settings: [(Tag, Float)], isFinal: Bool) -> [F2Dot14] {
        func fixed(_ v: Float) -> Int { Int((v * 65536 + 0.5).rounded(.down)) }
        let at = offset(of: .avar, atLeast: 8), b = FontBytes(data.span.bytes, end: range(of: .avar)?.upperBound ?? 0), maps = b.u16(at &+ 6)
        var fine: [Int] = [], p = at &+ 8
        for (i, axis) in axes.enumerated() {
            var v = axis.defaultValue
            let normal = v, low = min(axis.minimum, normal), high = max(axis.maximum, normal)
            for (tag, value) in settings where tag == axis.tag { v = value }
            v = max(low, min(high, v))
            v = v == normal ? 0 : v < normal ? (v - normal) / (normal - low) : (v - normal) / (high - normal)
            v = Float(fixed(v)) / 65536
            if at != 0, i < maps { v = Self.bend(v, b, p &+ 2, b.fit(b.u16(p), p &+ 2, 4)); p &+= 2 &+ b.u16(p) &* 4 }
            fine.append(fixed(v))
        }
        func rounded(_ v: [Int]) -> [F2Dot14] { v.map { F2Dot14(rawValue: Int16(clamping: ($0 &+ 2) &>> 2)) } }

        // Version 2 lets every axis move every other one.
        if isFinal, at != 0, b.u16(at) == 2 {
            p = at &+ 8
            for _ in 0..<maps { p &+= 2 &+ b.u16(p) &* 4 }
            let map = b.u32(p), store = b.u32(p &+ 4)
            if store != 0 {
                let variations = ItemVariations(b, at &+ store, coordinates: rounded(fine))
                for i in fine.indices {
                    let d = variations.delta(b, map: map == 0 ? 0 : at &+ map, index: i) * 4
                    fine[i] = max(-65536, min(65536, fine[i] &+ Int((max(-131072, min(131072, d)) + 0.5).rounded(.down))))
                }
            }
        }
        return rounded(fine)
    }

    /// Follows one of `avar`'s maps. Forgiving where the specification isn't: Apple ships maps that break its rules.
    private static func bend(_ v: Float, _ b: borrowing FontBytes, _ map: Int, _ count: Int) -> Float {
        func from(_ i: Int) -> Float { Float(b.i16(map &+ i &* 4)) / 16384 }
        func to(_ i: Int) -> Float { Float(b.i16(map &+ i &* 4 &+ 2)) / 16384 }
        guard count >= 2 else { return count == 0 ? v : v - from(0) + to(0) }
        var start = 0, end = count
        if from(0) == -1, to(0) == -1, from(1) == -1 { start &+= 1 }
        if from(end &- 1) == 1, to(end &- 1) == 1, from(end &- 2) == 1 { end &-= 1 }
        var i = start
        while i < end, from(i) != v { i &+= 1 }
        if i < end {
            var j = i
            while j &+ 1 < end, from(j &+ 1) == v { j &+= 1 }
            if i == j { return to(i) }
            if i &+ 2 == j { return to(i &+ 1) }
            return v < 0 ? to(j) : v > 0 ? to(i) : abs(to(i)) < abs(to(j)) ? to(i) : to(j)
        }
        i = start
        while i < end, v >= from(i) { i &+= 1 }
        if i == start { return v - from(start) + to(start) }
        if i == end { return v - from(end &- 1) + to(end &- 1) }
        return to(i &- 1) + (to(i) - to(i &- 1)) * (v - from(i &- 1)) / (from(i) - from(i &- 1))
    }
}

/// A setting of a variable font's axes that has a name, such as "Bold Condensed".
public struct NamedInstance: Sendable {
    /// Which of the font's names it has, and which is its PostScript name if there is one.
    public let nameID: Int, postScriptNameID: Int?
    /// One for each axis, in its own units.
    public let values: [Float]
}

extension FontFace {
    public var namedInstances: [NamedInstance] {
        let at = offset(of: .fvar, atLeast: 16), b = bytes
        guard at != 0 else { return [] }
        let axes = b.u16(at &+ 8), size = b.u16(at &+ 14), start = at &+ b.u16(at &+ 4) &+ axes &* b.u16(at &+ 10)
        guard size >= 4 &+ axes &* 4 else { return [] }
        return (0..<b.fit(b.u16(at &+ 12), start, size)).map { i in
            let p = start &+ i &* size, name = p &+ 4 &+ axes &* 4, postScript = size >= axes &* 4 &+ 6 ? b.u16(name) : 0xFFFF
            return NamedInstance(nameID: b.u16(p), postScriptNameID: postScript == 0xFFFF ? nil : postScript, values: (0..<axes).map { Float(b.i32(p &+ 4 &+ $0 &* 4)) / 65536 })
        }
    }
}
