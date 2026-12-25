# ``FontCore``

Tags, points, numbers and errors that all other modules share.

## Overview

Bytes of a font are read through ``FontBytes``, which checks every access and gives zero past the end, so damaged fonts can do no harm.

## Topics

### Names and numbers

- ``Tag``
- ``GlyphID``
- ``F2Dot14``

### Geometry

- ``Point2D``
- ``Rect2D``
- ``AffineTransform2D``
- ``ColorRGBA``

### Reading

- ``FontBytes``
- ``FontCursor``

### Errors

- ``FontError``
