# Drawing text

Pixels, documents or the GPU.

## Overview

The shortest way to pixels is a `Bitmap` and a `GlyphCache`, which keeps glyphs that were drawn before:

```swift
var cache = GlyphCache()
var bitmap = Bitmap(width: 300, height: 100, filledWith: [1, 1, 1, 1])
bitmap.draw(layout, with: &cache)
let file = PNG.encode(bitmap)
```

Into a drawing with shapes and pictures, a layout goes with the context of `CG`, a part of swift-cg:

```swift
context.draw(layout, at: SIMD2(20, 40), with: &cache)
```

Colours belong to you: give styles a `tag`, and say what each of them looks like.

```swift
bitmap.draw(layout, color: { tag in palette[tag] }, with: &cache)
```

### Documents

`TextPainter` draws shapes into anything that is a `PaintSink`: a `Canvas` of pixels, an `SVGWriter` or a `PDFWriter`.

```swift
var painter = TextPainter()
var pdf = PDFWriter(width: 595, height: 842)
painter.draw(layout, at: LayoutPoint(x: 50, y: 50), into: &pdf)
let file = pdf.document()
```

Fonts in colour work in all of them, whether they are made of layers, gradients, SVG or pictures.

### The GPU

`TextRenderer` in the module `FontGPU` draws on any `GPUDevice` of the package swift-gpu. Small glyphs are copied from a texture; large ones are drawn right from their outlines, sharp at any size.

```swift
import FontGPU
import GPUMetal

var gpu = try MetalDevice()
var renderer = try TextRenderer(&gpu)

renderer.begin()
renderer.add(layout, color: { _ in [0, 0, 0, 1] })
let draws = try renderer.commands(width: 300, height: 100, with: &gpu)
```

Of a long text, draw only the lines that can be seen. Finding them takes no time, however long the text is:

```swift
let lines = layout.lines(in: LayoutRect(x: 0, y: 5000, width: 300, height: 100))
renderer.add(layout, lines: lines, at: LayoutPoint(x: 0, y: -5000), color: { _ in [0, 0, 0, 1] })
```
