// FontShapeTool/main.swift
// `swift-shape`: shapes text and prints the glyphs. `--batch` reads one semicolon-separated command per line.

import Foundation
import FontCore
import FontParser
import FontShaper
import FontUnicode

struct UsageError: Error { let message: String }

struct Command {
    var font = ""
    var faceIndex = 0
    var unicodes: [UInt32] = []
    var before: [UInt32] = [], after: [UInt32] = []
    var glyphs: String? = nil
    var isGlyphMode = false
    var singleParagraph = false
    var features: [FontFeature] = []
    var variations: [(Tag, Float)] = []
    var direction = Direction.invalid
    var script: Script? = nil
    var language = "c"
    var options: ShapeBuffer.Options = []
    var clusterLevel = ClusterLevel.monotoneGraphemes
    var notFoundSelector: UInt32? = nil
    var invisible: UInt32 = 0
    var notFound: UInt32 = 0
    var sizeX: Double? = nil, sizeY: Double? = nil
    var ppem = (x: 0, y: 0)
    var pointSize: Float = 0
    var bold: (x: Float, y: Float)? = nil
    var isGrade = false
    var slant: Float = 0
    var showNames = true, showClusters = true, showPositions = true, showAdvances = true, showExtents = false, showFlags = false
    var verify = false

    init(_ arguments: [String]) throws {
        var positional: [String] = []
        var i = 0
        while i < arguments.count {
            let a = arguments[i]
            i += 1
            guard a.hasPrefix("--") else { positional.append(a); continue }
            var name = String(a.dropFirst(2)), inline: String? = nil
            if let eq = name.firstIndex(of: "=") { inline = String(name[name.index(after: eq)...]); name = String(name[..<eq]) }
            func value() throws -> String {
                if let inline { return inline }
                guard i < arguments.count else { throw UsageError(message: "--\(name) needs a value") }
                i += 1
                return arguments[i - 1]
            }
            func pair() throws -> (Double, Double) {
                let p = try value().split { $0 == " " || $0 == "," }.compactMap { Double($0) }
                guard let x = p.first else { throw UsageError(message: "--\(name) needs a number") }
                return (x, p.count > 1 ? p[1] : x)
            }
            switch name {
            case "font-file": positional.insert(try value(), at: 0)
            case "face-index": faceIndex = Int(try value()) ?? 0
            case "unicodes": unicodes = try Self.scalars(try value())
            case "text": unicodes = try value().unicodeScalars.map(\.value)
            case "unicodes-before": before = try Self.scalars(try value())
            case "unicodes-after": after = try Self.scalars(try value())
            case "text-before": before = try value().unicodeScalars.map(\.value)
            case "text-after": after = try value().unicodeScalars.map(\.value)
            case "single-par": singleParagraph = true
            case "glyphs": isGlyphMode = true
            case "shaper", "shapers":
                let v = try value()
                guard v.split(separator: ",").contains("ot") else { throw UsageError(message: "unsupported shaper \(v)") }
            case "font-funcs", "face-loader":
                guard try value() == "ot" else { throw UsageError(message: "unsupported \(name)") }
            case "features": features += Self.features(try value())
            case "variations": variations += Self.variations(try value())
            case "direction":
                direction = switch try value().lowercased().first {
                case "l": .leftToRight
                case "r": .rightToLeft
                case "t": .topToBottom
                case "b": .bottomToTop
                default: .invalid
                }
            case "script": script = Self.script(try value())
            case "language": language = try value()
            case "bot": options.insert(.beginningOfText)
            case "eot": options.insert(.endOfText)
            case "preserve-default-ignorables": options.insert(.preserveDefaultIgnorables)
            case "remove-default-ignorables": options.insert(.removeDefaultIgnorables)
            case "unsafe-to-concat": options.insert(.produceUnsafeToConcat)
            case "safe-to-insert-tatweel": options.insert(.produceSafeToInsertTatweel)
            case "cluster-level":
                guard let l = UInt8(try value()).flatMap(ClusterLevel.init(rawValue:)) else { throw UsageError(message: "bad cluster level") }
                clusterLevel = l
            case "invisible-glyph": invisible = UInt32(try value()) ?? 0
            case "not-found-glyph": notFound = UInt32(try value()) ?? 0
            case "not-found-variation-selector-glyph": notFoundSelector = UInt32(try value())
            case "font-size": if inline != "upem" { let p = try pair(); sizeX = p.0; sizeY = p.1 }
            case "font-ppem": let p = try pair(); ppem = (Int(p.0), Int(p.1))
            case "font-ptem": pointSize = Float(try value()) ?? 0
            case "font-bold", "font-grade": let p = try pair(); bold = (Float(p.0), Float(p.1)); isGrade = name == "font-grade"
            case "font-slant": slant = Float(try value()) ?? 0
            case "no-glyph-names": showNames = false
            case "no-clusters": showClusters = false
            case "no-positions": showPositions = false
            case "no-advances": showAdvances = false
            case "ned": showClusters = false; showAdvances = false
            case "show-extents": showExtents = true
            case "show-flags": showFlags = true
            case "verify": verify = true
            default: throw UsageError(message: "unknown option --\(name)")
            }
        }
        guard let f = positional.first else { throw UsageError(message: "no font file") }
        font = f
        if positional.count > 1 { if isGlyphMode { glyphs = positional[1] } else { unicodes = positional[1].unicodeScalars.map(\.value) } }
    }

    static func scalars(_ text: String) throws -> [UInt32] {
        let delimiters = Set("<+-|>{},;&#\\xXuUnNiI\n\t\u{B}\u{C}\r ")
        return try text.split { delimiters.contains($0) }.map {
            guard let v = UInt32($0, radix: 16) else { throw UsageError(message: "bad scalar \($0)") }
            return v
        }
    }

    static func script(_ text: String) -> Script {
        var s = Array(text.utf8.prefix(4))
        while s.count < 4 { s.append(0x20) }
        return Script(tag: Tag(ascii: String(decoding: [s[0] & ~0x20, s[1] | 0x20, s[2] | 0x20, s[3] | 0x20], as: UTF8.self)))
    }

    static func features(_ text: String) -> [FontFeature] {
        var t = Substring(text)
        if let q = t.first, q == "\"" || q == "'", t.count >= 2, t.last == q, !t.dropFirst().dropLast().contains(q) { t = t.dropFirst().dropLast() }
        return t.split(separator: ",").compactMap { FontFeature(parsing: String($0)) }
    }

    static func variations(_ text: String) -> [(Tag, Float)] {
        text.split { $0 == "," || $0 == " " }.compactMap {
            let kv = $0.split(separator: "=")
            guard kv.count == 2, let v = Float(kv[1]) else { return nil }
            return (Tag(ascii: String(kv[0])), v)
        }
    }
}

/// Fonts stay loaded between commands, as an application would keep them.
struct Library: ~Copyable {
    struct Entry { let face: ShapingFace; let names: GlyphNames }
    private var entries: [String: Entry] = [:]
    var buffer = ShapeBuffer()

    mutating func load(_ path: String, _ index: Int) throws -> Entry {
        let key = "\(path)#\(index)"
        if let e = entries[key] { return e }
        guard let data = FileManager.default.contents(atPath: path) else { throw UsageError(message: "cannot read \(path)") }
        let font = try FontFace(data: Array(data), index: index)
        // For testing: how much searching there may be before a font gets an index.
        let patience = ProcessInfo.processInfo.environment["SWIFT_SHAPE_PATIENCE"].flatMap { Int($0) }
        let e = Entry(face: ShapingFace(font, patience: patience), names: GlyphNames(font))
        if entries.count > 64 { entries.removeAll() }
        entries[key] = e
        return e
    }

    static func name(_ glyph: UInt32, _ names: GlyphNames) -> String {
        let n = names[glyph]
        return n.isEmpty || n.contains(where: { "\\]=@+,#|<".contains($0) }) ? "gid\(glyph)" : n
    }

    mutating func run(_ c: Command) throws -> String {
        let e = try load(c.font, c.faceIndex)
        if c.isGlyphMode { return glyphs(c, e) }
        let coordinates = e.face.font.normalizedCoordinates(for: c.variations)
        let font = ShapingFont(
            e.face, xScale: c.sizeX.map { Int32($0) }, yScale: c.sizeY.map { Int32($0) }, xPPEM: c.ppem.x, yPPEM: c.ppem.y,
            pointSize: c.pointSize, coordinates: coordinates,
            style: SyntheticStyle(boldX: c.bold?.x ?? 0, boldY: c.bold?.y ?? 0, keepsAdvances: c.isGrade, slant: c.slant))
        var out: [String] = []
        for line in c.singleParagraph ? [c.unicodes[...]] : c.unicodes.split(separator: 0x0A, omittingEmptySubsequences: false) {
            buffer.clear()
            buffer.options = c.options
            buffer.clusterLevel = c.clusterLevel
            buffer.invisibleGlyph = c.invisible
            buffer.notFoundGlyph = c.notFound
            buffer.notFoundVariationSelectorGlyph = c.notFoundSelector
            buffer.addScalars(Array(line))
            let before = Array(c.before.reversed())
            buffer.setContext(before: before.span, after: c.after.span)
            buffer.direction = c.direction
            if let s = c.script { buffer.script = s }
            buffer.language = LanguageTag(c.language)
            buffer.shape(with: font, features: c.features)
            out.append(serialize(c, e, font))
        }
        return out.joined(separator: "\n")
    }

    private func serialize(_ c: Command, _ e: Entry, _ font: ShapingFont) -> String {
        var s = "["
        let infos = buffer.infos, positions = buffer.positions
        var x: Int32 = 0, y: Int32 = 0
        for i in 0..<infos.count {
            let g = infos[i], p = positions[i]
            if i > 0 { s += "|" }
            s += c.showNames ? Self.name(g.codepoint, e.names) : "\(g.codepoint)"
            if c.showClusters { s += "=\(g.cluster)" }
            if c.showPositions {
                let dx = x &+ p.xOffset, dy = y &+ p.yOffset
                if dx != 0 || dy != 0 { s += "@\(dx),\(dy)" }
                if c.showAdvances {
                    s += "+\(p.xAdvance)"
                    if p.yAdvance != 0 { s += ",\(p.yAdvance)" }
                } else { x &+= p.xAdvance; y &+= p.yAdvance }
            }
            if c.showFlags, !g.flags.isEmpty { s += "#" + String(g.flags.rawValue, radix: 16, uppercase: true) }
            if c.showExtents {
                if let b = font.extents(of: g.codepoint) { s += "<\(b.xBearing),\(b.yBearing),\(b.width),\(b.height)>" } else { s += "<0,0,0,0>" }
            }
        }
        return s + "]"
    }

    /// Rewrites a glyph string with glyph indices for names.
    private func glyphs(_ c: Command, _ e: Entry) -> String {
        guard let text = c.glyphs else { return "" }
        var ids: [String: UInt32] = [:]
        for g in 0..<UInt32(e.face.glyphCount) { let name = e.names[g]; ids[name] = ids[name] ?? g }
        let body = text.drop { $0 == "[" }.prefix { $0 != "]" }
        let parts = body.split(separator: "|").map { item -> String in
            let name = String(item.prefix { !"=@+#<".contains($0) }), rest = item.dropFirst(name.count)
            let id = UInt32(name) ?? ids[name] ?? (name.hasPrefix("gid") ? UInt32(name.dropFirst(3)) : nil)
            return (id.map(String.init) ?? "?" + name) + rest
        }
        return "[" + parts.joined(separator: "|") + "]"
    }
}

/// Unbuffered, so that a driving script gets its answer right away.
func emit(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }

func process(_ arguments: [String], _ library: inout Library) -> Bool {
    do { emit(try library.run(Command(arguments))); return true }
    catch let e as UsageError { emit("error: \(e.message)"); return false }
    catch { emit("error: \(error)"); return false }
}

var library = Library()
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "--list-shapers", "--list-font-funcs", "--list-face-loaders": print("ot")
case "--batch":
    while let line = readLine() { _ = process(line.split(separator: ";").map(String.init), &library) }
case nil:
    print("usage: swift-shape FONT --unicodes=U+0041,… [--features=liga,-kern] [--variations=wght=600] [--direction=rtl] [--script=arab] [--language=ar] …")
default:
    exit(process(arguments, &library) ? 0 : 1)
}
