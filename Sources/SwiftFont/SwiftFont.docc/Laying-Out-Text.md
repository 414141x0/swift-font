# Laying out text

Break paragraphs into lines, and do it again quickly when something changes.

## Overview

A `StyledText` is a string with styles; a `TextLayout` puts it into lines:

```swift
var text = StyledText("Hello, ", TextStyle(font))
text.append("world", TextStyle(bold))
text.append("!")

let layout = TextLayout(text, width: 300)
layout.height
layout.forEachGlyph { glyph in … }
```

Styles can also be written into the text. What the elements mean is up to you:

```swift
let marked = try StyledText(markup: "Hello, <b>world</b>!", TextStyle(font)) { element, style in
    if element.name == "b" { style = TextStyle(bold) }
}
```

`ParagraphStyle` has the alignment, tabs, indents, spacing and ways to break lines:

```swift
var style = ParagraphStyle(.justified, wrapping: .optimal)
style.hyphenators = [.system(for: "en")].compactMap { $0 }
```

- `LineWrapping.greedy` fills each line. It is the quickest.
- `LineWrapping.optimal` chooses all line ends of a paragraph together, for even spaces.
- `LineWrapping.balanced` makes lines about equally long, as for headings.

### Lists

A paragraph with a `ListMarker` gets a bullet or a number, and room for it. Numbers go up by themselves, at each level:

```swift
text.restyleParagraphs(0..<text.count) { $0.list = ListMarker(.decimal) }
```

There are number systems for many languages, and `CounterStyle` makes others. `TextLayout.markers()` tells where they are.

### Capitals and letter case

`TextStyle.capitals` has small capitals, drawn smaller where the font has none. `TextStyle.letterCase` changes how letters are shown and leaves the text alone.

### Markup

Styles can be written into the text:

```swift
let marked = try AttributedText(markup: "<span size='large' foreground='#c00'>Big</span> and <b>bold</b>", TextAttributes(font), in: .system)
```

### Turned text

`LayoutOptions.isVertical` has lines that run down. In them, `TextStyle.orientation` says whether Latin stands upright, lies on its side, or whether all scripts run down the line.

`TextStyle.gravity` turns characters about on any line: `.north` puts them on their head. For lines that run up, or a layout that is turned as a whole, give the side that is down in the end to `LayoutOptions.gravity`, and turn the drawing:

```swift
var options = LayoutOptions()
options.gravity = .west                       // a quarter to the left makes these stand upright
let spine = TextLayout(text, options: options, shaper: &shaper)
```

### Changes

Shaping takes most of the time, and it doesn't depend on the width. Keep a `TextShaper` and the layout, and only what has to be is done again:

```swift
var shaper = TextShaper()
var layout = TextLayout(text, width: 300, shaper: &shaper)
layout.resize(to: 280, shaper: &shaper)                 // shapes nothing

let change = text.replace(5..<6, with: ";")
layout.update(to: text, change, shaper: &shaper)        // shapes the words around the change
```

For a text of many megabytes, `ShaperPool` puts all processors to work: `TextLayout(text, width: 300, shapers: pool)`, and `resize(to: 280, shapers: pool)`.

Places in a layout are `Double`s, so that line 1,000,000 is as exact as the first. What draws takes the layout's corner as a `LayoutPoint` and goes on from there in `Float`s.

### Text in shapes

A `Framesetter` fills any path, around others if you like, line by line:

```swift
var setter = Framesetter(AttributedText(string, TextAttributes(font)))
let frame = setter.frame(in: Path(Rect2D(minX: 0, minY: 0, maxX: 300, maxY: 400)))
```

A `Typesetter` leaves it to you where each line goes and how wide it is.
