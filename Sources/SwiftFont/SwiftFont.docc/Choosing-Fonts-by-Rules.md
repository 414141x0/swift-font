# Choosing fonts by rules

Find fonts as programs on Linux do, by the same configuration files.

## Overview

`FontConfiguration.shared` reads the `fonts.conf` of this computer, and finds what other programs find by it:

```swift
let fonts = FontConfiguration.shared
let found = fonts.match("Helvetica:bold:lang=ja")
found?.formatted("%{family[0]}: %{file}")
fonts.list(":spacing=mono", [.family])
```

A pattern can be text, as here, or be put together from properties. To draw with what was found:

```swift
let one = fonts.font("serif:italic")
let withOthers = fonts.cascade("sans")          // more fonts for characters that the first doesn't have
```

### Rules of your own

An app can bring its own file, so that the same fonts are chosen everywhere:

```swift
let own = FontConfiguration(file: "/path/to/fonts.conf")
own.add(path: "/path/to/fonts")
```

All of the format is read: folders, other files, aliases, tests, edits and expressions, and what to accept and reject. `rules.messages` tells what is wrong with a file; the rest of it still counts.

What each font says about itself is stored in the first of the configuration's cache folders that can be written to. Files of other programs there aren't touched.
