// FontBuilding/LayoutDesign.swift
// What glyphs do when they meet: rules for `GSUB` and `GPOS`.

import FontCore

/// Moves a glyph, and what comes after it.
public struct GlyphMove: Hashable, Sendable {
    public var dx: DesignNumber, dy: DesignNumber, advance: DesignNumber, verticalAdvance: DesignNumber
    public init(dx: DesignNumber = 0, dy: DesignNumber = 0, advance: DesignNumber = 0, verticalAdvance: DesignNumber = 0) {
        self.dx = dx; self.dy = dy; self.advance = advance; self.verticalAdvance = verticalAdvance
    }
}

/// How much closer or farther some glyphs are when others follow. Of several that fit, those for single glyphs win over those for groups.
public struct Kerning: Hashable, Sendable {
    public var first: [String], second: [String]
    public var value: DesignNumber
    /// `nil` if it is to be found out from the characters.
    public var isRightToLeft: Bool?
    public init(_ first: [String], _ second: [String], _ value: DesignNumber, isRightToLeft: Bool? = nil) {
        self.first = first; self.second = second; self.value = value; self.isRightToLeft = isRightToLeft
    }
}

/// Two glyphs that follow each other, and how each moves.
public struct GlyphPair: Hashable, Sendable {
    public var first: [String], second: [String]
    public var move: GlyphMove
    /// If the second glyph moves too, it can't be the first of the next pair.
    public var secondMove: GlyphMove?
    public init(_ first: [String], _ second: [String], _ move: GlyphMove, _ secondMove: GlyphMove? = nil) { self.first = first; self.second = second; self.move = move; self.secondMove = secondMove }
}

/// A place in a text, and what to do there. Each place lists all glyphs that can be at it.
public struct ContextRule: Hashable, Sendable {
    public struct Step: Hashable, Sendable {
        public var place: Int
        public var lookup: GlyphLookup
        public init(at place: Int, _ lookup: GlyphLookup) { self.place = place; self.lookup = lookup }
    }
    /// In the order of the text.
    public var before: [[String]], glyphs: [[String]], after: [[String]]
    /// Nothing to do means that later rules have nothing to do here either.
    public var steps: [Step]
    public init(before: [[String]] = [], _ glyphs: [[String]], after: [[String]] = [], _ steps: [Step] = []) {
        self.before = before; self.glyphs = glyphs; self.after = after; self.steps = steps
    }
}

public struct MarkAnchor: Hashable, Sendable {
    public var group: String
    public var point: DesignPoint
    public init(_ group: String, _ point: DesignPoint) { self.group = group; self.point = point }
}

public enum GlyphRule: Hashable, Sendable {
    /// One glyph instead of another.
    case replace([String: String])
    /// Several glyphs instead of one.
    case split([String: [String]])
    /// Glyphs that people can choose from.
    case choose([String: [String]])
    /// One glyph instead of several. The longest that fits is taken.
    case join([[String]: String])
    /// The first rule that fits is followed.
    case inContext([ContextRule])
    /// Like `replace`, from the end of the text to its start, and only between some glyphs.
    case replaceFromEnd([String: String], before: [[String]], after: [[String]])

    case move([String: GlyphMove])
    case kern([Kerning])
    /// Of several that fit, the first counts.
    case pairs([GlyphPair])
    /// Glyphs that hold on to each other: where one is held, and where it holds the next.
    case connect(entry: [String: DesignPoint], exit: [String: DesignPoint])
    /// Marks go to where their group is in the glyph before.
    case attach([String: MarkAnchor], to: [String: [String: DesignPoint]])
    /// The same with a place for each part of a ligature.
    case attachToLigatures([String: MarkAnchor], to: [String: [[String: DesignPoint]]])
    /// The same with another mark before.
    case attachToMarks([String: MarkAnchor], to: [String: [String: DesignPoint]])

    /// The rule with this name in `FontDesign.lookups`.
    case sameAs(String)
}

/// A rule, and which glyphs it doesn't see.
public struct GlyphLookup: Hashable, Sendable {
    public struct Skipped: OptionSet, Hashable, Sendable {
        public var rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let bases = Self(rawValue: 2), ligatures = Self(rawValue: 4), marks = Self(rawValue: 8)
    }
    public var rule: GlyphRule
    public var skips: Skipped
    /// The only marks that it sees. `nil` for all.
    public var marks: [String]?
    /// For `connect`: the last glyph stays on the baseline.
    public var isRightToLeft: Bool
    /// To call it by, and to tell it from others that do the same.
    public var name: String?
    /// More rules of the same kind, for glyphs that the first has nothing for.
    public var more: [GlyphRule] = []
    public init(_ rule: GlyphRule, skips: Skipped = [], marks: [String]? = nil, isRightToLeft: Bool = false) {
        self.rule = rule; self.skips = skips; self.marks = marks; self.isRightToLeft = isRightToLeft
    }
}

/// Something that a font can do, such as ligatures.
///
///     LayoutFeature(.liga, .join([["f", "i"]: "f_i"]))
public struct LayoutFeature: Sendable {
    public struct Use: Hashable, Sendable {
        public var script: Tag
        /// An OpenType language such as `TRK `. `nil` for all, and `dflt` for those that no feature names.
        public var language: Tag?
        public init(_ script: Tag, _ language: Tag? = nil) { self.script = script; self.language = language }
    }
    /// Other rules in a part of the design space.
    public struct Variant: Sendable {
        public var ranges: [Tag: ClosedRange<Float>]
        public var lookups: [GlyphLookup]
        public init(_ ranges: [Tag: ClosedRange<Float>], _ lookups: [GlyphLookup]) { self.ranges = ranges; self.lookups = lookups }
    }
    public var tag: Tag
    /// What apps can know about a feature.
    public enum Details: Hashable, Sendable {
        /// For `cv01` to `cv99`: a hint, a text to show it with, a name for each choice, and the characters that change.
        case variant(hint: TranslatedText? = nil, sample: TranslatedText? = nil, choices: [TranslatedText] = [], characters: [UInt32] = [])
        /// For `size`: the size that the font is made for, the number of the group of fonts that differ only in that, and the sizes that it is
        /// good for, above the first and up to the second.
        case size(Float, group: Int = 0, above: Float = 0, upTo: Float = 0)
    }
    /// Rules are followed in the order of all features' rules. The same rule in several features counts as one.
    public var lookups: [GlyphLookup]
    /// Empty for all scripts and languages.
    public var uses: [Use]
    /// What menus show for `ss01` to `ss20` and `cv01` to `cv99`.
    public var name: TranslatedText?
    public var details: Details?
    /// Whether it can't be turned off. A script or language can have one of these.
    public var isRequired = false
    public var variants: [Variant]
    /// Where the ranges of variants overlap: whether only the first counts, and not all together.
    public var usesFirstVariant = false
    public init(_ tag: Tag, _ lookups: [GlyphLookup], uses: [Use] = [], name: TranslatedText? = nil, variants: [Variant] = []) {
        self.tag = tag; self.lookups = lookups; self.uses = uses; self.name = name; self.variants = variants
    }
    public init(_ tag: Tag, _ rules: GlyphRule..., uses: [Use] = [], name: TranslatedText? = nil) { self.init(tag, rules.map { GlyphLookup($0) }, uses: uses, name: name) }
}
