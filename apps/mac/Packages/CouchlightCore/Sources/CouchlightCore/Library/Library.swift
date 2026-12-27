import Foundation
import GRDB

/// What reading a video file tells about it.
public struct MediaDetails: Equatable, Sendable {
    public var duration: Double
    public var width: Int
    public var height: Int
    public var dynamicRange: VideoQuality.DynamicRange

    public init(duration: Double, width: Int, height: Int, dynamicRange: VideoQuality.DynamicRange) {
        self.duration = duration
        self.width = width
        self.height = height
        self.dynamicRange = dynamicRange
    }
}

/// Keeps the database in step with the library folders. Never changes anything in them.
///
/// It runs on a queue of its own, because reading a sleeping or network drive can take seconds and
/// would hold up Swift's shared threads.
public actor Library {
    public enum FolderError: Error, Equatable {
        case unreadable
        /// The folder, or one that holds it, is already in the library.
        case alreadyAdded(String)
    }

    private let queue = DispatchSerialQueue(label: "library", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let writer: any DatabaseWriter
    private let locator: VolumeLocator
    private let probe: @Sendable (URL) throws -> MediaDetails
    private let settleTime: Duration
    private var isPaused = false

    /// - Parameters:
    ///   - probe: reads a video's details. Supplied by the app, which has the video engine.
    ///   - settleTime: how long a recently changed file must stay the same before it is added.
    public init(
        database: LibraryDatabase, locator: VolumeLocator = .system, settleTime: Duration = .seconds(2),
        probe: @escaping @Sendable (URL) throws -> MediaDetails
    ) {
        writer = database.writer
        self.locator = locator
        self.settleTime = settleTime
        self.probe = probe
    }

    /// Recognises a video by its contents. Reads the file, so call it off the main thread.
    public static func fingerprint(of url: URL) throws -> String? { try FileContents.fingerprint(of: url) }

    /// Holds back all disk work, so a playing video has the drive to itself.
    public func setPaused(_ paused: Bool) { isPaused = paused }

    private func waitWhilePaused() async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(500)) }
        try Task.checkCancellation()
    }

    // MARK: - Folders

    /// Adds a folder without scanning it yet.
    @discardableResult
    public func addFolder(_ url: URL) throws -> Int64 {
        let url = url.standardizedFileURL
        guard let place = locator.identify(url),
            (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
        else { throw FolderError.unreadable }
        return try writer.write { db in
            var folder = LibraryFolder(
                volumeID: place.volumeID, volumePath: place.path, lastPath: url.path, isAvailable: true)
            let others = try LibraryFolder.fetchAll(db).filter { $0.volumeID == place.volumeID }
            for other in others where Self.contains(other.volumePath, place.path) {
                throw FolderError.alreadyAdded(other.name)
            }
            try folder.insert(db)
            let id = db.lastInsertedRowID
            // Folders inside the new one hand over their files, so nothing appears twice.
            for other in others where Self.contains(place.path, other.volumePath) {
                let inner = other.volumePath.dropFirst(place.path.isEmpty ? 0 : place.path.count + 1)
                try db.execute(
                    sql: "UPDATE mediaFile SET folderID = ?, path = ? || path WHERE folderID = ?",
                    arguments: [id, inner + "/", other.id])
                try other.delete(db)
            }
            try LibrarySync.run(db)
            return id
        }
    }

    /// Forgets a folder. Its files stay where they are, and watch history is kept.
    public func removeFolder(_ id: Int64) throws {
        try writer.write { db in
            try LibraryFolder.deleteOne(db, key: id)
            try LibrarySync.run(db)
        }
    }

    /// The folders that can be reached now, for watching.
    public func availableFolders() throws -> [Int64: URL] {
        let folders = try writer.read { try LibraryFolder.fetchAll($0) }
        return folders.reduce(into: [:]) { result, folder in
            if let id = folder.id { result[id] = locator.locate(folder) }
        }
    }

    /// Where a file is now, or `nil` if its drive is not connected.
    public func url(ofFile id: Int64) throws -> URL? {
        let found = try writer.read { db -> (LibraryFolder, String)? in
            guard let file = try MediaFile.fetchOne(db, key: id),
                let folder = try LibraryFolder.fetchOne(db, key: file.folderID)
            else { return nil }
            return (folder, file.path)
        }
        guard let (folder, path) = found, let url = locator.locate(folder)?.appending(path: path),
            FileManager.default.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    /// What identifies these files' contents, reading any that have not been read yet.
    public func fingerprints(ofFiles ids: [Int64]) throws -> [Int64: String] {
        var result: [Int64: String] = [:]
        for id in ids {
            let known = try writer.read { try MediaFile.fetchOne($0, key: id) }
            if let known = known?.fingerprint {
                result[id] = known
            } else if let url = try url(ofFile: id),
                let fingerprint = try? FileContents.fingerprint(of: url)
            {
                try writer.write {
                    try $0.execute(
                        sql: "UPDATE mediaFile SET fingerprint = ? WHERE id = ?",
                        arguments: [fingerprint, id])
                }
                result[id] = fingerprint
            }
        }
        return result
    }

    private static func contains(_ outer: String, _ inner: String) -> Bool {
        outer.isEmpty || outer == inner || inner.hasPrefix(outer + "/")
    }

    // MARK: - Scanning

    /// Looks for new, changed, renamed and removed files.
    /// - Parameter ids: the folders to look at, or `nil` for all of them.
    /// - Returns: folders holding files that are still being copied. Scan them again shortly.
    public func scan(_ ids: Set<Int64>? = nil) async throws -> Set<Int64> {
        var unsettled: Set<Int64> = []
        for folder in try folders(ids) {
            try await waitWhilePaused()
            if try await scan(folder), let id = folder.id { unsettled.insert(id) }
        }
        return unsettled
    }

    private func folders(_ ids: Set<Int64>?) throws -> [LibraryFolder] {
        try writer.read { try LibraryFolder.fetchAll($0) }.filter { folder in
            ids.map { ids in folder.id.map(ids.contains) ?? false } ?? true
        }
    }

    private func scan(_ folder: LibraryFolder) async throws -> Bool {
        guard let root = locator.locate(folder) else {
            try setUnavailable(folder)
            return false
        }
        let listing: FolderListing
        do {
            listing = try FolderListing(of: root)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try setUnavailable(folder)
            return false
        }
        let known = try files(in: folder)
        // More likely a drive that is not ready than a folder someone emptied. Keep everything.
        if listing.files.isEmpty, !known.isEmpty {
            try setUnavailable(folder)
            return false
        }

        let knownByPath = Dictionary(known.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh = listing.files.filter { file in
            guard let old = knownByPath[file.path] else {
                return !file.path.lowercased().hasSuffix(".ts")
                    || FileContents.isTransportStream(root.appending(path: file.path))
            }
            return old.size != file.size || old.modified != file.modified
        }
        let unsettled = try await removeUnsettled(from: &fresh, in: root)

        let listed = Set(listing.files.map(\.path))
        var missing = known.filter { !listed.contains($0.path) && !listing.isUnreadable($0.path) }
        var changes: [MediaFile] = []
        for file in fresh {
            if var old = knownByPath[file.path] {
                old.update(from: file)
                changes.append(old)
            } else if let index = try indexOfRenamed(file, in: root, among: missing) {
                var old = missing.remove(at: index)
                old.path = file.path
                old.modified = file.modified
                changes.append(old)
            } else if let folderID = folder.id {
                changes.append(
                    MediaFile(
                        folderID: folderID, path: file.path, size: file.size, modified: file.modified))
            }
        }

        // The drive may have been unplugged during the scan, which looks like removed files.
        guard locator.locate(folder) == root,
            (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil
        else {
            try setUnavailable(folder)
            return false
        }
        try Task.checkCancellation()
        try save(changes, removing: missing, in: folder, at: root)
        return unsettled
    }

    private func files(in folder: LibraryFolder) throws -> [MediaFile] {
        try writer.read { try MediaFile.filter(Column("folderID") == folder.id).fetchAll($0) }
    }

    private func setUnavailable(_ folder: LibraryFolder) throws {
        guard folder.isAvailable else { return }
        try writer.write { db in
            var folder = folder
            folder.isAvailable = false
            try folder.update(db, columns: ["isAvailable"])
        }
    }

    /// Leaves out files that are still being written.
    private func removeUnsettled(from files: inout [FolderListing.File], in root: URL) async throws -> Bool {
        let recently = Date.now.timeIntervalSince1970 - 60
        let recent = Set(files.filter { max($0.changed, $0.modified) > recently }.map(\.path))
        guard !recent.isEmpty else { return false }
        try await Task.sleep(for: settleTime)
        let before = files.count
        files.removeAll { recent.contains($0.path) && FolderListing.file(at: $0.path, in: root) != $0 }
        return files.count < before
    }

    /// Finds the missing file that a new one used to be. Reads a file only if the sizes match.
    private func indexOfRenamed(
        _ file: FolderListing.File, in root: URL, among missing: [MediaFile]
    ) throws -> Int? {
        guard missing.contains(where: { $0.size == file.size && $0.fingerprint != nil }),
            let fingerprint = try? FileContents.fingerprint(of: root.appending(path: file.path))
        else { return nil }
        let name = (file.path as NSString).lastPathComponent
        return missing.firstIndex { $0.fingerprint == fingerprint && $0.name == name }
            ?? missing.firstIndex { $0.fingerprint == fingerprint }
    }

    private func save(
        _ changes: [MediaFile], removing missing: [MediaFile], in folder: LibraryFolder, at root: URL
    ) throws {
        try writer.write { db in
            // It may have been removed from the library during the scan.
            guard var folder = try LibraryFolder.fetchOne(db, key: folder.id) else { return }
            let isFirstScan = folder.lastScanned == nil
            folder.isAvailable = true
            folder.lastPath = root.path
            folder.lastScanned = .now
            try folder.update(db)
            try MediaFile.deleteAll(db, keys: missing.compactMap(\.id))
            for var file in changes {
                // Everything is new in a new folder, so the files' own dates say more there.
                if file.id == nil {
                    file.added = isFirstScan ? file.modified : Date.now.timeIntervalSince1970
                }
                try file.save(db)
            }
            if !changes.isEmpty || !missing.isEmpty { try LibrarySync.run(db) }
        }
    }

    // MARK: - Details

    /// Reads the length, size and quality of files that have not been read yet.
    public func readDetails() async throws {
        var skipped: Set<Int64> = []
        while let (file, folder) = try nextWithoutDetails(skipping: skipped) {
            try await waitWhilePaused()
            guard let id = file.id else { continue }
            guard let root = locator.locate(folder) else {
                skipped.insert(id)
                continue
            }
            let url = root.appending(path: file.path)
            try countAttempt(on: id)
            let fingerprint = try? FileContents.fingerprint(of: url)
            let details = try? probe(url)
            if details == nil, !FileManager.default.isReadableFile(atPath: url.path) {
                // The drive went away, which says nothing about the file.
                try forgetAttempts(on: id)
                skipped.insert(id)
                continue
            }
            if details == nil { skipped.insert(id) }
            try save(details, fingerprint, on: file)
            // Let other work in, such as adding a folder.
            await Task.yield()
        }
    }

    private func nextWithoutDetails(skipping skipped: Set<Int64>) throws -> (MediaFile, LibraryFolder)? {
        try writer.read { db in
            let files = MediaFile
                .filter(Column("hasDetails") == false && Column("detailAttempts") < 2)
                .filter(!skipped.contains(Column("id")))
                .filter(sql: "folderID IN (SELECT id FROM libraryFolder WHERE isAvailable)")
                .order(Column("id"))
            guard let file = try files.fetchOne(db),
                let folder = try LibraryFolder.fetchOne(db, key: file.folderID)
            else { return nil }
            return (file, folder)
        }
    }

    private func countAttempt(on id: Int64) throws {
        try writer.write {
            try $0.execute(
                sql: "UPDATE mediaFile SET detailAttempts = detailAttempts + 1 WHERE id = ?",
                arguments: [id])
        }
    }

    private func forgetAttempts(on id: Int64) throws {
        try writer.write {
            try $0.execute(sql: "UPDATE mediaFile SET detailAttempts = 0 WHERE id = ?", arguments: [id])
        }
    }

    private func save(_ details: MediaDetails?, _ fingerprint: String?, on file: MediaFile) throws {
        try writer.write { db in
            // Skip it if a scan found the file changed in the meantime.
            guard var current = try MediaFile.fetchOne(db, key: file.id), current.size == file.size,
                current.modified == file.modified
            else { return }
            current.fingerprint = fingerprint ?? current.fingerprint
            if let details {
                current.hasDetails = true
                current.duration = details.duration
                current.width = details.width
                current.height = details.height
                current.dynamicRange = details.dynamicRange
            }
            try current.update(db)
        }
    }
}

extension MediaFile {
    fileprivate mutating func update(from file: FolderListing.File) {
        size = file.size
        modified = file.modified
        fingerprint = nil
        hasDetails = false
        detailAttempts = 0
    }
}
