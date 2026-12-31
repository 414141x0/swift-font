import FontBuilding
import FontCore
import FontParser
import FontShaper
import Testing

private typealias Tag = FontCore.Tag

/// Boxes for all lower and upper case letters, 500 wide, and some glyphs that no character leads to.
private func design(_ rules: String, axes: [DesignAxis] = [], include: (String) -> String? = { _ in nil }) throws -> FontDesign {
    var d = FontDesign("Rules")
    d.axes = axes
    for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".unicodeScalars { d.glyphs.append(GlyphDesign(String(Character(c)), characters: [c], advance: 500) { $0.addRect(Rect2D(minX: 50, minY: 0, maxX: 450, maxY: 500)) }) }
    for n in ["f_i", "f_f_i", "a.sc", "b.sc", "c.sc", "a.alt", "a.end", "s.01", "s.02", "s.03"] { d.glyphs.append(GlyphDesign(n, advance: 700)) }
    for (n, c) in [("acute", "\u{301}"), ("cedilla", "\u{327}")] as [(String, Unicode.Scalar)] { d.glyphs.append(GlyphDesign(n, characters: [c], advance: 0)) }
    try d.addFeatures(rules, include: include)
    return d
}
private func shape(_ text: String, _ d: FontDesign, _ features: [FontFeature] = [], script: Tag? = nil, language: String? = nil, at place: [(Tag, Float)] = []) throws -> String {
    let face = try FontFace(data: d.build()), font = ShapingFont(ShapingFace(face), coordinates: face.normalizedCoordinates(for: place)), names = GlyphNames(face)
    var b = ShapeBuffer()
    b.addUTF8(Array(text.utf8).span)
    b.guessSegmentProperties()
    if let language { b.language = LanguageTag(language) }
    b.shape(with: font, features: features)
    return (0..<b.count).map { i in
        let p = b.positions[i], g = names[b.infos[i].codepoint]
        return g + (p.xOffset != 0 || p.yOffset != 0 ? "@\(p.xOffset),\(p.yOffset)" : "") + (p.xAdvance == (g.utf8.count == 1 ? 500 : g == "acute" || g == "cedilla" ? 0 : 700) ? "" : "+\(p.xAdvance)")
    }.joined(separator: " ")
}

@Suite struct FeatureFileTests {
    @Test func `rules do what they say`() throws {
        let d = try design("""
            languagesystem DFLT dflt; languagesystem latn dflt; languagesystem latn TRK;
            @small = [a - c]; @caps = [a.sc b.sc c.sc];   # in the same order
            markClass acute <anchor 0 500> @TOP;
            markClass cedilla <anchor 0 0> @BOTTOM;
            lookup NUMBER { sub s by s.02; } NUMBER;
            feature liga { sub f i by f_i; sub f f i by f_f_i; script latn; language TRK exclude_dflt; } liga;
            feature smcp { sub @small by @caps; } smcp;
            feature calt {
                ignore sub x a' z;
                sub [x y] a' z by a.end;
                sub s' lookup NUMBER s' s;
                sub q' by q r;
                sub r' by NULL;
            } calt;
            """)
        #expect(try shape("fi ffi", d).hasPrefix("f_i"))
        #expect(try shape("ffi", d) == "f_f_i" && shape("ffi", d, language: "tr") == "f f i")
        #expect(try shape("abcd", d, ["smcp"]) == "a.sc b.sc c.sc d")
        #expect(try shape("xaz", d) == "x a z" && shape("yaz", d) == "y a.end z")
        #expect(try shape("sss", d) == "s.02 s s" && shape("q", d) == "q r" && shape("arb", d) == "a b")
    }

    @Test func `glyphs that a feature has something for`() throws {
        let d = try design("""
            feature liga { sub f i by f_i; sub f f i by f_f_i; } liga;
            feature smcp { sub [a - c] by [a.sc b.sc c.sc]; } smcp;
            feature vert { sub a by a.alt; } vert;
            """)
        let face = ShapingFace(try FontFace(data: d.build())), names = GlyphNames(face.font)
        func glyph(_ c: Unicode.Scalar) -> GlyphID { GlyphID(rawValue: face.glyph(for: c.value)) }
        func changed(_ f: FontFeature) -> [String] { var all: [String] = []; face.glyphs(changedBy: f).forEach { all.append(names[$0.rawValue]) }; return all }
        #expect(changed("smcp") == ["a", "b", "c"] && changed("liga") == ["f"] && changed("onum").isEmpty && changed(FontFeature("smcp", 0)).isEmpty)
        #expect(face.verticalForms(of: [glyph("a"), glyph("b")]).map { names[$0.rawValue] } == ["a.alt", "b"])

        var set = GlyphSet(glyphCount: 130)
        for g in [0, 64, 129, 130, 70000] as [UInt32] { set.insert(GlyphID(rawValue: g)) }
        #expect(set.count == 3 && set.contains(GlyphID(rawValue: 129)) && !set.contains(GlyphID(rawValue: 130)) && set.first == GlyphID(rawValue: 0))
        #expect(set == GlyphSet(glyphCount: 130) { [0, 64, 129].contains($0.rawValue) } && GlyphSet(glyphCount: 0).isEmpty)
    }

    @Test func `glyphs that somebody chose`() throws {
        let d = try design("feature liga { sub f i by f_i; sub f a.alt by f_f_i; } liga;"), face = ShapingFace(try FontFace(data: d.build())), names = GlyphNames(face.font)
        let other = (0..<UInt32(face.glyphCount)).first { names[$0] == "a.alt" }!
        func shape(_ text: String, _ chosen: [Int]) -> [String] {
            var b = ShapeBuffer()
            b.clusterLevel = .characters
            // What was chosen for an earlier text is forgotten.
            b.add(scalar: 98, cluster: 0, glyph: GlyphID(rawValue: other)); b.clear(); b.clusterLevel = .characters
            for (i, c) in text.unicodeScalars.enumerated() {
                if chosen.contains(i) { b.add(scalar: c.value, cluster: UInt32(i), glyph: GlyphID(rawValue: other)) } else { b.add(scalar: c.value, cluster: UInt32(i)) }
            }
            b.guessSegmentProperties()
            b.shape(with: ShapingFont(face))
            return b.infos.indices.map { names[b.infos[$0].codepoint] }
        }
        #expect(shape("bib", []) == ["b", "i", "b"] && shape("bib", [1]) == ["b", "a.alt", "b"])
        // The font's rules are about the glyph, not the character.
        #expect(shape("fi", []) == ["f_i"] && shape("fi", [1]) == ["f_f_i"])
    }

    @Test func `positions and marks`() throws {
        let d = try design("""
            markClass acute <anchor 0 500> @TOP; markClass cedilla <anchor 0 0> @BOTTOM;
            anchorDef 250 600 HIGH; valueRecordDef <10 0 20 0> WIDE;
            feature kern {
                pos A V -80; enum pos [T Y] [a o] -50; pos [A T] [A T V] -10; subtable; pos A [X Z] -5;
                pos d 30; pos e <WIDE>;
                pos l' 40 m' 50 n;
            } kern;
            feature mark { pos base [a o] <anchor HIGH> mark @TOP <anchor 250 -10> mark @BOTTOM; } mark;
            feature mkmk { pos mark acute <anchor 0 700> mark @TOP; } mkmk;
            """)
        #expect(try shape("AVATa", d) == "A+420 V A+490 T+450 a")
        // `X` is in a part of its own, and `A` is in the one before.
        #expect(try shape("AX", d) == "A X" && shape("de", d) == "d+530 e@10,0+520" && shape("lmn", d) == "l+540 m+550 n" && shape("lm", d) == "l m")
        #expect(try shape("o\u{327}\u{301}\u{301}", d) == "o cedilla@-250,-10 acute@-250,100 acute@-250,300")
    }

    @Test func `choices, and all of them`() throws {
        let d = try design("""
            feature aalt { feature salt; feature smcp; } aalt;
            feature salt { sub a from [a.alt a.end]; } salt;
            feature smcp { sub [a b] by [a.sc b.sc]; } smcp;
            """)
        #expect(try shape("ab", d, ["salt=2"]) == "a.end b")
        #expect(try shape("ab", d, ["aalt=3"]) == "a.sc b.sc")
        #expect(try shape("ab", d, ["aalt"]) == "a.alt b.sc")
    }

    @Test func `numbers that vary, and rules for a part of the design space`() throws {
        let axes = [DesignAxis("wght", "Weight", 100...900, default: 400)]
        let d = try design("""
            conditionset heavy { wght 700 900; } heavy;
            feature kern { pos A V (wght=400:-20 wght=900:-120); } kern;
            variation rvrn heavy { sub a by a.alt; } rvrn;
            """, axes: axes)
        #expect(try shape("AVa", d) == "A+480 V a" && shape("AVa", d, at: [("wght", 650)]) == "A+430 V a" && shape("AVa", d, at: [("wght", 900)]) == "A+380 V a.alt")
    }

    @Test func `texts and tables`() throws {
        let d = try design("""
            feature ss01 { featureNames { name "Round"; name 3 1 0x407 "Rund"; }; sub a by a.alt; } ss01;
            feature cv01 { cvParameters { FeatUILabelNameID { name "A"; }; ParamUILabelNameID { name "One"; }; ParamUILabelNameID { name "Two"; }; Character 0x61; }; sub a by a.end; } cv01;
            table name { nameid 9 "Ren\\00e9e"; nameid 9 3 1 0x411 "\\30eb\\30cd"; } name;
            table OS/2 { FSType 4; winAscent 1100; WeightClass 600; Vendor "ABCD"; LowerOpSize 8; UpperOpSize 12; } OS/2;
            table hhea { CaretOffset -30; } hhea;
            table GDEF { GlyphClassDef [a b], [f_i], [acute], ; LigatureCaretByPos f_i 350; } GDEF;
            table STAT {
                ElidedFallbackName { name "Regular"; };
                DesignAxis wght 0 { name "Weight"; };
                AxisValue { location wght 600; name "Semibold"; flag ElidableAxisValueName; };
            } STAT;
            anon psc { anything } } goes here } psc;
            """)
        let face = try FontFace(data: d.build()), data = face.data
        func u16(_ t: Tag, _ at: Int) -> Int { let i = face.range(of: t)!.lowerBound + at; return Int(data[i]) << 8 | Int(data[i + 1]) }
        #expect(face.name(9) == "Renée")
        #expect(face.name(256) == "A" && face.name(259) == "Round")
        #expect(u16(.os2, 0) == 5 && u16(.os2, 4) == 600 && u16(.os2, 8) == 4 && u16(.os2, 74) == 1100)
        #expect(u16(.os2, 96) == 160 && u16(.os2, 98) == 240 && u16(.hhea, 22) == 0xFFE2 && u16(.stat, 0) == 1)
        #expect(d.glyphs.first { $0.name == "c" }?.kind == GlyphKind.none && d.glyphs.first { $0.name == "acute" }?.kind == .mark)
    }

    @Test func `other files, and what is wrong with this one`() throws {
        let d = try design("include(sc.fea);", include: { $0 == "sc.fea" ? "feature smcp { sub s by s.01; } smcp;" : nil })
        #expect(try shape("s", d, ["smcp"]) == "s.01")
        func error(_ text: String) -> FeatureFileError? { do { _ = try design(text, include: { _ in "\n\nfeature" }); return nil } catch { return error as? FeatureFileError } }
        #expect(error("feature liga {\n  sub f i by fi;\n} liga;") == FeatureFileError(message: "there is no glyph “fi”", line: 2))
        #expect(error("include(x)")?.file == "x")
        for (text, line) in [("feature liga { sub a by b; } calt;", 1), ("\nsub a by b;", 2), ("@x = [a - \n\n", 1), ("feature liga { sub a by b; sub a by c; } liga;", 1), ("feature kern { pos a 99999; } kern;", 1), ("languagesystem dflt dflt;", 1), ("\"", 1)] {
            #expect(error(text)?.line == line, "\(text)")
        }
    }

    @Test func `rules by name, and pairs in which both move`() throws {
        var d = try design("")
        var number = GlyphLookup(.replace(["s": "s.02"]))
        number.name = "number"
        d.lookups = [number]
        d.features = [
            LayoutFeature(.calt, .inContext([ContextRule([["s"]], after: [["x"]], [.init(at: 0, GlyphLookup(.sameAs("number")))])])),
            LayoutFeature(.kern, .pairs([GlyphPair(["a"], ["b"], GlyphMove(advance: 10), GlyphMove(advance: 20)), GlyphPair(["a", "b"], ["a", "b", "c"], GlyphMove(advance: -5))])),
        ]
        // After `a b`, `b` isn't the first of a pair any more.
        #expect(try shape("sxs", d) == "s.02 x s" && shape("abc", d) == "a+510 b+520 c" && shape("bbc", d) == "b+495 b+495 c")
        d.features[0].lookups = [GlyphLookup(.sameAs("nothing"))]
        #expect(throws: FontDesignError.unknownLookup("nothing")) { try d.build() }
    }
}
