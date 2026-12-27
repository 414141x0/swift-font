#include "caller.h"
#include "swiftfont.h"

int call_from_c(const uint8_t *font, long count) {
    if (sf_face_create(NULL, 10, 0) || sf_face_create((const uint8_t *)"no font at all", 14, 0)) return 1;
    SFFontFaceRef face = sf_face_create(font, (size_t)count, 0);
    if (!face) return 2;
    SFFontMetrics metrics;
    if (!sf_face_get_metrics(face, &metrics) || !metrics.units_per_em || !metrics.num_glyphs) return 3;
    SFShapedGlyph glyphs[5] = {0};
    // Four at most, so the fifth has to stay as it is.
    if (sf_shape_utf8(face, (const uint8_t *)"SwiftFont", 9, glyphs, 4) != 9) return 4;
    if (!glyphs[3].glyph_id || glyphs[3].cluster != 3 || glyphs[3].x_advance <= 0 || glyphs[4].glyph_id || glyphs[4].x_advance) return 5;
    if (sf_shape_utf8(face, NULL, 0, NULL, 0) != 0) return 6;
    sf_face_destroy(face);
    // A number that is no longer one.
    sf_face_destroy(face);
    return sf_face_get_metrics(face, &metrics) || sf_shape_utf8(face, NULL, 0, NULL, 0) != -1 ? 7 : 0;
}
