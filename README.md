# SwiftFont

Fonts and text in Swift, from the bytes of a font file to pixels. It finds fonts, shapes text, lays out paragraphs, edits them and draws them, on the CPU or the GPU. It is written from scratch, and uses neither the system's text engine nor its graphics.

```swift
import SwiftFont

let font = Font("Avenir Next", size: 48)!

// Glyphs
let run = font.shape("Hello, AV!", features: ["-liga", "ss01"])
run.advance.x

// Paragraphs
var text = StyledText("Hello, ", TextStyle(font))
text.append("world", TextStyle(font.withVariation([.wght: 700])))
let layout = TextLayout(text, width: 300)

// Pixels
var cache = GlyphCache()
var bitmap = Bitmap(width: 300, height: 100, filledWith: [1, 1, 1, 1])
bitmap.draw(layout, with: &cache)
let png = PNG.encode(bitmap)
```

## What it does

- **Fonts**: OpenType, TrueType, CFF and CFF2, variable fonts, collections, Type 1, WOFF and WOFF2, Apple's own tables, colour in all its forms, Incremental Font Transfer
- **Shaping**: all scripts of OpenType, and Apple's `morx` and `kerx`
- **Unicode**: text in two directions, scripts, lines, words, sentences and letters; words in Thai, Lao, Khmer and Burmese
- **Layout**: optimal and balanced line breaking, justification, hyphenation, lists, small capitals, markup, tabs, vertical and turned text, ruby, columns, text around shapes, truncation
- **Looks**: letters of other fonts as high as those of the first, quotes and round letters that stand a little outside so that edges look straight, and lines, blocks and Braille that meet from cell to cell, at any line height
- **Editing**: selection, typing, input methods, undo; a letter typed into a long paragraph shapes only the words around it
- **Long texts**: 50 MB open in a second, take about ten times their size in memory with every glyph in place, and get another width within a frame
- **Drawing**: hinting, automatic hinting, distance fields, PNG, JPEG, TIFF, SVG and PDF, glyph atlases and outlines on the GPU
- **Smaller fonts**: subsets, single instances of variable fonts, WOFF and WOFF2, and fonts split for Incremental Font Transfer
- **New fonts**: from outlines and OpenType feature files to a font, with axes, kerning, ligatures, marks, colours, formulas and hints
- **Choosing fonts**: like the system, or by the rules in `fonts.conf` files
- **For existing code**: Core Text's functions under their own names (`FontCoreText`), also those that aren't in Apple's headers but that WebKit needs, drawing into the contexts of [swift-cg](https://github.com/414141x0/swift-cg); a C interface (`FontCABI`), and `swift-shape` for the command line

The core modules compile as Embedded Swift with strict memory safety and contain no unsafe code; `Tools/audit.sh` checks that. The parts that talk to the system or to C are the exception.

## How fast

On an Apple M4 Pro, on one core unless it says otherwise:

| | ms |
|---|--:|
| From the bytes of Roboto to the glyphs of a line | 0.014 |
| Shaping an English book, 88,500 glyphs | 2.2 |
| Shaping a Persian book in Amiri, 74,000 glyphs | 9.8 |
| Shaping a Persian book in Gulzar, one of the most complex fonts | 79 |
| Laying out 10 MB of English, on all cores | 40 |
| Laying out 10 MB in nine languages, on all cores | 200 |
| Another width for these, on all cores | 1.3 and 2.2 |
| Fitting the 51,715 glyphs of STHeiti to pixels with their own programs | 200 |
| A subset of Roboto with Latin | 0.05 |

[swift-font-demo](https://github.com/414141x0/swift-font-demo) is an editor made with it, with scenes that try its limits.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-font.git", .upToNextMinor(from: "0.5.6"))
```

and `.product(name: "SwiftFont", package: "swift-font")` to the target. Needs Swift 6.4 and macOS 27. `FontGPU`, `FontCoreText` and the other modules are products of their own.

The guide is in `Sources/SwiftFont/SwiftFont.docc`: [shaping](Sources/SwiftFont/SwiftFont.docc/Shaping-Text.md), [layout](Sources/SwiftFont/SwiftFont.docc/Laying-Out-Text.md), [drawing](Sources/SwiftFont/SwiftFont.docc/Drawing-Text.md), [editing](Sources/SwiftFont/SwiftFont.docc/Editing-Text.md), [smaller fonts](Sources/SwiftFont/SwiftFont.docc/Making-Fonts-Smaller.md), [new fonts](Sources/SwiftFont/SwiftFont.docc/Making-Fonts.md), [rules for choosing fonts](Sources/SwiftFont/SwiftFont.docc/Choosing-Fonts-by-Rules.md), and what to use [coming from Core Text](Sources/SwiftFont/SwiftFont.docc/Coming-from-Core-Text.md). In Xcode, choose Product > Build Documentation.

## Working on it

```sh
swift build
swift test
Tools/audit.sh path/to/swiftc    # of a toolchain from swift.org
```

- Many tests read fonts, texts and cases from `Tests/Samples`, which isn't part of the repository because of its size. Without it they are skipped.
- To change [swift-simd](https://github.com/414141x0/swift-simd), [swift-cg](https://github.com/414141x0/swift-cg) or [swift-gpu](https://github.com/414141x0/swift-gpu) along with this package, clone it into `Local/` and run `swift package edit swift-simd --path Local/swift-simd`.
- Files named `Generated…` aren't edited by hand. Those with properties of characters come from the scripts in `Tools/unicode`.

## Licence

MIT, see [LICENSE](LICENSE). Some tables were made from data of others; [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) has the notices that come with it.
