// FontParser/LayoutTables.swift

import FontCore

/// Tables that others are made of, in OpenType's `GSUB`, `GPOS`, `GDEF`, `MATH` and `VARC`.
extension FontBytes {
    /// A glyph's place in a coverage table, or `nil` if it isn't there.
    package func coverage(_ at: Int, _ g: Int) -> Int? {
        let isList = u16(at) == 1, n = u16(at &+ 2)
        guard isList || u16(at) == 2 else { return nil }
        if isList { let i = partitionPoint(n) { u16(at &+ 4 &+ $0 &* 2) < g }; return i < n && u16(at &+ 4 &+ i &* 2) == g ? i : nil }
        let i = partitionPoint(n) { u16(at &+ 6 &+ $0 &* 6) < g }, r = at &+ 4 &+ i &* 6
        return i < n && u16(r) <= g ? u16(r &+ 4) &+ g &- u16(r) : nil
    }
    /// A glyph's class; 0 if it isn't listed.
    package func glyphClass(_ at: Int, _ g: Int) -> Int {
        switch u16(at) {
        case 1:
            let i = g &- u16(at &+ 2)
            return i >= 0 && i < u16(at &+ 4) ? u16(at &+ 6 &+ i &* 2) : 0
        case 2:
            let n = u16(at &+ 2), i = partitionPoint(n) { u16(at &+ 6 &+ $0 &* 6) < g }, r = at &+ 4 &+ i &* 6
            return i < n && u16(r) <= g ? u16(r &+ 4) : 0
        default: return 0
        }
    }
}
