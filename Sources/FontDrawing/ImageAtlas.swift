// FontDrawing/ImageAtlas.swift
// Packs many small pictures into a few big ones, and makes room by forgetting those not used for longest.

import FontGraphics

/// Pages of pixels with pictures on them. Each page is one texture on the GPU.
///
/// Pictures stand on shelves. A shelf holds pictures of about the same height, and what is freed on it can be used again,
/// so that the atlas never has to be cleared as a whole.
public struct ImageAtlas: Sendable {
    /// Stays the same as long as the picture is in the atlas.
    public struct Handle: Equatable, Hashable, BitwiseCopyable, Sendable {
        fileprivate var index: Int32
        fileprivate var generation: UInt32
    }
    public struct Place: Equatable, BitwiseCopyable, Sendable {
        public var page: Int
        public var rect: PixelRect
    }

    private struct Shelf { var y: Int; var height: Int; var gaps: [Range<Int>]; var used = 0 }
    private struct Page {
        var shelves: [Shelf] = []
        /// Where no shelf has been put yet.
        var top = 0
        var pixels: [UInt8]
        var dirty = PixelRect.zero
    }
    private struct Entry { var place: Place; var shelf: Int; var room: Range<Int>; var frame: UInt64; var newer: Int32 = -1; var older: Int32 = -1; var generation: UInt32 = 0; var isUsed = true }

    public let width: Int
    public let height: Int
    public let channels: Int
    public let maximumPages: Int
    private var pages: [Page] = []
    private var entries: [Entry] = []
    private var unused: [Int32] = []
    private var newest: Int32 = -1, oldest: Int32 = -1
    /// Counts up with `nextFrame`. What was used in the current frame is never thrown out.
    public private(set) var frame: UInt64 = 1

    /// `channels` is 1 for coverage and distances, 4 for colours.
    public init(width: Int = 1024, height: Int = 1024, channels: Int, maximumPages: Int = 4) {
        precondition(width > 0 && height > 0 && channels > 0 && maximumPages > 0)
        self.width = width; self.height = height; self.channels = channels; self.maximumPages = maximumPages
    }

    public var pageCount: Int { pages.count }
    /// How many pictures there are.
    public var count: Int { entries.count &- unused.count }
    public func withPage(_ i: Int, _ body: (Span<UInt8>) -> Void) {
        let pixels = pages[i].pixels
        body(pixels.span)
    }

    /// The part of a page that has changed since this was last asked, to be sent to the GPU.
    public mutating func takeChanges(ofPage i: Int) -> PixelRect? {
        let r = pages[i].dirty
        pages[i].dirty = .zero
        return r.isEmpty ? nil : r
    }

    public mutating func nextFrame() { frame &+= 1 }

    /// Where a picture is now, or `nil` if it had to go. Asking counts as using it.
    public mutating func place(of h: Handle) -> Place? {
        let i = Int(h.index)
        guard i < entries.count, entries[i].isUsed, entries[i].generation == h.generation else { return nil }
        entries[i].frame = frame
        if newest != h.index { unlink(h.index); link(h.index) }
        return entries[i].place
    }

    /// Whether a picture is still there. Doesn't count as using it.
    public func contains(_ h: Handle) -> Bool {
        let i = Int(h.index)
        return i < entries.count && entries[i].isUsed && entries[i].generation == h.generation
    }

    /// Adds a picture with rows from top to bottom. `nil` if it is too big, or if everything there is still in use.
    public mutating func insert(width w: Int, height h: Int, pixels: [UInt8]) -> Handle? {
        precondition(pixels.count == w &* h &* channels)
        guard w > 0, h > 0, let (page, shelf, x) = room(w &+ 1, h &+ 1) else { return nil }
        // An empty column and row after each picture keep neighbours apart when textures are filtered.
        let place = Place(page: page, rect: PixelRect(x: x, y: pages[page].shelves[shelf].y, width: w, height: h))
        write(pixels, place)
        var index = Int32(entries.count)
        let entry = Entry(place: place, shelf: shelf, room: x..<x &+ w &+ 1, frame: frame)
        if let old = unused.popLast() {
            index = old
            let generation = entries[Int(old)].generation
            entries[Int(old)] = entry
            entries[Int(old)].generation = generation
        } else { entries.append(entry) }
        link(index)
        return Handle(index: index, generation: entries[Int(index)].generation)
    }

    public mutating func remove(_ h: Handle) {
        let i = Int(h.index)
        if i < entries.count, entries[i].isUsed, entries[i].generation == h.generation { free(h.index) }
    }

    // MARK: - Room

    private mutating func room(_ w: Int, _ h: Int) -> (page: Int, shelf: Int, x: Int)? {
        guard w <= width, h <= height else { return nil }
        while true {
            if let r = findGap(w, h) { return r }
            // Heights in steps, so that pictures of nearly the same size share shelves.
            let step = h < 16 ? 2 : h < 64 ? 4 : 16, tall = min((h &+ step &- 1) / step &* step, height)
            for p in pages.indices where pages[p].top &+ tall <= height { return addShelf(p, tall, w) }
            if pages.count < maximumPages {
                pages.append(Page(pixels: [UInt8](repeating: 0, count: width &* height &* channels)))
                return addShelf(pages.count &- 1, tall, w)
            }
            // Throw something out and look again. Whole shelves become free this way in the end.
            guard oldest >= 0, entries[Int(oldest)].frame != frame else { return nil }
            free(oldest)
        }
    }

    private mutating func addShelf(_ page: Int, _ tall: Int, _ w: Int) -> (Int, Int, Int) {
        pages[page].shelves.append(Shelf(y: pages[page].top, height: tall, gaps: [w..<width], used: 1))
        pages[page].top &+= tall
        return (page, pages[page].shelves.count &- 1, 0)
    }

    /// The lowest shelf that is high enough and has a gap wide enough.
    private mutating func findGap(_ w: Int, _ h: Int) -> (Int, Int, Int)? {
        var best: (page: Int, shelf: Int, gap: Int)?, bestHeight = Int.max
        for p in pages.indices {
            for s in pages[p].shelves.indices {
                let tall = pages[p].shelves[s].height, isEmpty = pages[p].shelves[s].used == 0
                // Not a much higher one, except if nothing stands on it: then the rest can be split off.
                guard tall >= h, tall < bestHeight, isEmpty || tall <= h &+ max(4, h / 3) else { continue }
                if let g = pages[p].shelves[s].gaps.firstIndex(where: { $0.count >= w }) { best = (p, s, g); bestHeight = tall }
            }
        }
        guard let (p, s, g) = best else { return nil }
        if pages[p].shelves[s].used == 0, bestHeight > h &+ max(4, h / 3) {
            pages[p].shelves[s].height = h
            pages[p].shelves.append(Shelf(y: pages[p].shelves[s].y &+ h, height: bestHeight &- h, gaps: [0..<width]))
        }
        let gap = pages[p].shelves[s].gaps[g]
        if gap.count == w { pages[p].shelves[s].gaps.remove(at: g) } else { pages[p].shelves[s].gaps[g] = gap.lowerBound &+ w..<gap.upperBound }
        pages[p].shelves[s].used &+= 1
        return (p, s, gap.lowerBound)
    }

    private mutating func free(_ index: Int32) {
        let e = entries[Int(index)], p = e.place.page
        unlink(index)
        entries[Int(index)].isUsed = false
        entries[Int(index)].generation &+= 1
        unused.append(index)
        var gaps = pages[p].shelves[e.shelf].gaps
        var at = gaps.firstIndex { $0.lowerBound > e.room.lowerBound } ?? gaps.count
        gaps.insert(e.room, at: at)
        if at &+ 1 < gaps.count, gaps[at].upperBound == gaps[at &+ 1].lowerBound { gaps[at] = gaps[at].lowerBound..<gaps[at &+ 1].upperBound; gaps.remove(at: at &+ 1) }
        if at > 0, gaps[at &- 1].upperBound == gaps[at].lowerBound { gaps[at &- 1] = gaps[at &- 1].lowerBound..<gaps[at].upperBound; gaps.remove(at: at); at &-= 1 }
        pages[p].shelves[e.shelf].gaps = gaps
        pages[p].shelves[e.shelf].used &-= 1
        if pages[p].shelves[e.shelf].used == 0 { mergeEmptyShelves(p) }
    }

    /// Joins empty shelves that are next to each other, and gives back those at the end.
    private mutating func mergeEmptyShelves(_ p: Int) {
        for s in pages[p].shelves.indices where pages[p].shelves[s].used == 0 && pages[p].shelves[s].height > 0 {
            while let next = pages[p].shelves.firstIndex(where: { $0.height > 0 && $0.used == 0 && $0.y == pages[p].shelves[s].y &+ pages[p].shelves[s].height }) {
                pages[p].shelves[s].height &+= pages[p].shelves[next].height
                // Entries know shelves by number, so none can be taken out of the middle.
                pages[p].shelves[next].height = 0; pages[p].shelves[next].gaps = []
            }
            if pages[p].shelves[s].y &+ pages[p].shelves[s].height == pages[p].top {
                pages[p].top = pages[p].shelves[s].y
                pages[p].shelves[s].height = 0; pages[p].shelves[s].gaps = []
            }
        }
        while let last = pages[p].shelves.last, last.height == 0 { pages[p].shelves.removeLast() }
    }

    private mutating func write(_ source: [UInt8], _ place: Place) {
        let r = place.rect, row = r.width &* channels
        for y in 0..<r.height {
            let from = y &* row, to = ((r.y &+ y) &* width &+ r.x) &* channels
            for i in 0..<row { pages[place.page].pixels[to &+ i] = source[from &+ i] }
            if r.x &+ r.width < width { for i in 0..<channels { pages[place.page].pixels[to &+ row &+ i] = 0 } }
        }
        if r.y &+ r.height < height {
            let to = ((r.y &+ r.height) &* width &+ r.x) &* channels
            for i in 0..<row { pages[place.page].pixels[to &+ i] = 0 }
        }
        let changed = PixelRect(x: r.x, y: r.y, width: min(r.width &+ 1, width &- r.x), height: min(r.height &+ 1, height &- r.y))
        pages[place.page].dirty = pages[place.page].dirty.union(changed)
    }

    // MARK: - Order of use

    private mutating func link(_ i: Int32) {
        entries[Int(i)].older = newest; entries[Int(i)].newer = -1
        if newest >= 0 { entries[Int(newest)].newer = i } else { oldest = i }
        newest = i
    }
    private mutating func unlink(_ i: Int32) {
        let e = entries[Int(i)]
        if e.newer >= 0 { entries[Int(e.newer)].older = e.older } else { newest = e.older }
        if e.older >= 0 { entries[Int(e.older)].newer = e.newer } else { oldest = e.newer }
    }
}
