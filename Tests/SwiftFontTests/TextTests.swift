// Tests of fonts, lines and frames, next to Core Text where that is on the machine.

import Foundation
import Testing
import FontCore
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontText
#if canImport(CoreText)
import CoreText
#endif

@Suite struct TextTests {
#if canImport(CoreText)
    static let names = ["Helvetica", "Times-Roman", "Georgia", "Menlo-Regular", "AvenirNext-Regular", "HiraginoSans-W3", "GeezaPro", "ArialMT", "Palatino-Roman", "HelveticaNeue"]
    static let texts = ["The quick brown fox jumps over the lazy dog.", "Office AVATAR, efficient flow", "a\u{301}bc e\u{308}\u{301} fi", "日本語の文章、テスト。", "العربية نص للاختبار", "abc עברית def", "עברית abc 123 עוד", "עברית"+" ab", "ab "+"עברית", "one two  ", " x"]

    static func near(_ a: Float, _ b: CGFloat, _ slack: Float = 0.02) -> Bool { abs(a - Float(b)) <= slack }

    @Test(arguments: names) func metrics(_ name: String) throws {
        let ours = try #require(Font(name, size: 17, in: .system)), theirs = CTFontCreateWithName(name as CFString, 17, nil)
        try #require(CTFontCopyPostScriptName(theirs) as String == name)
        #expect(ours.postScriptName == name)
        #expect(ours.familyName == CTFontCopyFamilyName(theirs) as String)
        #expect(ours.fullName == CTFontCopyFullName(theirs) as String)
        #expect(ours.unitsPerEm == Int(CTFontGetUnitsPerEm(theirs)))
        #expect(ours.glyphCount == CTFontGetGlyphCount(theirs))
        #expect(Self.near(ours.ascent, CTFontGetAscent(theirs)), "ascent \(ours.ascent) \(CTFontGetAscent(theirs))")
        #expect(Self.near(ours.descent, CTFontGetDescent(theirs)), "descent \(ours.descent) \(CTFontGetDescent(theirs))")
        #expect(Self.near(ours.leading, CTFontGetLeading(theirs)), "leading \(ours.leading) \(CTFontGetLeading(theirs))")
        #expect(Self.near(ours.capHeight, CTFontGetCapHeight(theirs)), "cap \(ours.capHeight) \(CTFontGetCapHeight(theirs))")
        #expect(Self.near(ours.xHeight, CTFontGetXHeight(theirs)), "x \(ours.xHeight) \(CTFontGetXHeight(theirs))")
        #expect(Self.near(ours.underlinePosition, CTFontGetUnderlinePosition(theirs)), "ul \(ours.underlinePosition) \(CTFontGetUnderlinePosition(theirs))")
        #expect(Self.near(ours.underlineThickness, CTFontGetUnderlineThickness(theirs)), "ut \(ours.underlineThickness) \(CTFontGetUnderlineThickness(theirs))")
        #expect(Self.near(ours.slantAngle, CTFontGetSlantAngle(theirs)))
        let a = ours.boundingBox, b = CTFontGetBoundingBox(theirs)
        #expect(Self.near(a.minX, b.minX) && Self.near(a.maxY, b.maxY), "\(a) \(b)")
        for g in [1, 20, 40] as [CGGlyph] {
            var g = g, r = CGRect.zero, adv = CGSize.zero, t = CGSize.zero
            CTFontGetBoundingRectsForGlyphs(theirs, .horizontal, &g, &r, 1); CTFontGetAdvancesForGlyphs(theirs, .horizontal, &g, &adv, 1); CTFontGetVerticalTranslationsForGlyphs(theirs, &g, &t, 1)
            let id = GlyphID(rawValue: UInt32(g)), box = ours.bounds(of: [id])[0]
            #expect(Self.near(ours.advances(of: [id])[0], adv.width))
            #expect(r.isEmpty || Self.near(box.minX, r.minX) && Self.near(box.maxX, r.maxX) && Self.near(box.minY, r.minY) && Self.near(box.maxY, r.maxY), "\(g) \(box) \(r)")
            // Fonts that say nothing about vertical text are centred by their ink here, and by one height for all glyphs there.
            let o = ours.verticalTranslations(of: [id])[0]
            if ours.table(FontCore.Tag.vmtx) != nil { #expect(Self.near(o.x, t.width) && Self.near(o.y, t.height), "vertical \(g) \(o) \(t)") }
            if name != "HiraginoSans-W3", let n = CTFontCopyNameForGlyph(theirs, g) as String? { #expect(ours.name(of: id) == n, "name \(ours.name(of: id)) \(n)") }
        }
    }

    static func lines(_ s: String, _ name: String) -> (FontText.Line, CTLine)? {
        guard let f = Font(name, size: 20, in: .system) else { return nil }
        let line = Line(AttributedText(s, TextAttributes(f)))
        let their = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(name as CFString, 20, nil)]))
        return (line, their)
    }
    /// Byte offsets of the starts of all UTF-16 units.
    static func bytes(_ s: String) -> [Int] {
        var out: [Int] = [], at = 0
        for c in s.unicodeScalars { for _ in 0..<c.utf16.count { out.append(at) }; at += c.utf8.count }
        return out + [at]
    }

    @Test(arguments: names) func lines(_ name: String) throws {
        for s in Self.texts {
            if name == "Georgia", s.unicodeScalars.contains("\u{308}") { continue } // Core Text gives the acute a width of its own there.
            let (line, their) = try #require(Self.lines(s, name))
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            let w = CTLineGetTypographicBounds(their, &a, &d, &l), map = Self.bytes(s)
            // Fallback fonts are our own choice, so heights only count where there are none.
            let usesOne = (CTLineGetGlyphRuns(their) as! [CTRun]).allSatisfy { CTFontCopyPostScriptName((CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName as String] as! CTFont) as String == name }
            guard usesOne else { continue }
            #expect(Self.near(line.bounds.width, w, 0.05), "\(s) width \(line.bounds.width) \(w)")
            #expect(Self.near(line.bounds.ascent, a) && Self.near(line.bounds.descent, d) && Self.near(line.bounds.leading, l), "\(s) \(line.bounds) \(a) \(d) \(l)")
            #expect(Self.near(line.trailingWhitespaceWidth, CTLineGetTrailingWhitespaceWidth(their), 0.05))
            #expect(line.glyphCount == CTLineGetGlyphCount(their), "\(s) glyphs \(line.glyphCount) \(CTLineGetGlyphCount(their))")
            for i in 0...s.utf16.count {
                var second: CGFloat = 0
                let x = CTLineGetOffsetForStringIndex(their, i, &second), o = line.offsets(at: map[i])
                #expect(Self.near(min(o.beforeNext, o.afterPrevious), x, 0.05) && Self.near(max(o.beforeNext, o.afterPrevious), second, 0.05), "\(s) offset \(i) \(o) \(x) \(second)")
            }
            for k in 0..<20 {
                let x = Float(w) * (Float(k) + 0.37) / 20
                #expect(line.index(at: x) == map[CTLineGetStringIndexForPosition(their, CGPoint(x: Double(x), y: 0))], "\(s) index \(x) \(line.index(at: x)) \(CTLineGetStringIndexForPosition(their, CGPoint(x: Double(x), y: 0)))")
            }
        }
    }

    static let prose = "The art of setting type is older than printing itself.\nA second paragraph follows here, with enough words to fill several lines of a narrow column, and one veryveryverylongwordthatcannotfitanywhere at all.\n\nLast."

    @Test(arguments: ["Helvetica", "Times-Roman", "Georgia", "AvenirNext-Regular", "Menlo-Regular"]) func frames(_ name: String) throws {
        let f = try #require(Font(name, size: 13, in: .system)), text = AttributedText(Self.prose, TextAttributes(f)), map = Self.bytes(Self.prose)
        let their = CTFramesetterCreateWithAttributedString(NSAttributedString(string: Self.prose, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(name as CFString, 13, nil)]))
        var ours = Framesetter(text), options = FrameOptions()
        options.lineHeight = .coreText
        for (w, h) in [(120, 400), (200, 90), (333, 1000), (80, 200)] as [(Float, Float)] {
            let frame = ours.frame(in: Path(Rect2D(minX: 0, minY: 0, maxX: w, maxY: h)), options: options)
            let t = CTFramesetterCreateFrame(their, CFRange(), CGPath(rect: CGRect(x: 0, y: 0, width: Double(w), height: Double(h)), transform: nil), nil)
            let lines = CTFrameGetLines(t) as! [CTLine]
            var at = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(t, CFRange(), &at)
            #expect(lines.count == frame.lines.count, "\(w)×\(h)")
            for i in 0..<min(lines.count, frame.lines.count) {
                let r = CTLineGetStringRange(lines[i])
                #expect(frame.lines[i].range == map[r.location]..<map[r.location + r.length], "\(w)×\(h) line \(i)")
                #expect(Self.near(frame.origins[i].x, at[i].x, 0.05) && Self.near(h - frame.origins[i].y, at[i].y, 0.05), "\(w)×\(h) line \(i) \(frame.origins[i]) \(at[i])")
            }
            var fit = CFRange()
            let size = CTFramesetterSuggestFrameSizeWithConstraints(their, CFRange(), nil, CGSize(width: Double(w), height: Double(h)), &fit), mine = ours.suggestedSize(width: w, height: h, options: options)
            #expect(Self.near(mine.width, size.width, 0.05) && Self.near(mine.height, size.height, 0.05) && mine.fits.upperBound == map[fit.length], "\(w)×\(h) size \(mine) \(size) \(fit)")
        }
    }
#endif
}
