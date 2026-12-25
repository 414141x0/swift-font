// FontSystem/FontConfiguration.swift
// Fonts as rule files say.

import Foundation
import FontCore
import FontParser
import FontRules
import FontShaper
import FontText
import FontLayout
import Synchronization

/// The fonts that a computer has according to its rule files (`fonts.conf`), and what those rules do to a request.
///
///     let fonts = FontConfiguration.shared
///     let font = fonts.font("Helvetica-12:bold:lang=ja")
///
/// It gives the same answers as other programs that go by these files.
public final class FontConfiguration: Sendable {
    /// What `FONTCONFIG_FILE` or `fonts.conf` say.
    public static let shared = FontConfiguration()

    private struct State {
        var rules: FontRules
        var fonts: FontSet
        var loaded: [String: TextFont] = [:]
        var faces: [String: ShapingFace] = [:]
    }
    private let state: Mutex<State>

    /// `file` is the rule file to start with. `variables` are those of the environment, such as `FONTCONFIG_PATH` and `LANG`.
    ///
    /// What is found out about fonts is kept in the first of the cache folders that can be written to, unless `usesCache` is false.
    public convenience init(file: String? = nil, variables: [String: String] = ProcessInfo.processInfo.environment, usesCache: Bool = true) {
        let files = DiskFiles(variables: variables)
        var rules = FontRules()
        rules.userLanguages = FontRules.languages { variables[$0] }
        rules.program = ProcessInfo.processInfo.processName
        rules.desktop = variables["XDG_CURRENT_DESKTOP"].flatMap { $0.isEmpty ? nil : $0 }
        // Without any rules, there are still the usual folders.
        if !rules.read(file: file, from: files), rules.fontFolders.isEmpty { rules.fontFolders = SystemFonts.folders.map { FontRules.Folder(path: $0) } }
        self.init(rules: rules, usesCache: usesCache)
    }

    /// Looks for the fonts in the folders of `rules`.
    public init(rules: FontRules, usesCache: Bool = true) {
        state = Mutex(State(rules: rules, fonts: Self.search(rules, usesCache: usesCache)))
    }

    public var rules: FontRules { state.withLock { $0.rules } }
    /// All fonts there are, those that the program has added last.
    public var fonts: FontSet { state.withLock { $0.fonts } }

    // MARK: - Finding

    /// What to use for a request, such as `"serif:italic"`: a font with everything there is to know about it, and how to use it.
    public func match(_ request: FontPattern) -> FontPattern? {
        let (rules, fonts) = state.withLock { ($0.rules, $0.fonts) }
        var request = request
        rules.prepare(&request)
        return fonts.match(request, rules)
    }

    /// All fonts for a request, best first. Those that can't write anything that ones before them can't are left out if `isTrimmed`.
    public func matches(_ request: FontPattern, isTrimmed: Bool = true) -> [FontPattern] {
        let (rules, fonts) = state.withLock { ($0.rules, $0.fonts) }
        var request = request
        rules.prepare(&request)
        return fonts.sorted(for: request, isTrimmed: isTrimmed).map { FontSet.render($0, for: request, rules) }
    }

    /// The fonts that have everything `pattern` says, such as `":lang=ko:spacing=mono"`.
    public func list(_ pattern: FontPattern = FontPattern(), _ properties: [FontProperty]? = nil) -> [FontPattern] {
        let (rules, fonts) = state.withLock { ($0.rules, $0.fonts) }
        return fonts.list(pattern, properties, language: rules.userLanguages.first ?? "en")
    }

    // MARK: - Using

    /// The font for a request, ready to write with.
    public func font(_ request: FontPattern) -> TextFont? { match(request).flatMap(load) }

    /// Fonts for a request, and behind them all others there are for what those can't write.
    public func cascade(_ request: FontPattern) -> FontCascade? {
        let all = matches(request)
        guard let first = all.lazy.compactMap(load).first else { return nil }
        return FontCascade([first]) { [self] wanted in
            all.first { p in p.characters().map { c in wanted.scalars.allSatisfy { c.contains($0) } } == true }.flatMap(load)
        }
    }

    /// Loads a font that was found, with its axes set, slanted or made bolder as it says.
    public func load(_ found: FontPattern) -> TextFont? {
        guard let path = found.text(.file) else { return nil }
        let index = found.integer(.index) ?? 0, number = index & 0xFFFF, instance = index >> 16, matrix = found[.matrix].first
        let settings = found.text(.fontVariations) ?? "", isBold = found.flag(.embolden) == true, key = "\(path)#\(index);\(settings);\(isBold);\(matrix?.text ?? "")", file = "\(path)#\(number)"
        if let known = state.withLock({ $0.loaded[key] }) { return known }
        var face = state.withLock { $0.faces[file] }
        if face == nil { face = FontFace(path: path, index: number).map { ShapingFace($0) } }
        guard let face else { return nil }
        var axes: [(FontCore.Tag, Float)] = []
        let instances = face.font.namedInstances
        if instance > 0, instance <= instances.count { for (a, v) in zip(face.font.axes, instances[instance - 1].values) { axes.append((a.tag, v)) } }
        for part in settings.split(separator: ",") {
            let sides = part.split(separator: "=")
            if sides.count == 2, let v = Float(sides[1].trimmingCharacters(in: .whitespaces)) { axes.append((FontCore.Tag(ascii: sides[0].trimmingCharacters(in: .whitespaces)), v)) }
        }
        var style = SyntheticStyle(bold: isBold ? 1 / 24 : 0)
        if case .matrix(let m)? = matrix, m.xx != 0 { style.slant = Float(m.xy / m.xx) }
        let made = TextFont(face, axes: axes, style: style)
        return state.withLock {
            if let known = $0.loaded[key] { return known }
            $0.faces[file] = face; $0.loaded[key] = made
            return made
        }
    }

    // MARK: - Changing

    /// Adds a font file or a folder with some, for this program only. Returns how many fonts there were.
    @discardableResult
    public func add(path: String) -> Int {
        let rules = rules, files = Self.isFolder(path) ? Self.files([FontRules.Folder(path: path)], rules).map(\.path) : [path]
        let found = files.flatMap { Self.accepted($0, nil, rules) }
        state.withLock { s in for f in found { s.fonts.append(f, isOwn: true) } }
        return found.count
    }
    /// Takes away what was added.
    public func removeAdded() { state.withLock { $0.fonts.removeOwn() } }

    /// Whether the program's own fonts come before others that are as good.
    public var prefersAdded: Bool {
        get { state.withLock { $0.fonts.prefersOwn } }
        set { state.withLock { $0.fonts.prefersOwn = newValue } }
    }

    // MARK: - Looking for fonts

    private struct File: Equatable { var path: String; var shownAs: String?; var stamp: SystemFonts.Stamp }

    private static func search(_ rules: FontRules, usesCache: Bool) -> FontSet {
        let files = files(rules.fontFolders, rules), caches = usesCache ? rules.cacheFolders.map { $0 + "/swiftfont-rules-4" } : []
        let old = caches.lazy.compactMap { FileManager.default.contents(atPath: $0) }.first.flatMap { Cache($0, rules.fingerprint) }
        if let old, old.files == files { return old.fonts }
        var rows: [String: Range<Int>] = [:], at = 0
        if let old { for (f, n) in zip(old.files, old.counts) { rows["\(f)"] = at..<at + n; at += n } }
        var new = Cache(files: files)
        for f in new.files {
            let known = rows["\(f)"]
            let fonts = if let known, let old { known.map { old.fonts[$0] } } else { accepted(f.path, f.shownAs, rules) }
            new.counts.append(fonts.count)
            for p in fonts { new.fonts.append(p) }
        }
        for c in caches {
            try? FileManager.default.createDirectory(atPath: (c as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if (try? new.data(rules.fingerprint).write(to: URL(fileURLWithPath: c), options: .atomic)) != nil { break }
        }
        return new.fonts
    }

    /// The fonts in a file with the rules for new ones applied, without those that nobody wants.
    private static func accepted(_ path: String, _ shown: String?, _ rules: FontRules) -> [FontPattern] {
        scan(path).compactMap { f in
            var f = f
            if let shown { f[.file] = [.text(shown)] }
            rules.apply(to: &f, .scan)
            return rules.accepts(f) ? f : nil
        }
    }

    /// Goes through folders in the order in which they are found. That decides between fonts that are as good as each other.
    private static func files(_ start: [FontRules.Folder], _ rules: FontRules) -> [File] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var folders = start, next = 0, seen: Set<String> = [], out: [File] = []
        while next < folders.count {
            let folder = folders[next]
            next += 1
            guard rules.accepts(path: folder.path), seen.insert(URL(fileURLWithPath: folder.path).resolvingSymlinksInPath().path).inserted,
                  let all = try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder.path), includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { continue }
            for (n, url) in all.map({ ($0.lastPathComponent, $0) }).sorted(by: { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }) {
                let path = folder.path + "/" + n, shown = folder.shownAs.map { $0 + "/" + n }
                guard var about = try? url.resourceValues(forKeys: Set(keys)) else { continue }
                if about.isSymbolicLink == true { guard let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: Set(keys)) else { continue }; about = target }
                if about.isDirectory == true { folders.append(FontRules.Folder(path: path, shownAs: shown)); continue }
                guard rules.accepts(path: shown ?? path), let date = about.contentModificationDate, let size = about.fileSize else { continue }
                out.append(File(path: path, shownAs: shown, stamp: SystemFonts.Stamp(modified: Int64(date.timeIntervalSinceReferenceDate * 1000), size: Int64(size))))
            }
        }
        return out
    }

    private static func isFolder(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// Describes all fonts in a file.
    package static func scan(_ path: String) -> [FontPattern] {
        var out: [FontPattern] = []
        if let file = PartialFile(path), !file.faces.isEmpty {
            let tables = [.head, .name, .os2, .fvar, .cmap, .hhea, .hmtx, .maxp, .loca].map { (t: FontCore.Tag) in t } + ["prep", "sbix", "CBLC", "EBLC", "bloc"].map { FontCore.Tag(ascii: $0) }
            for (i, at) in file.faces.enumerated() {
                guard let face = file.font(at: at, tables: tables, starts: [.gsub, .gpos], keepsOthers: true) else { continue }
                out += FontPattern.all(in: face, path: path, index: i)
            }
            return out
        }
        guard let handle = FileHandle(forReadingAtPath: path), let head = try? handle.read(upToCount: 4), head.count == 4,
              // Compressed fonts, and those for PostScript printers as text, for PCs and for old Macs.
              ["wOF", "%!", "\u{80}\u{1}", "\0\0\u{1}\0"].contains(where: { head.starts(with: $0.unicodeScalars.map { UInt8($0.value) }) }),
              let data = FileManager.default.contents(atPath: path) else { return [] }
        let bytes = Array(data), wrapper = head.last == UInt8(ascii: "2") ? "WOFF2" : "WOFF"
        for i in 0..<FontFace.count(in: bytes.span) { if let f = try? FontFace(data: bytes, index: i) { out += FontPattern.all(in: f, path: path, index: i, wrapper: wrapper) } }
        return out
    }

    // MARK: - Cache

    /// What was found the last time: a line for each file, an empty one, and then all fonts.
    private struct Cache {
        var files: [File]
        /// How many of `fonts` each file has.
        var counts: [Int] = []
        var fonts = FontSet()

        init(files: [File]) { self.files = files.filter { !$0.path.contains("\n") } }
        init?(_ data: Data, _ fingerprint: UInt64) {
            let bytes = Array(data)
            guard let end = bytes.indices.first(where: { $0 + 1 < bytes.count && bytes[$0] == 0x0A && bytes[$0 + 1] == 0x0A }) else { return nil }
            let lines = bytes[..<end].split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) }
            files = []
            guard lines.first == String(fingerprint), let fonts = FontSet(archive: bytes.span.extracting((end + 2)...)) else { return nil }
            for l in lines.dropFirst() {
                let parts = l.split(separator: "\t", omittingEmptySubsequences: false)
                guard parts.count == 5, let n = Int(parts[0]), let m = Int64(parts[1]), let s = Int64(parts[2]) else { return nil }
                files.append(File(path: String(parts[3]), shownAs: parts[4].isEmpty ? nil : String(parts[4]), stamp: SystemFonts.Stamp(modified: m, size: s)))
                counts.append(n)
            }
            guard counts.reduce(0, +) == fonts.count else { return nil }
            self.fonts = fonts
        }
        func data(_ fingerprint: UInt64) -> Data {
            var out = Array("\(fingerprint)\n".utf8)
            for (f, n) in zip(files, counts) { out += "\(n)\t\(f.stamp.modified)\t\(f.stamp.size)\t\(f.path)\t\(f.shownAs ?? "")\n".utf8 }
            return Data(out + [0x0A] + fonts.archive)
        }
    }
}

/// Rule files on this computer's disk.
private struct DiskFiles: RuleFiles {
    let variables: [String: String]
    /// Everything is below this folder, for setting up another computer.
    private var root: String { variables["FONTCONFIG_SYSROOT"] ?? "" }

    func text(of path: String) -> String? { FileManager.default.contents(atPath: root + path).map { String(decoding: $0, as: UTF8.self) } }
    func names(in folder: String) -> [String]? { try? FileManager.default.contentsOfDirectory(atPath: root + folder) }
    func variable(_ name: String) -> String? { variables[name] ?? (name == "HOME" ? NSHomeDirectory() : nil) }
    var currentFolder: String { FileManager.default.currentDirectoryPath }
    var ruleFolders: [String] { ["/etc/fonts", "/usr/local/etc/fonts", "/opt/homebrew/etc/fonts"] }
}
