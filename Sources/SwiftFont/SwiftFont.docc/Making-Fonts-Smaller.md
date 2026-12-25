# Making fonts smaller

Keep what a text needs, or load fonts piece by piece.

## Overview

`FontSubsetter` writes a new font with only some of the characters. All rules between them stay, so text looks the same:

```swift
var request = SubsetRequest("Hello, world")
request.axes = [(.wght, .pinned(650))]        // one weight instead of all
let small = try FontSubsetter.subset(font.file, request)
small.data
```

To know which glyphs a text could ever need, for instance to draw them ahead of time:

```swift
let glyphs = try FontSubsetter.glyphs(of: font.file, reachableFrom: some)
```

`FontFile.woff2(small.data)` packs a font for the web, and `FontFile.woff(small.data)` for browsers that are too old for that.

### Fonts that grow

Fonts made for Incremental Font Transfer start small and say where to get more. To make one:

```swift
var request = IncrementalRequest(start: "abcdefghijklmnopqrstuvwxyz")
request.axes = [(.wght, .pinned(400))]        // other weights come when they are asked for
let files = try FontSubsetter.split(font.file, request)
files.font                                    // put this
files.patches                                 // and these into one folder
```

Colours and pictures come in parts, too, three unless `request.colorStages` says otherwise. An emoji font of 7 MB then starts with about 10 KB. Put emoji that are used often into the first of `request.groups`, and they share a part.

To use one, loading is up to you:

```swift
var font = try IncrementalFont(data: file)
let needs = IncrementalFont.Needs(text: "Hello")
while true {
    let urls = try font.extend(for: needs)
    if urls.isEmpty { break }
    for url in urls { font.add(try await load(url), from: url) }
}
let face = try FontFace(data: font.data)
```
