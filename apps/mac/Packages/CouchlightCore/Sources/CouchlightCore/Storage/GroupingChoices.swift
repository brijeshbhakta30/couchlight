import Foundation
import GRDB

/// A show the user joined to another. Joined to itself, it is never joined to anything by itself.
struct MergeChoice: Codable, FetchableRecord, PersistableRecord {
    var groupingKey: String
    /// 0 if the files give no year, as in `TitleMatch`.
    var year: Int
    var intoKey: String
    var intoYear: Int

    var isKeptApart: Bool { groupingKey == intoKey && year == intoYear }
}

/// A file the user moved to a show of another name. Kept by contents, so renaming changes nothing.
struct SplitChoice: Codable, FetchableRecord, PersistableRecord {
    var fingerprint: String
    var title: String
}

/// A folder whose videos were all moved, so new ones in it are too.
struct SplitFolder: Codable, FetchableRecord, PersistableRecord {
    struct Place: Hashable {
        let folderID: Int64
        let path: String

        init(_ file: MediaFile) {
            folderID = file.folderID
            path = (file.path as NSString).deletingLastPathComponent
        }
        init(_ folder: SplitFolder) { (folderID, path) = (folder.folderID, folder.path) }
    }

    var folderID: Int64
    var path: String
    var title: String

    /// Works out the rules for the folders of these files again.
    static func update(for ids: [Int64], _ db: Database) throws {
        let files = try MediaFile.fetchAll(db)
        let changed = Set(files.filter { $0.id.map(ids.contains) == true }.map(Place.init))
        let splits = Dictionary(uniqueKeysWithValues: try SplitChoice.fetchAll(db).map { ($0.fingerprint, $0.title) })
        for (place, files) in Dictionary(grouping: files, by: Place.init) where changed.contains(place) {
            try deleteOne(db, key: ["folderID": place.folderID, "path": place.path])
            let titles = Set(files.map { $0.fingerprint.flatMap { splits[$0] } })
            if titles.count == 1, let title = titles.first ?? nil {
                try SplitFolder(folderID: place.folderID, path: place.path, title: title).insert(db)
            }
        }
    }
}

/// One of the shows that were joined into one.
public struct ShowPart: Codable, Equatable, Hashable, Sendable {
    var showID: Int64
    public var groupingKey: String
    public var year: Int
    public var title: String

    public var key: TitleKey { TitleKey(kind: .show, groupingKey: groupingKey, year: year == 0 ? nil : year) }
}

extension ShowPart: FetchableRecord, PersistableRecord {}

/// Everything the user decided about which files belong together.
struct GroupingChoices {
    private let merges: [MergeChoice]
    private let splits: [String: String]
    private let folders: [SplitFolder.Place: String]

    init(_ db: Database) throws {
        merges = try MergeChoice.fetchAll(db)
        splits = Dictionary(uniqueKeysWithValues: try SplitChoice.fetchAll(db).map { ($0.fingerprint, $0.title) })
        folders = Dictionary(uniqueKeysWithValues: try SplitFolder.fetchAll(db).map { (.init($0), $0.title) })
    }

    /// The new title of each file that was moved to another show. A file added later goes where the
    /// rest of its folder went, and that is remembered once the file can be recognised.
    func titles(of files: [MediaFile], _ db: Database) throws -> [Int64: String] {
        guard !splits.isEmpty else { return [:] }
        var titles: [Int64: String] = [:]
        for file in files {
            guard let id = file.id else { continue }
            if let print = file.fingerprint, let title = splits[print] {
                titles[id] = title
            } else if let title = folders[SplitFolder.Place(file)] {
                titles[id] = title
                if let print = file.fingerprint { try SplitChoice(fingerprint: print, title: title).save(db) }
            }
        }
        return titles
    }

    /// Shows that must not be joined because of what TMDB says.
    func isKeptApart(_ id: GroupedLibrary.ID) -> Bool {
        merges.contains { $0.isKeptApart && Self.matches($0.groupingKey, $0.year, id) }
    }

    func apply(to library: GroupedLibrary) -> GroupedLibrary {
        var shows = library.shows
        for merge in merges where !merge.isKeptApart {
            func place(_ key: String, _ year: Int) -> Int? {
                let id = GroupedLibrary.ID(key: key, year: year == 0 ? nil : year)
                if let exact = shows.firstIndex(where: { $0.parts.contains { $0.id == id } }) { return exact }
                // A file added or removed since can have changed what is known about the year.
                let near = shows.indices.filter { shows[$0].parts.contains { Self.matches(key, year, $0.id) } }
                return near.count == 1 ? near[0] : nil
            }
            guard let from = place(merge.groupingKey, merge.year), let into = place(merge.intoKey, merge.intoYear),
                from != into
            else { continue }
            shows[into] = shows[into].joined(with: shows[from])
            shows.remove(at: from)
        }
        return GroupedLibrary(shows: shows, movies: library.movies, suggestions: library.suggestions)
    }

    private static func matches(_ key: String, _ year: Int, _ id: GroupedLibrary.ID) -> Bool {
        id.key == key && (id.year ?? 0 == year || year == 0 || id.year == nil)
    }
}

extension Library {
    public enum GroupingError: Error, Equatable {
        /// The name is empty, or the one the show already has.
        case sameName
        /// These files could not be read, so they could not be remembered.
        case unreadable
    }

    /// Joins one show to another, which keeps its name and artwork.
    public func merge(_ show: TitleKey, into other: TitleKey) throws {
        guard show != other else { return }
        try writer.write { db in
            // The other way round would go in a circle.
            try MergeChoice.deleteOne(db, key: ["groupingKey": other.groupingKey, "year": other.year ?? 0])
            try MergeChoice(
                groupingKey: show.groupingKey, year: show.year ?? 0, intoKey: other.groupingKey,
                intoYear: other.year ?? 0
            ).save(db)
            try LibrarySync.run(db)
        }
    }

    /// Takes a joined show out again, and keeps it apart from then on.
    public func separate(_ part: TitleKey) throws {
        try writer.write { db in
            let (key, year) = (part.groupingKey, part.year ?? 0)
            try MergeChoice(groupingKey: key, year: year, intoKey: key, intoYear: year).save(db)
            try LibrarySync.run(db)
        }
    }

    /// Moves files to a show of another name, which may already exist.
    public func split(files: [Int64], from show: TitleKey, to title: String) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, GroupingKey.make(title) != show.groupingKey else { throw GroupingError.sameName }
        let fingerprints = try fingerprints(ofFiles: files)
        guard fingerprints.count == Set(files).count else { throw GroupingError.unreadable }
        try writer.write { db in
            for fingerprint in fingerprints.values {
                try SplitChoice(fingerprint: fingerprint, title: title).save(db)
            }
            try SplitFolder.update(for: files, db)
            try LibrarySync.run(db)
        }
    }

    /// Puts files back in the show their names say.
    public func undoSplit(files: [Int64]) throws {
        let fingerprints = try fingerprints(ofFiles: files)
        try writer.write { db in
            try SplitChoice.deleteAll(db, keys: Array(fingerprints.values))
            try SplitFolder.update(for: files, db)
            try LibrarySync.run(db)
        }
    }
}
