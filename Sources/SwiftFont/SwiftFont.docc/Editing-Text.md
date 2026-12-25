# Editing text

What a text field does, without the field.

## Overview

A `TextEditor` holds a text, its layout and a selection. Tell it what the person does, and draw what it has:

```swift
var editor = TextEditor(StyledText("Hello", TextStyle(font)), width: 300)

editor.insert(", world")
editor.move(.left, by: .word, extending: true)
editor.delete()
editor.undo()

editor.layout           // draw this
editor.caret            // and this
editor.selectedAreas    // over these
```

When not everything fits on the screen, `scrolled` says where to go so that the caret can be seen:

```swift
var corner = LayoutPoint.zero
corner = editor.scrolled(from: corner, width: 300, height: 200, margin: 8)
```

It knows about letters made of several characters, text in both directions, groups of typed letters that are undone together, and double clicks:

```swift
editor.click(atX: 120, y: 14, count: 2)
editor.drag(toX: 180, y: 14)
```

### Input methods

Text that an input method is still working on is marked. It takes the place of the selection and doesn't count for undo until it is final:

```swift
editor.mark("にほ", selection: 6..<6)
editor.insert("日本")
```
