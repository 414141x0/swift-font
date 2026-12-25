// Draws a page of laid-out text as SVG, to look at.

import Foundation
import FontCore
import FontLayout
import FontParser
import FontShaper
import FontSystem
import FontUnicode

private struct PathSink: OutlineSink {
    var d = ""
    var place: (Point2D) -> Point2D
    private mutating func add(_ command: String, _ points: Point2D...) {
        d += command
        for p in points.map(place) { d += "\((p.x * 100).rounded() / 100) \((p.y * 100).rounded() / 100) " }
    }
    init(_ place: @escaping (Point2D) -> Point2D) { self.place = place }
    mutating func moveTo(_ p: Point2D) { add("M", p) }
    mutating func lineTo(_ p: Point2D) { add("L", p) }
    mutating func quadTo(control: Point2D, to: Point2D) { add("Q", control, to) }
    mutating func cubicTo(c1: Point2D, c2: Point2D, to: Point2D) { add("C", c1, c2, to) }
    mutating func close() { d += "Z" }
}

private func svg(_ layout: TextLayout, atX left: Float, y top: Float, box: Float, colors: [String]) -> String {
    var out = layout.options.isVertical ? "" : "<rect x='\(left)' y='\(top)' width='\(box)' height='\(layout.height)' fill='none' stroke='#ddd'/>"
    var outliners: [ObjectIdentifier: Int] = [:], fonts: [TextFont] = []
    var paths = [String](repeating: "", count: colors.count)
    layout.forEachGlyph { g in
        if outliners[ObjectIdentifier(g.font)] == nil { outliners[ObjectIdentifier(g.font)] = fonts.count; fonts.append(g.font) }
        let scale = g.size / g.font.metrics.unitsPerEm
        let at = g.placed(at: LayoutPoint(Point2D(x: left, y: top))), t = g.turn.transform(scale: scale, dx: at.x, dy: at.y)
        var sink = PathSink { p in t.apply(p) }
        var outliner = GlyphOutliner(g.font.shaping.face.font, coordinates: g.font.shaping.coordinates)
        _ = outliner.draw(g.glyph.rawValue, into: &sink)
        paths[g.tag] += sink.d
    }
    for (c, d) in zip(colors, paths) where !d.isEmpty { out += "<path fill='\(c)' d='\(d)'/>" }
    return out
}

func writeLayoutDemo(to path: String) throws {
    func font(_ p: String) throws -> TextFont { try TextFont(data: Array(Data(contentsOf: URL(fileURLWithPath: p)))) }
    let noto = "Tests/Samples/Fonts/Noto/"
    let roboto = try font("Tests/Samples/Fonts/Roboto-Regular.ttf")
    let cascade = FontCascade([
        roboto, try font("Tests/Samples/Fonts/Amiri-Regular.ttf"), try font(noto + "NotoSansDevanagari-Regular.ttf"),
        try font(noto + "NotoSansJP-Regular.otf"), try font(noto + "NotoSansThai-Regular.ttf"), try font(noto + "NotoSansTamil-Regular.ttf"),
    ])
    let colors = ["#222", "#c33", "#26c", "#aaa"]
    var body = "", y: Float = 20
    var shaper = TextShaper()
    func show(_ text: StyledText, width: Float = 420, x: Float = 20, advances: Bool = true, options: LayoutOptions = LayoutOptions()) {
        let l = TextLayout(text, width: width, options: options, shaper: &shaper)
        body += svg(l, atX: x, y: y, box: width, colors: colors)
        if advances { y += Float(l.height) + 18 }
    }
    let story = "In olden times when wishing still helped one, there lived a king whose daughters were all beautiful, and the youngest was so beautiful that the sun itself, which has seen so much, was astonished whenever it shone in her face."
    for (wrapping, alignment) in [(LineWrapping.greedy, TextAlignment.start), (.optimal, .justified)] {
        show(StyledText(story, TextStyle(cascade, size: 17), paragraph: ParagraphStyle(alignment, wrapping: wrapping)))
    }
    show(StyledText("A balanced heading that is slightly too long", TextStyle(cascade, size: 26), paragraph: ParagraphStyle(.center, wrapping: .balanced)))
    var mixed = StyledText("Mixed: مرحبا بالعالم (hello), हिन्दी क्षत्रिय, 日本語のテキスト、ภาษาไทยง่ายนิดเดียว, தமிழ் and ", TextStyle(cascade, size: 20))
    mixed.append("bigger text", TextStyle(cascade, size: 32, tag: 1))
    mixed.append(" with spacing", TextStyle(cascade, size: 20, letterSpacing: 4, tag: 2))
    show(mixed)
    show(StyledText("كان يا ما كان في قديم الزمان ملك له ثلاث بنات جميلات، وكانت الصغرى (the youngest) أجملهن جميعا حتى إن الشمس نفسها كانت تتعجب.",
                    TextStyle(cascade, size: 22), paragraph: ParagraphStyle(.justified)))
    var kashida = ParagraphStyle(.justified); kashida.stretchesArabic = true
    show(StyledText("كان يا ما كان في قديم الزمان ملك له ثلاث بنات جميلات، وكانت الصغرى (the youngest) أجملهن جميعا حتى إن الشمس نفسها كانت تتعجب.",
                    TextStyle(cascade, size: 22), paragraph: kashida))
    show(StyledText("بِسْمِ ٱللَّهِ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ ٱلْحَمْدُ لِلَّهِ رَبِّ ٱلْعَٰلَمِينَ ٱلرَّحْمَٰنِ ٱلرَّحِيمِ مَٰلِكِ يَوْمِ ٱلدِّينِ", TextStyle(cascade, size: 24), paragraph: kashida), width: 300)
    var tabs = ParagraphStyle(); tabs.tabStops = [TabStop(at: 180), TabStop(at: 330, .decimal)]
    show(StyledText("Item\tNotes\t12.50\nLonger item\tMore notes\t1024.125", TextStyle(cascade, size: 16), paragraph: tabs))
    for mode in [TextTruncation.start, .middle, .end] {
        var o = LayoutOptions(); o.maximumLines = 1; o.truncation = mode
        show(StyledText(story, TextStyle(cascade, size: 15)), options: o)
    }
    let bottom = y
    y = 20
    var o = LayoutOptions(); o.isVertical = true
    show(StyledText("吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。「Vertical Text」も、ちゃんと並ぶ。", TextStyle(cascade, size: 22, language: LanguageTag("ja"))),
         width: 380, x: 470, options: o)
    let page = "<svg xmlns='http://www.w3.org/2000/svg' width='660' height='\(max(bottom, y))'><rect width='100%' height='100%' fill='white'/>\(body)</svg>"
    try page.write(toFile: path, atomically: true, encoding: .utf8)
}

/// Times laying out a whole file, and laying it out again at another width.
func measureLayout(font: String, text: String, width: Float, iterations: Int = 10) {
    guard let data = FileManager.default.contents(atPath: font), let bytes = FileManager.default.contents(atPath: text),
          let font = try? TextFont(data: Array(data)) else { print("Can't read the files"); return }
    let style = TextStyle(font, size: 16)
    let texts = String(decoding: bytes, as: UTF8.self).split(separator: "\n").map { StyledText(String($0), style) }
    var shaper = TextShaper(), full = Duration.seconds(1000), again = full, lines = 0
    let clock = ContinuousClock()
    for _ in 0..<iterations {
        var layouts: [TextLayout] = []
        full = min(full, clock.measure { for t in texts { layouts.append(TextLayout(t, width: width, shaper: &shaper)) } })
        lines = layouts.reduce(0) { $0 + $1.lines.count }
        again = min(again, clock.measure { for i in layouts.indices { layouts[i].resize(to: width - 40, shaper: &shaper) } })
    }
    print("SwiftFont \(lines) lines \(full), again \(again)")
}

/// Which installed fonts stand in for Helvetica, and how long finding them takes.
func showFallbacks() {
    let clock = ContinuousClock()
    var fonts: SystemFonts?
    print("found all fonts in \(clock.measure { fonts = SystemFonts() })")
    guard let fonts, let cascade = fonts.cascade(["Helvetica"]) else { return }
    print("\(fonts.library.fonts.count) fonts")
    for text in ["日本語", "中文", "한국어", "עברית", "العربية", "हिन्दी", "ไทย", "Ελλ", "Кир", "தமிழ்", "ខ្មែរ", "አማ", "Հայ", "ქართ", "∑∫", "→⌘", "👍🏽", "𓀀", "ᚠ", "𝔄"] {
        var used: [String] = []
        let time = clock.measure {
            TextLayout(StyledText(text, TextStyle(cascade))).forEachGlyph {
                let name = FontDescription($0.font.shaping.face.font).fullName + ($0.glyph.rawValue == 0 ? " (missing)" : "")
                if !used.contains(name) { used.append(name) }
            }
        }
        print(text, used.joined(separator: ", "), time)
    }
}
