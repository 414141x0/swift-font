// FontParser/PrefixCodes.swift
// What Deflate and Brotli have in common: bits, prefix codes and repeats.

/// Reads a stream bit by bit, the lowest of each byte first. Behind its end there are only zeros, and `isShort` tells.
struct BitSource: ~Copyable, ~Escapable {
    private let bytes: RawSpan
    private var next: Int
    /// The bits ahead. The first `count` are certain to be there, and those above them may be.
    private(set) var bits: UInt64 = 0
    private(set) var count = 0

    @_lifetime(copy bytes)
    init(_ bytes: RawSpan, at start: Int = 0) { self.bytes = bytes; next = start }

    /// The first byte that hasn't been touched yet.
    var position: Int { next &- count &>> 3 }
    var isShort: Bool { position > bytes.byteCount }

    /// Makes sure that there are at least 56 bits.
    @inline(__always) @_lifetime(self: copy self)
    mutating func fill() {
        if next &+ 8 <= bytes.byteCount {
            bits |= bytes.load(fromByteOffset: next, as: UInt64.self, .littleEndian) &<< UInt64(count)
            next &+= (63 &- count) &>> 3
            count |= 56
        } else {
            while count <= 56 {
                if next < bytes.byteCount { bits |= UInt64(bytes.load(fromByteOffset: next, as: UInt8.self)) &<< UInt64(count) }
                next &+= 1; count &+= 8
            }
        }
    }
    @inline(__always) @_lifetime(self: copy self)
    mutating func drop(_ n: Int) { bits &>>= UInt64(n); count &-= n }
    /// The next `n` bits, which are 32 at the most.
    @inline(__always) @_lifetime(self: copy self)
    mutating func take(_ n: Int) -> Int {
        if count < n { fill() }
        let v = Int(bits & (1 &<< UInt64(n) &- 1))
        drop(n)
        return v
    }

    /// Moves `n` whole bytes to `out`, or nothing if there aren't as many.
    @_lifetime(self: copy self)
    mutating func copy(_ n: Int, to out: inout MutableRawSpan, at place: Int) -> Bool {
        let start = position
        guard start &+ n <= bytes.byteCount, place &+ n <= out.byteCount else { return false }
        for i in 0..<n { out.storeBytes(of: bytes.load(fromByteOffset: start &+ i, as: UInt8.self), toByteOffset: place &+ i, as: UInt8.self) }
        next = start &+ n; bits = 0; count = 0
        return true
    }
}

/// Any number of prefix codes. Most symbols take one look into a table; those with long codes are found bit by bit.
struct PrefixCodes: Sendable {
    /// For each code: the symbol and its length for whatever the next bits are, then how many symbols there are of each
    /// length, then all symbols from the shortest to the longest.
    private var entries: [UInt16] = []
    /// Where a code starts, and how many bits its table looks at.
    private var heads: [Int] = []
    private static let isLong = UInt16.max, widest = 10

    var count: Int { heads.count }
    mutating func removeAll() { entries.removeAll(keepingCapacity: true); heads.removeAll(keepingCapacity: true) }

    /// Adds a code whose only symbol takes no bits at all.
    mutating func add(only symbol: Int) { heads.append(entries.count &<< 4); entries.append(UInt16(symbol &<< 4)) }

    /// Adds the code that gives each symbol a length of up to 15 bits, or none if it is 0. False if there is no such code.
    mutating func add(_ lengths: ArraySlice<UInt8>) -> Bool {
        var counts = InlineArray<16, Int>(repeating: 0), longest = 0
        for l in lengths where l > 0 { counts[Int(l)] &+= 1; longest = max(longest, Int(l)) }
        let width = min(longest, Self.widest), size = 1 &<< width, start = entries.count, sorted = start &+ size &+ 16
        heads.append(start &<< 4 | width)
        entries.append(contentsOf: repeatElement(Self.isLong, count: size))
        var code = InlineArray<16, Int>(repeating: 0), place = InlineArray<16, Int>(repeating: sorted)
        entries.append(0)
        for l in 1..<16 {
            entries.append(UInt16(counts[l]))
            code[l] = (code[l &- 1] &+ counts[l &- 1]) &<< 1
            place[l] = place[l &- 1] &+ counts[l &- 1]
            if code[l] &+ counts[l] > 1 &<< l { return false }
        }
        entries.append(contentsOf: repeatElement(0, count: place[15] &+ counts[15] &- sorted))
        for (symbol, l) in zip(0..., lengths) where l > 0 {
            let l = Int(l), c = code[l]
            code[l] &+= 1
            entries[place[l]] = UInt16(symbol); place[l] &+= 1
            guard l <= width else { continue }
            // Codes come highest bit first, unlike everything else.
            var i = 0
            for k in 0..<l { i = i &<< 1 | c &>> k & 1 }
            while i < size { entries[start &+ i] = UInt16(symbol &<< 4 | l); i &+= 1 &<< l }
        }
        return true
    }

    /// The next symbol, or -1 if there is none with these bits.
    @inline(__always)
    func next(_ code: Int, _ b: inout BitSource) -> Int {
        if b.count < 15 { b.fill() }
        let head = heads[code], e = entries[head &>> 4 &+ Int(b.bits & (1 &<< UInt64(head & 15) &- 1))]
        if e == Self.isLong { return long(head, &b) }
        b.drop(Int(e & 15))
        return Int(e &>> 4)
    }
    @inline(never)
    private func long(_ head: Int, _ b: inout BitSource) -> Int {
        let counts = head &>> 4 &+ 1 &<< (head & 15)
        var code = 0, first = 0, symbol = counts &+ 16
        for l in 1..<16 {
            code |= Int(b.bits &>> UInt64(l &- 1) & 1)
            let n = Int(entries[counts &+ l])
            if code &- first < n { b.drop(l); return Int(entries[symbol &+ code &- first]) }
            symbol &+= n; first = (first &+ n) &<< 1; code &<<= 1
        }
        return -1
    }
}

extension MutableRawSpan {
    /// Repeats `length` bytes that are `distance` back. May overwrite 7 bytes behind them.
    @inline(__always) @_lifetime(self: copy self)
    mutating func repeatBytes(_ length: Int, from distance: Int, at n: Int) {
        var i = n
        if distance >= 8 {
            while i < n &+ length { storeBytes(of: bytes.load(fromByteOffset: i &- distance, as: UInt64.self, .littleEndian).littleEndian, toByteOffset: i, as: UInt64.self); i &+= 8 }
        } else {
            while i < n &+ length { storeBytes(of: bytes.load(fromByteOffset: i &- distance, as: UInt8.self), toByteOffset: i, as: UInt8.self); i &+= 1 }
        }
    }
}
