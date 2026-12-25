# Making fonts

Turn outlines into a font file, with all that modern fonts can do.

## Overview

A `FontDesign` holds glyphs by name. A glyph has a width, a path, and the characters that lead to it:

```swift
var design = FontDesign("Sticks")
design.glyphs = [GlyphDesign("I", characters: ["I"], advance: 300) { path in
    path.addRect(Rect2D(minX: 100, minY: 0, maxX: 200, maxY: 700))
}]
let file = try design.build()
let sticks = try TextFont(data: file)
```

What has to be in a file but isn't in the design is made up: names, heights, a box for missing characters.

`design.outlines` chooses the kind of curves. For `.trueType`, cubic curves are replaced by quadratic ones that are at most one unit away, the same number in all masters; for `.postScript`, they stay. PostScript outlines get hints from the stems and heights that are found in them, and what glyphs have in common is written once. Both take time; `design.fitsOutlines = false` and `design.sharesOutlines = false` leave them out while you try things. If you know better, say it: `GlyphDesign.hints` has the stems of a glyph, where along the path they take turns, and which spaces between them are to stay alike; `design.stems` has the heights and thicknesses of the whole font.

### Shapes that change

Add axes, and say what a glyph looks like elsewhere. What is in between follows. Any number can have other values too:

```swift
var design = FontDesign("Sticks")
design.axes = [DesignAxis(.wght, "Weight", 400...900, default: 400, places: [.init(400, "Regular"), .init(900, "Black")])]

let light = GlyphShape(advance: 300, path: Path(Rect2D(minX: 100, minY: 0, maxX: 200, maxY: 700)))
let heavy = GlyphShape(advance: 400, path: Path(Rect2D(minX: 60, minY: 0, maxX: 340, maxY: 700)))
design.glyphs = [GlyphDesign("I", characters: ["I"], light, others: [[.wght: 900]: heavy])]
design.kerning = [Kerning(["I"], ["I"], DesignNumber(-20, [[.wght: 900]: -10]))]
```

The outlines of one glyph must have the same lines and curves everywhere. Each axis along which it changes needs an outline at its end; beyond the last one there is no change left.

Parts of a glyph can be somewhere else in the design space than the glyph itself. A stroke with an axis for its length, for instance, can serve many characters:

```swift
design.glyphs += [GlyphDesign("two", characters: ["二"], GlyphShape(advance: 1000, parts: [
    GlyphPart("stroke", .translation(dx: 100, dy: 600), at: ["LONG": 300]),
    GlyphPart("stroke", .translation(dx: 50, dy: 50), at: ["LONG": 800]),
]))]
```

That goes into a `VARC` table. Programs that don't know it get the outlines, put together. A part can also be there only in some of the design space: `GlyphPart("serif", dx: 40, dy: 0, if: .axis(.wght, 400...900))`. Conditions can be joined with `.all`, `.any` and `.not`; the outlines for other programs have the parts that are there at the default.

### Marks and ligatures

Marks find their place by anchors. A letter has `top`, a mark that goes there `_top`; ligatures have `top_1` and `top_2`; letters that join hold on to each other with `entry` and `exit`. The rules for that are made for you:

```swift
let a = GlyphDesign("a", characters: ["a"], advance: 500, anchors: ["top": Point2D(x: 250, y: 520)]) { $0.addEllipse(center: Point2D(x: 250, y: 250), rx: 200, ry: 250) }
let acute = GlyphDesign("acute", characters: ["\u{301}"], advance: 0, anchors: ["_top": Point2D(x: 0, y: 600)]) { $0.addRect(Rect2D(minX: -30, minY: 600, maxX: 30, maxY: 720)) }
```

All other rules are in `features`:

```swift
design.features = [
    LayoutFeature(.liga, .join([["f", "i"]: "f_i"])),
    LayoutFeature("ss01", .replace(["a": "a.alt"]), name: "Round a"),
    LayoutFeature(.calt, .inContext([ContextRule(before: [["T"]], [["a"]], [.init(at: 0, GlyphLookup(.replace(["a": "a.alt"])))])])),
]
```

A feature holds for all scripts, unless it names some.

### Feature files

Many designers write rules in OpenType feature files. They can be added as they are:

```swift
try design.addFeatures("""
    feature liga { sub f i by f_i; } liga;
    feature kern { pos T a -40; } kern;
    """)
```

All of the format is there: contexts, marks, languages, names for features, numbers that vary, conditions, and tables such as `OS/2` and `STAT`. If something is wrong, `FeatureFileError` has the line. `include:` gives the text of other files that the file asks for.

Kerning and anchors of the design go on to work, so a rule that is in both counts twice.

### Colours

```swift
let yellow = ColorRGBA(r: 255, g: 210, b: 0)
design.glyphs[0].color = .layers([.glyph("face", .solid(.color(yellow))), .glyph("eyes", .solid(.text))])
```

`ColorDesign` also has gradients, movements and blending, and its numbers can change with the axes. Glyphs can have PNG `pictures` or an `svg` document instead.

### Fonts that are there already

`FontDesign(_:)` starts from another font. Its rules stay as they are if you add glyphs at the end only:

```swift
var changed = FontDesign(font.file)
changed.family = "Mine"
changed.glyphs[36].shape.advance += 20
let mine = try changed.build()
```

Type 1 fonts can be opened like all others. Their kerning is in an AFM file, which `addMetrics` reads:

```swift
var old = FontDesign(font.file)
old.addMetrics(string)
```

### Making lines fit

`design.justification` tells programs that fit lines which rules to turn on and off, by the names they have in `design.lookups`:

```swift
design.justification = [ScriptJustification("latn", [JustificationStep(shorter: .init(turnsOn: ["tight"]), longer: .init(turnsOn: ["wide"]))])]
```

### For the web

```swift
let packed = try FontFile.woff2(file)
```

### Other tables

`design.math` is for formulas, `design.baselines` for lines that mix scripts, `design.hinting` for TrueType instructions. For anything else, write the table with `TableWriter`, which takes care of offsets, and put it into `design.tables`.
