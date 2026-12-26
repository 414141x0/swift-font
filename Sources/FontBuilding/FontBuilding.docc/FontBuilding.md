# ``FontBuilding``

Makes fonts from nothing.

## Overview

A ``FontDesign`` says what a font looks like and what it can do, with names for glyphs. `build()` turns it into a file.

```swift
var design = FontDesign("Sticks")
design.glyphs = [GlyphDesign("I", characters: ["I"], advance: 300) { path in
    path.addRect(Rect2D(minX: 100, minY: 0, maxX: 200, maxY: 700))
}]
let file = try design.build()
```

Everything else is there when it is needed: axes, kerning, anchors for marks, features, colours, pictures, formulas, instructions, and tables that you write yourself.

## Topics

### Designs

- ``FontDesign``
- ``GlyphDesign``
- ``GlyphShape``
- ``GlyphPart``
- ``PartCondition``
- ``DesignMetrics``
- ``FontDesignError``

### Design space

- ``DesignAxis``
- ``DesignInstance``
- ``DesignNumber``
- ``DesignPoint``
- ``DesignLocation``

### What glyphs do together

- ``Kerning``
- ``LayoutFeature``
- ``GlyphLookup``
- ``GlyphRule``
- ``ContextRule``
- ``GlyphMove``
- ``MarkAnchor``
- ``GlyphPair``

### Feature files

- ``FontDesign/addFeatures(_:include:)``
- ``FeatureFileError``
- ``FontDesign/addMetrics(_:)``

### Colours and pictures

- ``ColorDesign``
- ``DesignColor``
- ``ColorStop``
- ``GlyphPicture``

### More tables

- ``MathDesign``
- ``MathConstant``
- ``ScriptBaselines``
- ``ScriptJustification``
- ``JustificationStep``
- ``HintingDesign``
- ``GlyphHints``
- ``Stem``
- ``SharedStems``
- ``StyleNames``
- ``TranslatedText``
- ``TableField``
- ``TableWriter``

### Cells

- ``FontDesign/cells(_:)``
- ``LetterCell``
