// FontCore/Tag.swift

/// Four letters that name a table, script, language, feature or axis.
@frozen
public struct Tag: Hashable, Comparable, BitwiseCopyable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: UInt32

    @inlinable public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
    /// Text that is too short gets spaces at the end.
    public init(ascii text: String) {
        var v: UInt32 = 0, n = 0
        for c in text.utf8 where n < 4 { v = v &<< 8 | UInt32(c); n &+= 1 }
        while n < 4 { v = v &<< 8 | 0x20; n &+= 1 }
        rawValue = v
    }
    public init(stringLiteral text: String) { self.init(ascii: text) }

    public var string: String {
        var s = ""
        for shift in [24, 16, 8, 0] as [UInt32] { s.unicodeScalars.append(Unicode.Scalar(UInt8(truncatingIfNeeded: rawValue &>> shift))) }
        return s
    }
    @inlinable public static func < (a: Tag, b: Tag) -> Bool { a.rawValue < b.rawValue }

    // MARK: - Tables
    public static let head = Tag(0x6865_6164), hhea = Tag(0x6868_6561), maxp = Tag(0x6D61_7870), hmtx = Tag(0x686D_7478), vhea = Tag(0x7668_6561)
    public static let vmtx = Tag(0x766D_7478), os2 = Tag(0x4F53_2F32), post = Tag(0x706F_7374), name = Tag(0x6E61_6D65), cmap = Tag(0x636D_6170)
    public static let loca = Tag(0x6C6F_6361), glyf = Tag(0x676C_7966), cff = Tag(0x4346_4620), cff2 = Tag(0x4346_4632), kern = Tag(0x6B65_726E)
    public static let gdef = Tag(0x4744_4546), gsub = Tag(0x4753_5542), gpos = Tag(0x4750_4F53), fvar = Tag(0x6676_6172), avar = Tag(0x6176_6172)
    public static let gvar = Tag(0x6776_6172), hvar = Tag(0x4856_4152), vvar = Tag(0x5656_4152), mvar = Tag(0x4D56_4152), stat = Tag(0x5354_4154)
    public static let cpal = Tag(0x4350_414C), colr = Tag(0x434F_4C52), sbix = Tag(0x7362_6978), svg = Tag(0x5356_4720), cbdt = Tag(0x4342_4454)
    public static let cblc = Tag(0x4342_4C43), fpgm = Tag(0x6670_676D), prep = Tag(0x7072_6570), cvt = Tag(0x6376_7420), gasp = Tag(0x6761_7370)
    public static let morx = Tag(0x6D6F_7278), kerx = Tag(0x6B65_7278), trak = Tag(0x7472_616B), mort = Tag(0x6D6F_7274), vorg = Tag(0x564F_5247)
    public static let ankr = Tag(0x616E_6B72), feat = Tag(0x6665_6174), ltag = Tag(0x6C74_6167), hvgl = Tag(0x6876_676C), hvpm = Tag(0x6876_706D)
    public static let varc = Tag(0x5641_5243), math = Tag(0x4D41_5448), base = Tag(0x4241_5345), cvar = Tag(0x6376_6172)

    // MARK: - Scripts, features and axes
    public static let dflt = Tag(0x4446_4C54), latn = Tag(0x6C61_746E), hebr = Tag(0x6865_6272), hang = Tag(0x6861_6E67), ccmp = Tag(0x6363_6D70)
    public static let locl = Tag(0x6C6F_636C), rlig = Tag(0x726C_6967), rclt = Tag(0x7263_6C74), calt = Tag(0x6361_6C74), clig = Tag(0x636C_6967)
    public static let liga = Tag(0x6C69_6761), isol = Tag(0x6973_6F6C), fina = Tag(0x6669_6E61), medi = Tag(0x6D65_6469), `init` = Tag(0x696E_6974)
    public static let curs = Tag(0x6375_7273), dist = Tag(0x6469_7374), abvm = Tag(0x6162_766D), blwm = Tag(0x626C_776D), mark = Tag(0x6D61_726B)
    public static let mkmk = Tag(0x6D6B_6D6B), rvrn = Tag(0x7276_726E), ltra = Tag(0x6C74_7261), ltrm = Tag(0x6C74_726D), rtla = Tag(0x7274_6C61)
    public static let rtlm = Tag(0x7274_6C6D), frac = Tag(0x6672_6163), numr = Tag(0x6E75_6D72), dnom = Tag(0x646E_6F6D), wght = Tag(0x7767_6874)
    public static let wdth = Tag(0x7764_7468), opsz = Tag(0x6F70_737A), slnt = Tag(0x736C_6E74), ljmo = Tag(0x6C6A_6D6F), vjmo = Tag(0x766A_6D6F)
    public static let tjmo = Tag(0x746A_6D6F), nukt = Tag(0x6E75_6B74), akhn = Tag(0x616B_686E), rphf = Tag(0x7270_6866), rkrf = Tag(0x726B_7266)
    public static let pref = Tag(0x7072_6566), blwf = Tag(0x626C_7766), abvf = Tag(0x6162_7666), half = Tag(0x6861_6C66), pstf = Tag(0x7073_7466)
    public static let vatu = Tag(0x7661_7475), cjct = Tag(0x636A_6374), pres = Tag(0x7072_6573), abvs = Tag(0x6162_7673), blws = Tag(0x626C_7773)
    public static let psts = Tag(0x7073_7473), haln = Tag(0x6861_6C6E), rand = Tag(0x7261_6E64), harf = Tag(0x4861_7266), HARF = Tag(0x4841_5246)
    public static let buzz = Tag(0x4275_7A7A), BUZZ = Tag(0x4255_5A5A), vkrn = Tag(0x766B_726E), vert = Tag(0x7665_7274), stch = Tag(0x7374_6368)
    public static let aalt = Tag(0x6161_6C74), fin2 = Tag(0x6669_6E32), fin3 = Tag(0x6669_6E33), med2 = Tag(0x6D65_6432), mset = Tag(0x6D73_6574)
    public static let cfar = Tag(0x6366_6172), dfltLanguage = Tag(0x6466_6C74), mymr = Tag(0x6D79_6D72), ital = Tag(0x6974_616C)
}

/// The number of a glyph in its font. 0 is what fonts show for characters that they don't have.
@frozen
public struct GlyphID: Hashable, Comparable, BitwiseCopyable, Sendable {
    public let rawValue: UInt32
    public static let notdef = GlyphID(rawValue: 0)
    @inlinable public init(rawValue: UInt32) { self.rawValue = rawValue }
    @inlinable public init(_ id: UInt16) { rawValue = UInt32(id) }
    @inlinable public static func < (a: GlyphID, b: GlyphID) -> Bool { a.rawValue < b.rawValue }
}

/// A number from -2 to 2 in steps of 1/16384, as fonts store positions on their axes.
@frozen
public struct F2Dot14: Hashable, Comparable, BitwiseCopyable, Sendable {
    public var rawValue: Int16
    public static let zero = F2Dot14(rawValue: 0)
    @inlinable public init(rawValue: Int16) { self.rawValue = rawValue }
    @inlinable public init(float v: Float) { rawValue = Int16((max(-2, min(1.99993896484375, v)) * 16384).rounded()) }
    @inlinable public var asFloat: Float { Float(rawValue) * (1 / 16384) }
    @inlinable public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
