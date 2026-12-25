// FontBuilding/Justification.swift
// `JSTF`: which rules to turn on and off where a line has to become shorter or longer.

import FontCore
import FontSubsetter

/// How lines of a script can be fitted.
public struct ScriptJustification: Sendable {
    public var script: Tag
    /// Glyphs that only make words longer, such as the kashida.
    public var extenders: [String]
    /// What to try, one after the other, until a line fits.
    public var steps: [JustificationStep]
    /// Languages with steps of their own.
    public var languages: [Tag: [JustificationStep]]
    public init(_ script: Tag, extenders: [String] = [], _ steps: [JustificationStep] = [], languages: [Tag: [JustificationStep]] = [:]) {
        self.script = script; self.extenders = extenders; self.steps = steps; self.languages = languages
    }
}

public struct JustificationStep: Sendable {
    /// Rules are called by their names in `FontDesign.lookups`.
    public struct Change: Hashable, Sendable {
        public var turnsOn: [String], turnsOff: [String]
        /// How far each glyph can be moved at most.
        public var limits: [GlyphLookup]
        public init(turnsOn: [String] = [], turnsOff: [String] = [], limits: [GlyphLookup] = []) { self.turnsOn = turnsOn; self.turnsOff = turnsOff; self.limits = limits }
    }
    public var shorter: Change, longer: Change
    public init(shorter: Change = Change(), longer: Change = Change()) { self.shorter = shorter; self.longer = longer }
}

extension FontWriter {
    mutating func justification() throws(FontDesignError) {
        if design.justification.isEmpty { return }
        var t = RuleTable(isGPOS: true), scripts: [(Tag, Draft)] = []

        func step(_ s: JustificationStep, _ me: inout Self) throws(FontDesignError) -> TableGraph.ID {
            var d = Draft()
            for c in [s.shorter, s.longer] {
                for l in c.turnsOn + c.turnsOff where me.ruleNumbers[l] == nil { throw .unknownLookup(l) }
                for isGPOS in [false, true] {
                    for names in [c.turnsOn, c.turnsOff] {
                        let own = Set(names.compactMap { n in me.ruleNumbers[n].flatMap { $0.isGPOS == isGPOS ? $0.number : nil } }).sorted()
                        var e = Draft()
                        e.u16(own.count)
                        for n in own { e.u16(n) }
                        d.link(own.isEmpty ? nil : t.graph.add(e))
                    }
                }
                var most = Draft()
                most.u16(c.limits.count)
                for l in c.limits {
                    let x = try me.lookup(l, &t)
                    var e = Draft()
                    e.u16(x.type); e.u16(x.markSet == nil ? x.flags : x.flags | 0x10); e.u16(x.subtables.count)
                    for s in x.subtables { e.link(s) }
                    if let set = x.markSet { e.u16(set) }
                    most.link(t.graph.add(e))
                }
                d.link(c.limits.isEmpty ? nil : t.graph.add(most))
            }
            return t.graph.add(d)
        }
        func language(_ steps: [JustificationStep], _ me: inout Self) throws(FontDesignError) -> TableGraph.ID {
            var d = Draft()
            d.u16(steps.count)
            for s in steps { d.link(try step(s, &me)) }
            return t.graph.add(d)
        }
        for s in design.justification.sorted(by: { $0.script < $1.script }) {
            if scripts.last?.0 == s.script { throw .contradiction(s.script.string) }
            var d = Draft(), e = Draft()
            let extenders = try glyphs(s.extenders)
            e.u16(extenders.count)
            for g in extenders { e.u16(g) }
            d.link(extenders.isEmpty ? nil : t.graph.add(e))
            d.link(s.steps.isEmpty ? nil : try language(s.steps, &self))
            d.u16(s.languages.count)
            for (l, steps) in s.languages.sorted(by: { $0.key < $1.key }) { d.u32(Int(l.rawValue)); d.link(try language(steps, &self)) }
            scripts.append((s.script, d))
        }
        var head = Draft()
        head.u32(0x10000); head.u16(scripts.count)
        for (tag, d) in scripts { head.u32(Int(tag.rawValue)); head.link(t.graph.add(d)) }
        guard let bytes = t.graph.pack(head) else { throw .tooMuch("JSTF") }
        tables["JSTF"] = bytes
    }
}
