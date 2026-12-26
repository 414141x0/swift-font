// FontLayout/LayoutCache.swift
// Remembers layouts, for programs that draw everything anew each frame.

import FontCore
import FontParser
import FontShaper
import FontUnicode

/// Ask it for the same text every frame and it is laid out once. If only the width changes, lines are broken again but
/// nothing is shaped.
public struct LayoutCache: ~Copyable {
    private struct Key: Hashable {
        let text: StyledText
        let options: LayoutOptions
        let hash: Int
        init(_ text: StyledText, _ options: LayoutOptions) {
            self.text = text; self.options = options
            var h = Hasher()
            h.combine(text.utf8)
            for (start, s) in zip(text.styles.starts, text.styles.values) {
                h.combine(start); h.combine(s.size); h.combine(s.tag); h.combine(s.features); h.combine(s.language)
                h.combine(s.fonts.sizing)
                for f in s.fonts.fonts { h.combine(ObjectIdentifier(f)) }
            }
            h.combine(options.isVertical); h.combine(options.maximumLines); h.combine(options.maximumHeight)
            hash = h.finalize()
        }
        func hash(into h: inout Hasher) { h.combine(hash) }
        static func == (a: Key, b: Key) -> Bool { a.hash == b.hash && a.options == b.options && a.text.isSame(as: b.text) }
    }
    private struct Variant { var width: Float; var layout: TextLayout; var frame: UInt64 }

    private var shaper = TextShaper()
    private var entries: [Key: [Variant]] = [:]
    private var frame: UInt64 = 0
    /// How many frames a layout is kept without being asked for.
    public var patience: UInt64 = 60

    public init() {}

    /// How many layouts there are.
    public var count: Int { entries.values.reduce(0) { $0 &+ $1.count } }

    public mutating func layout(_ text: StyledText, width: Float = .infinity, options: LayoutOptions = LayoutOptions()) -> TextLayout {
        let key = Key(text, options)
        guard let i = entries.index(forKey: key) else {
            let layout = TextLayout(text, width: width, options: options, shaper: &shaper)
            entries[key] = [Variant(width: width, layout: layout, frame: frame)]
            return layout
        }
        if let k = entries.values[i].firstIndex(where: { $0.width == width }) {
            entries.values[i][k].frame = frame
            return entries.values[i][k].layout
        }
        var layout = entries.values[i][0].layout
        layout.resize(to: width, shaper: &shaper)
        // While someone drags a window's edge, each width is wanted only once.
        if let old = entries.values[i].firstIndex(where: { $0.frame != frame }) { entries.values[i][old] = Variant(width: width, layout: layout, frame: frame) }
        else { entries.values[i].append(Variant(width: width, layout: layout, frame: frame)) }
        return layout
    }

    public mutating func layout(_ text: String, _ style: TextStyle, paragraph: ParagraphStyle = ParagraphStyle(), width: Float = .infinity) -> TextLayout {
        layout(StyledText(text, style, paragraph: paragraph), width: width)
    }

    /// Call once per frame. Forgets what hasn't been used for some time.
    public mutating func nextFrame() {
        frame &+= 1
        // Looking at everything each time would cost more than it saves.
        guard frame % 16 == 0, frame > patience else { return }
        let oldest = frame &- patience
        var kept: [Key: [Variant]] = [:]
        kept.reserveCapacity(entries.count)
        for (key, variants) in entries {
            let v = variants.filter { $0.frame >= oldest }
            if !v.isEmpty { kept[key] = v }
        }
        entries = kept
    }

    public mutating func removeAll() { entries = [:] }
}

extension StyledText {
    /// Whether both look the same. Fallbacks of the font lists are taken to be the same if the fonts are.
    func isSame(as other: StyledText) -> Bool {
        guard utf8 == other.utf8, styles.starts == other.styles.starts, paragraphs.starts == other.paragraphs.starts,
              paragraphs.values == other.paragraphs.values else { return false }
        for (a, b) in zip(styles.values, other.styles.values) {
            if !a.isSame(as: b) { return false }
        }
        return true
    }
}
