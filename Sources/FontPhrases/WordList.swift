// FontPhrases/WordList.swift
// Finds words with a dictionary, in languages for which there is no better way.

import FontCore

/// All words of a language, packed so that they can be searched where they are: nothing is prepared or copied.
///
/// Text is divided into as few words as possible. What isn't in the list, such as a name, stays in one piece.
public struct WordList: Sendable {
    public let language: PhraseModels.Language

    public static let lao = WordList(language: .lao)
    public static let khmer = WordList(language: .khmer)
    public static let burmese = WordList(language: .burmese)

    /// Positions in `range`, except its start, where a word begins. `canBreak` tells where one may.
    public func wordStarts(in scalars: Span<UInt32>, _ range: Range<Int>, canBreak: (Int) -> Bool) -> [Int] {
        var search = Search()
        find(in: scalars, range, &search, canBreak: canBreak)
        return search.starts.reversed()
    }

    /// Memory that is used again for the next piece of text. Afterwards `starts` has the positions, last to first.
    struct Search {
        fileprivate var letters: [UInt8] = [], ways: [Way] = []
        var starts: [Int] = []
    }

    // Compiled here only. In Embedded Swift other modules would get their own copy, and of the tables too: as code
    // that writes them to memory instead of as constant data.
    @export(interface) @inline(never)
    func find(in scalars: Span<UInt32>, _ range: Range<Int>, _ s: inout Search, canBreak: (Int) -> Bool) {
        s.starts.removeAll(keepingCapacity: true)
        guard range.count > 1 else { return }
        guard let (list, letters, first) = data else { return }
        let words = list.span, table = letters.span
        Self.search(FontBytes(words.bytes), table, first, scalars, range, &s.letters, &s.ways, &s.starts, canBreak)
    }

    private var data: (words: [UInt64], letters: [UInt8], first: UInt32)? {
        switch language {
        case .lao: (WordListData.lao, WordListData.laoLetters, WordListData.laoStart)
        case .khmer: (WordListData.khmer, WordListData.khmerLetters, WordListData.khmerStart)
        case .burmese: (WordListData.burmese, WordListData.burmeseLetters, WordListData.burmeseStart)
        default: nil
        }
    }

    /// In `letters`: a character that takes no part in the spelling, and one that is in no word.
    private static let skipped: UInt8 = 255, unknown: UInt8 = 127

    /// The numbers of the letters, one for each character. What can be written in two ways becomes the same.
    /// Tools/phrases/gen_words.py does this to the words.
    private static func letters(_ scalars: Span<UInt32>, _ range: Range<Int>, _ table: Span<UInt8>, _ first: UInt32, into out: inout [UInt8]) {
        out.removeAll(keepingCapacity: true)
        @inline(__always) func number(_ c: UInt32) -> UInt8 {
            let k = Int(c &- first)
            return k < table.count ? table[k] : unknown
        }
        var i = range.lowerBound
        while i < range.upperBound {
            let c = scalars[i], next = i &+ 1 < range.upperBound ? scalars[i &+ 1] : 0
            if c == 0xECD {
                // The Lao vowel AM as two characters, maybe with a tone mark between them.
                if next == 0xEB2 { out.append(number(0xEB3)); out.append(skipped); i &+= 2; continue }
                if next &- 0xEC8 < 4, i &+ 2 < range.upperBound, scalars[i &+ 2] == 0xEB2 {
                    out.append(number(next)); out.append(number(0xEB3)); out.append(skipped)
                    i &+= 3
                    continue
                }
            } else if c == 0x103A, next == 0x1037 {
                out.append(number(next)); out.append(number(c))
                i &+= 2
                continue
            }
            out.append(c == 0x200C || c == 0x200D ? skipped : number(c))
            i &+= 1
        }
    }

    private static func search(
        _ list: borrowing FontBytes, _ table: Span<UInt8>, _ first: UInt32, _ scalars: Span<UInt32>, _ range: Range<Int>,
        _ spelled: inout [UInt8], _ ways: inout [Way], _ starts: inout [Int], _ canBreak: (Int) -> Bool
    ) {
        let n = range.count
        Self.letters(scalars, range, table, first, into: &spelled)
        let letters = spelled.span
        // The cheapest way to divide the text before each position, and where the last piece of it starts. Fewer pieces
        // come first, then pieces of similar length. A word costs 2, a syllable that is in no word 5.
        let word: UInt64 = 2 &<< 40, stranger: UInt64 = 5 &<< 40
        ways.removeAll(keepingCapacity: true)
        ways.append(Way())
        for k in 1..<n { ways.append(canBreak(range.lowerBound &+ k) ? Way(cost: .max) : Way()) }
        ways.append(Way(cost: .max))
        var places = ways.mutableSpan
        @inline(__always) func reach(_ places: inout MutableSpan<Way>, _ end: Int, from start: Int, _ cost: UInt64, isWord: Bool) {
            if cost < places[end].cost { places[end] = Way(cost: cost, start: UInt32(truncatingIfNeeded: start), isWord: isWord) }
        }
        var i = 0
        while i < n {
            let cost = places[i].cost
            var next = i &+ 1
            while next < n, places[next].cost == 0 { next &+= 1 }
            reach(&places, next, from: i, cost &+ stranger, isWord: false)

            var at = 0, j = i
            walk: while j < n {
                let letter = Int(letters[j])
                j &+= 1
                if letter == 255 { continue }
                var ends = false, isOver = false
                // Find the letter among the edges. See gen_words.py for the format.
                while true {
                    let a = list.u8(at)
                    if a == 126 {
                        // Many edges: a set of letters, and an edge for each.
                        let low = UInt64(list.u32(at &+ 1)) &<< 32 | UInt64(list.u32(at &+ 5))
                        let isHigh = letter >= 64, bit: UInt64 = 1 &<< UInt64(letter & 63)
                        let set = isHigh ? UInt64(list.u32(at &+ 9)) &<< 32 | UInt64(list.u32(at &+ 13)) : low
                        if set & bit == 0 { break walk }
                        let index = (set & (bit &- 1)).nonzeroBitCount &+ (isHigh ? low.nonzeroBitCount : 0)
                        let edge = list.u32(at &+ 16 &+ index &* 3)
                        ends = edge & 0x40_0000 != 0
                        at = edge & 0x1F_FFFF
                        isOver = at >= 31 &<< 16
                        break
                    }
                    if a & 0x80 != 0 {
                        if a & 0x7F != letter { break walk }
                        at &+= 1
                        break
                    }
                    var flags = list.u8(at &+ 1), target = flags & 31
                    if a == letter {
                        ends = flags & 0x40 != 0
                        if target == 31 {
                            isOver = true
                        } else if target == 30 {
                            at &+= 2
                            while flags & 0x80 == 0 {
                                flags = list.u8(at &+ 1); target = flags & 31
                                at &+= target >= 30 ? 2 : 4
                            }
                        } else { at = target &<< 16 | list.u16(at &+ 2) }
                        break
                    }
                    if flags & 0x80 != 0 { break walk }
                    at &+= target >= 30 ? 2 : 4
                }
                if ends {
                    var end = j
                    while end < n, letters[end] == skipped { end &+= 1 }
                    let length = UInt64(end &- i)
                    if places[end].cost != 0 { reach(&places, end, from: i, cost &+ word &+ length &* length, isWord: true) }
                }
                if isOver { break }
            }
            i = next
        }

        var end = n, wasWord = true
        while end > 0 {
            let way = places[end]
            // Syllables that are in no word belong together.
            if end < n, way.isWord || wasWord { starts.append(range.lowerBound &+ end) }
            wasWord = way.isWord
            end = Int(way.start)
        }
    }

    /// Cost 0 marks a place where no word can begin; the start is the only other one with it.
    fileprivate struct Way: BitwiseCopyable { var cost: UInt64 = 0, start: UInt32 = 0, isWord = false }
}
