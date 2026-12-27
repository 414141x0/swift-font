// CFontABI/include/swiftfont.h
// SwiftFont for C and languages that can call it.

#ifndef SWIFTFONT_H
#define SWIFTFONT_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// How many elements a pointer points to, for compilers that check it.
#if defined(__APPLE__)
  #include <ptrcheck.h>
  #define SF_COUNTED_BY(N) __counted_by(N)
#else
  #define SF_COUNTED_BY(N)
#endif

#ifdef __cplusplus
extern "C" {
#endif

/// The number of a font. 0 is none, and numbers aren't used again, so one that was destroyed does no harm.
typedef uint64_t SFFontFaceRef;

/// Positioned glyph output matching `FontShaper.GlyphInfo` + `GlyphPosition`.
typedef struct SFShapedGlyph {
    uint32_t glyph_id;
    uint32_t cluster;
    int32_t  x_advance;
    int32_t  y_advance;
    int32_t  x_offset;
    int32_t  y_offset;
} SFShapedGlyph;

/// Basic font metrics queried across the C ABI.
typedef struct SFFontMetrics {
    uint16_t units_per_em;
    uint16_t num_glyphs;
    int16_t  ascender;
    int16_t  descender;
    int16_t  line_gap;
} SFFontMetrics;

/// Creates a font from the bytes of a file (TrueType, OpenType, a collection, WOFF or WOFF2), which are copied. Returns 0 if they aren't one.
SFFontFaceRef sf_face_create(const uint8_t* SF_COUNTED_BY(byte_len) bytes, size_t byte_len, uint32_t face_index);

/// Destroys a font face previously created with `sf_face_create`.
void sf_face_destroy(SFFontFaceRef face);

/// Queries core font metrics (`head`, `hhea`, `maxp`). Returns `true` on success.
bool sf_face_get_metrics(SFFontFaceRef face, SFFontMetrics* out_metrics);

/// Shapes a UTF-8 string into `out_glyphs` (up to `max_glyphs`).
/// Returns the total number of shaped glyphs produced (or -1 on error).
int32_t sf_shape_utf8(
    SFFontFaceRef face,
    const uint8_t* SF_COUNTED_BY(utf8_len) utf8_bytes,
    size_t utf8_len,
    SFShapedGlyph* SF_COUNTED_BY(max_glyphs) out_glyphs,
    size_t max_glyphs
);

#ifdef __cplusplus
}
#endif

#endif // SWIFTFONT_H
