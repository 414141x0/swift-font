// FontShaper/CharacterCoverage.swift
// Which characters a font has, small enough to keep for every font there is.

import FontCore
import FontParser
import FontUnicode

public struct CharacterCoverage: Hashable, Sendable {
    /// Sorted numbers of 64-character pages that aren't empty, and a bit for each of their characters.
    private var pages: [UInt16] = []
    private var bits: [UInt64] = []

    public init() {}

    public init(_ map: CharacterMap) {
        map.forEach { c, _ in
            let page = UInt16(truncatingIfNeeded: c &>> 6), bit: UInt64 = 1 &<< UInt64(c & 63)
            if pages.last == page { bits[bits.count &- 1] |= bit } else { pages.append(page); bits.append(bit) }
        }
    }
    public init(_ face: ShapingFace) { self.init(face.index?.characters ?? CharacterMap(face.font)) }

    /// The characters in `ranges`, which go up and don't overlap.
    public init(_ ranges: [ClosedRange<UInt32>]) {
        for r in ranges {
            for page in r.lowerBound &>> 6...min(r.upperBound, 0x10FFFF) &>> 6 {
                let start = page &<< 6, first = max(r.lowerBound, start) &- start, last = min(r.upperBound, start | 63) &- start
                let mask = (UInt64.max &<< UInt64(first)) & (UInt64.max &>> UInt64(63 &- last))
                if pages.last == UInt16(truncatingIfNeeded: page) { bits[bits.count &- 1] |= mask } else { pages.append(UInt16(truncatingIfNeeded: page)); bits.append(mask) }
            }
        }
    }

    /// Reads characters written as steps from the last one in seven-bit groups. The lowest bit says whether a count of
    /// characters that follow comes next.
    package init(packed s: Span<UInt8>) {
        var at = 0, next: UInt32 = 0, ranges: [ClosedRange<UInt32>] = []
        func number() -> UInt32 {
            var v: UInt32 = 0, shift: UInt32 = 0
            while at < s.count {
                let c = UInt32(s[at])
                at &+= 1
                v |= (c & 0x7F) &<< shift
                if c < 0x80 { break }
                shift &+= 7
            }
            return v
        }
        while at < s.count {
            let step = number(), first = next &+ step &>> 1, last = first &+ (step & 1 != 0 ? number() : 0)
            // Broken data.
            if first > last || last > 0x10FFFF { break }
            ranges.append(first...last)
            next = last &+ 1
        }
        self.init(ranges)
    }

    /// The bytes that `init(packed:)` reads.
    package var packed: [UInt8] {
        var out: [UInt8] = [], next: UInt32 = 0, first: UInt32 = 0, end: UInt32 = 0
        func put(_ v: UInt32) { var v = v; while v > 0x7F { out.append(UInt8(truncatingIfNeeded: v) | 0x80); v &>>= 7 }; out.append(UInt8(v)) }
        func flush() {
            if end == first { return }
            put((first &- next) &* 2 &+ (end &- first > 1 ? 1 : 0))
            if end &- first > 1 { put(end &- first &- 1) }
            next = end
        }
        forEach { c in if c == end, end != first { end &+= 1 } else { flush(); first = c; end = c &+ 1 } }
        flush()
        return out
    }

    public var isEmpty: Bool { pages.isEmpty }
    /// How many characters there are.
    public var count: Int { bits.reduce(0) { $0 &+ $1.nonzeroBitCount } }

    public func contains(_ scalar: UInt32) -> Bool {
        guard scalar <= 0x10FFFF else { return false }
        let page = UInt16(truncatingIfNeeded: scalar &>> 6)
        let lo = partitionPoint(pages.count) { pages[$0] < page }
        return lo < pages.count && pages[lo] == page && bits[lo] &>> UInt64(scalar & 63) & 1 != 0
    }

    /// Whether there is something to draw for each of `scalars`, leaving out invisible ones.
    public func covers(_ scalars: Span<UInt32>) -> Bool {
        for i in 0..<scalars.count where !contains(scalars[i]) && !ShapingProperties(scalars[i]).isDefaultIgnorable { return false }
        return true
    }

    public func forEach(_ body: (UInt32) -> Void) {
        for k in pages.indices {
            var set = bits[k]
            while set != 0 {
                body(UInt32(pages[k]) &<< 6 | UInt32(set.trailingZeroBitCount))
                set &= set &- 1
            }
        }
    }

    // MARK: - Sets

    /// Calls `body` with the bits of each page that both have.
    @inline(__always)
    private func forEachShared(_ o: CharacterCoverage, _ body: (_ mine: Int, _ theirs: Int) -> Bool) {
        var i = 0, k = 0
        while i < pages.count, k < o.pages.count {
            if pages[i] < o.pages[k] { i &+= 1 } else if pages[i] > o.pages[k] { k &+= 1 } else {
                if !body(i, k) { return }
                i &+= 1; k &+= 1
            }
        }
    }
    /// How many of the characters in `o` there are.
    public func count(in o: CharacterCoverage) -> Int {
        var n = 0
        forEachShared(o) { i, k in n &+= (bits[i] & o.bits[k]).nonzeroBitCount; return true }
        return n
    }
    public func isSubset(of o: CharacterCoverage) -> Bool {
        var n = 0
        forEachShared(o) { i, k in if bits[i] & ~o.bits[k] != 0 { return false }; n &+= 1; return true }
        return n == pages.count
    }
    public mutating func subtract(_ o: CharacterCoverage) {
        var left = bits
        forEachShared(o) { i, k in left[i] &= ~o.bits[k]; return true }
        var out = CharacterCoverage()
        for i in pages.indices where left[i] != 0 { out.pages.append(pages[i]); out.bits.append(left[i]) }
        self = out
    }
    public mutating func formUnion(_ o: CharacterCoverage) {
        var out = CharacterCoverage(), i = 0, k = 0
        while i < pages.count || k < o.pages.count {
            let isMine = k == o.pages.count || i < pages.count && pages[i] <= o.pages[k], isTheirs = i == pages.count || k < o.pages.count && o.pages[k] <= pages[i]
            out.pages.append(isMine ? pages[i] : o.pages[k])
            out.bits.append((isMine ? bits[i] : 0) | (isTheirs ? o.bits[k] : 0))
            if isMine { i &+= 1 }
            if isTheirs { k &+= 1 }
        }
        self = out
    }
}
