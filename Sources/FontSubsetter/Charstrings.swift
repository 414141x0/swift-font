// FontSubsetter/Charstrings.swift
// Rewrites Type 2 charstrings: without hints, in another design space, and with only the subroutines that pay off.

import FontCore
import FontParser

/// How the deltas of `blend` change. There is one plan for each value of `vsindex`.
struct BlendPlan: Sendable {
    /// For each old region, where its deltas go: a factor and a new region, or -1 for the default.
    var parts: [[(scale: Float, region: Int)]]
    /// How many regions there are now.
    var count: Int
    var regions: [Int] = []

    /// From the default and its deltas to the new default and its deltas.
    func apply(_ value: Float, _ deltas: ArraySlice<Float>) -> [Float] {
        var out = [Float](repeating: 0, count: count &+ 1)
        out[0] = value
        for (d, p) in zip(deltas, parts) where d != 0 { for x in p { out[x.region &+ 1] += d * x.scale } }
        return out
    }
    /// Whether deltas stay what they are.
    var isSame: Bool { count == parts.count && parts.indices.allSatisfy { parts[$0].count == 1 && parts[$0][0].scale == 1 && parts[$0][0].region == $0 } }
}

/// Adds up steps, and rounds where they lead rather than the steps, so that errors don't grow along an outline.
struct StepRounder {
    private var exact: [Float] = [], whole: [Float] = []
    mutating func reset(_ count: Int) {
        exact.removeAll(keepingCapacity: true); whole.removeAll(keepingCapacity: true)
        for _ in 0..<count { exact.append(0); whole.append(0) }
    }
    /// Starts again, or from where `o` was, with some of the directions.
    mutating func restart(_ r: Range<Int>, as o: StepRounder? = nil) { for i in r { exact[i] = o?.exact[i] ?? 0; whole[i] = o?.whole[i] ?? 0 } }
    /// Takes a step of `v` in the direction `i`, and returns how much that is in whole numbers.
    @inline(__always)
    mutating func round(_ i: Int, _ v: Float) -> Float {
        let e = exact[i] + v, w = (e + 0.5).rounded(.down), step = w - whole[i]
        exact[i] = e; whole[i] = w
        return step
    }
}

struct CharstringRewriter: ~Copyable {
    private enum Kind: UInt8 { case number, vector, op, mask, call, end, dead }
    /// `value` is a number in 16.16, the place of a vector, an operator, or where a mask is. What a subroutine does
    /// follows its `call`, up to an `end`.
    private struct Item: BitwiseCopyable { var kind: Kind; var value: Int32; var extra: Int32 = 0 }
    /// Marks a number that isn't known before the glyph is drawn.
    private static let computed = Int32.min
    private typealias Place = Int32

    let isCFF2: Bool
    let globals: CFFIndex
    let keepsHints: Bool
    /// Whether values can change, which then have to be rounded.
    let moves: Bool
    let plans: [BlendPlan]
    /// All charstrings and the subroutines they call. A call is a link without bytes.
    private(set) var graph = TableGraph()
    /// Whether a piece finishes the glyph, by number.
    private(set) var ends: [Bool] = []

    private var items: [Item] = []
    /// Defaults, each followed by its deltas. All in a glyph have as many as there are regions.
    private var vectors: [Float] = []
    private var stack: [Place] = [], run: [Item] = []
    /// Values, if the glyph is only copied.
    private var numbers = InlineArray<516, Int32>(repeating: 0), held = 0
    private let copies: Bool
    private var locals = CFFIndex()
    private var plan = 0, stems = 0, isFirst = true, isDone = false, isBroken = false, hasArithmetic = false, budget = 0
    /// For x, y, and for what is neither; each has the default and all regions.
    private var steps = StepRounder()
    /// How long the vectors are.
    private var width = 1
    /// Codes of the letter and accent that the last glyph was made of.
    private(set) var accent: (Int, Int)?

    init(isCFF2: Bool, globals: CFFIndex, keepsHints: Bool, moves: Bool, plans: [BlendPlan]) {
        self.isCFF2 = isCFF2; self.globals = globals; self.keepsHints = keepsHints; self.moves = moves; self.plans = plans
        copies = keepsHints && !moves && (!isCFF2 || plans.contains { $0.count > 0 } && plans.allSatisfy { $0.isSame })
    }

    /// Reads and rewrites one glyph.
    mutating func add(_ b: borrowing FontBytes, _ code: Range<Int>, locals: CFFIndex, plan: Int) -> TableGraph.ID {
        self.locals = locals
        if copies, let id = copy(b, code, plan) { return id }
        expand(b, code, plan, dropsHints: !keepsHints)
        // Numbers that are computed can't be taken out. No font in use has them in hints.
        if hasArithmetic, !keepsHints { expand(b, code, plan, dropsHints: false) }
        if isBroken { items.removeAll(keepingCapacity: true); accent = nil; isDone = false }
        if !isCFF2, !isDone { items.append(Item(kind: .op, value: 14)) }
        var at = 0
        return write(b, &at)
    }
    mutating func addEmpty() -> TableGraph.ID {
        let d = graph.begin()
        if !isCFF2 { graph.put8(14) }
        return note(d, ends: true)
    }

    private mutating func expand(_ b: borrowing FontBytes, _ code: Range<Int>, _ plan: Int, dropsHints: Bool) {
        items.removeAll(keepingCapacity: true); vectors.removeAll(keepingCapacity: true); stack.removeAll(keepingCapacity: true); self.plan = plan
        stems = 0; isFirst = true; isDone = false; isBroken = false; hasArithmetic = false; accent = nil; budget = 400_000
        open()
        run(b, code, 0, dropsHints)
    }
    private mutating func open() {
        width = plan < plans.count ? plans[plan].count &+ 1 : 1
        steps.reset(3 &* width); vectors.removeAll(keepingCapacity: true)
    }

    // MARK: - Copying

    /// Copies a glyph as it is, apart from the numbers of subroutines. `nil` if that isn't possible.
    private mutating func copy(_ b: borrowing FontBytes, _ code: Range<Int>, _ plan: Int) -> TableGraph.ID? {
        self.plan = plan; held = 0
        stems = 0; isFirst = true; isDone = false; isBroken = false; accent = nil; budget = 400_000
        let id = copyPiece(b, code, 0)
        if !isBroken { return id }
        accent = nil; isDone = false
        return nil
    }

    @inline(__always) private mutating func hold(_ v: Int32) {
        guard held < numbers.count else { isBroken = true; return }
        numbers[held] = v; held &+= 1
    }

    private mutating func copyPiece(_ b: borrowing FontBytes, _ code: Range<Int>, _ depth: Int) -> TableGraph.ID {
        let d = graph.begin()
        var p = code.lowerBound, from = p, last = -1, count = 0
        let end = code.upperBound
        func pop() -> Int? { if held == 0 { return nil }; held &-= 1; let v = numbers[held]; return v == Self.computed ? nil : Int(v &>> 16) }
        loop: while p < end, !isDone {
            let start = p, v = b.u8(p)
            budget &-= 1
            p &+= 1
            if v >= 32 || v == 28 {
                last = start
                switch v {
                case 28: hold(Int32(b.i16(p)) &<< 16); p &+= 2
                case 32...246: hold(Int32(v &- 139) &<< 16)
                case 247...250: hold(Int32((v &- 247) &* 256 &+ b.u8(p) &+ 108) &<< 16); p &+= 1
                case 251...254: hold(Int32(-(v &- 251) &* 256 &- b.u8(p) &- 108) &<< 16); p &+= 1
                default: hold(Int32(truncatingIfNeeded: b.i32(p))); p &+= 4
                }
                continue
            }
            count = held
            switch v {
            case 10, 29:
                let list = v == 10 ? locals : globals
                guard let i = pop(), last >= 0, depth < 10, budget > 0, let code = list.range(b, i &+ list.bias) else { isBroken = true; break loop }
                graph.copy(b, from..<last)
                let child = copyPiece(b, code, depth &+ 1)
                if isBroken { break loop }
                if graph.size(of: child) > 0 || graph.linkCount(of: child) > 0 { graph.link(child, at: graph.written, width: 0) }
                from = p
            case 11: p = start; break loop
            case 14 where !isCFF2:
                if count >= 4, numbers[count &- 1] != Self.computed, numbers[count &- 2] != Self.computed { accent = (Int(numbers[count &- 2] &>> 16), Int(numbers[count &- 1] &>> 16)) }
                isDone = true
            case 1, 3, 18, 23, 19, 20:
                // The very first operator may have the glyph's width in front.
                stems &+= (count &- (!isCFF2 && isFirst ? count & 1 : 0)) / 2
                isFirst = false; held = 0
                if v == 19 || v == 20 { p &+= (stems &+ 7) / 8 }
            case 15 where isCFF2:
                guard let n = pop(), n >= 0, n < plans.count else { isBroken = true; break loop }
                plan = n
            case 16 where isCFF2:
                guard let n = pop(), n >= 0, plan < plans.count, held >= n &* (plans[plan].parts.count &+ 1) else { isBroken = true; break loop }
                held &-= n &* plans[plan].parts.count
            case 12:
                let w = b.u8(p); p &+= 1
                if (34...37).contains(w) { held = 0; isFirst = false; break }
                let (takes, gives) = Self.effect(w)
                guard !isCFF2, count >= takes else { isBroken = true; break loop }
                held &-= takes
                for _ in 0..<gives { hold(Self.computed) }
            default: held = 0; isFirst = false
            }
            last = -1
        }
        if p > end || budget < 0 { isBroken = true }
        if !isBroken { graph.copy(b, from..<p) }
        if depth == 0, !isCFF2, !isDone { graph.put8(14); isDone = true }
        return note(d, ends: isDone)
    }

    // MARK: - Reading

    private subscript(p: Place) -> Item {
        get { items[Int(p)] }
        _modify { yield &items[Int(p)] }
    }
    private func value(_ p: Place) -> Float {
        let i = self[p]
        return i.kind == .vector ? vectors[Int(i.value)] : Float(i.value) / 65536
    }
    private mutating func push(_ fixed: Int) {
        stack.append(Int32(items.count))
        items.append(Item(kind: .number, value: Int32(truncatingIfNeeded: fixed), extra: Int32(stack.count)))
    }
    private mutating func popWhole() -> Int {
        guard let p = stack.popLast() else { isBroken = true; return 0 }
        if self[p].kind == .op { isBroken = true; return 0 }
        let v = Int(value(p))
        self[p].kind = .dead
        return v
    }

    private mutating func run(_ b: borrowing FontBytes, _ code: Range<Int>, _ depth: Int, _ dropsHints: Bool) {
        var p = code.lowerBound
        let end = code.upperBound
        while p < end, !isDone, !isBroken {
            budget &-= 1
            if budget < 0 { isBroken = true; return }
            let v = b.u8(p); p &+= 1
            switch v {
            case 28: push(b.i16(p) &<< 16); p &+= 2
            case 32...246: push((v &- 139) &<< 16)
            case 247...250: push(((v &- 247) &* 256 &+ b.u8(p) &+ 108) &<< 16); p &+= 1
            case 251...254: push((-(v &- 251) &* 256 &- b.u8(p) &- 108) &<< 16); p &+= 1
            case 255: push(b.i32(p)); p &+= 4
            case 10, 29:
                let list = v == 10 ? locals : globals, i = popWhole() &+ list.bias
                guard !isBroken, depth < 10, let code = list.range(b, i) else { isBroken = true; return }
                items.append(Item(kind: .call, value: 0))
                run(b, code, depth &+ 1, dropsHints)
                items.append(Item(kind: .end, value: 0))
            case 11: return
            case 14 where !isCFF2:
                if stack.count >= 4 {
                    let n = stack.count
                    if self[stack[n &- 1]].kind == .number, self[stack[n &- 2]].kind == .number { accent = (Int(value(stack[n &- 2])), Int(value(stack[n &- 1]))) }
                }
                items.append(Item(kind: .op, value: 14))
                isDone = true
            case 1, 3, 18, 23:
                stem(v, dropsHints)
            case 19, 20:
                // Numbers in front of a mask are vertical stems.
                if !stack.isEmpty { stem(-1, dropsHints) }
                let n = (stems &+ 7) / 8
                guard p &+ n <= end else { isBroken = true; return }
                if !dropsHints { items.append(Item(kind: .op, value: Int32(v))); items.append(Item(kind: .mask, value: Int32(p), extra: Int32(n))) }
                p &+= n; stack.removeAll(keepingCapacity: true); isFirst = false
            case 15 where isCFF2:
                plan = popWhole()
                // It has to come before anything that it matters for.
                guard plan >= 0, plan < plans.count, vectors.isEmpty else { isBroken = true; return }
                open()
                if plans.contains(where: { $0.count > 0 }) { items.append(Item(kind: .number, value: Int32(plan) &<< 16)); items.append(Item(kind: .op, value: 15)) }
            case 16 where isCFF2: if moves || dropsHints { blend() } else { keepBlend() }
            case 12:
                let w = b.u8(p); p &+= 1
                if (34...37).contains(w) { path(1200 &+ w); continue }
                if isCFF2 { stack.removeAll(); continue }
                hasArithmetic = true
                compute(w)
            default: path(v)
            }
        }
    }

    private mutating func stem(_ op: Int, _ dropsHints: Bool) {
        // The very first operator may have the glyph's width in front.
        let extra = !isCFF2 && isFirst && stack.count & 1 != 0 ? 1 : 0
        isFirst = false
        stems &+= (stack.count &- extra) / 2
        if dropsHints { for p in stack[extra...] { if self[p].kind == .op { hasArithmetic = true } else { self[p].kind = .dead } } } else {
            if moves { steps.restart(2 &* width..<3 &* width); for p in stack { settle(p, 2) } }
            if op >= 0 { items.append(Item(kind: .op, value: Int32(op))) }
        }
        stack.removeAll(keepingCapacity: true)
    }

    private mutating func blend() {
        let n = popWhole()
        guard plan < plans.count, !isBroken else { isBroken = true; return }
        let k = plans[plan].parts.count, first = stack.count &- n &* (k &+ 1)
        guard n >= 0, first >= 0 else { isBroken = true; return }
        for i in 0..<n {
            let p = stack[first &+ i], at = vectors.count
            vectors.append(value(p))
            for _ in 1..<max(1, width) { vectors.append(0) }
            for j in 0..<k {
                let d = value(stack[first &+ n &+ i &* k &+ j])
                if d == 0 { continue }
                for q in plans[plan].parts[j].indices { let x = plans[plan].parts[j][q]; vectors[at &+ x.region &+ 1] += d * x.scale }
            }
            self[p].kind = .vector; self[p].value = Int32(at)
        }
        for p in stack[(first &+ n)...] { self[p].kind = .dead }
        stack.removeLast(n &* k)
    }

    /// Leaves everything as it is; only the values stay on the stack.
    private mutating func keepBlend() {
        guard let last = stack.popLast(), plan < plans.count else { isBroken = true; return }
        let n = Int(value(last)), k = plans[plan].parts.count
        guard n >= 0, stack.count >= n &* (k &+ 1) else { isBroken = true; return }
        stack.removeLast(n &* k)
        items.append(Item(kind: .op, value: 16))
    }

    /// Gives an operand its rounded value.
    private mutating func settle(_ p: Place, _ direction: Int) {
        let i = self[p]
        if i.kind == .op { return }
        let isVector = i.kind == .vector, at = isVector ? Int(i.value) : vectors.count
        let first = steps.round(direction &* width, isVector ? vectors[at] : Float(i.value) / 65536)
        var varies = false
        for k in 1..<max(1, width) {
            let step = steps.round(direction &* width &+ k, isVector ? vectors[at &+ k] : 0)
            if step != 0, !isVector, !varies { vectors.append(first); for _ in 1..<width { vectors.append(0) } }
            if step != 0 { varies = true }
            if isVector || varies { vectors[at &+ k] = step }
        }
        if varies { vectors[at] = first; self[p].kind = .vector; self[p].value = Int32(at) } else {
            self[p].kind = .number; self[p].value = Int32(clamping: Int(first) &* 65536)
        }
    }

    private mutating func path(_ op: Int) {
        if moves, plan < plans.count {
            let n = stack.count, mayReturn = op == 1234 || op >= 1236, start = mayReturn ? steps : nil
            for i in 0..<n {
                let p = stack[i]
                let kind = direction(op, i, n)
                if kind == 2 { steps.restart(2 &* width..<3 &* width) }
                settle(p, kind)
            }
            // Some flexes end on the line on which they start.
            if op == 1234 || op == 1236 { steps.restart(width..<2 &* width, as: start) }
            if op == 1237 { steps.restart(flexEndsInX ? width..<2 &* width : 0..<width, as: start) }
        }
        items.append(Item(kind: .op, value: Int32(op)))
        stack.removeAll(keepingCapacity: true)
        isFirst = false
    }
    private var flexEndsInX: Bool {
        var dx: Float = 0, dy: Float = 0
        for i in 0..<min(10, stack.count) { if i & 1 == 0 { dx += value(stack[i]) } else { dy += value(stack[i]) } }
        return dx.magnitude > dy.magnitude
    }

    /// Whether an operand is a step in x (0), in y (1) or something else (2).
    private func direction(_ op: Int, _ i: Int, _ n: Int) -> Int {
        switch op {
        case 22: return 0
        case 4: return 1
        case 6: return i & 1
        case 7: return 1 &- i & 1
        case 26: // vvcurveto
            if n & 1 != 0 { return i == 0 ? 0 : (i &- 1) & 3 == 1 ? 0 : 1 }
            return i & 3 == 1 ? 0 : 1
        case 27: // hhcurveto
            if n & 1 != 0 { return i == 0 ? 1 : (i &- 1) & 3 == 2 ? 1 : 0 }
            return i & 3 == 2 ? 1 : 0
        case 30, 31:
            let isHorizontal = (op == 31) == ((i / 4) & 1 == 0)
            // The last curve may have one more, which follows from the curve before it.
            if n & 3 != 0, i == n &- 1 { return isHorizontal ? 1 : 0 }
            switch i & 3 {
            case 0: return isHorizontal ? 0 : 1
            case 1: return 0
            case 2: return 1
            default: return isHorizontal ? 1 : 0
            }
        case 1234: return i == 2 ? 1 : 0
        case 1235: return i == 12 ? 2 : i & 1
        case 1236: return i == 1 || i == 3 || i == 7 ? 1 : 0
        case 1237: return i == 10 ? (flexEndsInX ? 0 : 1) : i & 1
        default: return i & 1
        }
    }

    /// Arithmetic is kept as it is; only the depth of the stack matters.
    private mutating func compute(_ op: Int) {
        let (takes, gives) = Self.effect(op)
        guard stack.count >= takes else { isBroken = true; return }
        stack.removeLast(takes)
        let at = Int32(items.count)
        items.append(Item(kind: .op, value: Int32(1200 &+ op)))
        for _ in 0..<gives { stack.append(at) }
    }
    /// How many numbers an operator takes from the stack and leaves there.
    private static func effect(_ op: Int) -> (takes: Int, gives: Int) {
        switch op {
        case 3, 4, 10, 11, 12, 15, 24: return (2, 1)
        case 5, 9, 14, 21, 26: return (1, 1)
        case 18: return (1, 0)
        case 20: return (2, 0)
        case 22: return (4, 1)
        case 23: return (0, 1)
        case 27: return (1, 2)
        case 28: return (2, 2)
        case 29: return (1, 1)
        case 30: return (2, 0)
        default: return (0, 0)
        }
    }

    // MARK: - Writing

    private mutating func note(_ d: TableGraph.Piece, ends e: Bool) -> TableGraph.ID {
        let id = graph.end(d)
        while ends.count <= Int(id) { ends.append(false) }
        ends[Int(id)] = e
        return id
    }


    private func isVarying(_ i: Item) -> Bool {
        guard i.kind == .vector else { return false }
        for k in 1..<max(1, width) where vectors[Int(i.value) &+ k] != 0 { return true }
        return false
    }

    /// Writes from item `i` to the end of the subroutine that it is in.
    private mutating func write(_ b: borrowing FontBytes, _ i: inout Int) -> TableGraph.ID {
        let d = graph.begin()
        var ending = false
        items: while i < items.count {
            let item = items[i]
            i &+= 1
            switch item.kind {
            case .dead: break
            case .end: break items
            case .number: CFFWriter.fixed(Int(item.value), &graph)
            case .vector:
                // Neighbours share one `blend`, as long as the stack has room. 
                run.removeAll(keepingCapacity: true)
                run.append(item)
                var varies = isVarying(item)
                while i < items.count, Int(item.extra) &+ (run.count &+ 1) &* width < 500 {
                    if items[i].kind == .dead { i &+= 1; continue }
                    if isVarying(items[i]) { run.append(items[i]); varies = true; i &+= 1; continue }
                    // Zeros for a value or two in between cost no more than a new `blend`.
                    var gap = 0, q = i
                    while q < items.count, items[q].kind == .dead || (items[q].kind == .number || items[q].kind == .vector) && !isVarying(items[q]) && (gap &+ 1) &* (width &- 1) <= 2 {
                        if items[q].kind != .dead { gap &+= 1 }
                        q &+= 1
                    }
                    guard gap > 0, q < items.count, isVarying(items[q]) else { break }
                    for k in i..<q where items[k].kind != .dead { run.append(items[k]) }
                    i = q
                }
                func fixed(_ v: Float) -> Int { Int((v * 65536).rounded()) }
                for v in run { CFFWriter.fixed(v.kind == .vector ? fixed(vectors[Int(v.value)]) : Int(v.value), &graph) }
                if !varies { break }
                for v in run { for k in 1..<width { CFFWriter.fixed(v.kind == .vector ? fixed(vectors[Int(v.value) &+ k]) : 0, &graph) } }
                CFFWriter.fixed(run.count &<< 16, &graph); graph.put8(16)
            case .op:
                if item.value >= 1200 { graph.put8(12); graph.put8(Int(item.value) &- 1200) } else { graph.put8(Int(item.value)) }
                ending = item.value == 14
            case .mask: graph.copy(b, Int(item.value)..<Int(item.value &+ item.extra))
            case .call:
                let child = write(b, &i)
                ending = ends[Int(child)]
                if graph.size(of: child) > 0 || graph.linkCount(of: child) > 0 { graph.link(child, at: graph.written, width: 0) }
            }
        }
        return note(d, ends: ending)
    }
}

/// Decides which pieces are subroutines, and puts everything together.
struct SubroutineLayout {
    /// Global subroutines, those of each font DICT, and glyphs.
    var globals = ByteStrings(), locals: [ByteStrings], glyphs = ByteStrings()

    init(_ w: borrowing CharstringRewriter, roots: [TableGraph.ID], fonts: [Int], fontCount: Int, shares: Bool) {
        let n = w.ends.count
        locals = Array(repeating: ByteStrings(), count: fontCount)
        // How often each piece would be written if it weren't a subroutine, from callers to called. Callers come later.
        var uses = [Int](repeating: 0, count: n), scope = [Int](repeating: -2, count: n), size = uses, isKept = [Bool](repeating: false, count: n)
        for i in 0..<n { size[i] = w.graph.size(of: Int32(i)) &+ w.graph.linkCount(of: Int32(i)) &* 3 }
        func join(_ i: Int, _ font: Int) { scope[i] = scope[i] == -2 || scope[i] == font ? font : -1 }
        var asRoot = [Int](repeating: 0, count: n), rootScope = scope
        for (r, f) in zip(roots, fonts) { asRoot[Int(r)] &+= 1; rootScope[Int(r)] = rootScope[Int(r)] == -2 || rootScope[Int(r)] == f ? f : -1 }
        for i in (0..<n).reversed() {
            isKept[i] = shares && uses[i] > 1 && (uses[i] &- 1) &* size[i] > uses[i] &* 3 &+ 3
            let times = (isKept[i] ? 1 : uses[i]) &+ asRoot[i]
            if rootScope[i] != -2 { join(i, rootScope[i]) }
            for k in 0..<w.graph.linkCount(of: Int32(i)) { let l = w.graph.link(k, of: Int32(i)); uses[Int(l.target)] &+= times; join(Int(l.target), scope[i]) }
        }
        // The most used get the shortest numbers.
        var number = [Int](repeating: 0, count: n), lists: [[Int]] = []
        for font in -1..<fontCount {
            var list = (0..<n).filter { isKept[$0] && scope[$0] == font }.sorted { uses[$0] != uses[$1] ? uses[$0] > uses[$1] : $0 < $1 }
            for i in list.dropFirst(65535) { isKept[i] = false }
            list = Array(list.prefix(65535))
            let bias = Self.bias(list.count)
            let places = list.indices.sorted { ($0 &- bias).magnitude != ($1 &- bias).magnitude ? ($0 &- bias).magnitude < ($1 &- bias).magnitude : $0 < $1 }
            var order = [Int](repeating: 0, count: list.count)
            for (i, p) in zip(list, places) { order[p] = i; number[i] = p &- bias }
            lists.append(order)
        }
        // How long each will be at most, with what is written in place of calls.
        for i in 0..<n { for k in 0..<w.graph.linkCount(of: Int32(i)) { let t = Int(w.graph.link(k, of: Int32(i)).target); size[i] &+= isKept[t] ? 3 : size[t] } }
        func write(_ i: Int, _ d: inout [UInt8]) {
            let own = w.graph.range(of: Int32(i))
            var at = own.lowerBound
            func copy(_ end: Int) { if at < end { d.append(w.graph.content.extracting(at..<end).bytes); at = end } }
            for k in 0..<w.graph.linkCount(of: Int32(i)) {
                let l = w.graph.link(k, of: Int32(i)), t = Int(l.target)
                copy(own.lowerBound &+ Int(l.at))
                if isKept[t] { CFFWriter.fixed(number[t] &<< 16, &d); d.put8(scope[t] == -1 ? 29 : 10) } else { write(t, &d) }
            }
            copy(own.upperBound)
        }
        func bodies(_ list: [Int]) -> ByteStrings {
            var d = ByteStrings()
            d.ends.reserveCapacity(list.count); d.bytes.reserveCapacity(list.reduce(0) { $0 &+ size[$1] &+ 1 })
            for i in list { write(i, &d.bytes); if !w.isCFF2, !w.ends[i] { d.bytes.put8(11) }; d.end() }
            return d
        }
        globals = bodies(lists[0])
        for f in 0..<fontCount { locals[f] = bodies(lists[f &+ 1]) }
        glyphs.ends.reserveCapacity(roots.count); glyphs.bytes.reserveCapacity(roots.reduce(0) { $0 &+ size[Int($1)] })
        for r in roots { write(Int(r), &glyphs.bytes); glyphs.end() }
    }
    static func bias(_ n: Int) -> Int { n < 1240 ? 107 : n < 33900 ? 1131 : 32768 }
}
