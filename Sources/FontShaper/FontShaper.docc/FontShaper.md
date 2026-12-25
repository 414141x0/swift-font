# ``FontShaper``

From characters to positioned glyphs, by the rules of the font.

## Overview

Load a ``ShapingFace`` once and share it. Make a ``ShapingFont`` for each place on its axes, fill a ``ShapeBuffer`` with text, and shape:

```swift
let face = try ShapingFace(data: file), font = ShapingFont(face)
var buffer = ShapeBuffer()
buffer.addUTF8(text.span)
buffer.shape(with: font, features: ["-liga"])
for i in 0..<buffer.count { buffer.infos[i].glyphID; buffer.positions[i].xAdvance }
```

Positions are in font units unless the font has another scale. Each thread needs a buffer of its own; the rest can be shared.

## Topics

### Fonts

- ``ShapingFace``
- ``ShapingFont``
- ``SyntheticStyle``
- ``CharacterCoverage``

### Shaping

- ``ShapeBuffer``
- ``ShapePlan``
- ``FontFeature``
- ``LanguageTag``
- ``ClusterLevel``

### Results

- ``GlyphInfo``
- ``GlyphPosition``
- ``GlyphFlags``
- ``GlyphExtents``
