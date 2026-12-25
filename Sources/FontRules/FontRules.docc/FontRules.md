# ``FontRules``

Chooses fonts by the rules in `fonts.conf` files.

## Overview

A ``FontPattern`` describes a font or what is wanted of one. ``FontRules`` has what configuration files say, and a ``FontSet`` has the fonts to choose from:

```swift
var rules = FontRules()
rules.read(xml, path: "fonts.conf", from: files)

var request: FontPattern = "Helvetica:bold:lang=ja"
rules.prepare(&request)
let found = fonts.match(request, rules)
found?.formatted("%{family[0]} %{file}")
```

This module reads no files by itself. `FontConfiguration` in `FontSystem` does, and finds the installed fonts.

## Topics

### Patterns

- ``FontPattern``
- ``FontProperty``
- ``PatternValue``
- ``LanguageSet``

### Rules

- ``FontRules``
- ``RuleFiles``

### Fonts

- ``FontSet``
