// FontBuilding/TableWriter.swift
// For tables that a design has no words for.

import FontCore
import FontSubsetter

/// Writes a table from numbers and offsets to other parts of it. Equal parts are stored once, and in an order in which all offsets fit.
///
///     var table = TableWriter()
///     table.uint16(1)
///     table.offset(to: TableWriter { $0.uint16(7) })
///     design.tables["DEMO"] = table.bytes
public struct TableWriter: Sendable {
    public enum OffsetSize: Int, Sendable { case two = 2, three, four }
    private struct Part: Sendable { var at: Int; var size: OffsetSize; var table: TableWriter? }
    private var own: [UInt8] = []
    private var parts: [Part] = []

    public init() {}
    public init(_ write: (inout TableWriter) -> Void) { write(&self) }

    public mutating func uint8(_ v: Int) { own.put8(v) }
    public mutating func uint16(_ v: Int) { own.put16(v) }
    public mutating func uint24(_ v: Int) { own.put8(v &>> 16); own.put16(v) }
    public mutating func uint32(_ v: Int) { own.put32(v) }
    public mutating func fixed(_ v: Float) { own.put32(Int((Double(v) * 65536).rounded())) }
    public mutating func f2dot14(_ v: Float) { own.put16(Int((v * 16384).rounded())) }
    public mutating func tag(_ t: Tag) { own.put32(Int(t.rawValue)) }
    public mutating func bytes(_ b: [UInt8]) { own += b }
    /// Counts from the start of this table. 0 for `nil`.
    public mutating func offset(to table: TableWriter?, _ size: OffsetSize = .two) {
        parts.append(Part(at: own.count, size: size, table: table))
        own.append(contentsOf: repeatElement(0, count: size.rawValue))
    }
    /// How long it is without the other parts.
    public var count: Int { own.count }

    /// Everything in one piece, or `nil` if the offsets are too small for it.
    public var bytes: [UInt8]? {
        var graph = TableGraph()
        return graph.pack(draft(&graph))
    }
    private func draft(_ graph: inout TableGraph) -> Draft {
        var d = Draft(), at = 0
        for p in parts {
            d.bytes += own[at..<p.at]
            d.link(p.table.map { let inner = $0.draft(&graph); return graph.add(inner) }, width: p.size.rawValue)
            at = p.at &+ p.size.rawValue
        }
        d.bytes += own[at...]
        return d
    }
}
