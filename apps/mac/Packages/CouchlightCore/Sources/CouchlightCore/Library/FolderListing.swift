import CryptoKit
import Foundation

/// The videos in a folder. Only ever reads.
struct FolderListing {
    struct File: Equatable {
        let path: String
        let size: Int64
        let modified: Double
        /// When anything about the file last changed, set by the system. A copy in progress keeps
        /// moving it, even when the copy shows the original's date.
        let changed: Double
    }

    private(set) var files: [File] = []
    /// Subfolders that could not be read, so nothing is known about their files.
    private(set) var unreadable: [String] = []

    private static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
        .attributeModificationDateKey,
    ]
    /// Bins and thumbnails that network drives keep in the open.
    private static let ignoredFolders: Set<String> = [
        "sample", "samples", "@eadir", "#recycle", "$recycle.bin", "lost+found",
    ]

    /// Throws if the folder itself cannot be read, or if the task is cancelled.
    init(of root: URL) throws {
        _ = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let rootDepth = root.standardizedFileURL.pathComponents.count
        var failed: [URL] = []
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(Self.keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, _ in
                failed.append(url)
                return true
            })
        while let url = enumerator?.nextObject() as? URL {
            try Task.checkCancellation()
            let depth = enumerator?.level ?? 1
            let path = url.pathComponents.suffix(depth).joined(separator: "/")
            guard let values = try? url.resourceValues(forKeys: Self.keys) else {
                unreadable.append(path)
                continue
            }
            if values.isDirectory == true {
                if Self.ignoredFolders.contains(url.lastPathComponent.lowercased()) {
                    enumerator?.skipDescendants()
                }
            } else if values.isRegularFile == true, Self.isVideo(url) {
                files.append(File(path: path, values))
            }
        }
        unreadable += failed.map {
            $0.standardizedFileURL.pathComponents.dropFirst(rootDepth).joined(separator: "/")
        }
    }

    func isUnreadable(_ path: String) -> Bool {
        unreadable.contains { $0.isEmpty || path == $0 || path.hasPrefix($0 + "/") }
    }

    /// The file as it is now, or `nil` if it is gone.
    static func file(at path: String, in root: URL) -> File? {
        let url = URL(filePath: root.appending(path: path).path)
        return (try? url.resourceValues(forKeys: keys)).map { File(path: path, $0) }
    }

    private static func isVideo(_ url: URL) -> Bool {
        guard VideoFileExtensions.contains(url.pathExtension) else { return false }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        return name != "sample" && !name.hasSuffix("-sample") && !name.hasSuffix(".sample")
    }
}

extension FolderListing.File {
    fileprivate init(path: String, _ values: URLResourceValues) {
        self.path = path
        size = Int64(values.fileSize ?? 0)
        modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        changed = values.attributeModificationDate?.timeIntervalSince1970 ?? 0
    }
}

enum FileContents {
    /// `.ts` is also used for TypeScript. Real video has a marker byte in every packet.
    static func isTransportStream(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1024), data.count >= 600 else { return false }
        let bytes = [UInt8](data)
        return [188, 192].contains { packet in
            (0..<packet).contains { start in
                (0..<3).allSatisfy { bytes[start + $0 * packet] == 0x47 }
            }
        }
    }

    /// A hash of the size and the first and last 64 KB. Quick, even for a huge file.
    static func fingerprint(of url: URL) throws -> String? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let part: UInt64 = 64 * 1024
        let size = try handle.seekToEnd()
        // Every empty file would look the same.
        guard size > 0 else { return nil }
        var hash = SHA256()
        withUnsafeBytes(of: size.littleEndian) { hash.update(bufferPointer: $0) }
        try handle.seek(toOffset: 0)
        hash.update(data: try handle.read(upToCount: Int(part)) ?? Data())
        try handle.seek(toOffset: size > part ? size - part : 0)
        hash.update(data: try handle.read(upToCount: Int(part)) ?? Data())
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
