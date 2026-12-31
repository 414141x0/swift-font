// FontLayout/ConcurrentLayout.swift
// Long texts, laid out on several threads at once.

import Parallel
import Sync

/// Shapers for several threads. Keep one around: they remember the words they have seen.
public final class ShaperPool: Sendable {
    private let shapers: Mutex<UniqueArray<TextShaper>>
    /// For what is done before or after the others work.
    fileprivate let own = Mutex(TextShaper())
    fileprivate let count: Int

    /// - Parameter threads: 0 for as many as there are processors.
    public init(threads: Int = 0) {
        count = max(1, min(threads > 0 ? threads : Parallel.cores, 64))
        var all = UniqueArray<TextShaper>(capacity: count)
        for _ in 0..<count {
            var shaper = TextShaper()
            // Each remembers words of its own parts, so all of them need little more than one would.
            shaper.wordMemory = max(1 << 20, shaper.wordMemory * 2 / count)
            all.append(shaper)
        }
        shapers = Mutex(all)
    }

    /// Into how many parts something is cut. There are more than threads, as some cores are slower than others.
    fileprivate func parts(_ bytes: Int) -> Int { count == 1 ? 1 : min(count * 4, bytes / leastBytes) }
    /// Makes `n` things on all threads, each with a shaper of its own.
    fileprivate func make<T: Sendable>(_ n: Int, _ work: @Sendable (Int, inout TextShaper) -> T) -> [T] {
        let next = Atomic(0), made = Mutex([T?](repeating: nil, count: n))
        shapers.withLock { all in
            var shapers = all.mutableSpan
            shapers.concurrentForEach(partsOf: 1) { _, shaper in
                while true {
                    let i = next.wrappingAdd(1, ordering: .relaxed).oldValue
                    if i >= n { return }
                    let new = work(i, &shaper[0])
                    made.withLock { $0[i] = new }
                }
            }
        }
        return made.withLock { $0.map { $0! } }
    }
}

/// Shorter parts aren't worth a thread.
private let leastBytes = 8192

extension TextLayout {
    /// Lays out text with all processors. The result is the same as without.
    ///
    /// Work is divided at line ends, so this helps with long texts of many paragraphs. Shorter ones stay on this thread.
    public init(_ text: StyledText, width: Float = .infinity, options: LayoutOptions = LayoutOptions(), shapers: ShaperPool) {
        let n = text.count
        var cuts = [0]
        if options.maximumLines == 0, options.maximumHeight == 0, !options.joinsParagraphs {
            let parts = shapers.parts(n)
            for k in 1..<max(parts, 1) {
                var i = max(n / parts * k, cuts[cuts.count - 1])
                while i < n, text.utf8[i] != 0x0A { i += 1 }
                if i + 1 < n, i + 1 > cuts[cuts.count - 1] { cuts.append(i + 1) }
            }
        }
        cuts.append(n)
        guard cuts.count > 2 else {
            self = shapers.own.withLock { TextLayout(text, width: width, options: options, shaper: &$0) }
            return
        }
        let places = cuts
        var parts = shapers.make(places.count - 1) { TextLayout(part: places[$0]..<places[$0 + 1], of: text, width: width, options: options, shaper: &$1) }
        self = shapers.own.withLock { TextLayout(joining: &parts, shaper: &$0) }
    }

    /// Finds new lines for another width, with all processors.
    public mutating func resize(to width: Float, shapers: ShaperPool) {
        shapers.own.withLock { shaper in
            if options.isLimited { resize(to: width, shaper: &shaper); return }
            resize(to: width, parts: shapers.parts(.max), least: leastBytes, shaper: &shaper) { layout, ranges, own in
                if ranges.count == 1 { return [layout.newLines(ranges[0], shaper: &own)] }
                return shapers.make(ranges.count) { layout.newLines(ranges[$0], shaper: &$1) }
            }
        }
    }
}

extension TextEditor {
    /// Finds new lines for another width, with all processors.
    public mutating func resize(to width: Float, shapers: ShaperPool) { resize { layout, _ in layout.resize(to: width, shapers: shapers) } }
}
