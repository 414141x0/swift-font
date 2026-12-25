// Characters that are turned about on their line, and showing the caret.

import Foundation
import Testing
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontText

@Suite struct GravityTests {
    static func font(_ path: String) throws -> TextFont {
        return try TextFont(data: Samples.bytes(path))
    }
    static func fonts() throws -> FontCascade { FontCascade([try font("Fonts/Roboto-Regular.ttf"), try font("Fonts/Amiri-Regular.ttf")]) }

    private struct Placed { var glyph: UInt32, x: Double, up: Double, turn: QuarterTurn, offset: Int }
    private static func place(_ text: String, _ change: (inout TextStyle, inout LayoutOptions) -> Void) throws -> (width: Float, glyphs: [Placed], layout: TextLayout) {
        var style = TextStyle(try fonts(), size: 20), options = LayoutOptions()
        change(&style, &options)
        var shaper = TextShaper()
        let layout = TextLayout(StyledText(text, style), options: options, shaper: &shaper), base = layout.lines[0].baseline
        var glyphs: [Placed] = []
        layout.forEachGlyph { glyphs.append(options.isVertical ? Placed(glyph: $0.glyph.rawValue, x: $0.y, up: $0.x - layout.height / 2, turn: $0.turn, offset: $0.textOffset) : Placed(glyph: $0.glyph.rawValue, x: $0.x, up: base - $0.y, turn: $0.turn, offset: $0.textOffset)) }
        return (layout.lines[0].width, glyphs, layout)
    }
    private static func same(_ a: [Placed], _ b: [Placed]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.glyph == $1.glyph && abs($0.x - $1.x) < 0.01 && abs($0.up - $1.up) < 0.01 && $0.turn == $1.turn && $0.offset == $1.offset }
    }
    /// Seen from the other side.
    private static func turned(_ p: (width: Float, glyphs: [Placed], layout: TextLayout)) -> [Placed] {
        p.glyphs.reversed().map { Placed(glyph: $0.glyph, x: Double(p.width) - $0.x, up: -$0.up, turn: QuarterTurn(rawValue: ($0.turn.rawValue + 2) & 3)!, offset: $0.offset) }
    }

    static let texts = ["AVAWAY Te\u{301}x\u{302} office", "بِسْمِ ٱللَّهِ لا", "one كلمة two (123)", "نص and نص"]
    @Test(arguments: texts) func `a turned line is the line seen from the other side`(_ text: String) throws {
        #expect(Self.same(try Self.place(text) { _, o in o.gravity = .north }.glyphs, Self.turned(try Self.place(text) { _, _ in })))
        #expect(Self.same(try Self.place(text) { s, _ in s.gravity = .north }.glyphs, Self.turned(try Self.place(text) { _, _ in })))
        for way in [TextOrientation.upright, .alongLine] {
            #expect(Self.same(try Self.place(text) { $0.orientation = way; $1.gravity = .west }.glyphs, Self.turned(try Self.place(text) { $0.orientation = way; $1.gravity = .east })))
        }
        // Vertical lines are those with characters in the east, turned.
        for way in [TextOrientation.upright, .mixed, .sideways, .alongLine] {
            let down = try Self.place(text) { $0.orientation = way; $1.isVertical = true }, along = try Self.place(text) { $0.orientation = way; $1.gravity = .east }
            #expect(Self.same(down.glyphs, along.glyphs.map { var g = $0; g.turn = QuarterTurn(rawValue: ($0.turn.rawValue + 1) & 3)!; return g }))
        }
    }

    @Test(arguments: [Float(1000), 10]) func `turned text drawn`(distancesAbove: Float) throws {
        // Upside down is the picture seen from the other side; up and down are the same but for a quarter turn.
        var o = GlyphCacheOptions()
        o.fitting = .none; o.distancesAbove = distancesAbove
        func draw(_ gravity: TextGravity, vertical: Bool = false) throws -> Bitmap {
            let p = try Self.place("RjLfل") { s, o in s.orientation = .sideways; s.gravity = gravity; o.isVertical = vertical }
            var cache = GlyphCache(o), b = Bitmap(width: 160, height: 160, filledWith: [0, 0, 0, 0])
            let x = Double(((160 - p.width) / 2).rounded()), base = p.layout.lines[0].baseline, middle = p.layout.height / 2
            b.draw(p.layout, at: vertical ? LayoutPoint(x: 80 - middle, y: x) : LayoutPoint(x: x, y: 80 - base), with: &cache)
            return b
        }
        func isInk(_ b: Bitmap, _ x: Int, _ y: Int) -> Bool { b.pixels[(y * 160 + x) * 4 + 3] > 128 }
        let plain = try draw(.south), over = try draw(.north)
        var ink = 0, wrong = 0, moved = 0
        for y in 0..<160 { for x in 0..<160 {
            if isInk(plain, x, y) { ink += 1 }
            // Widths aren't whole, so that a line can be off by one.
            if isInk(plain, x, y), !(-1...1).contains(where: { dx in (-1...1).contains { isInk(over, min(159, max(0, 159 - x + dx)), min(159, max(0, 159 - y + $0))) } }) { wrong += 1 }
            if isInk(plain, x, y) != isInk(over, x, y) { moved += 1 }
        } }
        #expect(ink > 100 && wrong == 0 && moved > ink / 2, "\(ink) \(wrong) \(moved)")
    }

    @Test func `a turned line drawn as shapes`() throws {
        let base = TextAttributes(Font(try Self.fonts().fonts[0], size: 20))
        func box(_ g: TextGravity?) -> Rect2D {
            var a = base, painter = TextPainter(), d = PaintBounds()
            a.gravity = g
            Line(AttributedText("Rj", a)).draw(at: .zero, with: &painter, into: &d)
            return d.bounds
        }
        let plain = box(nil), over = box(.north), width = Line(AttributedText("Rj", base)).bounds.width
        #expect(abs(over.minX - (width - plain.maxX)) < 0.1 && abs(over.minY + plain.maxY) < 0.1 && abs(over.maxY + plain.minY) < 0.1, "\(plain) \(over)")
        let bounds = { (g: TextGravity?) in var a = base; a.gravity = g; return Line(AttributedText("Rj", a)).bounds }
        #expect(bounds(.north).ascent == bounds(nil).descent && bounds(.north).descent == bounds(nil).ascent)
    }

    @Test func `the caret and selections follow turned text`() throws {
        let plain = try Self.place("office AV") { _, _ in }, other = try Self.place("office AV") { _, o in o.gravity = .north }
        for i in 0...9 {
            let a = plain.layout.caret(at: TextPosition(i)).frame.x, b = other.layout.caret(at: TextPosition(i)).frame.x
            #expect(abs(a + b - Double(plain.width)) < 0.6, "\(i): \(a), \(b)")
            #expect(other.layout.position(atX: b, y: 5).offset == i)
        }
    }

    @Test func `which way each script turns`() throws {
        // By nature, or all along the line.
        func turns(_ gravity: TextGravity, _ way: TextOrientation, _ text: String) throws -> [UInt8] { try Self.place(text) { $0.orientation = way; $1.gravity = gravity }.glyphs.map { $0.turn.rawValue } }
        #expect(try turns(.east, .mixed, "a漢ب\u{1820}\u{1681}") == [0, 3, 0, 0, 2])
        #expect(try turns(.west, .mixed, "\u{1820}") == [2] && turns(.west, .mixed, "a") == [0] && turns(.west, .mixed, "漢") == [1] && turns(.west, .mixed, "\u{1681}") == [0])
        #expect(try turns(.east, .alongLine, "a") == [0] && turns(.east, .alongLine, "ب") == [2] && turns(.west, .alongLine, "a") == [2] && turns(.west, .alongLine, "ب") == [0])
    }

    @Test func `gravity in markup`() throws {
        let source = FontSource(try Self.fonts().fonts), base = TextAttributes(Font(try Self.fonts().fonts[0], size: 20))
        let t = try AttributedText(markup: "a<span gravity='north'>b</span><span gravity='west' gravity_hint='line'>c</span><span gravity='auto'>d</span>", base, in: source)
        #expect((0..<4).map { t.attributes(at: $0).attributes.gravity } == [TextGravity?.none, .north, .west, nil] && t.attributes(at: 2).attributes.orientation == .alongLine)
        #expect(t.markup.contains("gravity=\"north\"") && t.markup.contains("gravity_hint=\"line\""))
        #expect(throws: MarkupError.self) { try AttributedText(markup: "<span gravity='up'>b</span>", base, in: source) }
        #expect(Line(t).runs.map { $0.gravity } == [.south, .north, .north, .south])
    }

    @Test func `scrolling to the caret`() throws {
        var e = TextEditor(StyledText((0..<50).map { "Line \($0) is this long" }.joined(separator: "\n"), TextStyle(try Self.fonts(), size: 20)))
        let start = LayoutPoint.zero
        e.selection = TextSelection(TextPosition(0))
        #expect(e.scrolled(from: start, width: 100, height: 100) == start)
        e.move(.line, forward: true)
        let right = e.scrolled(from: start, width: 100, height: 100, margin: 10)
        #expect(right.y == 0 && right.x > 0 && abs(right.x + 100 - e.caret.frame.x) <= 10)
        // Back again only as far as needed.
        #expect(e.scrolled(from: right, width: 100, height: 100, margin: 10) == right)
        e.move(.document, forward: true)
        let end = e.scrolled(from: start, width: 100, height: 100, margin: 10)
        #expect(end.y + 100 == e.layout.height)
        e.selection = TextSelection(TextPosition(0))
        #expect(e.scrolled(from: end, width: 100, height: 100, margin: 10) == start)
        #expect(e.scrolled(from: LayoutPoint(x: 50, y: 9999), width: 1e5, height: 1e5) == start)
    }
}
