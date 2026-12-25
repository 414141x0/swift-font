# ``FontParser``

Font files and what is in them.

## Overview

A ``FontFace`` takes OpenType, TrueType, WOFF, WOFF2, collections of them, and Type 1 fonts, which it turns into OpenType. Everything else looks into its tables.

## Topics

### Files

- ``FontFace``
- ``FontFile``
- ``IncrementalFont``
- ``ResourceFork``

### Characters and names

- ``CharacterMap``
- ``GlyphNames``
- ``FontName``

### Shapes

- ``GlyphOutlines``
- ``GlyphOutliner``
- ``OutlineSink``
- ``OutlineBounds``
- ``BitmapStrikes``

### Measurements

- ``FontMetrics``
- ``AdvanceTable``
- ``VariationAxis``
- ``ItemVariations``

### Compression

- ``Brotli``
- ``Inflate``
