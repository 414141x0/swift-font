// Prints the characters each language is written with, from the CLDR data that comes with the system.
// swiftc -O exemplars.swift -o exemplars && ./exemplars > exemplars.txt && python3 gen_languages.py exemplars.txt ../../Sources/FontLayout/GeneratedLanguageCharacters.swift
import Foundation
var out: [String: [UInt32]] = [:]
for id in Locale.availableIdentifiers {
    let l = Locale(identifier: id)
    guard let set = l.exemplarCharacterSet else { continue }
    let c = Locale.Components(identifier: id).languageComponents
    guard let code = c.languageCode?.identifier else { continue }
    let key = [code, c.script?.identifier].compactMap { $0 }.joined(separator: "-") + (c.region.map { "_" + $0.identifier } ?? "")
    var list: [UInt32] = []
    for v in UInt32(0x21)...0x323AF { if let u = Unicode.Scalar(v), set.contains(u) { list.append(v) } }
    out[key] = list
}
for (k, v) in out.sorted(by: { $0.key < $1.key }) { print(k, v.map { String($0, radix: 16) }.joined(separator: ",")) }
