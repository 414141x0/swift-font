// FontSystem/ConcurrentLayout.swift
// Long texts, laid out on several threads at once.

import Dispatch
import Foundation
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontUnicode
import Synchronization

/// Shapers for several threads. Keep one around: they remember the words they have seen.
public final class ShaperPool: Sendable {
    fileprivate final class Worker: Sendable {
        let shaper = Mutex(TextShaper())
        let part = Mutex<TextLayout?>(nil), lines = Mutex(TextLayout.NewLines())
    }
    fileprivate let workers: [Worker]
    /// For what is done while the others work, or after.
    fileprivate let own = Mutex(TextShaper())

    /// - Parameter threads: 0 for as many as there are processors.
    public init(threads: Int = 0) {
        let n = max(1, min(threads > 0 ? threads : ProcessInfo.processInfo.activeProcessorCount, 64))
        workers = (0..<n).map { _ in Worker() }
        // Each remembers words of its own part, so all of them need little more than one would.
        for w in workers { w.shaper.withLock { $0.wordMemory = max(1 << 20, $0.wordMemory * 2 / n) } }
    }

    /// Does part of the work on each thread.
    fileprivate func run(_ count: Int, _ work: @Sendable (Int, inout TextShaper, inout TextLayout?) -> Void) {
        DispatchQueue.concurrentPerform(iterations: count) { i in
            let w = workers[i]
            w.shaper.withLock { shaper in w.part.withLock { work(i, &shaper, &$0) } }
        }
    }
    /// What the threads have made.
    fileprivate func parts(_ count: Int) -> [TextLayout] {
        var parts: [TextLayout] = []
        for w in workers[..<count] { w.part.withLock { if let p = $0 { parts.append(p); $0 = nil } } }
        return parts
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
            let parts = min(shapers.workers.count, n / leastBytes)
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
        shapers.run(places.count - 1) { $2 = TextLayout(part: places[$0]..<places[$0 + 1], of: text, width: width, options: options, shaper: &$1) }
        var parts = shapers.parts(places.count - 1)
        self = shapers.own.withLock { TextLayout(joining: &parts, shaper: &$0) }
    }

    /// Finds new lines for another width, with all processors.
    public mutating func resize(to width: Float, shapers: ShaperPool) {
        shapers.own.withLock { shaper in
            if options.isLimited { resize(to: width, shaper: &shaper); return }
            resize(to: width, parts: shapers.workers.count, least: leastBytes, shaper: &shaper) { layout, ranges, own in
                if ranges.count == 1 { return [layout.newLines(ranges[0], shaper: &own)] }
                shapers.run(ranges.count) { i, shaper, _ in let new = layout.newLines(ranges[i], shaper: &shaper); shapers.workers[i].lines.withLock { $0 = new } }
                return shapers.workers[..<ranges.count].map { $0.lines.withLock { let new = $0; $0 = TextLayout.NewLines(); return new } }
            }
        }
    }
}

extension TextEditor {
    /// Finds new lines for another width, with all processors.
    public mutating func resize(to width: Float, shapers: ShaperPool) { resize { layout, _ in layout.resize(to: width, shapers: shapers) } }
}
