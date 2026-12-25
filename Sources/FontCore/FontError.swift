// FontCore/FontError.swift

public enum FontError: Error, Hashable, Sendable {
    /// Not a font, or not one that we know. The number is what the file starts with.
    case unknownFormat(UInt32)
    /// The file ends before its tables do, or a table contradicts itself.
    case damaged
    /// The font lacks a table that it can't do without.
    case missingTable(Tag)
    /// A collection has fewer fonts than that.
    case noSuchFont(Int)
    case decompressionFailed
    /// Something in the file asks for more work than any real font does.
    case tooComplex
    /// What was asked for isn't possible with this font.
    case unsupported
}
