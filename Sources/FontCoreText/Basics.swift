// FontCoreText/Basics.swift
// The few types that Core Text's functions take from elsewhere, so that `import FontCoreText` is all that a program needs.

@_exported public import CG
import FontCore
import FontShaper

public typealias CFIndex = Int
public typealias CFOptionFlags = UInt
public typealias CFStringEncoding = UInt32
public typealias UniChar = UInt16
public typealias CFString = String
public typealias CFDictionary = [String: Any]
public typealias CFData = [UInt8]
public typealias CFCharacterSet = CharacterCoverage

public struct CFRange: Hashable, Sendable {
    public var location: CFIndex, length: CFIndex
    public init(location: CFIndex = 0, length: CFIndex = 0) { self.location = location; self.length = length }
}
public func CFRangeMake(_ location: CFIndex, _ length: CFIndex) -> CFRange { CFRange(location: location, length: length) }

public enum CFComparisonResult: Int, Sendable { case compareLessThan = -1, compareEqualTo, compareGreaterThan }

/// Stands for a value that isn't there.
public struct CFNull: Hashable, Sendable { public init() {} }

/// The path of a file.
public struct CFURL: Hashable, Sendable {
    public let path: String
    public init(fileURLWithPath path: String) { self.path = path }
}
public typealias URL = CFURL

/// What went wrong with a file.
public struct CFError: Error {
    public let domain: String, code: Int, urls: [URL]
    public var userInfo: [String: Any] { urls.isEmpty ? [:] : [kCTFontManagerErrorFontURLsKey: urls] }
}

// MARK: - Text with attributes

/// A string whose parts have attributes. Positions are in UTF-16.
public class CFAttributedString {
    public typealias Key = String
    public fileprivate(set) var string: String
    /// Where each run ends, and what its characters have.
    fileprivate(set) var runs: [(end: Int, attributes: [Key: Any])]
    public var length: Int { runs.last?.end ?? 0 }

    public init(string: String, attributes: [Key: Any]? = nil) {
        let n = string.utf16.count
        self.string = string
        runs = n == 0 ? [] : [(n, attributes ?? [:])]
    }
    public init(attributedString other: CFAttributedString) { string = other.string; runs = other.runs }

    private func run(at i: Int) -> Int { partitionPoint(runs.count) { runs[$0].end <= i } }
    /// The attributes of a character, and all characters around it that got them together.
    public func attributes(at i: Int, effectiveRange: inout CFRange) -> [Key: Any] {
        let r = run(at: i), start = r == 0 ? 0 : runs[r - 1].end
        effectiveRange = CFRange(location: start, length: runs[r].end - start)
        return runs[r].attributes
    }
    public func attributes(at i: Int, effectiveRange: Never? = nil) -> [Key: Any] { runs[run(at: i)].attributes }
    public func attributedSubstring(from range: CFRange) -> CFAttributedString {
        let s = CFMutableAttributedString(attributedString: self)
        s.deleteCharacters(in: CFRange(location: range.location + range.length, length: length - range.location - range.length))
        s.deleteCharacters(in: CFRange(location: 0, length: range.location))
        return CFAttributedString(attributedString: s)
    }
}

public final class CFMutableAttributedString: CFAttributedString {
    /// Makes a run start at `i`, and returns which one.
    private func split(_ i: Int) -> Int {
        let r = partitionPoint(runs.count) { runs[$0].end <= i }
        if r < runs.count, (r == 0 ? 0 : runs[r - 1].end) != i { runs.insert((i, runs[r].attributes), at: r); return r + 1 }
        return r
    }
    private func change(_ range: CFRange, _ body: (inout [Key: Any]) -> Void) {
        if range.length == 0 { return }
        let a = split(range.location), b = split(range.location + range.length)
        for i in a..<b { body(&runs[i].attributes) }
    }
    private func replace(_ range: CFRange, _ text: String, _ new: [(end: Int, attributes: [Key: Any])]) {
        let a = split(range.location), b = split(range.location + range.length), more = text.utf16.count - range.length
        runs.replaceSubrange(a..<b, with: new.map { ($0.end + range.location, $0.attributes) })
        for i in a + new.count..<runs.count { runs[i].end += more }
        let from = string.utf16.index(string.startIndex, offsetBy: range.location), to = string.utf16.index(from, offsetBy: range.length)
        string.replaceSubrange(from..<to, with: text)
    }
    public func setAttributes(_ attributes: [Key: Any]?, range: CFRange) { change(range) { $0 = attributes ?? [:] } }
    public func addAttribute(_ name: Key, value: Any, range: CFRange) { change(range) { $0[name] = value } }
    public func addAttributes(_ attributes: [Key: Any], range: CFRange) { change(range) { $0.merge(attributes) { $1 } } }
    public func removeAttribute(_ name: Key, range: CFRange) { change(range) { $0[name] = nil } }
    /// The new characters get the attributes of the first one that they replace, or else of the one before.
    public func replaceCharacters(in range: CFRange, with text: String) {
        let n = text.utf16.count
        let a = runs.isEmpty ? [:] : attributes(at: range.length > 0 || range.location == 0 ? range.location : range.location - 1)
        replace(range, text, n == 0 ? [] : [(n, a)])
    }
    public func replaceCharacters(in range: CFRange, with other: CFAttributedString) { replace(range, other.string, other.runs) }
    public func deleteCharacters(in range: CFRange) { replace(range, "", []) }
    public func append(_ other: CFAttributedString) { replace(CFRange(location: length), other.string, other.runs) }
}
public typealias NSAttributedString = CFAttributedString
public typealias NSMutableAttributedString = CFMutableAttributedString

public func CFAttributedStringCreate(_: Never?, _ string: String, _ attributes: [String: Any]?) -> CFAttributedString { CFAttributedString(string: string, attributes: attributes) }
public func CFAttributedStringCreateMutable(_: Never?, _ maxLength: CFIndex) -> CFMutableAttributedString { CFMutableAttributedString(string: "") }
public func CFAttributedStringGetLength(_ s: CFAttributedString) -> CFIndex { s.length }
public func CFAttributedStringGetString(_ s: CFAttributedString) -> String { s.string }
public func CFAttributedStringReplaceString(_ s: CFMutableAttributedString, _ range: CFRange, _ replacement: String) { s.replaceCharacters(in: range, with: replacement) }
public func CFAttributedStringSetAttribute(_ s: CFMutableAttributedString, _ range: CFRange, _ name: String, _ value: Any?) {
    if let value { s.addAttribute(name, value: value, range: range) } else { s.removeAttribute(name, range: range) }
}
