// FontSystem/FontFiles.swift
// Opening font files without keeping more of them in memory than is needed.

import FontCore
import Foundation
import FontParser

extension FontFace {
    /// A font from a file. Of a collection, only the tables of this font are loaded; of the system's emoji only the pictures that are drawn, and of PingFang
    /// only the outlines.
    public init?(path: String, index: Int = 0) {
        guard let file = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
        // Other files may change while they are open, but what is on the system's volume can't.
        if let made = Self.compact(file, index, leavesMost: path.hasPrefix("/System/")) { self = made; return }
        guard let made = try? FontFace(data: Array(file), index: index) else { return nil }
        self = made
    }

    /// `nil` if there is nothing to leave out.
    private static func compact(_ file: Data, _ index: Int, leavesMost: Bool) -> FontFace? {
        let b = FontBytes(file.bytes), isCollection = b.tag(0) == "ttcf"
        guard index >= 0, index < (isCollection ? b.u32(8) : 1) else { return nil }
        let start = isCollection ? b.u32(12 &+ index &* 4) : 0, n = b.fit(b.u16(start &+ 4), start &+ 12, 16)
        guard [0x10000, 0x4F54_544F, 0x7472_7565].contains(b.u32(start)) else { return nil }
        var left = 0..<0, record = 0, out: [UInt8] = []
        out.append(b, start..<start &+ 12 &+ n &* 16)
        for i in 0..<n {
            let r = 12 &+ i &* 16, at = b.u32(start &+ r &+ 8), size = b.u32(start &+ r &+ 12)
            guard at &+ size <= b.count else { return nil }
            if leavesMost, left.isEmpty, b.tag(start &+ r) == .sbix || b.tag(start &+ r) == .hvgl { left = at..<at &+ size; record = r; continue }
            out.pad(to: 4)
            out.set32(out.count, at: r &+ 8)
            out.append(b, at..<at &+ size)
        }
        if left.isEmpty { return isCollection ? try? FontFace(data: out) : nil }
        // The parts of outlines begin where numbers of eight bytes may.
        out.pad(to: 8)
        out.set32(out.count, at: record &+ 8)
        let shift = left.lowerBound - out.count
        return try? FontFace(data: out, outside: OutsideTable(out.count..<out.count + left.count) { r in
            var part: [UInt8] = []
            part.append(FontBytes(file.bytes), r.lowerBound + shift..<r.upperBound + shift)
            return part
        })
    }
}
