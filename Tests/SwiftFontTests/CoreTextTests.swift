// The functions with Core Text's names, next to Core Text itself.

#if canImport(CoreText)
import CG
import CoreGraphics
import CoreText
import FontCoreText
import FontCore
import FontText
import Foundation
import Testing

// Both sides have types of these names. Plain names are ours here.
private typealias CGFloat = Double
private typealias CGRect = CG.CGRect
private typealias CGPoint = CG.CGPoint
private typealias CGPath = CG.CGPath
private typealias CGGlyph = CG.CGGlyph
private typealias CFIndex = Int
private typealias CFRange = FontCoreText.CFRange
private typealias CFAttributedString = FontCoreText.CFAttributedString
private typealias URL = Foundation.URL
private let all = CoreFoundation.CFRange()
extension CoreGraphics.CGPath {
    /// The same path in Core Graphics.
    fileprivate static func make(_ p: CGPath) -> CoreGraphics.CGPath {
        let out = CoreGraphics.CGMutablePath()
        func at(_ p: CGPoint) -> CoreGraphics.CGPoint { .init(x: p.x, y: p.y) }
        p.applyWithBlock { e in
            let v = e.points
            switch e.type {
            case .moveToPoint: out.move(to: at(v[0]))
            case .addLineToPoint: out.addLine(to: at(v[0]))
            case .addQuadCurveToPoint: out.addQuadCurve(to: at(v[1]), control: at(v[0]))
            case .addCurveToPoint: out.addCurve(to: at(v[2]), control1: at(v[0]), control2: at(v[1]))
            case .closeSubpath: out.closeSubpath()
            }
        }
        return out
    }
}
/// Attributes with Core Graphics' paths in place of ours.
private func theirs(_ v: Any) -> Any {
    if let p = v as? CGPath { return CoreGraphics.CGPath.make(p) }
    if let d = v as? [String: Any] { return d.mapValues(theirs) }
    if let a = v as? [Any] { return a.map(theirs) }
    return v
}
private func ourFont(_ n: String, _ s: CGFloat) -> FontCoreText.CTFont { FontCoreText.CTFontCreateWithName(n, s, nil) }
private func theirFont(_ n: String, _ s: CGFloat) -> CoreText.CTFont { CoreText.CTFontCreateWithName(n as NSString, s, nil) }
private func near(_ a: some BinaryFloatingPoint, _ b: some BinaryFloatingPoint, _ slack: Double = 0.05) -> Bool { abs(Double(a) - Double(b)) <= slack }

/// The same settings for both.
private struct Setting {
    var spec: UInt32
    var value: Any
    var ours: FontCoreText.CTParagraphStyleSetting { .init(spec: FontCoreText.CTParagraphStyleSpecifier(rawValue: spec)!, value: value) }
}
private func theirStyle(_ settings: [Setting]) -> CoreText.CTParagraphStyle {
    // Core Text wants pointers to values that live long enough.
    let floats = UnsafeMutablePointer<Double>.allocate(capacity: 32), bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let arrays = UnsafeMutablePointer<CFArray>.allocate(capacity: 1)
    defer { unsafe floats.deallocate(); unsafe bytes.deallocate(); unsafe arrays.deallocate() }
    var all: [CoreText.CTParagraphStyleSetting] = unsafe []
    for (i, s) in settings.enumerated() {
        let spec = CoreText.CTParagraphStyleSpecifier(rawValue: s.spec)!
        if let v = s.value as? CGFloat { unsafe floats[i] = v; unsafe all.append(.init(spec: spec, valueSize: 8, value: floats + i)) }
        else if let v = s.value as? Int { unsafe bytes[i] = UInt8(truncatingIfNeeded: v); unsafe all.append(.init(spec: spec, valueSize: 1, value: bytes + i)) }
        else if let v = s.value as? [FontCoreText.CTTextTab] {
            unsafe arrays.initialize(to: v.map { CoreText.CTTextTabCreate(CoreText.CTTextAlignment(rawValue: FontCoreText.CTTextTabGetAlignment($0).rawValue)!, FontCoreText.CTTextTabGetLocation($0), nil) } as CFArray)
            unsafe all.append(.init(spec: spec, valueSize: 8, value: arrays))
        }
    }
    return unsafe CoreText.CTParagraphStyleCreate(all, all.count)
}
private func strings(_ s: String, _ font: String, _ size: CGFloat, _ settings: [Setting] = [], _ more: [String: Any] = [:]) -> (CFAttributedString, Foundation.NSAttributedString) {
    var a: [String: Any] = ["NSFont": ourFont(font, size)], b: [Foundation.NSAttributedString.Key: Any] = [.init("NSFont"): theirFont(font, size)]
    if !settings.isEmpty { a["NSParagraphStyle"] = FontCoreText.CTParagraphStyleCreate(settings.map(\.ours)); b[.init("NSParagraphStyle")] = theirStyle(settings) }
    for (k, v) in more { a[k] = v; b[.init(k)] = v }
    return (CFAttributedString(string: s, attributes: a), Foundation.NSAttributedString(string: s, attributes: b))
}
private let prose = "The art of setting type is older than printing itself, and it has rules.\nA second paragraph follows here, with enough words to fill several lines of a narrow column.\tTab.\nLast one."

/// Compares two frames line by line and returns what is different.
private func differences(_ a: CFAttributedString, _ b: Foundation.NSAttributedString, _ path: CGPath, _ options: [String: Any] = [:], slack: Double = 0.05) -> [String] {
    let f = FontCoreText.CTFramesetterCreateFrame(FontCoreText.CTFramesetterCreateWithAttributedString(a), CFRange(), path, options)
    let g = CoreText.CTFramesetterCreateFrame(CoreText.CTFramesetterCreateWithAttributedString(b), all, .make(path), theirs(options) as! NSDictionary)
    let x = FontCoreText.CTFrameGetLines(f), y = CoreText.CTFrameGetLines(g) as! [CoreText.CTLine]
    var p = [CGPoint](), q = [CoreGraphics.CGPoint](repeating: .zero, count: y.count), out: [String] = []
    FontCoreText.CTFrameGetLineOrigins(f, CFRange(), &p); unsafe CoreText.CTFrameGetLineOrigins(g, all, &q)
    if x.count != y.count { out.append("\(x.count) lines instead of \(y.count)") }
    for i in 0..<min(x.count, y.count) {
        let r = FontCoreText.CTLineGetStringRange(x[i]), s = CoreText.CTLineGetStringRange(y[i])
        if r.location != s.location || r.length != s.length { out.append("line \(i) has \(r.location)+\(r.length), not \(s.location)+\(s.length)") }
        if !near(p[i].x, q[i].x, slack) || !near(p[i].y, q[i].y, slack) { out.append("line \(i) at \(p[i]), not \(q[i])") }
        let w = FontCoreText.CTLineGetTypographicBounds(x[i], nil, nil, nil), v = unsafe CoreText.CTLineGetTypographicBounds(y[i], nil, nil, nil)
        if !near(w, v, slack) { out.append("line \(i) is \(w) wide, not \(v)") }
    }
    return out
}
private func box(_ w: CGFloat, _ h: CGFloat) -> CGPath { CGPath(rect: CGRect(x: 10, y: 20, width: w, height: h), transform: nil) }

@Suite struct CoreTextTests {
    @Test func paragraphStyles() {
        let float = { (v: Double) in CGFloat(v) as Any }
        let cases: [(String, [Setting])] = [
            ("right", [Setting(spec: 0, value: 1)]), ("center", [Setting(spec: 0, value: 2)]), ("justified", [Setting(spec: 0, value: 3)]), ("natural", [Setting(spec: 0, value: 4)]),
            ("first line", [Setting(spec: 1, value: float(20))]), ("head", [Setting(spec: 2, value: float(15))]), ("both", [Setting(spec: 1, value: float(30)), Setting(spec: 2, value: float(15))]),
            ("tail", [Setting(spec: 3, value: float(-25))]), ("tail from the left", [Setting(spec: 3, value: float(100))]),
            ("tabs", [Setting(spec: 4, value: [FontCoreText.CTTextTabCreate(.right, 110), FontCoreText.CTTextTabCreate(.center, 150)])]), ("tab interval", [Setting(spec: 5, value: float(35)), Setting(spec: 4, value: [FontCoreText.CTTextTab]())]),
            ("characters", [Setting(spec: 6, value: 1)]), ("clipping", [Setting(spec: 6, value: 2)]), ("head cut", [Setting(spec: 6, value: 3)]), ("tail cut", [Setting(spec: 6, value: 4)]), ("middle cut", [Setting(spec: 6, value: 5)]),
            ("multiple", [Setting(spec: 7, value: float(1.5))]), ("maximum", [Setting(spec: 8, value: float(12))]), ("minimum", [Setting(spec: 9, value: float(30))]),
            ("paragraphs", [Setting(spec: 11, value: float(9)), Setting(spec: 12, value: float(5))]), ("adjustment", [Setting(spec: 16, value: float(4))]),
            ("minimum spacing", [Setting(spec: 15, value: float(6))]), ("maximum spacing", [Setting(spec: 16, value: float(9)), Setting(spec: 14, value: float(3))]), ("right to left", [Setting(spec: 13, value: 1)]),
        ]
        for (name, settings) in cases {
            for font in ["Georgia", "HelveticaNeue"] {
                // The Unicode bidirectional algorithm puts white space at the end of right-to-left lines on the left, but Core Text leaves it with Latin text.
                // When it cuts text, Core Text measures tabs in their old places, and it fills less of the line.
                let isCut = name.hasSuffix(" cut"), (a, b) = strings(isCut ? prose.replacingOccurrences(of: "\t", with: " ") : prose, font, 13, settings)
                let d = differences(a, b, box(name == "characters" ? 171 : 170, 400), slack: isCut ? 12 : name == "right to left" ? 4 : 0.05)
                #expect(d.isEmpty, "\(name), \(font): \(d.joined(separator: "; "))")
            }
        }
    }

    @Test func shapes() {
        let (a, b) = strings(prose + prose, "Georgia", 11)
        let circle = CGPath(ellipseIn: CGRect(x: 5, y: 5, width: 260, height: 260), transform: nil), hole = CGPath(ellipseIn: CGRect(x: 60, y: 200, width: 60, height: 60), transform: nil)
        let triangle = CG.CGMutablePath()
        triangle.move(to: CGPoint(x: 0, y: 0)); triangle.addLine(to: CGPoint(x: 300, y: 0)); triangle.addLine(to: CGPoint(x: 150, y: 300)); triangle.closeSubpath()
        for (name, path, options) in [("circle", circle, [:]), ("triangle", triangle, [:]), ("hole", box(200, 300), ["CTFrameClippingPaths": [["CTFramePathClippingPath": hole]]]), ("margin", circle, ["CTFramePathWidth": 20])] as [(String, CGPath, [String: Any])] {
            // Core Text simplifies curves a little before it measures them.
            let d = differences(a, b, path, options, slack: 0.3)
            #expect(d.isEmpty, "\(name): \(d.joined(separator: "; "))")
        }
    }

    @Test func verticalFrames() {
        let text = "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。abc 123"
        for forms in [true, false] {
            for progression in [1, 2] {
                let (a, b) = strings(text, "HiraginoSans-W3", 16, [], ["CTVerticalForms": forms]), d = differences(a, b, box(120, 200), ["CTFrameProgression": progression])
                #expect(d.isEmpty, "\(forms) \(progression): \(d.joined(separator: "; "))")
            }
        }
    }

    static let samples = ["The quick brown fox jumps", "one two  three   ", "Hello, wörld! — “quotes”", "مرحبا بالعالم", "漢字とかな交じり"]
    static func lines(_ s: String, _ more: [String: Any] = [:]) -> (FontCoreText.CTLine, CoreText.CTLine) {
        let (a, b) = strings(s, s.hasPrefix("م") ? "GeezaPro" : s.hasPrefix("漢") ? "HiraginoSans-W3" : "Georgia", 20, [], more)
        return (FontCoreText.CTLineCreateWithAttributedString(a), CoreText.CTLineCreateWithAttributedString(b))
    }

    @Test func changedLines() {
        for s in Self.samples {
            let (a, b) = Self.lines(s)
            let w = unsafe CoreText.CTLineGetTypographicBounds(b, nil, nil, nil)
            for k in [0.4, 0.75] {
                for t in 0..<3 as Range<UInt32> {
                    let (tokenA, tokenB) = Self.lines(s.hasPrefix("T") ? "…" : "*")
                    let x = FontCoreText.CTLineCreateTruncatedLine(a, w * k, FontCoreText.CTLineTruncationType(rawValue: t)!, tokenA), y = CoreText.CTLineCreateTruncatedLine(b, w * k, CoreText.CTLineTruncationType(rawValue: t)!, tokenB)
                    let u = x.map { FontCoreText.CTLineGetTypographicBounds($0, nil, nil, nil) }, v = y.map { unsafe CoreText.CTLineGetTypographicBounds($0, nil, nil, nil) }
                    // Core Text lets white space at the end make a cut line wider than it should be, and wastes room when it cuts in the middle.
                    let tail = FontCoreText.CTLineGetTrailingWhitespaceWidth(a), isSame = near(u ?? 0, v ?? 0)
                    #expect(u != nil && v != nil && (isSame || u! <= w * k + tail + 0.02 && (tail > 0 || t == 2 && u! > v! - 1)), "\(s) cut \(t) to \(w * k): \(u ?? -1) \(v ?? -1)")
                }
            }
            for (k, f) in [(1.2, 1.0), (1.5, 0.5)] {
                let x = FontCoreText.CTLineCreateJustifiedLine(a, f, w * k), y = CoreText.CTLineCreateJustifiedLine(b, f, w * k)
                let u = x.map { FontCoreText.CTLineGetTypographicBounds($0, nil, nil, nil) }, v = y.map { unsafe CoreText.CTLineGetTypographicBounds($0, nil, nil, nil) }
                #expect((u == nil) == (v == nil) && near(u ?? 0, v ?? 0), "\(s) justified \(k) \(f): \(u ?? -1) \(v ?? -1)")
            }
            for f in [0, 0.5, 1] { #expect(near(FontCoreText.CTLineGetPenOffsetForFlush(a, f, 400), CoreText.CTLineGetPenOffsetForFlush(b, f, 400)), "\(s) flush \(f)") }
            for o in [0, 1, 2, 8] as [UInt] {
                let u = FontCoreText.CTLineGetBoundsWithOptions(a, .init(rawValue: o)), v = CoreText.CTLineGetBoundsWithOptions(b, .init(rawValue: o))
                #expect(near(u.minX, v.minX) && near(u.minY, v.minY) && near(u.maxX, v.maxX) && near(u.maxY, v.maxY), "\(s) bounds \(o) \(u) \(v)")
            }
            var x: [String] = [], y: [String] = []
            FontCoreText.CTLineEnumerateCaretOffsets(a) { o, i, l, _ in x.append("\(i)\(l)\(Int((o * 8).rounded()))") }
            unsafe CoreText.CTLineEnumerateCaretOffsets(b) { o, i, l, _ in y.append("\(i)\(l)\(Int((o * 8).rounded()))") }
            #expect(x == y, "\(s) carets")
        }
    }

    @Test func attributes() {
        for (name, more) in [("kern", ["NSKern": 3]), ("no kern", ["NSKern": 0]), ("tracking", ["CTTracking": 2]), ("no ligatures", ["NSLigature": 0]), ("superscript", ["CTSuperscript": 1]), ("subscript", ["CTSuperscript": -1]),
                             ("raised", ["CTBaselineOffset": 5]), ("overridden", ["NSWritingDirection": [3]])] as [(String, [String: Any])] {
            let (a, b) = Self.lines("AVATAR office", more)
            var p = CGFloat(0), q = CGFloat(0), r = CGFloat(0), s = CoreGraphics.CGFloat(0), t = s, u = s
            let w = FontCoreText.CTLineGetTypographicBounds(a, &p, &q, &r), v = unsafe CoreText.CTLineGetTypographicBounds(b, &s, &t, &u)
            #expect(near(w, v) && near(p, s) && near(q, t) && near(r, u), "\(name): \(w) \(p) \(q) \(r), not \(v) \(s) \(t) \(u)")
        }
    }

    @Test func runs() throws {
        for s in Self.samples {
            let (a, b) = Self.lines(s)
            let x = FontCoreText.CTLineGetGlyphRuns(a), y = CoreText.CTLineGetGlyphRuns(b) as! [CoreText.CTRun]
            #expect(x.count == y.count, "\(s) runs")
            for (r, t) in zip(x, y) {
                let n = CoreText.CTRunGetGlyphCount(t), whole = CFRange()
                #expect(FontCoreText.CTRunGetGlyphCount(r) == n)
                var g = [CGGlyph](repeating: 0, count: n), h = g, p = [CGPoint](repeating: .zero, count: n), q = [CoreGraphics.CGPoint](repeating: .zero, count: n), i = [CFIndex](repeating: 0, count: n), j = i
                FontCoreText.CTRunGetGlyphs(r, whole, &g); unsafe CoreText.CTRunGetGlyphs(t, all, &h)
                FontCoreText.CTRunGetPositions(r, whole, &p); unsafe CoreText.CTRunGetPositions(t, all, &q)
                FontCoreText.CTRunGetStringIndices(r, whole, &i); unsafe CoreText.CTRunGetStringIndices(t, all, &j)
                #expect(g == h, "\(s) glyphs")
                #expect(i == j, "\(s) indices")
                #expect(zip(p, q).allSatisfy { near($0.x, $1.x) && near($0.y, $1.y) }, "\(s) positions")
                #expect(FontCoreText.CTRunGetStatus(r).rawValue == CoreText.CTRunGetStatus(t).rawValue, "\(s) status")
            }
        }
    }

    @Test func breaks() {
        let (a, b) = strings(prose, "Georgia", 13)
        let x = FontCoreText.CTTypesetterCreateWithAttributedString(a), y = CoreText.CTTypesetterCreateWithAttributedString(b)
        for start in [0, 7, 40, 100] {
            for w in [20.0, 77, 150, 400] {
                let p = FontCoreText.CTTypesetterSuggestLineBreak(x, start, w), q = CoreText.CTTypesetterSuggestLineBreak(y, start, w)
                #expect(p == q, "line \(start) \(w): \(p) \(q)")
                let r = FontCoreText.CTTypesetterSuggestClusterBreak(x, start, w), s = CoreText.CTTypesetterSuggestClusterBreak(y, start, w)
                #expect(r == s, "cluster \(start) \(w): \(r) \(s)")
            }
        }
    }

    @Test func fonts() throws {
        for name in ["AvenirNext-DemiBoldItalic", "Helvetica-Bold", "Menlo-Regular", "HelveticaNeue-CondensedBold", "Georgia-Italic", "TimesNewRomanPSMT"] {
            let a = ourFont(name, 12), b = theirFont(name, 12)
            #expect(FontCoreText.CTFontGetSymbolicTraits(a).rawValue & 0x7FFFFFF == CoreText.CTFontGetSymbolicTraits(b).rawValue & 0x7FFFFFF, "\(name) traits")
            let t = FontCoreText.CTFontCopyTraits(a), u = CoreText.CTFontCopyTraits(b) as! [String: Any]
            for k in ["NSCTFontWeightTrait", "NSCTFontProportionTrait", "NSCTFontSlantTrait"] { #expect(near(t[k] as? Double ?? .nan, (u[k] as! NSNumber).doubleValue, 0.03), "\(name) \(k) \(t[k]!) \(u[k]!)") }
            for (on, mask) in [(2, 2), (0, 2), (1, 1), (0, 1), (3, 3)] as [(UInt32, UInt32)] {
                let x = FontCoreText.CTFontCreateCopyWithSymbolicTraits(a, 0, nil, .init(rawValue: on), .init(rawValue: mask)).map { FontCoreText.CTFontCopyPostScriptName($0) }
                let y = unsafe CoreText.CTFontCreateCopyWithSymbolicTraits(b, 0, nil, .init(rawValue: on), .init(rawValue: mask)).map { CoreText.CTFontCopyPostScriptName($0) as String }
                #expect(x == y, "\(name) \(on)/\(mask): \(x ?? "-") \(y ?? "-")")
            }
            var g = [CGGlyph](), h = [CGGlyph](repeating: 0, count: 6)
            let characters = Array("aÄ你𝒜".utf16)
            let all = FontCoreText.CTFontGetGlyphsForCharacters(a, characters, &g, characters.count), theirs = unsafe CoreText.CTFontGetGlyphsForCharacters(b, characters, &h, characters.count)
            #expect(all == theirs)
            #expect(g == Array(h.prefix(g.count)))
            let path = FontCoreText.CTFontCreatePathForGlyph(a, 40)?.boundingBoxOfPath.integral, other = unsafe CoreText.CTFontCreatePathForGlyph(b, 40, nil)?.boundingBoxOfPath.integral
            if let p = path, let q = other { #expect(p.minX == q.minX && p.minY == q.minY && p.width == q.width && p.height == q.height) } else { #expect(path == nil && other == nil) }
        }
        #expect(Set(FontCoreText.CTFontManagerCopyAvailableFontFamilyNames()).isSuperset(of: ["Helvetica", "Georgia", "Avenir Next"]))
    }

    /// Draws both and compares the darkness of all pixels.
    @Test func drawing() throws {
        // Every way of the context's to draw letters, and what a clip made of them leaves of a colour.
        for (font, text, mode) in [("Georgia", "Hamburgefonts", 0), ("HiraginoSans-W3", "漢字", 0), ("AppleColorEmoji", "😀🎉", 0)] + (1...7).map({ ("Georgia", "Hamburg", $0) }) {
            let isOwn = mode == 0
            let (a, b) = strings(text, font, 30, [], isOwn ? [:] : [kCTForegroundColorFromContextAttributeName: true])
            let ours = CG.CGContext(data: nil, width: 300, height: 60, bitsPerComponent: 8, bytesPerRow: 1200, space: CG.CGColorSpace(name: CG.CGColorSpace.sRGB)!, bitmapInfo: CG.CGImageAlphaInfo.premultipliedLast.rawValue), c = try #require(ours)
            c.textPosition = CGPoint(x: 10, y: 15); c.setLineWidth(1.5)
            if !isOwn { c.setFillColor(CG.CGColor(srgbRed: 0, green: 0.4, blue: 0.9, alpha: 1)); c.setStrokeColor(CG.CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1)) }
            c.setTextDrawingMode(CG.CGTextDrawingMode(rawValue: Int32(mode))!)
            FontCoreText.CTLineDraw(FontCoreText.CTLineCreateWithAttributedString(a), c)
            if mode > 3 { c.fill(CGRect(x: 0, y: 0, width: 300, height: 25)) }
            let theirs = unsafe CoreGraphics.CGContext(data: nil, width: 300, height: 60, bitsPerComponent: 8, bytesPerRow: 1200, space: CoreGraphics.CGColorSpace(name: CoreGraphics.CGColorSpace.sRGB)!, bitmapInfo: CoreGraphics.CGImageAlphaInfo.premultipliedLast.rawValue), d = try #require(theirs)
            d.setShouldSmoothFonts(false)
            d.textPosition = .init(x: 10, y: 15); d.setLineWidth(1.5)
            if !isOwn { d.setFillColor(CoreGraphics.CGColor(srgbRed: 0, green: 0.4, blue: 0.9, alpha: 1)); d.setStrokeColor(CoreGraphics.CGColor(srgbRed: 0.8, green: 0, blue: 0, alpha: 1)) }
            d.setTextDrawingMode(CoreGraphics.CGTextDrawingMode(rawValue: Int32(mode))!)
            CoreText.CTLineDraw(CoreText.CTLineCreateWithAttributedString(b), d)
            if mode > 3 { d.fill(CoreGraphics.CGRect(x: 0, y: 0, width: 300, height: 25)) }
            let x = try #require(c.data), y = Array(try #require(d.makeImage()?.dataProvider?.data) as Data)
            if let dir = ProcessInfo.processInfo.environment["SHOW"] { for (n, d) in [("a", x), ("b", y)] { try Data(d).write(to: URL(fileURLWithPath: "\(dir)/\(font)\(mode)-\(n).rgba")) } }
            let ink = y.reduce(0.0) { $0 + Double($1) }, off = zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) }
            #expect(mode == 3 ? ink == 0 && off == 0 : ink > 0 && off / ink < 0.15, "\(font) \(mode): \(off / ink)")
        }
    }

    /// Many threads at once get the same widths and the same pixels as one.
    @Test func manyThreads() async throws {
        @Sendable func make(_ i: Int) -> (Double, [UInt8]) {
            let (font, text) = [("Georgia", "Hamburgefonts AV"), ("Helvetica", "Office flow"), ("HiraginoSans-W3", "漢字の文"), ("GeezaPro", "العربية")][i % 4]
            let line = FontCoreText.CTLineCreateWithAttributedString(CFAttributedString(string: text + " \(i / 4 % 5)", attributes: ["NSFont": ourFont(font, 20)]))
            let c = CG.CGContext(data: nil, width: 200, height: 40, bitsPerComponent: 8, bytesPerRow: 800, space: CG.CGColorSpace(name: CG.CGColorSpace.sRGB)!, bitmapInfo: CG.CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.textPosition = CGPoint(x: 5, y: 12)
            FontCoreText.CTLineDraw(line, c)
            return (FontCoreText.CTLineGetTypographicBounds(line, nil, nil, nil), c.data ?? [])
        }
        let alone = (0..<20).map(make)
        #expect(alone.allSatisfy { $0.0 > 0 && $0.1.contains { $0 != 0 } })
        let wrong = await withTaskGroup(of: Int.self) { group in
            for t in 0..<16 { group.addTask { (0..<200).count { let i = ($0 * 7 + t) % 20, (width, pixels) = make(i); return width != alone[i].0 || pixels != alone[i].1 } } }
            return await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }
}
#endif
