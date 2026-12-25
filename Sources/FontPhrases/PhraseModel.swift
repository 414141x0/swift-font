// FontPhrases/PhraseModel.swift
// Finds words or phrases in text that doesn't separate them, with a small linear model.
//
// Whether a boundary goes between two characters is decided by adding up weights for the six characters around it, and
// for some pairs and triples of them. Looked at the other way around, each character, pair
// and triple adds something to a few boundaries near it, so one vector that slides along the text gathers all of them.

/// Weights that tell where words or phrases of a language begin.
public struct PhraseModel: Sendable {
    /// Which characters a weight looks at, counting from the boundary: `one3` is the character before it, `one4` after.
    public enum Feature: UInt8, CaseIterable, BitwiseCopyable, Sendable {
        case one1, one2, one3, one4, one5, one6
        case two1, two2, two3
        case three1, three2, three3, three4

        var length: Int { rawValue < 6 ? 1 : rawValue < 9 ? 2 : 3 }
        /// The lane of the boundary it is about, once its last character has been read. Lane 2 is right before that one.
        var lane: Int {
            switch self {
            case .one6, .three4: 0
            case .one5, .two3, .three3: 1
            case .one4, .two2, .three2: 2
            case .one3, .two1, .three1: 3
            case .one2: 4
            case .one1: 5
            }
        }
    }

    public struct Weight: Equatable, BitwiseCopyable, Sendable {
        public var feature: Feature
        /// As many as the feature looks at; the others are 0.
        public var scalars: SIMD3<UInt32>
        public var value: Int16
        public init(_ feature: Feature, _ scalars: SIMD3<UInt32>, _ value: Int16) {
            self.feature = feature; self.scalars = scalars; self.value = value
        }
    }

    private typealias Lanes = SIMD8<Int16>
    /// Letter numbers by character in pages of 64; page 0 and letter 0 are for characters the model doesn't know.
    private var pageIndex: [UInt16] = []
    private var pages: [UInt16] = [UInt16](repeating: 0, count: 64)
    /// By letter.
    private var singles: [Lanes] = [Lanes()]
    /// Pairs, and triples as a pair and a letter. Open addressing; key 0 is an empty slot.
    private var keys: [UInt32] = []
    private var slots: [Lanes] = []
    /// By slot: the number of the pair if triples start with it.
    private var pairs: [UInt16] = []
    private var shift: UInt32 = 0
    /// A boundary's weights must add up to more than half of this.
    private var threshold: Int32 = 0

    /// Without a threshold it is the sum of all weights, as for models trained by boosting.
    public init(_ weights: [Weight], threshold: Int32? = nil) {
        var sum: Int32 = 0, longer = 0
        for w in weights { sum &+= Int32(w.value); if w.feature.length > 1 { longer &+= w.feature.length &- 1 } }
        self.threshold = threshold ?? sum
        var bits: UInt32 = 4
        while 1 &<< Int(bits) < longer &* 3 { bits &+= 1 }
        shift = 32 &- bits
        keys = [UInt32](repeating: 0, count: 1 &<< Int(bits))
        slots = [Lanes](repeating: Lanes(), count: keys.count)
        pairs = [UInt16](repeating: 0, count: keys.count)
        var pairCount: UInt16 = 0
        for w in weights {
            let a = insert(w.scalars.x), lane = w.feature.lane
            if w.feature.length == 1 { singles[Int(a)][lane] &+= w.value; continue }
            var slot = insert(key: UInt32(a) &<< 16 | UInt32(insert(w.scalars.y)))
            if w.feature.length == 3 {
                if pairs[slot] == 0 { pairCount &+= 1; pairs[slot] = pairCount }
                slot = insert(key: 0x8000_0000 | UInt32(pairs[slot]) &<< 16 | UInt32(insert(w.scalars.z)))
            }
            slots[slot][lane] &+= w.value
        }
    }

    init<let L: Int, let E: Int>(alphabet: borrowing InlineArray<L, UInt32>, entries: borrowing InlineArray<E, UInt64>, threshold: Int32) {
        var weights: [Weight] = []
        weights.reserveCapacity(E)
        for i in 0..<E {
            let e = entries[i]
            func letter(_ k: UInt64) -> UInt32 {
                let index = Int(truncatingIfNeeded: e &>> (16 &+ 14 &* k)) & 0x3FFF
                return index == 0 ? 0 : alphabet[index &- 1]
            }
            weights.append(Weight(Feature(rawValue: UInt8(truncatingIfNeeded: e &>> 58))!, SIMD3(letter(0), letter(1), letter(2)),
                                  Int16(truncatingIfNeeded: e)))
        }
        self.init(weights, threshold: threshold)
    }

    private mutating func insert(_ scalar: UInt32) -> UInt16 {
        let page = Int(scalar &>> 6)
        while pageIndex.count <= page { pageIndex.append(0) }
        if pageIndex[page] == 0 {
            pageIndex[page] = UInt16(pages.count / 64)
            pages.append(contentsOf: repeatElement(0, count: 64))
        }
        let at = Int(pageIndex[page]) &* 64 &+ Int(scalar & 63)
        if pages[at] == 0 { pages[at] = UInt16(singles.count); singles.append(Lanes()) }
        return pages[at]
    }

    private mutating func insert(key: UInt32) -> Int {
        var i = Int((key &* 0x9E37_79B1) &>> shift)
        while keys[i] != key { if keys[i] == 0 { keys[i] = key } else { i = (i &+ 1) & (keys.count &- 1) } }
        return i
    }

    /// Calls `body` with each position in `range`, except its start, where a word or phrase begins. Positions inside
    /// user-perceived characters are included if the model says so; leave those out yourself.
    public func forEachBoundary(in scalars: Span<UInt32>, _ range: Range<Int>, _ body: (Int) -> Void) {
        let pageIndex = pageIndex.span, pages = pages.span, singles = singles.span, keys = keys.span, slots = slots.span, pairs = pairs.span
        let mask = keys.count &- 1, shift = shift, threshold = threshold
        @inline(__always) func find(_ key: UInt32) -> Int {
            var i = Int((key &* 0x9E37_79B1) &>> shift)
            while true {
                let k = keys[i]
                if k == key { return i }
                if k == 0 { return -1 }
                i = (i &+ 1) & mask
            }
        }
        var sums = SIMD8<Int32>()
        var before: UInt32 = 0, pair: UInt32 = 0
        // Positions of the last two characters.
        var p1 = -1, p2 = -1
        @inline(__always) func advance() {
            sums = SIMD8(sums[1], sums[2], sums[3], sums[4], sums[5], 0, 0, 0)
        }
        for i in range {
            let c = scalars[i]
            if c == 0x200B { continue } // a break already
            let page = Int(c &>> 6)
            let letter = page < pageIndex.count ? UInt32(pages[Int(pageIndex[page]) &<< 6 | Int(c & 63)]) : 0
            sums &+= SIMD8(truncatingIfNeeded: singles[Int(letter)])
            var next: UInt32 = 0
            if letter != 0 {
                if before != 0 {
                    let slot = find(before &<< 16 | letter)
                    if slot >= 0 { sums &+= SIMD8(truncatingIfNeeded: slots[slot]); next = UInt32(pairs[slot]) }
                }
                if pair != 0 {
                    let slot = find(0x8000_0000 | pair &<< 16 | letter)
                    if slot >= 0 { sums &+= SIMD8(truncatingIfNeeded: slots[slot]) }
                }
            }
            if p2 > range.lowerBound, 2 &* sums[0] > threshold { body(p2) }
            advance()
            before = letter; pair = next; p2 = p1; p1 = i
        }
        if p2 > range.lowerBound, 2 &* sums[0] > threshold { body(p2) }
        if p1 > range.lowerBound, 2 &* sums[1] > threshold { body(p1) }
    }
}

extension PhraseModel {
    /// Phrases that are best kept on a line, longer than words.
    public static let japanesePhrases = PhraseModel(
        alphabet: PhraseWeights.japanesePhrasesAlphabet, entries: PhraseWeights.japanesePhrasesEntries, threshold: PhraseWeights.japanesePhrasesThreshold)
    public static let japaneseWords = PhraseModel(
        alphabet: PhraseWeights.japaneseWordsAlphabet, entries: PhraseWeights.japaneseWordsEntries, threshold: PhraseWeights.japaneseWordsThreshold)
    public static let simplifiedChinese = PhraseModel(
        alphabet: PhraseWeights.simplifiedChineseAlphabet, entries: PhraseWeights.simplifiedChineseEntries, threshold: PhraseWeights.simplifiedChineseThreshold)
    public static let traditionalChinese = PhraseModel(
        alphabet: PhraseWeights.traditionalChineseAlphabet, entries: PhraseWeights.traditionalChineseEntries, threshold: PhraseWeights.traditionalChineseThreshold)
    public static let thai = PhraseModel(
        alphabet: PhraseWeights.thaiAlphabet, entries: PhraseWeights.thaiEntries, threshold: PhraseWeights.thaiThreshold)
}
