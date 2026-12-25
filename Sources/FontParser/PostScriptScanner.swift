// FontParser/PostScriptScanner.swift

import FontCore

/// Goes through a PostScript program word by word, without running it.
struct PostScriptScanner {
    private let text: [UInt8]
    var at = 0
    private(set) var word = 0..<0
    init(_ text: [UInt8]) { self.text = text }

    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || 9...13 ~= c || c == 0 }
    private static func isRegular(_ c: UInt8) -> Bool {
        switch c {
        case 0, 9...13, 32, 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25: false
        default: true
        }
    }

    /// Goes to the next word: a name with its slash, a number, an operator, a bracket, or a whole string.
    mutating func next() -> Bool {
        while at < text.count {
            if Self.isSpace(text[at]) { at &+= 1 } else if text[at] == 0x25 { while at < text.count, text[at] != 10, text[at] != 13 { at &+= 1 } } else { break }
        }
        guard at < text.count else { word = at..<at; return false }
        let start = at, c = text[at]
        at &+= 1
        switch c {
        case 0x28:
            var depth = 1
            while at < text.count, depth > 0 {
                if text[at] == 0x5C { at &+= 1 } else if text[at] == 0x28 { depth &+= 1 } else if text[at] == 0x29 { depth &-= 1 }
                at &+= 1
            }
            at = min(at, text.count)
        case 0x3C where at < text.count && text[at] != 0x3C: while at < text.count, text[at &- 1] != 0x3E { at &+= 1 }
        case 0x3C, 0x3E: if at < text.count, text[at] == c { at &+= 1 }
        default: if c == 0x2F || Self.isRegular(c) { while at < text.count, Self.isRegular(text[at]) { at &+= 1 } }
        }
        word = start..<at
        return true
    }

    func isAt(_ s: String) -> Bool { s.utf8.count == word.count && s.utf8.elementsEqual(text[word]) }
    var first: UInt8 { word.isEmpty ? 0 : text[word.lowerBound] }
    /// A name without its slash, or any other word.
    var name: String { String(decoding: text[(first == 0x2F ? word.lowerBound &+ 1 : word.lowerBound)..<word.upperBound], as: UTF8.self) }

    /// A string without its parentheses, in Latin-1.
    var string: String {
        var out = String.UnicodeScalarView(), i = word.lowerBound &+ 1
        guard first == 0x28 else { return "" }
        while i < word.upperBound &- 1 {
            var c = text[i]
            i &+= 1
            if c == 0x5C, i < word.upperBound &- 1 {
                c = text[i]; i &+= 1
                switch c {
                case 0x30...0x37:
                    var v = Int(c &- 0x30), n = 1
                    while n < 3, i < word.upperBound &- 1, 0x30...0x37 ~= text[i] { v = v &* 8 &+ Int(text[i] &- 0x30); i &+= 1; n &+= 1 }
                    c = UInt8(truncatingIfNeeded: v)
                case 0x6E, 0x72, 0x74, 0x62, 0x66: c = 32
                case 10, 13: continue
                default: break
                }
            }
            out.append(Unicode.Scalar(c))
        }
        return String(out)
    }

    /// The number that this word is.
    var number: Double? {
        var v = 0.0, i = word.lowerBound, digits = 0, isNegative = false
        if i < word.upperBound, text[i] == 0x2D || text[i] == 0x2B { isNegative = text[i] == 0x2D; i &+= 1 }
        while i < word.upperBound, 0x30...0x39 ~= text[i] { v = v * 10 + Double(text[i] &- 0x30); digits &+= 1; i &+= 1 }
        if i < word.upperBound, text[i] == 0x23, digits > 0, 2...36 ~= v {
            // 16#FF
            let base = Int(v)
            var whole = 0
            for c in text[i &+ 1 ..< word.upperBound] {
                let d = 0x30...0x39 ~= c ? Int(c) &- 0x30 : (c | 0x20) >= 0x61 ? Int(c | 0x20) &- 0x57 : 99
                guard d < base, whole < 1 &<< 40 else { return nil }
                whole = whole &* base &+ d
            }
            return Double(whole)
        }
        if i < word.upperBound, text[i] == 0x2E {
            var unit = 0.1
            i &+= 1
            while i < word.upperBound, 0x30...0x39 ~= text[i] { v += Double(text[i] &- 0x30) * unit; unit /= 10; digits &+= 1; i &+= 1 }
        }
        guard digits > 0 else { return nil }
        if i < word.upperBound, text[i] | 0x20 == 0x65 {
            var e = 0, isSmall = false
            i &+= 1
            if i < word.upperBound, text[i] == 0x2D || text[i] == 0x2B { isSmall = text[i] == 0x2D; i &+= 1 }
            while i < word.upperBound, 0x30...0x39 ~= text[i], e < 100 { e = e &* 10 &+ Int(text[i] &- 0x30); i &+= 1 }
            for _ in 0..<min(e, 60) { v = isSmall ? v / 10 : v * 10 }
        }
        return i == word.upperBound ? (isNegative ? -v : v) : nil
    }
    var integer: Int? { number.flatMap { abs($0) < 1e12 ? Int($0) : nil } }

    /// The number, or all numbers of the list, that comes next.
    mutating func numbers() -> [Double] {
        guard next() else { return [] }
        if let v = number { return [v] }
        guard first == 0x5B || first == 0x7B else { return [] }
        var out: [Double] = []
        while next(), first != 0x5D, first != 0x7D, out.count < 1000 { if let v = number { out.append(v) } }
        return out
    }
    /// Skips the space after the word, and takes that many bytes.
    mutating func bytes(_ count: Int) -> ArraySlice<UInt8>? {
        guard count >= 0, count < text.count &- at else { return nil }
        let start = at &+ 1
        at = start &+ count
        return text[start..<at]
    }
    /// Everything after the word and the end of its line.
    var rest: ArraySlice<UInt8> {
        var i = at
        while i < text.count, Self.isSpace(text[i]), i &- at < 8 { i &+= 1 }
        return text[i...]
    }
    /// Everything after the word and one space.
    var restAsItIs: ArraySlice<UInt8> { text[min(at &+ 1, text.count)...] }
}
