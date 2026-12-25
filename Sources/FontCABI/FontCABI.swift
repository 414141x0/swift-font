// FontCABI/FontCABI.swift
// Safe Swift 6.4 `@c` ABI exports bridging `CFontABI` (Clang -fbounds-safety) to pure Embedded Swift modules.
// All unsafe pointer conversions are strictly confined to this C-boundary file with local invariants.

import CFontABI
import FontCore
import FontUnicode
import FontParser
import FontShaper

private final class RetainedFaceBox {
    let face: ShapingFace
    init(_ face: FontFace) { self.face = ShapingFace(face) }
}

/// Safe Swift wrapper around C ABI calls for cross-language verification.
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

/// C-callable entry point matching `sf_face_create` in `swiftfont.h`.
/// Safety invariant: `bytes` is validated non-null and copied over `[0..<byteLen]` before returning;
/// pointer never escapes. Returned opaque handle owns a +1 retained `RetainedFaceBox` released by `sf_face_destroy`.
@_cdecl("sf_face_create")
public func sf_face_create(
    _ bytes: UnsafePointer<UInt8>?,
    _ byteLen: Int,
    _ faceIndex: UInt32
) -> UnsafeMutableRawPointer? {
    guard let bytes = unsafe bytes, byteLen > 0 else { return nil }
    var data = Array(repeating: UInt8(0), count: byteLen)
    for i in 0..<byteLen { data[i] = unsafe bytes[i] }
    guard let face = try? FontFace(data: data, index: Int(faceIndex)) else { return nil }
    return unsafe Unmanaged.passRetained(RetainedFaceBox(face)).toOpaque()
}

/// C-callable entry point matching `sf_face_destroy` in `swiftfont.h`.
/// Safety invariant: caller transfers +1 ownership created by `sf_face_create`; null is safely ignored.
@_cdecl("sf_face_destroy")
public func sf_face_destroy(_ raw: UnsafeMutableRawPointer?) {
    guard let raw = unsafe raw else { return }
    unsafe Unmanaged<RetainedFaceBox>.fromOpaque(raw).release()
}

/// C-callable entry point matching `sf_face_get_metrics` in `swiftfont.h`.
/// Safety invariant: `raw` is a live `RetainedFaceBox` and `outMetrics` is non-null writable storage.
@_cdecl("sf_face_get_metrics")
public func sf_face_get_metrics(
    _ raw: UnsafeMutableRawPointer?,
    _ outMetrics: UnsafeMutablePointer<SFFontMetrics>?
) -> Bool {
    guard let raw = unsafe raw, let outMetrics = unsafe outMetrics else { return false }
    let box = unsafe Unmanaged<RetainedFaceBox>.fromOpaque(raw).takeUnretainedValue()
    guard let m = FontCABIBridge.metrics(for: box.face.font) else { return false }
    unsafe (outMetrics.pointee = m)
    return true
}

/// C-callable entry point matching `sf_shape_utf8` in `swiftfont.h`.
/// Safety invariant: `utf8Bytes` is read strictly within `0..<utf8Len`, and `outGlyphs` is written
/// strictly within `0..<min(shaped.count, maxGlyphs)`.
@_cdecl("sf_shape_utf8")
public func sf_shape_utf8(
    _ raw: UnsafeMutableRawPointer?,
    _ utf8Bytes: UnsafePointer<UInt8>?,
    _ utf8Len: Int,
    _ outGlyphs: UnsafeMutablePointer<SFShapedGlyph>?,
    _ maxGlyphs: Int
) -> Int32 {
    guard let raw = unsafe raw, utf8Len >= 0, maxGlyphs >= 0 else { return -1 }
    let box = unsafe Unmanaged<RetainedFaceBox>.fromOpaque(raw).takeUnretainedValue()
    var copy = Array(repeating: UInt8(0), count: utf8Len)
    if let ptr = unsafe utf8Bytes {
        for i in 0..<utf8Len { copy[i] = unsafe ptr[i] }
    }
    let shaped = FontCABIBridge.shapeUTF8(face: box.face, bytes: copy.span)
    if let outPtr = unsafe outGlyphs {
        let count = min(shaped.count, maxGlyphs)
        for i in 0..<count { unsafe (outPtr[i] = shaped[i]) }
    }
    return Int32(clamping: shaped.count)
}
