// FontRules/RuleFile.swift
// Reads the XML files that rules for choosing fonts are written in.

import FontCore
import FontLayout
import FontShaper

/// Where rule files come from. A program without a file system can make something up.
public protocol RuleFiles {
    /// The text of a file, `nil` if there is none.
    func text(of path: String) -> String?
    /// The names of what is in a folder, `nil` if there is none.
    func names(in folder: String) -> [String]?
    /// A variable such as `HOME`.
    func variable(_ name: String) -> String?
    /// Where relative paths start.
    var currentFolder: String { get }
    /// Folders in which files are looked for that are given only by name.
    var ruleFolders: [String] { get }
}

/// An element of an XML file with everything in it.
private struct Node {
    var element: MarkupElement
    var children: [Node] = []
    var text = ""

    var name: String { element.name }
    subscript(_ attribute: String) -> String? { element[attribute] }
    var trimmed: String {
        let isBlank = { (c: UInt8) in c == 0x20 || 0x09...0x0D ~= c }
        guard let a = text.utf8.firstIndex(where: { !isBlank($0) }), let b = text.utf8.lastIndex(where: { !isBlank($0) }) else { return "" }
        return String(decoding: text.utf8[a...b], as: UTF8.self)
    }
    var isNil: Bool { self["xsi:nil"].flatMap { RuleFlag($0) } == .on }

    static func read(_ markup: String) throws(MarkupError) -> Node {
        var open = [Node(element: MarkupElement(name: ""))]
        try MarkupElement.read(markup) { e in open.append(Node(element: e)) } end: {
            let done = open.removeLast()
            open[open.count - 1].children.append(done)
        } text: { open[open.count - 1].text += $0 }
        return open[0]
    }
}

extension FontRules {
    /// Reads a rule file or a folder with some, and whatever they include. Without a name, that's the file that the user has set up.
    ///
    /// Mistakes don't stop it: they are listed in `messages`, and what makes sense is used.
    @discardableResult
    public mutating func read(file name: String? = nil, from files: some RuleFiles, isOptional: Bool = false) -> Bool {
        let name = name ?? files.variable("FONTCONFIG_FILE").flatMap { $0.isEmpty ? nil : $0 } ?? "fonts.conf"
        for path in Self.places(name, files) {
            if self.files.contains(where: { $0.path == path }) { return true }
            if let names = files.names(in: path) {
                self.files.append((path, ""))
                let parts = names.filter { $0.utf8.first.map { 0x30...0x39 ~= $0 } == true && $0.utf8.count < 256 && $0.hasSuffix(".conf") }
                for n in parts.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) { read(file: path + "/" + n, from: files) }
                return true
            }
            if let text = files.text(of: path) {
                self.files.append((path, ""))
                read(text, path: path, from: files)
                return true
            }
        }
        if !isOptional { messages.append("\(name): not found") }
        return isOptional
    }

    /// Reads rules from a text. `path` tells where that is from.
    public mutating func read(_ markup: String, path: String, from files: some RuleFiles) {
        for c in path.utf8 { fingerprint = (fingerprint ^ UInt64(c)) &* 0x100_0000_01B3 }
        for c in markup.utf8 { fingerprint = (fingerprint ^ UInt64(c)) &* 0x100_0000_01B3 }
        do throws(MarkupError) {
            var reader = RuleReader(path: path)
            for root in try Node.read(markup).children where root.name == "fontconfig" { for n in root.children { read(n, &reader, files) } }
            messages += reader.messages
        } catch { messages.append("\(path): not well-formed at byte \(error.offset)") }
    }

    private mutating func read(_ n: Node, _ r: inout RuleReader, _ files: some RuleFiles) {
        switch n.name {
        case "match": if let rule = r.match(n) { rules.append(rule) }
        case "alias": rules += r.alias(n)
        case "include":
            guard let path = n["prefix"] == "xdg" ? Self.join(Self.home(files, "XDG_CONFIG_HOME", ".config"), n.text) : n.text else { return }
            read(file: path, from: files, isOptional: n["ignore_missing"].flatMap { RuleFlag($0) } == .on)
        case "dir":
            if n.text.isEmpty { r.warn("empty folder name"); return }
            for f in Self.paths(n, r.path, files) where !fontFolders.contains(where: { $0.path == f }) { fontFolders.append(Folder(path: f)) }
        case "remap-dir":
            guard !n.text.isEmpty, let name = n["as-path"] else { r.warn("remap-dir without a path"); return }
            for f in Self.paths(n, r.path, files) { fontFolders.removeAll { $0.path == f }; fontFolders.append(Folder(path: f, shownAs: name)) }
        case "reset-dirs": fontFolders = []
        case "cachedir":
            if n.text.isEmpty { r.warn("empty folder name"); return }
            guard let path = n["prefix"] == "xdg" ? Self.join(Self.home(files, "XDG_CACHE_HOME", ".cache"), n.text) : Self.expand(n.text, files), !cacheFolders.contains(path) else { return }
            cacheFolders.append(path)
        case "config":
            for c in n.children where c.name == "rescan" { if case .integer(let v)? = c.children.compactMap({ r.value($0) }).first { rescanInterval = v } }
        case "selectfont":
            for c in n.children {
                let isAccepted = c.name == "acceptfont"
                guard isAccepted || c.name == "rejectfont" else { r.warn("unknown element \(c.name)"); continue }
                for s in c.children {
                    if s.name == "glob", let g = Self.expand(s.text, files, isGlob: true) { if isAccepted { acceptedPaths.append(g) } else { rejectedPaths.append(g) } }
                    else if s.name == "pattern" { let p = r.pattern(s); if isAccepted { acceptedFonts.append(p) } else { rejectedFonts.append(p) } }
                    else { r.warn("bad font selector \(s.name)") }
                }
            }
        case "description": if let i = self.files.firstIndex(where: { $0.path == r.path }) { self.files[i].description = n.trimmed }
        case "cache": break
        default: r.warn("unknown element \(n.name)")
        }
    }

    // MARK: - Paths

    private static func join(_ a: String?, _ b: String) -> String? { a.map { $0 + "/" + b } }

    /// A folder of the user's, from a variable or below their home.
    private static func home(_ files: some RuleFiles, _ variable: String, _ name: String) -> String? {
        if let v = files.variable(variable), !v.isEmpty { return v }
        return join(files.variable("HOME"), name)
    }

    /// Where a file may be, best first.
    private static func places(_ name: String, _ files: some RuleFiles) -> [String] {
        if name.utf8.first == 0x2F || name.utf8.first == 0x7E { return expand(name, files).map { [$0] } ?? [] }
        let own = files.variable("FONTCONFIG_PATH")?.split(separator: ":").map(String.init) ?? []
        return (own + files.ruleFolders).compactMap { expand($0 + "/" + name, files) }
    }

    /// An absolute path without dots in it.
    private static func expand(_ path: String, _ files: some RuleFiles, isGlob: Bool = false) -> String? {
        var path = path
        if path.utf8.first == 0x7E { guard let h = files.variable("HOME") else { return nil }; path = h + path.dropFirst() }
        if isGlob { return path }
        if path.utf8.first != 0x2F { path = files.currentFolder + "/" + path }
        var out: [Substring] = []
        for part in path.split(separator: "/") { if part == ".." { _ = out.popLast() } else if part != "." { out.append(part) } }
        return "/" + out.joined(separator: "/")
    }

    /// The folders that an element stands for.
    private static func paths(_ n: Node, _ file: String, _ files: some RuleFiles) -> [String] {
        var all: [String?] = [n.text]
        switch n["prefix"] {
        case "xdg":
            guard let own = home(files, "XDG_DATA_HOME", ".local/share") else { return [] }
            let others = files.variable("XDG_DATA_DIRS").flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
            all = ([own] + others.split(separator: ":").map(String.init)).map { join($0, n.text) }
        case "relative": all = [file.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/") + "/" + n.text]
        default: break
        }
        return all.compactMap { $0.flatMap { expand($0, files) } }
    }
}

/// Turns elements into rules.
private struct RuleReader {
    var path: String
    var messages: [String] = []

    mutating func warn(_ s: String) { messages.append("\(path): \(s)") }

    mutating func match(_ n: Node) -> (target: RuleTarget, steps: [FontRules.Step])? {
        guard let target = target(n["target"] ?? "pattern") else { warn("invalid match target"); return nil }
        var steps: [FontRules.Step] = []
        for c in n.children {
            if c.name == "test" { if let t = test(c) { steps.append(.test(t)) } } else if c.name == "edit" {
                guard let e = edit(c) else { continue }
                if target == .scan, !e.property.isKnown { warn("a rule for scanning can't edit \(e.property.name)"); return nil }
                steps.append(.edit(e))
            } else { warn("invalid match element \(c.name)") }
        }
        if steps.isEmpty { warn("match without test or edit"); return nil }
        return (target, steps)
    }

    /// An alias is a short way to write a rule that adds families next to one.
    ///
    /// Next to a name for a kind of fonts, those families are of that kind. So the fonts in them are marked too.
    mutating func alias(_ n: Node) -> [(target: RuleTarget, steps: [FontRules.Step])] {
        guard let binding = binding(n["binding"]) else { return [] }
        var steps: [FontRules.Step] = [], families: [RuleExpression] = [], edits: [(FontRules.Mode, [RuleExpression])] = [(.prepend, []), (.append, []), (.appendLast, [])]
        for c in n.children {
            let list = c.children.filter { $0.name == "family" }.map { RuleExpression.value(.text($0.text)) }
            switch c.name {
            case "family": families.append(.value(.text(c.text)))
            case "test": if let t = test(c) { steps.append(.test(t)) }
            case "prefer": edits[0].1 = list
            case "accept": edits[1].1 = list
            case "default": edits[2].1 = list
            default: warn("bad alias element \(c.name)")
            }
        }
        edits.removeAll { $0.1.isEmpty }
        if families.isEmpty { warn("missing family in alias"); return [] }
        if edits.isEmpty { return [] }
        steps.append(.test(.init(.family, families, target: .pattern, skipsBlanks: true)))
        for (mode, list) in edits { steps.append(.edit(.init(property: .family, mode: mode, values: list, binding: binding))) }
        var rules: [(target: RuleTarget, steps: [FontRules.Step])] = [(.pattern, steps)]
        guard families.count == 1, case .value(.text(let name)) = families[0], let kind = FontProperty.genericFamily.value(named: name) else { return rules }
        for f in edits.flatMap({ $0.1 }) {
            let isIt = FontRules.Step.test(.init(.family, [f], skipsBlanks: true))
            for old in kind == 0 ? [0] : [0, kind] {
                rules.append((.scan, [isIt, .test(.init(.genericFamily, [.value(.integer(old))])), .edit(.init(property: .genericFamily, mode: .delete, values: []))]))
            }
            rules.append((.scan, [isIt, .edit(.init(property: .genericFamily, mode: .append, values: [.value(.integer(kind))], binding: binding))]))
        }
        return rules
    }

    mutating func test(_ n: Node) -> FontRules.Test? {
        guard let name = n["name"] else { warn("missing test name"); return nil }
        var target: RuleTarget?
        if let t = n["target"], t != "default" { target = self.target(t); if target == nil { warn("invalid test target \(t)"); return nil } }
        let quantifier: FontRules.Quantifier, op: RuleOperator
        switch n["qual"] ?? "any" {
        case "any": quantifier = .any
        case "all": quantifier = .all
        case "first": quantifier = .first
        case "not_first": quantifier = .notFirst
        case let q: warn("invalid test qual \(q)"); return nil
        }
        guard let known = Self.operators[n["compare"] ?? "eq"], known.isComparison else { warn("invalid test compare"); return nil }
        op = known
        let values = n.children.compactMap { expression($0) }
        if values.isEmpty { warn("missing test expression"); return nil }
        return .init(FontProperty(name), values, target: target, quantifier, op, skipsBlanks: n["ignore-blanks"].flatMap { RuleFlag($0) } == .on)
    }

    mutating func edit(_ n: Node) -> FontRules.Edit? {
        guard let name = n["name"] else { warn("missing edit name"); return nil }
        guard let mode = Self.modes[n["mode"] ?? "assign"] else { warn("invalid edit mode"); return nil }
        guard let binding = binding(n["binding"]) else { return nil }
        return .init(property: FontProperty(name), mode: mode, values: n.children.compactMap { expression($0) }, binding: binding)
    }

    mutating func pattern(_ n: Node) -> FontPattern {
        var p = FontPattern()
        for c in n.children {
            guard c.name == "patelt", let name = c["name"] else { warn("unknown pattern element \(c.name)"); continue }
            for v in c.children { if let v = value(v) { p.append(FontProperty(name), v) } }
        }
        return p
    }

    private func target(_ s: String) -> RuleTarget? { s == "pattern" ? .pattern : s == "font" ? .font : s == "scan" ? .scan : nil }
    private mutating func binding(_ s: String?) -> ValueBinding?? {
        switch s {
        case nil, "weak": return .some(.weak)
        case "strong": return .some(.strong)
        case "same": return .some(nil)
        case let s?: warn("invalid binding \(s)"); return nil
        }
    }

    private static let operators: [String: RuleOperator] = [
        "eq": .equal, "not_eq": .notEqual, "less": .less, "less_eq": .lessOrEqual, "more": .more, "more_eq": .moreOrEqual, "contains": .contains, "not_contains": .containsNot,
        "or": .or, "and": .and, "plus": .plus, "minus": .minus, "times": .times, "divide": .divide,
    ]
    private static let modes: [String: FontRules.Mode] = [
        "assign": .assign, "assign_replace": .assignReplace, "prepend": .prepend, "prepend_first": .prependFirst, "append": .append, "append_last": .appendLast, "delete": .delete, "delete_all": .deleteAll,
    ]
    private static let roundings: [String: FloatingPointRoundingRule] = ["floor": .down, "ceil": .up, "round": .toNearestOrAwayFromZero, "trunc": .towardZero]

    // MARK: - Values

    /// A value that is written down as it is.
    mutating func value(_ n: Node) -> PatternValue? {
        let s = n.trimmed
        if n.name == "string" { return .text(n.text) }
        if n.isNil { return PatternValue.none }
        func numbers(_ all: [PatternValue]) -> [Double] { all.compactMap { $0.number } }
        switch n.name {
        case "int": if let v = Self.integer(s) { return .integer(v) }
        case "double": if let (v, k) = leadingNumber(s.utf8), k == s.utf8.count { return .number(v) }
        case "bool": if let v = RuleFlag(s) { return .flag(v) }
        case "const": if let c = FontProperty.constant(s) { return .integer(c.value) }
        case "range":
            let v = numbers(n.children.compactMap { value($0) })
            if v.count == 2, v[0] <= v[1] { return .range(v[0], v[1]) }
        case "matrix":
            let v = numbers(n.children.compactMap { value($0) })
            if v.count == 4 { return .matrix(RuleMatrix(xx: v[0], xy: v[1], yx: v[2], yy: v[3])) }
        case "langset": return .languages(LanguageSet(n.children.filter { $0.name == "string" }.map { $0.text }))
        case "charset":
            let ranges = n.children.compactMap { c in value(c)?.range }.filter { $0.low <= $0.high && 0...0x10FFFF ~= $0.low && 0...0x10FFFF ~= $0.high }
            return .characters(CharacterCoverage(any: ranges.map { UInt32($0.low)...UInt32($0.high) }))
        default: warn("unknown value \(n.name)"); return nil
        }
        warn("\"\(s)\" is no \(n.name)")
        return nil
    }
    /// Whole numbers may be written like in C, with `0x` in front.
    private static func integer(_ s: String) -> Int? {
        let isNegative = s.utf8.first == 0x2D, digits = s.drop { $0 == "-" || $0 == "+" }, isHex = digits.hasPrefix("0x") || digits.hasPrefix("0X")
        let v = isHex ? Int(digits.dropFirst(2), radix: 16) : digits.hasPrefix("0") && digits.utf8.count > 1 ? Int(digits, radix: 8) : Int(digits)
        return v.map { isNegative ? -$0 : $0 }
    }

    mutating func expression(_ n: Node) -> RuleExpression? {
        if n.isNil { return .value(.none) }
        switch n.name {
        case "const": return .constant(n.trimmed)
        case "name":
            var of: RuleTarget?
            if let t = n["target"], t != "default" { of = target(t); if of == nil { warn("invalid name target \(t)"); return nil } }
            return .property(FontProperty(n.trimmed), target: of)
        case "matrix":
            let parts = n.children.compactMap { expression($0) }
            if parts.count == 4 { return .matrix(parts) }
            warn("a matrix takes four numbers"); return nil
        case "if", "not", "floor", "ceil", "round", "trunc":
            let parts = n.children.compactMap { expression($0) }
            guard parts.count == (n.name == "if" ? 3 : 1) else { warn("wrong number of values in \(n.name)"); return nil }
            return n.name == "if" ? .choice(parts[0], parts[1], parts[2]) : Self.roundings[n.name].map { .rounded($0, parts[0]) } ?? .not(parts[0])
        default:
            guard let op = Self.operators[n.name] else { return value(n).map { .value($0) } }
            // Several values are taken together from the last to the first.
            var parts = n.children.compactMap { expression($0) }
            guard var out = parts.popLast() else { return nil }
            while let p = parts.popLast() { out = .binary(op, p, out) }
            return out
        }
    }
}
