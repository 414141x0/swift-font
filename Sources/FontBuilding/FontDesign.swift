// FontBuilding/FontDesign.swift
// What a font is made of, before it is a file.

import FontCore
import FontGraphics
import FontParser

/// A place in the design space, by what people see: `[.wght: 700]`. Axes that aren't there are at their default.
public typealias DesignLocation = [Tag: Float]

/// A number that may be another one elsewhere in the design space.
///
///     let height: DesignNumber = 700
///     let stem = DesignNumber(80, [[.wght: 900]: 210])
public struct DesignNumber: Hashable, Sendable, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral {
    public var value: Float
    public var others: [DesignLocation: Float]
    /// What is added at some sizes, both in pixels. Only rules know this.
    public var pixels: [Int: Int] = [:]
    public init(_ value: Float, _ others: [DesignLocation: Float] = [:]) { self.value = value; self.others = others }
    public init(integerLiteral v: Int) { self.init(Float(v)) }
    public init(floatLiteral v: Double) { self.init(Float(v)) }
}

public struct DesignPoint: Hashable, Sendable {
    public var x, y: DesignNumber
    /// A point of the glyph that this place follows when instructions move it.
    public var contourPoint: Int?
    public init(x: DesignNumber, y: DesignNumber) { self.x = x; self.y = y }
}

/// Something to read, in English and maybe in other languages, by tags such as `de` or `zh-tw`.
public struct TranslatedText: Hashable, Sendable, ExpressibleByStringLiteral {
    public var text: String
    public var others: [String: String]
    public init(_ text: String, _ others: [String: String] = [:]) { self.text = text; self.others = others }
    public init(stringLiteral text: String) { self.init(text) }
}

/// What is wrong with a design.
public enum FontDesignError: Error, Hashable, Sendable {
    case unknownGlyph(String)
    /// `GlyphRule.sameAs` names a rule that isn't in `lookups`.
    case unknownLookup(String)
    case twoGlyphs(String)
    /// Two glyphs want the same character.
    case twoGlyphsFor(UInt32)
    case unknownAxis(Tag)
    /// The outlines of a glyph have other lines and curves elsewhere in the design space, so there is nothing in between.
    case mastersDiffer(String)
    /// Two masters are in the same place, or one is where the default is.
    case sameLocation
    /// A glyph is part of itself.
    case circle(String)
    /// The glyph's picture isn't a PNG file.
    case badPicture(String)
    /// The hints of a glyph name stems that aren't there, or are more than 96.
    case badHints(String)
    /// A mark belongs to two groups of the same rule, or a pair of glyphs has two values.
    case contradiction(String)
    /// More of something than this table can hold.
    case tooMuch(Tag)
}

/// Where in the design space something is so.
///
///     GlyphPart("serif", dx: 40, dy: 0, if: .all([.axis(.wght, 400...900), .not(.axis(.opsz, 8...12))]))
public indirect enum PartCondition: Hashable, Sendable {
    /// While an axis is in this range.
    case axis(Tag, ClosedRange<Float>)
    /// While a number that changes along the axes is above 0.
    case above(DesignNumber)
    case all([PartCondition]), any([PartCondition])
    case not(PartCondition)
}

/// A glyph that is part of another one.
public struct GlyphPart: Hashable, Sendable {
    public var glyph: String
    public var transform: AffineTransform2D
    /// Where on some axes the part is drawn, whatever the font is set to. On all others it goes along with the glyph. A font with such parts
    /// needs an app that knows the table `VARC`.
    public var location: DesignLocation = [:]
    /// When the part is there. Always, if this is `nil`; what counts is the glyph's shape at the default. This, too, needs an app that knows `VARC`.
    public var condition: PartCondition?
    public init(_ glyph: String, _ transform: AffineTransform2D = .identity, at location: DesignLocation = [:], if condition: PartCondition? = nil) {
        self.glyph = glyph; self.transform = transform; self.location = location; self.condition = condition
    }
    public init(_ glyph: String, dx: Float, dy: Float, if condition: PartCondition? = nil) { self.init(glyph, .translation(dx: dx, dy: dy), if: condition) }
}

/// What a glyph looks like at one place of the design space.
public struct GlyphShape: Equatable, Sendable {
    public var advance: Float
    public var path: Path
    public var parts: [GlyphPart]
    /// Where other glyphs attach. A base has `top`, and a mark that goes there `_top`; ligatures have `top_1`, `top_2` and so on; and
    /// letters that hold on to each other `entry` and `exit`.
    public var anchors: [String: Point2D]
    /// How far vertical lines go on, and where the glyph starts in them. The font's height if `nil`.
    public var verticalAdvance: Float?, verticalOrigin: Float?

    public init(advance: Float = 0, path: Path = Path(), parts: [GlyphPart] = [], anchors: [String: Point2D] = [:], verticalAdvance: Float? = nil, verticalOrigin: Float? = nil) {
        self.advance = advance; self.path = path; self.parts = parts; self.anchors = anchors
        self.verticalAdvance = verticalAdvance; self.verticalOrigin = verticalOrigin
    }
}

public enum GlyphKind: Int, Sendable { case none, base, ligature, mark, part }

/// A PNG file for one size.
public struct GlyphPicture: Hashable, Sendable {
    /// For how many pixels per em it is made.
    public var size: Int
    public var png: [UInt8]
    /// Where its lower left corner goes, in pixels.
    public var left: Int, bottom: Int
    public init(size: Int, png: [UInt8], left: Int = 0, bottom: Int = 0) { self.size = size; self.png = png; self.left = left; self.bottom = bottom }
}

public struct GlyphDesign: Sendable {
    public var name: String
    public var characters: [Unicode.Scalar]
    /// The character and the variation selector behind it that lead to this glyph.
    public var variants: [(character: Unicode.Scalar, selector: Unicode.Scalar)] = []
    /// At the default of all axes.
    public var shape: GlyphShape
    /// Elsewhere. What is in between follows from these. Each axis that a glyph changes along needs one at its end.
    public var others: [DesignLocation: GlyphShape]
    /// `nil` if it is to be found out from the anchors and characters.
    public var kind: GlyphKind?
    /// Where the cursor can stand inside a ligature.
    public var carets: [DesignNumber] = []
    /// The same by points of the outline, if `carets` is empty.
    public var caretPoints: [Int] = []
    /// Points of the outline that others may hold on to.
    public var attachmentPoints: [Int] = []
    public var color: ColorDesign?
    public var pictures: [GlyphPicture] = []
    /// A document whose element `glyph` and the glyph's number is this glyph. `{id}` in it becomes that number.
    public var svg: String?
    /// TrueType instructions.
    public var instructions: [UInt8] = []
    /// The stems of PostScript outlines. They are found out if this is `nil`.
    public var hints: GlyphHints?

    public init(_ name: String, characters: [Unicode.Scalar] = [], _ shape: GlyphShape, others: [DesignLocation: GlyphShape] = [:]) {
        self.name = name; self.characters = characters; self.shape = shape; self.others = others
    }
    /// A glyph drawn with one path.
    ///
    ///     GlyphDesign("I", characters: ["I"], advance: 300) { $0.addRect(Rect2D(minX: 100, minY: 0, maxX: 200, maxY: 700)) }
    public init(_ name: String, characters: [Unicode.Scalar] = [], advance: Float, anchors: [String: Point2D] = [:], draw: (inout Path) -> Void = { _ in }) {
        var path = Path()
        draw(&path)
        self.init(name, characters: characters, GlyphShape(advance: advance, path: path, anchors: anchors))
    }
}

/// Something that the design space stretches along.
public struct DesignAxis: Sendable {
    /// What a value is called, such as "Bold" for 700.
    public struct Place: Sendable {
        public var value: Float
        public var name: String
        /// Everything that is called so, if it isn't only the one value.
        public var range: ClosedRange<Float>?
        /// The value that the button for bold or italic leads to.
        public var linked: Float?
        /// Whether names of fonts leave it out, as "Regular" often is.
        public var isSilent: Bool
        public init(_ value: Float, _ name: String, range: ClosedRange<Float>? = nil, linked: Float? = nil, isSilent: Bool = false) {
            self.value = value; self.name = name; self.range = range; self.linked = linked; self.isSilent = isSilent
        }
    }
    public var tag: Tag
    public var name: String
    public var range: ClosedRange<Float>
    public var defaultValue: Float
    public var isHidden = false
    /// Bends the axis: from what people see to where that is between the masters, on the same scale.
    public var map: [Float: Float]
    public var places: [Place]
    public init(_ tag: Tag, _ name: String, _ range: ClosedRange<Float>, default value: Float, map: [Float: Float] = [:], places: [Place] = []) {
        self.tag = tag; self.name = name; self.range = range; defaultValue = value; self.map = map; self.places = places
    }
}

/// A place in the design space with a name of its own.
public struct DesignInstance: Sendable {
    public var name: String
    public var location: DesignLocation
    public var postScriptName: String?
    public init(_ name: String, _ location: DesignLocation, postScriptName: String? = nil) { self.name = name; self.location = location; self.postScriptName = postScriptName }
}

/// Which text about the font something is.
public struct NameKind: Hashable, Sendable, RawRepresentable {
    public var rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let copyright = Self(rawValue: 0), family = Self(rawValue: 1), style = Self(rawValue: 2), identifier = Self(rawValue: 3), fullName = Self(rawValue: 4)
    public static let version = Self(rawValue: 5), postScriptName = Self(rawValue: 6), trademark = Self(rawValue: 7), manufacturer = Self(rawValue: 8), designer = Self(rawValue: 9)
    public static let description = Self(rawValue: 10), manufacturerURL = Self(rawValue: 11), designerURL = Self(rawValue: 12), license = Self(rawValue: 13), licenseURL = Self(rawValue: 14)
    public static let typographicFamily = Self(rawValue: 16), typographicStyle = Self(rawValue: 17), sampleText = Self(rawValue: 19)
}

/// Heights and lines that hold for the whole font.
public struct DesignMetrics: Sendable {
    /// Above and below the baseline; the second is below zero.
    public var ascender: DesignNumber = 800, descender: DesignNumber = -200, lineGap: DesignNumber = 0
    /// From the letters `x` and `H` if `nil`.
    public var xHeight: DesignNumber?, capHeight: DesignNumber?
    /// The middle of the line.
    public var underlinePosition: DesignNumber = -100, underlineThickness: DesignNumber = 50
    /// The top of the line. A little above half the height of `x` if `nil`.
    public var strikeoutPosition: DesignNumber?, strikeoutThickness: DesignNumber = 50
    /// In degrees, below zero if the letters lean to the right.
    public var italicAngle: Float = 0
    public init() {}
}

/// A font to be made: its glyphs, what it says about itself, and how it behaves. Glyphs go by their names everywhere.
///
///     var design = FontDesign("Sticks")
///     design.glyphs.append(GlyphDesign("I", characters: ["I"], advance: 300) { $0.addRect(Rect2D(minX: 100, minY: 0, maxX: 200, maxY: 700)) })
///     let file = try design.build()
public struct FontDesign: Sendable {
    public enum Outlines: Sendable {
        /// Quadratic curves with a `glyf` table. Cubic ones are replaced by ones that are at most this many units away.
        case trueType(tolerance: Float = 1)
        /// Cubic curves with a `CFF ` table, or `CFF2` if there are axes.
        case postScript
    }

    public var family: String, style: String
    /// Other texts. Those that aren't here but have to be are made up.
    public var names: [NameKind: String] = [:]
    /// Texts in other languages, by tags such as `de` or `zh-tw`.
    public var translatedNames: [String: [NameKind: String]] = [:]
    public var version: Float = 1
    /// Four letters for who made it.
    public var vendor: Tag = "NONE"
    public var unitsPerEm: Int
    public var metrics = DesignMetrics()
    /// From 1 to 1000 and from 1 to 9. Found in the name of the style at first.
    public var weight: Int, width: Int
    public var isItalic: Bool, isMonospaced = false
    /// When it was made and changed, in seconds since 1904. Two files from the same design are the same.
    public var dates: (created: Int, modified: Int) = (0, 0)

    public var axes: [DesignAxis] = []
    public var instances: [DesignInstance] = []
    /// How apps put names of styles together. Made from the axes if `nil`.
    public var styles: StyleNames?

    /// The first one is shown for characters that the font doesn't have. If it isn't called `.notdef`, a box is added.
    public var glyphs: [GlyphDesign] = []
    public var outlines = Outlines.trueType()
    /// Whether PostScript outlines are looked through for what they have in common, which is then there only once. Files get smaller, and take
    /// longer to make.
    public var sharesOutlines = true
    /// Whether PostScript outlines come with what helps to fit them to pixels: the stems of each glyph, and the heights and thicknesses that letters
    /// share. All of this is found by looking at them, but for what `stems` and `GlyphDesign.hints` say.
    public var fitsOutlines = true
    /// Heights and thicknesses that letters with PostScript outlines share. They are found out if this is `nil`.
    public var stems: SharedStems?
    /// Whether glyphs keep their names in the file. They help those who look inside, and take some room. `CFF ` can't do without.
    public var keepsGlyphNames = true

    /// Ligatures, alternates, positions and so on. What anchors and `kerning` say needs no rules here.
    public var features: [LayoutFeature] = []
    /// Rules that are followed in this order, before all others. `GlyphRule.sameAs` calls them by name.
    public var lookups: [GlyphLookup] = []
    public var kerning: [Kerning] = []
    public var baselines: [ScriptBaselines] = []
    public var math: MathDesign?
    /// What apps can do to make lines shorter or longer.
    public var justification: [ScriptJustification] = []

    /// Colours for glyphs that take theirs from a palette. All palettes have the same number of them.
    public var palettes: [[ColorRGBA]] = []
    public var pictureFormat = PictureFormat.apple
    public enum PictureFormat: Sendable { case /** `sbix` */ apple, /** `CBDT` and `CBLC` */ google }

    public var hinting: HintingDesign?
    /// Tables of any kind, made elsewhere. They go before those that follow from the design.
    public var tables: [Tag: [UInt8]] = [:]
    /// Single numbers that count instead of what follows from the design, such as `[.embedding: 4]`.
    public var fields: [TableField: Int] = [:]
    /// Rules of the font that this one began as.
    var takenOver: [Tag: [UInt8]] = [:]

    public init(_ family: String, _ style: String = "Regular", unitsPerEm: Int = 1000) {
        self.family = family; self.style = style; self.unitsPerEm = unitsPerEm
        let s = style.lowercased().utf8.filter { $0 != 0x20 && $0 != 0x2D }
        func has(_ word: String) -> Bool { !Self.places(of: Array(word.utf8), in: s).isEmpty }
        func number(_ words: [(String, Int)]) -> Int? { words.first { has($0.0) }?.1 }
        weight = number([("extralight", 200), ("ultralight", 200), ("semibold", 600), ("demibold", 600), ("extrabold", 800), ("ultrabold", 800),
                         ("thin", 100), ("light", 300), ("medium", 500), ("bold", 700), ("black", 900), ("heavy", 900)]) ?? 400
        width = number([("ultracondensed", 1), ("extracondensed", 2), ("semicondensed", 4), ("semiexpanded", 6), ("extraexpanded", 8), ("ultraexpanded", 9),
                        ("condensed", 3), ("expanded", 7)]) ?? 5
        isItalic = has("italic") || has("oblique")
    }

    /// Where a text is in another.
    static func places(of word: [UInt8], in text: [UInt8]) -> [Int] {
        text.count < word.count ? [] : (0...text.count &- word.count).filter { i in word.indices.allSatisfy { text[i &+ $0] == word[$0] } }
    }
}

/// TrueType instructions for the whole font.
public struct HintingDesign: Sendable {
    /// The numbers that `cvt ` holds.
    public var values: [DesignNumber] = []
    /// `fpgm` and `prep`.
    public var functions: [UInt8] = [], preparation: [UInt8] = []
    /// What the instructions need: points in the twilight zone, storage, functions, the stack and so on, as in `maxp`.
    public var twilightPoints = 0, storage = 0, functionCount = 0, stackDepth = 0
    /// Up to which size, in pixels, glyphs are fitted to the grid, smoothed, or both, as in `gasp`.
    public var ranges: [(size: Int, flags: Int)] = [(0xFFFF, 0xF)]
    public init() {}
}

/// How the baselines of other scripts lie, as in `BASE`.
public struct ScriptBaselines: Sendable {
    public var script: Tag
    /// The one that glyphs of this script stand on.
    public var usual: Tag
    /// Such as `romn`, `ideo` or `hang`.
    public var positions: [Tag: DesignNumber]
    public var isVertical = false
    /// How far down and up letters reach, by language. `dflt` is for all others.
    public var extents: [Tag: ClosedRange<Float>] = [:]
    public init(_ script: Tag, usual: Tag = "romn", _ positions: [Tag: DesignNumber]) { self.script = script; self.usual = usual; self.positions = positions }
}

/// A number at a fixed place of a table.
public struct TableField: Hashable, Sendable {
    public var table: Tag
    /// Where it starts, and how many bytes it has.
    public var offset: Int, size: Int
    public init(_ table: Tag, at offset: Int, size: Int = 2) { self.table = table; self.offset = offset; self.size = size }
    /// What may be done with the font file: `fsType`.
    public static let embedding = Self(.os2, at: 8)
    /// `winAscent` and `winDescent`, which some systems cut letters off at.
    public static let clippedAscent = Self(.os2, at: 74), clippedDescent = Self(.os2, at: 76)
    /// The typographic sizes that a font is meant for, in twentieths of a point.
    public static let smallestSize = Self(.os2, at: 96), largestSize = Self(.os2, at: 98)
}

/// Names for parts of styles, as in `STAT`. Fonts without axes can have them too, to say how they belong together.
public struct StyleNames: Sendable {
    public struct Axis: Sendable {
        public var tag: Tag
        public var name: TranslatedText
        /// Which comes first in a name.
        public var order: Int
        public init(_ tag: Tag, _ name: TranslatedText, order: Int) { self.tag = tag; self.name = name; self.order = order }
    }
    public struct Place: Sendable {
        public var axis: Tag
        public var value: Float
        /// Everything that is called so, or the value that the button for bold or italic leads to.
        public var range: ClosedRange<Float>?, linked: Float?
        public init(_ axis: Tag, _ value: Float, range: ClosedRange<Float>? = nil, linked: Float? = nil) { self.axis = axis; self.value = value; self.range = range; self.linked = linked }
    }
    public struct Value: Sendable {
        public var name: TranslatedText
        /// More than one if only together they are called so.
        public var places: [Place]
        /// Left out of names, and not of this font but of an older one in the family.
        public var isSilent = false, isOlder = false
        public init(_ name: TranslatedText, _ places: [Place]) { self.name = name; self.places = places }
    }
    public var axes: [Axis] = []
    public var values: [Value] = []
    /// What is left if all names are silent: a text, or the number of one of the font's names.
    public var fallback: TranslatedText?, fallbackNumber = 2
    public init() {}
}
