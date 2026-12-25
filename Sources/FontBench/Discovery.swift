// How long it takes to find installed fonts, and fonts for languages.

import Foundation
import FontLayout
import FontShaper
import FontSystem

func timeDiscovery() {
    func time(_ what: String, _ body: () -> Void) {
        let start = ContinuousClock.now
        body()
        print("\(what): \(((ContinuousClock.now - start) / .milliseconds(1)).formatted(.number.precision(.fractionLength(2)))) ms")
    }
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftFontBench-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: cache) }
    var fonts = SystemFonts(folders: [])
    time("first search") { fonts = SystemFonts(folders: SystemFonts.folders, cacheFile: cache) }
    time("search with cache") { fonts = SystemFonts(folders: SystemFonts.folders, cacheFile: cache) }
    time("refresh") { fonts.refresh() }
    print("\(fonts.library.fonts.count) fonts, cache of \((try? Data(contentsOf: URL(fileURLWithPath: cache)).count) ?? 0) bytes")
    let languages = ["en", "ru", "el", "ja", "ko", "zh-TW", "hi", "ta", "th", "ar", "he", "am"].map { LanguageTag($0) }
    time("fonts for 12 languages, first") { _ = fonts.fonts(covering: languages) }
    time("fonts for 12 languages, again") { _ = fonts.fonts(covering: languages) }
    let found = fonts.fonts(covering: languages)
    print(found.fonts.map { fonts.library.fonts[$0.index].family }.joined(separator: ", "), "missing", found.missing.count)
    let all = fonts.fonts(covering: LanguageCharacters.languages)
    print("all \(LanguageCharacters.languages.count) languages: \(all.fonts.count) fonts, \(all.missing.count) characters missing")
}
