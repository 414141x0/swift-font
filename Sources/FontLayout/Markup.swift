// FontLayout/Markup.swift
// Styles written into the text, as `<b>` or whatever else you like.

/// The start of a marked part of a text, such as `<c name="sea">`.
public struct MarkupElement: Equatable, Sendable {
    public var name: String
    public var attributes: [(name: String, value: String)] = []
    package init(name: String) { self.name = name }

    public subscript(attribute: String) -> String? { attributes.first { $0.name == attribute }?.value }
    public static func == (a: MarkupElement, b: MarkupElement) -> Bool {
        a.name == b.name && a.attributes.count == b.attributes.count && zip(a.attributes, b.attributes).allSatisfy { $0.name == $1.name && $0.value == $1.value }
    }

    /// Reads marked-up text, and calls `append` with each piece of it and the style that `change` made of the styles around it.
    package static func read<Style>(_ markup: String, _ style: Style, _ change: (MarkupElement, inout Style) throws(MarkupError) -> Void, append: (String, Style) -> Void) throws(MarkupError) {
        var outer: [Style] = [], style = style
        try read(markup) { e throws(MarkupError) in outer.append(style); try change(e, &style) } end: { style = outer.removeLast() } text: { append($0, style) }
    }

    /// Reads marked-up text, and calls `start` and `end` for each element and `text` for what is between them.
    package static func read(_ markup: String, start begin: (MarkupElement) throws(MarkupError) -> Void, end: () -> Void, text append: (String) -> Void) throws(MarkupError) {
        let s = Array(markup.utf8)
        var p = 0, open: [String] = [], text: [UInt8] = []
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || 0x09...0x0D ~= c }
        func skipSpaces() { while p < s.count, isSpace(s[p]) { p &+= 1 } }
        func take(_ c: UInt8) -> Bool { if p < s.count, s[p] == c { p &+= 1; return true }; return false }
        func name() throws(MarkupError) -> String {
            let start = p
            while p < s.count, !isSpace(s[p]), !"<>/='\"&".utf8.contains(s[p]) { p &+= 1 }
            if p == start { throw MarkupError(offset: p) }
            return String(decoding: s[start..<p], as: UTF8.self)
        }
        /// What stands at `p`, or what the entity there stands for.
        func character(_ out: inout [UInt8]) throws(MarkupError) {
            guard s[p] == 0x26 else { out.append(s[p]); p &+= 1; return }
            let start = p
            while p < s.count, s[p] != 0x3B, p &- start < 12 { p &+= 1 }
            let entity = String(decoding: s[(start &+ 1)..<p], as: UTF8.self)
            guard take(0x3B) else { throw MarkupError(offset: start) }
            switch entity {
            case "amp": out.append(0x26)
            case "lt": out.append(0x3C)
            case "gt": out.append(0x3E)
            case "quot": out.append(0x22)
            case "apos": out.append(0x27)
            default:
                let isHex = entity.utf8.starts(with: "#x".utf8)
                guard entity.utf8.first == 0x23, let v = UInt32(entity.dropFirst(isHex ? 2 : 1), radix: isHex ? 16 : 10), v != 0, let u = Unicode.Scalar(v) else { throw MarkupError(offset: start) }
                out.append(contentsOf: String(Character(u)).utf8)
            }
        }
        func flush() {
            if !text.isEmpty { append(String(decoding: text, as: UTF8.self)) }
            text = []
        }
        func skip(_ mark: String) -> Bool { let n = mark.utf8.count; if s[p...].starts(with: mark.utf8) { p &+= n; return true }; return false }
        /// Goes behind the next `mark`, and returns where it was.
        func skip(past mark: String) throws(MarkupError) -> Int {
            let start = p
            while p < s.count { let at = p; if skip(mark) { return at }; p &+= 1 }
            throw MarkupError(offset: start)
        }
        while p < s.count {
            guard s[p] == 0x3C else { try character(&text); continue }
            let start = p
            // What XML files have besides elements.
            if skip("<!--") { _ = try skip(past: "-->"); continue }
            if skip("<?") { _ = try skip(past: "?>"); continue }
            if skip("<![CDATA[") { let first = p, last = try skip(past: "]]>"); text += s[first..<last]; continue }
            if skip("<!") {
                var depth = 0
                while p < s.count, s[p] != 0x3E || depth > 0 { depth &+= s[p] == 0x5B ? 1 : s[p] == 0x5D ? -1 : 0; p &+= 1 }
                p &+= 1
                continue
            }
            flush()
            p &+= 1
            if take(0x2F) {
                let n = try name()
                skipSpaces()
                guard take(0x3E), open.popLast() == n else { throw MarkupError(offset: start) }
                end()
                continue
            }
            var element = MarkupElement(name: try name())
            skipSpaces()
            while p < s.count, s[p] != 0x3E, s[p] != 0x2F {
                let n = try name()
                skipSpaces()
                guard take(0x3D) else { throw MarkupError(offset: p) }
                skipSpaces()
                guard p < s.count, s[p] == 0x22 || s[p] == 0x27 else { throw MarkupError(offset: p) }
                let quote = s[p]
                var value: [UInt8] = []
                p &+= 1
                while p < s.count, s[p] != quote { try character(&value) }
                guard take(quote) else { throw MarkupError(offset: start) }
                element.attributes.append((n, String(decoding: value, as: UTF8.self)))
                skipSpaces()
            }
            let isEmpty = take(0x2F)
            guard take(0x3E) else { throw MarkupError(offset: start) }
            do throws(MarkupError) { try begin(element) } catch { throw MarkupError(offset: start) }
            if isEmpty { end() } else { open.append(element.name) }
        }
        flush()
        if !open.isEmpty { throw MarkupError(offset: s.count) }
    }
}

/// Something is wrong with marked-up text.
public struct MarkupError: Error, Equatable, Sendable {
    /// Where, as an offset into the UTF-8 of the markup.
    public var offset: Int
    public init(offset: Int) { self.offset = offset }
}

extension StyledText {
    /// Reads text with styles written into it.
    ///
    ///     let text = try StyledText(markup: "Hello, <b>world</b> &amp; <c id='2'>all</c>", TextStyle(font)) { element, style in
    ///         switch element.name {
    ///         case "b": style.fonts = FontCascade(bold)
    ///         case "c": style.tag = Int(element["id"] ?? "") ?? 0
    ///         default: break
    ///         }
    ///     }
    ///
    /// What the elements mean is up to you. They can be inside each other and have to be closed. `&lt;`, `&gt;`, `&amp;`, `&quot;`, `&apos;` and
    /// numbers such as `&#x2014;` stand for characters.
    public init(markup: String, _ style: TextStyle, paragraph: ParagraphStyle = ParagraphStyle(), _ change: (MarkupElement, inout TextStyle) -> Void) throws(MarkupError) {
        self.init("", style, paragraph: paragraph)
        try MarkupElement.read(markup, style, change) { append($0, $1) }
    }
}
