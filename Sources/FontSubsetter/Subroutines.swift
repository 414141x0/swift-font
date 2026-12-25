// FontSubsetter/Subroutines.swift
// Finds what charstrings have in common, and writes it once.

import FontCore
import FontParser

/// Charstrings that call shared parts. Half of these are for all fonts in the file and half for one, since only a few hundred of each kind have
/// short numbers.
package struct Subroutines {
    package private(set) var glyphs: [[UInt8]] = []
    package private(set) var global: [[UInt8]] = [], local: [[UInt8]] = []

    /// Type 2 charstrings that call nothing yet, and how many stems each has. `isCFF2` if they have no ends.
    package init(_ codes: [[UInt8]], stems: [Int], isCFF2: Bool) {
        // More at once would need much memory. What is far apart has less in common anyway.
        var first = 0, all: [SharedCode] = []
        while first < codes.count {
            var last = first, size = 0
            while last < codes.count, last == first || size &+ codes[last].count < 12_000_000 { size &+= codes[last].count; last &+= 1 }
            all.append(SharedCode(codes[first..<last], stems[first..<last], isCFF2: isCFF2))
            first = last
        }
        // The parts that are called most get the shortest numbers.
        var order = all.indices.flatMap { a in all[a].parts.indices.compactMap { all[a].parts[$0].uses > 0 ? (code: a, part: $0) : nil } }
        order.sort { (-all[$0.code].parts[$0.part].uses, $0.code, $0.part) < (-all[$1.code].parts[$1.part].uses, $1.code, $1.part) }
        // What doesn't fit is written where it is called.
        let count = min(order.count, 2 &* 65_000), half = (count &+ 1) / 2
        func numbers(_ n: Int) -> [Int] {
            let bias = n < 1240 ? 107 : n < 33900 ? 1131 : 32768
            func size(_ i: Int) -> Int { let v = abs(i &- bias); return v <= 107 ? 1 : v <= 1131 ? 2 : 3 }
            return (0..<n).sorted { (size($0), $0) < (size($1), $1) }.map { $0 &- bias }
        }
        let globals = numbers(half), locals = numbers(count &- half)
        var calls = all.map { [[UInt8]](repeating: [], count: $0.parts.count) }
        for (i, o) in order.prefix(count).enumerated() {
            var d = Draft()
            CFFWriter.number(i & 1 == 0 ? globals[i / 2] : locals[i / 2], &d)
            d.u8(i & 1 == 0 ? 29 : 10)
            calls[o.code][o.part] = d.bytes
        }
        global = Array(repeating: [], count: half); local = Array(repeating: [], count: count &- half)
        let bias = (half &- (globals.max() ?? 0) &- 1, count &- half &- (locals.max() ?? 0) &- 1)
        for (i, o) in order.prefix(count).enumerated() {
            var bytes = all[o.code].bytes(all[o.code].contents[o.part], calls[o.code])
            if !isCFF2, !all[o.code].endsGlyph(o.part) { bytes.append(11) }
            if i & 1 == 0 { global[globals[i / 2] &+ bias.0] = bytes } else { local[locals[i / 2] &+ bias.1] = bytes }
        }
        glyphs.reserveCapacity(codes.count)
        for (a, c) in all.enumerated() { for g in c.glyphs { glyphs.append(c.bytes(g, calls[a])) } }
    }
}

/// A part of several charstrings that is there more than once.
private struct SharedPart {
    /// In words of the text.
    var start: Int32, length: Int32
    /// The longest other one that this begins with, or -1.
    var parent: Int32
    var uses: Int32
    /// How many bytes it has.
    var size: Int32
}

/// Charstrings as words, and the best way to share what they have in common. A word is a number or an operator.
private struct SharedCode {
    /// Words from `start` to `end`, or a call.
    struct Piece { var start: Int32, end: Int32, call: Int32 }

    private let text: [UInt8]
    /// Where each word begins in `text`.
    private var places: [Int32] = [0]
    private var ranges: [Range<Int>] = []
    private(set) var parts: [SharedPart] = []
    /// The longest part that begins at each word, or -1.
    private var longest: [Int32] = []
    private(set) var glyphs: [[Piece]] = [], contents: [[Piece]] = []
    private let isCFF2: Bool

    init(_ codes: ArraySlice<[UInt8]>, _ stems: ArraySlice<Int>, isCFF2: Bool) {
        self.isCFF2 = isCFF2
        // Every glyph is followed by a word that nothing else has, so that no part goes on into the next one.
        var text: [UInt8] = [], ids: [UInt64: Int32] = [:], masks: [[UInt8]: Int32] = [:], words: [Int32] = [], known: Int32 = 0
        text.reserveCapacity(codes.reduce(0) { $0 &+ $1.count })
        for (code, stems) in zip(codes, stems) {
            let first = words.count
            var i = 0
            while i < code.count {
                let c = code[i]
                var size = 1
                switch c {
                case 28: size = 3
                case 12, 247...254: size = 2
                case 255: size = 5
                case 19, 20: size = 1 &+ (stems &+ 7) / 8
                default: break
                }
                size = min(size, code.count &- i)
                var id: Int32?
                if size < 8 {
                    var key = UInt64(size)
                    for k in 0..<size { key = key &<< 8 | UInt64(code[i &+ k]) }
                    id = ids[key]
                    if id == nil { known &+= 1; ids[key] = known; id = known }
                } else {
                    let key = Array(code[i..<i &+ size])
                    id = masks[key]
                    if id == nil { known &+= 1; masks[key] = known; id = known }
                }
                words.append(id!)
                i &+= size
                places.append(Int32(truncatingIfNeeded: text.count &+ i))
            }
            text += code
            ranges.append(first..<words.count)
            words.append(-1); places.append(places.last!)
        }
        self.text = text
        for i in words.indices where words[i] < 0 { known &+= 1; words[i] = known }
        words.append(0); places.append(places.last!)

        findParts(SuffixOrder(words, most: Int(known)))
        choose()
    }

    private func size(_ start: Int32, _ length: Int32) -> Int32 { places[Int(start &+ length)] &- places[Int(start)] }

    /// Every part that is worth it if all its places call it.
    private mutating func findParts(_ order: SuffixOrder) {
        let n = order.starts.count
        var open: [(length: Int32, left: Int32, id: Int32)] = [(0, 0, 0)]
        // All that are there twice by what they begin with, also those that are too short, and which ones are kept.
        var parents: [Int32] = [-1], numbers: [Int32] = [-1], leaves = [Int32](repeating: 0, count: n)
        for b in 1...n {
            let length = b < n ? order.common[b] : 0
            var left = Int32(truncatingIfNeeded: b &- 1)
            if length <= open.last!.length { leaves[b &- 1] = open.last!.id }
            while let top = open.last, top.length > length {
                open.removeLast()
                left = top.left
                parents[Int(top.id)] = open.last!.length >= length ? open.last!.id : Int32(truncatingIfNeeded: parents.count)
                let start = order.starts[Int(left)], size = size(start, top.length), uses = Int32(truncatingIfNeeded: b) &- left
                if uses &* (size &- 2) > size &+ (isCFF2 ? 2 : 3) {
                    numbers[Int(top.id)] = Int32(truncatingIfNeeded: parts.count)
                    parts.append(SharedPart(start: start, length: top.length, parent: top.id, uses: uses, size: size))
                }
            }
            if open.last!.length < length {
                let id = Int32(truncatingIfNeeded: parents.count)
                parents.append(0); numbers.append(-1)
                open.append((length, left, id))
                if left == Int32(truncatingIfNeeded: b &- 1) { leaves[b &- 1] = id }
            }
        }
        // Short ones come first, so that what is inside others is done before them.
        parts.sort { ($0.length, $0.start) < ($1.length, $1.start) }
        for i in parts.indices { numbers[Int(parts[i].parent)] = Int32(truncatingIfNeeded: i) }
        func nearest(_ i: Int32) -> Int32 { var i = i; while i > 0, numbers[Int(i)] < 0 { i = parents[Int(i)] }; return i > 0 ? numbers[Int(i)] : -1 }
        for i in parts.indices { parts[i].parent = nearest(parents[Int(parts[i].parent)]) }
        longest = [Int32](repeating: -1, count: n)
        for i in 0..<n { longest[Int(order.starts[i])] = nearest(leaves[i]) }
    }

    /// What the search looks at for every word, close together. `gain` is how many bytes a call saves.
    private struct Choice: BitwiseCopyable { var gain: Float, length: Int32, parent: Int32, depth: Int32 = 1 }

    /// Finds the calls that save the most bytes, for each word the one that begins there or -1. Not all of it can be a call of itself.
    @inline(__always) private static func search(_ first: Int, _ count: Int, isPart: Bool, _ longest: Span<Int32>, _ choices: Span<Choice>, _ best: inout MutableSpan<Float>, _ call: inout MutableSpan<Int32>) {
        best[count] = 0
        var i = count, most: Float = 0
        while i > 0 {
            i &-= 1
            var which: Int32 = -1, c = longest[first &+ i]
            while c >= 0 {
                let p = choices[Int(c)], next = i &+ Int(p.length)
                // Parts don't go on into the next glyph, but one part can begin with another one and end after it.
                if !isPart || (next < count || next == count && i > 0) && p.depth < 9 { let v = p.gain + best[next]; if v > most { most = v; which = c } }
                c = p.parent
            }
            best[i] = most; call[i] = which
        }
    }

    /// Finds what every part calls. Most parts are the end of a longer one, and the search for those that end together only has to go on, word by
    /// word, from where the last one began.
    private func open(_ whole: [Float], _ costs: [Float], _ choices: inout [Choice], _ sizes: inout [Float], _ calls: inout [Int32], _ inside: inout [Range<Int>]) {
        /// The words of the longest part, and how many of them from the end are done.
        struct Ending { var text: Int, place: Int, done = 0 }
        struct Step { var most: Float = 0, saved: Float = 0, call: Int32 = 0, depth: Int32 = 0 }
        var endings: [Ending] = [], owner = [Int32](repeating: -1, count: parts.count), room = 0
        for i in parts.indices.reversed() where owner[i] < 0 {
            let first = Int(parts[i].start), count = Int(parts[i].length)
            for k in 0..<count {
                var c = Int(longest[first &+ k])
                while c >= 0, Int(choices[c].length) > count &- k { c = Int(choices[c].parent) }
                if c >= 0, owner[c] < 0, Int(choices[c].length) == count &- k { owner[c] = Int32(truncatingIfNeeded: endings.count) }
            }
            room &+= count
            endings.append(Ending(text: first &+ count, place: room))
            room &+= 1
        }
        var steps = [Step](repeating: Step(), count: room)
        for i in parts.indices {
            let e = endings[Int(owner[i])], count = Int(parts[i].length), from = calls.count
            for k in e.done &+ 1 ... count {
                var s = steps[e.place &- k &+ 1], c = Int(longest[e.text &- k])
                // How far it is to the next call.
                s.call = s.call < 0 ? s.call &- 1 : -1
                while c >= 0 {
                    let p = choices[c], next = k &- Int(p.length)
                    if next > 0, p.depth < 9 {
                        let n = steps[e.place &- next]
                        if p.gain + n.most > s.most { s = Step(most: p.gain + n.most, saved: whole[c] - costs[c] + n.saved, call: Int32(truncatingIfNeeded: c), depth: max(p.depth, n.depth)) }
                    }
                    c = Int(p.parent)
                }
                if k == count {
                    sizes[i] = whole[i] - s.saved; choices[i].depth = s.depth &+ 1
                    var at = k, call = s.call
                    while at > 0 {
                        if call < 0 { at &+= Int(call) } else { calls.append(call); at &-= Int(choices[Int(call)].length) }
                        call = steps[e.place &- at].call
                    }
                    if choices[i].gain >= s.most, s.depth < 8 { s = Step(most: choices[i].gain, saved: whole[i] - costs[i], call: Int32(truncatingIfNeeded: i), depth: s.depth &+ 1) }
                }
                steps[e.place &- k] = s
            }
            endings[Int(owner[i])].done = count; inside[i] = from..<calls.count
        }
    }

    /// The words between calls, and the calls.
    private func pieces(_ first: Int, _ count: Int, _ call: [Int32]) -> [Piece] {
        var out: [Piece] = [], i = 0, start = 0
        while i < count {
            let c = call[i]
            if c < 0 { i &+= 1; if i < count, call[i] < 0 { continue } }
            if c < 0 || i > start { out.append(Piece(start: Int32(truncatingIfNeeded: first &+ start), end: Int32(truncatingIfNeeded: first &+ i), call: -1)); start = i }
            if c >= 0 { out.append(Piece(start: 0, end: 0, call: c)); i &+= Int(parts[Int(c)].length); start = i }
        }
        return out
    }

    private mutating func choose() {
        contents = Array(repeating: [], count: parts.count)
        glyphs = Array(repeating: [], count: ranges.count)
        if parts.isEmpty { for (i, r) in ranges.enumerated() { glyphs[i] = r.isEmpty ? [] : [Piece(start: Int32(r.lowerBound), end: Int32(r.upperBound), call: -1)] }; return }
        let most = max(ranges.map { $0.count }.max() ?? 0, Int(parts.last!.length)), extra: Float = isCFF2 ? 2 : 3
        var best = [Float](repeating: 0, count: most &+ 1), call = [Int32](repeating: -1, count: most &+ 1), callSize: Float = 2, often: Int32 = 0
        var uses = parts.map { $0.uses }, sizes = parts.map { Float($0.size) }, costs = [Float](repeating: 2, count: parts.count)
        /// The calls in each part, one part after the other, and the parts that are still called.
        var calls: [Int32] = [], inside = [Range<Int>](repeating: 0..<0, count: parts.count), alive = Array(parts.indices), histogram = [Int32](repeating: 0, count: 1 &<< 14)

        // At first a part costs what its calls would share of it. In the end it is there or not, and only the call costs. The first guess is too
        // good, and later ones change slowly: otherwise good parts go before they are found out. The numbers are from trying them on many fonts.
        let soft = places.count > 1 &<< 21 ? 10 : 12, rounds = soft &+ 3
        var guess = uses.map { Float($0) * 3 }
        let whole = sizes
        var choices = parts.indices.map { Choice(gain: whole[$0] - 2.5 - (whole[$0] + extra) / guess[$0], length: parts[$0].length, parent: parts[$0].parent) }
        for round in 0..<rounds {
            let isLast = round == rounds &- 1
            if round == 1 { open(whole, costs, &choices, &sizes, &calls, &inside) }
            if round > 1 {
                calls.removeAll(keepingCapacity: true)
                for i in alive {
                    let first = Int(parts[i].start), count = Int(parts[i].length), from = calls.count
                    do {
                        var b = best.mutableSpan, c = call.mutableSpan
                        Self.search(first, count, isPart: true, longest.span, choices.span, &b, &c)
                    }
                    // The real size, without shares.
                    var size: Float = 0, depth: Int32 = 0, k = 0
                    while k < count {
                        let c = Int(call[k])
                        if c < 0 { size += Float(places[first &+ k &+ 1] &- places[first &+ k]); k &+= 1; continue }
                        size += costs[c]; depth = max(depth, choices[c].depth); k &+= Int(choices[c].length)
                        calls.append(Int32(truncatingIfNeeded: c))
                    }
                    sizes[i] = size; inside[i] = from..<calls.count
                    // Readers can't go deeper than ten. Only glyphs call parts of depth 9.
                    choices[i].depth = depth &+ 1
                    if isLast { contents[i] = pieces(first, count, call) }
                }
            }
            for i in alive { uses[i] = 0 }
            for (i, r) in ranges.enumerated() {
                let count = r.count
                do {
                    var b = best.mutableSpan, c = call.mutableSpan
                    Self.search(r.lowerBound, count, isPart: false, longest.span, choices.span, &b, &c)
                }
                var k = 0
                while k < count { let c = Int(call[k]); if c < 0 { k &+= 1 } else { uses[c] &+= 1; k &+= Int(choices[c].length) } }
                if isLast { glyphs[i] = pieces(r.lowerBound, count, call) }
            }
            if round > 0 { for i in alive.reversed() where uses[i] > 0 { for k in inside[i] { uses[Int(calls[k])] &+= 1 } } }
            if isLast { break }
            if round > 0 {
                // What nobody calls isn't looked at any more. Shorter parts come first, so what they begin with is done before them.
                for i in alive { let p = choices[i].parent; if p >= 0, uses[Int(p)] == 0 { choices[i].parent = choices[Int(p)].parent } }
                for i in longest.indices { let p = longest[i]; if p >= 0, uses[Int(p)] == 0 { longest[i] = choices[Int(p)].parent } }
                alive.removeAll { uses[$0] == 0 }
            }
            // Only some hundred calls have two bytes.
            for i in histogram.indices { histogram[i] = 0 }
            for i in alive { histogram[min(Int(uses[i]), histogram.count &- 1)] &+= 1 }
            var k = histogram.count &- 1, more = Int(histogram[k])
            while k > 0, more <= 430 { k &-= 1; more &+= Int(histogram[k]) }
            often = Int32(k); callSize = k > 0 ? 3 : 2
            for i in alive {
                let own = uses[i] > often ? 2 : callSize, u = Float(uses[i])
                costs[i] = own
                if round >= soft { choices[i].gain = u * (sizes[i] - own) > sizes[i] + extra ? whole[i] - own : -.infinity } else {
                    guess[i] = guess[i] * 0.6 + u * 0.4
                    choices[i].gain = whole[i] - own - (sizes[i] + extra) / max(0.2, guess[i])
                }
            }
        }
        for i in parts.indices { parts[i].uses = uses[i] }
    }

    /// Whether a part ends with the operator that ends glyphs.
    func endsGlyph(_ part: Int) -> Bool {
        let p = parts[part], last = places[Int(p.start &+ p.length &- 1)]
        return size(p.start &+ p.length &- 1, 1) == 1 && text[Int(last)] == 14
    }

    /// With numbers for the calls. A part without a number is written out.
    func bytes(_ pieces: [Piece], _ calls: [[UInt8]]) -> [UInt8] {
        var out: [UInt8] = []
        for p in pieces {
            if p.call < 0 { out += text[Int(places[Int(p.start)])..<Int(places[Int(p.end)])] } else {
                let c = calls[Int(p.call)]
                out += c.isEmpty ? bytes(contents[Int(p.call)], calls) : c
            }
        }
        return out
    }
}
