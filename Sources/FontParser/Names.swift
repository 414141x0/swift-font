// FontParser/Names.swift

import FontCore

/// A text in the font about itself.
public struct FontName: Sendable {
    public let platform, encoding, language: Int
    /// What the text is: 1 for the family, 4 for the full name and so on.
    public let id: Int
    let range: Range<Int>
}

extension FontFace {
    public var names: [FontName] {
        guard let table = range(of: .name) else { return [] }
        let b = bytes, at = table.lowerBound, texts = at &+ b.u16(at &+ 4)
        return (0..<b.fit(b.u16(at &+ 2), at &+ 6, 12)).compactMap { i in
            let p = at &+ 6 &+ i &* 12, start = texts &+ b.u16(p &+ 10), end = start &+ b.u16(p &+ 8)
            return end > table.upperBound ? nil : FontName(platform: b.u16(p), encoding: b.u16(p &+ 2), language: b.u16(p &+ 4), id: b.u16(p &+ 6), range: start..<end)
        }
    }

    /// Name number `id`, in English if there is an English one.
    public func name(_ id: Int) -> String? {
        var best: (rank: Int, text: String)?
        for n in names where n.id == id {
            let rank = switch (n.platform, n.language) {
            case (3, 0x0409): 6
            case (3, let l) where l & 0x3FF == 9: 5
            case (1, 0): 4
            case (0, _): 3
            case (3, _): 2
            default: 1
            }
            if rank > best?.rank ?? 0, let text = text(of: n), !text.isEmpty { best = (rank, text) }
        }
        return best?.text
    }

    /// `nil` if it is written in an encoding that we don't know.
    /// Many old Japanese fonts say that their names are Mac Roman, but few of the characters are ASCII then.
    package func isMostlyHigh(_ name: FontName) -> Bool {
        let b = bytes, high = name.range.reduce(0) { $0 &+ b.u8($1) &>> 7 }
        return high &* 2 > name.range.count &- high
    }

    public func text(of name: FontName) -> String? {
        let b = bytes
        var s = ""
        func add(_ c: Int) { s.unicodeScalars.append(Unicode.Scalar(UInt32(c)) ?? "\u{FFFD}") }
        if name.platform == 0 || name.platform == 3 && [0, 1, 10].contains(name.encoding) {
            var i = name.range.lowerBound
            let end = name.range.upperBound &- 1
            while i < end {
                let a = b.u16(i), next = i &+ 2 < end ? b.u16(i &+ 2) : 0
                i &+= 2
                if a & 0xFC00 == 0xD800, next & 0xFC00 == 0xDC00 { add(0x10000 &+ (a & 0x3FF) &<< 10 | next & 0x3FF); i &+= 2 } else { add(a) }
            }
        } else if name.platform == 1, name.encoding == 0 {
            for i in name.range { let c = b.u8(i); add(c < 0x80 ? c : Int(macRoman[c &- 0x80])) }
        } else { return nil }
        return s
    }
}

/// The upper half of the Mac's old character set.
package let macRoman = Array("ÄÅÇÉÑÖÜáàâäãåçéèêëíìîïñóòôöõúùûü†°¢£§•¶ß®©™´¨≠ÆØ∞±≤≥¥µ∂∑∏π∫ªºΩæø¿¡¬√ƒ≈∆«»…\u{A0}ÀÃÕŒœ–—“”‘’÷◊ÿŸ⁄€‹›ﬁﬂ‡·‚„‰ÂÊÁËÈÍÎÏÌÓÔ\u{F8FF}ÒÚÛÙıˆ˜¯˘˙˚¸˝˛ˇ".unicodeScalars.map { $0.value })

/// Languages by the numbers that Windows and `name` tables have for them.
package enum WindowsLanguage {
    /// By the lower ten bits. The others tell for which country.
    private static let names = """
        - ar bg ca zh cs da de el en es fi fr he hu is it ja ko nl no pl pt rm ro ru hr sk sq sv th tr ur id uk be sl et lv lt tg fa vi hy az eu wen mk st ts tn ven xh zu af ka fo hi mt se ga yi ms kk ky sw \
        tk uz tt bn pa gu or ta te kn ml as mr sa mn bo cy km lo my gl kok mni sd syr si chr iu am - ks ne fy ps phi div - - ha - yo - - - - - ibo kau om ti gn haw la so - pap - - - - - - - mi
        """.split(separator: " ").map { String($0) }
    private static let countries = [("zh-tw", 0x404), ("zh-cn", 0x804), ("zh-hk", 0xC04), ("zh-hans", 0x804), ("zh-hant", 0x404), ("en-gb", 0x809), ("pt-br", 0x416), ("pt", 0x816), ("sr", 0xC1A), ("bs", 0x141A)]

    /// `-` for those that aren't known.
    package static func name(of number: Int) -> String { number & 0x3FF < names.count ? names[number & 0x3FF] : "-" }
    /// A name that leads back to exactly this number, which may be the number itself, as in `0x0C0C`.
    package static func exactName(of number: Int) -> String {
        if let c = countries.first(where: { $0.1 == number }) { return c.0 }
        let n = name(of: number)
        return self.number(of: n) == number ? n : "0x" + String(number, radix: 16)
    }
    package static func number(of name: String) -> Int? {
        let name = name.lowercased()
        if name.hasPrefix("0x") { return Int(name.dropFirst(2), radix: 16).flatMap { $0 < 0x8000 ? $0 : nil } }
        return countries.first { $0.0 == name }?.1 ?? (name == "-" ? nil : names.firstIndex(of: name).map { $0 | 0x400 })
    }
}
