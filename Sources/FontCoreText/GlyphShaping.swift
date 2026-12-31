// FontCoreText/GlyphShaping.swift
// Shaping for those who have their own characters, glyphs and advances, and lay out lines themselves.

import CG
import FontCore
import FontShaper
import FontText
import FontUnicode
import Sync

/// What shaping needs room for, kept from one text to the next.
private struct Desk: ~Copyable {
    var buffer = ShapeBuffer(), characters: [UInt32] = [], out: [PlacedGlyph] = []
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
    desks.withFirstFree { shape(f, f.face.shaping, &glyphs, &advances, &origins, &indexes, chars, count, options, language, handler, &$0.buffer, &$0.characters, &$0.out) }
    return .zero
}
private func shape(_ f: Font, _ shaping: borrowing ShapingFont, _ glyphs: inout [CGGlyph], _ advances: inout [CGSize], _ origins: inout [CGPoint], _ indexes: inout [CFIndex], _ chars: [UniChar],
                   _ count: Int, _ options: CTFontShapeOptions, _ language: String?, _ handler: ((CFRange) -> Void)?, _ buffer: inout ShapeBuffer, _ characters: inout [UInt32], _ out: inout [PlacedGlyph]) {
    let isBackward = options.contains(.rightToLeft)
    var i = 0
    characters.removeAll(keepingCapacity: true); out.removeAll(keepingCapacity: true)
    // Where each character starts, as soon as there is one that takes two units.
    var places: [Int] = []
    while i < count {
        let c = UInt32(chars[i]), isPair = c & 0xFC00 == 0xD800 && i + 1 < count && chars[i + 1] & 0xFC00 == 0xDC00
        if isPair, places.isEmpty { places = Array(0..<i) }
        if isPair || !places.isEmpty { places.append(i) }
        characters.append(isPair ? 0x10000 + (c & 0x3FF) << 10 + UInt32(chars[i + 1] & 0x3FF) : c)
        i += isPair ? 2 : 1
    }
    func place(_ i: Int) -> Int { places.isEmpty ? i : places[i] }

    var features = f.features
    if !options.contains(.withKerning) { features += [FontFeature(.kern, 0), FontFeature(.vkrn, 0)] }
    let runs = ScriptItemizer.runs(in: characters.span), k = f.size / Float(f.unitsPerEm), extra = shaping.tracking
    for r in runs.indices {
        let run = runs[isBackward ? runs.count - 1 - r : r]
        buffer.clear()
        buffer.clusterLevel = .characters
        buffer.options = options.contains(.withClusterComposition) ? .removeDefaultIgnorables : [.doNotCompose, .preserveDefaultIgnorables]
        shaping.face.withCharacterMap { map in
            for i in run.range {
                let at = place(i), g = UInt32(glyphs[at]), cluster = UInt32(truncatingIfNeeded: at)
                if g == 0 || g == map.glyph(characters[i]) { buffer.add(scalar: characters[i], cluster: cluster) }
                else { buffer.add(scalar: characters[i], cluster: cluster, glyph: GlyphID(rawValue: g)) }
            }
        }
        if runs.count > 1 {
            // Letters join over the borders of runs.
            let before = Array(characters[max(0, run.range.lowerBound - 5)..<run.range.lowerBound].reversed()), after = Array(characters[run.range.upperBound...].prefix(5))
            buffer.setContext(before: before.span, after: after.span)
        }
        buffer.direction = isBackward ? .rightToLeft : .leftToRight; buffer.script = run.script; buffer.language = language.map { LanguageTag($0) } ?? .none
        buffer.shape(with: shaping, features: features)
        let infos = buffer.infos, positions = buffer.positions, first = out.count
        for i in infos.indices {
            let p = positions[i]
            out.append(PlacedGlyph(glyph: infos[i].glyphID, index: Int(infos[i].cluster), advance: CGSize(width: CGFloat(Float(p.xAdvance) * k), height: CGFloat(Float(p.yAdvance) * k)),
                                   origin: CGPoint(x: CGFloat(Float(p.xOffset) * k), y: CGFloat(Float(p.yOffset) * k))))
        }
        spreadKerning(&out, from: first, f)
        for i in first..<out.count where out[i].glyph.rawValue == UInt32(glyphs[out[i].index]) {
            out[i].advance.width += advances[out[i].index].width - CGFloat(Float(shaping.horizontalAdvance(of: out[i].glyph.rawValue) &+ extra) * k * f.matrix.xx)
        }
    }

    let n = characters.count
    if n < count { handler?(CFRange(location: count, length: n - count)) }
    // Nearly always there is one glyph for each character.
    if out.count != n || !out.indices.allSatisfy({ out[$0].index == place(isBackward ? n - 1 - $0 : $0) }) {
        showWhatIsHidden(&out, (0..<n).map(place), count, isBackward: isBackward)
        if let handler, out.count > n {
            var seen = [Bool](repeating: false, count: count)
            for (k, g) in out.enumerated() { if seen[g.index] { handler(CFRange(location: k, length: 1)) }; seen[g.index] = true }
        }
    }
    func replace<T>(_ a: inout [T], _ new: (PlacedGlyph) -> T) {
        let old = min(count, a.count)
        if out.count == old { for i in 0..<old { a[i] = new(out[i]) } } else { a.replaceSubrange(..<old, with: out.map(new)) }
    }
    replace(&glyphs) { CGGlyph(truncatingIfNeeded: $0.glyph.rawValue) }; replace(&advances) { $0.advance }; replace(&origins) { $0.origin }; replace(&indexes) { $0.index }
}

/// Characters without a glyph follow the one before them in the text, which they have become a part of.
private func showWhatIsHidden(_ out: inout [PlacedGlyph], _ places: [Int], _ count: Int, isBackward: Bool) {
    // The place after the last glyph of the nearest character before, for each.
    var last = [Int](repeating: -1, count: count), at = -1
    let shown = isBackward ? Array(out.reversed()) : out
    for (k, g) in shown.enumerated() { last[g.index] = k }
    let hidden = places.filter { last[$0] < 0 }
    if hidden.isEmpty { return }
    for i in 0..<count { if last[i] >= 0 { at = last[i] }; last[i] = at }
    let waiting = hidden.map { (after: last[$0], index: $0) }.sorted { ($0.after, $0.index) < ($1.after, $1.index) }
    var next = 0
    out.removeAll(keepingCapacity: true)
    for k in -1..<shown.count {
        if k >= 0 { out.append(shown[k]) }
        while next < waiting.count, waiting[next].after == k { out.append(PlacedGlyph(glyph: GlyphID(rawValue: 0xFFFF), index: waiting[next].index)); next += 1 }
    }
    if isBackward { out.reverse() }
}

/// A glyph, the character it stands for, how far it moves the pen, and how far it is from where the pen is.
struct PlacedGlyph {
    var glyph: GlyphID, index: Int
    var advance = CGSize.zero, origin = CGPoint.zero
}

/// Where a rule moves a glyph and all that follow, we say that the glyph is away from the pen and moves it that much further. Core Text lets the glyph before move the pen
/// instead, except for marks, which are away from the pen and don't move it. The glyphs are in the same places either way.
func spreadKerning(_ glyphs: inout [PlacedGlyph], from start: Int = 0, _ font: Font) {
    if !glyphs[start...].contains(where: { $0.origin.x != 0 }) { return }
    // Tables for kerning only move glyphs along the line. In `GPOS` a glyph can be away from the pen for other reasons.
    let isKerned = font.file.hasTable(.kerx) || !font.file.hasTable(.gpos)
    var owed: CGFloat = 0
    for (i, natural) in zip(start..., font.advances(of: glyphs[start...].map(\.glyph))) {
        let own = CGFloat(natural), x = glyphs[i].origin.x
        if x != 0, isKerned && own != 0 || abs(x - (glyphs[i].advance.width - own)) < 0.001 { owed += x; glyphs[i].origin.x = 0; glyphs[i].advance.width -= x }
        if abs(owed) < 0.001 { owed = 0; continue }
        if own == 0 || i == start { glyphs[i].origin.x += owed } else { glyphs[i - 1].advance.width += owed; owed = 0 }
    }
    if owed != 0 { glyphs[glyphs.count - 1].advance.width += owed }
}
