// FontBuilding/FeatureFile.swift
// Rules as type designers write them: OpenType feature files, `.fea`.

import FontCore
import FontParser

extension FontDesign {
    /// Adds what a feature file says: rules in the file's order, texts, and numbers for tables.
    ///
    ///     try design.addFeatures("feature liga { sub f i by f_i; } liga;")
    ///
    /// `kerning` and anchors go on to work next to it. Glyphs have to be there before. `include` gives the text of other files that this one
    /// asks for.
    public mutating func addFeatures(_ text: String, include: (String) -> String? = { _ in nil }) throws(FeatureFileError) {
        var scanner = FeatureScanner()
        try scanner.read(text, name: nil, include: include)
        var reader = FeatureReader(self, scanner)
        try reader.read()
        self = reader.design
    }
}

private struct FeatureReader {
    typealias Kind = FeatureToken.Kind
    struct System: Hashable { var script: Tag, language: Tag }
    struct Key: Hashable { var system: System, tag: Tag }
    /// Lookups by feature and language, in the order in which they came.
    struct Uses {
        var keys: [Key] = [], lookups: [Key: [Int]] = [:]
        subscript(_ k: Key) -> [Int] {
            get { lookups[k] ?? [] }
            set { if lookups.updateValue(newValue, forKey: k) == nil { keys.append(k) } }
        }
    }
    enum Value { case none, null, move(GlyphMove) }
    struct Place { var glyphs: [String], isGroup: Bool, value = Value.none, lookups: [String] = [], isMarked = false }
    struct Pattern { var before: [[String]] = [], places: [Place] = [], after: [[String]] = [], isContext = false }
    typealias Text = (platform: Int, language: Int, text: String)

    var design: FontDesign
    let tokens: [FeatureToken], files: [String?]
    var at = 0
    /// Where each glyph is in the design.
    var glyphs: [String: Int] = [:]

    var classes: [String: [String]] = [:], marks: [String: [String: MarkAnchor]] = [:]
    var anchors: [String: DesignPoint] = [:], values: [String: Value] = [:]
    var lookups: [FeatureRules] = [], numbers: [String: Int] = [:]
    /// Lookups with a name, also those without a rule.
    var blocks: [String: Int?] = [:]
    var systems: [System] = [], uses = Uses()
    var required: [System: Tag] = [:]
    var conditions: [String: [Tag: ClosedRange<Float>]] = [:]
    /// By where they hold, in the order of the file.
    var variants: [Key: [(condition: String, lookups: [Int])]] = [:]
    var choicesFrom: [Tag] = [], choices: [String: [String]] = [:], hasChoices = false
    var names: [Tag: TranslatedText] = [:], details: [Tag: LayoutFeature.Details] = [:]
    var kinds: [String: GlyphKind] = [:]

    // Where the reader is.
    var feature: Tag?, block: String?, current: Int?
    var active: [System] = [], script = Tag.dflt, language: Tag? = Self.others, sight = FeatureRules.Sight()

    static let others: Tag = "dflt", allChoices: Tag = "aalt", size: Tag = "size"

    init(_ design: FontDesign, _ scanner: consuming FeatureScanner) {
        self.design = design; tokens = scanner.tokens; files = scanner.files
        for (i, g) in design.glyphs.enumerated() { glyphs[g.name] = i }
        if glyphs[".notdef"] == nil { glyphs[".notdef"] = -1 }
    }

    // MARK: - Words

    func fail(_ message: String) -> FeatureFileError {
        let t = tokens[max(0, min(at, tokens.count) &- 1)]
        return FeatureFileError(message: message, line: t.line, file: files[t.file])
    }
    var next: Kind { tokens[at].kind }
    mutating func advance() -> Kind { let k = tokens[at].kind; if at &+ 1 < tokens.count { at &+= 1 }; return k }
    /// A word, or one of the characters that are words by themselves.
    static func kind(_ word: String) -> Kind {
        if let c = word.utf8.first, word.utf8.count == 1, FeatureScanner.symbols.contains(c) { return .symbol(c) }
        return .name(word)
    }
    func isNext(_ word: String) -> Bool { next == Self.kind(word) }
    mutating func take(_ word: String) -> Bool { if isNext(word) { _ = advance(); return true }; return false }
    mutating func expect(_ word: String) throws(FeatureFileError) { if advance() != Self.kind(word) { throw fail("“" + word + "” is missing") } }
    mutating func name() throws(FeatureFileError) -> String {
        guard case .name(let n) = advance() else { throw fail("a name is missing") }
        return n
    }
    mutating func tag() throws(FeatureFileError) -> Tag {
        let n = try name()
        if n.utf8.count > 4 { throw fail("“" + n + "” has more than four letters") }
        return Tag(ascii: n)
    }
    mutating func scriptTag() throws(FeatureFileError) -> Tag {
        let t = try tag()
        if t == Self.others { throw fail("scripts have “DFLT” instead of “dflt”") }
        return t
    }
    mutating func languageTag() throws(FeatureFileError) -> Tag {
        let t = try tag()
        if t == .dflt { throw fail("languages have “dflt” instead of “DFLT”") }
        return t
    }
    var isNumberNext: Bool { if case .number = next { return true }; return false }
    mutating func number() throws(FeatureFileError) -> Float {
        guard case .number(let n, _) = advance() else { throw fail("a number is missing") }
        return n
    }
    mutating func integer(_ range: ClosedRange<Int> = -0x8000...0xFFFF) throws(FeatureFileError) -> Int {
        let v = try number()
        guard v == v.rounded(), range.contains(Int(v)) else { throw fail("the number has to be whole and from \(range.lowerBound) to \(range.upperBound)") }
        return Int(v)
    }
    /// Tenths of a point, or points if there is a point in the number.
    mutating func points() throws(FeatureFileError) -> Float {
        if case .number(let v, hasPoint: true) = next { _ = advance(); return v }
        return try number() / 10
    }

    /// A number, or one for each part of the design space: `(wght=400:20 wght=900:35)`.
    mutating func varying() throws(FeatureFileError) -> DesignNumber {
        if !take("(") {
            let v = try number()
            if abs(v) > 0x7FFF { throw fail("the number is too big") }
            return DesignNumber(v)
        }
        var usual: Float?, others: [DesignLocation: Float] = [:]
        while !take(")") {
            var place: DesignLocation = [:]
            if !isNumberNext {
                repeat {
                    let t = try tag()
                    guard let a = design.axes.first(where: { $0.tag == t }) else { throw fail("the font has no axis “" + t.string + "”") }
                    try expect("=")
                    let v = try number()
                    if v != a.defaultValue { place[t] = v }
                } while take(",")
                try expect(":")
            }
            let v = try number()
            if abs(v) > 0x7FFF { throw fail("the number is too big") }
            if place.isEmpty { if usual != nil { throw fail("two numbers for the same place") }; usual = v } else if others.updateValue(v, forKey: place) != nil { throw fail("two numbers for the same place") }
        }
        guard let usual else { throw fail("there is no number for the default of all axes") }
        return DesignNumber(usual, others)
    }

    // MARK: - Glyphs

    func checked(_ n: String) throws(FeatureFileError) -> String {
        if glyphs[n] == nil { throw fail("there is no glyph “" + n + "”") }
        return n
    }
    static func padded(_ n: Int, _ digits: Int) -> String { let s = String(n); return String(repeating: "0", count: max(0, digits &- s.utf8.count)) + s }
    static func plain(_ n: String) -> String { n.utf8.first == 0x5C ? String(n.dropFirst()) : n }
    /// The name of a glyph that is given by its number.
    func glyph(_ n: Int) throws(FeatureFileError) -> String {
        let n = "cid" + Self.padded(n, 5)
        return try checked(n)
    }
    mutating func glyph() throws(FeatureFileError) -> String {
        switch advance() {
        case .name(let n): return try checked(Self.plain(n))
        case .glyphNumber(let n): return try glyph(n)
        default: throw fail("a glyph is missing")
        }
    }

    /// `a - z`, `A.sc - Z.sc` or `ornament.01 - ornament.12`.
    func range(_ from: String, _ to: String) throws(FeatureFileError) -> [String] {
        let a = Array(from.utf8), b = Array(to.utf8)
        func bad(_ why: String) -> FeatureFileError { fail("“" + from + "” to “" + to + "” is no range: " + why) }
        if a.count != b.count { throw bad("one is longer") }
        guard let first = a.indices.first(where: { a[$0] != b[$0] }), var last = a.indices.last(where: { a[$0] != b[$0] }) else { throw bad("both are the same") }
        var start = first
        func isDigit(_ i: Int) -> Bool { a[i] >= 0x30 && a[i] <= 0x39 && b[i] >= 0x30 && b[i] <= 0x39 }
        let upper: ClosedRange<UInt8> = 0x41...0x5A, lower: ClosedRange<UInt8> = 0x61...0x7A
        var middle: [String] = []
        if first == last, a[first] < b[first], upper.contains(a[first]) && upper.contains(b[first]) || lower.contains(a[first]) && lower.contains(b[first]) {
            middle = (a[first]...b[first]).map { String(Character(Unicode.Scalar($0))) }
        } else if (first...last).allSatisfy({ isDigit($0) }), last &- first < 3 {
            // The digits around belong to the number too.
            while start > 0, isDigit(start &- 1), last &- start < 2 { start &-= 1 }
            while last &+ 1 < a.count, isDigit(last &+ 1), last &- start < 2 { last &+= 1 }
            let x = Int(String(decoding: a[start...last], as: UTF8.self)) ?? 0, y = Int(String(decoding: b[start...last], as: UTF8.self)) ?? 0
            if x >= y { throw bad("it goes backwards") }
            middle = (x...y).map { Self.padded($0, last &- start &+ 1) }
        } else { throw bad("only one letter or a number of three digits may differ, and it can't go backwards") }
        let before = String(decoding: a[..<start], as: UTF8.self), after = String(decoding: a[(last &+ 1)...], as: UTF8.self)
        var out: [String] = []
        for m in middle { out.append(try checked(before + m + after)) }
        return out
    }

    func members(_ name: String) throws(FeatureFileError) -> [String] {
        if let c = classes[name] { return c }
        guard let m = marks[name] else { throw fail("there is no group “@" + name + "”") }
        return m.keys.sorted()
    }

    /// A glyph or a group, and which of both.
    mutating func group(allowsGlyph: Bool = true) throws(FeatureFileError) -> (glyphs: [String], isGroup: Bool) {
        if case .glyphClass(let n) = next { _ = advance(); return (try members(n), true) }
        if !isNext("[") {
            if !allowsGlyph { throw fail("a group of glyphs is missing") }
            return ([try glyph()], false)
        }
        _ = advance()
        var out: [String] = []
        while !take("]") {
            switch advance() {
            case .glyphClass(let n): out += try members(n)
            case .glyphNumber(let a):
                if take("-") {
                    guard case .glyphNumber(let b) = advance(), a <= b, b &- a < 0x10000 else { throw fail("a range of glyphs without an end") }
                    for i in a...b { out.append(try glyph(i)) }
                } else { out.append(try glyph(a)) }
            case .name(let n):
                let n = Self.plain(n)
                if take("-") { out += try range(try checked(n), try glyph()); continue }
                if glyphs[n] != nil { out.append(n); continue }
                // `a-z`, if both are glyphs and there is only one way to see it.
                let u = Array(n.utf8), ways = u.indices.filter { i in
                    u[i] == 0x2D && glyphs[String(decoding: u[..<i], as: UTF8.self)] != nil && glyphs[String(decoding: u[(i &+ 1)...], as: UTF8.self)] != nil
                }
                if ways.count != 1 { throw fail(ways.isEmpty ? "there is no glyph “" + n + "”" : "“" + n + "” can be more than one range") }
                out += try range(String(decoding: u[..<ways[0]], as: UTF8.self), String(decoding: u[(ways[0] &+ 1)...], as: UTF8.self))
            default: throw fail("a glyph or “]” is missing")
            }
        }
        return (out, true)
    }

    // MARK: - Positions

    var isVertical: Bool { feature.map { ["vkrn", "vpal", "vhal", "valt"].contains($0) } ?? false }

    mutating func pixels(_ n: inout DesignNumber) throws(FeatureFileError) {
        try expect("<"); try expect("device")
        if take("NULL") { return try expect(">") }
        repeat { let size = try integer(0...0xFFFF); n.pixels[size] = try integer(-128...127) } while take(",")
        if (n.pixels.keys.max() ?? 0) &- (n.pixels.keys.min() ?? 0) > 1024 { throw fail("the sizes are too far apart") }
        try expect(">")
    }
    /// `20`, `<0 0 20 0>` or the name of one.
    mutating func value() throws(FeatureFileError) -> Value {
        if !take("<") {
            let v = try varying()
            return .move(isVertical ? GlyphMove(verticalAdvance: v) : GlyphMove(advance: v))
        }
        if case .name(let n) = next {
            _ = advance(); try expect(">")
            if n == "NULL" { return .null }
            guard let v = values[n] else { throw fail("there is no value “" + n + "”") }
            return v
        }
        var m = GlyphMove(dx: try varying(), dy: try varying(), advance: try varying(), verticalAdvance: try varying())
        if isNext("<") { try pixels(&m.dx); try pixels(&m.dy); try pixels(&m.advance); try pixels(&m.verticalAdvance) }
        try expect(">")
        return .move(m)
    }
    mutating func anchor() throws(FeatureFileError) -> DesignPoint? {
        try expect("<"); try expect("anchor")
        if case .name(let n) = next {
            _ = advance(); try expect(">")
            if n == "NULL" { return nil }
            guard let a = anchors[n] else { throw fail("there is no anchor “" + n + "”") }
            return a
        }
        var p = DesignPoint(x: try varying(), y: try varying())
        if take("contourpoint") { p.contourPoint = try integer(0...0xFFFF) }
        if isNext("<") { try pixels(&p.x); try pixels(&p.y) }
        try expect(">")
        return p
    }

    // MARK: - Which lookup a rule goes to

    mutating func newLookup(_ kind: FeatureRules.Kind) -> Int {
        // Names of blocks can't begin like this.
        let name = "#" + String(design.lookups.count &+ lookups.count)
        lookups.append(FeatureRules(name, kind, sight)); numbers[name] = lookups.count &- 1
        return lookups.count &- 1
    }
    mutating func register(_ n: Int) { if let feature { for s in active { uses[Key(system: s, tag: feature)].append(n) } } }

    /// The lookup before if it can take the rule too, or a new one.
    mutating func lookup(_ kind: FeatureRules.Kind, joins: Bool = false, splits: Bool = false) throws(FeatureFileError) -> Int {
        if let c = current {
            let l = lookups[c]
            if l.kind == kind, l.sight == sight, !(l.joins && splits), !(l.splits && joins) {
                if joins { lookups[c].joins = true }
                if splits { lookups[c].splits = true }
                return c
            }
            if block != nil { throw fail("all rules in a lookup have to be of the same kind, and see the same glyphs") }
        }
        let n = newLookup(kind)
        if let block { numbers[lookups[n].name] = nil; lookups[n].name = block; numbers[block] = n; blocks[block] = .some(n) }
        lookups[n].joins = joins; lookups[n].splits = splits
        current = n
        register(n)
        return n
    }
    func step(_ place: Int, _ n: Int) -> ContextRule.Step { ContextRule.Step(at: place, GlyphLookup(.sameAs(lookups[n].name))) }

    mutating func addContext(_ n: Int, _ p: Pattern, _ glyphs: [[String]], _ steps: [ContextRule.Step]) throws(FeatureFileError) {
        for g in p.before + glyphs + p.after where g.isEmpty { throw fail("a group without glyphs") }
        // Rules that differ in one glyph only are one rule.
        if glyphs.count == 1, lookups[n].breaks.last != lookups[n].contexts.count, let last = lookups[n].contexts.last, last.glyphs.count == 1, last.before == p.before, last.after == p.after, last.steps == steps {
            let k = lookups[n].contexts.count &- 1
            for g in glyphs[0] where !lookups[n].contexts[k].glyphs[0].contains(g) { lookups[n].contexts[k].glyphs[0].append(g) }
        } else { lookups[n].contexts.append(ContextRule(before: p.before, glyphs, after: p.after, steps)) }
    }

    mutating func addSubstitutions(_ list: [(from: [String], to: [String])], _ p: Pattern) throws(FeatureFileError) {
        let joins = list.contains { $0.from.count > 1 }, splits = list.contains { $0.to.count > 1 }
        var n: Int
        if p.isContext {
            let chain = try lookup(.context), form = joins ? 4 : list.contains { $0.to.count != 1 } ? 2 : 1
            if let c = lookups[chain].children.first(where: { c in
                let l = lookups[c]
                return l.kind == .substitute && (l.joins ? 4 : l.splits ? 2 : 1) == form && !list.contains { l.has($0.from, $0.to) == false }
            }) { n = c } else {
                n = newLookup(.substitute)
                lookups[n].joins = form == 4; lookups[n].splits = form == 2
                lookups[chain].children.append(n)
            }
            try addContext(chain, p, p.places.map { $0.glyphs }, [step(0, n)])
        } else { n = try lookup(.substitute, joins: joins, splits: splits) }
        for s in list {
            switch lookups[n].has(s.from, s.to) {
            case nil: lookups[n].places[s.from] = lookups[n].substitutions.count; lookups[n].substitutions.append(s)
            case false?: throw fail("there is another rule for “" + s.from.joined(separator: " ") + "”")
            case true?: break
            }
        }
    }

    // MARK: - Rules

    /// Glyphs of a rule up to `by`, `from`, `;` or `,`.
    mutating func pattern() throws(FeatureFileError) -> Pattern {
        var all: [Place] = [], first: Int?, last = 0
        while !isNext("by"), !isNext("from"), !isNext(";"), !isNext(",") {
            let g = try group()
            var p = Place(glyphs: g.glyphs, isGroup: g.isGroup)
            if take("'") {
                p.isMarked = true
                if first == nil { first = all.count } else if last != all.count &- 1 { throw fail("the glyphs with “'” have to be next to each other") }
                last = all.count
            }
            if isNumberNext || isNext("<") || isNext("(") { p.value = try value() }
            while take("lookup") {
                if !p.isMarked { throw fail("only glyphs with “'” can have a lookup") }
                let n = try name()
                guard let b = blocks[n] else { throw fail("there is no lookup “" + n + "”") }
                if b != nil { p.lookups.append(n) }
                // Even one that does nothing makes the rule one in context.
                p.lookups.append("")
            }
            all.append(p)
        }
        func isSet(_ v: Value) -> Bool { if case .move = v { return true }; return false }
        guard let first else { return Pattern(places: all) }
        var out = Pattern(before: all[..<first].map { $0.glyphs }, places: Array(all[first...last]), after: all[(last &+ 1)...].map { $0.glyphs }, isContext: true)
        if all[..<first].contains(where: { isSet($0.value) }) { throw fail("glyphs before those with “'” can't move") }
        if let v = all[(last &+ 1)...].last?.value, isSet(v), all.count(where: { isSet($0.value) }) == 1, out.places.count == 1 { out.places[0].value = v } else if all[(last &+ 1)...].contains(where: { isSet($0.value) }) {
            throw fail("only glyphs with “'” can move")
        }
        return out
    }

    mutating func ignore() throws(FeatureFileError) {
        let word = try name(), isPosition = word == "pos" || word == "position"
        if !isPosition && word != "sub" && word != "substitute" { throw fail("“sub” or “pos” is missing after “ignore”") }
        repeat {
            var p = try pattern()
            if !p.isContext {
                // The old way to write it: the first glyph is the one.
                if p.places.isEmpty { throw fail("a rule without glyphs") }
                p.after = p.places.dropFirst().map { $0.glyphs }; p.places = [p.places[0]]
            }
            let n = try lookup(isPosition ? .contextOfPositions : .context)
            try addContext(n, p, p.places.map { $0.glyphs }, [])
        } while take(",")
        try expect(";")
    }

    /// The lookups that a rule names.
    func steps(_ p: Pattern) -> [ContextRule.Step] {
        p.places.enumerated().flatMap { i, x in x.lookups.compactMap { n in n.isEmpty ? nil : ContextRule.Step(at: i, GlyphLookup(.sameAs(n))) } }
    }

    mutating func substitute(isReverse: Bool) throws(FeatureFileError) {
        let p = try pattern(), old = p.places.map { $0.glyphs }
        for x in p.places { if case .none = x.value { continue }; throw fail("“sub” can't move glyphs") }
        let isNamed = p.places.contains { !$0.lookups.isEmpty }
        if old.isEmpty { throw fail("a rule without glyphs") }
        for g in old where g.isEmpty { throw fail("a group without glyphs") }
        if take("from") {
            if isReverse || isNamed || old.count != 1 || old[0].count != 1 { throw fail("“from” needs a single glyph before it") }
            let g = old[0][0], others = try group(allowsGlyph: false).glyphs
            try expect(";")
            if feature == Self.allChoices { for o in others where choices[g]?.contains(o) != true { choices[g, default: []].append(o) }; return }
            var n: Int
            if p.isContext {
                let chain = try lookup(.context)
                if let c = lookups[chain].children.first(where: { lookups[$0].kind == .choose && lookups[$0].choices[g] == nil }) { n = c } else { n = newLookup(.choose); lookups[chain].children.append(n) }
                try addContext(chain, p, old, [step(0, n)])
            } else { n = try lookup(.choose) }
            if lookups[n].choices.updateValue(others, forKey: g) != nil { throw fail("there is another rule for “" + g + "”") }
            return
        }
        guard take("by") else {
            try expect(";")
            if !isNamed || isReverse { throw fail("“by”, “from” or “lookup” is missing") }
            let n = try lookup(.context)
            return try addContext(n, p, old, steps(p))
        }
        if isNamed { throw fail("a rule can have “by” or “lookup”, but not both") }
        var new: [[String]] = [], isDeletion = false
        while !take(";") {
            if take("NULL") { isDeletion = true; continue }
            let g = try group().glyphs
            if g.isEmpty { throw fail("a group without glyphs") }
            new.append(g)
        }
        if new.isEmpty != isDeletion { throw fail("what comes after “by” is missing, or goes with “NULL”") }
        func fits(_ count: Int) throws(FeatureFileError) { if count != 1 && count != old[0].count { throw fail("before “by” there are \(old[0].count) glyphs, and after it \(count)") } }
        if isReverse {
            if old.count != 1 || new.count != 1 { throw fail("“rsub” can only replace one glyph by one") }
            // In the order of their names, whatever the group's order is.
            let from = old[0].sorted(), to = new[0].sorted()
            try fits(to.count)
            let map = Dictionary(from.enumerated().map { ($1, to[to.count == 1 ? 0 : $0]) }) { a, _ in a }
            for g in p.before + p.after where g.isEmpty { throw fail("a group without glyphs") }
            let n = try lookup(.fromEnd)
            lookups[n].fromEnd.append(.replaceFromEnd(map, before: p.before, after: p.after))
            return
        }
        if old.count > 1 {
            if new.count != 1 || new[0].count != 1 { throw fail("several glyphs can only become a single one") }
            var all: [[String]] = [[]]
            for g in old {
                if all.count &* g.count > 1 &<< 20 { throw fail("too many combinations") }
                all = all.flatMap { a in g.map { a + [$0] } }
            }
            return try addSubstitutions(all.map { (from: $0, to: new[0]) }, p)
        }
        for n in new { try fits(n.count) }
        let list = old[0].enumerated().map { i, g in (from: [g], to: new.map { $0[$0.count == 1 ? 0 : i] }) }
        if feature == Self.allChoices, !p.isContext, new.count == 1 {
            for s in list where choices[s.from[0]]?.contains(s.to[0]) != true { choices[s.from[0], default: []].append(s.to[0]) }
            return
        }
        try addSubstitutions(list, p)
    }

    mutating func position(isEach: Bool) throws(FeatureFileError) {
        if !isEach {
            if take("cursive") { return try cursive() }
            if take("base") { return try attach(.attach) }
            if take("ligature") { return try attach(.attachToLigatures) }
            if take("mark") { return try attach(.attachToMarks) }
        }
        let p = try pattern()
        try expect(";")
        if p.places.isEmpty { throw fail("a rule without glyphs") }
        for x in p.places where x.glyphs.isEmpty { throw fail("a group without glyphs") }
        func move(_ v: Value) -> GlyphMove? { if case .move(let m) = v { return m }; return nil }
        if p.places.contains(where: { !$0.lookups.isEmpty }) {
            if p.places.contains(where: { move($0.value) != nil }) { throw fail("a rule can have values or “lookup”, but not both") }
            let n = try lookup(.contextOfPositions)
            return try addContext(n, p, p.places.map { $0.glyphs }, steps(p))
        }
        if !p.isContext, p.places.count == 2 {
            let a = p.places[0], b = p.places[1]
            var one = a.value, two = b.value
            if case .none = one { one = two; two = .none }
            let m = move(one) ?? GlyphMove(), n = try lookup(.pairs)
            if isEach || !a.isGroup && !b.isGroup {
                if a.glyphs.count &* b.glyphs.count > 1 &<< 20 { throw fail("too many combinations") }
                for x in a.glyphs { for y in b.glyphs { lookups[n].add(GlyphPair([x], [y], m, move(two)), isGroup: false) } }
            } else { lookups[n].add(GlyphPair(Set(a.glyphs).sorted(), Set(b.glyphs).sorted(), m, move(two)), isGroup: true) }
            return
        }
        if isEach { throw fail("“enum” is for pairs of glyphs") }
        if !p.isContext {
            if p.places.count != 1 { throw fail("a rule for more than two glyphs needs “'” at those that move") }
            let n = try lookup(.move)
            return try addMoves(n, p.places[0].glyphs, move(p.places[0].value) ?? GlyphMove())
        }
        let chain = try lookup(.contextOfPositions)
        var steps: [ContextRule.Step] = []
        for (i, x) in p.places.enumerated() {
            guard let m = move(x.value) else { continue }
            var n: Int
            if let c = lookups[chain].children.first(where: { c in !x.glyphs.contains { g in lookups[c].moves[g].map { $0 != m } ?? false } }) { n = c } else { n = newLookup(.move); lookups[chain].children.append(n) }
            try addMoves(n, x.glyphs, m)
            steps.append(step(i, n))
        }
        try addContext(chain, p, p.places.map { $0.glyphs }, steps)
    }
    mutating func addMoves(_ n: Int, _ glyphs: [String], _ m: GlyphMove) throws(FeatureFileError) {
        for g in glyphs { if let old = lookups[n].moves.updateValue(m, forKey: g), old != m { throw fail("there is another rule for “" + g + "”") } }
    }

    mutating func cursive() throws(FeatureFileError) {
        let g = try group().glyphs, entry = try anchor(), exit = try anchor()
        try expect(";")
        let n = try lookup(.connect)
        let k = lookups[n].ends.count &- 1
        for g in g {
            if lookups[n].ends.contains(where: { $0.entry[g] != nil || $0.exit[g] != nil }) { throw fail("there is another rule for “" + g + "”") }
            lookups[n].ends[k].entry[g] = entry; lookups[n].ends[k].exit[g] = exit
        }
    }

    mutating func attach(_ kind: FeatureRules.Kind) throws(FeatureFileError) {
        let g = try group().glyphs
        var parts: [[String: DesignPoint]] = [], groups: [String] = []
        repeat {
            var part: [String: DesignPoint] = [:], seen: [String] = []
            while isNext("<") {
                let a = try anchor()
                if a == nil && !isNext("mark") { continue }
                try expect("mark")
                guard case .glyphClass(let m) = advance(), marks[m] != nil else { throw fail("a group of “markClass” is missing") }
                if seen.contains(m) { throw fail("“@" + m + "” is there twice") }
                seen.append(m); groups.append(m)
                if let a { part[m] = a }
            }
            parts.append(part)
        } while kind == .attachToLigatures && take("ligComponent")
        try expect(";")
        let n = try lookup(kind)
        for m in groups where !lookups[n].groups.contains(m) {
            for other in lookups[n].groups { for x in marks[m]!.keys where marks[other]![x] != nil { throw fail("“" + x + "” is in “@" + m + "” and in “@" + other + "”") } }
            lookups[n].groups.append(m)
        }
        for x in g {
            if kind == .attachToLigatures { lookups[n].bases[x] = parts } else { lookups[n].bases[x, default: [[:]]][0].merge(parts[0]) { _, b in b } }
        }
    }

    mutating func lookupFlag() throws(FeatureFileError) {
        sight = FeatureRules.Sight()
        func set(_ v: Int, _ s: inout FeatureRules.Sight) { s.isRightToLeft = s.isRightToLeft || v & 1 != 0; s.skips.formUnion(.init(rawValue: v & 14)) }
        if isNumberNext { set(try integer(0...0xFFFF), &sight); return try expect(";") }
        var isEmpty = true, only: Set<String>?
        while !take(";") {
            isEmpty = false
            switch try name() {
            case "RightToLeft": set(1, &sight)
            case "IgnoreBaseGlyphs": set(2, &sight)
            case "IgnoreLigatures": set(4, &sight)
            case "IgnoreMarks": set(8, &sight)
            case "MarkAttachmentType", "UseMarkFilteringSet":
                let g = Set(try group(allowsGlyph: false).glyphs)
                only = only.map { $0.intersection(g) } ?? g
            default: throw fail("there is no such flag")
            }
        }
        if isEmpty { throw fail("“lookupflag” needs a value") }
        sight.marks = only.map { $0.sorted() }
    }

    mutating func markClass() throws(FeatureFileError) {
        let g = try group().glyphs, a = try anchor()
        guard case .glyphClass(let n) = advance() else { throw fail("the name of the group is missing") }
        try expect(";")
        if classes[n] != nil { throw fail("“@" + n + "” is another group already") }
        if g.isEmpty { throw fail("a group without glyphs") }
        guard let a else { throw fail("marks need an anchor") }
        for x in g { if marks[n, default: [:]].updateValue(MarkAnchor(n, a), forKey: x) != nil { throw fail("“" + x + "” is in “@" + n + "” twice") } }
    }

    // MARK: - Scripts and languages

    mutating func setLanguages(_ list: [Tag], takesUsual: Bool = true, isRequired: Bool = false) throws(FeatureFileError) {
        guard let feature, feature != Self.allChoices, feature != Self.size else { throw fail("“script” and “language” belong into a feature, but not into “aalt” or “size”") }
        current = nil
        active = []
        for l in list where !active.contains(System(script: script, language: l)) {
            let s = System(script: script, language: l), key = Key(system: s, tag: feature), usual = uses[Key(system: System(script: script, language: Self.others), tag: feature)]
            active.append(s)
            let own = uses[key]
            uses[key] = l == Self.others || takesUsual ? own + usual.filter { !own.contains($0) } : own.filter { !usual.contains($0) }
            if isRequired, let other = required.updateValue(feature, forKey: s) { throw fail("“" + other.string + "” is required there already") }
        }
        language = list.count == 1 ? list[0] : nil
    }

    // MARK: - Blocks

    mutating func featureBlock() throws(FeatureFileError) {
        let own = try uses(in: try tag())
        for k in own.keys { uses[k] += own[k] }
    }
    /// What a block adds. Languages in it leave out only what is in the same block.
    mutating func uses(in t: Tag) throws(FeatureFileError) -> Uses {
        let outer = uses
        uses = Uses()
        try begin(t)
        try body()
        try end(t)
        let own = uses
        uses = outer
        return own
    }
    mutating func begin(_ t: Tag) throws(FeatureFileError) {
        feature = t; current = nil; sight = .init()
        active = systems.isEmpty ? [System(script: .dflt, language: Self.others)] : systems
        let first = active.min { ($0.script, $0.language) < ($1.script, $1.language) }!
        script = first.script; language = first.language
        _ = take("useExtension")
    }
    mutating func end(_ t: Tag) throws(FeatureFileError) {
        if try tag() != t { throw fail("this block is called “" + t.string + "”") }
        try expect(";")
        feature = nil; current = nil; sight = .init(); active = []
    }
    /// Rules that hold in a part of the design space.
    mutating func variation() throws(FeatureFileError) {
        let t = try tag(), condition = try name()
        if condition != "NULL" && conditions[condition] == nil { throw fail("there is no “conditionset " + condition + "”") }
        let own = try uses(in: t)
        for k in own.keys {
            if let i = variants[k]?.firstIndex(where: { $0.condition == condition }) { variants[k]![i].lookups += own[k] } else { variants[k, default: []].append((condition, own[k])) }
            if uses.lookups[k] == nil { uses[k] = [] }
        }
    }
    mutating func conditionSet() throws(FeatureFileError) {
        let n = try name()
        var ranges: [Tag: ClosedRange<Float>] = [:]
        try expect("{")
        while !take("}") {
            let t = try tag(), a = try number(), b = try number()
            try expect(";")
            if a > b || ranges.updateValue(a...b, forKey: t) != nil || !design.axes.contains(where: { $0.tag == t }) { throw fail("the font has no such range of “" + t.string + "”, or it is there twice") }
        }
        if conditions.updateValue(ranges, forKey: n) != nil { throw fail("there is another “conditionset " + n + "”") }
        try expect(n); try expect(";")
    }

    mutating func lookupBlock() throws(FeatureFileError) {
        let n = try name()
        if take(";") {
            guard let b = blocks[n] else { throw fail("there is no lookup “" + n + "”") }
            if feature == nil || block != nil { throw fail("only features can name a lookup") }
            current = nil
            if let b { register(b) }
            return
        }
        if feature == Self.allChoices || block != nil { throw fail("a lookup can't be inside “aalt” or another lookup") }
        if blocks[n] != nil || design.lookups.contains(where: { $0.name == n }) { throw fail("there is another lookup “" + n + "”") }
        blocks[n] = .some(nil)
        _ = take("useExtension")
        block = n; current = nil
        if feature == nil { sight = .init() }
        try body()
        block = nil; current = nil
        if feature == nil { sight = .init() }
        if try name() != n { throw fail("this lookup is called “" + n + "”") }
        try expect(";")
    }

    /// Everything between the braces of a feature or a lookup.
    mutating func body() throws(FeatureFileError) {
        try expect("{")
        // Names of anchors and values are gone after the block.
        let outer = (anchors, values)
        while !take("}") {
            if take(";") { continue }
            if try shared() { continue }
            switch try name() {
            case "sub", "substitute": try substitute(isReverse: false)
            case "rsub", "reversesub": try substitute(isReverse: true)
            case "pos", "position": try position(isEach: false)
            case "enum", "enumerate":
                let w = try name()
                if w != "pos" && w != "position" { throw fail("“pos” is missing") }
                try position(isEach: true)
            case "ignore": try ignore()
            case "lookupflag": try lookupFlag()
            case "lookup": try lookupBlock()
            case "subtable": try expect(";"); if let current { lookups[current].addBreak() }
            case "script":
                let s = try scriptTag()
                try expect(";")
                // The same script again only goes back to all its languages.
                if s != script || language != Self.others { sight = .init(); script = s }
                try setLanguages([Self.others])
            case "language":
                var list = [try languageTag()], takesUsual = true, isRequired = false
                while !take(";") {
                    if take("exclude_dflt") { takesUsual = false } else if take("include_dflt") { continue } else if take("required") { isRequired = true } else { list.append(try languageTag()) }
                }
                if list.count > 1 && list.contains(Self.others) { throw fail("“dflt” can't go with other languages") }
                try setLanguages(list, takesUsual: takesUsual, isRequired: isRequired)
            case "feature":
                let t = try tag()
                try expect(";")
                if feature != Self.allChoices { throw fail("only “aalt” can name features") }
                choicesFrom.append(t)
            case "featureNames": names[feature ?? Self.others] = try textBlock(); try expect(";")
            case "sizemenuname": names[Self.size] = Self.text([try text()], after: names[Self.size]); try expect(";")
            case "cvParameters": try variantDetails()
            case "parameters":
                if feature != Self.size { throw fail("“parameters” belongs into “size”") }
                let size = try points(), group = try integer(0...0xFFFF)
                var ends: (Float, Float) = (0, 0)
                if isNumberNext { ends = (try points(), try points()) }
                try expect(";")
                details[Self.size] = .size(size, group: group, above: ends.0, upTo: ends.1)
                for s in active where uses.lookups[Key(system: s, tag: Self.size)] == nil { uses[Key(system: s, tag: Self.size)] = [] }
            case let w: throw fail("“" + w + "” has no meaning here")
            }
        }
        (anchors, values) = outer
    }

    /// What can be inside of blocks and outside.
    mutating func shared() throws(FeatureFileError) -> Bool {
        if case .glyphClass(let n) = next {
            _ = advance()
            try expect("=")
            let g = try group(allowsGlyph: false).glyphs
            try expect(";")
            if marks[n] != nil { throw fail("“@" + n + "” is a group of marks already") }
            classes[n] = g
        } else if take("markClass") { try markClass() } else if take("anchorDef") {
            var p = DesignPoint(x: try varying(), y: try varying())
            if take("contourpoint") { p.contourPoint = try integer(0...0xFFFF) }
            anchors[try name()] = p
            try expect(";")
        } else if take("valueRecordDef") {
            let v = try value()
            values[try name()] = v
            try expect(";")
        } else { return false }
        return true
    }

    mutating func read() throws(FeatureFileError) {
        while next != .end {
            if take(";") { continue }
            if try shared() { continue }
            switch try name() {
            case "languagesystem":
                let s = System(script: try scriptTag(), language: try languageTag())
                try expect(";")
                if systems.contains(s) { continue }
                if s.script == .dflt, s.language == Self.others ? !systems.isEmpty : systems.contains(where: { $0.script != .dflt }) { throw fail("“DFLT” has to be first") }
                systems.append(s)
            case "feature": try featureBlock()
            case "lookup": try lookupBlock()
            case "table": try table()
            case "conditionset": try conditionSet()
            case "variation": try variation()
            case let w: throw fail("“" + w + "” has no meaning here")
            }
        }
        finish()
    }

    // MARK: - Texts

    mutating func text() throws(FeatureFileError) -> Text {
        var platform = 3, language: Int?
        if isNumberNext { platform = try integer(0...3); if isNumberNext { _ = try integer(); language = try integer() } }
        guard case .text(let s) = advance() else { throw fail("a text in quotes is missing") }
        if platform != 1 && platform != 3 { throw fail("texts are for platform 1 or 3") }
        // `\00e9` for Windows and `\8e` for the Mac.
        let u = Array(s.utf8), digits = platform == 3 ? 4 : 2
        var out: [UInt16] = [], plain: [UInt8] = [], i = 0
        while i <= u.count {
            var code: Int?
            if i < u.count, u[i] == 0x5C, i &+ digits < u.count { code = Int(String(decoding: u[(i &+ 1)...(i &+ digits)], as: UTF8.self), radix: 16) }
            if code != nil || i == u.count { out += Array(String(decoding: plain, as: UTF8.self).utf16); plain = [] }
            if let c = code {
                if platform == 3 { out.append(UInt16(c)) } else if c < 0x80 { out.append(UInt16(c)) } else { out += Array(String(Character(Unicode.Scalar(macRoman[c &- 0x80]) ?? "?")).utf16) }
                i &+= digits &+ 1
            } else { if i < u.count { plain.append(u[i]) }; i &+= 1 }
        }
        return (platform, language ?? (platform == 3 ? 0x409 : 0), String(decoding: out, as: UTF16.self))
    }
    /// Texts in several languages. Those for old Macs count only if there are no others.
    static func text(_ all: [Text], after old: TranslatedText? = nil) -> TranslatedText? {
        var out = old
        let windows = all.filter { $0.platform == 3 }
        for t in windows.isEmpty ? all.filter({ $0.language == 0 }) : windows {
            if t.platform == 1 || t.language == 0x409 { if t.platform == 3 || out == nil { out = TranslatedText(t.text, out?.others ?? [:]) } } else {
                if out == nil { out = TranslatedText(windows.first { $0.language == 0x409 }?.text ?? t.text) }
                out!.others[WindowsLanguage.exactName(of: t.language)] = t.text
            }
        }
        return out
    }
    /// `{ name "…"; name 3 1 0x407 "…"; }`
    mutating func textBlock() throws(FeatureFileError) -> TranslatedText {
        try expect("{")
        var all: [Text] = []
        while !take("}") { if take(";") { continue }; try expect("name"); all.append(try text()) }
        guard let t = Self.text(all) else { throw fail("a block without a text") }
        return t
    }
    mutating func variantDetails() throws(FeatureFileError) {
        guard let feature else { throw fail("“cvParameters” belongs into a feature") }
        var hint: TranslatedText?, sample: TranslatedText?, choices: [TranslatedText] = [], characters: [UInt32] = []
        try expect("{")
        while !take("}") {
            if take(";") { continue }
            switch try name() {
            case "FeatUILabelNameID": names[feature] = try textBlock()
            case "FeatUITooltipTextNameID": hint = try textBlock()
            case "SampleTextNameID": sample = try textBlock()
            case "ParamUILabelNameID": choices.append(try textBlock())
            case "Character": characters.append(UInt32(try integer(0...0xFF_FFFF)))
            default: throw fail("this has no meaning in “cvParameters”")
            }
        }
        try expect(";")
        details[feature] = .variant(hint: hint, sample: sample, choices: choices, characters: characters)
    }

    // MARK: - Tables

    mutating func table() throws(FeatureFileError) {
        let t = try tag()
        try expect("{")
        if t == .stat { design.styles = StyleNames() }
        var bases: [Tag] = []
        while !take("}") {
            if take(";") { continue }
            let word = try name()
            switch t {
            case .gdef: try definition(word)
            case .head:
                if word != "FontRevision" { throw fail("“FontRevision” is missing") }
                design.version = try number()
            case .hhea, .vhea:
                let v = try integer(-0x8000...0x7FFF)
                guard let at = [("CaretOffset", 22), ("Ascender", 4), ("Descender", 6), ("LineGap", 8), ("VertTypoAscender", 4), ("VertTypoDescender", 6), ("VertTypoLineGap", 8)].first(where: { $0.0 == word })?.1 else { throw fail("“" + word + "” has no meaning here") }
                design.fields[TableField(t, at: at)] = v
            case .vmtx:
                let g = try glyph(), v = Float(try integer(-0x8000...0x7FFF))
                guard let i = glyphs[g], i >= 0 else { continue }
                switch word {
                case "VertAdvanceY": design.glyphs[i].shape.verticalAdvance = v
                case "VertOriginY": design.glyphs[i].shape.verticalOrigin = v
                default: throw fail("“" + word + "” has no meaning here")
                }
            case .name:
                if word != "nameid" { throw fail("“nameid” is missing") }
                let id = NameKind(rawValue: try integer(0...0x7FFF)), x = try text()
                if x.platform == 1 { if x.language == 0 && design.names[id] == nil { design.names[id] = x.text } } else if x.language == 0x409 { design.names[id] = x.text } else {
                    design.translatedNames[WindowsLanguage.exactName(of: x.language), default: [:]][id] = x.text
                }
            case .os2: try about(word)
            case .base: try baseline(word, &bases)
            case .stat: try style(word)
            default: throw fail("“" + t.string + "” isn't a table that a feature file can have")
            }
            if !isNext("}") { try expect(";") }
        }
        if try tag() != t { throw fail("this table is called “" + t.string + "”") }
        try expect(";")
    }

    private mutating func definition(_ word: String) throws(FeatureFileError) {
        switch word {
        case "GlyphClassDef":
            if kinds.isEmpty { kinds[".notdef"] = GlyphKind.none }
            for k in [GlyphKind.base, .ligature, .mark, .part] {
                if !isNext(","), !isNext(";") {
                    for g in try group(allowsGlyph: false).glyphs { if let old = kinds.updateValue(k, forKey: g), old != k, old != GlyphKind.none { throw fail("“" + g + "” is in two groups") } }
                }
                if k != .part { try expect(",") }
            }
        case "Attach", "LigatureCaretByIndex":
            let g = try group().glyphs
            var list: [Int] = []
            repeat { list.append(try integer(0...0xFFFF)) } while !isNext(";")
            for g in g { if let i = glyphs[g], i >= 0 { if word == "Attach" { design.glyphs[i].attachmentPoints += list } else if design.glyphs[i].caretPoints.isEmpty { design.glyphs[i].caretPoints = list } } }
        case "LigatureCaretByPos":
            let g = try group().glyphs
            var list: [DesignNumber] = []
            repeat { list.append(try varying()) } while !isNext(";")
            list.sort { $0.value < $1.value }
            for g in g { if let i = glyphs[g], i >= 0, design.glyphs[i].carets.isEmpty { design.glyphs[i].carets = list } }
        default: throw fail("“" + word + "” has no meaning here")
        }
    }

    private static let codePages = [1252: 0, 1250: 1, 1251: 2, 1253: 3, 1254: 4, 1255: 5, 1256: 6, 1257: 7, 1258: 8, 874: 16, 932: 17, 936: 18, 949: 19, 950: 20, 1361: 21, 869: 48, 866: 49, 865: 50, 864: 51,
                                    863: 52, 862: 53, 861: 54, 860: 55, 857: 56, 855: 57, 852: 58, 775: 59, 737: 60, 708: 61, 850: 62, 437: 63]
    private static let numbers: [String: Int] = [
        "FSType": 8, "SubscriptXSize": 10, "SubscriptYSize": 12, "SubscriptXOffset": 14, "SubscriptYOffset": 16, "SuperscriptXSize": 18, "SuperscriptYSize": 20, "SuperscriptXOffset": 22,
        "SuperscriptYOffset": 24, "StrikeoutSize": 26, "StrikeoutPosition": 28, "FamilyClass": 30, "TypoAscender": 68, "TypoDescender": 70, "TypoLineGap": 72, "winAscent": 74, "winDescent": 76,
        "XHeight": 86, "CapHeight": 88, "LowerOpSize": 96, "UpperOpSize": 98,
    ]
    /// `OS/2`.
    private mutating func about(_ word: String) throws(FeatureFileError) {
        switch word {
        case "Vendor":
            guard case .text(let s) = advance(), s.utf8.allSatisfy({ $0 < 0x80 }) else { throw fail("a text in quotes is missing") }
            design.vendor = Tag(ascii: s)
        case "WeightClass": design.weight = try integer(1...1000)
        case "WidthClass": design.width = try integer(1...9)
        case "Panose": for i in 0..<10 { design.fields[TableField(.os2, at: 32 &+ i, size: 1)] = try integer(0...255) }
        case "UnicodeRange", "CodePageRange":
            let isPages = word == "CodePageRange"
            var words = isPages ? [0, 0] : [0, 0, 0, 0]
            while isNumberNext {
                let n = try integer(), bit = isPages ? Self.codePages[n] ?? (0...63 ~= n ? n : -1) : 0...127 ~= n ? n : -1
                if bit < 0 { throw fail("there is no such range") }
                words[bit / 32] |= 1 &<< (bit % 32)
            }
            for (i, w) in words.enumerated() { design.fields[TableField(.os2, at: (isPages ? 78 : 42) &+ i &* 4, size: 4)] = w }
        case let w:
            guard let at = Self.numbers[w] else { throw fail("“" + w + "” has no meaning here") }
            let v = try integer()
            design.fields[TableField(.os2, at: at)] = at >= 96 ? min(0xFFFF, max(0, v) &* 20) : v
        }
    }

    private mutating func baseline(_ word: String, _ bases: inout [Tag]) throws(FeatureFileError) {
        let isVertical = word.hasPrefix("VertAxis.")
        switch word {
        case "HorizAxis.BaseTagList", "VertAxis.BaseTagList":
            bases = []
            while !isNext(";") { bases.append(try tag()) }
        case "HorizAxis.BaseScriptList", "VertAxis.BaseScriptList":
            repeat {
                let script = try scriptTag(), usual = try tag()
                if !bases.contains(usual) { throw fail("“" + usual.string + "” isn't in “BaseTagList”") }
                var positions: [Tag: DesignNumber] = [:]
                for b in bases { positions[b] = try varying() }
                var s = ScriptBaselines(script, usual: usual, positions)
                s.isVertical = isVertical
                design.baselines.append(s)
            } while take(",")
        case "HorizAxis.MinMax", "VertAxis.MinMax":
            repeat {
                let script = try scriptTag(), language = try languageTag(), low = try number()
                try expect(",")
                let high = try number()
                guard low <= high, let i = design.baselines.firstIndex(where: { $0.script == script && $0.isVertical == isVertical }) else { throw fail("the script isn't in “BaseScriptList”, or the numbers are the wrong way around") }
                design.baselines[i].extents[language] = low...high
            } while take(",")
        default: throw fail("“" + word + "” has no meaning here")
        }
    }

    private mutating func style(_ word: String) throws(FeatureFileError) {
        switch word {
        case "ElidedFallbackName": design.styles!.fallback = try textBlock()
        case "ElidedFallbackNameID": design.styles!.fallbackNumber = try integer(0...0x7FFF)
        case "DesignAxis": let t = try tag(), order = try integer(0...0xFFFF); design.styles!.axes.append(.init(t, try textBlock(), order: order))
        case "AxisValue":
            try expect("{")
            var texts: [Text] = [], v = StyleNames.Value("", [])
            while !take("}") {
                if take(";") { continue }
                switch try name() {
                case "name": texts.append(try text())
                case "flag":
                    while !isNext(";") {
                        switch try name() {
                        case "OlderSiblingFontAttribute": v.isOlder = true
                        case "ElidableAxisValueName": v.isSilent = true
                        default: throw fail("there is no such flag")
                        }
                    }
                case "location":
                    let t = try tag()
                    var list: [Float] = []
                    while isNumberNext { list.append(try number()) }
                    guard design.styles!.axes.contains(where: { $0.tag == t }), 1...3 ~= list.count, list.count < 3 || list[1] <= list[0] && list[0] <= list[2] else { throw fail("this place needs a “DesignAxis”, and one to three numbers that fit") }
                    v.places.append(.init(t, list[0], range: list.count == 3 ? list[1]...list[2] : nil, linked: list.count == 2 ? list[1] : nil))
                default: throw fail("this has no meaning in “AxisValue”")
                }
            }
            guard let n = Self.text(texts), let first = v.places.first, v.places.count == 1 || v.places.allSatisfy({ $0.range == nil && $0.linked == nil }), !v.places.dropFirst().contains(where: { $0.axis == first.axis }) else {
                throw fail("“AxisValue” needs a name, and a place; of several each has one number")
            }
            v.name = n
            design.styles!.values.append(v)
        default: throw fail("“" + word + "” has no meaning here")
        }
    }

    // MARK: - The end

    mutating func finish() {
        // `aalt` has what all other features offer.
        var found = choices, aalt: [GlyphLookup] = []
        for t in choicesFrom + [Self.allChoices] { for k in uses.keys where k.tag == t { for n in uses[k] { lookups[n].alternates(lookups, numbers, &found) } } }
        if !found.isEmpty, !choicesFrom.isEmpty || !choices.isEmpty {
            let one = found.filter { $0.value.count == 1 }.mapValues { $0[0] }, several = found.filter { $0.value.count > 1 }
            for (rule, isEmpty) in [(GlyphRule.replace(one), one.isEmpty), (.choose(several), several.isEmpty)] where !isEmpty {
                var l = GlyphLookup(rule)
                l.name = "#aalt" + String(design.lookups.count &+ aalt.count)
                aalt.append(l)
            }
            for k in uses.keys where k.tag == Self.allChoices { uses.lookups[k] = nil }
            uses.keys.removeAll { $0.tag == Self.allChoices }
        }
        var parts: [[GlyphLookup]] = []
        for l in lookups { parts.append(l.finished(marks)) }
        design.lookups += aalt + parts.flatMap { $0 }
        func named(_ l: GlyphLookup) -> GlyphLookup { GlyphLookup(.sameAs(l.name!)) }
        if !aalt.isEmpty {
            let all = systems.isEmpty ? [System(script: .dflt, language: Self.others)] : systems
            design.features.append(LayoutFeature(Self.allChoices, aalt.map { named($0) }, uses: all.map { LayoutFeature.Use($0.script, $0.language) }))
        }
        // What is the same in several languages is written once.
        struct Same: Hashable { var tag: Tag, lookups: [Int], isRequired: Bool, variants: [String], more: [[Int]] }
        var places: [Same: Int] = [:]
        for k in uses.keys {
            let v = variants[k] ?? [], own = uses[k]
            if own.isEmpty && v.isEmpty && k.tag != Self.size { continue }
            let use = LayoutFeature.Use(k.system.script, k.system.language), s = Same(tag: k.tag, lookups: own, isRequired: required[k.system] == k.tag, variants: v.map { $0.condition }, more: v.map { $0.lookups })
            if let i = places[s] { design.features[i].uses.append(use); continue }
            func all(_ n: [Int]) -> [GlyphLookup] { n.flatMap { parts[$0].map { named($0) } } }
            var f = LayoutFeature(k.tag, all(own), uses: [use], name: names[k.tag], variants: v.map { LayoutFeature.Variant(conditions[$0.condition] ?? [:], all($0.lookups)) })
            f.details = details[k.tag]; f.isRequired = s.isRequired; f.usesFirstVariant = true
            places[s] = design.features.count
            design.features.append(f)
        }

        if kinds.isEmpty {
            for l in lookups where l.kind == .attachToLigatures { for n in l.bases.keys { kinds[n] = .ligature } }
            for l in lookups where l.kind == .attachToMarks { for n in l.bases.keys { kinds[n] = .mark } }
            for m in marks.values { for n in m.keys { kinds[n] = .mark } }
            for (n, k) in kinds { if let i = glyphs[n], i >= 0, design.glyphs[i].kind == nil { design.glyphs[i].kind = k } }
        } else { for i in design.glyphs.indices { design.glyphs[i].kind = kinds[design.glyphs[i].name] ?? GlyphKind.none } }
    }
}
