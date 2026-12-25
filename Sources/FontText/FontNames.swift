// FontText/FontNames.swift
// Descriptions of fonts as text: "Noto Sans, Helvetica Semi-Bold Italic 12 @wdth=80 #smcp".

import FontCore
import FontLayout
import FontParser
import FontShaper

/// Words for what a font is like. Their hyphens can be left out, and so can the case.
enum FontWords {
    static let weights: [(String, Float)] = [
        ("Thin", 100), ("Ultra-Light", 200), ("Extra-Light", 200), ("Light", 300), ("Semi-Light", 350), ("Demi-Light", 350), ("Book", 380), ("Regular", 400), ("Medium", 500),
        ("Semi-Bold", 600), ("Demi-Bold", 600), ("Bold", 700), ("Ultra-Bold", 800), ("Extra-Bold", 800), ("Heavy", 900), ("Black", 900),
        ("Ultra-Heavy", 1000), ("Extra-Heavy", 1000), ("Ultra-Black", 1000), ("Extra-Black", 1000),
    ]
    static let widths: [(String, Float)] = [
        ("Ultra-Condensed", 50), ("Extra-Condensed", 62.5), ("Condensed", 75), ("Semi-Condensed", 87.5), ("Semi-Expanded", 112.5), ("Expanded", 125), ("Extra-Expanded", 150), ("Ultra-Expanded", 200),
    ]
    static let slants: [(String, Bool)] = [("Roman", false), ("Italic", true), ("Oblique", true)]
    static let capitals: [(String, Capitals)] = [
        ("Small-Caps", .small), ("All-Small-Caps", .allSmall), ("Petite-Caps", .petite), ("All-Petite-Caps", .allPetite), ("Unicase", .unicase), ("Title-Caps", .titling),
    ]

    static func find<V>(_ word: String, in table: [(String, V)]) -> V? {
        func plain(_ s: String) -> [UInt8] { s.utf8.compactMap { $0 == 0x2D ? nil : $0 | 0x20 } }
        let w = plain(word)
        return table.first { plain($0.0) == w }?.1
    }
    /// What the word that comes closest to a number means.
    static func name(_ v: Float, in table: [(String, Float)]) -> String { table.min { abs($0.1 - v) < abs($1.1 - v) }!.0 }

    /// Settings such as `wght=700,ital=1` for axes and `smcp, -liga, ss01=2, "kern" off` for features.
    static func settings(_ s: String) -> [(tag: Tag, value: Float)]? {
        var out: [(tag: Tag, value: Float)] = []
        for part in s.split(separator: ",") {
            var words = part.split { " =\t\n'\"".contains($0) }.map(String.init), value: Float = 1
            guard var name = words.first else { continue }
            if name.hasPrefix("-") { value = 0; name.removeFirst() } else if name.hasPrefix("+") { name.removeFirst() }
            words.removeFirst()
            if let w = words.first { guard let v = w == "on" ? 1 : w == "off" ? 0 : Float(w) else { return nil }; value = v }
            guard 1...4 ~= name.utf8.count, words.count < 2 else { return nil }
            out.append((Tag(ascii: name), value))
        }
        return out
    }
    static func text(_ v: Float) -> String { v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(v) }
}

extension FontDescriptor {
    /// Reads a description as people write it: families, what they should be like, a size, and settings for axes and features. All parts
    /// can be left out. Families after the first are used if that isn't there, and for characters it doesn't have.
    ///
    ///     FontDescriptor("Avenir Next, Sans Semi-Bold Italic 12")
    ///     FontDescriptor("Inter 14 @opsz=20,wght=450 #tnum,-liga")
    public init(_ description: String) {
        self.init()
        var rest = Array(description.utf8)
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || 0x09...0x0D ~= c }
        /// The last word. A comma ends it only if it is in the way of families.
        func last(_ stops: Bool) -> Range<Int> {
            var end = rest.count
            while end > 0, isSpace(rest[end &- 1]) { end &-= 1 }
            var start = end
            while start > 0, !isSpace(rest[start &- 1]), !(stops && rest[start &- 1] == 0x2C) { start &-= 1 }
            return start..<end
        }
        func text(_ r: Range<Int>) -> String { String(decoding: rest[r], as: UTF8.self) }
        for _ in 0..<2 {
            let r = last(false)
            guard r.count > 1, rest[r.lowerBound] == 0x40 || rest[r.lowerBound] == 0x23, let all = FontWords.settings(text(r.lowerBound &+ 1..<r.upperBound)) else { break }
            if rest[r.lowerBound] == 0x40 { variation = all.map { FontAxisSetting(tag: $0.tag, value: $0.value) } } else { features = all.map { FontFeature($0.tag, UInt32(max(0, $0.value))) } }
            rest.removeSubrange(r.lowerBound...)
        }
        var r = last(true), word = text(r)
        if word.hasSuffix("px") { word.removeLast(2) }
        if let first = word.utf8.first, 0x30...0x39 ~= first || first == 0x2E, let v = Float(word), v >= 0, v < 1e6 { size = v; rest.removeSubrange(r.lowerBound...) }
        while true {
            r = last(true); word = text(r)
            if r.isEmpty { break }
            if let v = FontWords.find(word, in: FontWords.weights) { weight = v; if v >= 600 { traits.insert(.bold) } }
            else if let v = FontWords.find(word, in: FontWords.widths) { width = v }
            else if let v = FontWords.find(word, in: FontWords.slants) { if v { traits.insert(.italic) } }
            else if let v = FontWords.find(word, in: FontWords.capitals) { capitals = v }
            else if FontWords.find(word, in: [("Normal", true)]) == nil { break }
            rest.removeSubrange(r.lowerBound...)
        }
        let families = rest.split(separator: 0x2C).compactMap { part -> String? in
            guard let a = part.firstIndex(where: { !isSpace($0) }), let b = part.lastIndex(where: { !isSpace($0) }) else { return nil }
            return String(decoding: part[a...b], as: UTF8.self)
        }
        family = families.first
        let mine = self
        cascade = families.dropFirst().map { f in mine.with { $0.family = f; $0.cascade = [] } }
    }

    /// The description as text that `init(_:)` can read again.
    public var text: String {
        var out = ([family ?? name].compactMap { $0 } + cascade.compactMap { $0.family }).joined(separator: ","), words: [String] = []
        if let weight, weight != 400 { words.append(FontWords.name(weight, in: FontWords.weights)) } else if weight == nil, traits.contains(.bold) { words.append("Bold") }
        if traits.contains(.italic) { words.append("Italic") }
        if let width, width != 100 { words.append(FontWords.name(width, in: FontWords.widths + [("", 100)])) }
        if capitals != .normal { words.append(FontWords.capitals.first { $0.1 == capitals }!.0) }
        words.removeAll { $0.isEmpty }
        // A comma keeps a family's own words out of the way.
        if let w = out.split(whereSeparator: { $0 == " " || $0 == "," }).last.map(String.init) {
            let isWord = FontWords.find(w, in: FontWords.weights + [("Normal", 0)]) != nil || FontWords.find(w, in: FontWords.widths) != nil || FontWords.find(w, in: FontWords.slants) != nil || FontWords.find(w, in: FontWords.capitals) != nil
            if isWord || Float(w) != nil && words.isEmpty && size == nil { out += "," }
        }
        if out.isEmpty, words.isEmpty { words.append("Normal") }
        for w in words { out += (out.isEmpty ? "" : " ") + w }
        if let size { out += " " + FontWords.text(size) }
        if !variation.isEmpty { out += " @" + variation.map { "\($0.tag.string)=\(FontWords.text($0.value))" }.joined(separator: ",") }
        if !features.isEmpty { out += " #" + features.map { "\($0.tag.string)=\($0.value)" }.joined(separator: ",") }
        return out
    }
}
