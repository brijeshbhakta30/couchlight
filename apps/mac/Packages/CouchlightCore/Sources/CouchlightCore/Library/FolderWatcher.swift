import CoreServices
import Foundation

/// Reports when something changes inside the library folders.
public final class FolderWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "folder-watcher", qos: .utility)
    private let changed: @Sendable (Set<Int64>) -> Void
    // Both are only used on the queue.
    private var stream: FSEventStreamRef?
    private var roots: [Int64: String] = [:]

    /// - Parameter changed: called on a background queue with the folders that changed.
    public init(changed: @escaping @Sendable (Set<Int64>) -> Void) { self.changed = changed }

    deinit { stop() }

    /// Watches these folders instead of any earlier ones.
    public func watch(_ folders: [Int64: URL]) {
        // Changes are reported by the real path, without symbolic links.
        let paths = folders.compactMapValues { url -> String? in
            guard let path = realpath(url.path, nil) else { return nil }
            defer { free(path) }
            return String(cString: path)
        }
        queue.async { [self] in
            guard paths != roots else { return }
            stop()
            roots = paths
            if !paths.isEmpty { start() }
        }
    }

    private func start() {
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            watcher.report((0..<count).map { String(cString: list[$0]) })
        }
        // Waiting a few seconds turns a burst of changes into one report.
        stream = FSEventStreamCreate(
            nil, callback, &context, Array(roots.values) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func report(_ paths: [String]) {
        let ids = roots.filter { _, root in
            paths.contains { $0 == root || $0.hasPrefix(root + "/") }
        }
        if !ids.isEmpty { changed(Set(ids.keys)) }
    }
}
