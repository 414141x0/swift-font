// FontSubsetter/GlyphMap.swift
// Which glyphs stay, and small helpers to read and write lists of glyphs.

import FontCore

/// Which parts of a long row of words have anything in them: one bit for each of up to 64 parts. The letters of a text are few, and
/// often close together, so most of the row needn't be looked at.
struct Parts: Sendable {
    let shift: Int, count: Int
    init(_ words: Int) { count = words; shift = max(0, Int.bitWidth &- max(0, words &- 1).leadingZeroBitCount &- 6) }
    @inline(__always) func bit(_ word: Int) -> UInt64 { 1 &<< UInt64(word &>> shift) }
    /// Those from one word to another.
    func bits(_ first: Int, _ last: Int) -> UInt64 { .max &<< UInt64(first &>> shift) & .max &>> UInt64(63 &- last &>> shift) }
    /// Whether `body` holds for any word of some parts.
    @inline(__always) func contains(_ parts: UInt64, _ body: (Int) -> Bool) -> Bool {
        var m = parts
        while m != 0 {
            let first = m.trailingZeroBitCount &<< shift
            for i in first..<min(first &+ 1 &<< shift, count) where body(i) { return true }
            m &= m &- 1
        }
        return false
    }
    @inline(__always) func forEach(_ parts: UInt64, _ body: (Int) -> Void) { _ = contains(parts) { body($0); return false } }
}

/// A set of small numbers.
struct Bits: Equatable, Sendable {
    private(set) var words: [UInt64]
    let parts: Parts
    private(set) var used: UInt64 = 0
    init(_ limit: Int) { words = [UInt64](repeating: 0, count: (limit &+ 63) / 64); parts = Parts(words.count) }
    static func == (a: Bits, b: Bits) -> Bool { a.words == b.words }
    func contains(_ i: Int) -> Bool { i &>> 6 < words.count && words[i &>> 6] &>> UInt64(i & 63) & 1 != 0 }
    /// `true` if it is new.
    @discardableResult mutating func insert(_ i: Int) -> Bool {
        guard i >= 0, i &>> 6 < words.count else { return false }
        let k = i &>> 6, old = words[k]
        words[k] = old | 1 &<< UInt64(i & 63)
        used |= parts.bit(k)
        return old != words[k]
    }
    mutating func formUnion(_ o: Bits) {
        // Sets of other sizes, which AAT tables have, are divided otherwise.
        if words.count != o.words.count { o.forEach { insert($0) }; return }
        used |= o.used; parts.forEach(o.used) { words[$0] |= o.words[$0] }
    }
    mutating func formIntersection(_ o: Bits) { parts.forEach(used) { words[$0] &= o.words[$0] } }
    mutating func formIntersection(_ o: ArraySlice<UInt64>) { let first = o.startIndex; parts.forEach(used) { words[$0] &= o[first &+ $0] } }
    /// Drops everything from `n` on.
    mutating func limit(to n: Int) { parts.forEach(used) { if $0 &* 64 &+ 64 > n { words[$0] = $0 &* 64 >= n ? 0 : words[$0] & (1 &<< UInt64(n & 63) &- 1) } } }
    mutating func subtract(_ o: Bits) { parts.forEach(used) { words[$0] &= ~o.words[$0] } }
    func intersects(_ o: Bits) -> Bool { parts.contains(words.count == o.words.count ? used & o.used : used) { $0 < o.words.count && words[$0] & o.words[$0] != 0 } }
    func isSubset(of o: Bits) -> Bool { !parts.contains(used) { words[$0] & ~o.words[$0] != 0 } }
    var isEmpty: Bool { !parts.contains(used) { words[$0] != 0 } }
    var count: Int { var n = 0; parts.forEach(used) { n &+= words[$0].nonzeroBitCount }; return n }
    mutating func removeAll() { parts.forEach(used) { words[$0] = 0 }; used = 0 }
    @inline(__always) func forEach(_ body: (Int) -> Void) { parts.forEach(used) { k in var w = words[k]; while w != 0 { body(k &* 64 &+ w.trailingZeroBitCount); w &= w &- 1 } } }
    var elements: [Int] {
        var out: [Int] = []
        out.reserveCapacity(count)
        forEach { out.append($0) }
        return out
    }
}

struct GlyphMap: Sendable {
    /// By old number; -1 if the glyph goes.
    let new: [Int32]
    /// By new number; -1 where nothing is, which happens only if glyphs keep their numbers.
    let old: [Int32]
    let isIdentity: Bool
    /// Old numbers of all glyphs that are mapped, in the order of their new ones.
    let kept: [Int32]

    init(_ glyphs: Bits, count: Int, keepsNumbers: Bool) {
        var new = [Int32](repeating: -1, count: count), old: [Int32] = [], kept: [Int32] = []
        let all = glyphs.elements
        old.reserveCapacity(all.count); kept.reserveCapacity(all.count)
        for g in all where g < count {
            if keepsNumbers { while old.count < g { old.append(-1) } }
            new[g] = Int32(old.count)
            old.append(Int32(g)); kept.append(Int32(g))
        }
        self.new = new; self.old = old; self.kept = kept
        isIdentity = kept.count == count
    }
    /// The same numbers, but only for `glyphs`.
    init(_ all: GlyphMap, only glyphs: Bits) {
        var new = all.new, kept: [Int32] = []
        kept.reserveCapacity(all.kept.count)
        for g in all.kept { if glyphs.contains(Int(g)) { kept.append(g) } else { new[Int(g)] = -1 } }
        self.new = new; self.kept = kept; old = all.old; isIdentity = false
    }
    subscript(old g: Int) -> Int? { g < new.count && new[g] >= 0 ? Int(new[g]) : nil }
    var count: Int { old.count }
}

// MARK: - Coverage and classes

/// Where nothing is: everything read there is 0.
let nowhere = -1 &<< 40

/// What the 16-bit offset at `field` of the piece at `s` points to. Offsets of 0 point to nothing.
@inline(__always)
func place(_ b: borrowing FontBytes, _ s: Int, _ field: Int) -> Int { let o = b.u16(s &+ field); return o == 0 ? nowhere : s &+ o }

/// Calls `body` with each glyph a coverage table lists, and its number in it.
func forEachCovered(_ b: borrowing FontBytes, _ at: Int, _ body: (_ glyph: Int, _ index: Int) -> Void) {
    let n = b.u16(at &+ 2)
    switch b.u16(at) {
    case 1: for i in 0..<n { body(b.u16(at &+ 4 &+ i &* 2), i) }
    case 2:
        // Ranges are sorted. Taking only those that are keeps broken ones from adding up.
        var next = 0
        for i in 0..<n {
            let r = at &+ 4 &+ i &* 6, first = b.u16(r), last = b.u16(r &+ 2), start = b.u16(r &+ 4)
            if first >= next, first <= last { next = last &+ 1; for g in first...last { body(g, start &+ g &- first) } }
        }
    default: break
    }
}

/// Calls `body` with each glyph that has a class other than 0.
func forEachClassified(_ b: borrowing FontBytes, _ at: Int, _ body: (_ glyph: Int, _ class: Int) -> Void) {
    switch b.u16(at) {
    case 1:
        let first = b.u16(at &+ 2)
        for i in 0..<b.u16(at &+ 4) { let c = b.u16(at &+ 6 &+ i &* 2); if c != 0 { body(first &+ i, c) } }
    case 2:
        var next = 0
        for i in 0..<b.u16(at &+ 2) {
            let r = at &+ 4 &+ i &* 6, first = b.u16(r), last = b.u16(r &+ 2), c = b.u16(r &+ 4)
            if c != 0, first >= next, first <= last { next = last &+ 1; for g in first...last { body(g, c) } }
        }
    default: break
    }
}

/// The classes of glyphs that come in order. Each search starts where the last one ended.
struct ClassWalk: ~Escapable {
    private let b: FontBytes, at: Int, format: Int, first: Int, count: Int
    private var i = 0
    @_lifetime(copy b) init(_ b: borrowing FontBytes, _ at: Int) {
        self.b = copy b; self.at = at; format = b.u16(at)
        first = b.u16(at &+ 2); count = format == 1 ? b.u16(at &+ 4) : format == 2 ? b.fit(first, at &+ 4, 6) : 0
    }
    @inline(__always) private func last(_ i: Int) -> Int { b.u16(at &+ 6 &+ i &* 6) }
    @_lifetime(self: copy self) mutating func next(_ g: Int) -> Int {
        if format == 1 { return g >= first && g &- first < count ? b.u16(at &+ 6 &+ (g &- first) &* 2) : 0 }
        var step = 1, end = i
        while end < count, last(end) < g { i = end &+ 1; end &+= step; step &*= 2 }
        end = min(end, count)
        while i < end { let mid = (i &+ end) / 2; if last(mid) < g { i = mid &+ 1 } else { end = mid } }
        return i < count && b.u16(at &+ 4 &+ i &* 6) <= g ? b.u16(at &+ 8 &+ i &* 6) : 0
    }
}

/// Whether looking up `n` glyphs one by one is quicker than going through a coverage or class table.
func isQuickerToSearch(_ b: borrowing FontBytes, _ at: Int, isCoverage: Bool, _ n: Int) -> Bool {
    let isList = b.u16(at) == 1, entries = b.u16(at &+ (isCoverage || !isList ? 2 : 4)), last = at &+ 4 &+ (entries &- 1) &* 6
    if !isCoverage { return isList ? n < entries : n &* 4 < entries &* 8 }
    let glyphs = isList ? entries : b.u16(last &+ 4) &+ b.u16(last &+ 2) &- b.u16(last) &+ 1
    return n &* (Int.bitWidth &- entries.leadingZeroBitCount &+ 1) < glyphs
}

/// A coverage table of sorted glyphs, in whichever form is shorter.
package func coverage(_ glyphs: [Int]) -> Draft {
    var d = Draft(), ranges = 0
    for (i, g) in glyphs.enumerated() where i == 0 || glyphs[i &- 1] &+ 1 != g { ranges &+= 1 }
    if ranges &* 6 < glyphs.count &* 2 {
        d.u16(2); d.u16(ranges)
        var i = 0
        while i < glyphs.count {
            var k = i
            while k &+ 1 < glyphs.count, glyphs[k &+ 1] == glyphs[k] &+ 1 { k &+= 1 }
            d.u16(glyphs[i]); d.u16(glyphs[k]); d.u16(i)
            i = k &+ 1
        }
    } else {
        d.u16(1); d.u16(glyphs.count)
        for g in glyphs { d.u16(g) }
    }
    return d
}

/// A class definition of sorted glyphs, in whichever form is shorter. Class 0 may be left out.
package func classes(_ pairs: [(glyph: Int, class: Int)]) -> Draft {
    let pairs = pairs.filter { $0.class != 0 }
    var d = Draft()
    guard let first = pairs.first, let last = pairs.last else { d.u16(2); d.u16(0); return d }
    var ranges: [(Int, Int, Int)] = []
    ranges.reserveCapacity(pairs.count)
    for p in pairs {
        if let r = ranges.last, r.1 &+ 1 == p.glyph, r.2 == p.class { ranges[ranges.count &- 1].1 = p.glyph } else { ranges.append((p.glyph, p.glyph, p.class)) }
    }
    if ranges.count &* 6 &+ 4 <= (last.glyph &- first.glyph &+ 1) &* 2 &+ 6 {
        d.u16(2); d.u16(ranges.count)
        for r in ranges { d.u16(r.0); d.u16(r.1); d.u16(r.2) }
    } else {
        d.u16(1); d.u16(first.glyph); d.u16(last.glyph &- first.glyph &+ 1)
        var next = first.glyph
        for p in pairs { while next < p.glyph { d.u16(0); next &+= 1 }; d.u16(p.class); next &+= 1 }
    }
    return d
}
