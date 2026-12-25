// FontShaper/FeatureSyntax.swift
// Features as people write them.

import FontCore

extension FontFeature: ExpressibleByStringLiteral {
    /// Reads a setting written as in CSS, or shorter: `kern`, `-liga`, `aalt=2`, `kern[3:5]=0`, `"ss01" on`.
    ///
    /// The numbers in brackets are offsets into the text, from the first up to but not including the second.
    public init?(parsing text: String) {
        let s = Array(text.utf8)
        var i = 0
        func skipSpaces() { while i < s.count, s[i] == 0x20 { i &+= 1 } }
        func take(_ c: Unicode.Scalar) -> Bool {
            guard i < s.count, s[i] == UInt8(ascii: c) else { return false }
            i &+= 1
            return true
        }
        func number() -> UInt32? {
            skipSpaces()
            var v: UInt32 = 0, isThere = false
            while i < s.count, s[i] &- 0x30 < 10 {
                let (m, a) = v.multipliedReportingOverflow(by: 10), (n, b) = m.addingReportingOverflow(UInt32(s[i] &- 0x30))
                if a || b { return nil }
                v = n; isThere = true; i &+= 1
            }
            return isThere ? v : nil
        }
        skipSpaces()
        var value: UInt32 = take("-") ? 0 : 1
        if value == 1 { _ = take("+") }
        skipSpaces()
        let quote: Unicode.Scalar? = take("'") ? "'" : take("\"") ? "\"" : nil
        let name = i
        while i < s.count, s[i] != 0x20, s[i] != 0x3D, s[i] != 0x5B, quote.map({ s[i] != UInt8(ascii: $0) }) ?? true { i &+= 1 }
        guard 1...4 ~= i &- name else { return nil }
        let tag = Tag(ascii: String(decoding: s[name..<i], as: UTF8.self))
        if let quote, i &- name != 4 || !take(quote) { return nil }
        var start: UInt32 = 0, end = UInt32.max
        skipSpaces()
        if take("[") {
            let a = number()
            start = a ?? 0
            if take(":") || take(";") { end = number() ?? .max } else if let a { end = a &+ 1 }
            guard take("]") else { return nil }
        }
        skipSpaces()
        let hasEquals = take("=")
        if let v = number() { value = v } else {
            let word = s[i...].prefix { $0 != 0x20 }.map { $0 | 0x20 }
            if word == [0x6F, 0x6E] { value = 1; i &+= 2 } else if word == [0x6F, 0x66, 0x66] { value = 0; i &+= 3 } else if hasEquals { return nil }
        }
        skipSpaces()
        guard i == s.count else { return nil }
        self.init(tag, value, from: start, to: end)
    }

    /// As `init(parsing:)`. Text that isn't a feature is a programming error.
    public init(stringLiteral text: String) {
        guard let f = FontFeature(parsing: text) else { preconditionFailure("This isn't a font feature.") }
        self = f
    }
}

extension LanguageTag: ExpressibleByStringLiteral {
    public init(stringLiteral text: String) { self.init(text) }
}
