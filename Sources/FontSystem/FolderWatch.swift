// FontSystem/FolderWatch.swift
// Tells when something is added to folders or taken away.

import Foundation
#if canImport(Darwin)
import Dispatch
import Synchronization
import System
#endif

/// Watches folders and everything below them. Says nothing about what has changed.
package final class FolderWatch: Sendable {
    /// Something has changed, perhaps more than once.
    package let changes: AsyncStream<Void>
    private let folders: [String]
    private let out: AsyncStream<Void>.Continuation

    package init(_ folders: [String]) {
        self.folders = folders
        (changes, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        #if canImport(Darwin)
        update()
        #else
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
    private let sources = Mutex<[String: any DispatchSourceFileSystemObject]>([:])
    private static let queue = DispatchQueue(label: "SwiftFont.FolderWatch", qos: .utility)

    package func isWatching(_ path: String) -> Bool { sources.withLock { $0[path] != nil } }

    /// Follows folders that have come and gone. The kernel tells about each of them, so nothing runs in between.
    package func update() {
        // What shows up after folders were listed but before they were watched would go unnoticed. So list them again, until none is new.
        while watch(Self.existing(folders)) {}
    }

    /// Watches these and no others. Returns whether there were new ones.
    private func watch(_ wanted: Set<String>) -> Bool {
        sources.withLock { all in
            for (path, source) in all where !wanted.contains(path) || !source.data.isDisjoint(with: [.delete, .rename]) { source.cancel(); all[path] = nil }
            var isNew = false
            for path in wanted where all[path] == nil {
                guard let file = try? FileDescriptor.open(FilePath(path), .readOnly, options: .eventOnly) else { continue }
                let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file.rawValue, eventMask: [.write, .delete, .rename, .link], queue: Self.queue)
                let out = out
                source.setEventHandler { out.yield() }
                source.setCancelHandler { try? file.close() }
                source.activate()
                all[path] = source
                isNew = true
            }
            return isNew
        }
    }
    deinit { sources.withLock { for s in $0.values { s.cancel() } }; out.finish() }
    #else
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
