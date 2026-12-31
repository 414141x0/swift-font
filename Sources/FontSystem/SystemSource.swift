// FontSystem/SystemSource.swift
// The installed fonts as a source for `Font` and `FontDescriptor`.

import FontCore
import FontLayout
import FontParser
import FontShaper
import FontText
import FontUnicode
import Foundation

extension SystemFonts {
    /// These fonts, for `Font(_:size:in:)` and the like.
    public var source: FontSource {
        FontSource(library: { self.library }, load: { self.load($0) }, coverage: { self.coverage($0) }, fallback: { self.fallback(for: $0, $1) })
    }

    /// The same, but other fonts than one asked for are only looked for among those that came with the system, or only among those that didn't. What fonts somebody
    /// has added can tell who they are, which is why browsers don't use them unasked.
    public func source(fallingBackToUserFonts isUserInstalled: Bool) -> FontSource {
        var source = source
        source.fallback = { self.fallback(for: $0, $1) { self.isUserInstalled($0) == isUserInstalled } }
        return source
    }
}

extension FontSource {
    /// All fonts that are installed.
    public static let system = SystemFonts.shared.source
}

extension Font {
    /// An installed font by its PostScript, full or family name.
    public init?(_ name: String, size: Float) { self.init(name, size: size, in: .system) }
    /// The installed font that comes closest to a description.
    public init?(_ descriptor: FontDescriptor, size: Float? = nil) { self.init(descriptor, size: size, in: .system) }

    /// A font from a file. `index` says which one, for files that hold several.
    public init(path: String, index: Int = 0, size: Float = 12, variation: KeyValuePairs<Tag, Float> = [:]) throws {
        if let face = FontFace(path: path, index: index) { self = Font(ShapingFace(face), size: size, variation: variation.map { FontAxisSetting(tag: $0.key, value: $0.value) }); return }
        // To find out what is wrong with it.
        try self.init(data: Array(Data(contentsOf: URL(fileURLWithPath: path))), index: index, size: size, variation: variation)
    }
}

// MARK: - For modules without Foundation

/// Files, for those who only have a path.
package enum SystemFile {
    package static func contents(of path: String) -> [UInt8]? { FileManager.default.contents(atPath: path).map { Array($0) } }
    /// All fonts of a file. What they needn't have in memory stays in the file.
    package static func fonts(in path: String) -> [Font] {
        if let n = PartialFile(path)?.faces.count { return (0..<n).compactMap { try? Font(path: path, index: $0) } }
        guard let data = contents(of: path) else { return [] }
        return (0..<min(FontFace.count(in: data.span), 1024)).compactMap { try? Font(data: data, index: $0) }
    }
    package static func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeRegular
    }
    /// Where the program has its own files.
    package static var resources: String { Bundle.main.resourcePath ?? "." }
}

/// What the user prefers, and what others in the program want to hear about.
package enum SystemUser {
    package static var languages: [LanguageTag] { Locale.preferredLanguages.map { LanguageTag($0) } }
    /// As in lists of files: numbers count as a whole. Less than 0 if `a` comes first.
    package static func compare(_ a: String, _ b: String) -> Int { a.localizedStandardCompare(b).rawValue }
    package static func notify(_ name: String) { NotificationCenter.default.post(name: Notification.Name(name), object: nil) }
}
