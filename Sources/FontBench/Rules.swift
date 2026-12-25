// FontBench/Rules.swift
// Prints what the computer's rule files lead to.

import FontRules
import FontSystem

func showRules(_ arguments: [String]) {
    let clock = ContinuousClock(), start = clock.now, fonts = FontConfiguration.shared, loaded = clock.now
    for m in fonts.rules.messages { print("message:", m) }
    if arguments[0] == "format", arguments.count > 2 {
        for f in arguments[2...] { print(fonts.match(FontPattern(arguments[1]))?.formatted(f) ?? "wrong format", terminator: "\n--\n") }
        return
    }
    if arguments[0] == "scan" { for a in arguments.dropFirst() { for f in FontConfiguration.scan(a) { print(f.description) } }; return }
    for a in arguments.dropFirst().isEmpty ? [""] : arguments.dropFirst() {
        var p = FontPattern(a)
        switch arguments[0] {
        case "match": print(fonts.match(p)?.description ?? "none")
        case "sort": for f in fonts.matches(p) { print(f.text(.file) ?? "", f.integer(.index) ?? 0) }
        case "sort-all": for f in fonts.matches(p, isTrimmed: false) { print(f.text(.file) ?? "", f.integer(.index) ?? 0) }
        case "ranking": fonts.rules.prepare(&p); let set = fonts.fonts; for r in set.ranking(for: p) { let f = set[r.index]; print(f.text(.file) ?? "", f.integer(.index) ?? 0, f.flag(.variable) == true, r.place) }
        case "list": for f in fonts.list(p) { print(f.description) }
        case "request": fonts.rules.prepare(&p); print(p.description)
        case "time":
            let n = 100, t = clock.now
            for _ in 0..<n { _ = fonts.match(p) }
            let u = clock.now
            for _ in 0..<n { var q = p; fonts.rules.prepare(&q) }
            let v = clock.now
            for _ in 0..<n / 5 { var q = p; fonts.rules.prepare(&q); _ = fonts.fonts.sorted(for: q) }
            print("load \(loaded - start), one match \((u - t) / n), preparing \((v - u) / n), sorting \((clock.now - v) / (n / 5)), \(fonts.fonts.count) fonts")
        default: print("match, sort, sort-all, list, request or time")
        }
    }
}
