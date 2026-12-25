// FontRules/PatternFormat.swift
// Writes patterns in any form, in the small language of `fc-list --format`.

import FontCore
import FontUnicode

extension FontPattern {
    /// The pattern in the form that `format` describes, `nil` if that has a mistake.
    ///
    ///     font.formatted("%{family[0]}: %{file|basename}\n")
    ///
    /// Inside `%{…}` is one of these, and `|` with a converter may follow. A number after `%` is the width, below zero to start at the left.
    ///
    /// | | |
    /// |-|-|
    /// | `family` | the values of a property |
    /// | `family[0]` | one of them |
    /// | `family=`, `:family` | with its name, with a colon |
    /// | `family:-none` | what to write if there is none |
    /// | `#family` | how many values there are |
    /// | `{…}` | something in this language |
    /// | `+family,style{…}`, `-file{…}` | that for a pattern with only these properties, or without them |
    /// | `?file,!style{…}{…}` | the first if there are these properties, or else the second |
    /// | `[]family,familylang{…}` | that for each of the values |
    /// | `=unparse` | the pattern as text. Also `=fcmatch`, `=fclist`, `=fccat` and `=pkgkit` |
    ///
    /// Converters are `basename`, `dirname`, `downcase`, `shescape`, `cescape`, `xmlescape`, `delete(…)`, `escape(…)`, `translate(…,…)` and `const`.
    public func formatted(_ format: String) -> String? {
        var f = PatternFormatter(format: Array(format.utf8))
        guard f.expression(self, until: nil) else { return nil }
        return String(decoding: f.out, as: UTF8.self)
    }
}

private struct PatternFormatter {
    let format: [UInt8]
    var at = 0
    var out: [UInt8] = []
    /// The property that converters may want to know about.
    private var word: [UInt8] = []

    init(format: [UInt8]) { self.format = format }

    private static let forms = [
        "fccat": "\"%{file|basename|cescape}\" %{index} \"%{-file{%{=unparse|cescape}}}\"",
        "fcmatch": "%{file:-<unknown filename>|basename}: \"%{family[0]:-<unknown family>}\" \"%{style[0]:-<unknown style>}\"",
        "fclist": "%{?file{%{file}: }}%{-file{%{=unparse}}}",
        "pkgkit": "%{[]family{font(%{family|downcase|delete( )})\n}}%{[]lang{font(:lang=%{lang|downcase|translate(_,-)})\n}}",
    ]

    // MARK: - Reading

    private var next: UInt8? { at < format.count ? format[at] : nil }
    private mutating func take(_ c: Unicode.Scalar) -> Bool {
        if next != UInt8(ascii: c) { return false }
        at += 1
        return true
    }
    /// After a backslash.
    private mutating func escaped() -> UInt8? {
        guard let c = next else { return nil }
        at += 1
        return [0x61: 7, 0x62: 8, 0x66: 12, 0x6E: 10, 0x72: 13, 0x74: 9, 0x76: 11][c] ?? c
    }
    private mutating func text(until isEnd: (UInt8) -> Bool) -> [UInt8]? {
        var s: [UInt8] = []
        while let c = next {
            if c == 0x5C { at += 1; if let e = escaped() { s.append(e) }; continue }
            if isEnd(c) { break }
            s.append(c); at += 1
        }
        return s.isEmpty ? nil : s
    }
    private mutating func readWord() -> Bool {
        guard let w = text(until: { !(0x30...0x39 ~= $0 || 0x41...0x5A ~= $0 || 0x61...0x7A ~= $0 || $0 > 0x7E) }) else { return false }
        word = w
        return true
    }
    private mutating func characters(until end: Unicode.Scalar) -> [UInt8]? { text { $0 == 0x7D || $0 == UInt8(ascii: end) } }
    private var property: FontProperty { FontProperty(String(decoding: word, as: UTF8.self)) }
    private mutating func properties() -> [FontProperty]? {
        var all: [FontProperty] = []
        repeat { if !readWord() { return nil }; all.append(property) } while take(",")
        return all
    }
    private mutating func number() -> Int {
        let isNegative = take("-")
        var n = 0
        while let c = next, 0x30...0x39 ~= c { n = min(n * 10 + Int(c - 0x30), 1 << 20); at += 1 }
        return isNegative ? -n : n
    }

    // MARK: - Writing

    mutating func expression(_ p: FontPattern, until end: UInt8?) -> Bool {
        while let c = next, c != end {
            at += 1
            if c == 0x5C { if let e = escaped() { out.append(e) } } else if c != 0x25 { out.append(c) } else if !field(p) { return false }
        }
        return true
    }
    private mutating func part(_ p: FontPattern) -> Bool { take("{") && expression(p, until: 0x7D) && take("}") }
    /// Goes past something in braces.
    private mutating func skip() -> Bool {
        guard take("{") else { return false }
        var depth = 1
        while depth > 0, let c = next { at += 1; if c == 0x5C { at += 1 } else if c == 0x7B { depth += 1 } else if c == 0x7D { depth -= 1 } }
        return depth == 0
    }

    private mutating func field(_ p: FontPattern) -> Bool {
        if take("%") { out.append(0x25); return true }
        let width = number(), start = out.count
        guard take("{") else { return false }
        var isRight: Bool
        switch next {
        case UInt8(ascii: "{"): isRight = part(p)
        case UInt8(ascii: "="): at += 1; isRight = readWord() && form(p)
        case UInt8(ascii: "#"): at += 1; isRight = readWord(); out += String(p[property].count).utf8
        case UInt8(ascii: "+"), UInt8(ascii: "-"):
            let isOnly = take("+")
            if !isOnly { at += 1 }
            guard let names = properties() else { return false }
            isRight = part(FontPattern(elements: p.elements.filter { names.contains($0.property) == isOnly }))
        case UInt8(ascii: "?"):
            at += 1
            var fits = true
            repeat { let isNot = take("!"); if !readWord() { return false }; fits = fits && p.has(property) != isNot } while take(",")
            isRight = fits ? part(p) && (next != 0x7B || skip()) : skip() && (next != 0x7B || part(p))
        case UInt8(ascii: "["): at += 1; isRight = take("]") && each(p)
        default: isRight = values(p)
        }
        while isRight, take("|") { isRight = convert(from: start) }
        let missing = abs(width) - (out.count - start)
        if missing > 0 { out.insert(contentsOf: [UInt8](repeating: 0x20, count: missing), at: width < 0 ? out.count : start) }
        return isRight && take("}")
    }

    private mutating func form(_ p: FontPattern) -> Bool {
        let name = String(decoding: word, as: UTF8.self)
        if name == "unparse" { out += p.description.utf8; return true }
        guard let s = Self.forms[name].flatMap({ p.formatted($0) }) else { return false }
        out += s.utf8
        return true
    }

    private mutating func each(_ p: FontPattern) -> Bool {
        guard let names = properties() else { return false }
        var values = names.map { p[$0] }
        if names.count == 1, case .languages(let l)? = values[0].first { values[0] = l.names.map { .text($0) } }
        let start = at, n = values.map { $0.count }.max() ?? 0
        if n == 0 { return skip() }
        for i in 0..<n {
            var one = p
            for (q, v) in zip(names, values) { one[q] = i < v.count ? [v[i]] : [] }
            at = start
            if !part(one) { return false }
        }
        return true
    }

    private mutating func values(_ p: FontPattern) -> Bool {
        let hasColon = take(":")
        guard readWord() else { return false }
        var index: Int?, other: [UInt8]?
        if take("[") { index = number(); if index! < 0 || !take("]") { return false } }
        let hasName = take("=")
        if take(":") { guard take("-"), let s = characters(until: "|") else { return false }; other = s }
        var all = p[property]
        if all.isEmpty, other == nil { return true }
        if hasColon { out.append(0x3A) }
        if hasName { out += word + [0x3D] }
        if let index { all = index < all.count ? [all[index]] : [] }
        out += all.isEmpty ? other ?? [] : Array(all.map { $0.text }.joined(separator: ",").utf8)
        return true
    }

    /// Changes what was written since `start`.
    private mutating func convert(from start: Int) -> Bool {
        let subject = property
        guard readWord() else { return false }
        let s = Array(out[start...])
        out.removeSubrange(start...)
        func either(_ marks: [UInt8], _ body: (UInt8, Int) -> [UInt8]) -> [UInt8] { s.flatMap { c in marks.firstIndex(of: c).map { body(c, $0) } ?? [c] } }
        switch String(decoding: word, as: UTF8.self) {
        case "downcase": out += String(decoding: s, as: UTF8.self).lowercased().utf8
        case "basename": out += s.lastIndex(of: 0x2F).map { s[($0 + 1)...] } ?? s[...]
        case "dirname": out += s.lastIndex(of: 0x2F).map { s[..<$0] } ?? [0x2E]
        case "cescape": out += either(Array("\\\"".utf8)) { c, _ in [0x5C, c] }
        case "shescape": out += [0x27] + either([0x27]) { _, _ in Array("'\\''".utf8) } + [0x27]
        case "xmlescape": out += either(Array("&<>".utf8)) { _, i in Array(["&amp;", "&lt;", "&gt;"][i].utf8) }
        case "delete", "escape":
            let isEscape = word.first == UInt8(ascii: "e")
            guard take("("), let marks = characters(until: ")"), take(")") else { return false }
            out += either(marks) { c, _ in isEscape ? [marks[0], c] : [] }
        case "translate":
            guard take("("), let old = characters(until: ","), take(","), let new = characters(until: ")"), take(")") else { return false }
            out += either(old) { _, i in [i < new.count ? new[i] : new[new.count - 1]] }
        case "const":
            guard let v = Int(String(decoding: s, as: UTF8.self)), let name = subject.word(for: v) else { return false }
            out += name.utf8
        default: return false
        }
        word = Array(subject.name.utf8)
        return true
    }
}
