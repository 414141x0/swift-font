// FontCore/FontBytes.swift

/// Big-endian reads that can't fail: anything outside the data reads as 0.
///
/// Font tables are full of offsets, and most of them say "absent" with 0. Reading 0 past the end folds broken data into
/// that case, so parsers need no error path of their own.
@frozen
public struct FontBytes: ~Escapable, BitwiseCopyable {
    public let raw: RawSpan
    public let count: Int

    @_lifetime(copy raw)
    @inlinable @inline(__always) public init(_ raw: RawSpan) { self.raw = raw; count = raw.byteCount }

    /// Offsets still count from the start of the font, but reads at or past `end` give 0, so that a broken offset can't
    /// wander into the table that happens to come next.
    @_lifetime(copy raw)
    @inlinable @inline(__always) public init(_ raw: RawSpan, end: Int) { self.init(raw.extracting(first: max(0, end))) }

    @inlinable @inline(__always) public func u16(_ at: Int) -> Int {
        at >= 0 && at <= count &- 2 ? Int(raw.load(fromByteOffset: at, as: UInt16.self, .bigEndian)) : 0
    }
    @inlinable @inline(__always) public func i16(_ at: Int) -> Int {
        at >= 0 && at <= count &- 2 ? Int(raw.load(fromByteOffset: at, as: Int16.self, .bigEndian)) : 0
    }
    @inlinable @inline(__always) public func u32(_ at: Int) -> Int {
        at >= 0 && at <= count &- 4 ? Int(raw.load(fromByteOffset: at, as: UInt32.self, .bigEndian)) : 0
    }
    @inlinable @inline(__always) public func i32(_ at: Int) -> Int {
        at >= 0 && at <= count &- 4 ? Int(raw.load(fromByteOffset: at, as: Int32.self, .bigEndian)) : 0
    }
    @inlinable @inline(__always) public func u8(_ at: Int) -> Int { at >= 0 && at < count ? Int(raw.load(fromByteOffset: at, as: UInt8.self)) : 0 }
    @inlinable @inline(__always) public func i8(_ at: Int) -> Int { at >= 0 && at < count ? Int(raw.load(fromByteOffset: at, as: Int8.self)) : 0 }
    @inlinable @inline(__always) public func u24(_ at: Int) -> Int { u8(at) &<< 16 | u16(at &+ 1) }
    @inlinable @inline(__always) public func tag(_ at: Int) -> Tag { Tag(UInt32(truncatingIfNeeded: u32(at))) }

    /// How many of `n` entries of `size` bytes, the first of them at `at`, there really are. Counts in broken files can be
    /// anything, and going through billions of zeros takes a while.
    @inlinable public func fit(_ n: Int, _ at: Int, _ size: Int) -> Int { at < 0 ? 0 : max(0, min(n, (count &- at) / size)) }
}

/// Reads one number after the other.
@frozen
public struct FontCursor: ~Copyable, ~Escapable {
    @usableFromInline let b: FontBytes
    public var at: Int
    @_lifetime(copy b) @inlinable public init(_ b: borrowing FontBytes, at: Int = 0) { self.b = FontBytes(b.raw); self.at = at }
    @inlinable public var isPastEnd: Bool { at > b.count }
    @_lifetime(self: copy self) @inlinable @inline(__always) public mutating func u8() -> Int { at &+= 1; return b.u8(at &- 1) }
    @_lifetime(self: copy self) @inlinable @inline(__always) public mutating func u16() -> Int { at &+= 2; return b.u16(at &- 2) }
    @_lifetime(self: copy self) @inlinable @inline(__always) public mutating func i16() -> Int { at &+= 2; return b.i16(at &- 2) }
    @_lifetime(self: copy self) @inlinable @inline(__always) public mutating func u32() -> Int { at &+= 4; return b.u32(at &- 4) }
}

/// Writing the same way: big-endian, and cut off without complaint.
public protocol ByteSink: ~Copyable { mutating func put8(_ v: Int) }
extension ByteSink where Self: ~Copyable {
    @inlinable public mutating func put24(_ v: Int) { put8(v &>> 16); put16(v & 0xFFFF) }
    @inlinable public mutating func put16(_ v: Int) { put8(v &>> 8); put8(v) }
    @inlinable public mutating func put32(_ v: Int) { put16(v &>> 16); put16(v) }
}
extension [UInt8]: ByteSink {
    @inlinable @inline(__always) public mutating func put8(_ v: Int) { append(UInt8(truncatingIfNeeded: v)) }
    @inlinable public mutating func set16(_ v: Int, at i: Int) { self[i] = UInt8(truncatingIfNeeded: v &>> 8); self[i &+ 1] = UInt8(truncatingIfNeeded: v) }
    @inlinable public mutating func set32(_ v: Int, at i: Int) { set16(v &>> 16, at: i); set16(v, at: i &+ 2) }
    /// Adds zeros until the count is a multiple of `size`.
    @inlinable public mutating func pad(to size: Int) { while count % size != 0 { append(0) } }
    /// Bytes past the end of the font are 0.
    public mutating func append(_ b: borrowing FontBytes, _ r: Range<Int>) {
        let raw = b.raw
        guard r.lowerBound >= 0, r.upperBound <= raw.byteCount else { for i in r { put8(b.u8(i)) }; return }
        append(raw.extracting(r))
    }
    public mutating func append(_ raw: RawSpan) {
        let n = raw.byteCount, start = count
        append(addingCapacity: n) { $0.append(repeating: 0, count: n) }
        var i = 0, own = mutableSpan, out = own.mutableBytes
        while i &+ 8 <= n { out.storeBytes(of: raw.load(fromByteOffset: i, as: UInt64.self), toByteOffset: start &+ i, as: UInt64.self); i &+= 8 }
        while i < n { out.storeBytes(of: raw.load(fromByteOffset: i, as: UInt8.self), toByteOffset: start &+ i, as: UInt8.self); i &+= 1 }
    }
}

/// How many of the numbers below `n` come before a border, which is found by halving. `isBefore` has to be true for all of
/// them, and false for all others.
@inlinable @inline(__always)
public func partitionPoint(_ n: Int, _ isBefore: (Int) -> Bool) -> Int {
    var lo = 0, hi = n
    while lo < hi { let mid = (lo &+ hi) &>> 1; if isBefore(mid) { lo = mid &+ 1 } else { hi = mid } }
    return lo
}
