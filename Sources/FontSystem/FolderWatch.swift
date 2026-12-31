// FontSystem/FolderWatch.swift
// Tells when something is added to folders or taken away.

import Foundation
#if canImport(Darwin)
package import Events
#else
import Sync
#endif

/// Watches folders and everything below them. Says nothing about what has changed.
package final class FolderWatch: Sendable {
    private let folders: [String]

    package init(_ folders: [String]) {
        self.folders = folders
        #if canImport(Darwin)
        update()
        #else
        (changes, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        let folders = folders, out = out
        poll.withLock { $0 = Task {
            var last = Self.stamps(folders)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let now = Self.stamps(folders)
                if now != last { last = now; out.yield() }
            }
        } }
        #endif
    }

    /// All folders that exist, and for those that don't the closest one above, where they would show up.
    private static func existing(_ folders: [String]) -> Set<String> {
        var out: Set<String> = []
        for folder in folders {
            var top = folder
            while !isFolder(top) {
                let above = (top as NSString).deletingLastPathComponent
                if above == top || above.isEmpty { break }
                top = above
            }
            out.insert(top)
            guard top == folder, let all = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for case let url as URL in all where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { out.insert(url.path) }
        }
        return out
    }

    private static func isFolder(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    #if canImport(Darwin)
    private let events = SystemEvents()

    /// Something has changed. Changes that nobody has asked for yet come together.
    package var changes: SystemEvents { events }
    package func isWatching(_ path: String) -> Bool { events.contains(.file(path)) }

    /// Follows folders that have come and gone. The kernel tells about each of them, so nothing runs in between.
    package func update() {
        // What has happened so far is seen now.
        events.takePending()
        // What shows up after folders were listed but before they were watched would go unnoticed. So list them again, until none is new.
        while watch(Self.existing(folders)) {}
    }
    /// Watches these and no others. Returns whether there were new ones.
    private func watch(_ wanted: Set<String>) -> Bool {
        for case .file(let path, _) in events.sources where !wanted.contains(path) { events.remove(.file(path)) }
        var isNew = false
        for path in wanted where !isWatching(path) { if events.add(.file(path)) { isNew = true } }
        return isNew
    }
    #else
    /// Something has changed, perhaps more than once.
    package let changes: AsyncStream<Void>
    private let out: AsyncStream<Void>.Continuation
    private let poll = Mutex<Task<Void, Never>?>(nil)
    package func update() {}
    private static func stamps(_ folders: [String]) -> [String: Date] {
        var out: [String: Date] = [:]
        for path in existing(folders) { out[path] = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
        return out
    }
    deinit { poll.withLock { $0?.cancel() }; out.finish() }
    #endif
}
