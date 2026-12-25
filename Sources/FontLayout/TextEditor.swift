// FontLayout/TextEditor.swift
// Everything a text field does between the keyboard and the screen.

import FontCore
import FontParser
import FontUnicode

/// What is selected: the text between where the selection began and where it was taken to.
public struct TextSelection: Equatable, Hashable, Sendable {
    public var anchor: TextPosition
    /// The end that moves, where the caret is.
    public var head: TextPosition
    public init(anchor: TextPosition, head: TextPosition) { self.anchor = anchor; self.head = head }
    public init(_ position: TextPosition) { anchor = position; head = position }
    public init(_ range: Range<Int>) { anchor = TextPosition(range.lowerBound); head = TextPosition(range.upperBound, isUpstream: !range.isEmpty) }

    public var isEmpty: Bool { anchor.offset == head.offset }
    public var range: Range<Int> { min(anchor.offset, head.offset)..<max(anchor.offset, head.offset) }
}

/// A text that can be edited: its layout, selection and history.
///
/// Turn key presses and clicks into calls of its methods, and draw `layout`, `caret` and `selectedAreas`. Positions are byte
/// offsets. Edits lay out only what they touch.
public struct TextEditor: ~Copyable {
    public private(set) var text: StyledText
    public private(set) var layout: TextLayout
    /// Set this to select something. Moving and editing change it too.
    public var selection: TextSelection {
        get { selected }
        set { select(newValue) }
    }
    /// Text that an input method is still working on. It is usually underlined.
    public private(set) var markedRange: Range<Int>?
    /// Whether line breaks are turned into spaces.
    public var isSingleLine = false
    /// Makes a list when somebody types `- `, `* ` or `1. ` at the start of a paragraph.
    public var startsLists = false
    /// How many steps can be undone.
    public var historyLimit = 1000

    private var selected = TextSelection(TextPosition(0))
    private var shaper = TextShaper()
    /// The look of the next text typed, if it isn't that of the text before.
    private var typingStyle: TextStyle?
    private var goal: Double?
    /// What the last click chose, and by what the selection grows when dragging on.
    private var clicked = 0..<0, granularity = TextMovement.character
    private var past: [Step] = [], future: [Step] = []
    private var groupDepth = 0, isGrouping = false, canJoin = false

    private struct Edit {
        var at: Int, old: StyledText, new: StyledText
        /// Looks of the empty paragraph at the end, which has no text to bring them along.
        var last: (old: ParagraphStyle, new: ParagraphStyle)?
    }
    /// Something done to the text, and what it takes to undo it.
    private struct Step {
        var edits: [Edit]
        var before: TextSelection, after: TextSelection
    }

    public init(_ text: StyledText, width: Float = .infinity, options: LayoutOptions = LayoutOptions()) {
        self.text = text
        layout = TextLayout(text, width: width, options: options, shaper: &shaper)
    }

    /// Starts with a layout of the text that is there already, for instance one made on several threads.
    public init(_ text: StyledText, layout: TextLayout) {
        precondition(layout.paragraphs[layout.paragraphs.count &- 1].range.upperBound == text.count, "The layout is of another text.")
        self.text = text; self.layout = layout
    }

    /// Finds new lines for another width.
    public mutating func resize(to width: Float) { resize { $0.resize(to: width, shaper: &$1) } }
    /// Finds new lines in a way of one's own.
    package mutating func resize(_ how: (inout TextLayout, inout TextShaper) -> Void) { how(&layout, &shaper); goal = nil }

    /// Where to draw the insertion point.
    public var caret: Caret { layout.caret(at: selected.head) }
    /// Where to scroll to so that the caret can be seen, after typing or moving.
    /// - Parameter margin: How much to show around it.
    public func scrolled(from offset: LayoutPoint, width: Double, height: Double, margin: Double = 0) -> LayoutPoint {
        layout.scrolled(from: offset, toShow: caret.frame, width: width, height: height, margin: margin)
    }
    /// What to draw behind selected text.
    public var selectedAreas: [LayoutRect] { layout.selection(selected.range) }
    public var selectedText: StyledText { text[selected.range] }

    // MARK: - Editing

    /// Types text in the place of what is selected.
    public mutating func insert(_ string: String) {
        let s = isSingleLine ? Self.oneLine(string) : string
        if markedRange == nil, selected.isEmpty, s == "\n" || startsLists && s == " ", changesList(on: s) { return }
        if markedRange != nil { replaceMarked(with: s); markedRange = nil; endStep(); return }
        var new = StyledText(s, typingStyle ?? style(for: selected.range), paragraph: paragraph(at: selected.range.lowerBound))
        if s.isEmpty { new = text[0..<0] }
        let isTyping = selected.isEmpty && s.unicodeScalars.count <= 2
        // Undoing takes back a word at a time.
        let startsWord = s.utf8.first.map { $0 > 0x20 } ?? false, at = selected.range.lowerBound
        if !isTyping || s == "\n" || startsWord && at > 0 && text.utf8[at &- 1] <= 0x20 { canJoin = false }
        replace(selected.range, with: new)
        canJoin = isTyping && s != "\n"
    }

    /// Puts text with its own looks in the place of what is selected.
    public mutating func insert(_ new: StyledText) {
        unmark()
        canJoin = false
        replace(selected.range, with: isSingleLine ? StyledText(Self.oneLine(new.string(0..<new.count)), new.style(at: 0)) : new)
        canJoin = false
    }

    /// Deletes what is selected or, if that is nothing, up to the next or previous boundary.
    public mutating func delete(_ movement: TextMovement = .character, forward: Bool = false) {
        unmark()
        var range = selected.range
        let isStep = range.isEmpty
        if isStep, !forward, paragraph(at: range.lowerBound).list != nil, range.lowerBound == selectedParagraphs.lowerBound {
            // The bullet goes before the line break does.
            restyleParagraphs { $0.list = nil }
            return
        }
        if isStep {
            let at = range.lowerBound
            if forward {
                var end = layout.offset(movement, after: at)
                // At the end of a line that ends there, its separator is what is left to delete.
                if end == at { end = layout.offset(.character, after: at) }
                range = at..<max(at, end)
            } else {
                var start = movement == .character ? startOfLetter(before: at) : layout.offset(movement, before: at)
                if start == at { start = layout.offset(.character, before: at) }
                range = min(start, at)..<at
            }
        }
        if range.isEmpty { return }
        if !isStep || movement != .character || text.utf8[range].contains(0x0A) { canJoin = false }
        let style = text.style(at: range.lowerBound)
        replace(range, with: text[0..<0])
        // Typing goes on in the style of what was deleted.
        if !isStep { typingStyle = style }
        canJoin = isStep && movement == .character
    }

    /// Replaces any part of the text. The selection stays with the text it is on.
    public mutating func replaceText(in range: Range<Int>, with new: StyledText) {
        let s = selected
        unmark()
        canJoin = false
        replace(range, with: new)
        func moved(_ p: TextPosition) -> TextPosition {
            p.offset <= range.lowerBound ? p : TextPosition(p.offset >= range.upperBound ? p.offset &+ new.count &- range.count : range.lowerBound &+ new.count)
        }
        selected = TextSelection(anchor: moved(s.anchor), head: moved(s.head))
        endStep()
    }

    /// Changes how the selection looks or, if nothing is selected, what is typed next.
    public mutating func restyle(_ change: (inout TextStyle) -> Void) {
        let range = selected.range
        if range.isEmpty {
            var s = typingStyle ?? style(for: range)
            change(&s)
            typingStyle = s
            return
        }
        rework(range) { $0.restyle(range, change) }
    }

    /// Changes the paragraphs that the selection touches.
    public mutating func restyleParagraphs(_ change: (inout ParagraphStyle) -> Void) {
        let range = selectedParagraphs
        rework(range) { $0.restyleParagraphs(range, change) }
    }

    /// What typing a line break or a space does to lists. Returns whether that was all.
    private mutating func changesList(on s: String) -> Bool {
        let at = selected.head.offset, range = selectedParagraphs, start = range.lowerBound
        if s == "\n" {
            // An empty item goes a level up, and from the outermost out of the list.
            guard let list = paragraph(at: start).list, at == start, start == range.upperBound || text.utf8[start] == 0x0A else { return false }
            restyleParagraphs { if list.level > 0 { $0.list = list; $0.list!.level &-= 1 } else { $0.list = nil } }
            return true
        }
        guard paragraph(at: start).list == nil, 1...4 ~= at &- start else { return false }
        let typed = text.string(start..<at), marker: ListMarker
        if typed == "-" || typed == "*" { marker = .bullet() }
        else if typed.hasSuffix(".") || typed.hasSuffix(")"), let n = Int(typed.dropLast()), n >= 0 { marker = ListMarker(.decimal, suffix: String(typed.suffix(1))); }
        else { return false }
        group { me in
            me.replace(start..<at, with: me.text[0..<0])
            me.restyleParagraphs { $0.list = marker; $0.list!.start = Int(typed.dropLast()) ?? 1 }
        }
        return true
    }

    /// Moves list items in or out. Other paragraphs get tabs at the start of each selected line, or lose that many.
    public mutating func indent(by amount: Int = 1) {
        if text.paragraphs.values.contains(where: { $0.list != nil }), paragraph(at: selectedParagraphs.lowerBound).list != nil {
            restyleParagraphs { if $0.list != nil { $0.list!.level = max(0, $0.list!.level &+ amount) } }
            return
        }
        let range = selectedParagraphs
        var starts = [range.lowerBound]
        for i in range where text.utf8[i] == 0x0A && i &+ 1 < range.upperBound { starts.append(i &+ 1) }
        group { me in
            for at in starts.reversed() {
                var end = at
                while end < me.text.count, end &- at < -amount, me.text.utf8[end] == 9 { end &+= 1 }
                if amount > 0 { me.replaceText(in: at..<at, with: StyledText(String(repeating: "\t", count: amount), me.text.style(at: at), paragraph: me.paragraph(at: at))) }
                else if end > at { me.replaceText(in: at..<end, with: me.text[0..<0]) }
            }
        }
    }

    // MARK: - Input methods

    /// Shows text that an input method is working on, in the place of what it showed before. `selection` is counted from
    /// the start of that text; the caret goes to its end otherwise.
    public mutating func mark(_ string: String, selection part: Range<Int>? = nil) {
        if markedRange == nil {
            canJoin = false
            markedRange = selected.range
            if groupDepth == 0 { isGrouping = false }
        }
        replaceMarked(with: isSingleLine ? Self.oneLine(string) : string)
        guard let range = markedRange else { return }
        if range.isEmpty { unmark(); return }
        if let part { selected = TextSelection(range.lowerBound &+ part.lowerBound..<range.lowerBound &+ part.upperBound) }
    }

    /// Accepts the marked text as it is.
    public mutating func unmark() {
        guard let range = markedRange else { return }
        markedRange = nil
        // Nothing is left of an input that was called off.
        if groupDepth == 0, isGrouping, range.isEmpty, past.last?.edits.first?.old.count == 0 { past.removeLast() }
        endStep()
    }

    private mutating func replaceMarked(with s: String) {
        guard let range = markedRange else { return }
        let base = typingStyle ?? style(for: range)
        replace(range, with: s.isEmpty ? text[0..<0] : StyledText(s, base, paragraph: paragraph(at: range.lowerBound)))
        markedRange = range.lowerBound..<range.lowerBound &+ s.utf8.count
    }

    // MARK: - History

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    @discardableResult
    public mutating func undo() -> Bool {
        unmark()
        guard let step = past.popLast() else { return false }
        for e in step.edits.reversed() { apply(e.at..<e.at &+ e.new.count, e.old, e.last?.old) }
        finish(step.before)
        future.append(step)
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        unmark()
        guard let step = future.popLast() else { return false }
        for e in step.edits { apply(e.at..<e.at &+ e.old.count, e.new, e.last?.new) }
        finish(step.after)
        past.append(step)
        return true
    }

    /// Makes everything done in `body` one step to undo.
    public mutating func group(_ body: (inout TextEditor) -> Void) {
        if groupDepth == 0 { canJoin = false; isGrouping = false }
        groupDepth &+= 1
        body(&self)
        groupDepth &-= 1
        if groupDepth == 0 { endStep() }
    }

    private mutating func finish(_ s: TextSelection) { selected = s; endStep(); typingStyle = nil; goal = nil }
    private mutating func endStep() { if groupDepth == 0 { canJoin = false; isGrouping = false } }

    private mutating func apply(_ range: Range<Int>, _ new: StyledText, _ last: ParagraphStyle? = nil) {
        var change = text.replace(range, with: new)
        if let last { change = change.followed(by: text.restyleParagraphs(text.count..<text.count) { $0 = last }) }
        layout.update(to: text, change, shaper: &shaper)
    }

    private mutating func replace(_ range: Range<Int>, with new: StyledText) {
        let old = text[range], before = selected, had = text.hasEmptyEnd, last = paragraph(at: text.count)
        if old.count == 0, new.count == 0 { return }
        apply(range, new)
        selected = TextSelection(TextPosition(range.lowerBound &+ new.count))
        note(Edit(at: range.lowerBound, old: old, new: new, last: had || text.hasEmptyEnd ? (last, paragraph(at: text.count)) : nil), before)
        goal = nil; typingStyle = nil
    }

    private mutating func rework(_ range: Range<Int>, _ change: (inout StyledText) -> TextChange) {
        let old = text[range], s = selected, last = paragraph(at: text.count)
        canJoin = false
        let c = change(&text)
        layout.update(to: text, c, shaper: &shaper)
        note(Edit(at: range.lowerBound, old: old, new: text[range], last: text.hasEmptyEnd ? (last, paragraph(at: text.count)) : nil), s)
        selected = s
        if let last = past.indices.last { past[last].after = s }
        endStep()
    }

    private mutating func note(_ edit: Edit, _ before: TextSelection) {
        future = []
        let isGroup = groupDepth > 0 || markedRange != nil
        if isGroup ? isGrouping : canJoin, let last = past.indices.last {
            past[last].edits.append(edit); past[last].after = selected
        } else {
            past.append(Step(edits: [edit], before: before, after: selected))
            if past.count > historyLimit { past.removeFirst(past.count &- historyLimit) }
        }
        isGrouping = isGroup
    }

    // MARK: - Moving

    public mutating func selectAll() { select(TextSelection(anchor: TextPosition(0), head: TextPosition(text.count))) }

    /// Moves the caret as an arrow key does. With `movement`, it goes to the next word, or the end of the line, on that side.
    /// `extending` takes the end of the selection along.
    public mutating func move(_ direction: VisualDirection, by movement: TextMovement = .character, extending: Bool = false) {
        unmark()
        let isAcross = direction == .up || direction == .down, isVertical = layout.options.isVertical
        var goal = self.goal, to: TextPosition
        if isAcross != isVertical || movement == .character {
            if !extending, !selected.isEmpty, isAcross == isVertical {
                // To the edge of the selection on that side.
                let a = layout.caret(at: selected.anchor), b = layout.caret(at: selected.head)
                let x = isVertical ? a.frame.y : a.frame.x, y = isVertical ? b.frame.y : b.frame.x
                let isBack = direction == .left || direction == .up
                let first = a.line == b.line ? x < y : (selected.anchor.offset < selected.head.offset) != layout.lines[a.line].isRightToLeft
                select(TextSelection(first == isBack ? selected.anchor : selected.head))
                return
            }
            if isAcross != isVertical, movement != .character {
                let isBack = direction == .up || direction == .right
                to = isBack ? TextPosition(layout.offset(movement, before: selected.head.offset)) : TextPosition(layout.offset(movement, after: selected.head.offset))
            } else { to = layout.move(selected.head, direction, goal: &goal) }
        } else {
            let line = layout.lines[layout.line(at: selected.head)]
            let isForward = (direction == .right || direction == .down) != line.isRightToLeft
            to = position(movement, forward: isForward)
        }
        select(TextSelection(anchor: extending ? selected.anchor : to, head: to))
        self.goal = goal
    }

    /// Moves the caret on in the order of the text.
    public mutating func move(_ movement: TextMovement, forward: Bool, extending: Bool = false) {
        unmark()
        let to = position(movement, forward: forward)
        select(TextSelection(anchor: extending ? selected.anchor : to, head: to))
    }

    private func position(_ movement: TextMovement, forward: Bool) -> TextPosition {
        let at = selected.head
        if movement == .line {
            let line = layout.lines[layout.line(at: at)]
            if !forward { return TextPosition(line.range.lowerBound) }
            let p = layout.paragraphs[line.paragraph].whole, end = min(line.scalars.upperBound, p.contentEnd)
            return TextPosition(p.offsets[end], isUpstream: end < p.contentEnd)
        }
        return TextPosition(forward ? layout.offset(movement, after: at.offset) : layout.offset(movement, before: at.offset))
    }

    // MARK: - Pointing

    /// Puts the caret at a point; two clicks select a word, and three a paragraph. `extending` keeps the start of the selection.
    public mutating func click(atX x: Double, y: Double, count: Int = 1, extending: Bool = false) {
        unmark()
        let at = layout.position(atX: x, y: y)
        if extending { select(TextSelection(anchor: selected.anchor, head: at)); clicked = selected.anchor.offset..<selected.anchor.offset; granularity = .character; return }
        granularity = count >= 3 ? .paragraph : count == 2 ? .word : .character
        clicked = unit(at)
        select(granularity == .character ? TextSelection(at) : TextSelection(clicked))
    }

    /// Takes the selection to a point, by whole words or paragraphs if it began with two or three clicks.
    public mutating func drag(toX x: Double, y: Double) {
        let at = layout.position(atX: x, y: y), start = clicked, u = unit(at)
        let isBack = u.lowerBound < start.lowerBound
        let head = granularity == .character ? at : TextPosition(isBack ? u.lowerBound : max(u.upperBound, start.upperBound))
        select(TextSelection(anchor: TextPosition(isBack ? start.upperBound : start.lowerBound), head: head))
    }

    private func unit(_ at: TextPosition) -> Range<Int> {
        switch granularity {
        case .word:
            // The end of a line belongs to the word before it.
            layout.word(at: at.isUpstream || at.offset == text.count ? max(0, at.offset &- 1) : at.offset)
        case .paragraph: layout.paragraphs[layout.paragraphIndex(at: at.offset)].range
        default: at.offset..<at.offset
        }
    }

    // MARK: - Helpers

    private mutating func select(_ s: TextSelection) {
        unmark()
        func inside(_ p: TextPosition) -> TextPosition { TextPosition(min(max(0, p.offset), text.count), isUpstream: p.isUpstream) }
        selected = TextSelection(anchor: inside(s.anchor), head: inside(s.head))
        endStep()
        goal = nil; typingStyle = nil
    }

    private var selectedParagraphs: Range<Int> {
        let r = selected.range, last = layout.paragraphIndex(at: r.isEmpty ? r.upperBound : r.upperBound &- 1)
        return layout.paragraphs[layout.paragraphIndex(at: r.lowerBound)].range.lowerBound..<layout.paragraphs[last].range.upperBound
    }

    private func paragraph(at offset: Int) -> ParagraphStyle { text.paragraphs.values[text.paragraphs.index(at: offset)] }

    /// How text looks that replaces a range: like what it replaces, or like what is before it in its paragraph.
    private func style(for range: Range<Int>) -> TextStyle {
        let at = range.lowerBound
        var s = text.style(at: range.isEmpty && at > 0 && text.utf8[at &- 1] != 0x0A ? at &- 1 : min(at, max(0, text.count &- 1)))
        s.box = nil
        return s
    }

    /// Where a backspace deletes from. Marks go one at a time, as they were typed; what is typed as one goes as one.
    private func startOfLetter(before at: Int) -> Int {
        let start = layout.offset(.character, before: at)
        guard at &- start > 1, start < at else { return start }
        let scalars = Array(text.string(start..<at).unicodeScalars)
        guard scalars.count > 1, let last = scalars.last else { return start }
        // Emoji and the like, Hangul, and pairs of carriage return and line feed.
        let isWhole = scalars.contains {
            SegmentationProperties($0.value).isExtendedPictographic || 0x1F1E6...0x1F1FF ~= $0.value || 0x1100...0x11FF ~= $0.value || 0xFE00...0xFE0F ~= $0.value || $0.value == 0x20E3 || $0.value < 0x20
        }
        return isWhole ? start : at &- UTF8.width(last)
    }

    private static func oneLine(_ s: String) -> String {
        let breaks: [Unicode.Scalar] = ["\n", "\r", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}"]
        if !s.unicodeScalars.contains(where: { breaks.contains($0) }) { return s }
        var out = "", last: Unicode.Scalar = " "
        for c in s.unicodeScalars {
            if !(c == "\n" && last == "\r") { out.unicodeScalars.append(breaks.contains(c) ? " " : c) }
            last = c
        }
        return out
    }
}
