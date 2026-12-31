# ``SwiftFont``

Fonts and text, from the bytes of a font file to pixels, with one import.

## Overview

SwiftFont finds fonts, shapes text with them, lays out paragraphs, lets people edit them, and draws the result. It is written in Swift from the ground up, without unsafe code in its core, and it doesn't use the system's text engine.

Start with a string and a font:

```swift
import SwiftFont

let font = Font("Avenir Next", size: 48)!
let run = font.shape("Hello, AV!")
run.advance.x                 // how wide it is, kerning included
font.path(of: run)            // its outlines
```

and go only as deep as you have to:

| To | use |
|---|---|
| show one line, in any mix of scripts | `Line` |
| show many single lines, such as labels | `LineMaker` |
| lay out paragraphs | `TextLayout`, or `Framesetter` for text in shapes |
| let people edit text | `TextEditor` |
| draw text | `Bitmap.draw`, `TextPainter`, or `TextRenderer` on the GPU |
| control each step of shaping | `ShapeBuffer` and `ShapePlan` |
| read or change font files | `FontFace`, `FontSubsetter`, `IncrementalFont` |
| make a font | `FontDesign` |

### Modules

`SwiftFont` stands for all of these modules but the last two. Programs that need less can import single ones; except for `FontSystem` and `FontCoreText`, all work in Embedded Swift.

| Module | What is in it |
|---|---|
| `FontCore`, `FontUnicode` | Basic types; properties of characters, bidirectional text, where text can be divided |
| `FontParser` | Font files and what is in them, also compressed as WOFF and WOFF2 |
| `FontShaper` | From characters to glyphs |
| `FontLayout` | Lines and paragraphs, editing, hyphenation, choosing fonts |
| `FontPhrases` | Words and phrases in languages that don't write spaces |
| `FontText` | `Font`, `Line`, `Typesetter`, `Framesetter`: the ways of Core Text with values instead of references |
| `FontHinting`, `FontGraphics`, `FontDrawing` | Sharp small text, shapes and colours, glyph caches; PNG, JPEG, TIFF, SVG and PDF |
| `FontSubsetter`, `FontBuilding` | Smaller fonts, and new ones |
| `FontRules` | Choosing fonts by rule files (`fonts.conf`) |
| `FontSystem` | Installed fonts, the system's hyphenation, layout on several threads |
| `FontGPU` | Drawing on the GPU |
| `FontCoreText` | Core Text's functions under their own names, for code that uses them. Contexts, paths and colours come from the package swift-cg |

## Topics

### Essentials

- <doc:Shaping-Text>
- <doc:Laying-Out-Text>
- <doc:Drawing-Text>

### More

- <doc:Editing-Text>
- <doc:Making-Fonts-Smaller>
- <doc:Making-Fonts>
- <doc:Choosing-Fonts-by-Rules>
- <doc:Coming-from-Core-Text>
