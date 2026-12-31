// FontCoreText/Typesetting.swift
// Lines, runs, typesetters and frames under Core Text's names. Positions in text are UTF-16, and y points up.

import CG
import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontShaper
import FontText
import Sync

public final class CTRun {
    let run: GlyphRun, positions: Positions, attributes: [String: Any]
    /// Read when they are first asked for.
    lazy var glyphs: [CGGlyph] = run.glyphs.map { CGGlyph(truncatingIfNeeded: $0.rawValue) }
    lazy var places: [CGPoint] = run.positions.map { CGPoint($0) }
    /// How far each glyph moves the pen, and how far it is from where the pen is.
    lazy var steps: (advances: [CGSize], origins: [CGPoint]) = {
        let glyphs = run.glyphs, advances = run.advances, places = run.positions, pens = run.origins
        var all = glyphs.indices.map { i in
            PlacedGlyph(glyph: glyphs[i], index: i, advance: CGSize(width: CGFloat(advances[i]), height: 0),
                        origin: CGPoint(x: CGFloat(places[i].x - pens[i].x), y: CGFloat(places[i].y - pens[i].y)))
        }
        spreadKerning(&all, run.font)
        return (all.map(\.advance), all.map(\.origin))
    }()
    var advances: [CGSize] { steps.advances }
    lazy var indices: [CFIndex] = run.textOffsets.map { positions.unit($0) }
    init(_ r: GlyphRun, _ p: Positions, _ a: [String: Any]) { run = r; positions = p; attributes = a }
    func range(_ r: CFRange) -> Range<Int> {
        let n = run.count, a = min(max(r.location, 0), n)
        return a..<(r.length == 0 ? n : min(max(a, a + r.length), n))
    }
}

public final class CTLine {
    let line: Line
    let positions: Positions, dictionaries: [[String: Any]]
    /// Where the line's text starts in its own string, for lines that were made from a part.
    lazy var runs: [CTRun] = line.runs.map { CTRun($0, positions, dictionaries[$0.attributes.tag]) }
    init(_ l: Line, _ p: Positions, _ d: [[String: Any]]) { line = l; positions = p; dictionaries = d }
    func with(_ l: Line) -> CTLine { CTLine(l, positions, dictionaries) }

    func draw(at p: CGPoint, _ context: CGContext) {
        let scale = context.pixelsPerPoint, line = line
        ContextSink.draw(into: context) { sink in
            // Lines are drawn with y pointing down.
            sink.push(AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: Float(p.x), dy: Float(p.y)))
            painters.withFirstFree { $0.nextFrame(); line.draw(at: .zero, scale: scale, with: &$0, into: &sink) }
            sink.popTransform()
        }
    }
}

public final class CTTypesetter {
    var setter: Framesetter
    let source: Source
    /// For frames with vertical lines.
    lazy var vertical = CTTypesetter(source, vertical: true)
    init(_ s: Source, vertical: Bool = false) { source = s; setter = Framesetter(s.text, vertical: vertical) }
}
public final class CTFramesetter {
    let typesetter: CTTypesetter
    init(_ t: CTTypesetter) { typesetter = t }
}
public final class CTFrame {
    let path: CGPath, lines: [CTLine], origins: [CGPoint], drops: [CGFloat], range: CFRange, visible: CFRange, attributes: [String: Any]?, progression: CTFrameProgression
    init(_ f: Frame, _ path: CGPath, _ s: Source, _ a: [String: Any]?, _ p: CTFrameProgression) {
        self.path = path; attributes = a; progression = p
        lines = f.lines.map { CTLine($0, s.positions, s.dictionaries) }
        let box = path.boundingBox
        origins = f.origins.map { CGPoint(x: CGFloat($0.x) - box.minX, y: CGFloat(-$0.y) - box.minY) }
        // Core Text places lines of turned text by their alphabetic baseline, not by their middle.
        drops = f.lines.map { l in p == .topToBottom || l.runs.contains { $0.attributes.orientation == .mixed } ? 0 : CGFloat(((l.bounds.ascent + 0.5).rounded(.down) - (l.bounds.descent + 0.5).rounded(.down)) / 2) }
        range = s.positions.range(f.range); visible = s.positions.range(f.visibleRange)
    }
}

// MARK: - Text in pieces

/// Gives the text from `stringIndex` on, or as much of it as is at hand, with the attributes that all of it has. `nil` after the end. If only a part of the characters
/// counts, `charCount` says how many.
public typealias CTUniCharProviderCallback = (_ stringIndex: CFIndex, _ charCount: inout CFIndex, _ attributes: inout [String: Any]?, _ refCon: Any?) -> [UniChar]?
/// Hears that a piece has been read.
public typealias CTUniCharDisposeCallback = (_ chars: [UniChar], _ refCon: Any?) -> Void

extension CFAttributedString {
    fileprivate convenience init(from provide: CTUniCharProviderCallback, _ dispose: CTUniCharDisposeCallback?, _ refCon: Any?) {
        var units: [UniChar] = [], runs: [(end: Int, attributes: [Key: Any])] = []
        while true {
            var count = CFIndex.max, attributes: [Key: Any]?
            guard let piece = provide(units.count, &count, &attributes, refCon) else { break }
            let n = min(count, piece.count)
            if n > 0 { units += piece[..<n]; runs.append((units.count, attributes ?? [:])) }
            dispose?(piece, refCon)
            if n <= 0 { break }
        }
        // Pairs of units may have come in two pieces, so only the whole is text.
        self.init(String(decoding: units, as: UTF16.self), runs)
    }
}

// MARK: - Runs

public func CTRunGetGlyphCount(_ run: CTRun) -> CFIndex { run.run.count }
public func CTRunGetAttributes(_ run: CTRun) -> [String: Any] {
    // The font that is used may be another than the one asked for.
    var a = run.attributes
    let wanted = a[kCTFontAttributeName] as? CTFont ?? defaultFont
    a[kCTFontAttributeName] = wanted.font == run.run.font ? wanted : CTFont(run.run.font)
    return a
}
public func CTRunGetStatus(_ run: CTRun) -> CTRunStatus {
    var status = CTRunStatus(rawValue: run.run.status.rawValue)
    if run.steps.origins.contains(where: { $0 != .zero }) { status.insert(.hasOrigins) }
    return status
}
/// How far the first glyph is from where the run starts.
public func CTRunGetInitialAdvance(_ run: CTRun) -> CGSize {
    run.steps.origins.first.map { CGSize(width: $0.x, height: $0.y) } ?? .zero
}
public func CTRunGetGlyphsPtr(_ run: CTRun) -> [CGGlyph]? { run.glyphs }
public func CTRunGetPositionsPtr(_ run: CTRun) -> [CGPoint]? { run.places }
public func CTRunGetAdvancesPtr(_ run: CTRun) -> [CGSize]? { run.advances }
public func CTRunGetStringIndicesPtr(_ run: CTRun) -> [CFIndex]? { run.indices }

/// Copies into a buffer that has room, or makes it big enough.
private func copy<T>(_ from: [T], _ r: Range<Int>, _ to: inout [T]) {
    for (k, i) in r.enumerated() { if k < to.count { to[k] = from[i] } else { to.append(from[i]) } }
}
public func CTRunGetGlyphs(_ run: CTRun, _ range: CFRange, _ buffer: inout [CGGlyph]) { copy(run.glyphs, run.range(range), &buffer) }
public func CTRunGetPositions(_ run: CTRun, _ range: CFRange, _ buffer: inout [CGPoint]) { copy(run.places, run.range(range), &buffer) }
public func CTRunGetAdvances(_ run: CTRun, _ range: CFRange, _ buffer: inout [CGSize]) { copy(run.advances, run.range(range), &buffer) }
public func CTRunGetStringIndices(_ run: CTRun, _ range: CFRange, _ buffer: inout [CFIndex]) { copy(run.indices, run.range(range), &buffer) }
/// Advances, and how far each glyph is from where the pen is.
public func CTRunGetBaseAdvancesAndOrigins(_ run: CTRun, _ range: CFRange, _ advances: inout [CGSize], _ origins: inout [CGPoint]) {
    let r = run.range(range)
    copy(run.steps.advances, r, &advances)
    copy(run.steps.origins, r, &origins)
}
public func CTRunGetStringRange(_ run: CTRun) -> CFRange { run.positions.range(run.run.range) }
public func CTRunGetTypographicBounds(_ run: CTRun, _ range: CFRange) -> TypographicBounds { run.run.bounds(of: run.range(range)) }
@discardableResult
public func CTRunGetTypographicBounds(_ run: CTRun, _ range: CFRange, _ ascent: inout CGFloat, _ descent: inout CGFloat, _ leading: inout CGFloat) -> Double {
    let b = run.run.bounds(of: run.range(range))
    ascent = CGFloat(b.ascent); descent = CGFloat(b.descent); leading = CGFloat(b.leading)
    return Double(b.width)
}
public func CTRunGetTypographicBounds(_ run: CTRun, _ range: CFRange, _: Never?, _: Never?, _: Never?) -> Double { Double(run.run.bounds(of: run.range(range)).width) }
public func CTRunGetImageBounds(_ run: CTRun, _ context: CGContext?, _ range: CFRange) -> CGRect {
    let box = CGRect(run.run.imageBounds(of: run.range(range))), at = context?.textPosition ?? .zero
    return box.isEmpty ? box : box.offsetBy(dx: at.x, dy: at.y)
}
public func CTRunGetTextMatrix(_ run: CTRun) -> CGAffineTransform { CGAffineTransform(run.run.textMatrix) }
public func CTRunDraw(_ run: CTRun, _ context: CGContext, _ range: CFRange) {
    context.within(context.textMatrix) {
        let scale = context.pixelsPerPoint, glyphs = run.run, range = run.range(range)
        ContextSink.draw(into: context) { sink in
            sink.push(AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: 0, dy: 0))
            painters.withFirstFree { $0.nextFrame(); glyphs.draw(range, at: .zero, scale: scale, with: &$0, into: &sink) }
            sink.popTransform()
        }
    }
}

// MARK: - Lines

/// They know the words of the last lines. A thread alone always gets the same one, others at the same time have their own.
private let shapers = PerCore<TextShaper> { TextShaper() }
public func CTLineCreateWithAttributedString(_ string: CFAttributedString) -> CTLine {
    let s = Source(string), text = s.text
    let line = shapers.withFirstFree { shaper in
        var own = TextShaper()
        swap(&own, &shaper)
        var t = Typesetter(text, shaper: own)
        let line = t.line(0..<text.count)
        shaper = t.finish()
        return line
    }
    return CTLine(line, s.positions, s.dictionaries)
}
public func CTLineCreateWithUniCharProvider(_ provide: CTUniCharProviderCallback, _ dispose: CTUniCharDisposeCallback? = nil, _ refCon: Any? = nil) -> CTLine {
    CTLineCreateWithAttributedString(CFAttributedString(from: provide, dispose, refCon))
}
public func CTLineCreateTruncatedLine(_ line: CTLine, _ width: Double, _ truncationType: CTLineTruncationType, _ truncationToken: CTLine?) -> CTLine? {
    let how: Line.Truncation = switch truncationType { case .start: .start; case .end: .end; case .middle: .middle }
    // The token's runs find their attributes behind the line's own.
    let n = line.dictionaries.count
    return line.line.truncated(to: Float(width), at: how, token: truncationToken?.line.tagged { $0 + n }).map { CTLine($0, line.positions, line.dictionaries + (truncationToken?.dictionaries ?? [])) }
}
public func CTLineCreateJustifiedLine(_ line: CTLine, _ justificationFactor: CGFloat, _ justificationWidth: Double) -> CTLine? {
    line.line.justified(to: Float(justificationWidth), factor: Float(justificationFactor)).map(line.with)
}
public func CTLineGetGlyphCount(_ line: CTLine) -> CFIndex { line.line.glyphCount }
public func CTLineGetGlyphRuns(_ line: CTLine) -> [CTRun] { line.runs }
public func CTLineGetStringRange(_ line: CTLine) -> CFRange { line.positions.range(line.line.range) }
public func CTLineGetPenOffsetForFlush(_ line: CTLine, _ flushFactor: CGFloat, _ flushWidth: Double) -> Double {
    max(0, Double(line.line.penOffset(flush: min(max(Float(flushFactor), 0), 1), width: Float(flushWidth))))
}
public func CTLineDraw(_ line: CTLine, _ context: CGContext) {
    context.within(context.textMatrix) { line.draw(at: .zero, context) }
}
public func CTLineGetTypographicBounds(_ line: CTLine) -> TypographicBounds { line.line.bounds }
@discardableResult
public func CTLineGetTypographicBounds(_ line: CTLine, _ ascent: inout CGFloat, _ descent: inout CGFloat, _ leading: inout CGFloat) -> Double {
    let b = line.line.bounds
    ascent = CGFloat(b.ascent); descent = CGFloat(b.descent); leading = CGFloat(b.leading)
    return Double(b.width)
}
public func CTLineGetTypographicBounds(_ line: CTLine, _: Never?, _: Never?, _: Never?) -> Double { Double(line.line.bounds.width) }
public func CTLineGetBoundsWithOptions(_ line: CTLine, _ options: CTLineBoundsOptions) -> CGRect { CGRect(line.line.bounds(Line.BoundsOptions(rawValue: UInt32(truncatingIfNeeded: options.rawValue)))) }
public func CTLineGetTrailingWhitespaceWidth(_ line: CTLine) -> Double { Double(line.line.trailingWhitespaceWidth) }
public func CTLineGetImageBounds(_ line: CTLine, _ context: CGContext?) -> CGRect {
    let box = CGRect(line.line.imageBounds), at = context?.textPosition ?? .zero
    return box.isEmpty ? box : box.offsetBy(dx: at.x, dy: at.y)
}
public func CTLineGetStringIndexForPosition(_ line: CTLine, _ position: CGPoint) -> CFIndex { line.positions.unit(line.line.index(at: Float(position.x))) }
public func CTLineGetOffsetForStringIndex(_ line: CTLine, _ charIndex: CFIndex, _ secondaryOffset: inout CGFloat) -> CGFloat {
    let o = line.line.offsets(at: line.positions.byte(charIndex))
    secondaryOffset = CGFloat(max(o.beforeNext, o.afterPrevious))
    return CGFloat(min(o.beforeNext, o.afterPrevious))
}
public func CTLineGetOffsetForStringIndex(_ line: CTLine, _ charIndex: CFIndex, _: Never? = nil) -> CGFloat { var o: CGFloat = 0; return CTLineGetOffsetForStringIndex(line, charIndex, &o) }
/// Set `stop` to end early.
public func CTLineEnumerateCaretOffsets(_ line: CTLine, _ block: (_ offset: Double, _ charIndex: CFIndex, _ leadingEdge: Bool, _ stop: inout Bool) -> Void) {
    var stop = false
    line.line.forEachCaret { x, offset, isLeading in if !stop { block(Double(x), line.positions.unit(offset), isLeading, &stop) } }
}

// MARK: - Typesetters

public func CTTypesetterCreateWithAttributedString(_ string: CFAttributedString) -> CTTypesetter { CTTypesetter(Source(string)) }
/// There is no limit on the work that a text may take, since it grows only with its length.
public func CTTypesetterCreateWithAttributedStringAndOptions(_ string: CFAttributedString, _ options: [String: Any]?) -> CTTypesetter? {
    var s = Source(string)
    if let level = number(options?[kCTTypesetterOptionForcedEmbeddingLevel]) {
        s.text.update(0..<s.text.count) { $0.directions = [Int(level) & 1 == 1 ? .rightToLeftOverride : .leftToRightOverride] }
        s.text.updateParagraphs(0..<s.text.count) { $0.direction = Int(level) & 1 == 1 ? .rightToLeft : .leftToRight }
    }
    return CTTypesetter(s)
}
public func CTTypesetterCreateWithUniCharProviderAndOptions(_ provide: CTUniCharProviderCallback, _ dispose: CTUniCharDisposeCallback? = nil, _ refCon: Any? = nil,
                                                            _ options: [String: Any]? = nil) -> CTTypesetter? {
    CTTypesetterCreateWithAttributedStringAndOptions(CFAttributedString(from: provide, dispose, refCon), options)
}
public func CTTypesetterCreateLineWithOffset(_ typesetter: CTTypesetter, _ range: CFRange, _ offset: Double) -> CTLine {
    let s = typesetter.source
    return CTLine(typesetter.setter.typesetter.line(s.positions.bytes(range), offset: Float(offset)), s.positions, s.dictionaries)
}
public func CTTypesetterCreateLine(_ typesetter: CTTypesetter, _ range: CFRange) -> CTLine { CTTypesetterCreateLineWithOffset(typesetter, range, 0) }
/// How many characters fit, counted from `startIndex`.
public func CTTypesetterSuggestLineBreakWithOffset(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double, _ offset: Double) -> CFIndex {
    let p = typesetter.source.positions
    return p.unit(typesetter.setter.typesetter.lineBreak(from: p.byte(startIndex), width: Float(width), offset: Float(offset))) - startIndex
}
public func CTTypesetterSuggestLineBreak(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double) -> CFIndex { CTTypesetterSuggestLineBreakWithOffset(typesetter, startIndex, width, 0) }
public func CTTypesetterSuggestClusterBreakWithOffset(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double, _ offset: Double) -> CFIndex {
    let p = typesetter.source.positions
    return p.unit(typesetter.setter.typesetter.clusterBreak(from: p.byte(startIndex), width: Float(width), offset: Float(offset))) - startIndex
}
public func CTTypesetterSuggestClusterBreak(_ typesetter: CTTypesetter, _ startIndex: CFIndex, _ width: Double) -> CFIndex { CTTypesetterSuggestClusterBreakWithOffset(typesetter, startIndex, width, 0) }

// MARK: - Frames

public func CTFramesetterCreateWithAttributedString(_ string: CFAttributedString) -> CTFramesetter { CTFramesetter(CTTypesetter(Source(string))) }
public func CTFramesetterCreateWithTypesetter(_ typesetter: CTTypesetter) -> CTFramesetter { CTFramesetter(typesetter) }
public func CTFramesetterGetTypesetter(_ framesetter: CTFramesetter) -> CTTypesetter { framesetter.typesetter }

private let flip = AffineTransform2D(xx: 1, yx: 0, xy: 0, yy: -1, dx: 0, dy: 0)
private func options(_ a: [String: Any]?) -> (FrameOptions, CTFrameProgression) {
    var o = FrameOptions()
    o.lineHeight = .coreText
    let p = a?[kCTFrameProgressionAttributeName] as? CTFrameProgression ?? number(a?[kCTFrameProgressionAttributeName]).flatMap { CTFrameProgression(rawValue: UInt32($0)) } ?? .topToBottom
    o.progression = switch p { case .topToBottom: .topToBottom; case .rightToLeft: .rightToLeft; case .leftToRight: .leftToRight }
    func rule(_ v: Any?) -> FillRule { v as? CTFramePathFillRule == .windingNumber || number(v) == 1 ? .nonZero : .evenOdd }
    o.fillRule = rule(a?[kCTFramePathFillRuleAttributeName])
    o.margin = Float(number(a?[kCTFramePathWidthAttributeName]) ?? 0) / 2
    o.maximumLines = number(a?[kCTFrameMaximumNumberOfLinesAttributeName]).flatMap { Int(exactly: $0) } ?? 0
    for e in a?[kCTFrameClippingPathsAttributeName] as? [Any] ?? [] {
        if let p = e as? CGPath { o.exclusions.append(.init(Path(p, flip))) }
        else if let d = e as? [String: Any], let p = d[kCTFramePathClippingPathAttributeName] as? CGPath {
            o.exclusions.append(.init(Path(p, flip), rule(d[kCTFramePathFillRuleAttributeName]), margin: Float(number(d[kCTFramePathWidthAttributeName]) ?? 0) / 2))
        }
    }
    return (o, p)
}
public func CTFramesetterCreateFrame(_ framesetter: CTFramesetter, _ stringRange: CFRange, _ path: CGPath, _ frameAttributes: [String: Any]?) -> CTFrame {
    let (o, p) = options(frameAttributes), t = p == .topToBottom ? framesetter.typesetter : framesetter.typesetter.vertical
    return CTFrame(t.setter.frame(in: Path(path, flip), t.source.positions.bytes(stringRange), options: o), path, t.source, frameAttributes, p)
}
public func CTFramesetterSuggestFrameSizeWithConstraints(_ framesetter: CTFramesetter, _ stringRange: CFRange, _ frameAttributes: [String: Any]?, _ constraints: CGSize, _ fitRange: inout CFRange) -> CGSize {
    let (o, p) = options(frameAttributes), t = p == .topToBottom ? framesetter.typesetter : framesetter.typesetter.vertical
    let s = t.setter.suggestedSize(t.source.positions.bytes(stringRange), width: Float(constraints.width), height: Float(constraints.height), options: o)
    fitRange = t.source.positions.range(s.fits)
    return CGSize(width: CGFloat(s.width), height: CGFloat(s.height))
}
public func CTFramesetterSuggestFrameSizeWithConstraints(_ framesetter: CTFramesetter, _ stringRange: CFRange, _ frameAttributes: [String: Any]?, _ constraints: CGSize, _: Never?) -> CGSize {
    var r = CFRange()
    return CTFramesetterSuggestFrameSizeWithConstraints(framesetter, stringRange, frameAttributes, constraints, &r)
}
public func CTFrameGetStringRange(_ frame: CTFrame) -> CFRange { frame.range }
public func CTFrameGetVisibleStringRange(_ frame: CTFrame) -> CFRange { frame.visible }
public func CTFrameGetPath(_ frame: CTFrame) -> CGPath { frame.path }
public func CTFrameGetFrameAttributes(_ frame: CTFrame) -> [String: Any]? { frame.attributes }
public func CTFrameGetLines(_ frame: CTFrame) -> [CTLine] { frame.lines }
/// From the lower left corner of the path's bounding box.
public func CTFrameGetLineOrigins(_ frame: CTFrame, _ range: CFRange, _ origins: inout [CGPoint]) {
    let a = min(max(range.location, 0), frame.origins.count)
    let all = zip(frame.origins, frame.drops).map { CGPoint(x: $0.x - $1, y: $0.y) }
    copy(all, a..<(range.length == 0 ? all.count : min(max(a, a + range.length), all.count)), &origins)
}
public func CTFrameDraw(_ frame: CTFrame, _ context: CGContext) {
    let box = frame.path.boundingBox
    for (line, at) in zip(frame.lines, frame.origins) { line.draw(at: CGPoint(x: at.x + box.minX, y: at.y + box.minY), context) }
}
