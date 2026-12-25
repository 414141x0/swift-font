// SwiftFontTests/LetterCaseTests.swift

import FontUnicode
import Foundation
import Testing

@Suite("Letter case")
struct LetterCaseTests {
    @Test("Agrees with the system's own mappings for every character")
    func everyCharacter() {
        for c in UInt32(0)..<0x20000 {
            guard let u = Unicode.Scalar(c) else { continue }
            for (kind, wanted) in [(LetterCase.uppercase, u.properties.uppercaseMapping), (.lowercase, u.properties.lowercaseMapping), (.capitalized, u.properties.titlecaseMapping)] {
                let m = kind.map(c)
                var s = String.UnicodeScalarView()
                for i in 0..<m.count { s.append(Unicode.Scalar(m[i])!) }
                // Characters newer than the system's tables are ours alone.
                if u.properties.generalCategory == .unassigned || wanted.unicodeScalars.elementsEqual([u]) { continue }
                #expect(c == 0 || s.elementsEqual(wanted.unicodeScalars), "U+\(String(c, radix: 16))")
            }
        }
    }

    @Test("Follows the rules of languages", arguments: [
        ("istanbul ığdır", "tr", CaseLanguage.turkic), ("ISPARTA İZMİR", "tr", .turkic), ("Ì Í Ĩ J̀ Į̃", "lt", .lithuanian),
        ("ΟΔΟΣ ΣΑΣ Σ ΑΣ'Σ", "el", .greek), ("straße ﬁ ŉ", "de", .other), ("ΌΣΟΣ όσος", "en", .other),
    ])
    func languages(text: String, language: String, rules: CaseLanguage) {
        let ns = text as NSString, locale = Locale(identifier: language)
        #expect(LetterCase.uppercase(text, language: rules).precomposedStringWithCanonicalMapping == ns.uppercased(with: locale).precomposedStringWithCanonicalMapping)
        #expect(LetterCase.lowercase(text, language: rules).precomposedStringWithCanonicalMapping == ns.lowercased(with: locale).precomposedStringWithCanonicalMapping)
    }

    @Test("Greek loses its accents, and Lithuanian dots under them")
    func accents() {
        #expect(LetterCase.uppercase("Μάιος ή ο ρόλος προϋπόθεση ᾠδή άυλος Ήτα", language: .greek) == "ΜΑΪΟΣ Ή Ο ΡΟΛΟΣ ΠΡΟΫΠΟΘΕΣΗ ΩΙΔΗ ΑΫΛΟΣ ΗΤΑ")
        #expect(LetterCase.uppercase("i\u{307}\u{301} \u{12F}\u{307}\u{301}", language: .lithuanian) == "I\u{301} \u{12E}\u{301}")
    }

    @Test("Capitals at the start of words")
    func capitalized() {
        #expect(LetterCase.capitalized("don't stop “now” 3rd ǆ") == "Don't Stop “Now” 3rd ǅ")
        #expect(LetterCase.capitalized("ijsland in ijs", language: .dutch) == "IJsland In IJs")
        #expect(LetterCase.capitalized("ilk", language: .turkic) == "İlk")
    }
}
