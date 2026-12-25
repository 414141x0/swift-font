// FontRules/FontPattern.swift
// What somebody wants of a font, or what a font is like: lists of values by property.

import FontCore
import FontShaper

/// Something that can be on or off, or either.
public enum RuleFlag: UInt8, Sendable {
    case off, on, any

    /// Understands `true`, `no`, `on`, `dontcare`, `1` and so on by how they start.
    public init?(_ text: String) {
        let s = text.utf8.prefix(2).map { $0 | 0x20 }
        switch s.first {
        case UInt8(ascii: "t"), UInt8(ascii: "y"), UInt8(ascii: "1"): self = .on
        case UInt8(ascii: "f"), UInt8(ascii: "n"), UInt8(ascii: "0"): self = .off
        case UInt8(ascii: "d"), UInt8(ascii: "x"), UInt8(ascii: "2"): self = .any
        case UInt8(ascii: "o") where s.count == 2 && s[1] == UInt8(ascii: "n"): self = .on
        case UInt8(ascii: "o") where s.count == 2 && s[1] == UInt8(ascii: "f"): self = .off
        case UInt8(ascii: "o") where s.count == 2 && s[1] == UInt8(ascii: "r"): self = .any
        default: return nil
        }
    }
}

/// Four numbers that stretch and slant glyphs: a point goes to `xx·x + xy·y`, `yx·x + yy·y`.
public struct RuleMatrix: Hashable, BitwiseCopyable, Sendable {
    public var xx, xy, yx, yy: Double
    public static let identity = RuleMatrix(xx: 1, xy: 0, yx: 0, yy: 1)
    public init(xx: Double, xy: Double, yx: Double, yy: Double) { self.xx = xx; self.xy = xy; self.yx = yx; self.yy = yy }

    static func * (a: Self, b: Self) -> Self {
        Self(xx: a.xx * b.xx + a.xy * b.yx, xy: a.xx * b.xy + a.xy * b.yy, yx: a.yx * b.xx + a.yy * b.yx, yy: a.yx * b.xy + a.yy * b.yy)
    }
}

public enum PatternValue: Hashable, Sendable {
    case none
    case integer(Int), number(Double), text(String), flag(RuleFlag), matrix(RuleMatrix), characters(CharacterCoverage), languages(LanguageSet)
    /// From the first number to the second.
    case range(Double, Double)

    /// The value as a pattern has it.
    public var text: String {
        switch self {
        case .none: return ""
        case .integer(let v): return String(v)
        case .number(let v): return shortText(v)
        case .text(let v): return v
        case .flag(let v): return v == .on ? "True" : v == .off ? "False" : "DontCare"
        case .matrix(let m): return "\(shortText(m.xx)) \(shortText(m.xy)) \(shortText(m.yx)) \(shortText(m.yy))"
        case .languages(let v): return v.text
        case .range(let a, let b): return "[\(shortText(a)) \(shortText(b))]"
        case .characters(let v):
            var out = "", first = UInt32.max, last = UInt32.max
            func flush() {
                guard first != .max else { return }
                if !out.isEmpty { out += " " }
                out += String(first, radix: 16)
                if last != first { out += "-" + String(last, radix: 16) }
            }
            v.forEach { c in if last != .max, c == last + 1 { last = c } else { flush(); first = c; last = c } }
            flush()
            return out
        }
    }

    /// Reads a value of the kind that `property` has. `nil` if it is of another.
    init?(_ s: String, for property: FontProperty) {
        func constant(_ s: some StringProtocol) -> Double? { property.value(named: String(s)).map(Double.init) }
        /// The numbers in brackets.
        func pair(_ s: Substring) -> (String, String)? {
            let parts = s.split(separator: " ")
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        switch property.kind {
        case .any, .text: self = .text(s)
        case .integer: self = .integer(property.value(named: s) ?? leadingNumber(s.utf8, isWhole: true).flatMap { Int(exactly: $0.value) } ?? 0)
        case .number: self = .number(leadingNumber(s.utf8)?.value ?? 0)
        case .flag: self = .flag(RuleFlag(s) ?? .off)
        case .languages: self = .languages(LanguageSet(text: s))
        case .matrix:
            let v = s.split(separator: " ").map { leadingNumber($0.utf8)?.value ?? 0 }, m = RuleMatrix.identity
            self = .matrix(RuleMatrix(xx: v.count > 0 ? v[0] : m.xx, xy: v.count > 1 ? v[1] : m.xy, yx: v.count > 2 ? v[2] : m.yx, yy: v.count > 3 ? v[3] : m.yy))
        case .characters:
            var ranges: [ClosedRange<UInt32>] = []
            for part in s.split(separator: " ") {
                let ends = part.split(separator: "-").map { UInt32($0, radix: 16) }
                guard 1...2 ~= ends.count, let a = ends[0], let b = ends[ends.count - 1], a <= b, b <= 0x10FFFF else { return nil }
                ranges.append(a...b)
            }
            self = .characters(CharacterCoverage(any: ranges))
        case .range:
            if s.utf8.first == 0x5B, s.utf8.last == 0x5D, let (a, b) = pair(s.dropFirst().dropLast()), let a = constant(a) ?? leadingNumber(a.utf8)?.value, let b = constant(b) ?? leadingNumber(b.utf8)?.value {
                self = .range(a, b)
            } else if let v = constant(s) { self = .number(v) } else if let (v, n) = leadingNumber(s.utf8), n == s.utf8.count { self = .number(v) } else { return nil }
        }
    }

    /// The ends of a range, or a number as one.
    var range: (low: Double, high: Double)? {
        switch self {
        case .integer(let v): (Double(v), Double(v))
        case .number(let v): (v, v)
        case .range(let a, let b): (a, b)
        default: nil
        }
    }
    var number: Double? { if case .range = self { nil } else { range?.low } }
}

extension CharacterCoverage {
    /// The characters in `ranges`, in whatever order those are.
    package init(any ranges: [ClosedRange<UInt32>]) {
        var sorted: [ClosedRange<UInt32>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let l = sorted.last, r.lowerBound <= l.upperBound { sorted[sorted.count - 1] = l.lowerBound...max(l.upperBound, r.upperBound) } else { sorted.append(r) }
        }
        self.init(sorted)
    }
}

/// How much a value matters. What was asked for by name is strong, what rules add in case that isn't there is weak.
public enum ValueBinding: Sendable { case weak, strong }

/// A description of a font by its properties, each with any number of values, best first.
///
///     var wanted: FontPattern = "Helvetica,Arial-12:bold:lang=ja"
///     wanted[.slant] = [.integer(100)]
///
/// This is the text that rule files and other programs use too: families, sizes, and then properties, which can be words
/// such as `bold` too. `\` takes away the meaning of `-`, `:`, `,` and `=`.
public struct FontPattern: Equatable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    struct Entry: Hashable, Sendable { var value: PatternValue; var binding = ValueBinding.strong }
    struct Element: Equatable, Sendable { let property: FontProperty; var entries: [Entry] }
    /// In the order of their properties. None is empty.
    private(set) var elements: [Element] = []

    public init() {}
    /// The elements have to be in order.
    init(elements: [Element]) { self.elements = elements }
    public init(stringLiteral text: String) { self.init(text) }

    /// Reads a pattern. What makes no sense is left out.
    public init(_ text: String) {
        let s = Array(text.utf8)
        var p = 0
        /// What stands before the next of `ends`, and which of them that is.
        func next(_ ends: String) -> (text: String, end: UInt8) {
            var out: [UInt8] = []
            while p < s.count, s[p] == 0x20 || 0x09...0x0D ~= s[p] { p &+= 1 }
            while p < s.count {
                if s[p] == 0x5C { p &+= 1; if p == s.count { break } } else if ends.utf8.contains(s[p]) { break }
                out.append(s[p])
                p &+= 1
            }
            let end = p < s.count ? s[p] : 0
            p &+= 1
            return (String(decoding: out, as: UTF8.self), end)
        }
        var part = next("-,:")
        while true {
            if !part.text.isEmpty { append(.family, .text(part.text)) }
            if part.end != 0x2C { break }
            part = next("-,:")
        }
        if part.end == 0x2D {
            repeat {
                part = next("-,:")
                if part.text.hasPrefix("["), let v = PatternValue(part.text, for: .size) { append(.size, v) } else if let v = leadingNumber(part.text.utf8)?.value { append(.size, .number(v)) }
            } while part.end == 0x2C
        }
        while part.end == 0x3A {
            part = next("=_:")
            if part.text.isEmpty { continue }
            if part.end == 0x3D || part.end == 0x5F {
                let property = FontProperty(part.text)
                repeat {
                    part = next(":,")
                    if let v = PatternValue(part.text, for: property) { append(property, v) }
                } while part.end == 0x2C
            } else if let c = FontProperty.constant(part.text) { append(c.property, c.property.kind == .flag ? .flag(.on) : .integer(c.value)) }
        }
    }

    /// The pattern as text that `init(_:)` can read again.
    public var description: String {
        func list(_ p: FontProperty, _ marks: String) -> String {
            self[p].map { v in
                var out: [UInt8] = []
                for c in v.text.utf8 { if marks.utf8.contains(c) || c == 0x20 && out.isEmpty { out.append(0x5C) }; out.append(c) }
                return String(decoding: out, as: UTF8.self)
            }.joined(separator: ",")
        }
        var out = list(.family, "\\-:,")
        let sizes = list(.size, "\\-:,")
        if !sizes.isEmpty { out += "-" + sizes }
        for e in elements where e.property != .family && e.property != .size { out += ":" + e.property.name + "=" + list(e.property, "\\=_:,") }
        return out
    }

    // MARK: - Values

    private func position(_ p: FontProperty) -> Int { partitionPoint(elements.count) { elements[$0].property < p } }

    subscript(entries p: FontProperty) -> [Entry] {
        get { let i = position(p); return i < elements.count && elements[i].property == p ? elements[i].entries : [] }
        set {
            let i = position(p)
            if i < elements.count, elements[i].property == p { if newValue.isEmpty { elements.remove(at: i) } else { elements[i].entries = newValue } }
            else if !newValue.isEmpty { elements.insert(Element(property: p, entries: newValue), at: i) }
        }
    }

    /// The values of a property, best first. Values of a kind that the property can't have are dropped.
    public subscript(_ p: FontProperty) -> [PatternValue] {
        get { self[entries: p].map { $0.value } }
        set { self[entries: p] = newValue.filter(p.accepts).map { Entry(value: $0) } }
    }
    public var properties: [FontProperty] { elements.map { $0.property } }
    public func has(_ p: FontProperty) -> Bool { let i = position(p); return i < elements.count && elements[i].property == p }

    public mutating func append(_ p: FontProperty, _ value: PatternValue, _ binding: ValueBinding = .strong) {
        if value != .none, p.accepts(value) { self[entries: p].append(Entry(value: value, binding: binding)) }
    }

    public func first(_ p: FontProperty) -> PatternValue? { let i = position(p); return i < elements.count && elements[i].property == p ? elements[i].entries[0].value : nil }

    /// The first value of a property, if it is of this kind.
    public func text(_ p: FontProperty) -> String? { if case .text(let v)? = first(p) { v } else { nil } }
    public func number(_ p: FontProperty) -> Double? { first(p)?.number }
    public func integer(_ p: FontProperty) -> Int? { first(p)?.number.flatMap { Int(exactly: $0.rounded(.towardZero)) } }
    public func flag(_ p: FontProperty) -> Bool? { if case .flag(let v)? = first(p) { v == .on } else { nil } }
    public func characters(_ p: FontProperty = .characters) -> CharacterCoverage? { if case .characters(let v)? = first(p) { v } else { nil } }
    public func languages(_ p: FontProperty = .languages) -> LanguageSet? {
        switch first(p) {
        case .languages(let v)?: v
        case .text(let v)?: LanguageSet([v])
        default: nil
        }
    }
}
