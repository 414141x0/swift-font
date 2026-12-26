// FontBench/Unpack.swift
// How long opening compressed fonts and streams takes, and a number that changes if what comes out does.

import ByteCodecs
import Foundation
import FontCore
import FontParser

/// `.br` and `.zz` are plain Brotli and zlib streams; everything else has to be a font.
func measureUnpacking(_ files: [String]) {
    for path in files {
        guard let data = loadFile(path) else { continue }
        var best = Double.infinity, sum: UInt64 = 0xCBF2_9CE4_8422_2325, size = 0
        func add(_ bytes: ArraySlice<UInt8>) { size += bytes.count; for b in bytes { sum = (sum ^ UInt64(b)) &* 0x100_0000_01B3 } }
        for run in 0..<6 {
            let begin = ContinuousClock.now
            let out: [UInt8]?
            if path.hasSuffix(".br") { out = try? Brotli.decompress(data.span) }
            else if path.hasSuffix(".zz") { out = try? Inflate.zlib(data.span) }
            else { out = nil }
            let face = out == nil ? try? FontFace(data: data) : nil
            best = min(best, (ContinuousClock.now - begin) / .milliseconds(1))
            if run > 0 { continue }
            if let out { add(out[...]) }
            for t in face?.tables ?? [] where t.tag != .head { sum = (sum ^ UInt64(t.tag.rawValue)) &* 0x100_0000_01B3; add(face!.data[t.range]) }
        }
        print("\(path.split(separator: "/").last ?? "") \(String(sum, radix: 16)) \(size) bytes \(best.formatted(.number.precision(.fractionLength(3)))) ms")
    }
}
