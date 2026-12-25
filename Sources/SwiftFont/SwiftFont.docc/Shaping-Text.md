# Shaping text

Turn a string into glyphs, one run or thousands at a time.

## Overview

Get a font by name, from a file, or from bytes:

```swift
let font = Font("Avenir Next", size: 48)!
let mine = try Font(path: "MyFont.ttf", size: 48, variation: [.wght: 650])
```

Then shape text with it:

```swift
let run = font.shape("Hello, AV!")
for glyph in run.glyphs {
    glyph.id              // which glyph of the font
    glyph.advance.x       // how far it moves the pen
    glyph.offset          // where it goes, relative to the pen
    glyph.textOffset      // which character it is for
}
```

Glyphs come from left to right, also for scripts that are written the other way. `shape` guesses script and direction from the text; say so if you know better:

```swift
font.shape("ı", language: "tr")
font.shape("縦書き", direction: .topToBottom)
font.shape("office 1/2", features: ["-liga", "frac"])
```

### Parts of longer text

Letters of some scripts join their neighbours. To shape a part of a text, pass all of it:

```swift
let text = Array("Hello, AV!".utf16)
font.shape(utf16: text, range: 7..<9)
```

### Many texts

Before a font can be used for a script, its rules have to be put in order. A `ShapeBuffer` remembers that, so use one again and again:

```swift
var buffer = ShapeBuffer()
for word in words { draw(font.shape(word, with: &buffer)) }
```

To go without `Font` altogether, fill a `ShapeBuffer` and call its `shape(with:features:)` with a `ShapingFont`. That is what everything else here does.

### More than one script or font

One call to `shape` is for one script, one direction and one font. A `Line` takes any text, finds the parts, and looks for other fonts where this one lacks characters:

```swift
let line = Line(AttributedText("Hello, مرحبا 👋", TextAttributes(font)))
line.bounds.width
```
