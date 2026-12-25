// FontSubsetter/TableGraph.swift
// Tables made of pieces that point to each other. Equal pieces are stored once, and the order is found at the end, such
// that all offsets fit.

import FontCore
import FontParser

/// A piece of a table that is being written.
package struct Draft: ByteSink, Sendable {
    package struct Link: Equatable, BitwiseCopyable, Sendable { package var at: Int32; package var target: TableGraph.ID; package var width: Int32 }
    package var bytes: [UInt8] = []
    package var links: [Link] = []

    package init() {}
    package init(_ bytes: [UInt8]) { self.bytes = bytes }
    package var count: Int { bytes.count }

    @inline(__always) package mutating func put8(_ v: Int) { bytes.put8(v) }
    @inline(__always) package mutating func u8(_ v: Int) { bytes.put8(v) }
    @inline(__always) package mutating func u16(_ v: Int) { bytes.put16(v) }
    package mutating func u24(_ v: Int) { u8(v &>> 16); u16(v) }
    package mutating func u32(_ v: Int) { bytes.put32(v) }
    package mutating func set16(_ v: Int, at i: Int) { bytes.set16(v, at: i) }
    package mutating func set32(_ v: Int, at i: Int) { bytes.set32(v, at: i) }
    /// An offset from the start of this piece. 0 if there is nothing to point to.
    package mutating func link(_ target: TableGraph.ID?, width: Int = 2) {
        if let target { links.append(Link(at: Int32(bytes.count), target: target, width: Int32(width))) }
        if width == 2 { bytes.put16(0) } else { for _ in 0..<width { bytes.append(0) } }
    }
    package mutating func copy(_ b: borrowing FontBytes, _ r: Range<Int>) { bytes.append(b, r) }
}

/// Pieces that are finished, each different from all others.
// Not private, since other modules destroy it as a part of `TableGraph`.
package struct PieceStore: ~Copyable, Sendable {
    package struct Node: BitwiseCopyable { var start: Int32, count: Int32, firstLink: Int32, linkCount: Int32 }
    var nodes = UniqueArray<Node>(minimumCapacity: 256)
    var bytes = UniqueArray<UInt8>(minimumCapacity: 8192)
    var links = UniqueArray<Draft.Link>(minimumCapacity: 256)
    /// Open addressing; 0 is empty, and others are one more than the piece's number. Hashes are kept to grow quickly.
    private var table = UniqueArray<Int32>(repeating: 0, count: 512)
    private var hashes = UniqueArray<UInt32>(minimumCapacity: 256)

    /// Adds a piece, or finds an equal one.
    mutating func add(_ d: Span<UInt8>, _ l: Span<Draft.Link>) -> Int32 {
        let hash = Self.hash(d.bytes, l)
        var i = Int(hash) & (table.count &- 1)
        while table[i] != 0 {
            let n = Int(table[i] &- 1)
            if hashes[n] == hash, isEqual(nodes[n], d.bytes, l) { return Int32(n) }
            i = (i &+ 1) & (table.count &- 1)
        }
        nodes.append(Node(start: Int32(bytes.count), count: Int32(d.count), firstLink: Int32(links.count), linkCount: Int32(l.count)))
        bytes.append(copying: d)
        if !l.isEmpty { links.append(copying: l) }
        hashes.append(hash)
        table[i] = Int32(nodes.count)
        if nodes.count &* 2 >= table.count { grow() }
        return Int32(nodes.count &- 1)
    }
    private mutating func grow() {
        table = UniqueArray(repeating: 0, count: table.count &* 4)
        for n in hashes.indices {
            var i = Int(hashes[n]) & (table.count &- 1)
            while table[i] != 0 { i = (i &+ 1) & (table.count &- 1) }
            table[i] = Int32(n &+ 1)
        }
    }

    private func isEqual(_ n: Node, _ b: RawSpan, _ l: Span<Draft.Link>) -> Bool {
        guard Int(n.count) == b.byteCount, Int(n.linkCount) == l.count else { return false }
        let a = bytes.span.bytes, start = Int(n.start), count = b.byteCount
        var k = 0
        while k &+ 8 <= count { if a.load(fromByteOffset: start &+ k, as: UInt64.self) != b.load(fromByteOffset: k, as: UInt64.self) { return false }; k &+= 8 }
        while k < count { if a.load(fromByteOffset: start &+ k, as: UInt8.self) != b.load(fromByteOffset: k, as: UInt8.self) { return false }; k &+= 1 }
        for i in l.indices where links[Int(n.firstLink) &+ i] != l[i] { return false }
        return true
    }
    private static func mix(_ h: UInt64, _ v: UInt64) -> UInt64 { let p = (h ^ v).multipliedFullWidth(by: 0x9FB2_1C65_1E98_DF25); return p.high ^ p.low }
    private static func hash(_ raw: RawSpan, _ links: Span<Draft.Link>) -> UInt32 {
        let n = raw.byteCount
        var h = UInt64(truncatingIfNeeded: n) &* 0x9E37_79B9_7F4A_7C15, i = 0
        while i &+ 8 <= n { h = mix(h, raw.load(fromByteOffset: i, as: UInt64.self)); i &+= 8 }
        var rest: UInt64 = 0
        while i < n { rest = rest &<< 8 | UInt64(raw.load(fromByteOffset: i, as: UInt8.self)); i &+= 1 }
        h = mix(h, rest)
        for i in links.indices { h = mix(h, UInt64(truncatingIfNeeded: links[i].target) &<< 24 ^ UInt64(truncatingIfNeeded: links[i].at)) }
        return UInt32(truncatingIfNeeded: h ^ h &>> 32)
    }
}

package struct TableGraph: ~Copyable, ByteSink, Sendable {
    package typealias ID = Int32
    private var store = PieceStore()
    /// Pieces that are being written, one inside the other, and where the last of them starts.
    private var open = UniqueArray<UInt8>(minimumCapacity: 1024), openLinks = UniqueArray<Draft.Link>(minimumCapacity: 64), start = 0

    package init() {}

    var count: Int { store.nodes.count }
    func size(of id: ID) -> Int { Int(store.nodes[Int(id)].count) }
    func linkCount(of id: ID) -> Int { Int(store.nodes[Int(id)].linkCount) }
    func link(_ i: Int, of id: ID) -> Draft.Link { store.links[Int(store.nodes[Int(id)].firstLink) &+ i] }
    var content: Span<UInt8> { store.bytes.span }
    func range(of id: ID) -> Range<Int> { let n = store.nodes[Int(id)]; return Int(n.start)..<Int(n.start &+ n.count) }

    /// Adds a piece, or finds an equal one.
    package mutating func add(_ d: consuming Draft) -> ID { store.add(d.bytes.span, d.links.span) }

    // MARK: - Writing in place

    /// A piece that has been begun. Numbers and offsets go to the last one that hasn't ended yet, so what it points to can be
    /// written in the middle of it, without any storage of its own.
    package struct Piece: BitwiseCopyable, Sendable { fileprivate let start: Int, firstLink: Int, outer: Int }

    package mutating func begin() -> Piece {
        let p = Piece(start: open.count, firstLink: openLinks.count, outer: start)
        start = open.count
        return p
    }
    /// How long the piece is so far.
    package var written: Int { open.count &- start }
    @inline(__always) package mutating func u16(_ v: Int) { open.append(addingCount: 2) { $0.append(UInt8(truncatingIfNeeded: v &>> 8)); $0.append(UInt8(truncatingIfNeeded: v)) } }
    @inline(__always) package mutating func u32(_ v: Int) { u16(v &>> 16); u16(v) }
    package mutating func set16(_ v: Int, at i: Int) { open[start &+ i] = UInt8(truncatingIfNeeded: v &>> 8); open[start &+ i &+ 1] = UInt8(truncatingIfNeeded: v) }
    /// An offset from the start of the piece. 0 if there is nothing to point to.
    @inline(__always) package mutating func link(_ target: ID?, width: Int = 2) {
        if let target { link(target, at: written, width: width) }
        u16(0)
        if width == 4 { u16(0) }
    }
    /// An offset where zeros have been written, or will be.
    @inline(__always) mutating func link(_ target: ID, at: Int, width: Int = 2) { openLinks.append(.init(at: Int32(at), target: target, width: Int32(width))) }
    package mutating func copy(_ b: borrowing FontBytes, _ r: Range<Int>) {
        if r.lowerBound >= 0, r.upperBound <= b.raw.byteCount { open.append(copying: Span(viewing: b.raw.extracting(r))) } else { for i in r { put8(b.u8(i)) } }
    }
    /// Room for `n` more bytes, which `body` writes.
    @inline(__always) package mutating func append(_ n: Int, _ body: (inout OutputSpan<UInt8>) -> Void) { open.append(addingCount: n, initializingWith: body) }
    @inline(__always) package mutating func put8(_ v: Int) { open.append(UInt8(truncatingIfNeeded: v)) }
    package mutating func append(_ list: Span<UInt8>) { open.append(copying: list) }
    /// Gives up the piece.
    package mutating func drop(_ p: Piece) {
        open.removeLast(open.count &- p.start)
        if openLinks.count > p.firstLink { openLinks.removeLast(openLinks.count &- p.firstLink) }
        start = p.outer
    }
    /// Ends the piece, which may turn out to be equal to one there was.
    package mutating func end(_ p: Piece) -> ID {
        let id = store.add(open.span.extracting(droppingFirst: p.start), openLinks.span.extracting(droppingFirst: p.firstLink))
        drop(p)
        return id
    }

    /// A coverage table of `n` sorted glyphs, in whichever form is shorter.
    @inline(__always) mutating func coverage(_ n: Int, _ glyph: (Int) -> Int) -> ID {
        let p = begin()
        var ranges = 0, last = -2
        for i in 0..<n { let g = glyph(i); if g != last &+ 1 { ranges &+= 1 }; last = g }
        if ranges &* 6 < n &* 2 {
            u16(2); u16(ranges)
            var i = 0
            while i < n {
                let first = glyph(i)
                var k = i
                while k &+ 1 < n, glyph(k &+ 1) == first &+ k &+ 1 &- i { k &+= 1 }
                u16(first); u16(first &+ k &- i); u16(i)
                i = k &+ 1
            }
        } else {
            u16(1); u16(n)
            for i in 0..<n { u16(glyph(i)) }
        }
        return end(p)
    }

    /// The classes of `n` sorted glyphs, in whichever form is shorter. Class 0 may be left out.
    @inline(__always) mutating func classes(_ n: Int, _ pair: (Int) -> (glyph: Int, class: Int)) -> ID {
        let p = begin()
        var ranges = 0, first = -1, last = -2, previous = 0
        for i in 0..<n {
            let x = pair(i)
            if x.class == 0 { continue }
            if first < 0 { first = x.glyph }
            if x.glyph != last &+ 1 || x.class != previous { ranges &+= 1 }
            last = x.glyph; previous = x.class
        }
        if ranges &* 6 &+ 4 <= (last &- first &+ 1) &* 2 &+ 6 || ranges == 0 {
            u16(2); u16(ranges)
            var begins = -1
            last = -2; previous = 0
            for i in 0..<n {
                let x = pair(i)
                if x.class == 0 { continue }
                if x.glyph != last &+ 1 || x.class != previous { if begins >= 0 { u16(begins); u16(last); u16(previous) }; begins = x.glyph }
                last = x.glyph; previous = x.class
            }
            if begins >= 0 { u16(begins); u16(last); u16(previous) }
        } else {
            u16(1); u16(first); u16(last &- first &+ 1)
            var next = first
            for i in 0..<n {
                let x = pair(i)
                if x.class == 0 { continue }
                while next < x.glyph { u16(0); next &+= 1 }
                u16(x.class); next &+= 1
            }
        }
        return end(p)
    }

    // MARK: - Finding an order

    /// Adds `root` and puts everything that can be reached from it into a row. `nil` if some offset can't be made to fit.
    ///
    /// Only 32-bit offsets reach far. With `usesSpaces`, what such offsets point to is packed in groups of their own, and
    /// pieces that are too far away for a group are repeated in it.
    package mutating func pack(_ root: consuming Draft, usesSpaces: Bool = true) -> [UInt8]? {
        pack(add(root), usesSpaces: usesSpaces)
    }
    package func pack(_ root: ID, usesSpaces: Bool = true) -> [UInt8]? {
        var packing = Packing(store.nodes.span, store.links.span)
        guard packing.arrange(root, usesSpaces) else { return nil }
        return packing.write(store.bytes.span)
    }

    /// Bytes that can be reached from each of `roots` without 32-bit offsets, each piece counted once.
    package func sizes(_ roots: [ID]) -> [Int] {
        var seen = [Int32](repeating: -1, count: count), stack: [ID] = []
        return roots.indices.map { r in
            var total = 0
            func visit(_ n: ID) { if seen[Int(n)] != r { seen[Int(n)] = Int32(r); stack.append(n) } }
            visit(roots[r])
            while let n = stack.popLast() {
                let node = store.nodes[Int(n)]
                total &+= Int(node.count)
                for i in node.firstLink..<node.firstLink &+ node.linkCount where store.links[Int(i)].width < 4 { visit(store.links[Int(i)].target) }
            }
            return total
        }
    }
}

private struct Packing {
    typealias Node = PieceStore.Node
    var nodes: [Node], links: [Draft.Link]
    var order: [Int32] = []
    // For each piece: how many point to it, how many of these are still missing, how far it is from the start, where it is.
    var parents: [Int32], left: [Int32], distance: [Int32], position: [Int32], seen: [Int32]
    // Which group each piece is in, its copy there, and for what has been placed already, where it is now.
    var member: [Int32], copies: [Int32], done: [Int32]
    var round: Int32 = 0

    init(_ nodes: Span<Node>, _ links: Span<Draft.Link>) {
        self.nodes = [Node](capacity: nodes.count) { for i in nodes.indices { $0.append(nodes[i]) } }; self.links = [Draft.Link](capacity: links.count) { for i in links.indices { $0.append(links[i]) } }
        parents = [Int32](repeating: 0, count: nodes.count)
        left = parents; distance = parents; position = parents; seen = parents; member = parents
        copies = [Int32](repeating: -1, count: nodes.count); done = copies
    }

    private func linkRange(_ n: Int32) -> Range<Int> { let x = nodes[Int(n)]; return Int(x.firstLink)..<Int(x.firstLink &+ x.linkCount) }

    /// Another piece with the same content.
    private mutating func duplicate(_ n: Int32) -> Int32 {
        var node = nodes[Int(n)]
        let first = Int32(links.count)
        for i in linkRange(n) { links.append(links[i]) }
        node.firstLink = first
        nodes.append(node)
        parents.append(0); left.append(0); distance.append(0); position.append(0); seen.append(0)
        member.append(0); copies.append(-1); done.append(-1)
        return Int32(nodes.count &- 1)
    }

    mutating func arrange(_ root: Int32, _ usesSpaces: Bool) -> Bool {
        guard sort([root], usesSpaces) else { return false }
        if !usesSpaces { return true }
        // What 32-bit offsets point to, in the order they are met. Their pieces may hold such offsets too.
        var pending: [Int] = [], i = 0
        var groupNumber: Int32 = 0
        func collect(_ from: Int, _ pending: inout [Int], _ order: [Int32], _ nodes: [Node], _ links: [Draft.Link]) {
            for n in order[from...] { let x = nodes[Int(n)]; for l in Int(x.firstLink)..<Int(x.firstLink &+ x.linkCount) where links[l].width == 4 { pending.append(l) } }
        }
        collect(0, &pending, order, nodes, links)
        while i < pending.count {
            // As many as fit into one group, so that they can share pieces.
            var group: [Int32] = [], members: [Int32] = [], size = 0
            let first = i
            groupNumber &+= 1
            while i < pending.count {
                let target = links[pending[i]].target
                if done[Int(target)] >= 0 || member[Int(target)] == groupNumber && group.contains(target) { i &+= 1; continue }
                let start = members.count
                var more = 0, k = start
                if member[Int(target)] != groupNumber { member[Int(target)] = groupNumber; members.append(target) }
                while k < members.count {
                    more &+= Int(nodes[Int(members[k])].count)
                    for l in linkRange(members[k]) where links[l].width < 4 && member[Int(links[l].target)] != groupNumber { member[Int(links[l].target)] = groupNumber; members.append(links[l].target) }
                    k &+= 1
                }
                if !group.isEmpty, size &+ more > 0xFFFF { members.removeSubrange(start...); break }
                size &+= more
                group.append(target)
                i &+= 1
            }
            // Each group gets copies, since its pieces may be in earlier groups as well.
            for m in members { copies[Int(m)] = duplicate(m) }
            for m in members { for l in linkRange(copies[Int(m)]) where links[l].width < 4 { links[l].target = copies[Int(links[l].target)] } }
            for g in group { done[Int(g)] = copies[Int(g)] }
            for k in first..<i { let t = Int(links[pending[k]].target); if done[t] >= 0 { links[pending[k]].target = done[t] } }
            let start = order.count
            if group.isEmpty { continue }
            guard sort(group.map { copies[Int($0)] }, true) else { return false }
            collect(start, &pending, order, nodes, links)
        }
        return true
    }

    mutating func write(_ bytes: Span<UInt8>) -> [UInt8]? {
        var at = 0
        for n in order { position[Int(n)] = Int32(at); at &+= Int(nodes[Int(n)].count) }
        var out: [UInt8] = []
        out.reserveCapacity(at)
        for n in order {
            let base = out.count, node = nodes[Int(n)]
            out.append(bytes.extracting(Int(node.start)..<Int(node.start &+ node.count)).bytes)
            for i in linkRange(n) {
                let l = links[i], v = Int(position[Int(l.target)]) &- base
                guard v > 0, l.width == 4 || v < 1 &<< (Int(l.width) &* 8) else { return nil }
                for k in 0..<Int(l.width) { out[base &+ Int(l.at) &+ k] = UInt8(truncatingIfNeeded: v &>> ((Int(l.width) &- 1 &- k) &* 8)) }
            }
        }
        return out
    }

    /// Orders all that `roots` reach without 32-bit offsets, repeating pieces if that is what it takes.
    private mutating func sort(_ roots: [Int32], _ usesSpaces: Bool) -> Bool {
        let widest: Int32 = usesSpaces ? 4 : 5
        var fewest = Int.max, patience = 6
        while true {
            let isFirst = fewest == .max && patience == 6
            let sorted = topological(roots, widest, byDistance: !isFirst)
            var at = 0
            for n in sorted { position[Int(n)] = Int32(at); at &+= Int(nodes[Int(n)].count) }
            if at <= 0xFFFF { order += sorted; return true }
            // Offsets that are too long get a copy of their own to point to.
            var tooLong = 0, repeated: [Int32: Int32] = [:]
            for n in sorted {
                for k in linkRange(n) where links[k].width < 4 {
                    let l = links[k], t = Int(l.target)
                    guard position[t] &- position[Int(n)] >= 1 &<< (l.width &* 8) else { continue }
                    tooLong &+= 1
                    if !isFirst, parents[t] > 1 {
                        // Parents that are close to each other may share the copy.
                        if let c = repeated[l.target] { links[k].target = c } else {
                            let c = duplicate(l.target)
                            repeated[l.target] = c
                            links[k].target = c
                        }
                    }
                }
            }
            if tooLong == 0 { order += sorted; return true }
            if !isFirst, repeated.isEmpty { return false }
            // No use in going on if it doesn't get better.
            if tooLong < fewest { if !isFirst { fewest = tooLong } } else { patience &-= 1; if patience == 0 { return false } }
            if isFirst { patience = 5 }
        }
    }

    /// Everything after all that points to it; closest to the start first.
    private mutating func topological(_ roots: [Int32], _ widest: Int32, byDistance: Bool) -> [Int32] {
        round &+= 1
        var stack = roots, reached = roots
        for r in roots { seen[Int(r)] = round; parents[Int(r)] = 0 }
        while let n = stack.popLast() {
            for i in linkRange(n) where links[i].width < widest {
                let t = Int(links[i].target)
                if seen[t] != round { seen[t] = round; parents[t] = 0; stack.append(Int32(t)); reached.append(Int32(t)) }
                parents[t] &+= 1
            }
        }
        // First come, first served.
        var result: [Int32] = [], k = 0
        result.reserveCapacity(reached.count)
        for r in roots where parents[Int(r)] == 0 { result.append(r) }
        for n in reached { left[Int(n)] = parents[Int(n)]; distance[Int(n)] = .max }
        for r in roots { distance[Int(r)] = 0 }
        while k < result.count {
            let n = result[k]
            k &+= 1
            for i in linkRange(n) where links[i].width < widest {
                let t = Int(links[i].target)
                if byDistance {
                    // Going through them in this order gives the shortest way to each.
                    let d = distance[Int(n)] &+ nodes[t].count &+ (links[i].width > 2 ? 1 &<< 20 : 0)
                    distance[t] = min(distance[t], d)
                }
                left[t] &-= 1
                if left[t] == 0 { result.append(Int32(t)) }
            }
        }
        if !byDistance { return result }
        for n in result { left[Int(n)] = parents[Int(n)] }
        var heap = Heap(), turn: UInt64 = 0
        result.removeAll(keepingCapacity: true)
        func key(_ d: Int32, _ turn: inout UInt64) -> UInt64 { turn &+= 1; return UInt64(UInt32(bitPattern: d)) &<< 32 | turn }
        for r in roots where parents[Int(r)] == 0 { heap.push(key(0, &turn), r) }
        while let n = heap.pop() {
            result.append(n)
            for i in linkRange(n) where links[i].width < widest {
                let t = Int(links[i].target)
                left[t] &-= 1
                if left[t] == 0 { heap.push(key(distance[t], &turn), Int32(t)) }
            }
        }
        return result
    }
}

/// Smallest first.
private struct Heap {
    private var keys: [UInt64] = [], values: [Int32] = []
    mutating func push(_ key: UInt64, _ value: Int32) {
        var i = keys.count
        keys.append(key); values.append(value)
        while i > 0 {
            let p = (i &- 1) / 2
            if keys[p] <= key { break }
            keys[i] = keys[p]; values[i] = values[p]; i = p
        }
        keys[i] = key; values[i] = value
    }
    mutating func pop() -> Int32? {
        guard let first = values.first, let key = keys.popLast(), let value = values.popLast() else { return nil }
        let n = keys.count
        if n == 0 { return first }
        var i = 0
        while true {
            var c = 2 &* i &+ 1
            if c >= n { break }
            if c &+ 1 < n, keys[c &+ 1] < keys[c] { c &+= 1 }
            if key <= keys[c] { break }
            keys[i] = keys[c]; values[i] = values[c]; i = c
        }
        keys[i] = key; values[i] = value
        return first
    }
}
