# Coming from Core Text

The same ideas, as Swift values.

## Overview

| Core Text | SwiftFont |
|---|---|
| `CTFontCreateWithName(name, size, nil)` | `Font(name, size: size)` |
| `CTFontGetAscent(font)` | `font.ascent` |
| `CTFontCreateCopyWithAttributes(font, size, nil, nil)` | `font.withSize(size)` |
| `CTFontCreateCopyWithSymbolicTraits(…)` | `font.withTraits(.bold, mask: .bold, in: .system)` |
| `CTFontCreateForString(font, string, range)` | `font.font(for: string)` |
| `CTFontCreatePathForGlyph(font, glyph, nil)` | `font.path(of: glyph)` |
| `CTFontDescriptorCreateWithAttributes(…)` | `FontDescriptor(family:style:)` and its properties |
| `CTLineCreateWithAttributedString(string)` | `Line(text)` |
| `CTLineGetStringIndexForPosition(line, point)` | `line.index(at: x)` |
| `CTLineCreateTruncatedLine(…)` | `line.truncated(to: width)` |
| `CTTypesetterSuggestLineBreak(setter, start, width)` | `setter.lineBreak(from: start, width: width)` |
| `CTFramesetterCreateFrame(setter, range, path, nil)` | `setter.frame(in: path)` |
| `CTRunGetGlyphs`, `CTRunGetPositions` | `run.glyphs`, `run.positions`, `run.forEachGlyph` |

Three things differ:

- **Offsets into text are in UTF-8**, not UTF-16.
- **Attributes are properties** of `TextAttributes` and `ParagraphStyle` instead of keys in a dictionary.
- **Drawing goes into a `PaintSink`**, not into a `CGContext`.

### Without changing your code

The module `FontCoreText` has the functions of Core Text under their own names, with UTF-16 offsets, and with attributed strings, contexts, paths and colours that work like those of Foundation and Core Graphics but need neither. Replace

```swift
import CoreText
```

with

```swift
import FontCoreText
```

To draw into a view or a window of the system, make a `CGImage` of the context's pixels: see `CG` in the package swift-cg.

### For a browser

Also there are the functions that aren't in Apple's headers but that WebKit is built on: fonts of the interface and its text styles (`CTFontDescriptorCreateForUIType`, `CTFontDescriptorCreateWithTextStyle`), the generic families of CSS (`CTFontDescriptorCreateForCSSFamily`), fonts for characters that a font doesn't have (`CTFontCreateForCharactersWithLanguage`), shaping for those who lay out lines themselves (`CTFontShapeGlyphs`), text that comes in pieces (`CTLineCreateWithUniCharProvider`), colour glyphs, and fonts from the net (`CTFontManagerCreateMemorySafeFontDescriptorFromData`).

Arrays take the place of pointers, and grow by themselves: the handler of `CTFontShapeGlyphs` only hears where glyphs were added or removed. These things are different on purpose or because a font is missing:

- A variable font has one PostScript name, not one for each weight.
- Apple's emoji are as large as the font's size says. Core Text draws them larger below 26 points.
- Fonts that Apple keeps outside its font folders, such as PingFang, aren't found. Hiragino Sans GB takes its place.
- The language for composition of a paragraph style is kept but has no effect, nor have a font's palettes and tracks in descriptors.

After fonts were installed or removed, call `CTFontManagerEnableAllUserFonts` or `SystemFonts.shared.refresh()`. A `CTFont` leads to the font it is made of with its property `font`.

### What Core Text can't do

- Lay text out again after a change without starting from nothing: `TextLayout.update`
- Edit: `TextEditor`
- Choose all line ends of a paragraph together, and hyphenate: `ParagraphStyle`
- Write subsets, single instances, SVG and PDF: `FontSubsetter`, `SVGWriter`, `PDFWriter`
- Draw glyphs on the GPU from their outlines: `FontGPU`
