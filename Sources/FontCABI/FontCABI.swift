// FontCABI/FontCABI.swift
// What `swiftfont.h` declares. C's pointers come as numbers, and what is behind them is copied: see `memory.h`.

import CFontABI
import FontCore
import FontUnicode
import FontParser
import FontShaper
import Synchronization

/// The fonts that C knows by their numbers.
private let faces = Mutex((last: UInt64(0), alive: [UInt64: ShapingFace]()))
private func face(_ number: UInt64) -> ShapingFace? { faces.withLock { $0.alive[number] } }

/// The same for Swift, with what C gets.
public enum FontCABIBridge {
    public static func metrics(for face: FontFace) -> SFFontMetrics? {
        let m = FontMetrics(face)
        return SFFontMetrics(units_per_em: UInt16(clamping: face.unitsPerEm), num_glyphs: UInt16(clamping: face.glyphCount),
                             ascender: Int16(m.ascender), descender: Int16(m.descender), line_gap: Int16(m.lineGap))
    }

    public static func shapeUTF8(face: ShapingFace, bytes: Span<UInt8>) -> [SFShapedGlyph] {
        var buffer = ShapeBuffer(capacity: bytes.count)
        buffer.addUTF8(bytes)
        buffer.guessSegmentProperties()
        buffer.shape(with: ShapingFont(face))
        var out: [SFShapedGlyph] = []
        let infos = buffer.infos, positions = buffer.positions
        out.reserveCapacity(infos.count)
        for i in 0..<infos.count {
            out.append(SFShapedGlyph(
                glyph_id: infos[i].codepoint,
                cluster: infos[i].cluster,
                x_advance: positions[i].xAdvance,
                y_advance: positions[i].yAdvance,
                x_offset: positions[i].xOffset,
                y_offset: positions[i].yOffset
            ))
        }
        return out
    }
}

@_cdecl("sf_face_create")
public func sf_face_create(_ bytes: UInt, _ count: Int, _ index: UInt32) -> UInt64 {
    guard bytes != 0, count > 0 else { return 0 }
    var data = [UInt8](repeating: 0, count: count)
    do { var span = data.mutableSpan, to = span.mutableBytes; sf_take(bytes, &to) }
    guard let made = try? FontFace(data: data, index: Int(index)) else { return 0 }
    let face = ShapingFace(made)
    return faces.withLock { $0.last += 1; $0.alive[$0.last] = face; return $0.last }
}

@_cdecl("sf_face_destroy")
public func sf_face_destroy(_ number: UInt64) { _ = faces.withLock { $0.alive.removeValue(forKey: number) } }

@_cdecl("sf_face_get_metrics")
public func sf_face_get_metrics(_ number: UInt64, _ out: UInt) -> Bool {
    guard out != 0, let face = face(number), let m = FontCABIBridge.metrics(for: face.font) else { return false }
    sf_give(out, [m].span.bytes)
    return true
}

@_cdecl("sf_shape_utf8")
public func sf_shape_utf8(_ number: UInt64, _ text: UInt, _ count: Int, _ out: UInt, _ room: Int) -> Int32 {
    guard let face = face(number), count >= 0, room >= 0, text != 0 || count == 0 else { return -1 }
    var bytes = [UInt8](repeating: 0, count: count)
    do { var span = bytes.mutableSpan, to = span.mutableBytes; sf_take(text, &to) }
    let shaped = FontCABIBridge.shapeUTF8(face: face, bytes: bytes.span)
    sf_give(out, shaped.span.extracting(first: room).bytes)
    return Int32(clamping: shaped.count)
}
