// FontBuilding/MetricsFile.swift

import FontCore
import FontParser

extension FontDesign {
    /// Takes heights, kerning and ligatures from the metrics file (`.afm`) that comes with a Type 1 font. The font itself knows none of these.
    ///
    ///     var design = FontDesign(try FontFace(data: pfb))
    ///     design.addMetrics(afm)
    ///
    /// Pairs and ligatures of glyphs that the font doesn't have are left out.
    public mutating func addMetrics(_ text: String) {
        let known = Set(glyphs.map { $0.name })
        var ligatures: [[String]: String] = [:]
        for line in text.split(whereSeparator: { $0.isNewline }) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let key = words.first, words.count > 1 else { continue }
            switch key {
            case "Ascender": if let v = Float(words[1]) { metrics.ascender = DesignNumber(v) }
            case "Descender": if let v = Float(words[1]) { metrics.descender = DesignNumber(v) }
            case "CapHeight": if let v = Float(words[1]) { metrics.capHeight = DesignNumber(v) }
            case "XHeight": if let v = Float(words[1]) { metrics.xHeight = DesignNumber(v) }
            case "KPX", "KP":
                guard words.count > 3, let v = Float(words[3]), known.contains(String(words[1])), known.contains(String(words[2])) else { continue }
                kerning.append(Kerning([String(words[1])], [String(words[2])], DesignNumber(v)))
            case "C", "CH":
                // C 102 ; WX 278 ; N f ; B 14 0 262 728 ; L i fi ; L l fl ;
                var name = ""
                for part in line.split(separator: ";") {
                    let w = part.split(separator: " ")
                    if w.count == 2, w[0] == "N" { name = String(w[1]) }
                    if w.count == 3, w[0] == "L", known.contains(name), known.contains(String(w[1])), known.contains(String(w[2])) { ligatures[[name, String(w[1])]] = String(w[2]) }
                }
            default: break
            }
        }
        if !ligatures.isEmpty { features.append(LayoutFeature(.liga, .join(ligatures))) }
    }
}
