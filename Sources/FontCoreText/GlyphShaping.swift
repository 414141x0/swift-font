// FontCoreText/GlyphShaping.swift
// Shaping for those who have their own characters, glyphs and advances, and lay out lines themselves.

import CG
import FontCore
import FontShaper
import FontText
import FontUnicode
import Sync

/// What shaping needs room for, kept from one text to the next, so that shaping allocates nothing.
private struct Desk: ~Copyable {
    var buffer = ShapeBuffer(), characters = UniqueArray<UInt32>(), out = UniqueArray<PlacedGlyph>()
    /// How much further than the font's own glyph each one moves the pen, as whoever calls has it.
    var more = UniqueArray<CGFloat>()
}
private let desks = PerCore<Desk> { Desk() }

/// Applies the font's rules to glyphs that belong to the characters `chars`, one for each UTF-16 unit, all in one direction.
///
/// Glyphs that differ from the font's own for their character are kept, unless a rule replaces them, and so is what the advances have more than the font's. A glyph of 0 is
/// looked up. Afterwards the glyphs are in the order in which they stand on the line, and `indexes` tells which character each belongs to. A character that has become a part
/// of another's glyph has the glyph 0xFFFF, which is empty.
///
/// The arrays get longer or shorter if there are more or fewer glyphs than characters. `handler` hears of each such change: a range with a positive length for glyphs that
/// have been put there, and one with a negative length, counted from its end, for glyphs that have gone.
@discardableResult
public func CTFontShapeGlyphs(_ font: CTFont, _ glyphs: inout [CGGlyph], _ advances: inout [CGSize], _ origins: inout [CGPoint], _ indexes: inout [CFIndex], _ chars: [UniChar],
                              _ count: CFIndex, _ options: CTFontShapeOptions, _ language: String?, _ handler: ((CFRange) -> Void)? = nil) -> CGSize {
    let count = min(max(0, count), chars.count, glyphs.count, advances.count), f = font.font
    if count == 0 { return .zero }
    f.face.withShaping { font in
        desks.withFirstFree { $0.shape(f, font, &glyphs, &advances, &origins, &indexes, chars.span.extracting(first: count), options, language, handler) }
    }
    return .zero
}

extension Desk {
    mutating func shape(_ f: Font, _ font: borrowing ShapingFont, _ glyphs: inout [CGGlyph], _ advances: inout [CGSize], _ origins: inout [CGPoint], _ indexes: inout [CFIndex],
                        _ chars: Span<UniChar>, _ options: CTFontShapeOptions, _ language: String?, _ handler: ((CFRange) -> Void)?) {
        let count = chars.count, isBackward = options.contains(.rightToLeft), k = f.size / Float(f.unitsPerEm)
        characters.removeAll(); out.removeAll(); more.removeAll()
        // Where each character starts, as soon as there is one that takes two units.
        var places: [Int] = [], i = 0
        while i < count {
            let c = UInt32(chars[i]), isPair = c & 0xFC00 == 0xD800 && i + 1 < count && chars[i + 1] & 0xFC00 == 0xDC00
            if isPair, places.isEmpty { places = Array(0..<i) }
            if isPair || !places.isEmpty { places.append(i) }
            characters.append(isPair ? 0x10000 + (c & 0x3FF) << 10 + UInt32(chars[i + 1] & 0x3FF) : c)
            i += isPair ? 2 : 1
        }
        let wide = k * f.matrix.xx
        font.horizontalAdvances(of: glyphs.span.extracting(first: count)) { [advances] in more.append(advances[$0].width - CGFloat(Float($1) * wide)) }

        var features = f.features
        if !options.contains(.withKerning) { features += [FontFeature(.kern, 0), FontFeature(.vkrn, 0)] }
        buffer.clusterLevel = .characters
        buffer.options = options.contains(.withClusterComposition) ? .removeDefaultIgnorables : [.doNotCompose, .preserveDefaultIgnorables]
        let language = language.map { LanguageTag($0) } ?? .none
        if let run = ScriptItemizer.onlyRun(in: characters.span) {
            add(run, f, font, glyphs.span, places, k, features, isBackward, language)
        } else {
            let runs = ScriptItemizer.runs(in: characters.span)
            for r in runs.indices { add(runs[isBackward ? runs.count - 1 - r : r], f, font, glyphs.span, places, k, features, isBackward, language) }
        }

        let n = characters.count
        if n < count { handler?(CFRange(location: count, length: n - count)) }
        // Nearly always there is one glyph for each character.
        if !isOneForEach(places, isBackward: isBackward) {
            showWhatIsHidden(&out, places.isEmpty ? Array(0..<n) : places, count, isBackward: isBackward)
            if let handler, out.count > n {
                var seen = [Bool](repeating: false, count: count)
                for k in 0..<out.count { let i = out[k].index; if seen[i] { handler(CFRange(location: k, length: 1)) }; seen[i] = true }
            }
        }
        replace(&glyphs, count) { CGGlyph(truncatingIfNeeded: $0.glyph.rawValue) }
        replace(&advances, count) { $0.advance }
        replace(&origins, count) { $0.origin }
        replace(&indexes, count) { $0.index }
    }

    /// Shapes characters of one script and puts their glyphs after the others.
    private mutating func add(_ run: ScriptRun, _ f: Font, _ font: borrowing ShapingFont, _ glyphs: Span<CGGlyph>, _ places: [Int], _ k: Float, _ features: [FontFeature],
                              _ isBackward: Bool, _ language: LanguageTag) {
        buffer.clear()
        font.face.withCharacterMap { map in
            for i in run.range {
                let at = places.isEmpty ? i : places[i], g = UInt32(glyphs[at]), c = characters[i], cluster = UInt32(truncatingIfNeeded: at)
                if g == 0 || g == map.glyph(c) { buffer.add(scalar: c, cluster: cluster) } else { buffer.add(scalar: c, cluster: cluster, glyph: GlyphID(rawValue: g)) }
            }
        }
        if run.range.count < characters.count {
            // Letters join over the borders of runs.
            let start = run.range.lowerBound, end = run.range.upperBound
            let before = (0..<min(5, start)).map { characters[start - 1 - $0] }, after = (end..<min(end + 5, characters.count)).map { characters[$0] }
            buffer.setContext(before: before.span, after: after.span)
        }
        buffer.direction = isBackward ? .rightToLeft : .leftToRight; buffer.script = run.script; buffer.language = language
        buffer.shape(with: font, features: features)
        let infos = buffer.infos, positions = buffer.positions, first = out.count
        out.reserveCapacity(first + infos.count)
        for i in infos.indices {
            let p = positions[i]
            out.append(PlacedGlyph(glyph: infos[i].glyphID, index: Int(infos[i].cluster), advance: CGSize(width: CGFloat(Float(p.xAdvance) * k), height: CGFloat(Float(p.yAdvance) * k)),
                                   origin: CGPoint(x: CGFloat(Float(p.xOffset) * k), y: CGFloat(Float(p.yOffset) * k))))
        }
        do { var all = out.mutableSpan; spreadKerning(&all, from: first, f) }
        for i in first..<out.count where out[i].glyph.rawValue == UInt32(glyphs[out[i].index]) { out[i].advance.width += more[out[i].index] }
    }

    private func isOneForEach(_ places: [Int], isBackward: Bool) -> Bool {
        let n = characters.count
        if out.count != n { return false }
        for i in 0..<n {
            let c = isBackward ? n - 1 - i : i
            if out[i].index != (places.isEmpty ? c : places[c]) { return false }
        }
        return true
    }
    private func replace<T>(_ a: inout [T], _ count: Int, _ new: (borrowing PlacedGlyph) -> T) {
        let old = min(count, a.count)
        if out.count != old { a.replaceSubrange(..<old, with: (0..<out.count).map { new(out[$0]) }); return }
        var to = a.mutableSpan
        for i in 0..<old { to[i] = new(out[i]) }
    }
}

/// Characters without a glyph follow the one before them in the text, which they have become a part of.
private func showWhatIsHidden(_ out: inout UniqueArray<PlacedGlyph>, _ places: [Int], _ count: Int, isBackward: Bool) {
    // The place after the last glyph of the nearest character before, for each.
    var last = [Int](repeating: -1, count: count), at = -1
    let shown = out.indices.map { out[isBackward ? out.count - 1 - $0 : $0] }
    for (k, g) in shown.enumerated() { last[g.index] = k }
    let hidden = places.filter { last[$0] < 0 }
    if hidden.isEmpty { return }
    for i in 0..<count { if last[i] >= 0 { at = last[i] }; last[i] = at }
    let waiting = hidden.map { (after: last[$0], index: $0) }.sorted { ($0.after, $0.index) < ($1.after, $1.index) }
    var next = 0
    out.removeAll()
    for k in -1..<shown.count {
        if k >= 0 { out.append(shown[k]) }
        while next < waiting.count, waiting[next].after == k { out.append(PlacedGlyph(glyph: GlyphID(rawValue: 0xFFFF), index: waiting[next].index)); next += 1 }
    }
    if isBackward { for i in 0..<out.count / 2 { out.swapAt(i, out.count - 1 - i) } }
}

/// A glyph, the character it stands for, how far it moves the pen, and how far it is from where the pen is.
struct PlacedGlyph {
    var glyph: GlyphID, index: Int
    var advance = CGSize.zero, origin = CGPoint.zero
}

/// Where a rule moves a glyph and all that follow, we say that the glyph is away from the pen and moves it that much further. Core Text lets the glyph before move the pen
/// instead, except for marks, which are away from the pen and don't move it. The glyphs are in the same places either way.
func spreadKerning(_ glyphs: inout MutableSpan<PlacedGlyph>, from start: Int = 0, _ font: Font) {
    var i = start
    while i < glyphs.count, glyphs[i].origin.x == 0 { i += 1 }
    if i >= glyphs.count { return }
    // Tables for kerning only move glyphs along the line. In `GPOS` a glyph can be away from the pen for other reasons.
    let isKerned = font.file.hasTable(.kerx) || !font.file.hasTable(.gpos)
    var owed: CGFloat = 0
    while i < glyphs.count {
        let own = CGFloat(font.advance(of: glyphs[i].glyph)), x = glyphs[i].origin.x
        if x != 0, isKerned && own != 0 || abs(x - (glyphs[i].advance.width - own)) < 0.001 { owed += x; glyphs[i].origin.x = 0; glyphs[i].advance.width -= x }
        if abs(owed) < 0.001 { owed = 0 } else if own == 0 || i == start { glyphs[i].origin.x += owed } else { glyphs[i - 1].advance.width += owed; owed = 0 }
        i += 1
    }
    if owed != 0 { glyphs[glyphs.count - 1].advance.width += owed }
}
