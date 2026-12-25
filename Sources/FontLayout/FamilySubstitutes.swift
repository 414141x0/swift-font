// FontLayout/FamilySubstitutes.swift
// What to use for fonts that aren't there, and for names such as `serif` that only say what kind is wanted.

/// Families that can stand in for others, best first.
enum FamilySubstitutes {
    /// Families whose letters are equally wide, so that lines break in the same places. The groups in a row look alike.
    private static let alike: [[[String]]] = [
        [["Helvetica", "Nimbus Sans", "Nimbus Sans L", "TeX Gyre Heros"], ["Arial", "Liberation Sans", "Arimo", "Albany"], ["Helvetica Neue"]],
        [["Times", "Nimbus Roman", "Nimbus Roman No9 L", "TeX Gyre Termes"], ["Times New Roman", "Liberation Serif", "Tinos", "Thorndale"]],
        [["Courier", "Nimbus Mono PS", "Nimbus Mono L", "TeX Gyre Cursor"], ["Courier New", "Liberation Mono", "Cousine", "Cumberland"]],
        [["Arial Narrow", "Liberation Sans Narrow"], ["Helvetica Narrow", "Nimbus Sans Narrow"]],
        [["Palatino", "Palatino Linotype", "Book Antiqua", "URW Palladio L", "P052", "TeX Gyre Pagella"]],
        [["Bookman", "ITC Bookman", "Bookman Old Style", "URW Bookman", "TeX Gyre Bonum"]],
        [["Avant Garde", "ITC Avant Garde Gothic", "URW Gothic", "TeX Gyre Adventor"]],
        [["New Century Schoolbook", "Century Schoolbook", "C059", "TeX Gyre Schola"]],
        [["Zapf Chancery", "ITC Zapf Chancery", "Apple Chancery", "Z003", "TeX Gyre Chorus"]],
        [["Zapf Dingbats", "ITC Zapf Dingbats", "D050000L"]], [["Symbol", "Standard Symbols PS"]],
        [["Calibri", "Carlito"]], [["Cambria", "Caladea"]], [["Georgia", "Gelasio"]], [["Garamond", "EB Garamond"]],
        [["SF Pro", "SF Pro Text", "SF Pro Display", ".SF NS", "San Francisco"]], [["New York", ".New York"]], [["SF Mono", ".SF NS Mono"], ["Menlo"]], [["SF Compact", ".SF Compact"]], [["SF Pro Rounded", ".SF NS Rounded"]],
        [["Verdana", "DejaVu Sans", "Bitstream Vera Sans"], ["Tahoma"]],
        [["Consolas", "Inconsolata"], ["Menlo", "DejaVu Sans Mono", "Bitstream Vera Sans Mono"], ["Monaco"]],
        [["Hiragino Sans", "Hiragino Kaku Gothic ProN"], ["Yu Gothic"], ["Meiryo"], ["MS PGothic", "IPAPGothic"], ["Noto Sans CJK JP", "Noto Sans JP", "Source Han Sans"]],
        [["Hiragino Mincho ProN"], ["Yu Mincho"], ["MS PMincho", "IPAPMincho"], ["Noto Serif CJK JP", "Noto Serif JP"]],
        [["PingFang SC"], ["Microsoft YaHei"], ["Heiti SC"], ["Noto Sans CJK SC", "Noto Sans SC"], ["WenQuanYi Micro Hei"]],
        [["PingFang TC"], ["Microsoft JhengHei"], ["Heiti TC"], ["Noto Sans CJK TC", "Noto Sans TC"]],
        [["Apple SD Gothic Neo"], ["Malgun Gothic"], ["Noto Sans CJK KR", "Noto Sans KR"], ["NanumGothic"]],
    ]
    /// Generic names of CSS, for macOS, Windows, Android and Linux.
    private static let generic: [([String], [String])] = [
        (["sans-serif", "ui-sans-serif", "sans"], ["Helvetica", "Arial", "Roboto", "Noto Sans", "DejaVu Sans", "Liberation Sans"]),
        (["ui-serif"], [".New York", "New York", "Times", "Noto Serif"]),
        (["serif"], ["Times", "Times New Roman", "Noto Serif", "DejaVu Serif", "Liberation Serif"]),
        (["ui-monospace"], [".SF NS Mono", "SF Mono", "Menlo", "Consolas", "Noto Sans Mono", "DejaVu Sans Mono"]),
        (["monospace", "mono"], ["Menlo", "Consolas", "Courier", "Courier New", "Roboto Mono", "Noto Sans Mono", "DejaVu Sans Mono", "Liberation Mono"]),
        (["cursive"], ["Apple Chancery", "Comic Sans MS", "Dancing Script", "Z003"]), (["fantasy"], ["Papyrus", "Impact", "Copperplate"]),
        (["system-ui", "-apple-system", "blinkmacsystemfont"], [".SF NS", "SF Pro Text", "SF Pro", "Helvetica Neue", "Segoe UI", "Roboto", "Cantarell", "Ubuntu", "Noto Sans"]),
        (["ui-rounded"], [".SF NS Rounded", "SF Pro Rounded", "Arial Rounded MT Bold", "Nunito"]),
        (["emoji"], ["Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", "Twemoji"]),
        (["math"], ["STIX Two Math", "Cambria Math", "Latin Modern Math", "Libertinus Math", "Noto Sans Math"]),
        (["fangsong"], ["STFangsong", "FangSong"]),
    ]

    static func alternatives(for family: FamilyName) -> [String] {
        for (names, families) in generic where names.contains(where: { FamilyName($0) == family }) { return families }
        for row in alike {
            guard let g = row.firstIndex(where: { $0.contains { FamilyName($0) == family } }) else { continue }
            return row[g] + row.indices.filter { $0 != g }.flatMap { row[$0] }
        }
        return []
    }
}

extension FontLibrary {
    /// The font to use for a family: itself, or else what was set with `substitute`, or a similar one that is there.
    /// Generic names such as `serif` and `system-ui` work as well.
    public func resolve(family: String, _ query: FontQuery = FontQuery()) -> FontMatch? {
        if let m = match(family: family, query) { return m }
        let name = FamilyName(family)
        for other in (substitutes[name] ?? []) + FamilySubstitutes.alternatives(for: name) { if let m = match(family: other, query) { return m } }
        return nil
    }
}
