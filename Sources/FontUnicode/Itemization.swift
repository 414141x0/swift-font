// FontUnicode/Itemization.swift
// UTF-8 / UTF-16 decoding and UAX #24 script itemization.

/// Decodes UTF-8, replacing each invalid byte with U+FFFD.
@frozen
public struct UTF8Decoder: BitwiseCopyable, Sendable {
    public var position: Int
    @inlinable public init(at position: Int = 0) { self.position = position }

    /// The next scalar, or `nil` at the end.
    @inlinable @inline(__always)
    public mutating func next(_ s: Span<UInt8>) -> UInt32? {
        let i = position, n = s.count
        guard i < n else { return nil }
        let a = UInt32(s[i])
        position = i &+ 1
        if a < 0x80 { return a }
        return multibyte(s, a, i, n)
    }

    @usableFromInline
    mutating func multibyte(_ s: Span<UInt8>, _ a: UInt32, _ i: Int, _ n: Int) -> UInt32 {
        if a & 0xE0 == 0xC0, i &+ 1 < n {
            let b = UInt32(s[i &+ 1])
            if b & 0xC0 == 0x80, a >= 0xC2 { position = i &+ 2; return (a & 0x1F) &<< 6 | b & 0x3F }
        } else if a & 0xF0 == 0xE0, i &+ 2 < n {
            let b = UInt32(s[i &+ 1]), c = UInt32(s[i &+ 2])
            let u = (a & 0x0F) &<< 12 | (b & 0x3F) &<< 6 | c & 0x3F
            if b & 0xC0 == 0x80, c & 0xC0 == 0x80, u >= 0x800, u &- 0xD800 >= 0x800 { position = i &+ 3; return u }
        } else if a & 0xF8 == 0xF0, i &+ 3 < n {
            let b = UInt32(s[i &+ 1]), c = UInt32(s[i &+ 2]), d = UInt32(s[i &+ 3])
            let u = (a & 7) &<< 18 | (b & 0x3F) &<< 12 | (c & 0x3F) &<< 6 | d & 0x3F
            if b & 0xC0 == 0x80, c & 0xC0 == 0x80, d & 0xC0 == 0x80, u &- 0x10000 < 0x100000 { position = i &+ 4; return u }
        }
        return 0xFFFD
    }
}

/// A maximal range of scalars written in one script.
public struct ScriptRun: Equatable, Sendable {
    public var range: Range<Int>
    public var script: Script
}

public enum ScriptItemizer {
    /// Splits text into script runs. Common and Inherited characters join the run they appear in, Script_Extensions
    /// are honoured, and a closing bracket gets the script of its opening one.
    public static func runs(in scalars: Span<UInt32>) -> [ScriptRun] { runs(in: scalars, TextSegmentation.contents(of: scalars)) }
    package static func runs(in scalars: Span<UInt32>, _ contents: TextSegmentation.Contents) -> [ScriptRun] {
        if let run = onlyRun(in: scalars, contents) { return run.range.isEmpty ? [] : [run] }
        return allRuns(in: scalars)
    }
    /// Plain text is one run, and there is nothing to look up. `nil` if there may be several.
    package static func onlyRun(in scalars: Span<UInt32>) -> ScriptRun? { onlyRun(in: scalars, TextSegmentation.contents(of: scalars)) }
    private static func onlyRun(in scalars: Span<UInt32>, _ contents: TextSegmentation.Contents) -> ScriptRun? {
        contents.isPlain ? ScriptRun(range: 0..<scalars.count, script: contents.contains(.letters) ? .latin : .common) : nil
    }

    static func allRuns(in scalars: Span<UInt32>) -> [ScriptRun] {
        var out: [ScriptRun] = []
        var current = Script.common, start = 0
        // Opening brackets awaiting their partner, with the script that was current. Oldest entries fall out.
        var brackets = InlineArray<32, (closer: UInt32, script: Script)>(repeating: (0, .common))
        var depth = 0

        for i in 0..<scalars.count {
            let c = scalars[i]
            if c < 0x80 {
                if (c | 0x20) &- 0x61 < 26 { if current == .latin { continue } }
                // Everything but brackets.
                else if c != 0x28 && c != 0x29 && c != 0x5B && c != 0x5D && c != 0x7B && c != 0x7D && c != 0x3C && c != 0x3E { continue }
            }
            let p = ShapingProperties(c)
            var script = p.script
            if !script.isReal || p.hasScriptExtensions {
                if p.hasScriptExtensions, let extensions = ScriptExtensions(c) {
                    // Stay in the current run if it is one of the character's scripts; otherwise a single-script
                    // extension decides, and an ambiguous one waits for a real neighbour.
                    if extensions.contains(current) { continue }
                    if script == .common || script == .inherited {
                        script = extensions.count == 1 || current == .common ? extensions[0] : .common
                        if current == .common && extensions.count > 1 { script = .common }
                    }
                }
                if !script.isReal {
                    let bracket = SegmentationProperties(c).bracketType
                    if bracket == 1 {
                        if depth == 32 { for k in 1..<32 { brackets[k &- 1] = brackets[k] }; depth = 31 }
                        brackets[depth] = (CanonicalMappings.mirror(c), current); depth &+= 1
                    } else if bracket == 2 {
                        var d = depth &- 1
                        while d >= 0 && brackets[d].closer != c { d &-= 1 }
                        if d >= 0 {
                            depth = d
                            let opened = brackets[d].script
                            if opened.isReal && opened != current {
                                out.append(ScriptRun(range: start..<i, script: current))
                                start = i; current = opened
                            }
                        }
                    }
                    continue
                }
            }
            if script == current { continue }
            if !current.isReal {
                // Leading Common text belongs to the first real script; so do brackets opened in it.
                current = script
                for d in 0..<depth where !brackets[d].script.isReal { brackets[d].script = script }
                continue
            }
            out.append(ScriptRun(range: start..<i, script: current))
            start = i; current = script
        }
        if scalars.count > start { out.append(ScriptRun(range: start..<scalars.count, script: current)) }
        return out
    }
}
