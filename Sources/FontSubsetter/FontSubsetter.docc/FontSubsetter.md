# ``FontSubsetter``

Writes smaller fonts, and fonts that are loaded piece by piece.

## Overview

```swift
let small = try FontSubsetter.subset(face, SubsetRequest("Hello, world"))
small.data
```

## Topics

### Subsets

- ``FontSubsetter``
- ``SubsetRequest``
- ``AxisLimit``
- ``FontSubset``

### Piece by piece

- ``FontSubsetter/split(_:_:)``
- ``IncrementalRequest``
- ``IncrementalFiles``

### Packing

- ``FontFile/woff2(_:)``
- ``FontFile/woff(_:)``
- ``Deflate``
- ``Brotli/compress(_:after:)``
