// FontText/TextMarkup.swift
// Attributes written into the text as elements: `<b>`, `<span foreground="red" size="larger">`.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

/// The style inside an element while markup is read.
private struct MarkupStyle {
    var attributes: TextAttributes
    /// What to look for if the font changes, without the size.
    var font: FontDescriptor
    var size: Float
    /// The size that words such as `small` and percentages refer to.
    var base: Float
    var isFallbackOff = false

    init(_ a: TextAttributes) {
        attributes = a; size = a.font.size; base = a.font.size
        font = a.font.descriptor
        font.family = a.font.familyName; font.name = nil; font.style = nil; font.index = nil
        font.weight = a.font.weight; font.width = a.font.width; font.traits = a.font.traits.intersection([.italic, .bold])
    }

    mutating func apply(_ e: MarkupElement, _ source: FontSource) throws(MarkupError) {
        let before = (font, size, isFallbackOff)
        switch e.name {
        case "span": for (name, value) in e.attributes { try set(Self.plain(name), value) }
        case "b": font.weight = 700; font.traits.insert(.bold)
        case "i": font.traits.insert(.italic)
        case "tt": font.family = "Monospace"; font.cascade = []
        case "big": size *= 1.2
        case "small": size /= 1.2
        case "u": attributes.underline = .single
        case "s": attributes.strikethrough = .single
        case "sub": attributes.superscript &-= 1
        case "sup": attributes.superscript &+= 1
        case "markup": break
        default: throw MarkupError(offset: 0)
        }
        if e.name != "span", !e.attributes.isEmpty { throw MarkupError(offset: 0) }
        if before.0 != font {
            var d = font
            // Weights and widths of variable fonts would otherwise stay.
            d.variation.removeAll { $0.tag == .wght || $0.tag == .wdth }
            guard let f = Font(d, size: size, in: source) ?? Font(d.withFamily("Sans"), size: size, in: source) else { throw MarkupError(offset: 0) }
            attributes.font = f
        } else if before.1 != size { attributes.font = attributes.font.withSize(size) }
        if before.2 != isFallbackOff { attributes.font = attributes.font.withoutFallback }
        attributes.capitals = font.capitals
        if let v = e["line_height"] ?? e["line-height"], let n = Float(v) {
            let f = attributes.font
            attributes.lineHeight = .fixed(n > 1024 && !v.contains(".") ? n / 1024 : n * (f.ascent + f.descent + f.leading))
        }
    }

    /// Names can be written with `-` or `_`.
    private static func plain(_ s: String) -> String { String(s.map { $0 == "-" ? "_" : $0 }) }

    static let gravities: [(String, TextGravity)] = [("south", .south), ("east", .east), ("north", .north), ("west", .west)]

    /// 1024ths of a point, or points with a unit.
    private static func length(_ s: String) -> Float? {
        if s.hasSuffix("pt") { return Float(s.dropLast(2)) }
        return Int(s).map { Float($0) / 1024 }
    }

    private mutating func set(_ name: String, _ v: String) throws(MarkupError) {
        func need<T>(_ x: T?) throws(MarkupError) -> T { if let x { return x }; throw MarkupError(offset: 0) }
        func color() throws(MarkupError) -> RGBA { try need(RGBA(css: v)) }
        func flag() throws(MarkupError) -> Bool {
            switch v.lowercasedASCII { case "true", "yes", "t", "y", "1": return true; case "false", "no", "f", "n", "0": return false; default: throw MarkupError(offset: 0) }
        }
        func alpha() throws(MarkupError) -> Float {
            let a = v.hasSuffix("%") ? Float(v.dropLast()).map { $0 / 100 } : Int(v).map { Float($0) / 65535 }
            guard let a, a > 0, a <= 1.001 else { throw MarkupError(offset: 0) }
            return min(a, 1)
        }
        switch name {
        case "font", "font_desc":
            let d = FontDescriptor(v)
            if let f = d.family { font.family = f; font.cascade = d.cascade }
            font.weight = d.weight ?? 400; font.width = d.width ?? 100; font.traits = d.traits; font.capitals = d.capitals
            if !d.variation.isEmpty { font.variation = d.variation }
            if !d.features.isEmpty { font.features = d.features }
            if let s = d.size { size = s; base = s }
        case "font_family", "face", "family":
            let families = v.split(separator: ",").map { String($0.drop { $0 == " " }) }
            font.family = try need(families.first)
            let mine = font
            font.cascade = families.dropFirst().map { f in mine.with { $0.family = f; $0.cascade = [] } }
        case "font_size", "size":
            let words: [(String, Int)] = [("xx-small", -3), ("x-small", -2), ("small", -1), ("medium", 0), ("large", 1), ("x-large", 2), ("xx-large", 3)]
            if let w = words.first(where: { $0.0 == v }) { size = base * (w.1 < 0 ? (0 ..< -w.1).reduce(1) { k, _ in k / 1.2 } : (0..<w.1).reduce(1) { k, _ in k * 1.2 }) }
            else if v == "larger" { size *= 1.2 } else if v == "smaller" { size /= 1.2 }
            else if v.hasSuffix("%") { size = base * (try need(Float(v.dropLast()))) / 100 }
            else { size = try need(Self.length(v)); base = size }
            if !(size >= 0 && size < 1e6) { throw MarkupError(offset: 0) }
        case "font_style", "style": if try need(FontWords.find(v, in: FontWords.slants + [("Normal", false)])) { font.traits.insert(.italic) } else { font.traits.remove(.italic) }
        case "font_weight", "weight":
            let w = try need(FontWords.find(v, in: FontWords.weights + [("Normal", 400)]) ?? Float(v))
            font.weight = min(max(w, 1), 1000)
            if w >= 600 { font.traits.insert(.bold) } else { font.traits.remove(.bold) }
        case "font_stretch", "stretch", "font_width", "width": font.width = try need(FontWords.find(v, in: FontWords.widths + [("Normal", 100)]) ?? Float(v))
        case "font_variant", "variant": font.capitals = try need(FontWords.find(v, in: FontWords.capitals + [("Normal", .normal)]))
        case "font_features": attributes.features = try need(FontWords.settings(v)).map { FontFeature($0.tag, UInt32(max(0, $0.value))) }
        case "font_scale":
            let m = attributes.font.face.metrics
            switch v {
            case "none": break
            case "superscript": size *= m.superscriptSize / m.unitsPerEm
            case "subscript": size *= m.subscriptSize / m.unitsPerEm
            case "small-caps": size *= 0.8
            default: throw MarkupError(offset: 0)
            }
        case "baseline_shift":
            let m = attributes.font.face.metrics, k = size / m.unitsPerEm
            attributes.baselineOffset += v == "superscript" ? m.superscriptOffset * k : v == "subscript" ? -m.subscriptOffset * k : v == "none" ? 0 : try need(Self.length(v))
        case "rise": attributes.baselineOffset = try need(Self.length(v))
        case "color", "foreground", "fgcolor": attributes.foregroundColor = try color()
        case "background", "bgcolor": attributes.backgroundColor = try color()
        case "alpha", "fgalpha": let a = try alpha(), c = attributes.foregroundColor ?? [0, 0, 0, 1]; attributes.foregroundColor = RGBA(c.x, c.y, c.z, a)
        case "background_alpha", "bgalpha": let a = try alpha(), c = attributes.backgroundColor ?? [0, 0, 0, 1]; attributes.backgroundColor = RGBA(c.x, c.y, c.z, a)
        case "underline":
            switch v {
            case "none": attributes.underline = nil
            case "single", "single-line": attributes.underline = .single
            case "double", "double-line": attributes.underline = .double
            case "low": attributes.underline = .low
            case "error", "error-line": attributes.underline = .wave
            default: throw MarkupError(offset: 0)
            }
        case "underline_color": attributes.underlineColor = try color()
        case "overline": if v == "none" { attributes.overline = nil } else if v == "single" { attributes.overline = .single } else { throw MarkupError(offset: 0) }
        case "overline_color": attributes.overlineColor = try color()
        case "skip_ink": if v != "none", v != "auto" { throw MarkupError(offset: 0) }; attributes.skipsInk = v == "auto"
        case "strikethrough": attributes.strikethrough = try flag() ? .single : nil
        case "strikethrough_color": attributes.strikethroughColor = try color()
        case "letter_spacing": attributes.tracking = try need(Self.length(v))
        case "lang": attributes.language = LanguageTag(v)
        case "text_transform":
            switch v {
            case "none": attributes.letterCase = nil
            case "lowercase": attributes.letterCase = .lowercase
            case "uppercase": attributes.letterCase = .uppercase
            case "capitalize": attributes.letterCase = .capitalized
            default: throw MarkupError(offset: 0)
            }
        case "allow_breaks": attributes.isUnbreakable = try !flag()
        case "insert_hyphens": attributes.insertsHyphens = try flag()
        case "segment": attributes.unit = v == "word" ? .word : v == "sentence" ? .sentence : try need(nil)
        case "show":
            attributes.shows = []
            for part in v.split(separator: "|") {
                switch part { case "none": break; case "spaces": attributes.shows.insert(.spaces); case "line-breaks": attributes.shows.insert(.lineBreaks); case "ignorables": attributes.shows.insert(.ignorables); default: throw MarkupError(offset: 0) }
            }
        case "fallback": isFallbackOff = try !flag()
        case "gravity": attributes.gravity = v == "auto" ? nil : try need(Self.gravities.first { $0.0 == v }?.1)
        case "gravity_hint": attributes.orientation = v == "strong" ? .upright : v == "natural" ? .mixed : v == "line" ? .alongLine : try need(nil)
        case "line_height": if Float(v) == nil { throw MarkupError(offset: 0) }
        default: throw MarkupError(offset: 0)
        }
    }
}

extension String {
    /// Without Unicode's help.
    var lowercasedASCII: String { String(decoding: utf8.map { 0x41...0x5A ~= $0 ? $0 | 0x20 : $0 }, as: UTF8.self) }
}

extension AttributedText {
    /// Reads text with elements and attributes: `span`, `b`, `big`, `i`, `s`, `small`, `sub`, `sup`, `tt` and `u`.
    ///
    ///     let text = try AttributedText(markup: "Hello, <b>world</b> <span foreground='#c00' underline='error'>!</span>", TextAttributes(font), in: .system)
    ///
    /// Everything that isn't understood is an error.
    public init(markup: String, _ attributes: TextAttributes, paragraph: ParagraphStyle = ParagraphStyle(), in source: FontSource) throws(MarkupError) {
        self = try Self.read(markup, attributes, paragraph, source, nil).text
    }

    /// Reads markup in which `marker` stands before the letter that is a control's key, as in `_File`. That letter is underlined.
    /// Two markers stand for one.
    public static func mnemonic(markup: String, _ attributes: TextAttributes, marker: Unicode.Scalar = "_", paragraph: ParagraphStyle = ParagraphStyle(), in source: FontSource) throws(MarkupError) -> (text: AttributedText, key: Unicode.Scalar?) {
        try read(markup, attributes, paragraph, source, marker)
    }

    private static func read(_ markup: String, _ attributes: TextAttributes, _ paragraph: ParagraphStyle, _ source: FontSource, _ marker: Unicode.Scalar?) throws(MarkupError) -> (text: AttributedText, key: Unicode.Scalar?) {
        var out = AttributedText("", attributes, paragraph: paragraph), key: Unicode.Scalar?, isMarked = false
        try MarkupElement.read(markup, MarkupStyle(attributes), { (e, style) throws(MarkupError) in try style.apply(e, source) }) { text, style in
            guard let marker else { out.append(text, style.attributes); return }
            var part = ""
            for c in text.unicodeScalars {
                if c == marker, !isMarked { isMarked = true; continue }
                if isMarked, c != marker {
                    if !part.isEmpty { out.append(part, style.attributes); part = "" }
                    var a = style.attributes
                    a.underline = .low
                    out.append(String(Character(c)), a)
                    if key == nil { key = c }
                } else { part.unicodeScalars.append(c) }
                isMarked = false
            }
            if !part.isEmpty { out.append(part, style.attributes) }
        }
        return (out, key)
    }

    /// The text with its attributes written into it, for `init(markup:_:in:)` to read again. Attributes that markup has no words for are left out.
    public var markup: String {
        var out = "", at = 0
        while at < count {
            let (a, range) = attributes(at: at)
            var d = FontDescriptor(family: a.font.familyName, size: a.font.size)
            d.weight = a.font.weight; d.width = a.font.width; d.traits = a.font.traits.intersection(.italic)
            d.variation = a.font.variation.filter { $0.tag != .wght && $0.tag != .wdth }; d.features = a.font.features
            d.capitals = a.capitals == .normal ? a.font.descriptor.capitals : a.capitals
            var parts: [(String, String)] = [("font", d.text)]
            func add(_ name: String, _ v: String?) { if let v { parts.append((name, v)) } }
            func length(_ v: Float) -> String? { v == 0 ? nil : String(Int((v * 1024).rounded())) }
            if ![0, 100, 200, 300, 350, 380, 400, 500, 600, 700, 800, 900, 1000].contains(d.weight!) { add("weight", String(Int(d.weight!))) }
            add("foreground", a.foregroundColor?.css); add("background", a.backgroundColor?.css)
            add("underline", a.underline.map { $0 == .wave ? "error" : $0 == .low ? "low" : $0.lines == .double ? "double" : "single" }); add("underline_color", a.underlineColor?.css)
            add("overline", a.overline.map { _ in "single" }); add("overline_color", a.overlineColor?.css)
            add("strikethrough", a.strikethrough.map { _ in "true" }); add("strikethrough_color", a.strikethroughColor?.css)
            add("skip_ink", a.skipsInk ? nil : "none")
            add("rise", length(a.baselineOffset)); add("letter_spacing", length(a.tracking))
            add("lang", a.language.isEmpty ? nil : a.language.string)
            add("font_features", a.features.isEmpty ? nil : a.features.map { "\($0.tag.string)=\($0.value)" }.joined(separator: ","))
            add("text_transform", a.letterCase.map { $0 == .uppercase ? "uppercase" : $0 == .lowercase ? "lowercase" : "capitalize" })
            add("allow_breaks", a.isUnbreakable ? "false" : nil); add("insert_hyphens", a.insertsHyphens ? nil : "false")
            add("segment", a.unit.map { $0 == .word ? "word" : "sentence" })
            add("show", a.shows.isEmpty ? nil : [(InvisibleCharacters.spaces, "spaces"), (.lineBreaks, "line-breaks"), (.ignorables, "ignorables")].filter { a.shows.contains($0.0) }.map { $0.1 }.joined(separator: "|"))
            add("gravity", MarkupStyle.gravities.first { $0.1 == a.gravity }?.0)
            add("gravity_hint", a.orientation == .upright ? "strong" : a.orientation == .alongLine ? "line" : nil)
            if case .fixed(let h) = a.lineHeight { add("line_height", String(max(1025, Int((h * 1024).rounded())))) }
            out += "<span" + parts.map { " \($0.0)=\"\(Self.escaped($0.1))\"" }.joined() + ">"
            let script = a.superscript > 0 ? "sup" : "sub", n = abs(a.superscript)
            out += String(repeating: "<\(script)>", count: n) + Self.escaped(String(decoding: utf8[range], as: UTF8.self)) + String(repeating: "</\(script)>", count: n) + "</span>"
            at = range.upperBound
        }
        return out
    }

    /// Text with `&`, `<`, `>` and quotes written so that markup doesn't mistake them.
    public static func escaped(_ s: String) -> String {
        var out: [UInt8] = []
        for c in s.utf8 {
            switch c {
            case 0x26: out += Array("&amp;".utf8)
            case 0x3C: out += Array("&lt;".utf8)
            case 0x3E: out += Array("&gt;".utf8)
            case 0x22: out += Array("&quot;".utf8)
            case 0x27: out += Array("&apos;".utf8)
            default: out.append(c)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}

extension RGBA {
    /// `#rrggbb` or `#rrggbbaa`.
    var css: String {
        func hex(_ v: Float) -> String { let n = Int((v > 1 ? 1 : v > 0 ? v : 0) * 255 + 0.5); return (n < 16 ? "0" : "") + String(n, radix: 16) }
        return "#" + hex(x) + hex(y) + hex(z) + (w >= 1 ? "" : hex(w))
    }
}

// MARK: - Languages

extension LanguageTag {
    /// The scripts that the language is usually written in, the most important first.
    public var scripts: [Script] {
        guard let known = LanguageCharacters(self) else { return [] }
        var counts: [(script: Script, count: Int)] = []
        known.characters.forEach { c in
            let s = ShapingProperties(c).script
            if s == .common || s == .inherited || s == .unknown { return }
            if let i = counts.firstIndex(where: { $0.script == s }) { counts[i].count &+= 1 } else { counts.append((s, 1)) }
        }
        // Kana say more about Japanese than its many Chinese characters.
        return counts.sorted { ($0.script == .han ? 0 : $0.count) > ($1.script == .han ? 0 : $1.count) }.map { $0.script }
    }

    /// A sentence to show what fonts look like in the language: from the first article of the Universal Declaration of Human Rights, or a pangram.
    public var sampleText: String {
        for (tags, text) in Self.samples where tags.split(separator: " ").contains(where: { isOrRefines(LanguageTag(String($0))) }) { return text }
        guard let known = LanguageCharacters(self), let first = scripts.first, first != .latin else { return "The quick brown fox jumps over the lazy dog." }
        // Letters are better than nothing.
        var out = "", n = 0
        known.characters.forEach { c in
            if n < 24, ShapingProperties(c).script == first, !ShapingProperties(c).isMark, let u = Unicode.Scalar(c) { out.unicodeScalars.append(u); n &+= 1 }
        }
        return out
    }
    private static let samples: [(String, String)] = [
        ("de", "Zwölf Boxkämpfer jagen Viktor quer über den großen Sylter Deich."), ("fr", "Portez ce vieux whisky au juge blond qui fume."), ("es", "El pingüino Wenceslao hizo kilómetros bajo exhaustiva lluvia y frío."),
        ("it", "Tutti gli esseri umani nascono liberi ed eguali in dignità e diritti."), ("pt", "Todos os seres humanos nascem livres e iguais em dignidade e em direitos."), ("nl", "Alle mensen worden vrij en gelijk in waardigheid en rechten geboren."),
        ("sv", "Alla människor är födda fria och lika i värde och rättigheter."), ("da", "Alle mennesker er født frie og lige i værdighed og rettigheder."), ("no nb", "Alle mennesker er født frie og med samme menneskeverd og menneskerettigheter."),
        ("fi", "Kaikki ihmiset syntyvät vapaina ja tasavertaisina arvoltaan ja oikeuksiltaan."), ("is", "Hver maður er borinn frjáls og jafn öðrum að virðingu og réttindum."), ("pl", "Pchnąć w tę łódź jeża lub ośm skrzyń fig."),
        ("cs", "Příliš žluťoučký kůň úpěl ďábelské ódy."), ("hu", "Árvíztűrő tükörfúrógép."), ("tr", "Pijamalı hasta yağız şoföre çabucak güvendi."), ("vi", "Tất cả mọi người sinh ra đều được tự do và bình đẳng về nhân phẩm và quyền lợi."),
        ("ru", "Съешь ещё этих мягких французских булок, да выпей же чаю."), ("uk", "Всі люди народжуються вільними і рівними у своїй гідності та правах."), ("bg", "Всички хора се раждат свободни и равни по достойнство и права."),
        ("el", "Όλοι οι άνθρωποι γεννιούνται ελεύθεροι και ίσοι στην αξιοπρέπεια και τα δικαιώματα."), ("he", "כל בני האדם נולדו בני חורין ושווים בערכם ובזכויותיהם."), ("ar", "يولد جميع الناس أحراراً متساوين في الكرامة والحقوق."),
        ("fa", "تمام افراد بشر آزاد به دنیا می‌آیند و از لحاظ حیثیت و حقوق با هم برابرند."), ("ur", "تمام انسان آزاد اور حقوق و عزت کے اعتبار سے برابر پیدا ہوئے ہیں۔"), ("hi", "सभी मनुष्यों को गौरव और अधिकारों के मामले में जन्मजात स्वतन्त्रता और समानता प्राप्त है।"),
        ("bn", "সমস্ত মানুষ স্বাধীনভাবে সমান মর্যাদা এবং অধিকার নিয়ে জন্মগ্রহণ করে।"), ("ta", "மனிதப் பிறிவியினர் சகலரும் சுதந்திரமாகவே பிறக்கின்றனர்."), ("te", "ప్రతిపత్తిస్వత్వముల విషయమున మానవులెల్లరును జన్మతః స్వతంత్రులును సమానులును నగుదురు."),
        ("th", "มนุษย์ทั้งหลายเกิดมามีอิสระและเสมอภาคกันในเกียรติศักดิ์และสิทธิ"), ("ko", "모든 인간은 태어날 때부터 자유로우며 그 존엄과 권리에 있어 동등하다."), ("ja", "すべての人間は、生まれながらにして自由であり、かつ、尊厳と権利とについて平等である。"),
        ("zh-hant zh-tw zh-hk zh-mo", "人人生而自由，在尊嚴和權利上一律平等。"), ("zh", "人人生而自由，在尊严和权利上一律平等。"), ("ka", "ყველა ადამიანი იბადება თავისუფალი და თანასწორი თავისი ღირსებითა და უფლებებით."),
        ("hy", "Բոլոր մարդիկ ծնվում են ազատ ու հավասար իրենց արժանապատվությամբ ու իրավունքներով։"),
    ]
}

extension Font {
    /// How wide a character is on average in a language, for making a field that holds about so many of them.
    public func characterWidth(for language: LanguageTag = .none) -> Float {
        let s = language.sampleText
        var a = TextAttributes(self)
        a.language = language
        return Line(AttributedText(s, a)).bounds.width / Float(max(s.count, 1))
    }
    /// The width of the widest digit.
    public var digitWidth: Float { advances(of: glyphs(for: "0123456789")).max() ?? 0 }
    /// The same font without others to help out.
    var withoutFallback: Font { Font(face, size: size, matrix: matrix, descriptor: descriptor) }
}
