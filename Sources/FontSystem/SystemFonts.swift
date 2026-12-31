// FontSystem/SystemFonts.swift
// The fonts installed on this computer, found by looking through the font folders.

import Foundation
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontText
import FontUnicode
import Synchronization

/// Installed fonts. Looking them all up reads only a few tables of each, a font's file once it is used.
public final class SystemFonts: Sendable {
    public static let shared = SystemFonts()

    /// `directory` is negative once the font is gone.
    private struct Source { var path: String; var face: Int; var directory: Int }
    /// What tells whether a file is still the same.
    struct Stamp: Equatable { var modified: Int64; var size: Int64 }
    private struct Found { var face: Int; var directory: Int; var description: FontDescription }
    private struct File { var stamp: Stamp; var fonts: [Int] }
    private struct State {
        var library = FontLibrary()
        /// How often the library has changed.
        var changes = 0
        var sources: [Source] = []
        var files: [String: File] = [:]
        var fonts: [LoadedKey: TextFont] = [:]
        var coverage: [Int: CharacterCoverage] = [:]
        var faces: [Int: ShapingFace] = [:]
    }
    private struct LoadedKey: Hashable { var index: Int; var axes: [Float]; var bold: Float; var slant: Float }

    private let folders: [String], cacheFile: String?
    private let state = Mutex(State())
    /// Only one search at a time.
    private let searching = Mutex(())
    /// Held while a font is read.
    private let loading = Mutex(())

    /// What is installed. Numbers of fonts stay the same for as long as this object lives.
    public var library: FontLibrary { state.withLock { $0.library } }

    public convenience init() { self.init(folders: Self.folders) }

    /// With a `cacheFile`, what is found is remembered there, and only new and changed files are opened the next time.
    public init(folders: [String], cacheFile: String? = nil) {
        self.folders = folders; self.cacheFile = cacheFile
        let known = cacheFile.flatMap { FileManager.default.contents(atPath: $0) }.map { Self.readCache(Array($0)) } ?? [:]
        search(known)
    }

    // MARK: - Finding

    /// Looks for fonts that have been installed, changed or removed since the last time. Returns whether there are any.
    @discardableResult
    public func refresh() -> Bool { search([:]) }

    /// Families to use in place of one that isn't installed, best first.
    public func substitute(_ family: String, with others: [String]) { state.withLock { $0.library.substitute(family, with: others) } }

    /// Adds a font that isn't in one of the folders, for this program only. Returns its number in the library.
    @discardableResult
    public func add(_ face: ShapingFace, path: String = "", faceIndex: Int = 0) -> Int {
        let description = FontDescription(face.font)
        return state.withLock {
            $0.changes += 1
            let i = $0.library.add(description)
            $0.sources.append(Source(path: path, face: faceIndex, directory: 0))
            $0.faces[i] = face
            $0.coverage[i] = CharacterCoverage(face)
            return i
        }
    }
    /// Takes away a font that has been added.
    public func remove(_ i: Int) {
        state.withLock { s in
            guard i < s.sources.count, s.sources[i].directory >= 0 else { return }
            s.changes += 1
            s.library.remove(i); s.sources[i].directory = -1
            s.faces[i] = nil; s.coverage[i] = nil
            for k in s.fonts.keys.filter({ $0.index == i }) { s.fonts[k] = nil }
        }
    }
    /// The file that a font is in, and which of the fonts in there it is.
    public func file(_ index: Int) -> (path: String, faceIndex: Int)? {
        state.withLock { index < $0.sources.count && $0.sources[index].directory >= 0 ? ($0.sources[index].path, $0.sources[index].face) : nil }
    }

    /// Which font of the library this is, if it has been loaded from there.
    package func index(of face: ShapingFace) -> Int? { state.withLock { $0.faces.first { $0.value === face }?.key } }

    /// Whether somebody added the font to those that came with the system: a user, an administrator or this program.
    public func isUserInstalled(_ index: Int) -> Bool {
        guard let path = file(index)?.path, let system = folders.last else { return true }
        return !path.hasPrefix(system + "/") && !path.hasPrefix("/System/")
    }

    @discardableResult
    private func search(_ known: [String: (stamp: Stamp, fonts: [Found])]) -> Bool {
        searching.withLock { _ in
            let old = state.withLock { $0.files.mapValues { $0.stamp } }
            var seen: Set<String> = [], added: [(path: String, stamp: Stamp, fonts: [Found])] = [], isNew = false
            for folder in folders {
                guard let files = FileManager.default.enumerator(atPath: folder) else { continue }
                var paths: [String] = []
                for case let file as String in files where Self.isFont(file) { paths.append(folder + "/" + file) }
                for path in paths.sorted() {
                    guard let stamp = Self.stamp(path), seen.insert(path).inserted, old[path] != stamp else { continue }
                    if let k = known[path], k.stamp == stamp { added.append((path, stamp, k.fonts)) } else { added.append((path, stamp, Self.open(path))); isNew = true }
                }
            }
            let gone = old.keys.filter { !seen.contains($0) }
            if added.isEmpty, gone.isEmpty { return false }
            state.withLock { s in
                s.changes += 1
                for path in gone + added.map(\.path) {
                    for i in s.files.removeValue(forKey: path)?.fonts ?? [] {
                        s.library.remove(i); s.sources[i].directory = -1
                        s.faces[i] = nil; s.coverage[i] = nil
                        for k in s.fonts.keys.filter({ $0.index == i }) { s.fonts[k] = nil }
                    }
                }
                for a in added {
                    var file = File(stamp: a.stamp, fonts: [])
                    for f in a.fonts { file.fonts.append(s.library.add(f.description)); s.sources.append(Source(path: a.path, face: f.face, directory: f.directory)) }
                    s.files[a.path] = file
                }
            }
            if isNew || !gone.isEmpty || known.count != seen.count { writeCache() }
            return true
        }
    }

    static func stamp(_ path: String) -> Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        // Links are followed, since their targets are what changes.
        if a[.type] as? FileAttributeType == .typeSymbolicLink {
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return target == path ? nil : stamp(target)
        }
        guard let date = a[.modificationDate] as? Date, let size = (a[.size] as? NSNumber)?.int64Value else { return nil }
        return Stamp(modified: Int64(date.timeIntervalSinceReferenceDate * 1000), size: size)
    }

    private static func open(_ path: String) -> [Found] {
        guard let file = PartialFile(path) else { return [] }
        var out: [Found] = []
        for (face, directory) in file.faces.enumerated() {
            guard let font = file.font(at: directory, tables: [.head, .name, .os2, .post, .fvar], keepsOthers: true) else { continue }
            out.append(Found(face: face, directory: directory, description: FontDescription(font)))
        }
        return out
    }

    /// Calls once now and again whenever fonts have been installed, changed or removed, after taking note of them.
    ///
    ///     for await library in SystemFonts.shared.updates { … }
    public var updates: AsyncStream<FontLibrary> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { [self] out in
            let (now, first) = state.withLock { ($0.library, $0.changes) }
            out.yield(now)
            let task = Task {
                var seen = first
                /// Whether there was anything new, whoever found it.
                func look() -> Bool {
                    refresh()
                    let (library, changes) = state.withLock { ($0.library, $0.changes) }
                    if changes == seen { return false }
                    seen = changes
                    out.yield(library)
                    return true
                }
                let watch = FolderWatch(folders)
                // Something may have been installed before the watch began.
                _ = look()
                for await _ in watch.changes {
                    // A big font shows up before all of it has been copied. Look again until nothing changes any more.
                    var pause = 0.02
                    while pause < 1, !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(pause))
                        watch.update()
                        pause = look() ? 0.02 : pause * 3
                    }
                }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
    // MARK: - Cache

    private static let cacheHead: [UInt8] = Array("SwiftFont fonts 4\n".utf8)

    private func writeCache() {
        guard let cacheFile else { return }
        let (files, sources, library) = state.withLock { ($0.files, $0.sources, $0.library) }
        var out = Self.cacheHead
        func put(_ v: Int64, _ n: Int) { for i in (0..<n).reversed() { out.append(UInt8(truncatingIfNeeded: v &>> Int64(i &* 8))) } }
        for (path, file) in files.sorted(by: { $0.key < $1.key }) where path.utf8.count < 0x10000 && file.fonts.count < 0x10000 {
            put(Int64(path.utf8.count), 2); out += path.utf8
            put(file.stamp.modified, 8); put(file.stamp.size, 8); put(Int64(file.fonts.count), 2)
            for i in file.fonts { put(Int64(sources[i].face), 4); put(Int64(sources[i].directory), 4); library.fonts[i].write(&out) }
        }
        try? FileManager.default.createDirectory(atPath: (cacheFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Either all of it gets there or nothing.
        try? Data(out).write(to: URL(fileURLWithPath: cacheFile), options: .atomic)
    }

    private static func readCache(_ bytes: [UInt8]) -> [String: (stamp: Stamp, fonts: [Found])] {
        guard bytes.starts(with: cacheHead) else { return [:] }
        let b = FontBytes(bytes.span.bytes)
        var out: [String: (stamp: Stamp, fonts: [Found])] = [:], p = cacheHead.count
        while p < b.count {
            let n = b.u16(p), start = p &+ 2, end = start &+ n
            guard end &+ 18 <= b.count else { return [:] }
            let path = String(decoding: bytes[start..<end], as: UTF8.self)
            func long(_ at: Int) -> Int64 { Int64(truncatingIfNeeded: b.u32(at) &<< 32 | b.u32(at &+ 4)) }
            let stamp = Stamp(modified: long(end), size: long(end &+ 8)), count = b.u16(end &+ 16)
            var fonts: [Found] = []
            p = end &+ 18
            for _ in 0..<count {
                let face = b.u32(p), directory = b.u32(p &+ 4)
                p &+= 8
                guard let d = FontDescription(b, at: &p) else { return [:] }
                fonts.append(Found(face: face, directory: directory, description: d))
            }
            out[path] = (stamp, fonts)
        }
        return out
    }

    /// Where the system keeps its fonts, the user's own first.
    public static var folders: [String] {
        #if os(macOS)
        // PingFang has a place of its own.
        [NSHomeDirectory() + "/Library/Fonts", "/Library/Fonts", "/System/Library/PrivateFrameworks/FontServices.framework/Resources/Reserved", "/System/Library/Fonts"]
        #elseif canImport(Darwin)
        ["/System/Library/PrivateFrameworks/FontServices.framework/CorePrivate", "/System/Library/Fonts"]
        #else
        [NSHomeDirectory() + "/.fonts", NSHomeDirectory() + "/.local/share/fonts", "/usr/local/share/fonts", "/usr/share/fonts"]
        #endif
    }

    private static func isFont(_ file: String) -> Bool {
        let name = file.lowercased()
        return name.hasSuffix(".ttf") || name.hasSuffix(".otf") || name.hasSuffix(".ttc") || name.hasSuffix(".otc") || name.hasSuffix(".dfont")
    }

    // MARK: - Loading

    /// The installed font of a family that comes closest to the wanted style. If the family isn't there, a similar one
    /// takes its place. Generic names such as `serif` and `system-ui` work too.
    public func font(_ family: String, _ query: FontQuery = FontQuery()) -> TextFont? {
        library.resolve(family: family, query).flatMap(load)
    }

    /// A small set of installed fonts that together can write all the `languages`, and the characters that none has.
    public func fonts(covering languages: [LanguageTag], _ query: FontQuery = FontQuery()) -> (fonts: [FontMatch], missing: CharacterCoverage) {
        library.fonts(covering: languages, query, preferred: ["Helvetica Neue", "Helvetica", "Noto Sans", "DejaVu Sans"], coverage: coverage)
    }
    /// The languages that a font has all characters for.
    public func languages(_ index: Int) -> [LanguageTag] { LanguageCharacters.languages(writtenWith: coverage(index)) }

    /// Fonts of the given families, backed by whatever else is installed.
    public func cascade(_ families: [String], _ query: FontQuery = FontQuery()) -> FontCascade? {
        let fonts = families.compactMap { font($0, query) }
        guard let first = fonts.first else { return nil }
        var query = query
        query.isSerif = first.hasSerifs
        // The system keeps names that start with a dot for itself.
        if first.shaping.face.font.name(6)?.utf8.first == 0x2E { query.isInterface = true }
        return FontCascade(fonts) { [self, query] in fallback(for: $0, query) }
    }

    /// An installed font that has a character, among those that `isAllowed` is true for.
    public func fallback(for request: FallbackRequest, _ query: FontQuery = FontQuery(), where isAllowed: ((Int) -> Bool)? = nil) -> TextFont? {
        // What private characters mean is up to each font, so those of the system's don't stand for what a text wants to say. Apple's logo is in all of Apple's.
        let isPrivate = request.scalars.contains { 0xE000...0xF8FE ~= $0 || $0 >= 0xF0000 }
        let match = library.fallback(for: request, query, preferred: Self.preferences(for: request, query)) { i in
            if isPrivate, !isUserInstalled(i) { return CharacterCoverage() }
            return isAllowed?(i) ?? true ? coverage(i) : CharacterCoverage()
        }
        guard let match, let font = load(match) else { return nil }
        guard request.size > 0, font.adaptsToSize else { return font }
        // Next to letters of the interface, Core Text leaves the shapes of fonts in collections as they are at large sizes: those for India, and kana in Chinese.
        let face = font.shaping.face, isFixed = query.isInterface && state.withLock { $0.sources[match.index].path.hasSuffix(".ttc") }
        return .shared(face, axes: isFixed ? match.axes.map { ($0.tag, $0.value) } : Font.axes(face, match.axes, request.size), style: match.style, pointSize: request.size)
    }

    public func load(_ match: FontMatch) -> TextFont? {
        let key = LoadedKey(index: match.index, axes: match.axes.map(\.value), bold: match.style.boldX, slant: match.style.slant)
        if let known = state.withLock({ $0.fonts[key] }) { return known }
        // One at a time: threads that lay out parts of a text come for the same fonts, and each would read a copy.
        return loading.withLock { _ in make(match, key) }
    }
    private func make(_ match: FontMatch, _ key: LoadedKey) -> TextFont? {
        if let known = state.withLock({ $0.fonts[key] }) { return known }
        let source = state.withLock { $0.sources[match.index] }
        guard source.directory >= 0 else { return nil }
        var face = state.withLock { $0.faces[match.index] }
        if face == nil {
            // Core Text leaves out what PingFang wants between its characters, unless it is for the interface: each is as wide as it is high.
            let isPingFang = source.path.hasSuffix("/PingFangUI.ttc") && !library.fonts[match.index].postScriptName.hasPrefix(".")
            face = FontFace(path: source.path, index: source.face).map { isPingFang ? ShapingFace(untracked: $0) : ShapingFace($0) }
        }
        guard let face else { return nil }
        let made = TextFont(face, axes: match.axes.map { ($0.tag, $0.value) }, style: match.style)
        return state.withLock {
            if $0.sources[match.index].directory >= 0 { $0.faces[match.index] = face; $0.fonts[key] = made }
            return made
        }
    }

    /// The characters of an installed font.
    public func coverage(_ index: Int) -> CharacterCoverage {
        if let known = state.withLock({ $0.coverage[index] }) { return known }
        return loading.withLock { _ in
            if let known = state.withLock({ $0.coverage[index] }) { return known }
            var made = CharacterCoverage()
            let source = state.withLock { $0.sources[index] }
            if source.directory >= 0, let file = PartialFile(source.path),
               let font = file.font(at: source.directory, tables: [.head, .maxp, .os2, .cmap], keepsOthers: false) {
                made = CharacterCoverage(ShapingFace(font))
            }
            let result = made
            state.withLock { $0.coverage[index] = result }
            return result
        }
    }

    /// Families that readers of a script expect to see.
    private static func preferences(for request: FallbackRequest, _ query: FontQuery) -> [String] {
        if request.prefersColor { return ["Apple Color Emoji", "Noto Color Emoji"] }
        // Wide punctuation belongs to no script, but it comes with ideographs.
        let isWide = request.script == .common && request.scalars.allSatisfy { 0x3000...0x303F ~= $0 || 0xFF00...0xFFEF ~= $0 }
        let language = request.language, script = isWide ? .han : request.script
        var all = query.isSerif ? serifs(script, language) : []
        if query.isInterface { all += interface(script, language, isLarge: request.size >= 20) }
        return all + sansSerifs(script, language)
    }
    private static func isTraditional(_ language: LanguageTag) -> Bool { language.matches("zh-Hant") || language.matches("zh-TW") || language.matches("zh-HK") || language.matches("zh-MO") }
    /// For text next to letters of the system's interface.
    private static func interface(_ script: Script, _ language: LanguageTag, isLarge: Bool) -> [String] {
        let region = language.matches("zh-HK") ? "HK" : language.matches("zh-MO") ? "MO" : isTraditional(language) ? "TC" : "SC", chinese = [".PingFangUI\(isLarge ? "Display" : "Text")\(region)-Default"]
        let japanese = [".Hiragino Kaku Gothic Interface"], korean = [".Apple SD Gothic NeoI"]
        switch script {
        case .hangul: return korean
        case .han, .bopomofo: return language.matches("ja") ? japanese + [".Hiragino Sans GB Interface"] + chinese : language.matches("ko") ? korean + chinese : chinese
        case .hiragana, .katakana: return language.matches("ja") ? japanese : language.matches("ko") ? korean : [".CJK Symbols Fallback \(region)"] + japanese
        case .arabic: return [language.matches("ur") ? ".Noto Nastaliq Urdu UI" : ".SF Arabic"]
        case .hebrew: return [".SF Hebrew"]
        case .thai: return [".ThonburiUI"]
        case .devanagari: return [".SF Devanagari"]
        case .bengali: return [".SF Bangla"]
        case .tamil: return [".SF Tamil"]
        case .telugu: return [".SF Telugu"]
        case .gujarati: return [".SF Gujarati"]
        case .gurmukhi: return [".SF Gurmukhi"]
        case .kannada: return [".SF Kannada"]
        case .malayalam: return [".SF Malayalam"]
        case .oriya: return [".SF Odia"]
        case .armenian: return [".SF Armenian"]
        case .georgian: return [".SF Georgian"]
        case .latin, .greek, .cyrillic: return ["System Font"]
        default: return []
        }
    }
    /// For text whose other letters have serifs.
    private static func serifs(_ script: Script, _ language: LanguageTag) -> [String] {
        let japanese = ["Hiragino Mincho ProN", "Noto Serif CJK JP", "Noto Serif JP"], korean = ["AppleMyungjo", "Noto Serif CJK KR", "Noto Serif KR"]
        switch script {
        case .hangul: return korean
        case .han, .bopomofo, .hiragana, .katakana:
            if language.matches("ja") { return japanese + ["Songti SC"] }
            if language.matches("ko") { return korean + ["Songti SC"] }
            return isTraditional(language) ? ["Songti TC", "Noto Serif CJK TC", "Noto Serif TC"] : ["Songti SC", "Noto Serif CJK SC", "Noto Serif SC"]
        case .arabic: return language.matches("ur") ? [] : ["Geeza Pro", "Noto Naskh Arabic"]
        case .hebrew: return ["Times New Roman", "Noto Serif Hebrew"]
        case .thai: return ["Thonburi", "Noto Serif Thai"]
        case .devanagari: return ["ITF Devanagari", "Noto Serif Devanagari"]
        case .bengali: return ["Noto Serif Bengali"]
        case .telugu: return ["Noto Serif Telugu"]
        case .gujarati: return ["Noto Serif Gujarati"]
        case .tamil: return ["Noto Serif Tamil"]
        case .armenian, .georgian, .ethiopic: return ["Noto Serif Armenian", "Noto Serif Georgian", "Noto Serif Ethiopic"]
        case .khmer: return ["Noto Serif Khmer"]
        case .lao: return ["Noto Serif Lao"]
        case .myanmar: return ["Noto Serif Myanmar"]
        case .latin, .greek, .cyrillic: return ["Times New Roman", "DejaVu Serif", "Noto Serif"]
        default: return []
        }
    }
    private static func sansSerifs(_ script: Script, _ language: LanguageTag) -> [String] {
        let chinese = ["PingFang SC", "Hiragino Sans GB", "Heiti SC", "Noto Sans CJK SC", "Noto Sans SC", "Songti SC"]
        let japanese = ["Hiragino Sans", "Hiragino Kaku Gothic ProN", "Noto Sans CJK JP", "Noto Sans JP"]
        let korean = ["Apple SD Gothic Neo", "Noto Sans CJK KR", "Noto Sans KR"]
        switch script {
        case .hiragana, .katakana: return language.matches("ko") ? korean + japanese : japanese
        case .hangul: return korean
        case .han, .bopomofo:
            if language.matches("ja") { return japanese + ["Hiragino Sans GB"] + chinese }
            if language.matches("ko") { return korean + chinese }
            if isTraditional(language) { return [language.matches("zh-HK") ? "PingFang HK" : language.matches("zh-MO") ? "PingFang MO" : "PingFang TC", "PingFang TC", "Heiti TC", "Noto Sans CJK TC", "Noto Sans TC"] + chinese }
            return chinese
        case .arabic:
            return language.matches("ur") ? ["Noto Nastaliq Urdu", "Geeza Pro"] : ["Geeza Pro", "Noto Sans Arabic"]
        case .hebrew: return ["Lucida Grande", "Arial Hebrew", "Noto Sans Hebrew"]
        case .thai: return ["Thonburi", "Noto Sans Thai"]
        case .devanagari: return ["Kohinoor Devanagari", "Noto Sans Devanagari"]
        case .bengali: return ["Kohinoor Bangla", "Noto Sans Bengali"]
        case .telugu: return ["Kohinoor Telugu", "Noto Sans Telugu"]
        case .gujarati: return ["Kohinoor Gujarati", "Noto Sans Gujarati"]
        case .tamil: return ["Tamil Sangam MN", "Noto Sans Tamil"]
        case .armenian, .georgian, .ethiopic: return ["Mshtakan", "Kefa", "Noto Sans Armenian", "Noto Sans Georgian", "Noto Sans Ethiopic"]
        case .khmer: return ["Khmer Sangam MN", "Noto Sans Khmer"]
        case .lao: return ["Lao Sangam MN", "Noto Sans Lao"]
        case .myanmar: return ["Myanmar Sangam MN", "Noto Sans Myanmar"]
        case .latin, .greek, .cyrillic: return ["Helvetica Neue", "Helvetica", "DejaVu Sans", "Noto Sans"]
        case .common, .inherited, .unknown: return ["Apple Symbols", "STIX Two Math", "Noto Sans Symbols", "Noto Sans Symbols 2"]
        default: return ["Noto Sans"]
        }
    }
}

extension LanguageTag {
    /// Whether this is the language `other`, perhaps said more precisely.
    fileprivate func matches(_ other: String) -> Bool { isOrRefines(LanguageTag(other)) }
}

/// Reads parts of a font file without loading all of it.
final class PartialFile {
    private let handle: FileHandle
    /// Offsets of the table directories.
    private(set) var faces: [Int] = []
    /// What table offsets count from, by directory; not zero in resource forks.
    private var origins: [Int: Int] = [:]

    init?(_ path: String) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        self.handle = handle
        let start = read(0, 12)
        guard start.count == 12 else { return nil }
        let b = start.span
        switch FontBytes(b.bytes).u32(0) {
        case 0x7474_6366: // ttcf
            let count = min(FontBytes(b.bytes).u32(8), 4096), list = read(12, count &* 4)
            for i in 0..<list.count / 4 { faces.append(FontBytes(list.span.bytes).u32(i &* 4)) }
        case 0x0001_0000, 0x4F54_544F, 0x7472_7565: faces = [0]
        case 0x100:
            // A resource fork; these are small and few.
            guard let all = try? handle.seekToEnd() else { return nil }
            for range in ResourceFork.fonts(in: read(0, Int(all)).span) { faces.append(range.lowerBound); origins[range.lowerBound] = range.lowerBound }
        default: return nil
        }
    }
    deinit { try? handle.close() }

    private func read(_ offset: Int, _ count: Int) -> [UInt8] {
        guard offset >= 0, count > 0, (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let data = try? handle.read(upToCount: count) else { return [] }
        return Array(data)
    }

    /// A font made of some of the tables. `keepsOthers` lists the rest too, but empty, so that one can see they exist.
    /// An `sbix` table without its pictures, which take up most of the file.
    private func pictureSizes(_ at: Int) -> [UInt8] {
        let head = read(at, 8)
        guard head.count == 8 else { return [] }
        let n = min(FontBytes(head.span.bytes).u32(4), 256), offsets = read(at &+ 8, n &* 4), b = FontBytes(offsets.span.bytes)
        var out = head
        for i in 0..<n { let v = 8 &+ n &* 4 &+ i &* 4; out += [0, 0, UInt8(v &>> 8), UInt8(v & 0xFF)] }
        for i in 0..<n { out += read(at &+ b.u32(i &* 4), 4) }
        return out
    }

    /// Of the tables in `starts`, only the first few kilobytes are read.
    func font(at directory: Int, tables wanted: [FontCore.Tag], starts: [FontCore.Tag] = [], keepsOthers: Bool) -> FontFace? {
        let header = read(directory, 12)
        guard header.count == 12 else { return nil }
        let n = FontBytes(header.span.bytes).u16(4), records = read(directory &+ 12, n &* 16), origin = origins[directory] ?? 0
        var kept: [(record: [UInt8], data: [UInt8])] = []
        for i in 0..<records.count / 16 {
            let r = Array(records[i &* 16..<i &* 16 &+ 16]), b = FontBytes(r.span.bytes)
            let isStart = starts.contains { Int($0.rawValue) == b.u32(0) }, isWanted = isStart || wanted.contains { Int($0.rawValue) == b.u32(0) }
            if !isWanted, !keepsOthers { continue }
            let length = isStart ? min(b.u32(12), 1 << 14) : b.u32(12)
            let isPictures = isWanted && b.u32(0) == Int(FontCore.Tag.sbix.rawValue), at = b.u32(8) &+ origin
            kept.append((Array(r[0..<8]), isPictures ? pictureSizes(at) : isWanted && length < 1 &<< 26 ? read(at, length) : []))
        }
        var out = Array(header[0..<4]) + [UInt8(kept.count &>> 8), UInt8(kept.count & 0xFF), 0, 0, 0, 0, 0, 0]
        var at = 12 &+ kept.count &* 16
        func put(_ v: Int) { for s in [24, 16, 8, 0] { out.append(UInt8(truncatingIfNeeded: v &>> s)) } }
        for k in kept { out += k.record; put(at); put(k.data.count); at &+= k.data.count }
        for k in kept { out += k.data }
        return try? FontFace(data: out)
    }
}
