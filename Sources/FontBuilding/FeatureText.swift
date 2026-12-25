// FontBuilding/FeatureText.swift
// The words of a feature file.

import FontCore

/// Why a feature file can't be read, and where.
public struct FeatureFileError: Error, Hashable, Sendable {
    public var message: String
    /// From 1.
    public var line: Int
    /// The included file, or `nil` for the one that was given.
    public var file: String?
    public init(message: String, line: Int, file: String? = nil) { self.message = message; self.line = line; self.file = file }
}

struct FeatureToken {
    enum Kind: Equatable {
        case name(String), glyphClass(String), glyphNumber(Int), number(Float, hasPoint: Bool), text(String), symbol(UInt8), end
    }
    var kind: Kind
    var line = 0, file = 0
}

struct FeatureScanner {
    static let symbols = Array(",:;-'{}[]<>()=".utf8)
    private(set) var tokens: [FeatureToken] = []
    private(set) var files: [String?] = []

    private static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    private static func startsName(_ c: UInt8) -> Bool { c >= 0x41 && c <= 0x5A || c >= 0x61 && c <= 0x7A || "_+*:.^~!\\".utf8.contains(c) }
    private static func isInName(_ c: UInt8) -> Bool { startsName(c) || isDigit(c) || c == 0x2F || c == 0x2D }

    mutating func read(_ text: String, name: String?, depth: Int = 0, include: (String) -> String?) throws(FeatureFileError) {
        let s = Array(text.utf8), file = files.count
        files.append(name)
        var i = s.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0, line = 1
        func fail(_ message: String) -> FeatureFileError { FeatureFileError(message: message, line: line, file: name) }
        func string(_ r: Range<Int>) -> String { String(decoding: s[r], as: UTF8.self) }
        func end(_ from: Int, _ test: (UInt8) -> Bool) -> Int { var k = from; while k < s.count, test(s[k]) { k &+= 1 }; return k }
        while i < s.count {
            let c = s[i], next = i &+ 1 < s.count ? s[i &+ 1] : 0, start = i
            var kind: FeatureToken.Kind
            if c == 0x0A { line &+= 1; i &+= 1; continue }
            if c <= 0x20 { i &+= 1; continue }
            if c == 0x23 { i = end(i) { $0 != 0x0A && $0 != 0x0D }; continue }
            if c == 0x5C, Self.isDigit(next) {
                i = end(i &+ 1, Self.isDigit)
                kind = .glyphNumber(Int(string(start &+ 1..<i)) ?? -1)
            } else if c == 0x40 {
                i = end(i &+ 1, Self.isInName)
                kind = .glyphClass(string(start &+ 1..<i))
            } else if c == 0x3A, Self.isDigit(next) || next == 0x2D {
                // Between a place in the design space and the value there.
                kind = .symbol(c); i &+= 1
            } else if Self.startsName(c) {
                i = end(i &+ 1, Self.isInName)
                let word = string(start..<i)
                kind = .name(word)
                if word == "include" {
                    i = end(i) { $0 == 0x20 || $0 == 0x09 }
                    let close = end(i) { $0 != 0x29 && $0 != 0x0A }
                    guard i < s.count, s[i] == 0x28, close < s.count, s[close] == 0x29 else { throw fail("the file name after “include” isn't in parentheses") }
                    let path = string(end(i &+ 1) { $0 == 0x20 }..<close)
                    guard depth < 16 else { throw fail("files that include each other") }
                    guard let other = include(path) else { throw fail("there is no file “" + path + "”") }
                    try read(other, name: path, depth: depth &+ 1, include: include)
                    i = close &+ 1
                    continue
                }
                if word == "anon" || word == "anonymous", tokens.last.map({ $0.kind == .symbol(0x3B) || $0.kind == .symbol(0x7D) }) ?? true {
                    // Something for other programs, up to its name after a brace.
                    let from = end(i) { $0 <= 0x20 }, to = end(from, Self.isInName), tag = Array(s[from..<to])
                    if tag.isEmpty { throw fail("“anon” without a name") }
                    i = to
                    var isClosed = false
                    while i < s.count, !isClosed {
                        if s[i] == 0x0A { line &+= 1 }
                        if s[i] == 0x7D {
                            let a = end(i &+ 1) { $0 <= 0x20 }, b = a &+ tag.count
                            if b <= s.count, s[a..<b].elementsEqual(tag) {
                                let z = end(b) { $0 <= 0x20 }
                                if z < s.count, s[z] == 0x3B { i = z; isClosed = true }
                            }
                        }
                        i &+= 1
                    }
                    if !isClosed { throw fail("“anon” without an end") }
                    continue
                }
            } else if Self.isDigit(c) || c == 0x2D && Self.isDigit(next) {
                if c == 0x30, next | 0x20 == 0x78 {
                    i = end(i &+ 2) { Self.isDigit($0) || $0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x66 }
                    guard let v = Int(string(start &+ 2..<i), radix: 16) else { throw fail("not a number") }
                    kind = .number(Float(v), hasPoint: false)
                } else {
                    i = end(i &+ 1, Self.isDigit)
                    if c == 0x30, Self.isDigit(next), let v = Int(string(start..<i), radix: 8) { kind = .number(Float(v), hasPoint: false) } else {
                        if i < s.count, s[i] == 0x2E { i = end(i &+ 1, Self.isDigit) }
                        guard let v = Self.number(s[start..<i]) else { throw fail("not a number") }
                        kind = .number(v, hasPoint: s[start..<i].contains(0x2E))
                    }
                }
            } else if c == 0x22 {
                var out: [UInt8] = []
                i &+= 1
                while i < s.count, s[i] != 0x22 { if s[i] == 0x0A { line &+= 1 } else if s[i] != 0x0D { out.append(s[i]) }; i &+= 1 }
                if i == s.count { throw fail("a text without an end") }
                i &+= 1
                kind = .text(String(decoding: out, as: UTF8.self))
            } else if Self.symbols.contains(c) { kind = .symbol(c); i &+= 1 } else { throw fail("“" + String(Character(Unicode.Scalar(c))) + "” has no meaning here") }
            tokens.append(FeatureToken(kind: kind, line: line, file: file))
        }
        if depth == 0 { tokens.append(FeatureToken(kind: .end, line: line, file: file)) }
    }

    /// `-12.5`, at most nine digits before the point.
    private static func number(_ s: ArraySlice<UInt8>) -> Float? {
        var whole = 0, part = 0, scale = 1, hasPoint = false
        for c in s where c != 0x2D {
            if c == 0x2E { hasPoint = true; continue }
            let d = Int(c &- 0x30)
            if hasPoint { if scale < 1_000_000 { part = part &* 10 &+ d; scale &*= 10 } } else { whole = whole &* 10 &+ d; if whole > 0xFFFF_FFFF { return nil } }
        }
        let v = Double(whole) + Double(part) / Double(scale)
        return Float(s.first == 0x2D ? -v : v)
    }
}
