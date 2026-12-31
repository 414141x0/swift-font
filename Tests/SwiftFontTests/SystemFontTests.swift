// Finding installed fonts. Only macOS comes with a known set.

#if os(macOS)
import Foundation
import Testing
import FontCore
import FontLayout
import FontParser
import FontRules
import FontShaper
import FontSubsetter
import FontSystem
import FontUnicode

@Suite("System fonts")
struct SystemFontTests {
    @Test("Families and styles")
    func matching() throws {
        let library = SystemFonts.shared.library
        #expect(library.fonts.count > 100)
        let regular = try #require(library.match(family: "helvetica neue"))
        let bold = try #require(library.match(family: "Helvetica Neue", FontQuery(weight: 700)))
        let italic = try #require(library.match(family: "Helvetica Neue", FontQuery(isItalic: true)))
        #expect(library.fonts[regular.index].postScriptName == "HelveticaNeue")
        #expect(library.fonts[bold.index].postScriptName == "HelveticaNeue-Bold")
        #expect(library.fonts[italic.index].postScriptName == "HelveticaNeue-Italic")
        // Its Urdu name comes first in the file, and only the Mac record is in English.
        let geeza = try #require(library.match(family: "Geeza Pro"))
        #expect(library.fonts[geeza.index].family == "Geeza Pro")
        #expect(library.match(family: "No Such Family") == nil)
    }

    @Test("Every script finds a font", arguments: [
        "日本語のテキスト", "中文字符", "한국어", "עברית", "العربية", "हिन्दी", "বাংলা", "ไทย", "Ελληνικά", "Кириллица", "தமிழ்", "తెలుగు", "ខ្មែរ",
        "မြန်မာ", "አማርኛ", "Հայերեն", "ქართული", "∑∫√", "→⌘", "👩‍👩‍👧 🇮🇳 👍🏽 ❤️",
    ])
    func fallback(text: String) throws {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        let layout = TextLayout(StyledText(text, TextStyle(cascade)))
        layout.forEachGlyph { #expect($0.glyph.rawValue != 0, "“\(text)” in \($0.font.shaping.face.font.tables.count) tables") }
    }

    @Test("Emoji are drawn in colour, and sequences as one")
    func emoji() throws {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        var glyphs: [PlacedGlyph] = []
        TextLayout(StyledText("👩‍👩‍👧🇮🇳👍🏽❤️", TextStyle(cascade))).forEachGlyph { glyphs.append($0) }
        #expect(glyphs.allSatisfy { $0.font.hasColor })
        #expect(glyphs.count == 4)
    }

    @Test("Han characters follow the language")
    func language() throws {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        func font(_ language: String) -> TextFont? {
            var f: TextFont?
            TextLayout(StyledText("骨", TextStyle(cascade, language: LanguageTag(language)))).forEachGlyph { f = $0.font }
            return f
        }
        #expect(font("ja") !== font("ko") && font("ja") != nil)
    }

    /// The table of names says what a look at every font would say, also after some are gone.
    @Test func namesOfFonts() throws {
        var library = SystemFonts.shared.library
        func same(_ a: String, _ b: String) -> Bool { FamilyName(a) == FamilyName(b) }
        func search(_ name: String) -> Int? { library.fonts.firstIndex { $0.isDrawable && (same($0.postScriptName, name) || same($0.fullName, name)) } }
        for f in library.fonts.prefix(300) where !f.postScriptName.isEmpty && !f.fullName.isEmpty {
            #expect(library.named(f.postScriptName)?.index == search(f.postScriptName))
            // The name of a family alone means its regular, which `match` finds. A font with instances needn't be that by itself.
            let isFamily = !f.instances.isEmpty && same(f.fullName, f.family)
            #expect(library.named(f.fullName.uppercased())?.index == (isFamily ? nil : search(f.fullName)), "\(f.fullName)")
            if isFamily { let m = library.match(family: f.fullName); #expect(m.map { library.fonts[$0.index].family } == f.family, "\(f.fullName)") }
        }
        #expect(library.named("No Such Font")?.index == nil && library.named("")?.index == nil)
        // The same font twice: the first counts until it is gone.
        let first = try #require(library.named("Helvetica")?.index), second = library.add(library.fonts[first])
        #expect(library.named("helvetica")?.index == first)
        library.remove(first)
        #expect(library.named("Helvetica")?.index == second && search("Helvetica") == second)
        library.remove(second)
        #expect(library.named("Helvetica")?.index == nil)
        #expect(library.named("Georgia")?.index == search("Georgia"))
    }

    @Test("Families that aren't there are replaced")
    func substitutes() throws {
        var library = SystemFonts.shared.library
        func family(_ name: String) -> String? { library.resolve(family: name).map { library.fonts[$0.index].family } }
        #expect(family("Liberation Sans") == "Arial")
        #expect(family("Tinos") == "Times New Roman")
        #expect(family("sans-serif") == "Helvetica")
        #expect(family("MONOSPACE") == "Menlo")
        #expect(family("No Such Family") == nil)
        library.substitute("No Such Family", with: ["Not This Either", "Georgia"])
        #expect(family("No Such Family") == "Georgia")
    }

    @Test("Few fonts cover many languages")
    func languages() throws {
        let fonts = SystemFonts.shared
        let one = fonts.fonts(covering: ["en", "fr", "de", "pl", "tr"].map { LanguageTag($0) })
        #expect(one.fonts.count == 1 && one.missing.isEmpty)
        let many = fonts.fonts(covering: ["en", "ru", "el", "ja", "ko", "zh-TW", "hi", "ta", "th", "ar", "he", "am"].map { LanguageTag($0) })
        #expect(many.missing.isEmpty)
        #expect(many.fonts.count <= 11)
        let hiragino = try #require(fonts.library.match(family: "Hiragino Sans"))
        #expect(fonts.languages(hiragino.index).contains(LanguageTag("ja")))
        #expect(!fonts.languages(hiragino.index).contains(LanguageTag("ta")))
        #expect(LanguageCharacters(LanguageTag("sr-Latn-RS"))?.characters.contains(0x10D) == true)
        #expect(LanguageCharacters(LanguageTag("zh-TW"))?.characters == LanguageCharacters(LanguageTag("zh-Hant"))?.characters)
        #expect(LanguageCharacters(LanguageTag("xx")) == nil)
    }

    @Test("Newly installed fonts are noticed, and remembered")
    func installing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftFontTests-\(UUID().uuidString)"), folder = root.appendingPathComponent("fonts")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache").path
        let roboto = try Samples.url("Fonts/Roboto-Regular.ttf")
        let fonts = SystemFonts(folders: [folder.path], cacheFile: cache)
        #expect(fonts.library.fonts.isEmpty && !fonts.refresh())
        var updates = fonts.updates.makeAsyncIterator()
        _ = await updates.next()
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.copyItem(at: roboto, to: folder.appendingPathComponent("Roboto.ttf"))
        #expect(await updates.next()?.contains(family: "Roboto") == true)
        #expect(fonts.font("Roboto") != nil && !fonts.refresh())
        // The same again, out of the cache.
        let again = SystemFonts(folders: [folder.path], cacheFile: cache)
        #expect(again.library.fonts.first?.postScriptName == "Roboto-Regular" && again.font("roboto") != nil)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("Roboto.ttf"))
        #expect(fonts.refresh() && fonts.font("Roboto") == nil && fonts.library.match(family: "Roboto") == nil)
        // A broken cache is no worse than none.
        try Data("SwiftFont fonts 2\n\u{1}garbage".utf8).write(to: URL(fileURLWithPath: cache))
        #expect(SystemFonts(folders: [folder.path], cacheFile: cache).library.fonts.isEmpty)
    }

    @Test("Folders that show up while the watch begins are not missed", .timeLimit(.minutes(1)))
    func watchingFromTheStart() async throws {
        for i in 0..<60 {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftFontTests-\(UUID().uuidString)"), folder = root.appendingPathComponent("a/fonts")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let made = Task.detached {
                try await Task.sleep(for: .microseconds(i * 10))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let watch = FolderWatch([folder.path])
            try await made.value
            // Whether or not it was there in time, the watch ends up on the folder itself.
            var changes = watch.changes.makeAsyncIterator()
            while !watch.isWatching(folder.path) { _ = await changes.next(); watch.update() }
        }
    }

    @Test("Folders are watched, also new ones, and fonts that arrive bit by bit", .timeLimit(.minutes(1)))
    func watching() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftFontTests-\(UUID().uuidString)"), folder = root.appendingPathComponent("a/fonts")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let perf = try Samples.url("Fonts")
        let fonts = SystemFonts(folders: [folder.path])
        var updates = fonts.updates.makeAsyncIterator()
        _ = await updates.next()
        func until(_ isDone: (FontLibrary) -> Bool) async -> Bool { while let l = await updates.next() { if isDone(l) { return true } }; return false }

        // The folder itself isn't there at first.
        try await Task.sleep(for: .milliseconds(100))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(1800))
        let start = ContinuousClock.now
        try FileManager.default.copyItem(at: perf.appendingPathComponent("Roboto-Regular.ttf"), to: folder.appendingPathComponent("inner/Roboto.ttf"))
        #expect(await until { $0.contains(family: "Roboto") })
        #expect(ContinuousClock.now - start < .seconds(1))

        let amiri = try Data(contentsOf: perf.appendingPathComponent("Amiri-Regular.ttf")), target = folder.appendingPathComponent("Amiri.ttf")
        try amiri.prefix(5000).write(to: target)
        try await Task.sleep(for: .milliseconds(300))
        let file = try FileHandle(forWritingTo: target)
        try file.seekToEnd(); try file.write(contentsOf: amiri.dropFirst(5000)); try file.close()
        #expect(await until { $0.contains(family: "Amiri") })
        #expect(fonts.font("Amiri") != nil)
        try FileManager.default.removeItem(at: folder)
        #expect(await until { $0.match(family: "Amiri") == nil })
    }
}

@Suite struct FontConfigurationTests {
    /// A folder with rules of its own, so that nothing depends on how this computer is set up.
    private static func configuration(_ rules: String) throws -> (FontConfiguration, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("fonts.conf")
        try "<fontconfig><dir>/System/Library/Fonts/Supplemental</dir><cachedir>\(folder.path)/cache</cachedir>\(rules)</fontconfig>".write(to: file, atomically: true, encoding: .utf8)
        return (FontConfiguration(file: file.path, variables: ["LANG": "en_US.UTF-8"]), folder)
    }

    @Test func `rules decide which font is used`() throws {
        let (fonts, folder) = try Self.configuration("""
            <alias><family>Fancy</family><prefer><family>Georgia</family></prefer></alias>
            <match target="font"><test name="family"><string>Georgia</string></test><edit name="embolden"><bool>true</bool></edit></match>
            <selectfont><rejectfont><glob>*/Verdana*</glob></rejectfont></selectfont>
            """)
        defer { try? FileManager.default.removeItem(at: folder) }
        let found = try #require(fonts.match("Fancy:italic"))
        #expect(found.text(.family) == "Georgia" && found.text(.file)?.hasSuffix("Georgia Italic.ttf") == true && found.flag(.embolden) == true)
        #expect(fonts.list("Verdana").isEmpty && fonts.list("Arial", [.family, .style]).count == 4)
        let font = try #require(fonts.font("Fancy:italic"))
        #expect(font === fonts.font("Fancy:italic"))
        #expect(try #require(fonts.cascade("Georgia")).fonts.count == 1)
        // The second time everything comes from the cache.
        let again = FontConfiguration(file: folder.path + "/fonts.conf", variables: ["LANG": "en_US.UTF-8"])
        #expect(Array(again.fonts) == Array(fonts.fonts))
        #expect(again.add(path: "/System/Library/Fonts/Supplemental/Verdana.ttf") == 1)
        #expect(again.add(path: "/System/Library/Fonts/Menlo.ttc") > 0 && again.match("Menlo")?.text(.family) == "Menlo")
        again.removeAdded()
        #expect(again.match("Menlo")?.text(.family) != "Menlo")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Library/Fonts/Apple Color Emoji.ttc")))
    func `pictures of emoji stay on the disk`() throws {
        let path = "/System/Library/Fonts/Apple Color Emoji.ttc"
        let part = try #require(FontFace(path: path)), all = try FontFace(data: Array(Data(contentsOf: URL(fileURLWithPath: path))))
        #expect(part.data.count < 20 << 20 && part.outside != nil)
        #expect(part.tables.map(\.tag) == all.tables.map(\.tag))
        for t in all.tables where t.tag != .sbix { #expect((part.range(of: t.tag).map { part.part($0) } ?? []) == Array(all.data[t.range])) }
        let a = try #require(BitmapStrikes(part)), b = try #require(BitmapStrikes(all))
        for g in stride(from: UInt32(0), to: UInt32(all.glyphCount), by: 61) {
            for ppem in [20, 64, 0] {
                let x = a.bitmap(for: g, ppem: ppem, in: part), y = b.bitmap(for: g, ppem: ppem, in: all)
                #expect(x.map { part.part($0.data) } == y.map { Array(all.data[$0.data]) } && x?.width == y?.width && x?.top == y?.top && x?.isMirrored == y?.isMirrored)
            }
        }
        #expect(try FontSubsetter.subset(part, SubsetRequest("\u{1F600}")).data == FontSubsetter.subset(all, SubsetRequest("\u{1F600}")).data)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Library/Fonts/Helvetica.ttc")))
    func `one font of a collection`() throws {
        let path = "/System/Library/Fonts/Helvetica.ttc", file = try Array(Data(contentsOf: URL(fileURLWithPath: path)))
        for i in 0..<FontFace.count(in: file.span) {
            let part = try #require(FontFace(path: path, index: i)), all = try FontFace(data: file, index: i)
            #expect(part.data.count < file.count && part.tables.map(\.tag) == all.tables.map(\.tag))
            for t in all.tables { #expect((part.range(of: t.tag).map { part.part($0) } ?? []) == Array(all.data[t.range])) }
        }
        #expect(FontFace(path: path, index: 1000) == nil)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/System/Library/Fonts/Apple Color Emoji.ttc")))
    func `spaces after emoji are those of the text`() throws {
        let cascade = try #require(SystemFonts.shared.cascade(["Helvetica"]))
        let one = TextLayout(StyledText("a \u{1F600}\u{1F600}", TextStyle(cascade, size: 20))), two = TextLayout(StyledText("a\u{1F600} \u{1F600}", TextStyle(cascade, size: 20)))
        #expect(abs(one.width - two.width) < 0.01)
    }
}
#endif
