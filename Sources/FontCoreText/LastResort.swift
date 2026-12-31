// FontCoreText/LastResort.swift
// A font with a box for every character, for machines that don't have Apple's.

import FontCore
import FontParser
import FontShaper
import FontText

let lastResort: FontDescriptor = {
    guard let face = try? ShapingFace(data: LastResortFont.data) else { preconditionFailure("The font made here can't be read.") }
    return FontDescriptor(face)
}()

private enum LastResortFont {
    private static let em = 1000, width = 700, top = 750, side = 60, line = 40
    private static func table(_ numbers: [Int]) -> [UInt8] { numbers.reduce(into: []) { $0.put16($1) } }

    static var data: [UInt8] {
        // The outer edge goes around clockwise and the inner one the other way, which leaves a frame.
        let right = width - side, x = [side, 0, right - side, 0, line + side - right, right - side - 2 * line, 0, side + 2 * line - right]
        let y = [0, top, 0, -top, line, 0, top - 2 * line, 0]
        let box = table([2, side, 0, right, top, 3, 7, 0]) + [UInt8](repeating: 1, count: 8) + table(x + y)
        var characters = table([0, 1, 3, 10, 0, 12, 13, 0, 0, 28, 0, 0, 0, 1])
        for v in [0, 0x10FFFF, 1] { characters.put32(v) }

        let text = Array("LastResort".utf16).map { Int($0) }, regular = Array("Regular".utf16).map { Int($0) }, n = text.count * 2
        // Family, style, full and PostScript name, all out of the same letters.
        let names = [0, 4, 54, 3, 1, 0x409, 1, n, 0, 3, 1, 0x409, 2, regular.count * 2, n, 3, 1, 0x409, 4, n, 0, 3, 1, 0x409, 6, n, 0]
        return FontFile.write(0x0001_0000, [
            (.head, table([1, 0, 1, 0, 0, 0, 0x5F0F, 0x3CF5, 3, em, 0, 0, 0, 0, 0, 0, 0, 0, side, 0, right, top, 0, 8, 2, 0, 0])),
            (.hhea, table([1, 0, 800, -200, 0, width, side, side, right, 1, 0, 0, 0, 0, 0, 0, 0, 1])),
            (.maxp, table([1, 0, 2, 8, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])),
            (.os2, table([4, width, 400, 5, 0, 650, 600, 0, 75, 650, 600, 0, 350, 50, 300, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x40, 0, 0xFFFF, 800, -200, 0, 800, 200, 0, 0, 0, 0, 500, 700, 0, 0x20, 1])),
            (.hmtx, table([width, side, side])), (.loca, table([0, 0, box.count / 2])), (.glyf, box), (.cmap, characters),
            (.name, table(names + text + regular)), (.post, table([3, 0, 0, 0, -100, 50, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
        ])
    }
}
