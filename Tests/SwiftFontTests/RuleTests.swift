// Rule files, and which fonts they lead to.

import Foundation
import Testing
import FontCore
import FontParser
import FontRules
import FontShaper


/// Rule files that are made up.
private struct Files: RuleFiles {
    var texts: [String: String] = [:], folders: [String: [String]] = [:], variables: [String: String] = ["HOME": "/home/me"]
    func text(of path: String) -> String? { texts[path] }
    func names(in folder: String) -> [String]? { folders[folder] }
    func variable(_ name: String) -> String? { variables[name] }
    var currentFolder: String { "/work" }
    var ruleFolders: [String] { ["/etc/fonts"] }
}

private func rules(_ body: String, _ files: Files = Files()) -> FontRules {
    var r = FontRules(), files = files
    files.texts["/etc/fonts/fonts.conf"] = "<?xml version=\"1.0\"?><!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\"><fontconfig>\(body)</fontconfig>"
    r.read(from: files)
    return r
}
private func prepared(_ request: FontPattern, _ body: String) -> FontPattern {
    var p = request
    rules(body).apply(to: &p, .pattern)
    return p
}

@Suite struct RuleTests {
    /// A pattern as the samples write it down.
    private func pattern(_ object: Any?) -> FontPattern {
        var p = FontPattern()
        for (name, v) in object as? [String: Any] ?? [:] {
            let q = FontProperty(name)
            func value(_ v: Any) -> PatternValue {
                if let n = v as? NSNumber {
                    if CFGetTypeID(n) == CFBooleanGetTypeID() { return .flag(n.boolValue ? .on : .off) }
                    return CFNumberIsFloatType(n) ? .number(n.doubleValue) : .integer(n.intValue)
                }
                guard let s = v as? String else { return .none }
                if s == "DontCare" { return .flag(.any) }
                return q.value(named: s).map { .integer($0) } ?? .text(s)
            }
            if let list = v as? [Any] {
                if let words = list as? [String], q == .characters { p.append(q, .characters(CharacterCoverage(any: words.map { let c = $0.unicodeScalars.first!.value; return c...c }))) }
                else if let words = list as? [String], q == .languages { p.append(q, .languages(LanguageSet(words))) }
                else if let n = list as? [NSNumber], !(list[0] is String), n.count == 2, [.weight, .width, .size].contains(q) { p.append(q, .range(n[0].doubleValue, n[1].doubleValue)) }
                else { for e in list { p.append(q, value(e)) } }
            } else { p.append(q, value(v)) }
        }
        return p
    }

    @Test(arguments: [
        ("45-generic", "45-generic"), ("48-guessfamily", "48-guessfamily"), ("49-sansserif", "49-sansserif"), ("60-generic", "60-generic"), ("70-no-bitmaps-and-emoji", "70-no-bitmaps-and-emoji"),
        ("70-no-bitmaps-except-emoji", "70-no-bitmaps-except-emoji"), ("90-synthetic", "90-synthetic"), ("appfont", "10-autohint"), ("filter", "10-autohint"), ("issue-286", "10-autohint"),
        ("locale", "10-autohint"), ("namedinstance", "10-autohint"), ("style-match", "10-autohint"), ("60-latin", "60-latin"), ("genericfamily", "../test/test-genericfamily"), ("issue-525", "../test/test-issue-525"),
        ("issue-525-2", "../test/test-issue-525-2"), ("issue-539", "10-autohint"), ("name-void-family", "../test/test-name-void-family"),
    ])
    func `rule files and requests`(_ name: String, _ file: String) throws {
        let source = try Samples.url("Rules")
        var r = FontRules()
        let conf = try String(contentsOf: source.appendingPathComponent("conf.d/\(file).conf"), encoding: .utf8)
        r.read(conf, path: file, from: Files())
        #expect(r.messages.isEmpty)
        let scenario = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("test/test-\(name).json")), options: .json5Allowed) as? [String: Any])
        for case let f as String in scenario["load_xml"] as? [Any] ?? [] {
            let path = f.replacingOccurrences(of: "%test%", with: "test")
            r.read(try String(contentsOf: source.appendingPathComponent(path), encoding: .utf8), path: path, from: Files())
        }
        for (k, v) in scenario["env"] as? [String: String] ?? [:] where k == "FC_LANG" || k == "LANG" || k == "LC_ALL" { r.userLanguages = FontRules.languages { $0 == k ? v : nil } }
        if let f = scenario["filter"] { let f = pattern(f); r.filter = { $0.isListed(by: f) } }
        var set = FontSet()
        for (key, isOwn) in [("fonts", false), ("appfonts", true)] { for f in scenario[key] as? [Any] ?? [] { var p = pattern(f); r.apply(to: &p, .scan); if r.accepts(p) { set.append(p, isOwn: isOwn) } } }
        for case let t as [String: Any] in scenario["tests"] as? [Any] ?? [] {
            if let c = t["config"] as? [String: Any] { set.prefersOwn = c["prefer_app_font"] as? Bool ?? false }
            var request = pattern(t["query"])
            let method = t["method"] as? String ?? "", found: [FontPattern]
            switch method {
            case "match": r.prepare(&request); found = set.match(request, r).map { [$0] } ?? []
            case "list": found = set.list(request)
            case "pattern": r.apply(to: &request, .pattern); found = [request]
            default: found = set.sorted(for: request, isTrimmed: method == "sort")
            }
            let wanted = (t["result_fs"] as? [Any])?.map { pattern($0) } ?? [pattern(t["result"])]
            if found.isEmpty, wanted.allSatisfy({ $0.properties.isEmpty }) { continue }
            #expect(found.count == wanted.count, "\(name) \(request) \(found.map(\.description))")
            for (f, w) in zip(found, wanted) {
                for p in w.properties {
                    let mine = method == "pattern" ? f[p] : Array(f[p].prefix(w[p].count))
                    #expect(mine.count == w[p].count && zip(mine, w[p]).allSatisfy { $0.compare(.equal, $1) }, "\(name) \(request): \(p.name) is \(mine.map(\.text)), not \(w[p].map(\.text))")
                }
            }
        }
    }

    // MARK: - Files

    @Test func `includes, folders and prefixes`() {
        var files = Files()
        files.folders["/etc/fonts/conf.d"] = ["20-b.conf", "README", "10-a.conf", "x.conf", "30-c.txt"]
        files.texts["/etc/fonts/conf.d/10-a.conf"] = "<fontconfig><dir prefix='relative'>mine</dir><description> First </description></fontconfig>"
        files.texts["/etc/fonts/conf.d/20-b.conf"] = "<fontconfig><dir prefix='xdg'>fonts</dir><include>conf.d</include></fontconfig>"
        files.texts["/etc/fonts/conf.d/x.conf"] = "<fontconfig><dir>/never</dir></fontconfig>"
        files.texts["/home/me/.config/own.conf"] = "<fontconfig><remap-dir as-path='/app/fonts'>/run/host</remap-dir></fontconfig>"
        files.variables["XDG_DATA_DIRS"] = "/share:/usr/../opt"
        let r = rules("""
            <dir>~/.fonts</dir><dir>/a/./b/../c</dir><dir prefix="cwd">here</dir>
            <include ignore_missing="yes">nothing</include><include>gone.conf</include>
            <include>conf.d</include><include prefix="xdg">own.conf</include>
            <cachedir>/var/cache</cachedir><cachedir prefix="xdg">fonts</cachedir><config><rescan><int>7</int></rescan></config>
            """, files)
        #expect(r.fontFolders.map(\.path) == ["/home/me/.fonts", "/a/c", "/work/here", "/etc/fonts/conf.d/mine", "/home/me/.local/share/fonts", "/share/fonts", "/opt/fonts", "/run/host"])
        #expect(r.fontFolders.last?.shownAs == "/app/fonts")
        #expect(r.cacheFolders == ["/var/cache", "/home/me/.cache/fonts"])
        #expect(r.rescanInterval == 7)
        #expect(r.messages == ["gone.conf: not found"])
        #expect(r.files.first { $0.path.hasSuffix("10-a.conf") }?.description == "First")
    }

    @Test func `mistakes are listed and don't stop the rest`() {
        let r = rules("""
            <match target="nowhere"/><match><test name="family" compare="likes"><string>x</string></test><edit name="size"><int>twelve</int></edit></match>
            <match target="scan"><edit name="mine"><int>1</int></edit></match><alias><prefer><family>x</family></prefer></alias><what/>
            <match><edit name="lang"><string>de</string></edit></match>
            """)
        #expect(r.messages.count == 6)
        var p = FontPattern("Any")
        r.apply(to: &p, .pattern)
        #expect(p[.languages].contains(.text("de")))
        var broken = FontRules()
        broken.read("<fontconfig><dir>/a</dir>", path: "broken", from: Files())
        #expect(broken.messages.count == 1)
    }

    @Test func `fonts that nobody wants are left out`() {
        let r = rules("""
            <selectfont><rejectfont><glob>/usr/*/old/*</glob><pattern><patelt name="scalable"><bool>false</bool></patelt></pattern></rejectfont>
            <acceptfont><glob>/usr/fonts/old/good.ttf</glob><pattern><patelt name="family"><string>Terminus</string></patelt></pattern></acceptfont></selectfont>
            """)
        #expect(!r.accepts(path: "/usr/fonts/old/bad.ttf") && r.accepts(path: "/usr/fonts/old/good.ttf") && r.accepts(path: "/usr/fonts/new.ttf"))
        #expect(!r.accepts("Fixed:scalable=false") && r.accepts("Terminus:scalable=false") && r.accepts("Fixed:scalable=true"))
    }

    // MARK: - Rules

    @Test(arguments: [
        ("<edit name='size'><times><name>size</name><plus><int>1</int><double>0.5</double></plus></times></edit>", "size", "18"),
        ("<edit name='size'><minus><int>10</int><int>4</int><int>3</int></minus></edit>", "size", "9"),
        ("<edit name='size'><if><less><name>size</name><int>20</int></less><int>1</int><int>2</int></if></edit>", "size", "1"),
        ("<edit name='pixelsize'><round><divide><name>size</name><int>5</int></divide></round></edit>", "pixelsize", "2"),
        ("<edit name='hinting'><not><bool>true</bool></not></edit>", "hinting", "False"),
        ("<edit name='hinting'><or><bool>false</bool><and><bool>yes</bool><bool>on</bool></and></or></edit>", "hinting", "True"),
        ("<edit name='style'><plus><string>Semi</string><string>Bold</string></plus></edit>", "style", "SemiBold"),
        ("<edit name='weight'><const>bold</const></edit>", "weight", "200"),
        ("<edit name='weight'><range><int>50</int><int>100</int></range></edit>", "weight", "[50 100]"),
        ("<edit name='matrix'><times><matrix><int>2</int><int>0</int><int>0</int><int>2</int></matrix><matrix><int>1</int><double>0.2</double><int>0</int><int>1</int></matrix></times></edit>", "matrix", "2 0.4 0 2"),
        ("<edit name='family' mode='append'><string>B</string></edit>", "family", "A,Sans"),
        ("<test name='family'><string>a</string></test><edit name='family' mode='append'><string>B</string></edit>", "family", "A,B,Sans"),
        ("<test name='family'><string>sans</string></test><edit name='family' mode='prepend'><string>B</string></edit>", "family", "A,B,Sans"),
        ("<test name='family'><string>sans</string></test><edit name='family' mode='prepend_first'><string>B</string></edit>", "family", "B,A,Sans"),
        ("<test name='family'><string>sans</string></test><edit name='family' mode='delete'/>", "family", "A"),
        ("<test name='family'><string>sans</string></test><edit name='family' mode='assign_replace'><string>B</string></edit>", "family", "B"),
        ("<test name='family' qual='first'><string>sans</string></test><edit name='family' mode='delete'/>", "family", "A,Sans"),
        ("<test name='family' qual='all' compare='not_eq'><string>Mono</string></test><edit name='family' mode='delete_all'/>", "family", ""),
        ("<test name='size' compare='more_eq'><int>12</int></test><edit name='weight'><int>1</int></edit>", "weight", "1"),
    ])
    func `tests and edits`(_ body: String, _ property: String, _ expected: String) {
        let p = prepared("A,Sans-12", "<match>\(body)</match>"), text = p[FontProperty(property)].map(\.text).joined(separator: ",")
        #expect(text == (body.contains("mode='append'") && !body.contains("<test") ? "A,Sans,B" : expected))
    }

    @Test func `the best font wins`() {
        let set = FontSet(["Alpha:weight=80:slant=0:lang=en:file=/1", "Alpha:weight=200:slant=0:lang=en:file=/2", "Beta:weight=80:slant=100:lang=en|ja:file=/3", "Gamma:weight=[0 210]:slant=0:variable=true:lang=en:file=/4"])
        let r = rules("<alias><family>Fancy</family><prefer><family>Beta</family></prefer></alias><match target='font'><test name='slant' target='pattern' compare='more'><int>0</int></test><test name='slant'><int>0</int></test><edit name='matrix'><matrix><int>1</int><double>0.2</double><int>0</int><int>1</int></matrix></edit></match>")
        func file(_ request: FontPattern) -> String? { var p = request; r.prepare(&p); return set.match(p, r)?.text(.file) }
        #expect(file("Alpha") == "/1" && file("alpha:bold") == "/2" && file("Fancy") == "/3" && file("Unknown:lang=ja") == "/3")
        var p: FontPattern = "Gamma:weight=100:italic:variable=true"
        r.prepare(&p)
        let found = set.match(p, r)
        #expect(found?.text(.file) == "/4" && found?.text(.fontVariations) == "wght=500" && found?.first(.matrix)?.text == "1 0.2 0 1")
        #expect(set.sorted(for: p, isTrimmed: false).count == 4)
        #expect(set.list("Alpha", [.family]).count == 1 && set.list(":lang=ja").map { $0.text(.file) } == ["/3"])
        #expect(FontSet().match(p, r) == nil)
    }

    @Test func `sets of fonts are stored and read again`() throws {
        var set = FontSet()
        var p: FontPattern = "A\\-B,Ünï-[8 12]:weight=93.2578125:lang=en|xx-yy:charset=20-7e 4e00 10ffff:matrix=1 0.25 0 1:variable=dontcare"
        p.append(.integerLike, .integer(-5), .weak)
        for q in [p, "Two", "Two:bold", ""] { set.append(q) }
        let bytes = set.archive, read = FontSet(archive: bytes.span), again = try #require(read)
        #expect(Array(again) == Array(set))
        for n in stride(from: 0, to: bytes.count, by: 7) { let part = FontSet(archive: bytes.span.extracting(..<n)); #expect(part == nil) }
        var wrong = bytes
        for i in wrong.indices { wrong[i] ^= 0x55; _ = FontSet(archive: wrong.span); wrong[i] ^= 0x55 }
        set.append("Mine", isOwn: true); set.append("Late")
        #expect(set.map { $0.text(.family) ?? "" } == ["A-B", "Two", "Two", "", "Late", "Mine"])
        set.removeOwn()
        #expect(set.count == 5)
    }

    @Test func `patterns are written and read`() {
        let p: FontPattern = "Times New Roman,serif-10,12.5:bold:lang=de|fr:foo=bar\\:baz:spacing=mono"
        #expect(p[.family].map(\.text) == ["Times New Roman", "serif"] && p[.size].map(\.text) == ["10", "12.5"] && p.integer(.weight) == 200)
        #expect(p.integer(.spacing) == 100 && p[FontProperty("foo")] == [.text("bar:baz")] && p.languages()?.names == ["de", "fr"])
        #expect(FontPattern(p.description).description == p.description)
        #expect(FontPattern("-") == FontPattern() && FontPattern(":::").description.isEmpty)
    }

    @Test(arguments: [
        ("%{family}|%{family[1]}|%{style:-none}", "A b,C|C|none"), ("%{file|basename}", "x&y.ttf"), ("%{file|dirname|delete(d)}", "/ir"), ("%10{weight}|%-6{weight}|", "       200|200   |"),
        ("%{#family}%%\\t%{:weight=}", "2%\t:weight=200"), ("%{?style{yes}{no}}%{?!style,family{yes}{no}}", "noyes"), ("%{[]family{<%{family|downcase}>}}", "<a b><c>"), ("%{[]lang{%{lang} }}", "de en "),
        ("%{+weight{%{=unparse}}}", ":weight=200"), ("%{file|xmlescape}", "/dir/x&amp;y.ttf"), ("%{family[0]|translate( ,_)|shescape}", "'A_b'"), ("%{weight|const}", "bold"), ("%{=fcmatch}", "x&y.ttf: \"A b\" \"<unknown style>\""),
    ])
    func `patterns in other forms`(_ format: String, _ expected: String) {
        let p: FontPattern = "A b,C:weight=200:file=/dir/x&y.ttf:lang=en|de"
        #expect(p.formatted(format) == expected)
    }
    @Test(arguments: ["%", "%{", "%{}", "%{family", "%{family|what}", "%{[family}", "%{family[-1]}", "%{?a}", "%{=what}"]) func `wrong forms`(_ format: String) { #expect(FontPattern("A").formatted(format) == nil) }

    @Test func `languages come from the environment`() {
        func languages(_ v: [String: String]) -> [String] { FontRules.languages { v[$0] } }
        #expect(languages([:]) == ["en"] && languages(["LANG": "C.UTF-8"]) == ["en"] && languages(["LANG": "de_CH.UTF-8"]) == ["de"])
        #expect(languages(["LANG": "de_DE", "LC_CTYPE": "UTF-8"]) == ["de"] && languages(["LC_ALL": "zh_TW.Big5", "LANG": "de"]) == ["zh-tw"])
        #expect(languages(["FC_LANG": "pt_BR:ja:nonsense", "LANG": "de"]) == ["pt-br", "ja"] || languages(["FC_LANG": "pt_BR:ja:nonsense"]) == ["pt", "ja"])
    }
}

extension FontProperty { fileprivate static let integerLike = FontProperty.hintStyle }
