# ``FontText``

Fonts at a size, lines and frames, in the manner of Core Text.

## Overview

```swift
let line = Line(AttributedText("Hello", TextAttributes(font)))
line.bounds.width
```

Sizes are in points, y points up, and offsets into text are in UTF-8.

## Topics

### Fonts

- ``Font``
- ``FontDescriptor``
- ``FontCollection``
- ``FontSource``
- ``FontTraits``

### Shaping

- ``ShapedText``

### Text

- ``AttributedText``
- ``TextAttributes``
- ``RubyAnnotation``
- ``RunDelegate``

### Layout

- ``Line``
- ``LineMaker``
- ``GlyphRun``
- ``Typesetter``
- ``Framesetter``
- ``Frame``
