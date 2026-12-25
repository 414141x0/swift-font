// FontHinting/HintProgram.swift
// Runs the programs of TrueType fonts.

import FontCore

/// Which points an instruction means. The twilight zone's points and the glyph's are in the same arrays.
struct HintZone: BitwiseCopyable {
    var start: Int32 = 0
    var count: Int32 = 0
    var isTwilight = false

    /// Place of a point, or -1 if there is no such point.
    @inline(__always) func place(_ p: Int32) -> Int { UInt32(bitPattern: p) < UInt32(bitPattern: count) ? Int(start &+ p) : -1 }
}

enum HintRounding: UInt8, BitwiseCopyable { case toGrid, toHalfGrid, toDoubleGrid, down, up, off, periodic, periodic45 }

extension RawSpan {
    @_lifetime(copy self)
    fileprivate func bytes(until end: Int) -> Span<UInt8> { Span(viewing: extracting(first: max(0, end))) }
}

/// Instructions by their names in the TrueType specification, in the order of their codes. From 0xB0 on, codes have arguments in them.
enum HintInstruction: UInt8 {
    case svtcaY, svtcaX, spvtcaY, spvtcaX, sfvtcaY, sfvtcaX, spvtl0, spvtl1
    case sfvtl0, sfvtl1, spvfs, sfvfs, gpv, gfv, sfvtpv, isect
    case srp0, srp1, srp2, szp0, szp1, szp2, szps, sloop
    case rtg, rthg, smd, `else`, jmpr, scvtci, sswci, ssw
    case dup, pop, clear, swap, depth, cindex, mindex, alignpts
    case unused28, utp, loopcall, call, fdef, endf, mdap0, mdap1
    case iupY, iupX, shp0, shp1, shc0, shc1, shz0, shz1
    case shpix, ip, msirp0, msirp1, alignrp, rtdg, miap0, miap1
    case npushb, npushw, ws, rs, wcvtp, rcvt, gc0, gc1
    case scfs, md0, md1, mppem, mps, flipon, flipoff, debug
    case lt, lteq, gt, gteq, eq, neq, odd, even
    case `if`, eif, and, or, not, deltap1, sdb, sds
    case add, sub, div, mul, abs, neg, floor, ceiling
    case round0, round1, round2, round3, nround0, nround1, nround2, nround3
    case wcvtf, deltap2, deltap3, deltac1, deltac2, deltac3, sround, s45round
    case jrot, jrof, roff, unused7B, rutg, rdtg, sangw, aa
    case flippt, fliprgon, fliprgoff, unused83, unused84, scanctrl, sdpvtl0, sdpvtl1
    case getinfo, idef, roll, max, min, scantype, instctrl, unused8F
    case unused90, getvariation, getdata
}

/// What the control value program leaves behind for glyph programs.
struct HintDefaults: BitwiseCopyable {
    var flipsAutomatically = true
    var cutIn: Int32 = 68
    var deltaBase: Int32 = 9
    var deltaShift: Int32 = 3
    var minimumDistance: Int32 = 64
    var singleWidthCutIn: Int32 = 0
    var singleWidth: Int32 = 0
}

/// Everything else a program can set.
struct HintState: BitwiseCopyable {
    var projection = Vector(0x4000, 0)
    var dual = Vector(0x4000, 0)
    var freedom = Vector(0x4000, 0)
    /// How far to move, with 16 fractional bits, for the projection to change by 1.
    var pull = Vector(0x10000, 0)
    /// Whether movements are along an axis, or as good as that.
    var isStraightX = true, isStraightY = false
    var rounding = HintRounding.toGrid
    var period: Int32 = 64
    var phase: Int32 = 0
    var threshold: Int32 = 0
    var rp0: Int32 = 0
    var rp1: Int32 = 0
    var rp2: Int32 = 0
    var loop: Int32 = 1
    var zp0 = HintZone()
    var zp1 = HintZone()
    var zp2 = HintZone()

    mutating func updatePull() {
        let share = (projection.x &* freedom.x &+ projection.y &* freedom.y &+ 0x2000) &>> 14
        isStraightX = false; isStraightY = false
        if share > 0x3FFD {
            pull = freedom &<< 2
            isStraightX = freedom.x == 0x4000; isStraightY = freedom.y == 0x4000
        } else if abs(share) < 0x1555 {
            // More than 70 degrees apart, points would fly away.
            pull = .zero
        } else {
            pull = Vector((freedom.x &<< 16) / share, (freedom.y &<< 16) / share)
        }
    }

    func rounded(_ d: Int32) -> Int32 {
        let isNegative = d < 0, m = isNegative ? 0 &- d : d
        let r: Int32
        switch rounding {
        case .toGrid: r = (m &+ 32) & ~63
        case .toHalfGrid: r = m & ~63 &+ 32
        case .toDoubleGrid: r = (m &+ 16) & ~31
        case .down: r = m & ~63
        case .up: r = (m &+ 63) & ~63
        case .off: return d
        case .periodic, .periodic45:
            guard period > 0 else { return d }
            let biased = Int64(m) &+ Int64(threshold) &- Int64(phase), p = Int64(period)
            let grid = (rounding == .periodic ? biased & -p : biased / p &* p) &+ Int64(phase)
            r = Int32(truncatingIfNeeded: grid < 0 ? Int64(phase) : grid)
        }
        let positive = max(r, 0)
        return isNegative ? 0 &- positive : positive
    }

    mutating func setPeriod(_ unit: Int32, _ selector: Int32) {
        switch selector & 0xC0 {
        case 0: period = unit / 2
        case 0x80: period = unit &* 2
        default: period = unit
        }
        phase = period &* (selector &>> 4 & 3) / 4
        threshold = selector & 15 == 0 ? period &- 1 : (selector & 15 &- 4) &* period / 8
        period &>>= 8; phase &>>= 8; threshold &>>= 8
    }
}

/// A function or instruction that a font defines: where its code is in the file.
struct HintRoutine: BitwiseCopyable { var start: Int32 = 0, end: Int32 = 0 }

/// What programs work with: a font's functions, values at one size, and points.
struct HintMachine {
    enum Program: UInt8 { case font, controlValues, glyph }

    static let touchedX: UInt8 = 1, touchedY: UInt8 = 2, onCurve: UInt8 = 4

    // MARK: Set for each font and size

    var size = HintSize()
    var coordinates: [Int32] = []
    private var functions: [HintRoutine] = []
    private var instructions: [HintRoutine] = []
    /// Which instruction each code is. Looking it up is faster than making it from the code.
    private var names: [HintInstruction] = []
    var values: [Int32] = []
    var storage: [Int32] = []
    private var stack: [Int32] = []
    var defaults = HintDefaults()
    /// Bit 0: no glyph programs. Bit 1: they start from the original defaults. Bit 2: they want full control.
    var control: Int32 = 0

    // MARK: Points

    var twilightCount = 0
    /// How many points there are now. The arrays are longer.
    var pointCount = 0
    /// The twilight zone comes first.
    var unscaled: [Vector] = [], original: [Vector] = [], current: [Vector] = []
    var flags: [UInt8] = []
    /// The last point of each contour, counted like the points in these arrays.
    var ends: [Int32] = []

    /// Whether the last program left horizontal positions alone.
    private(set) var isCautious = false
    /// Whether glyph programs have changed what the next glyph must find unchanged.
    var hasDirtyValues = false, hasDirtyStorage = false, hasDirtyTwilight = false

    init() {}

    mutating func prepare(stackSize: Int, functionCount: Int, storageCount: Int, twilightCount: Int) {
        stack = Array(repeating: 0, count: stackSize)
        functions = Array(repeating: HintRoutine(), count: functionCount)
        instructions = Array(repeating: HintRoutine(), count: 256)
        names = (0..<256).map { HintInstruction(rawValue: UInt8($0)) ?? .unused28 }
        storage = Array(repeating: 0, count: storageCount)
        self.twilightCount = twilightCount
        unscaled = Array(repeating: Vector(), count: twilightCount)
        original = unscaled; current = unscaled
        flags = Array(repeating: 0, count: twilightCount)
        pointCount = twilightCount
    }

    /// Makes room for `n` more points.
    mutating func reserve(_ n: Int) {
        guard current.count < pointCount &+ n else { return }
        let more = pointCount &+ n &+ 256
        unscaled.append(contentsOf: repeatElement(.zero, count: more)); original.append(contentsOf: repeatElement(.zero, count: more))
        current.append(contentsOf: repeatElement(.zero, count: more)); flags.append(contentsOf: repeatElement(0, count: more))
    }

    /// Runs code from `code` in the file. It is no error if something is wrong with it: what it did until then counts.
    mutating func run(_ b: borrowing FontBytes, _ code: Range<Int>, _ program: Program, points: Range<Int> = 0..<0, firstContour: Int = 0, isComposite: Bool = false) {
        let result = Self.run(b, code, program, size, twilightCount, points, firstContour, isComposite, control,
                              program == .glyph && control & 2 != 0 ? HintDefaults() : defaults, coordinates,
                              &stack, &functions, &instructions, &values, &storage, unscaled, &original, &current, &flags, ends, names)
        if program != .glyph { defaults = result.defaults; control = result.control }
        isCautious = result.isCautious
        if result.hasDirtyValues { hasDirtyValues = true }
        if result.hasDirtyStorage { hasDirtyStorage = true }
        if result.hasDirtyTwilight { hasDirtyTwilight = true }
    }
    private static func run(
        _ b: borrowing FontBytes, _ code: Range<Int>, _ program: Program, _ size: HintSize, _ twilightCount: Int, _ points: Range<Int>,
        _ firstContour: Int, _ isComposite: Bool, _ control: Int32, _ defaults: HintDefaults, _ coordinates: [Int32],
        _ stack: inout [Int32], _ functions: inout [HintRoutine], _ instructions: inout [HintRoutine], _ values: inout [Int32], _ storage: inout [Int32],
        _ unscaled: [Vector], _ original: inout [Vector], _ current: inout [Vector], _ flags: inout [UInt8], _ ends: [Int32], _ names: [HintInstruction]
    ) -> HintResult {
        var r = HintRun(program, size, twilightCount: twilightCount, points: points, firstContour: firstContour, isComposite: isComposite, control: control, defaults: defaults,
                        stack: stack.mutableSpan, functions: functions.mutableSpan, instructions: instructions.mutableSpan,
                        values: values.mutableSpan, storage: storage.mutableSpan, coordinates: coordinates.span,
                        unscaled: unscaled.span, original: original.mutableSpan, current: current.mutableSpan, flags: flags.mutableSpan, ends: ends.span, names: names.span)
        _ = r.execute(b, code, depth: 0)
        return r.result
    }
}

struct HintSize: BitwiseCopyable {
    /// 26.6 pixels for a font unit, with 16 fractional bits.
    var scale: Int32 = 0
    var ppem: Int32 = 0
    var pointSize: Int32 = 0
    var isSmooth = true
    /// Whether the font wants to be smoothed vertically too at this size.
    var isSymmetric = true
    var axisCount: Int32 = 0
}

struct HintResult: BitwiseCopyable {
    var defaults: HintDefaults
    var control: Int32
    /// Smooth text keeps the horizontal positions of its points, and vertical ones after interpolation, whatever old programs do.
    var isCautious: Bool
    var hasDirtyValues = false, hasDirtyStorage = false, hasDirtyTwilight = false
}

/// One run of a program.
struct HintRun: ~Copyable, ~Escapable {
    private var stack: MutableSpan<Int32>
    private var functions: MutableSpan<HintRoutine>
    private var instructions: MutableSpan<HintRoutine>
    private var values: MutableSpan<Int32>
    private var storage: MutableSpan<Int32>
    private let coordinates: Span<Int32>
    private let unscaled: Span<Vector>
    private var original: MutableSpan<Vector>
    private var current: MutableSpan<Vector>
    private var flags: MutableSpan<UInt8>
    private let ends: Span<Int32>
    private let names: Span<HintInstruction>

    private let program: HintMachine.Program
    private let size: HintSize
    private let isComposite: Bool
    private let glyphZone: HintZone
    private let firstContour: Int
    private let twilightCount: Int
    private(set) var result: HintResult
    private var state = HintState()
    private var top = 0
    private var hasInterpolatedX = false, hasInterpolatedY = false
    private var isAfterInterpolation: Bool { hasInterpolatedX && hasInterpolatedY }
    private var stepsLeft = 1_000_000, skipsLeft = 10_000_000, jumpsLeft: Int, callsLeft: Int

    @_lifetime(copy stack, copy functions, copy instructions, copy values, copy storage, copy coordinates, copy unscaled, copy original, copy current, copy flags, copy ends, copy names)
    init(_ program: HintMachine.Program, _ size: HintSize, twilightCount: Int, points: Range<Int>, firstContour: Int, isComposite: Bool, control: Int32, defaults: HintDefaults,
         stack: consuming MutableSpan<Int32>, functions: consuming MutableSpan<HintRoutine>, instructions: consuming MutableSpan<HintRoutine>,
         values: consuming MutableSpan<Int32>, storage: consuming MutableSpan<Int32>, coordinates: Span<Int32>,
         unscaled: Span<Vector>, original: consuming MutableSpan<Vector>, current: consuming MutableSpan<Vector>, flags: consuming MutableSpan<UInt8>, ends: Span<Int32>, names: Span<HintInstruction>) {
        jumpsLeft = points.isEmpty ? 300 &+ 22 &* values.count : max(50, points.count &* 10) &+ max(50, values.count / 10)
        callsLeft = jumpsLeft
        self.stack = stack; self.functions = functions; self.instructions = instructions; self.values = values; self.storage = storage
        self.coordinates = coordinates; self.unscaled = unscaled; self.original = original; self.current = current; self.flags = flags; self.ends = ends; self.names = names
        self.program = program; self.size = size; self.isComposite = isComposite; self.firstContour = firstContour; self.twilightCount = twilightCount
        glyphZone = HintZone(start: Int32(truncatingIfNeeded: points.lowerBound), count: Int32(truncatingIfNeeded: points.count))
        state.zp0 = glyphZone; state.zp1 = glyphZone; state.zp2 = glyphZone
        result = HintResult(defaults: defaults, control: control, isCautious: program == .glyph && size.isSmooth && control & 4 == 0)
    }

    // MARK: - Stack

    @inline(__always) private mutating func pop() -> Int32 {
        // Broken programs find zeros below the bottom.
        guard top > 0 else { return 0 }
        top &-= 1
        return stack[top]
    }
    @inline(__always) private mutating func push(_ v: Int32) {
        // The size is checked before each instruction.
        stack[top] = v
        top &+= 1
    }
    @inline(__always) private mutating func popLoop() -> Int32 {
        let n = min(state.loop, Int32(truncatingIfNeeded: top))
        state.loop = 1
        return n
    }

    // MARK: - Points

    /// Programs made for smooth text have full result.control, but pixels are no unit for horizontal distances.
    @inline(__always) private var isFineX: Bool {
        program == .glyph && size.isSmooth && !result.isCautious && state.projection.y == 0 && state.freedom.y == 0
    }
    @inline(__always) private var cutIn: Int32 { isFineX ? result.defaults.cutIn &>> 4 : result.defaults.cutIn }
    @inline(__always) private func rounded(_ d: Int32) -> Int32 { isFineX ? d : state.rounded(d) }
    @inline(__always) private func atLeastMinimum(_ d: Int32, like old: Int32) -> Int32 {
        let m = isFineX ? result.defaults.minimumDistance &>> 1 : result.defaults.minimumDistance
        return old >= 0 ? max(d, m) : min(d, 0 &- m)
    }

    @inline(__always) private func project(_ v: Vector) -> Int32 {
        state.projection.x == 0x4000 ? v.x : state.projection.y == 0x4000 ? v.y : dot14(v, state.projection)
    }
    @inline(__always) private func projectDual(_ v: Vector) -> Int32 {
        state.dual.x == 0x4000 ? v.x : state.dual.y == 0x4000 ? v.y : dot14(v, state.dual)
    }

    /// Whether movements only mark points as touched, so that it doesn't matter how far they go.
    @inline(__always) private var isIdle: Bool { result.isCautious && state.isStraightX }

    /// Moves a point so that its projection changes by `d`.
    @inline(__always) private mutating func move(_ i: Int, _ d: Int32) {
        let pull = state.pull
        if i < twilightCount { result.hasDirtyTwilight = true }
        if state.isStraightX {
            if !result.isCautious { current[i].x &+= d }
            flags[i] |= HintMachine.touchedX
            return
        }
        if state.isStraightY {
            if !(result.isCautious && isAfterInterpolation) { current[i].y &+= d }
            flags[i] |= HintMachine.touchedY
            return
        }
        if pull.x != 0 {
            if !result.isCautious || pull.y != 0 && state.projection.y == 0 { current[i].x &+= multiply16(d, pull.x) }
            flags[i] |= HintMachine.touchedX
        }
        if pull.y != 0 {
            if !(result.isCautious && isAfterInterpolation) { current[i].y &+= multiply16(d, pull.y) }
            flags[i] |= HintMachine.touchedY
        }
    }

    /// Moves a point of zone 2.
    @inline(__always) private mutating func shift(_ i: Int, by d: Vector, touches: Bool) {
        if i < twilightCount { result.hasDirtyTwilight = true }
        if state.freedom.x != 0 {
            if !result.isCautious { current[i].x &+= d.x }
            if touches { flags[i] |= HintMachine.touchedX }
        }
        if state.freedom.y != 0 {
            if !(result.isCautious && isAfterInterpolation) { current[i].y &+= d.y }
            if touches { flags[i] |= HintMachine.touchedY }
        }
    }

    /// How far the reference point of a shift instruction was moved. Nil if there is none.
    private func displacement(_ op: UInt8) -> (point: Int, by: Vector)? {
        let i = op & 1 != 0 ? state.zp0.place(state.rp1) : state.zp1.place(state.rp2)
        guard i >= 0 else { return nil }
        let d = project(current[i] &- original[i])
        return (i, Vector(multiply16(d, state.pull.x), multiply16(d, state.pull.y)))
    }

    /// Whether `SHPIX` and `DELTAP` may move the point in smooth text.
    @inline(__always) private func mayMove(_ i: Int) -> Bool {
        !result.isCautious || !isAfterInterpolation && (isComposite && state.freedom.y != 0 || flags[i] & HintMachine.touchedY != 0)
    }

    private func direction(_ a: Vector, _ b: Vector, isPerpendicular: Bool) -> Vector {
        let v = a &- b
        if v == .zero { return Vector(0x4000, 0) }
        return unit14(isPerpendicular ? Vector(0 &- v.y, v.x) : v)
    }

    // MARK: - Control flow

    /// The instruction after the one at `pc`.
    @inline(__always) private func next(_ b: borrowing FontBytes, _ pc: Int) -> Int {
        let op = b.u8(pc)
        switch op {
        case 0x40: return pc &+ 2 &+ b.u8(pc &+ 1)
        case 0x41: return pc &+ 2 &+ b.u8(pc &+ 1) &* 2
        case 0xB0...0xB7: return pc &+ 2 &+ (op & 7)
        case 0xB8...0xBF: return pc &+ 3 &+ (op & 7) &* 2
        default: return pc &+ 1
        }
    }

    private mutating func define(_ b: borrowing FontBytes, _ pc: Int, _ end: Int) -> HintRoutine? {
        guard program != .glyph else { return nil }
        var p = pc
        while p < end {
            let op = b.u8(p)
            if op == 0x2C || op == 0x89 { return nil }
            if op == 0x2D { return HintRoutine(start: Int32(truncatingIfNeeded: pc), end: Int32(truncatingIfNeeded: p)) }
            p = next(b, p)
        }
        return nil
    }

    /// Returns false if the program must stop.
    private mutating func call(_ b: borrowing FontBytes, _ r: HintRoutine, times: Int32, depth: Int) -> Bool {
        guard r.end != 0, depth < 32 else { return false }
        for _ in 0..<times where !execute(b, Int(r.start)..<Int(r.end), depth: depth &+ 1) { return false }
        return true
    }

    mutating func execute(_ b: borrowing FontBytes, _ code: Range<Int>, depth: Int) -> Bool {
        let bytes = b.raw.bytes(until: code.upperBound)
        var pc = code.lowerBound
        let end = bytes.count
        while pc < end {
            stepsLeft &-= 1
            guard stepsLeft > 0, top &+ 2 <= stack.count else { return false }
            let op = bytes[pc]
            pc &+= 1
            if op >= 0xB0 {
                if op >= 0xE0 { moveRelativeByValue(op); continue }
                if op >= 0xC0 { moveRelative(op); continue }
                let n = Int(op & 7) &+ 1
                guard top &+ n <= stack.count else { return false }
                if op < 0xB8 {
                    guard pc &+ n <= end else { return false }
                    for i in 0..<n { push(Int32(truncatingIfNeeded: b.u8(pc &+ i))) }
                    pc &+= n
                } else {
                    guard pc &+ n &* 2 <= end else { return false }
                    for i in 0..<n { push(Int32(truncatingIfNeeded: b.i16(pc &+ i &* 2))) }
                    pc &+= n &* 2
                }
                continue
            }
            switch names[Int(op)] {
            // MARK: Pushing
            case .npushb:
                let n = b.u8(pc)
                pc &+= 1
                guard top &+ n <= stack.count, pc &+ n <= end else { return false }
                for i in 0..<n { push(Int32(truncatingIfNeeded: b.u8(pc &+ i))) }
                pc &+= n
            case .npushw:
                let n = b.u8(pc)
                pc &+= 1
                guard top &+ n <= stack.count, pc &+ n &* 2 <= end else { return false }
                for i in 0..<n { push(Int32(truncatingIfNeeded: b.i16(pc &+ i &* 2))) }
                pc &+= n &* 2

            // MARK: Moving points
            case .mdap0, .mdap1:
                let p = pop(), i = state.zp0.place(p)
                if i >= 0 {
                    let d = project(current[i])
                    move(i, op & 1 != 0 ? rounded(d) &- d : 0)
                }
                state.rp0 = p; state.rp1 = p
            case .miap0, .miap1:
                let n = pop(), p = pop(), i = state.zp0.place(p)
                if i >= 0, n >= 0, n < values.count {
                    var d = values[Int(n)]
                    if state.zp0.isTwilight {
                        original[i] = Vector(multiply14(d, state.freedom.x), multiply14(d, state.freedom.y))
                        current[i] = original[i]
                    }
                    let old = project(current[i])
                    if op & 1 != 0 {
                        if abs(d &- old) > cutIn { d = old }
                        d = rounded(d)
                    }
                    move(i, d &- old)
                }
                state.rp0 = p; state.rp1 = p
            case .msirp0, .msirp1:
                let d = pop(), p = pop(), i = state.zp1.place(p), r = state.zp0.place(state.rp0)
                if i >= 0, r >= 0 {
                    if state.zp1.isTwilight {
                        original[i] = original[r]
                        original[i] &+= Vector(multiply16(d, state.pull.x), multiply16(d, state.pull.y))
                        current[i] = original[i]
                    }
                    move(i, d &- project(current[i] &- current[r]))
                    state.rp1 = state.rp0; state.rp2 = p
                    if op & 1 != 0 { state.rp0 = p }
                }
            case .ip: interpolateBetweenReferences()
            case .iupY, .iupX:
                let isX = op & 1 != 0
                let skips = result.isCautious && isAfterInterpolation
                if isX { hasInterpolatedX = true } else { hasInterpolatedY = true }
                if !skips {
                    let contours = ends.extracting(droppingFirst: firstContour), first = Int(glyphZone.start)
                    if isX { Self.interpolateUntouched(0, HintMachine.touchedX, contours, first, unscaled, original.span, &current, flags.span) }
                    else { Self.interpolateUntouched(1, HintMachine.touchedY, contours, first, unscaled, original.span, &current, flags.span) }
                }
            case .shp0, .shp1:
                let r = displacement(op)
                for _ in 0..<popLoop() { let i = state.zp2.place(pop()); if i >= 0, let r { shift(i, by: r.by, touches: true) } }
            case .shc0, .shc1:
                let c = Int(pop())
                guard let r = displacement(op) else { break }
                var range = Int(state.zp2.start)..<Int(state.zp2.start &+ state.zp2.count)
                if !state.zp2.isTwilight {
                    guard c >= 0, c < ends.count &- firstContour else { break }
                    let last = Int(ends[firstContour &+ c]), first = c == 0 ? range.lowerBound : Int(ends[firstContour &+ c &- 1]) &+ 1
                    guard first <= last, last < range.upperBound else { break }
                    range = first..<last &+ 1
                } else if c != 0 { break }
                for i in range where i != r.point { shift(i, by: r.by, touches: true) }
            case .shz0, .shz1:
                let z = pop()
                guard z == 0 || z == 1, let r = displacement(op) else { break }
                let count = Int(state.zp2.count) &- (state.zp2.isTwilight ? 0 : 4)
                for k in 0..<max(0, count) { let i = Int(state.zp2.start) &+ k; if i != r.point { shift(i, by: r.by, touches: false) } }
            case .shpix:
                let d = pop()
                let v = Vector(multiply14(d, state.freedom.x), multiply14(d, state.freedom.y))
                let isInTwilight = state.zp0.isTwilight || state.zp1.isTwilight || state.zp2.isTwilight
                for _ in 0..<popLoop() {
                    let i = state.zp2.place(pop())
                    if i >= 0, isInTwilight || mayMove(i) { shift(i, by: v, touches: true) }
                }
            case .alignrp:
                let r = state.zp0.place(state.rp0)
                for _ in 0..<popLoop() {
                    let i = state.zp1.place(pop())
                    if i >= 0, r >= 0 { move(i, 0 &- project(current[i] &- current[r])) }
                }
            case .alignpts:
                let i = state.zp0.place(pop()), k = state.zp1.place(pop())
                if i >= 0, k >= 0 {
                    let d = project(current[i] &- current[k]) / 2
                    move(k, d); move(i, 0 &- d)
                }
            case .isect: intersect()
            case .utp:
                let i = state.zp0.place(pop())
                if i >= 0 {
                    if state.freedom.x != 0 { flags[i] &= ~HintMachine.touchedX }
                    if state.freedom.y != 0 { flags[i] &= ~HintMachine.touchedY }
                }
            case .deltap1: moveExceptions(0)
            case .deltap2: moveExceptions(16)
            case .deltap3: moveExceptions(32)
            case .deltac1: changeValueExceptions(0)
            case .deltac2: changeValueExceptions(16)
            case .deltac3: changeValueExceptions(32)
            case .flippt:
                for _ in 0..<popLoop() {
                    let i = glyphZone.place(pop())
                    if i >= 0, !(result.isCautious && isAfterInterpolation) { flags[i] ^= HintMachine.onCurve }
                }
            case .fliprgon, .fliprgoff:
                let last = glyphZone.place(pop()), first = glyphZone.place(pop())
                if first >= 0, last >= first, !(result.isCautious && isAfterInterpolation) {
                    for i in first...last { if op == 0x81 { flags[i] |= HintMachine.onCurve } else { flags[i] &= ~HintMachine.onCurve } }
                }
            case .gc0, .gc1:
                let i = state.zp2.place(pop())
                push(i < 0 ? 0 : op & 1 != 0 ? projectDual(original[i]) : project(current[i]))
            case .scfs:
                let d = pop(), i = state.zp2.place(pop())
                if i >= 0 {
                    move(i, d &- project(current[i]))
                    if state.zp2.isTwilight { original[i] = current[i] }
                }
            case .md0, .md1:
                let k = state.zp1.place(pop()), i = state.zp0.place(pop())
                if i < 0 || k < 0 { push(0) }
                else if op & 1 != 0 { push(project(current[i] &- current[k])) }
                else if state.zp0.isTwilight || state.zp1.isTwilight { push(projectDual(original[i] &- original[k])) }
                else { push(multiply16(projectDual(unscaled[i] &- unscaled[k]), isComposite ? 0x10000 : size.scale)) }

            // MARK: Vectors
            case .svtcaY, .svtcaX, .spvtcaY, .spvtcaX, .sfvtcaY, .sfvtcaX:
                let v = op & 1 != 0 ? Vector(0x4000, 0) : Vector(0, 0x4000)
                if op < 4 { state.projection = v; state.dual = v }
                if op & 2 == 0 { state.freedom = v }
                if op < 2 { state.pull = v &<< 2; state.isStraightX = op == 1; state.isStraightY = op == 0 } else { state.updatePull() }
            case .spvtl0, .spvtl1, .sfvtl0, .sfvtl1:
                let i = state.zp2.place(pop()), k = state.zp1.place(pop())
                if i >= 0, k >= 0 {
                    let v = direction(current[k], current[i], isPerpendicular: op & 1 != 0)
                    if op < 8 { state.projection = v; state.dual = v } else { state.freedom = v }
                    state.updatePull()
                }
            case .spvfs, .sfvfs:
                let y = Int32(Int16(truncatingIfNeeded: pop())), x = Int32(Int16(truncatingIfNeeded: pop()))
                if x != 0 || y != 0 {
                    let v = unit14(Vector(x, y))
                    if op == 0x0A { state.projection = v; state.dual = v } else { state.freedom = v }
                }
                state.updatePull()
            case .gpv: push(state.projection.x); push(state.projection.y)
            case .gfv: push(state.freedom.x); push(state.freedom.y)
            case .sfvtpv: state.freedom = state.projection; state.updatePull()
            case .sdpvtl0, .sdpvtl1:
                let i = state.zp2.place(pop()), k = state.zp1.place(pop())
                if i >= 0, k >= 0 {
                    let isPerpendicular = op & 1 != 0 && original[k] != original[i]
                    state.dual = direction(original[k], original[i], isPerpendicular: isPerpendicular)
                    state.projection = direction(current[k], current[i], isPerpendicular: isPerpendicular)
                    state.updatePull()
                }

            // MARK: State
            case .srp0: state.rp0 = pop()
            case .srp1: state.rp1 = pop()
            case .srp2: state.rp2 = pop()
            case .szp0, .szp1, .szp2, .szps:
                let z = pop()
                guard z == 0 || z == 1 else { return false }
                let zone = z == 1 ? glyphZone : HintZone(start: 0, count: Int32(truncatingIfNeeded: twilightCount), isTwilight: true)
                if op == 0x13 || op == 0x16 { state.zp0 = zone }
                if op == 0x14 || op == 0x16 { state.zp1 = zone }
                if op == 0x15 || op == 0x16 { state.zp2 = zone }
            case .sloop:
                let n = pop()
                guard n >= 0 else { return false }
                state.loop = min(n, 0xFFFF)
            case .rtg: state.rounding = .toGrid
            case .rthg: state.rounding = .toHalfGrid
            case .rtdg: state.rounding = .toDoubleGrid
            case .roff: state.rounding = .off
            case .rutg: state.rounding = .up
            case .rdtg: state.rounding = .down
            case .sround: state.setPeriod(0x4000, pop()); state.rounding = .periodic
            case .s45round: state.setPeriod(0x2D41, pop()); state.rounding = .periodic45
            case .smd: result.defaults.minimumDistance = pop()
            case .scvtci: result.defaults.cutIn = pop()
            case .sswci: result.defaults.singleWidthCutIn = pop()
            case .ssw: result.defaults.singleWidth = multiply16(pop(), size.scale)
            case .flipon: result.defaults.flipsAutomatically = true
            case .flipoff: result.defaults.flipsAutomatically = false
            case .sdb: result.defaults.deltaBase = Int32(truncatingIfNeeded: UInt16(truncatingIfNeeded: pop()))
            case .sds:
                let n = pop()
                guard n >= 0, n <= 6 else { return false }
                result.defaults.deltaShift = n
            case .sangw, .aa, .scanctrl, .scantype: _ = pop() // For old rasterizers.
            case .instctrl:
                let which = pop(), value = pop()
                guard which >= 1, which <= 3 else { break }
                let bit: Int32 = 1 &<< (which &- 1)
                guard value == 0 || value == bit else { break }
                if program == .controlValues { result.control = result.control & ~bit | value }
                else if program == .glyph, which == 3, size.isSmooth { result.isCautious = value != 4 }

            // MARK: Memory
            case .ws:
                let v = pop(), n = pop()
                if n >= 0, n < storage.count { storage[Int(n)] = v; result.hasDirtyStorage = true }
            case .rs:
                let n = pop()
                push(n >= 0 && n < storage.count ? storage[Int(n)] : 0)
            case .wcvtp, .wcvtf:
                let v = pop(), n = pop()
                if n >= 0, n < values.count { values[Int(n)] = op == 0x44 ? v : multiply16(v, size.scale); result.hasDirtyValues = true }
            case .rcvt:
                let n = pop()
                push(n >= 0 && n < values.count ? values[Int(n)] : 0)

            // MARK: The stack
            case .dup: let v = pop(); push(v); push(v)
            case .pop: _ = pop()
            case .clear: top = 0
            case .swap: let a = pop(), c = pop(); push(a); push(c)
            case .depth: push(Int32(truncatingIfNeeded: top))
            case .cindex:
                let n = Int(pop())
                push(n > 0 && n <= top ? stack[top &- n] : 0)
            case .mindex:
                let n = Int(pop())
                if n > 0, n <= top {
                    let v = stack[top &- n]
                    for i in top &- n..<top &- 1 { stack[i] = stack[i &+ 1] }
                    stack[top &- 1] = v
                }
            case .roll: let a = pop(), c = pop(), d = pop(); push(c); push(a); push(d)

            // MARK: Arithmetic
            case .lt: let y = pop(), x = pop(); push(x < y ? 1 : 0)
            case .lteq: let y = pop(), x = pop(); push(x <= y ? 1 : 0)
            case .gt: let y = pop(), x = pop(); push(x > y ? 1 : 0)
            case .gteq: let y = pop(), x = pop(); push(x >= y ? 1 : 0)
            case .eq: let y = pop(), x = pop(); push(x == y ? 1 : 0)
            case .neq: let y = pop(), x = pop(); push(x != y ? 1 : 0)
            case .odd: push(state.rounded(pop()) & 127 == 64 ? 1 : 0)
            case .even: push(state.rounded(pop()) & 127 == 0 ? 1 : 0)
            case .and: let y = pop(), x = pop(); push(x != 0 && y != 0 ? 1 : 0)
            case .or: let y = pop(), x = pop(); push(x != 0 || y != 0 ? 1 : 0)
            case .not: push(pop() == 0 ? 1 : 0)
            case .add: let y = pop(), x = pop(); push(x &+ y)
            case .sub: let y = pop(), x = pop(); push(x &- y)
            case .div:
                let y = pop(), x = pop()
                guard y != 0 else { return false }
                push(divide6(x, y))
            case .mul: let y = pop(), x = pop(); push(multiplyDivide(x, y, 64))
            case .abs: let x = pop(); push(x < 0 ? 0 &- x : x)
            case .neg: push(0 &- pop())
            case .floor: push(pop() & ~63)
            case .ceiling: push((pop() &+ 63) & ~63)
            case .round0, .round1, .round2, .round3: push(rounded(pop()))
            case .nround0, .nround1, .nround2, .nround3: break
            case .max: let y = pop(), x = pop(); push(max(x, y))
            case .min: let y = pop(), x = pop(); push(min(x, y))

            // MARK: Flow
            case .if:
                if pop() == 0 {
                    var nesting = 1
                    while nesting > 0 {
                        skipsLeft &-= 1
                        guard pc < end, skipsLeft > 0 else { return false }
                        let o = b.u8(pc)
                        pc = next(b, pc)
                        if o == 0x58 { nesting &+= 1 } else if o == 0x59 { nesting &-= 1 } else if o == 0x1B, nesting == 1 { break }
                    }
                }
            case .else:
                var nesting = 1
                while nesting > 0 {
                    skipsLeft &-= 1
                    guard pc < end, skipsLeft > 0 else { return false }
                    let o = b.u8(pc)
                    pc = next(b, pc)
                    if o == 0x58 { nesting &+= 1 } else if o == 0x59 { nesting &-= 1 }
                }
            case .eif: break
            case .jmpr, .jrot, .jrof:
                let doesJump = op == 0x1C || (pop() != 0) == (op == 0x78)
                let d = Int(pop())
                if doesJump {
                    if d < 0 { jumpsLeft &-= 1 }
                    pc &+= d &- 1
                    guard d != 0, jumpsLeft >= 0, pc >= code.lowerBound, pc <= end else { return false }
                }
            case .call, .loopcall:
                let f = Int(pop()), times = op == 0x2A ? pop() : 1
                guard f >= 0, f < functions.count else { return false }
                if times <= 0 { break }
                if op == 0x2A { callsLeft &-= Int(times) }
                guard callsLeft >= 0, call(b, functions[f], times: times, depth: depth) else { return false }
            case .fdef:
                let f = Int(pop())
                guard f >= 0, f < functions.count, let r = define(b, pc, end) else { return false }
                functions[f] = r
                pc = Int(r.end) &+ 1
            case .endf: return true
            case .idef:
                let code = Int(pop() & 0xFF)
                guard let r = define(b, pc, end) else { return false }
                instructions[code] = r
                pc = Int(r.end) &+ 1

            // MARK: Questions
            case .mppem: push(size.ppem)
            case .mps: push(size.pointSize)
            case .getinfo:
                let asks = pop()
                var answer: Int32 = asks & 1 != 0 ? 40 : 0
                if asks & 8 != 0, Int(size.axisCount) > 0 { answer |= 1 &<< 10 }
                // Smooth text with subpixel positions, in shades of grey.
                if size.isSmooth {
                    answer |= (asks & 0x1440) &<< 7
                    if size.isSymmetric { answer |= (asks & 0x800) &<< 7 }
                }
                push(answer)
            case .getvariation where Int(size.axisCount) > 0:
                guard top &+ Int(size.axisCount) <= stack.count else { return false }
                for i in 0..<Int(size.axisCount) { push(i < coordinates.count ? coordinates[i] : 0) }
            case .getdata where Int(size.axisCount) > 0: push(17)

            default:
                guard call(b, instructions[Int(op)], times: 1, depth: depth) else { return false }
            }
        }
        return true
    }

    // MARK: - Longer instructions

    /// MDRP
    private mutating func moveRelative(_ op: UInt8) {
        let p = pop(), i = state.zp1.place(p), r = state.zp0.place(state.rp0)
        defer {
            state.rp1 = state.rp0; state.rp2 = p
            if op & 16 != 0 { state.rp0 = p }
        }
        guard i >= 0, r >= 0 else { return }
        if isIdle { move(i, 0); return }
        var old = state.zp0.isTwilight || state.zp1.isTwilight ? projectDual(original[i] &- original[r])
            : isComposite ? projectDual(unscaled[i] &- unscaled[r]) : multiply16(projectDual(unscaled[i] &- unscaled[r]), size.scale)
        let width = result.defaults.singleWidth, cutIn = result.defaults.singleWidthCutIn
        if cutIn > 0, old < width &+ cutIn, old > width &- cutIn { old = old >= 0 ? width : 0 &- width }
        var d = op & 4 != 0 ? rounded(old) : old
        if op & 8 != 0 { d = atLeastMinimum(d, like: old) }
        move(i, d &- project(current[i] &- current[r]))
    }

    /// MIRP
    private mutating func moveRelativeByValue(_ op: UInt8) {
        let n = pop() &+ 1, p = pop(), i = state.zp1.place(p), r = state.zp0.place(state.rp0)
        defer {
            state.rp1 = state.rp0; state.rp2 = p
            if op & 16 != 0 { state.rp0 = p }
        }
        guard i >= 0, r >= 0, n >= 0, n <= values.count else { return }
        if isIdle, !state.zp1.isTwilight { move(i, 0); return }
        var value = n == 0 ? 0 : values[Int(n) &- 1]
        if abs(value &- result.defaults.singleWidth) < result.defaults.singleWidthCutIn { value = value >= 0 ? result.defaults.singleWidth : 0 &- result.defaults.singleWidth }
        if state.zp1.isTwilight {
            original[i] = original[r] &+ Vector(multiply14(value, state.freedom.x), multiply14(value, state.freedom.y))
            current[i] = original[i]
        }
        let old = projectDual(original[i] &- original[r]), now = project(current[i] &- current[r])
        if result.defaults.flipsAutomatically, old ^ value < 0 { value = 0 &- value }
        var d = value
        if op & 4 != 0 {
            // Values are only for distances between points of the same zone.
            if state.zp0.isTwilight == state.zp1.isTwilight, abs(value &- old) > cutIn { d = old }
            d = rounded(d)
        }
        if op & 8 != 0 { d = atLeastMinimum(d, like: old) }
        move(i, d &- now)
    }

    /// IP
    private mutating func interpolateBetweenReferences() {
        let n = popLoop()
        let isInTwilight = state.zp0.isTwilight || state.zp1.isTwilight || state.zp2.isTwilight
        let a = state.zp0.place(state.rp1), c = state.zp1.place(state.rp2)
        guard a >= 0, c >= 0 else { top = max(0, top &- Int(n)); return }
        if isIdle {
            for _ in 0..<n { let i = state.zp2.place(pop()); if i >= 0 { move(i, 0) } }
            return
        }
        func before(_ i: Int) -> Vector { isInTwilight ? original[i] : unscaled[i] }
        let base = before(a), now = current[a]
        let oldRange = projectDual(before(c) &- base), newRange = project(current[c] &- now)
        for _ in 0..<n {
            let i = state.zp2.place(pop())
            guard i >= 0 else { continue }
            let old = projectDual(before(i) &- base)
            let wanted = old == 0 ? 0 : oldRange == 0 ? old : multiplyDivide(old, newRange, oldRange)
            move(i, wanted &- project(current[i] &- now))
        }
    }

    /// ISECT
    private mutating func intersect() {
        let b1 = state.zp0.place(pop()), b0 = state.zp0.place(pop()), a1 = state.zp1.place(pop()), a0 = state.zp1.place(pop())
        let i = state.zp2.place(pop())
        guard i >= 0, a0 >= 0, a1 >= 0, b0 >= 0, b1 >= 0 else { return }
        let a = current[a1] &- current[a0], c = current[b1] &- current[b0], d = current[b0] &- current[a0]
        let cross = multiplyDivide(a.x, 0 &- c.y, 64) &+ multiplyDivide(a.y, c.x, 64)
        let dot = multiplyDivide(a.x, c.x, 64) &+ multiplyDivide(a.y, c.y, 64)
        // Lines that are nearly parallel meet halfway instead.
        if 19 &* Int64(cross.magnitude) > Int64(dot.magnitude) {
            let v = multiplyDivide(d.x, 0 &- c.y, 64) &+ multiplyDivide(d.y, c.x, 64)
            current[i] = current[a0] &+ Vector(multiplyDivide(v, a.x, cross), multiplyDivide(v, a.y, cross))
        } else {
            let sum = current[a0] &+ current[a1] &+ current[b0] &+ current[b1]
            current[i] = Vector(sum.x / 4, sum.y / 4)
        }
        flags[i] |= HintMachine.touchedX | HintMachine.touchedY
        if i < twilightCount { result.hasDirtyTwilight = true }
    }

    /// Which exceptions of a block are meant for this size, 0 to 15. Nil if none are.
    @inline(__always) private func exceptionStep(_ block: Int32) -> Int32? {
        let step = size.ppem &- result.defaults.deltaBase &- block
        return step >= 0 && step < 16 ? step : nil
    }
    /// How far an exception moves things.
    @inline(__always) private func exception(_ argument: Int32) -> Int32 {
        let steps = argument & 15 &- 8
        return (steps >= 0 ? steps &+ 1 : steps) &* (1 &<< (6 &- result.defaults.deltaShift))
    }
    /// DELTAP
    private mutating func moveExceptions(_ block: Int32) {
        let n = min(Int(max(0, pop())), top / 2), first = top &- n &* 2
        defer { top = first }
        guard let step = exceptionStep(block) else { return }
        var k = top &- 1
        while k > first {
            let argument = stack[k &- 1]
            if (argument &>> 4) & 15 == step {
                let i = state.zp0.place(stack[k])
                if i >= 0, mayMove(i) { move(i, exception(argument)) }
            }
            k &-= 2
        }
    }
    /// DELTAC
    private mutating func changeValueExceptions(_ block: Int32) {
        let n = min(Int(max(0, pop())), top / 2), first = top &- n &* 2
        defer { top = first }
        guard let step = exceptionStep(block) else { return }
        var k = top &- 1
        while k > first {
            let i = Int(stack[k]), argument = stack[k &- 1]
            if (argument &>> 4) & 15 == step, i >= 0, i < values.count { values[i] &+= exception(argument); result.hasDirtyValues = true }
            k &-= 2
        }
    }

    // MARK: - Untouched points

    /// IUP: points that weren't touched follow the touched ones next to them on their contour.
    // Works on spans, not on `self`: their places in memory then stay in registers.
    @inline(__always) private static func interpolateUntouched(
        _ axis: Int, _ mask: UInt8, _ ends: Span<Int32>, _ start: Int, _ unscaled: Span<Vector>, _ original: Span<Vector>, _ current: inout MutableSpan<Vector>, _ flags: Span<UInt8>
    ) {
        var next = start
        for c in ends.indices {
            let first = next, last = Int(ends[c])
            next = last &+ 1
            let start = touched(first, last, mask, flags)
            if start > last { continue }
            var from = start
            while from < last {
                let i = touched(from &+ 1, last, mask, flags)
                if i > last { break }
                if from &+ 1 < i { follow(axis, from &+ 1, i &- 1, from, i, unscaled, original, &current) }
                from = i
            }
            if from == start {
                // One touched point takes all others with it.
                let d = current[from][axis] &- original[from][axis]
                if d != 0 { for k in first...last where k != from { current[k][axis] &+= d } }
            } else {
                if from < last { follow(axis, from &+ 1, last, from, start, unscaled, original, &current) }
                if first < start { follow(axis, first, start &- 1, from, start, unscaled, original, &current) }
            }
        }
    }
    /// The next touched point, or one after `last`. Looks at eight at a time.
    @inline(__always) private static func touched(_ first: Int, _ last: Int, _ mask: UInt8, _ flags: Span<UInt8>) -> Int {
        var i = first
        let all = flags.bytes, wide = UInt64(mask) &* 0x0101_0101_0101_0101
        while i <= last, i &+ 8 <= flags.count {
            let w = UInt64(littleEndian: all.load(fromByteOffset: i, as: UInt64.self)) & wide
            if w != 0 { return i &+ w.trailingZeroBitCount &>> 3 }
            i &+= 8
        }
        while i <= last, flags[i] & mask == 0 { i &+= 1 }
        return i
    }
    @inline(__always) private static func follow(
        _ axis: Int, _ first: Int, _ last: Int, _ r1: Int, _ r2: Int, _ unscaled: Span<Vector>, _ original: Span<Vector>, _ current: inout MutableSpan<Vector>
    ) {
        var a = r1, c = r2
        if unscaled[a][axis] > unscaled[c][axis] { swap(&a, &c) }
        let u1 = unscaled[a][axis], u2 = unscaled[c][axis], o1 = original[a][axis], o2 = original[c][axis]
        let n1 = current[a][axis], n2 = current[c][axis], d1 = n1 &- o1, d2 = n2 &- o2
        let slope = n1 == n2 || u1 == u2 ? 0 : divide16(n2 &- n1, u2 &- u1)
        for i in first...last {
            let v = original[i][axis]
            // Nobody can predict where a point is, so all three places are worked out.
            var at = n1 &+ multiply16(unscaled[i][axis] &- u1, slope)
            if v >= o2 { at = v &+ d2 }
            if v <= o1 { at = v &+ d1 }
            current[i][axis] = at
        }
    }
}
