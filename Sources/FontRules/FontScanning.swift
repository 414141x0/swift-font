// FontRules/FontScanning.swift
// Finds out what there is to say about a font.

import FontCore
import FontParser
import FontShaper
import FontUnicode

extension FontPattern {
    /// Describes the font at `index` in a file, then its named instances if it is variable, and then all it can be.
    ///
    /// The numbers of instances have that of the instance above the lowest 16 bits. `wrapper` is how the file is packed: `SFNT`,
    /// `WOFF` or `WOFF2`.
    public static func all(in face: FontFace, path: String, index: Int = 0, wrapper: String = "SFNT") -> [FontPattern] {
        let shared = Facts(face, path, wrapper), axes = face.axes
        var out = [shared.describe(index, nil, isVariable: false)]
        for (i, n) in face.namedInstances.enumerated() where i < 0x7FFF {
            // The font is that already.
            if zip(n.values, axes).allSatisfy({ $0 == $1.defaultValue }) { continue }
            out.append(shared.describe(index | (i + 1) << 16, n, isVariable: false))
        }
        if axes.contains(where: { [.wght, .wdth, .opsz].contains($0.tag) && $0.minimum <= $0.defaultValue && $0.defaultValue <= $0.maximum && $0.minimum < $0.maximum }) {
            out.append(shared.describe(index, nil, isVariable: true))
        }
        return out
    }
}

/// What all instances of a font have in common.
private struct Facts {
    let face: FontFace, path: String, wrapper: String
    let characters: CharacterCoverage, languages: LanguageSet, isSymbol: Bool, spacing: Int, capability: String
    /// Sorted so that the ones to use come first.
    let names: [FontName]

    init(_ face: FontFace, _ path: String, _ wrapper: String) {
        self.face = face; self.path = path; self.wrapper = wrapper
        let b = face.bytes, os2 = face.offset(of: .os2, atLeast: 78), cmap = face.offset(of: .cmap, atLeast: 4)
        func has(_ platform: Int, _ encoding: Int?) -> Bool {
            (0..<b.fit(b.u16(cmap &+ 2), cmap &+ 4, 8)).contains { b.u16(cmap &+ 4 &+ $0 &* 8) == platform && (encoding == nil || b.u16(cmap &+ 6 &+ $0 &* 8) == encoding) }
        }
        isSymbol = cmap != 0 && has(3, 0) && !has(3, 1) && !has(3, 10) && !has(0, nil)
        let map = CharacterMap(face, findsSymbols: isSymbol), letter = map[0x41], loca = face.offset(of: .loca, atLeast: 4), hasLongOffsets = b.u16(face.offset(of: .head, atLeast: 54) &+ 50) != 0
        /// Fonts made by some programs have glyphs for control characters with nothing on them.
        func isEmpty(_ g: Int) -> Bool {
            // Without looking at the outlines, one can only be sure if all characters are the same.
            if loca == 0 { return g != Int(letter) }
            return hasLongOffsets ? b.u32(loca &+ g &* 4) == b.u32(loca &+ g &* 4 &+ 4) : b.u16(loca &+ g &* 2) == b.u16(loca &+ g &* 2 &+ 2)
        }
        var ranges: [ClosedRange<UInt32>] = [], advances: [Int] = []
        let hhea = face.offset(of: .hhea, atLeast: 36), hmtx = face.offset(of: .hmtx, atLeast: 4), long = b.u16(hhea &+ 34)
        func isClose(_ x: Int, _ y: Int) -> Bool { abs(x - y) * 33 <= max(x, y) }
        map.forEach { c, g in
            if c < 0x20 && isEmpty(Int(g)) || face.wasType1 && 0xF000...0xF0FF ~= c { return }
            if let l = ranges.last, l.upperBound &+ 1 == c { ranges[ranges.count - 1] = l.lowerBound...c } else { ranges.append(c...c) }
            guard advances.count < 3, hhea != 0, hmtx != 0, long > 0 else { return }
            let a = b.u16(hmtx &+ min(Int(g), long &- 1) &* 4)
            if a != 0, !advances.contains(where: { isClose(a, $0) }) { advances.append(a) }
        }
        characters = CharacterCoverage(ranges)
        spacing = advances.count < 2 ? 100 : advances.count == 2 && isClose(min(advances[0], advances[1]) * 2, max(advances[0], advances[1])) ? 90 : 0
        var only: String?
        if os2 != 0, b.u16(os2) >= 1, b.u16(os2) != 0xFFFF {
            // A font may say for which script the Han characters in it are made. If it names several, that says nothing.
            let pages = b.u32(os2 &+ 78), named = [(17, "ja"), (18, "zh-cn"), (19, "ko"), (20, "zh-tw")].filter { pages &>> $0.0 & 1 != 0 }
            if named.count == 1 { only = named[0].1 }
        }
        languages = isSymbol ? LanguageSet() : LanguageSet(writtenWith: characters, only: only)

        func scripts(_ tag: Tag) -> [String] {
            let t = face.offset(of: tag, atLeast: 10), list = t &+ b.u16(t &+ 4)
            if t == 0 { return [] }
            return (0..<b.fit(b.u16(list), list &+ 2, 6)).map { Tag(rawValue: UInt32(b.u32(list &+ 2 &+ $0 &* 6))).string }
        }
        var tags: [String] = []
        for t in (scripts(.gsub) + scripts(.gpos)).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) where tags.last != t && t.utf8.allSatisfy({ 0x30...0x39 ~= $0 || 0x41...0x5A ~= $0 || 0x61...0x7A ~= $0 || $0 == 0x20 }) { tags.append(t) }
        capability = ((face.hasTable(Tag(ascii: "Silf")) ? ["ttable:Silf"] : []) + tags.map { "otlayout:" + $0 }).joined(separator: " ")

        func isEnglish(_ n: FontName) -> Bool { n.platform == 1 && n.language == 0 || n.platform == 3 && n.language == 0x409 }
        names = face.names.enumerated().sorted { x, y in
            let a = x.element, b = y.element
            if a.encoding != b.encoding { return a.encoding < b.encoding }
            if a.language != b.language { return isEnglish(a) || !isEnglish(b) && a.language < b.language }
            return x.offset < y.offset
        }.map { $0.element }
    }

    func describe(_ index: Int, _ instance: NamedInstance?, isVariable: Bool) -> FontPattern {
        var p = FontPattern()
        let b = face.bytes, os2 = face.offset(of: .os2, atLeast: 68), head = face.offset(of: .head, atLeast: 54), hasOS2 = os2 != 0 && b.u16(os2) != 0xFFFF && !face.wasType1
        // Fonts with Apple's pictures have outlines that are only boxes.
        let isOutline = !face.hasTable(.sbix) && face.hasTable(.glyf) || face.hasTable(.cff) || face.hasTable(.cff2) || face.hasTable(.hvgl)
        let hasColor = face.hasTable(.colr) || face.hasTable(.sbix) || face.hasTable(.cbdt) || face.hasTable(.svg)
        p.append(.outline, .flag(isOutline ? .on : .off))
        p.append(.color, .flag(hasColor ? .on : .off))
        p.append(.scalable, .flag(isOutline || hasColor ? .on : .off))
        p.append(.variable, .flag(isVariable ? .on : .off))
        p.append(.namedInstance, .flag(index > 0xFFFF ? .on : .off))

        // The axes, of which some have a property of their own.
        var weightFactor = 1.0, widthFactor = 1.0
        for (i, a) in face.axes.enumerated() {
            let low = Double(a.minimum), normal = Double(a.defaultValue), high = Double(a.maximum), value = instance.map { Double($0.values[i]) } ?? normal
            let factor = normal == 0 ? 1 : value / normal
            if isVariable {
                if low > normal || normal > high || low == high { continue }
                switch a.tag {
                case .wght: p.append(.weight, .range(RuleWeight.fromOpenType(low), RuleWeight.fromOpenType(high)))
                case .wdth: p.append(.width, .range(low, high))
                case .opsz: p.append(.size, .range(low, high))
                default: break
                }
            } else if a.tag == .wght { weightFactor = factor } else if a.tag == .wdth { widthFactor = factor } else if a.tag == .opsz { p.append(.size, .number(value)) }
        }

        addNames(&p, instance, isVariable: isVariable)
        p.append(.file, .text(path)); p.append(.index, .integer(index))
        p.append(.fontVersion, .integer(head == 0 || face.wasType1 ? 0 : b.i32(head &+ 4))); p.append(.order, .integer(0))
        if hasOS2, !capability.isEmpty { p.append(.capability, .text(capability)) }
        let hasHints = face.hasTable(Tag(ascii: "fpgm")) || face.hasTable(Tag(ascii: "cvt ")) || face.offset(of: Tag(ascii: "prep"), atLeast: 8) != 0
        p.append(.hasHints, .flag(hasHints ? .on : .off))
        if hasOS2, b.u16(os2) >= 5, !p.has(.size), face.offset(of: .os2, atLeast: 100) != 0 {
            let low = Double(b.u16(os2 &+ 96)) / 20, high = Double(b.u16(os2 &+ 98)) / 20
            p.append(.size, low == high ? .number(low) : .range(low, high))
        }

        // Weight, width and slant, from numbers if there are any and else from words in the name of the style.
        let styles = p[.style].map { $0.text }
        func find(_ words: [(String, Double)]) -> Double? {
            for s in styles { let s = String(s.filter { $0 != " " }); for (w, v) in words where contains(s, w) { return v } }
            return nil
        }
        let isBold = hasOS2 ? b.u16(os2 &+ 62) & 0x20 != 0 : b.u16(head &+ 44) & 1 != 0, isItalic = hasOS2 ? b.u16(os2 &+ 62) & 0x201 != 0 : head != 0 && b.u16(head &+ 44) & 2 != 0
        if !p.has(.weight) { p.append(.weight, .number(hasOS2 || face.wasType1 ? RuleWeight.fromOpenType(Double(b.u16(os2 &+ 4)) * weightFactor) : find(Self.weights) ?? (isBold ? 200 : 100))) }
        if !p.has(.width) {
            let steps: InlineArray<9, Double> = [50, 63, 75, 87, 100, 113, 125, 150, 200], step = hasOS2 ? b.u16(os2 &+ 6) : 0
            p.append(.width, .number(1...9 ~= step ? steps[step &- 1] * widthFactor : find(Self.widths) ?? 100))
        }
        p.append(.slant, .integer(find([("italic", 100), ("kursiv", 100), ("oblique", 110)]).map { Int($0) } ?? (isItalic ? 100 : 0)))
        p.append(.decorative, .flag(["shadow", "caps", "antiqua", "romansc", "embosed", "dunhill"].contains { w in styles.contains { contains($0, w) } } ? .on : .off))
        var maker: [UInt8] = []
        if hasOS2 { for i in 58..<62 { let c = UInt8(b.u8(os2 &+ i)); if c == 0 { break }; maker.append(c) } }
        p.append(.foundry, .text(maker.isEmpty ? foundry : String(decoding: maker, as: UTF8.self)))

        p.append(.symbol, .flag(isSymbol ? .on : .off))
        p.append(.characters, .characters(characters)); p.append(.languages, .languages(languages))
        if spacing != 0 { p.append(.spacing, .integer(spacing)) }
        if !isOutline {
            for size in pictureSizes { p.append(.pixelSize, .number(Double(size))) }
            p.append(.antialias, .flag(.off))
        }
        p.append(.format, .text(face.wasType1 ? (GlyphNames(face)[0].hasPrefix("gid") ? "CID Type 1" : "Type 1") : face.hasTable(.cff) || face.hasTable(.cff2) ? "CFF" : "TrueType"))
        if !face.wasType1 { p.append(.wrapper, .text(wrapper)) }
        let kinds = Self.kinds(p[.family].map { $0.text })
        for k in kinds { p.append(.genericFamily, .integer(k)) }
        return p
    }

    /// Which kinds of fonts families are: those that are known, or else what their names say.
    private static func kinds(_ families: [String]) -> [Int] {
        for f in families {
            let known = known[String(f.lowercased().filter { $0 != " " })] ?? []
            if !known.isEmpty { return known }
            for (w, k) in [("mono", 3), ("sans", 2), ("serif", 1), ("emoji", 11), ("math", 12)] where contains(f, w) { return [k] }
        }
        return [0]
    }
    private static let known: [String: [Int]] = {
        var out: [String: [Int]] = [:]
        for k in genericFamilies.indices { for f in String(describing: genericFamilies[k]).split(separator: "|") { out[String(f), default: []].append(k + 1) } }
        return out
    }()
    /// The sizes in which there are pictures of the glyphs.
    private var pictureSizes: [Int] {
        let b = face.bytes, sbix = face.offset(of: .sbix, atLeast: 8)
        if sbix != 0 { return (0..<b.fit(b.u32(sbix &+ 4), sbix &+ 8, 4)).map { b.u16(sbix &+ b.u32(sbix &+ 8 &+ $0 &* 4)) } }
        for t in ["CBLC", "EBLC", "bloc"] {
            let at = face.offset(of: Tag(ascii: t), atLeast: 8)
            if at != 0 { return (0..<b.fit(b.u32(at &+ 4), at &+ 8, 48)).map { b.u8(at &+ 8 &+ $0 &* 48 &+ 45) } }
        }
        return []
    }

    private static let weights: [(String, Double)] = [
        ("thin", 0), ("extralight", 40), ("ultralight", 40), ("demilight", 55), ("semilight", 55), ("light", 50), ("book", 75), ("regular", 80), ("normal", 80), ("medium", 100),
        ("demibold", 180), ("demi", 180), ("semibold", 180), ("extrabold", 205), ("superbold", 205), ("ultrabold", 205), ("bold", 200), ("ultrablack", 215), ("superblack", 215),
        ("extrablack", 215), ("black", 210), ("heavy", 210),
    ]
    private static let widths: [(String, Double)] = [
        ("ultracondensed", 50), ("extracondensed", 63), ("semicondensed", 87), ("condensed", 75), ("normal", 100), ("semiexpanded", 113), ("extraexpanded", 150), ("ultraexpanded", 200),
        ("expanded", 125), ("extended", 125),
    ]

    /// Who made the font, according to its trademark or maker.
    private var foundry: String {
        let known = [
            ("Adobe", "adobe"), ("Bigelow", "b&h"), ("Bitstream", "bitstream"), ("Gnat", "culmus"), ("Iorsh", "culmus"), ("HanYang System", "hanyang"), ("Font21", "hwan"), ("IBM", "ibm"),
            ("International Typeface Corporation", "itc"), ("Linotype", "linotype"), ("LINOTYPE-HELL", "linotype"), ("Microsoft", "microsoft"), ("Monotype", "monotype"), ("Omega", "omega"),
            ("Tiro Typeworks", "tiro"), ("URW", "urw"), ("XFree86", "xfree86"), ("Xorg", "xorg"),
        ]
        for platform in [3, 0, 1] { for id in face.wasType1 ? [0] : [7, 8] { for n in names where n.platform == platform && n.id == id {
            if let t = face.text(of: n), let k = known.first(where: { FontRules::contains(t, $0.0) }) { return k.1 }
        } } }
        return "unknown"
    }

    private func addNames(_ p: inout FontPattern, _ instance: NamedInstance?, isVariable: Bool) {
        for platform in [3, 0, 1, 2] {
            for id in [21, 16, 1, 18, 4, 22, 17, 2] {
                // The full names of old fonts don't count.
                if face.wasType1, id == 4 { continue }
                if instance != nil, id == 22 || id == 17 || id == 4 { continue }
                if isVariable, ![21, 16, 1].contains(id) { continue }
                let property: FontProperty = [21, 16, 1].contains(id) ? .family : id == 18 || id == 4 ? .fullName : .style
                let wanted = id == 2 ? instance?.nameID ?? 2 : id
                for n in names where n.platform == platform && n.id == wanted {
                    guard let t = face.text(of: n).map(Self.trimmed), !p[property].contains(where: { isSame($0.text, t, skipsBlanks: true) }) else { continue }
                    p.append(property, .text(t)); p.append(property.languageProperty!, .text((n.platform == 1 && n.encoding == 0 && face.isMostlyHigh(n) ? "ja" : Self.language(n)) ?? "und"))
                }
            }
        }
        if !p.has(.family) {
            let file = path.split(separator: "/").last ?? "", dot = file.lastIndex(of: ".") ?? file.endIndex
            p.append(.family, .text(String(file[..<dot]))); p.append(.familyLanguage, .text("en"))
        }
        if isVariable { return }
        if !p.has(.style) { p.append(.style, .text("Regular")); p.append(.styleLanguage, .text("en")) }
        func english(_ q: FontProperty) -> String { p[q][min(p[q.languageProperty!].firstIndex(of: .text("en")) ?? 0, p[q].count - 1)].text }
        if !p.has(.fullName) { p.append(.fullName, .text(english(.family) + " " + english(.style))); p.append(.fullNameLanguage, .text("en")) }

        /// A name reduced to what is allowed in PostScript.
        func plain(_ s: String) -> String { String(decoding: s.utf8.filter { 0x30...0x39 ~= $0 || 0x41...0x5A ~= $0 || 0x61...0x7A ~= $0 }, as: UTF8.self) }
        var name = face.name(6)
        if let instance {
            name = instance.postScriptNameID.flatMap { face.name($0) }
            if name == nil { name = (face.name(25) ?? plain(face.name(16) ?? face.name(1) ?? "")) + "-" + plain(face.name(instance.nameID) ?? "") }
        }
        p.append(.postScriptName, .text(name ?? String(decoding: english(.family).utf8.map { $0 <= 0x20 || "()/<>[]{}".utf8.contains($0) ? 0x2D : $0 }, as: UTF8.self)))
    }

    private static func trimmed(_ s: String) -> String {
        let u = s.utf8, isEnd = { (c: UInt8) in c == 0x20 || c == 0x0D || c == 0x0A }
        guard let a = u.firstIndex(where: { $0 != 0x20 }), let b = u.lastIndex(where: { !isEnd($0) }), a <= b else { return "" }
        return String(decoding: u[a...b], as: UTF8.self)
    }

    /// The language of a name, `nil` if it doesn't say.
    private static func language(_ n: FontName) -> String? {
        let code: String
        switch (n.platform, n.language) {
        case (1, let l): code = l < macLanguages.count ? macLanguages[l] : "-"
        case (3, 0x404): code = "zh-tw"
        case (3, 0x804): code = "zh-cn"
        case (3, 0xC04): code = "zh-hk"
        case (3, 0x1004): code = "zh-sg"
        case (3, 0x1404): code = "zh-mo"
        case (3, 0x814): code = "nn"
        case (3, 0x818): code = "mo"
        case (3, 0x81A), (3, 0xC1A): code = "sr"
        case (3, 0x141A): code = "bs"
        case (3, 0x83C): code = "gd"
        case (3, 0x851): code = "dz"
        case (3, let l): code = WindowsLanguage.name(of: l)
        default: code = "-"
        }
        return code == "-" ? nil : code
    }

    private static func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
    private static let macLanguages = words("""
        en fr de it nl sv es da pt no he ja ar fi el is mt tr hr zh-tw ur hi th ko lt pl hu et lv - fo fa ru zh-cn nl ga sq ro cs sk sl yi sr mk bg uk be uz kk az ar hy ka mo ky tg tk mn mn ps ku ks sd bo \
        ne sa mr bn as gu pa or ml kn ta te si my km lo vi id tl ms ms am ti om so sw rw rn ny mg eo - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - cy eu ca la qu gn ay tt ug dz jw su gl \
        af br iu gd gv ga to el ik az
        """)
}
