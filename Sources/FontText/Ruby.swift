// FontText/Ruby.swift
// Room and places for annotations beside text.

import FontCore
import FontDrawing
import FontGraphics
import FontLayout
import FontParser
import FontShaper
import FontUnicode

extension RubyAnnotation {
    /// The annotation for one position as a line, no wider than `room` if it is to fit.
    func line(_ text: String, for base: TextAttributes, room: Float, tracking: Float = 0, vertical: Bool) -> Line {
        var a = TextAttributes(font?.withSize(base.font.size * sizeFactor) ?? base.font.withSize(base.font.size * sizeFactor), color: color ?? base.foregroundColor)
        a.language = base.language
        a.tracking = tracking
        var line = Line(AttributedText(text, a), vertical: vertical)
        if scalesToFit, line.bounds.width > room, room > 0 {
            a.font = a.font.withSize(a.font.size * room / line.bounds.width)
            line = Line(AttributedText(text, a), vertical: vertical)
        }
        return line
    }

    /// Extra room that the text needs around it.
    func padding(for base: TextAttributes, width: Float, vertical: Bool) -> (before: Float, after: Float) {
        var before: Float = 0, after: Float = 0
        let small = base.font.size * sizeFactor
        for p in [Position.before, .after] {
            guard let text = self[p] else { continue }
            let extra = line(text, for: base, room: width, vertical: vertical).bounds.width - width
            if extra <= 0 { continue }
            // It may reach half a character over its neighbours.
            let left = overhang == .automatic || overhang == .start ? small / 2 : 0, right = overhang == .automatic || overhang == .end ? small / 2 : 0
            let share: Float = alignment == .start ? 0 : alignment == .end ? 1 : 0.5
            before = max(before, extra * share - left); after = max(after, extra * (1 - share) - right)
        }
        if self[.interCharacter] != nil { after = max(after, small) }
        if let text = self[.inline] { after += line(text, for: base, room: .infinity, vertical: vertical).bounds.width }
        return (max(0, before), max(0, after))
    }
}

extension Line {
    /// Places all annotations of this line's text.
    mutating func annotate(_ rubies: [(range: Range<Int>, tag: Int, before: Float, after: Float)]) {
        for r in rubies where r.range.lowerBound >= range.lowerBound && r.range.upperBound <= range.upperBound {
            let base = attributes[r.tag]
            guard let ruby = base.ruby, let box = selection(r.range).first else { continue }
            let all = selection(r.range).reduce(box) { min($0.lowerBound, $1.lowerBound)...max($0.upperBound, $1.upperBound) }
            // White space for the annotation isn't text.
            let left = all.lowerBound + (isRightToLeft ? r.after : r.before), width = all.upperBound - all.lowerBound - r.before - r.after
            let up = isVertical ? base.font.size / 2 : base.font.ascent, down = isVertical ? base.font.size / 2 : base.font.descent
            for p in RubyAnnotation.Position.allCases {
                guard let text = ruby[p] else { continue }
                switch p {
                case .before, .after:
                    var line = ruby.line(text, for: base, room: width, vertical: isVertical)
                    let slack = width - line.bounds.width, n = Float(max(text.count, 1))
                    var x = left + slack / 2
                    var how = ruby.alignment
                    if how == .automatic || how == .lineEdge {
                        let isAtStart = left < 0.01, isAtEnd = left + width > bounds.width - trailingWhitespaceWidth - 0.01
                        how = ruby.alignment == .lineEdge && isAtStart != isAtEnd ? (isAtStart ? .start : .end) : slack > 0 ? .distributeSpace : .center
                    }
                    switch how {
                    case .start: x = left
                    case .end: x = left + slack
                    case .distributeLetter where slack > 0 && n > 1:
                        line = ruby.line(text, for: base, room: width, tracking: slack / (n - 1), vertical: isVertical); x = left
                    case .distributeSpace where slack > 0:
                        line = ruby.line(text, for: base, room: width, tracking: slack / n, vertical: isVertical); x = left + slack / n / 2
                    default: break
                    }
                    let h = isVertical ? line.attributes[0].font.size / 2 : line.bounds.descent, g = isVertical ? h : line.bounds.ascent
                    let y = p == .before ? up + h : -down - g
                    annotations.append(Annotation(line: line, x: x, y: y))
                    if p == .before { bounds.ascent = max(bounds.ascent, up + h + g) } else { bounds.descent = max(bounds.descent, down + g + h) }
                case .interCharacter:
                    // One below the other, to the right of the text.
                    let lines = text.map { ruby.line(String($0), for: base, room: .infinity, vertical: false) }
                    let step = base.font.size * ruby.sizeFactor
                    var y = base.font.capHeight / 2 + step * Float(lines.count) / 2 - step * 0.88
                    for l in lines { annotations.append(Annotation(line: l, x: left + width, y: y, isStacked: true)); y -= step }
                case .inline:
                    annotations.append(Annotation(line: ruby.line(text, for: base, room: .infinity, vertical: isVertical), x: left + width, y: 0))
                }
            }
        }
    }

    /// Lets annotations follow text that has been moved within its line.
    mutating func placeAnnotations(moving old: Line) {
        for i in annotations.indices {
            let center = annotations[i].x + annotations[i].line.bounds.width / 2, at = old.index(at: center)
            annotations[i].x += offset(at: at) - old.offset(at: at)
        }
    }
}
