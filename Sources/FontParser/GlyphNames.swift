// FontParser/GlyphNames.swift

import FontCore

/// What a font calls its glyphs. Those without a name are `gid` and their number.
public struct GlyphNames: Sendable {
    /// Empty where there is none.
    private var names: [String] = []

    public init(_ face: FontFace) {
        let b = face.bytes, count = face.glyphCount
        func text(_ r: Range<Int>) -> String { var s: [UInt8] = []; s.append(b, r); return String(decoding: s, as: UTF8.self) }
        if let post = face.range(of: .post), post.count >= 32, [0x10000, 0x20000].contains(b.u32(post.lowerBound)) {
            if b.u32(post.lowerBound) == 0x10000 { names = macNames; return }
            let at = post.lowerBound &+ 34, n = b.fit(b.u16(at &- 2), at, 2)
            var own: [String] = [], p = at &+ n &* 2
            while p < post.upperBound, p &+ 1 &+ b.u8(p) <= post.upperBound { own.append(text(p &+ 1..<p &+ 1 &+ b.u8(p))); p &+= 1 &+ b.u8(p) }
            for i in 0..<n {
                let k = b.u16(at &+ i &* 2)
                names.append(k < 258 ? macNames[k] : k &- 258 < own.count ? own[k &- 258] : "")
            }
        } else if let table = face.range(of: .cff), let cff = CFFTable(b, table, isCFF2: false), !cff.isCID {
            names = cff.names(b).prefix(count).map { id in id < 391 ? cffNames[id] : cff.strings.range(b, id &- 391).map(text) ?? "" }
        }
    }

    /// The numbers that `post` and `CFF ` tables have for well-known names.
    package static let standard = numbers(macNames), standardCFF = numbers(cffNames)
    private static func numbers(_ names: [String]) -> [String: Int] { var d: [String: Int] = [:]; for (i, n) in names.enumerated() { d[n] = i }; return d }

    /// The character that a name stands for by Adobe's lists and rules, or `nil` for names of variants, ligatures without a character, and the like.
    public static func character(named name: String) -> Unicode.Scalar? {
        if let c = characters[name] { return Unicode.Scalar(c) }
        let s = Array(name.utf8), digits = s.starts(with: "uni".utf8) && s.count == 7 ? s[3...] : s.first == 0x75 && 5...7 ~= s.count ? s[1...] : []
        var v: UInt32 = 0
        for c in digits {
            switch c {
            case 0x30...0x39: v = v &<< 4 | UInt32(c &- 0x30)
            case 0x41...0x46: v = v &<< 4 | UInt32(c &- 0x37)
            default: return nil
            }
        }
        return v == 0 ? nil : Unicode.Scalar(v)
    }
    private static let characters: [String: UInt32] = {
        let words = glyphList.split(separator: " ")
        var d = [String: UInt32](minimumCapacity: words.count / 2)
        for i in stride(from: 0, to: words.count &- 1, by: 2) { d[String(words[i])] = UInt32(words[i &+ 1], radix: 16) }
        return d
    }()
    /// The well-known name with a number in `CFF ` tables.
    static func standardName(_ id: Int) -> String { cffNames.indices.contains(id) ? cffNames[id] : "" }

    public subscript(_ glyph: UInt32) -> String {
        let name = Int(glyph) < names.count ? names[Int(glyph)] : ""
        return name.isEmpty ? "gid\(glyph)" : name
    }
}

/// Names that `post` tables can give by number.
private let macNames = """
    .notdef .null nonmarkingreturn space exclam quotedbl numbersign dollar percent ampersand quotesingle parenleft parenright asterisk plus comma hyphen period slash zero one \
    two three four five six seven eight nine colon semicolon less equal greater question at A B C D E F G H I J K L M N O P Q R S T U V W X Y Z bracketleft backslash \
    bracketright asciicircum underscore grave a b c d e f g h i j k l m n o p q r s t u v w x y z braceleft bar braceright asciitilde Adieresis Aring Ccedilla Eacute Ntilde \
    Odieresis Udieresis aacute agrave acircumflex adieresis atilde aring ccedilla eacute egrave ecircumflex edieresis iacute igrave icircumflex idieresis ntilde oacute ograve \
    ocircumflex odieresis otilde uacute ugrave ucircumflex udieresis dagger degree cent sterling section bullet paragraph germandbls registered copyright trademark acute \
    dieresis notequal AE Oslash infinity plusminus lessequal greaterequal yen mu partialdiff summation product pi integral ordfeminine ordmasculine Omega ae oslash \
    questiondown exclamdown logicalnot radical florin approxequal Delta guillemotleft guillemotright ellipsis nonbreakingspace Agrave Atilde Otilde OE oe endash emdash \
    quotedblleft quotedblright quoteleft quoteright divide lozenge ydieresis Ydieresis fraction currency guilsinglleft guilsinglright fi fl daggerdbl periodcentered \
    quotesinglbase quotedblbase perthousand Acircumflex Ecircumflex Aacute Edieresis Egrave Iacute Icircumflex Idieresis Igrave Oacute Ocircumflex apple Ograve Uacute \
    Ucircumflex Ugrave dotlessi circumflex tilde macron breve dotaccent ring cedilla hungarumlaut ogonek caron Lslash lslash Scaron scaron Zcaron zcaron brokenbar Eth eth \
    Yacute yacute Thorn thorn minus multiply onesuperior twosuperior threesuperior onehalf onequarter threequarters franc Gbreve gbreve Idotaccent Scedilla scedilla Cacute \
    cacute Ccaron ccaron dcroat
    """.split(separator: " ").map { String($0) }

/// Names that `CFF ` tables can give by number.
private let cffNames = """
    .notdef space exclam quotedbl numbersign dollar percent ampersand quoteright parenleft parenright asterisk plus comma hyphen period slash zero one two three four five six \
    seven eight nine colon semicolon less equal greater question at A B C D E F G H I J K L M N O P Q R S T U V W X Y Z bracketleft backslash bracketright asciicircum \
    underscore quoteleft a b c d e f g h i j k l m n o p q r s t u v w x y z braceleft bar braceright asciitilde exclamdown cent sterling fraction yen florin section currency \
    quotesingle quotedblleft guillemotleft guilsinglleft guilsinglright fi fl endash dagger daggerdbl periodcentered paragraph bullet quotesinglbase quotedblbase \
    quotedblright guillemotright ellipsis perthousand questiondown grave acute circumflex tilde macron breve dotaccent dieresis ring cedilla hungarumlaut ogonek caron emdash \
    AE ordfeminine Lslash Oslash OE ordmasculine ae dotlessi lslash oslash oe germandbls onesuperior logicalnot mu trademark Eth onehalf plusminus Thorn onequarter divide \
    brokenbar degree thorn threequarters twosuperior registered minus eth multiply threesuperior copyright Aacute Acircumflex Adieresis Agrave Aring Atilde Ccedilla Eacute \
    Ecircumflex Edieresis Egrave Iacute Icircumflex Idieresis Igrave Ntilde Oacute Ocircumflex Odieresis Ograve Otilde Scaron Uacute Ucircumflex Udieresis Ugrave Yacute \
    Ydieresis Zcaron aacute acircumflex adieresis agrave aring atilde ccedilla eacute ecircumflex edieresis egrave iacute icircumflex idieresis igrave ntilde oacute \
    ocircumflex odieresis ograve otilde scaron uacute ucircumflex udieresis ugrave yacute ydieresis zcaron exclamsmall Hungarumlautsmall dollaroldstyle dollarsuperior \
    ampersandsmall Acutesmall parenleftsuperior parenrightsuperior twodotenleader onedotenleader zerooldstyle oneoldstyle twooldstyle threeoldstyle fouroldstyle fiveoldstyle \
    sixoldstyle sevenoldstyle eightoldstyle nineoldstyle commasuperior threequartersemdash periodsuperior questionsmall asuperior bsuperior centsuperior dsuperior esuperior \
    isuperior lsuperior msuperior nsuperior osuperior rsuperior ssuperior tsuperior ff ffi ffl parenleftinferior parenrightinferior Circumflexsmall hyphensuperior Gravesmall \
    Asmall Bsmall Csmall Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall Ksmall Lsmall Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall Tsmall Usmall Vsmall Wsmall Xsmall \
    Ysmall Zsmall colonmonetary onefitted rupiah Tildesmall exclamdownsmall centoldstyle Lslashsmall Scaronsmall Zcaronsmall Dieresissmall Brevesmall Caronsmall \
    Dotaccentsmall Macronsmall figuredash hypheninferior Ogoneksmall Ringsmall Cedillasmall questiondownsmall oneeighth threeeighths fiveeighths seveneighths onethird \
    twothirds zerosuperior foursuperior fivesuperior sixsuperior sevensuperior eightsuperior ninesuperior zeroinferior oneinferior twoinferior threeinferior fourinferior \
    fiveinferior sixinferior seveninferior eightinferior nineinferior centinferior dollarinferior periodinferior commainferior Agravesmall Aacutesmall Acircumflexsmall \
    Atildesmall Adieresissmall Aringsmall AEsmall Ccedillasmall Egravesmall Eacutesmall Ecircumflexsmall Edieresissmall Igravesmall Iacutesmall Icircumflexsmall \
    Idieresissmall Ethsmall Ntildesmall Ogravesmall Oacutesmall Ocircumflexsmall Otildesmall Odieresissmall OEsmall Oslashsmall Ugravesmall Uacutesmall Ucircumflexsmall \
    Udieresissmall Yacutesmall Thornsmall Ydieresissmall 001.000 001.001 001.002 001.003 Black Bold Book Light Medium Regular Roman Semibold
    """.split(separator: " ").map { String($0) }
