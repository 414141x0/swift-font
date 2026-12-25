// FontBuilding/MathDesign.swift
// What it takes to set formulas: `MATH`.

import FontCore
import FontSubsetter

/// The numbers for whole formulas, in the order of the table. The first two and the last are percentages.
public enum MathConstant: Int, CaseIterable, Sendable {
    case scriptPercentScaleDown, scriptScriptPercentScaleDown, delimitedSubFormulaMinHeight, displayOperatorMinHeight
    case mathLeading, axisHeight, accentBaseHeight, flattenedAccentBaseHeight, subscriptShiftDown, subscriptTopMax, subscriptBaselineDropMin
    case superscriptShiftUp, superscriptShiftUpCramped, superscriptBottomMin, superscriptBaselineDropMax, subSuperscriptGapMin, superscriptBottomMaxWithSubscript
    case spaceAfterScript, upperLimitGapMin, upperLimitBaselineRiseMin, lowerLimitGapMin, lowerLimitBaselineDropMin
    case stackTopShiftUp, stackTopDisplayStyleShiftUp, stackBottomShiftDown, stackBottomDisplayStyleShiftDown, stackGapMin, stackDisplayStyleGapMin
    case stretchStackTopShiftUp, stretchStackBottomShiftDown, stretchStackGapAboveMin, stretchStackGapBelowMin
    case fractionNumeratorShiftUp, fractionNumeratorDisplayStyleShiftUp, fractionDenominatorShiftDown, fractionDenominatorDisplayStyleShiftDown
    case fractionNumeratorGapMin, fractionNumDisplayStyleGapMin, fractionRuleThickness, fractionDenominatorGapMin, fractionDenomDisplayStyleGapMin
    case skewedFractionHorizontalGap, skewedFractionVerticalGap, overbarVerticalGap, overbarRuleThickness, overbarExtraAscender
    case underbarVerticalGap, underbarRuleThickness, underbarExtraDescender, radicalVerticalGap, radicalDisplayStyleVerticalGap, radicalRuleThickness
    case radicalExtraAscender, radicalKernBeforeDegree, radicalKernAfterDegree, radicalDegreeBottomRaisePercent
}

public struct MathDesign: Sendable {
    /// Bigger forms of a bracket, an arrow and so on, and pieces that can be put together to any size.
    public struct Growing: Sendable {
        public struct Piece: Sendable {
            public var glyph: String
            /// How much of its start and end can lie on its neighbours.
            public var start: Float, end: Float
            /// Whether it can be repeated, or left out.
            public var isRepeated: Bool
            public init(_ glyph: String, start: Float, end: Float, isRepeated: Bool = false) { self.glyph = glyph; self.start = start; self.end = end; self.isRepeated = isRepeated }
        }
        /// From small to big.
        public var forms: [String]
        /// From the bottom up or from the left on.
        public var pieces: [Piece]
        public var italicsCorrection: DesignNumber
        public init(forms: [String] = [], pieces: [Piece] = [], italicsCorrection: DesignNumber = 0) { self.forms = forms; self.pieces = pieces; self.italicsCorrection = italicsCorrection }
    }
    /// Kerning at a corner that depends on the height: up to each height one value, and one more above.
    public struct Corner: Sendable {
        public var heights: [DesignNumber], values: [DesignNumber]
        public init(heights: [DesignNumber] = [], values: [DesignNumber]) { self.heights = heights; self.values = values }
    }
    public struct Corners: Sendable {
        public var topRight: Corner?, topLeft: Corner?, bottomRight: Corner?, bottomLeft: Corner?
        public init(topRight: Corner? = nil, topLeft: Corner? = nil, bottomRight: Corner? = nil, bottomLeft: Corner? = nil) {
            self.topRight = topRight; self.topLeft = topLeft; self.bottomRight = bottomRight; self.bottomLeft = bottomLeft
        }
    }
    public var constants: [MathConstant: DesignNumber] = [:]
    public var italicsCorrections: [String: DesignNumber] = [:]
    /// Where accents go.
    public var topAccents: [String: DesignNumber] = [:]
    /// Glyphs whose height counts for what stands beside them.
    public var tallGlyphs: [String] = []
    public var corners: [String: Corners] = [:]
    public var minimumOverlap: Float = 0
    public var vertical: [String: Growing] = [:], horizontal: [String: Growing] = [:]
    public init() {}
}

extension FontWriter {
    /// Something for each glyph, in the order of their numbers.
    func sorted<V>(_ list: [String: V]) throws(FontDesignError) -> [(glyph: Int, value: V)] {
        var out: [(glyph: Int, value: V)] = []
        for (n, v) in list { out.append((try glyph(n), v)) }
        return out.sorted { $0.glyph < $1.glyph }
    }

    mutating func math(_ m: MathDesign) throws(FontDesignError) -> [UInt8]? {
        typealias ID = TableGraph.ID
        var graph = TableGraph()
        func value(_ n: DesignNumber, _ d: inout Draft, _ w: inout FontWriter) throws(FontDesignError) {
            let (v, row) = try w.layoutRows.row(n, &w.space)
            d.u16(v); d.link(row.map { graph.add(FontWriter.device($0)) })
        }
        var constants = Draft()
        for c in MathConstant.allCases {
            let n = m.constants[c] ?? 0
            if c.rawValue < 4 || c == .radicalDegreeBottomRaisePercent { constants.u16(rounded(n.value)) } else { try value(n, &constants, &self) }
        }
        func list(_ all: [String: DesignNumber], _ w: inout FontWriter) throws(FontDesignError) -> ID? {
            if all.isEmpty { return nil }
            let all = try w.sorted(all)
            var d = Draft()
            d.link(graph.add(coverage(all.map { $0.glyph }))); d.u16(all.count)
            for x in all { try value(x.value, &d, &w) }
            return graph.add(d)
        }
        var info = Draft()
        info.link(try list(m.italicsCorrections, &self)); info.link(try list(m.topAccents, &self))
        info.link(m.tallGlyphs.isEmpty ? nil : graph.add(coverage(try glyphs(m.tallGlyphs))))
        if m.corners.isEmpty { info.link(nil) } else {
            let all = try sorted(m.corners)
            var d = Draft()
            d.link(graph.add(coverage(all.map { $0.glyph }))); d.u16(all.count)
            for x in all {
                for c in [x.value.topRight, x.value.topLeft, x.value.bottomRight, x.value.bottomLeft] {
                    guard let c else { d.link(nil); continue }
                    var e = Draft()
                    e.u16(c.heights.count)
                    for h in c.heights { try value(h, &e, &self) }
                    for i in 0...c.heights.count { try value(i < c.values.count ? c.values[i] : c.values.last ?? 0, &e, &self) }
                    d.link(graph.add(e))
                }
            }
            info.link(graph.add(d))
        }
        var variants = Draft(), links: [ID] = [], counts: [Int] = []
        variants.u16(rounded(m.minimumOverlap))
        for (k, side) in [m.vertical, m.horizontal].enumerated() {
            let all = try sorted(side)
            variants.link(all.isEmpty ? nil : graph.add(coverage(all.map { $0.glyph })))
            counts.append(all.count)
            func size(_ g: Int) -> Int { k == 0 ? boxes[g].map { $0.3 &- $0.1 } ?? 0 : advances[g] }
            for x in all {
                var d = Draft(), assembly: ID?
                if !x.value.pieces.isEmpty {
                    var e = Draft()
                    try value(x.value.italicsCorrection, &e, &self); e.u16(x.value.pieces.count)
                    for p in x.value.pieces {
                        let g = try glyph(p.glyph)
                        e.u16(g); e.u16(rounded(p.start)); e.u16(rounded(p.end)); e.u16(size(g)); e.u16(p.isRepeated ? 1 : 0)
                    }
                    assembly = graph.add(e)
                }
                d.link(assembly); d.u16(x.value.forms.count)
                for f in x.value.forms { let g = try glyph(f); d.u16(g); d.u16(size(g)) }
                links.append(graph.add(d))
            }
        }
        for c in counts { variants.u16(c) }
        for l in links { variants.link(l) }
        var d = Draft()
        d.u32(0x10000); d.link(graph.add(constants)); d.link(graph.add(info)); d.link(graph.add(variants))
        return graph.pack(d)
    }
}
