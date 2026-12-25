// Editing: what keys and clicks do, and that everything can be undone.

import Foundation
import Testing
import FontCore
import FontLayout
import FontParser

private func style() throws -> TextStyle {
    let paths = ["Fonts/Roboto-Regular.ttf", "Fonts/Amiri-Regular.ttf", "Fonts/NotoSansDevanagari-Regular.ttf"]
    return TextStyle(FontCascade(try paths.map { try TextFont(data: Samples.bytes($0)) }), size: 20)
}
private func editor(_ text: String, width: Float = 300, at offset: Int = 0) throws -> TextEditor {
    var e = TextEditor(StyledText(text, try style()), width: width)
    e.selection = TextSelection(TextPosition(offset))
    return e
}
extension TextEditor {
    fileprivate var string: String { text.string(0..<text.count) }
}

@Suite("Text editor")
struct TextEditorTests {
    @Test func typingAndUndo() throws {
        var e = try editor("")
        for c in "one two" { e.insert(String(c)) }
        e.insert("\n")
        for c in "three" { e.insert(String(c)) }
        #expect(e.string == "one two\nthree")
        e.undo(); #expect(e.string == "one two\n")
        e.undo(); #expect(e.string == "one two")
        e.undo(); #expect(e.string == "one ")
        e.undo(); #expect(e.string == "" && !e.canUndo)
        while e.redo() {}
        #expect(e.string == "one two\nthree" && e.selection.range == 13..<13)
    }

    @Test func deleting() throws {
        var e = try editor("he said e\u{301} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", at: 100)
        e.delete(); #expect(e.string == "he said e\u{301} ")
        e.delete(); e.delete(); #expect(e.string == "he said e")
        e.delete(.word); #expect(e.string == "he said ")
        e.delete(.word); #expect(e.string == "he ")
        e.selection = TextSelection(TextPosition(0))
        e.delete(.word, forward: true); #expect(e.string == " ")
        var lines = try editor("ab\ncd", at: 2)
        lines.delete(.line, forward: true)
        #expect(lines.string == "abcd")
        lines.undo(); #expect(lines.string == "ab\ncd")
    }

    @Test func stylesComeBack() throws {
        var e = try editor("plain bold plain")
        e.selection = TextSelection(6..<10)
        e.restyle { $0.tag = 7 }
        e.selection = TextSelection(3..<12)
        e.insert("x")
        #expect(e.string == "plaxlain")
        e.undo()
        #expect(e.text.style(at: 5).tag == 0 && e.text.style(at: 6).tag == 7 && e.text.style(at: 9).tag == 7 && e.text.style(at: 10).tag == 0)
        #expect(e.selection.range == 3..<12)
        e.undo(); #expect(e.text.style(at: 6).tag == 0)
        // Nothing selected: what is typed next.
        e.selection = TextSelection(TextPosition(5))
        e.restyle { $0.tag = 3 }
        e.insert("!")
        #expect(e.text.style(at: 5).tag == 3 && e.text.style(at: 6).tag == 0)
        e.insert("?"); #expect(e.text.style(at: 6).tag == 3)
    }

    @Test func inputMethod() throws {
        var e = try editor("ab", at: 1)
        e.mark("k"); e.mark("か"); #expect(e.string == "aかb" && e.markedRange == 1..<4)
        e.insert("蚊"); #expect(e.string == "a蚊b" && e.markedRange == nil)
        e.undo(); #expect(e.string == "ab" && !e.canUndo)
        e.redo(); #expect(e.string == "a蚊b")
        e.mark("x"); e.mark(""); #expect(e.string == "a蚊b" && e.markedRange == nil)
        e.undo(); #expect(e.string == "ab")
    }

    @Test func movingAndClicking() throws {
        var e = try editor("some words here\nsecond line", width: 1000)
        e.move(.right, by: .word); #expect(e.selection.range == 4..<4)
        e.move(.right, by: .word, extending: true); #expect(e.selection.range == 4..<10)
        e.move(.left); #expect(e.selection.range == 4..<4)
        e.move(.down); e.move(.right, by: .line); #expect(e.selection.range == 27..<27)
        e.move(.line, forward: false, extending: true); #expect(e.selection.range == 16..<27)
        let word = e.layout.caret(at: TextPosition(7)).frame, last = e.layout.caret(at: TextPosition(13)).frame
        e.click(atX: word.x, y: word.y + 5, count: 2); #expect(e.selection.range == 5..<10)
        e.drag(toX: last.x, y: last.y + 5); #expect(e.selection.range == 5..<15)
        e.drag(toX: 0, y: 5); #expect(e.selection.range == 0..<10 && e.selection.head.offset == 0)
        e.click(atX: word.x, y: word.y + 5, count: 3); #expect(e.selection.range == 0..<16)
        // To the left is on in Arabic.
        var a = try editor("مرحبا بالعالم", width: 1000)
        a.move(.left, by: .word); #expect(a.selection.range == 10..<10)
    }

    @Test func indenting() throws {
        var e = try editor("a\nb\n\tc\nd", at: 0)
        e.selection = TextSelection(0..<6)
        e.indent(); #expect(e.string == "\ta\n\tb\n\t\tc\nd")
        e.indent(by: -2); #expect(e.string == "a\nb\nc\nd")
        e.undo(); e.undo(); #expect(e.string == "a\nb\n\tc\nd")
        var one = try editor("")
        one.isSingleLine = true
        one.insert("a\r\nb\nc"); #expect(one.string == "a b c")
    }

    @Test("Anything done can be undone, and the layout keeps up", arguments: 0..<6)
    func random(seed: Int) throws {
        var x = UInt64(seed &* 7919 &+ 1)
        func next(_ n: Int) -> Int { x ^= x << 13; x ^= x >> 7; x ^= x << 17; return Int(x % UInt64(max(1, n))) }
        let pieces = ["a", " ", "word ", "\n", "مرحبا", "क्षि", "e\u{301}", "two\nlines", "", "long text that will have to wrap "]
        var e = try editor("Start مرحبا here.\nAnd go on.", width: 160), states = [String]()
        let first = e.string
        for _ in 0..<150 {
            switch next(12) {
            case 0...3: e.insert(pieces[next(pieces.count)])
            case 4, 5: e.delete([.character, .word, .line][next(3)], forward: next(2) == 0)
            case 6: e.restyle { $0.tag = $0.tag + 1; $0.size = Float(18 + next(4)) }
            case 7: e.restyleParagraphs { $0.alignment = next(2) == 0 ? .center : .start }
            case 8: e.undo()
            case 9: e.redo()
            case 10: e.mark(pieces[next(pieces.count)]); if next(2) == 0 { e.unmark() }
            default: e.move([.left, .right, .up, .down][next(4)], by: [.character, .word, .line][next(3)], extending: next(2) == 0)
            }
            if next(3) == 0 { e.click(atX: Double(next(160)), y: Double(next(200)), count: 1 + next(3), extending: next(3) == 0) }
            #expect(e.selection.range.upperBound <= e.text.count && String(validating: e.text.utf8, as: UTF8.self) != nil)
            states.append(e.string)
        }
        func glyphs(_ l: TextLayout) -> [String] {
            var out: [String] = []
            l.forEachGlyph { out.append("\($0.glyph.rawValue) \(($0.x * 10).rounded()) \(($0.y * 10).rounded()) \($0.size) \($0.tag)") }
            return out
        }
        #expect(glyphs(e.layout) == glyphs(TextLayout(e.text, width: 160)))
        let last = e.string
        var steps = 0
        while e.undo() { steps += 1 }
        #expect(e.string == first)
        #expect(glyphs(e.layout) == glyphs(TextLayout(StyledText(first, try style()), width: 160)))
        for _ in 0..<steps { e.redo() }
        #expect(e.string == last)
    }

    @Test func `the lines in an area, and a layout made before`() throws {
        let text = StyledText((0..<60).map { "Line number \($0)" }.joined(separator: "\n"), try style())
        for (vertical, right) in [(false, false), (true, false), (true, true)] {
            var options = LayoutOptions()
            options.isVertical = vertical; options.stacksRightward = right
            let l = TextLayout(text, width: 300, options: options)
            for from in stride(from: -50.0, to: l.height + 50, by: 77) {
                let lines = l.lines(in: vertical ? LayoutRect(x: from, y: 0, width: 100, height: 300) : LayoutRect(x: 0, y: from, width: 300, height: 100))
                for i in l.lines.indices {
                    // Every line has a caret as high as the line is.
                    let c = l.caret(at: TextPosition(l.lines[i].range.lowerBound)).frame, a = vertical ? c.x : c.y, b = vertical ? c.maxX : c.maxY
                    if b > from + 0.1, a < from + 99.9 { #expect(lines.contains(i)) }
                    if b < from - 0.1 || a > from + 100.1 { #expect(!lines.contains(i)) }
                }
            }
        }
        var e = TextEditor(text, layout: TextLayout(text, width: 300))
        e.insert("New ")
        #expect(e.string.hasPrefix("New Line number 0") && e.layout.lines.count == 60)
    }

    @Test(arguments: [300, Float.infinity]) func `places and size after edits are those of a new layout`(width: Float) throws {
        var e = try editor((0..<40).map { "Paragraph \($0) \(String(repeating: "and on ", count: $0 % 7))" }.joined(separator: "\n"), width: width)
        func check(_ what: String) {
            let l = TextLayout(e.text, width: width)
            #expect(e.layout.width == l.width && e.layout.height == l.height, "\(what)")
            #expect(e.layout.lines.map(\.baseline) == l.lines.map(\.baseline) && e.layout.lines.map(\.x) == l.lines.map(\.x), "\(what)")
        }
        func at(_ n: Int) { e.selection = TextSelection(TextPosition(n)) }
        at(200); e.insert("x"); check("typing")
        at(30); e.insert(String(repeating: "the widest of all ", count: 9)); check("a wide line")
        e.undo(); check("the widest line is gone")
        at(e.text.count); e.insert("\nend"); check("a new end")
        at(150); e.restyleParagraphs { $0.spacingAfter = 13; $0.spacingBefore = 5; $0.group = 3 }; check("spacing")
        at(400); e.restyle { $0.size = 40 }; check("larger")
        e.selection = TextSelection(100..<500); e.delete(); check("less")
        at(60); e.restyleParagraphs { $0.list = ListMarker(.decimal) }; check("a list")
        #expect(e.layout.markers().map(\.text) == TextLayout(e.text, width: width).markers().map(\.text))
        e.restyleParagraphs { $0.list = nil }; check("no list")
        #expect(e.layout.markers().isEmpty)
        while e.undo() { check("undo") }
    }
}
