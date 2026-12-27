import Foundation

/// Subtitles the user downloaded, in a folder for each video named after its fingerprint. They are
/// found again even after the video is renamed or moved.
public struct DownloadedSubtitles: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    private func folder(for fingerprint: String) -> URL {
        directory.appending(path: fingerprint, directoryHint: .isDirectory)
    }

    /// Newest first, so the latest choice is used.
    public func files(for fingerprint: String) -> [SubtitleFile] {
        let found = (try? FileManager.default.contentsOfDirectory(
            at: folder(for: fingerprint), includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles)) ?? []
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return found.filter(SubtitleFile.isSubtitle).map { ($0, date($0)) }.sorted { $0.1 > $1.1 }
            .map { url, _ in
                Tags(endOf: url.deletingPathExtension().lastPathComponent).file(url, .downloaded)
            }
    }

    /// Saves a download. The same file downloaded again replaces the old copy.
    public func save(_ data: Data, for subtitle: OnlineSubtitle, named fileName: String, fingerprint: String) throws -> URL {
        let folder = folder(for: fingerprint)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(Self.safe(subtitle.release)) \(subtitle.id)\(Self.tags(subtitle)).\(Self.type(of: fileName))"
        let url = folder.appending(path: name)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Saves a download beside the video, for people who turned that on. Never replaces a file.
    /// - Returns: where it went, or `nil` if a file by that name is already there.
    public static func save(_ data: Data, for subtitle: OnlineSubtitle, named fileName: String, beside video: URL) throws -> URL? {
        let url = video.deletingPathExtension().appendingPathExtension(
            String(tags(subtitle).dropFirst()) + (tags(subtitle).isEmpty ? "" : ".") + type(of: fileName))
        do {
            try data.write(to: url, options: .withoutOverwriting)
            return url
        } catch CocoaError.fileWriteFileExists {
            return nil
        }
    }

    /// Such as ".en.forced", in the form `SubtitleFinder` reads.
    private static func tags(_ subtitle: OnlineSubtitle) -> String {
        var tags = subtitle.language.flatMap(LanguageTag.normalize).map { "." + $0 } ?? ""
        if subtitle.isForced { tags += ".forced" }
        if subtitle.isHearingImpaired { tags += ".sdh" }
        return tags
    }

    private static func type(of fileName: String) -> String {
        let type = (fileName as NSString).pathExtension.lowercased()
        return ["srt", "ass", "ssa", "vtt", "smi", "sub"].contains(type) ? type : "srt"
    }

    /// The name comes from the internet, so it must not be able to point at another folder.
    private static func safe(_ name: String) -> String {
        let cleaned = String(name.map { $0.isLetter || $0.isNumber || " ._-()[]".contains($0) ? $0 : "-" })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "subtitle" : String(cleaned.prefix(120))
    }
}
