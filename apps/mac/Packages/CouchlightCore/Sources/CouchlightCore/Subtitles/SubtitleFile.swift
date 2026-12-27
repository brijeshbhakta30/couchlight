import Foundation

/// A subtitle file that belongs to a video.
public struct SubtitleFile: Equatable, Sendable {
    /// How the file was matched, best first.
    public enum Match: Int, Comparable, Sendable {
        /// Downloaded for exactly this video.
        case downloaded
        /// Same name as the video.
        case sameName
        /// Same name as the video, then a language or a tag such as "forced".
        case sameNameWithTags
        /// Inside a folder named after the video, within a subtitles folder.
        case ownFolder
        /// Same season and episode number.
        case sameEpisode
        /// The folder holds only this video.
        case onlyVideo

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public var url: URL
    public var match: Match
    /// A two-letter code, if the filename says.
    public var language: String?
    public var isForced = false
    public var isHearingImpaired = false
    /// Sure enough to turn on without asking. Other files are only listed.
    public var isCertain = true

    public init(
        url: URL, match: Match, language: String? = nil, isForced: Bool = false, isHearingImpaired: Bool = false
    ) {
        self.url = url
        self.match = match
        self.language = language
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
    }

    /// `.sub` is two formats. One is read through the `.idx` file beside it, see `SubtitleFinder`.
    public static let extensions: Set<String> = [
        "srt", "ass", "ssa", "vtt", "sup", "idx", "smi", "sami", "sub",
    ]

    public static func isSubtitle(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
}

public enum SubtitleFinder {
    private static let folderNames: Set<String> = ["subs", "subtitles", "sub"]

    /// Looks beside the video and in its subtitles folders. Only reads folder listings.
    /// Can be slow on a network drive, so call it off the main thread.
    public static func find(for video: URL) -> [SubtitleFile] {
        let folder = video.deletingLastPathComponent()
        let beside = contents(of: folder)
        var files = beside
        for directory in beside where folderNames.contains(directory.lastPathComponent.lowercased()) {
            let inside = contents(of: directory)
            files += inside
            for child in inside where isSame(child.lastPathComponent, stem(video)) {
                files += contents(of: child)
            }
        }
        let videos = beside.filter { VideoFileExtensions.contains($0.pathExtension) }
        return match(files, to: video, isOnlyVideo: videos.count <= 1)
    }

    /// The matching part, without touching the disk.
    static func match(_ files: [URL], to video: URL, isOnlyVideo: Bool) -> [SubtitleFile] {
        let name = stem(video)
        let folder = video.deletingLastPathComponent().standardizedFileURL.path
        let indexes = Set(files.filter { $0.pathExtension.lowercased() == "idx" }.map(withoutExtension))
        let subtitles = files.filter { file in
            guard SubtitleFile.isSubtitle(file) else { return false }
            return file.pathExtension.lowercased() != "sub" || !indexes.contains(withoutExtension(file))
        }
        let found = subtitles.compactMap { url -> SubtitleFile? in
            let own = stem(url)
            let parent = url.deletingLastPathComponent()
            if isSame(own, name) { return SubtitleFile(url: url, match: .sameName) }
            if let rest = suffix(of: own, after: name), let tags = Tags(all: rest) {
                return tags.file(url, .sameNameWithTags)
            }
            let tags = Tags(anyOf: own)
            let isBeside = parent.standardizedFileURL.path == folder
            if !isBeside, isSame(parent.lastPathComponent, name) {
                return tags.file(url, .ownFolder)
            }
            if let file = sameEpisode(url, as: video) { return file }
            guard isOnlyVideo else { return nil }
            var file = tags.file(url, .onlyVideo)
            file.isCertain = !isBeside || subtitles.count == 1
            return file
        }
        return found.sorted {
            $0.match != $1.match
                ? $0.match < $1.match
                : $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
                    == .orderedAscending
        }
    }

    private static func sameEpisode(_ url: URL, as video: URL) -> SubtitleFile? {
        let wanted = NameParser.parse(video.path), found = NameParser.parse(url.path)
        guard !wanted.episodes.isEmpty, found.season == wanted.season,
            found.episodes == wanted.episodes,
            let marker = EpisodeMarker(in: stem(url), folderSeason: found.season)
        else { return nil }
        var file = Tags(endOf: marker.after).file(url, .sameEpisode)
        // A file for another show can sit in the same folder. One without a title is fine.
        let hasTitle = marker.before.contains { $0.isLetter || $0.isNumber }
        file.isCertain = !hasTitle || GroupingKey.make(found.title) == GroupingKey.make(wanted.title)
        return file
    }

    /// The file to turn on by itself, or `nil` if none is a safe choice.
    /// - Parameter languages: two-letter codes, most wanted first.
    public static func best(of files: [SubtitleFile], languages: [String]) -> SubtitleFile? {
        let candidates = files.filter { $0.isCertain && !$0.isForced }
        if let file = candidates.first(where: { $0.match == .downloaded }) { return file }
        for language in languages {
            let matches = candidates.filter { $0.language == language }
            if let file = matches.first(where: { !$0.isHearingImpaired }) ?? matches.first {
                return file
            }
        }
        return candidates.first { $0.language == nil }
    }

    // MARK: - Names

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }

    private static func withoutExtension(_ url: URL) -> String {
        url.deletingPathExtension().standardizedFileURL.path.lowercased()
    }

    /// The file to open for one the user picked: a picture subtitle is opened through its `.idx`.
    public static func fileToOpen(for url: URL) -> URL {
        guard url.pathExtension.lowercased() == "sub" else { return url }
        let index = url.deletingPathExtension().appendingPathExtension("idx")
        return FileManager.default.fileExists(atPath: index.path) ? index : url
    }

    private static func stem(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// Ignores case, and the two ways Unicode can store an accented letter.
    private static func isSame(_ a: String, _ b: String) -> Bool { a.lowercased() == b.lowercased() }

    private static func suffix(of text: String, after prefix: String) -> String? {
        let text = text.lowercased(), prefix = prefix.lowercased()
        guard text.hasPrefix(prefix) else { return nil }
        let rest = text.dropFirst(prefix.count)
        guard let first = rest.first, "._- ([".contains(first) else { return nil }
        return String(rest)
    }
}

/// The language and flags written in a subtitle's filename.
struct Tags {
    var language: String?
    var isForced = false
    var isHearingImpaired = false

    init() {}

    /// `nil` if the text holds anything that is not a tag, so "Film 2" is not taken for "Film".
    init?(all text: String) {
        for word in Self.words(text) where !read(word) { return nil }
    }

    init(anyOf text: String) {
        for word in Self.words(text) { _ = read(word) }
    }

    /// Reads only the tags at the end, because words such as "it" and "no" also occur in titles.
    init(endOf text: String) {
        let words = Self.words(text)
        let end = words.reversed().prefix {
            var tags = Tags()
            return $0 == "hi" || tags.read($0)
        }
        for word in end.reversed() { _ = read(word) }
    }

    func file(_ url: URL, _ match: SubtitleFile.Match) -> SubtitleFile {
        SubtitleFile(
            url: url, match: match, language: language, isForced: isForced,
            isHearingImpaired: isHearingImpaired)
    }

    private mutating func read(_ word: String) -> Bool {
        switch word {
        case "forced", "foreign": isForced = true
        case "sdh", "cc": isHearingImpaired = true
        // "hi" alone is Hindi. After a language it means hearing impaired.
        case "hi" where language != nil: isHearingImpaired = true
        case "default", "full": break
        default:
            guard let code = LanguageTag.normalize(word) else { return false }
            if language == nil { language = code }
        }
        return true
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { "._ ()[]".contains($0) })
            .map { $0.trimmingCharacters(in: ["-"]) }.filter { !$0.isEmpty }
    }
}
