// FontHinting/HintArithmetic.swift
// Fixed-point arithmetic as TrueType programs expect it: halves are rounded away from zero, and overflow wraps.

typealias Vector = SIMD2<Int32>

/// `a * b` where one of them has 16 fractional bits.
@inline(__always) func multiply16(_ a: Int32, _ b: Int32) -> Int32 {
    let p = Int64(a) &* Int64(b)
    return Int32(truncatingIfNeeded: (p &+ 0x8000 &+ (p &>> 63)) &>> 16)
}

/// `a * b` where both together have 22 fractional bits.
@inline(__always) func multiply22(_ a: Int32, _ b: Int32) -> Int32 {
    let p = Int64(a) &* Int64(b)
    return Int32(truncatingIfNeeded: ((p &+ 0x8000 &+ (p &>> 63)) &>> 16 &+ 32) &>> 6)
}

/// `a * b` where one of them has 14 fractional bits.
@inline(__always) func multiply14(_ a: Int32, _ b: Int32) -> Int32 {
    let p = Int64(a) &* Int64(b)
    return Int32(truncatingIfNeeded: (p &+ 0x2000 &+ (p &>> 63)) &>> 14)
}

/// The length of `v` along a unit vector.
@inline(__always) func dot14(_ v: Vector, _ unit: Vector) -> Int32 {
    let p = Int64(v.x) &* Int64(unit.x) &+ Int64(v.y) &* Int64(unit.y)
    return Int32(truncatingIfNeeded: (p &+ 0x2000 &+ (p &>> 63)) &>> 14)
}

/// `a * b / c`, rounded.
@inline(__always) func multiplyDivide(_ a: Int32, _ b: Int32, _ c: Int32) -> Int32 {
    let p = Int64(a) &* Int64(b)
    let q = c == 0 ? 0x7FFF_FFFF : (p.magnitude &+ UInt64(c.magnitude &>> 1)) / UInt64(c.magnitude)
    let r = Int32(truncatingIfNeeded: q)
    return (p < 0) != (c < 0) ? 0 &- r : r
}

/// `a / b` with 16 fractional bits, rounded.
@inline(__always) func divide16(_ a: Int32, _ b: Int32) -> Int32 {
    let q = b == 0 ? 0x7FFF_FFFF : (UInt64(a.magnitude) &<< 16 &+ UInt64(b.magnitude &>> 1)) / UInt64(b.magnitude)
    let r = Int32(truncatingIfNeeded: q)
    return (a < 0) != (b < 0) ? 0 &- r : r
}

/// `a * 64 / b`, cut off.
@inline(__always) func divide6(_ a: Int32, _ b: Int32) -> Int32 {
    let q = b == 0 ? 0x7FFF_FFFF : UInt64(a.magnitude) &<< 6 / UInt64(b.magnitude)
    let r = Int32(truncatingIfNeeded: q)
    return (a < 0) != (b < 0) ? 0 &- r : r
}

/// A vector of length 1, which is 0x4000, in the direction of `v`.
func unit14(_ v: Vector) -> Vector {
    if v.x == 0 { return Vector(0, v.y == 0 ? 0 : v.y < 0 ? -0x4000 : 0x4000) }
    if v.y == 0 { return Vector(v.x < 0 ? -0x4000 : 0x4000, 0) }
    var x = v.x.magnitude, y = v.y.magnitude
    func estimate() -> UInt32 { x > y ? x &+ y &>> 1 : y &+ x &>> 1 }
    // Scale so that the length is between 2/3 and 4/3, with 16 fractional bits.
    var length = estimate()
    var shift = length.leadingZeroBitCount
    shift &-= 15 &+ (length >= (0xAAAA_AAAA as UInt32) &>> UInt32(shift) ? 1 : 0)
    if shift > 0 {
        x &<<= UInt32(shift); y &<<= UInt32(shift)
        length = estimate()
    } else {
        x &>>= UInt32(-shift); y &>>= UInt32(-shift); length &>>= UInt32(-shift)
    }
    // Newton's iteration for the reciprocal of the length.
    let sx = Int32(bitPattern: x), sy = Int32(bitPattern: y)
    var b = 0x10000 &- Int32(bitPattern: length), u: Int32, w: Int32
    while true {
        u = sx &+ (sx &* b) &>> 16
        w = sy &+ (sy &* b) &>> 16
        var z = (0 &- (u &* u &+ w &* w)) / 0x200
        z = z &* ((0x10000 &+ b) &>> 8) / 0x10000
        b &+= z
        if z <= 0 { break }
    }
    return Vector((v.x < 0 ? 0 &- u : u) / 4, (v.y < 0 ? 0 &- w : w) / 4)
}
