// FontShaper/LanguageTags.swift
// Which language systems of a font to try for a BCP 47 language.

import FontCore
import FontParser
import FontUnicode

/// Up to three OpenType tags in order of preference.
struct TagList: BitwiseCopyable, Sendable {
    var tags = InlineArray<3, Tag>(repeating: Tag(rawValue: 0))
    var count = 0

    init() {}
    init(_ names: String...) { for n in names { add(Tag(ascii: n)) } }
    mutating func add(_ t: Tag) { if count < 3 { tags[count] = t; count &+= 1 } }
}

extension LanguageTag {
    private var length: Int {
        var n = 0
        while self[n] != 0 { n &+= 1 }
        return n
    }

    private func has(_ text: String, at i: Int) -> Bool {
        var k = i
        for c in text.utf8 { if self[k] != c { return false }; k &+= 1 }
        return true
    }
    private func equals(_ text: String) -> Bool { has(text, at: 0) && self[text.utf8.count] == 0 }

    private func isWordByte(_ c: UInt8) -> Bool { c &- 0x61 < 26 || c &- 0x30 < 10 }

    /// Whether the tag starts with `text`, ending at a subtag boundary.
    private func starts(_ text: String) -> Bool { has(text, at: 0) && !isWordByte(self[text.utf8.count]) }

    /// Whether a subtag starting with `text` (including its hyphen) begins in `start..<limit`.
    private func contains(_ text: String, from start: Int, limit: Int, whole: Bool = true) -> Bool {
        var i = start
        while i < limit {
            if has(text, at: i), !whole || !isWordByte(self[i &+ text.utf8.count]) { return true }
            i &+= 1
        }
        return false
    }

    /// Script tags forced by `x-hbsc…`, language tags for everything else.
    func openTypeTags(script: Script) -> (scripts: TagList, languages: TagList) {
        var scripts = TagList(), languages = TagList()
        let end = length
        var limit = end, privateUse = -1
        if self[0] == 0x78, self[1] == 0x2D { privateUse = 0; limit = 0 } else {
            // A one-letter subtag starts an extension; `x` starts private use.
            var i = 1
            while i < end {
                if self[i &- 1] == 0x2D, self[i &+ 1] == 0x2D {
                    if limit == end { limit = i &- 1 }
                    if self[i] == 0x78 { privateUse = i; break }
                }
                i &+= 1
            }
        }
        if privateUse >= 0 {
            if let t = privateTag("-hbsc", from: privateUse, upper: false) { scripts.add(t) }
            if let t = privateTag("-hbot", from: privateUse, upper: true) { languages.add(t) }
        }
        if languages.count == 0, privateUse != 0, end > 0 { languages = known(limit: limit) }
        if scripts.count == 0 {
            let all = script.openTypeTags()
            for i in 0..<3 {
                if all[i] == .dflt { break }
                scripts.add(all[i])
            }
        }
        return (scripts, languages)
    }

    /// `-hbotABCD`, or `-hbot-41424344` with the tag in hexadecimal.
    private func privateTag(_ prefix: String, from start: Int, upper: Bool) -> Tag? {
        var i = start
        while self[i] != 0, !has(prefix, at: i) { i &+= 1 }
        if self[i] == 0 { return nil }
        i &+= prefix.utf8.count
        var v: UInt32 = 0
        if self[i] == 0x2D {
            for k in 1...8 {
                let c = self[i &+ k]
                if c &- 0x30 < 10 { v = v &<< 4 | UInt32(c &- 0x30) }
                else if c &- 0x61 < 6 { v = v &<< 4 | UInt32(c &- 0x61 &+ 10) }
                else { return nil }
            }
        } else {
            guard isWordByte(self[i]) else { return nil }
            var ended = false
            for k in 0..<4 {
                var c = self[i &+ k]
                if ended || !isWordByte(c) { ended = true; c = 0x20 }
                if upper, c &- 0x61 < 26 { c &-= 32 }
                v = v &<< 8 | UInt32(c)
            }
        }
        // Default script and default language only differ in case; make sure the right one is asked for.
        if v & 0xDFDF_DFDF == Tag.dflt.rawValue { v ^= 0x2020_2020 }
        return Tag(rawValue: v)
    }

    private func known(limit: Int) -> TagList {
        var dash = 0
        while dash < limit, self[dash] != 0x2D { dash &+= 1 }
        if let t = special(dash: dash, limit: limit) { return t }

        // `zh-yue` means `yue`.
        var from = 0
        if limit >= 6, dash < limit, self[dash &+ 1] &- 0x61 < 26 {
            var e = dash &+ 1
            while self[e] != 0, self[e] != 0x2D { e &+= 1 }
            if e &- dash == 4 { from = dash &+ 1; dash = e }
        }
        let n = dash &- from
        guard n == 2 || n == 3 else { return TagList() }
        let key = UInt32(self[from]) &<< 24 | UInt32(self[from &+ 1]) &<< 16 | UInt32(n == 3 ? self[from &+ 2] : 0x20) &<< 8
        let lo = partitionPoint(LanguageTable.keys.count) { LanguageTable.keys[$0] & 0xFFFF_FF00 < key }
        var list = TagList()
        if lo < LanguageTable.keys.count, LanguageTable.keys[lo] & 0xFFFF_FF00 == key {
            let start = Int(LanguageTable.starts[lo])
            for i in 0..<Int(LanguageTable.keys[lo] & 0xFF) { list.add(Tag(rawValue: LanguageTable.tags[start &+ i])) }
        } else if n == 3 {
            // Unlisted three-letter codes are usually their own tag.
            list.add(Tag(rawValue: key & ~0x2020_2000 | 0x20))
        }
        return list
    }

    /// Tags that depend on more than the language code.
    private func special(dash: Int, limit: Int) -> TagList? {
        if limit >= 7, limit &- dash >= 5 {
            func has(_ s: String) -> Bool { contains(s, from: dash, limit: limit) }
            if has("-fonnapa") { return TagList("APPH") }
            if has("-polyton") { return TagList("PGR ") }
            if has("-arevmda") { return TagList("HYE ") }
            if has("-provenc") { return TagList("PRO ") }
            if has("-fonipa") { return TagList("IPPH") }
            if has("-fonupa") { return TagList("UPPH") }
            if has("-geok") { return TagList("KGE ") }
            if has("-syre") { return TagList("SYRE") }
            if has("-syrj") { return TagList("SYRJ") }
            if has("-syrn") { return TagList("SYRN") }
        }
        func region(_ s: String) -> Bool { contains(s, from: 0, limit: limit) }
        // Chinese languages: script first, then what the region writes.
        let c0 = self[0], c1 = self[1], c2 = self[2]
        let code = UInt32(c0) &<< 16 | UInt32(c1) &<< 8 | UInt32(dash == 3 ? c2 : 0)
        let isChinese = switch code {
        case 0x7A6800 where dash == 2: true // zh
        case 0x63646F, 0x636A79, 0x636D6E, 0x636E70, 0x637078, 0x637370, 0x637A68, 0x637A6F: true // cdo cjy cmn cnp cpx csp czh czo
        case 0x67616E, 0x68616B, 0x686E6D, 0x68736E, 0x6C7568, 0x6D6E70, 0x6E616E, 0x736A63, 0x777575: true // gan hak hnm hsn luh mnp nan sjc wuu
        default: false
        }
        if isChinese {
            if equals("zh-min-nan") || equals("zh-min") { return TagList("ZHS ") }
            let hant = has("-hant", at: dash) && !isWordByte(self[dash &+ 5]), hans = has("-hans", at: dash) && !isWordByte(self[dash &+ 5])
            if hant, has("-hk", at: dash &+ 5), !isWordByte(self[dash &+ 8]) { return TagList("ZHH ") }
            if hant, has("-mo", at: dash &+ 5), !isWordByte(self[dash &+ 8]) { return TagList("ZHTM", "ZHH ") }
            if hans { return TagList("ZHS ") }
            if hant { return TagList("ZHT ") }
            if region("-hk") { return TagList("ZHH ") }
            if region("-mo") { return TagList("ZHTM", "ZHH ") }
            if region("-tw") { return TagList("ZHT ") }
        }
        if starts("lzh-hans") || starts("yue-hans") { return TagList("ZHS ") }
        if starts("ga-latg") { return TagList("IRT ") }
        if equals("art-lojban") { return TagList("JBO ") }
        if equals("i-navajo") { return TagList("NAV ", "ATH ") }
        if equals("i-hak") { return TagList("ZHS ") }
        if equals("i-lux") { return TagList("LTZ ") }
        if equals("no-bok") { return TagList("NOR ") }
        if equals("no-nyn") { return TagList("NYN ") }
        if has("mnw-", at: 0), region("-th") { return TagList("MONT") }
        if has("ro-", at: 0), region("-md") { return TagList("MOL ", "ROM ") }
        return nil
    }
}
