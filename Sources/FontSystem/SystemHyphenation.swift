// FontSystem/SystemHyphenation.swift

#if canImport(CoreFoundation)
import CoreFoundation
import FontLayout
import FontShaper

extension Hyphenator {
    /// Divides words as the system does. `nil` if it can't for this language.
    public static func system(for language: LanguageTag) -> Hyphenator? {
        let name = language.string as CFString
        guard CFStringIsHyphenationAvailableForLocale(CFLocaleCreate(nil, CFLocaleIdentifier(rawValue: name))) else { return nil }
        return Hyphenator(language, leastBefore: 1, leastAfter: 1) { word in
            let locale = CFLocaleCreate(nil, CFLocaleIdentifier(rawValue: language.string as CFString))
            // All letters of words are in the basic plane, but if one isn't, the places aren't counted right.
            guard word.allSatisfy({ $0 < 0x10000 }) else { return [] }
            let text = String(String.UnicodeScalarView(word.compactMap { Unicode.Scalar($0) })) as CFString, all = CFRange(location: 0, length: word.count)
            var places: [Int] = [], at = word.count
            while true {
                at = CFStringGetHyphenationLocationBeforeIndex(text, at, all, 0, locale, nil)
                if at <= 0 { break }
                places.append(at)
            }
            return places.reversed()
        }
    }
}
#endif
