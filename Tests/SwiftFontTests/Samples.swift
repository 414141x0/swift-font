// Fonts, texts and cases that tests read. They aren't part of the repository.

import Foundation
import Testing

enum Samples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Samples")

    /// A file or folder of the samples. Without it, the test ends here and counts as skipped.
    static func url(_ path: String) throws -> URL {
        let url = folder.appendingPathComponent(path)
        if !FileManager.default.fileExists(atPath: url.path) { try Test.cancel("there is no Tests/Samples/\(path)") }
        return url
    }
    static func bytes(_ path: String) throws -> [UInt8] { Array(try Data(contentsOf: url(path))) }
}
