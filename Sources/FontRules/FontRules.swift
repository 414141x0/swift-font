// FontRules/FontRules.swift
// Rules that change what is looked for and what is found.

import FontCore
import FontShaper

/// What somebody set up for fonts on a computer: which folders have some, which of them to leave out, and rules such as "take
/// DejaVu Sans if Verdana isn't there" or "no hinting for this family".
///
///     var rules = FontRules()
///     rules.read(file: "fonts.conf", from: files)
///     var wanted: FontPattern = "Verdana:bold"
///     rules.prepare(&wanted)
///     let found = fonts.match(wanted, rules)
public struct FontRules: Sendable {
    /// A folder to look for fonts in, and the name to give it if that's another.
    public struct Folder: Equatable, Sendable {
        public var path: String
        public var shownAs: String?
        public init(path: String, shownAs: String? = nil) { self.path = path; self.shownAs = shownAs }
    }

    /// In the languages that the user reads, best first. Added to what is asked for.
    public var userLanguages: [String] = ["en"]
    /// The names of the program and the desktop, which rules can ask for.
    public var program: String?, desktop: String?

    public var fontFolders: [Folder] = []
    public var cacheFolders: [String] = []
    /// Seconds between looks for changes.
    public var rescanInterval = 30
    /// All files that were read, and what they say about themselves.
    public internal(set) var files: [(path: String, description: String)] = []
    /// What was wrong with them.
    public internal(set) var messages: [String] = []

    var rules: [(target: RuleTarget, steps: [Step])] = []
    var acceptedPaths: [String] = [], rejectedPaths: [String] = [], acceptedFonts: [FontPattern] = [], rejectedFonts: [FontPattern] = []

    /// Changes with the text of the rules, so that one can tell whether what they led to is still right.
    public internal(set) var fingerprint: UInt64 = 0xCBF2_9CE4_8422_2325
    /// What else has to be true for fonts to be used.
    public var filter: (@Sendable (FontPattern) -> Bool)?

    public init() {}

    enum Step: Sendable { case test(Test), edit(Edit) }
    enum Quantifier: Sendable { case any, all, first, notFirst }
    struct Test: Sendable {
        var property: FontProperty
        /// Where to look, if not at the pattern that the rule is applied to.
        var target: RuleTarget?
        var quantifier = Quantifier.any
        var op = RuleOperator.equal
        var skipsBlanks = false
        private(set) var values: [RuleExpression]
        /// Families are looked up all the time.
        private(set) var families: [FoldedText?] = []

        init(_ property: FontProperty, _ values: [RuleExpression], target: RuleTarget? = nil, _ quantifier: Quantifier = .any, _ op: RuleOperator = .equal, skipsBlanks: Bool = false) {
            self.property = property; self.values = values; self.target = target; self.quantifier = quantifier; self.op = op; self.skipsBlanks = skipsBlanks
            if property == .family { families = values.map { if case .value(.text(let s)) = $0 { FoldedText(s, skipsBlanks: skipsBlanks) } else { nil } } }
        }
    }
    enum Mode: Sendable { case assign, assignReplace, prepend, prependFirst, append, appendLast, delete, deleteAll }
    struct Edit: Sendable {
        var property: FontProperty
        var mode = Mode.assign
        var values: [RuleExpression]
        /// `nil` for that of the value that was found by a test.
        var binding: ValueBinding? = .weak
    }

    // MARK: - Applying

    /// Does to a request what has to be done before looking for a font: applies the rules, and fills in what was left open.
    public func prepare(_ request: inout FontPattern) {
        apply(to: &request, .pattern)
        complete(&request)
    }

    /// Applies the rules for a kind of pattern. For a font that was found, `request` is what was asked for.
    public func apply(to p: inout FontPattern, _ target: RuleTarget, request: FontPattern? = nil) {
        if target == .pattern {
            add: for l in userLanguages {
                for v in p[.languages] {
                    switch v {
                    case .languages(let s) where s.contains(l) || s.contains("und"): break add
                    case .text(let s) where isSame(s, l) || isSame(s, "und"): break add
                    default: break
                    }
                }
                p.append(.languages, .text(l), .weak)
            }
            if !p.has(.program), let program { p.append(.program, .text(program)) }
        }
        var families = Families()
        rules: for rule in rules where rule.target == target {
            /// Where tests have found something.
            var found: [(property: FontProperty, index: Int)] = []
            for step in rule.steps {
                switch step {
                case .test(let t):
                    let isOther = target == .font && t.target == .pattern
                    // Most rules are for families that nobody asked for. They are told apart without looking at the pattern.
                    if !isOther, t.property == .family, t.op == .equal, let last = t.families.last, let last, !families.contain(last, t.skipsBlanks, p) {
                        if t.quantifier == .all, !p.has(.family) { continue }
                        continue rules
                    }
                    let entries = (isOther ? request ?? FontPattern() : p)[entries: t.property]
                    if entries.isEmpty { if t.quantifier == .all { continue }; continue rules }
                    let i = Self.position(t, entries, target, p, request) { families.contain($0, t.skipsBlanks, p) }
                    let isSubject = t.target == nil || t.target == target
                    if isSubject, let i, !found.contains(where: { $0.property == t.property }) { found.append((t.property, i)) }
                    guard let i, t.quantifier != .first || i == 0, t.quantifier != .notFirst || i != 0 else { continue rules }
                case .edit(let e):
                    let mark = found.firstIndex { $0.property == e.property }
                    let new = Self.apply(e, to: &p, target, request, mark.map { found[$0].index }) { index in
                        guard let mark else { return }
                        if let index { found[mark].index = index } else { found.remove(at: mark) }
                    }
                    if e.property == .family { families.change(e.mode, new) }
                }
            }
        }
    }

    /// The families of a pattern, for as long as they stay the same.
    private struct Families {
        private var names: [Set<FoldedText>?] = [nil, nil]
        /// What was added can be found right away. For everything else the set is made again.
        mutating func change(_ mode: Mode, _ new: [FontPattern.Entry]) {
            guard [.prepend, .prependFirst, .append, .appendLast].contains(mode) else { names = [nil, nil]; return }
            for k in 0...1 where names[k] != nil { for e in new { if case .text(let t) = e.value { names[k]!.insert(FoldedText(t, skipsBlanks: k == 1)) } } }
        }
        mutating func contain(_ s: FoldedText, _ skipsBlanks: Bool, _ p: FontPattern) -> Bool {
            let k = skipsBlanks ? 1 : 0
            if let n = names[k] { return n.contains(s) }
            var new: Set<FoldedText> = []
            for v in p[.family] { if case .text(let t) = v { new.insert(FoldedText(t, skipsBlanks: skipsBlanks)) } }
            names[k] = new
            return new.contains(s)
        }
    }

    /// The first of the values that a test is about, or for tests of all values the first if all fit.
    private static func position(_ t: Test, _ entries: [FontPattern.Entry], _ target: RuleTarget, _ p: FontPattern, _ request: FontPattern?, _ hasFamily: (FoldedText) -> Bool) -> Int? {
        var out: Int?
        for e in t.values {
            let wanted = e.evaluate(for: t.property, target, p, request)
            for (i, v) in entries.enumerated() {
                if v.value.compare(t.op, wanted, skipsBlanks: t.skipsBlanks) {
                    if out == nil { out = i }
                    if t.quantifier != .all { break }
                } else if t.quantifier == .all { out = nil; break }
            }
            // With several families, all the others must be there too.
            if t.property == .family, t.op == .equal, case .text(let s) = wanted, !hasFamily(FoldedText(s, skipsBlanks: t.skipsBlanks)) { out = nil }
        }
        return out
    }

    /// Returns the new values. `index` is that of the value that a test has found, and `move` tells where that is afterwards.
    private static func apply(_ e: Edit, to p: inout FontPattern, _ target: RuleTarget, _ request: FontPattern?, _ index: Int?, _ move: (Int?) -> Void) -> [FontPattern.Entry] {
        var entries = p[entries: e.property]
        let index = index.flatMap { $0 < entries.count ? $0 : nil }
        // Values that go to one of the ends are not next to the one that was found.
        let isNext = e.mode == .assign || e.mode == .prepend || e.mode == .append, binding = e.binding ?? (isNext ? index.map { entries[$0].binding } : nil) ?? .weak
        var new: [FontPattern.Entry] = []
        for x in e.values {
            let v = x.evaluate(for: e.property, target, p, request)
            if v != .none { new.append(.init(value: v, binding: binding)) }
        }
        // One wrong value spoils them all.
        if !new.allSatisfy({ e.property.accepts($0.value) }) { new = [] }
        switch (e.mode, index) {
        case (.assign, let i?): entries.replaceSubrange(i...i, with: new); move(new.isEmpty ? nil : i)
        case (.assign, nil), (.assignReplace, _): entries = new; move(nil)
        case (.prepend, let i?): entries.insert(contentsOf: new, at: i); move(i + new.count)
        case (.prepend, nil), (.prependFirst, _): entries.insert(contentsOf: new, at: 0); if let index { move(index + new.count) }
        case (.append, let i?): entries.insert(contentsOf: new, at: i + 1)
        case (.append, nil), (.appendLast, _): entries += new
        case (.delete, let i?): entries.remove(at: i); move(nil)
        case (.delete, nil), (.deleteAll, _): entries = []; move(nil)
        }
        p[entries: e.property] = entries
        return new
    }

    // MARK: - What was left open

    /// Fills in what a request doesn't say: a regular style, 12 points and so on.
    public func complete(_ p: inout FontPattern) {
        func add(_ property: FontProperty, _ v: PatternValue) { if !p.has(property) { p.append(property, v) } }
        add(.weight, .integer(80)); add(.slant, .integer(0)); add(.width, .integer(100))
        for q in [FontProperty.hinting, .globalAdvance, .embeddedBitmap] { add(q, .flag(.on)) }
        for q in [FontProperty.verticalLayout, .autohint, .decorative, .symbol, .variable] { add(q, .flag(.off)) }
        let scale = p.number(.scale) ?? 1, dpi = p.number(.dpi) ?? 75
        var size = p.first(.size)?.range.map { ($0.low + $0.high) / 2 } ?? 12
        if let pixels = p.first(.pixelSize)?.number { size = pixels / dpi * 72 / scale } else {
            p[.scale] = [.number(scale)]; p[.dpi] = [.number(dpi)]
            p[.pixelSize] = [.number(size * scale * (dpi / 72))]
        }
        p[.size] = [.number(size)]
        add(.fontVersion, .integer(0x7FFF_FFFF)); add(.hintStyle, .integer(3)); add(.nameLanguage, .text(userLanguages.first ?? "en"))
        for q in [FontProperty.familyLanguage, .styleLanguage, .fullNameLanguage] where !p.has(q) {
            if let v = p.first(.nameLanguage) { p.append(q, v) }
            // Not just "en", which would be as good as the user's own language if that comes with a country.
            p.append(q, .text("en-us"), .weak)
        }
        if let program { add(.program, .text(program)) }
        if let desktop { add(.desktop, .text(desktop)) }
        add(.order, .integer(0))
    }

    // MARK: - Leaving out

    /// Whether a font file or folder is to be used.
    public func accepts(path: String) -> Bool { acceptedPaths.contains { isMatch(path, glob: $0) } || !rejectedPaths.contains { isMatch(path, glob: $0) } }
    /// Whether a font is to be used, after the rules for `scan` have been applied to it.
    public func accepts(_ font: FontPattern) -> Bool {
        (acceptedFonts.contains(where: font.isListed) || !rejectedFonts.contains(where: font.isListed)) && filter?(font) != false
    }

    // MARK: - From the environment

    /// The languages of the user according to variables such as `LANG`.
    public static func languages(_ variable: (String) -> String?) -> [String] {
        func value(_ n: String) -> String? { variable(n).flatMap { $0.isEmpty ? nil : $0 } }
        let type = value("LC_CTYPE").flatMap { isSame($0, "UTF-8") ? nil : $0 }
        guard let all = value("FC_LANG") ?? value("LC_ALL") ?? type ?? value("LANG") else { return ["en"] }
        var out: [String] = []
        for part in all.split(separator: ":") { if let l = language(String(part)), !out.contains(l) { out.append(l) } }
        return out.isEmpty ? ["en"] : out
    }
    /// `sr_RS.UTF-8@latin` is `sr-rs@latin`, or as much of that as is known.
    private static func language(_ locale: String) -> String? {
        if ["C", "C.UTF-8", "C.utf8", "POSIX"].contains(where: { isSame($0, locale) }) { return "en" }
        let sides = locale.lowercased().split(separator: "@", maxSplits: 1), place = sides.first?.split(separator: ".").first ?? ""
        let parts = place.split(maxSplits: 1) { $0 == "_" || $0 == "-" }, variant = sides.count > 1 ? "@" + sides[1] : ""
        guard let name = parts.first, 2...3 ~= name.utf8.count else { return nil }
        let country = parts.count > 1 ? parts[1] : ""
        if !country.isEmpty, !(2...3 ~= country.utf8.count), !(country.hasPrefix("z") && country.utf8.count < 5) { return nil }
        let all = (country.isEmpty ? "" : name + "-" + country) + variant
        return [all, name + variant, String(name)].first { Orthographies.index($0) != nil } ?? (country.isEmpty ? name + variant : all)
    }
}
