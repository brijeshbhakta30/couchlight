import CryptoKit
import Foundation

/// A picture on TMDB, in one of the sizes it offers.
public struct TMDBImage: Hashable, Sendable {
    public enum Size: String, Sendable {
        case poster = "w500"
        case smallPoster = "w154"
        case backdrop = "w1280"
        case still = "w300"
    }

    public let path: String
    public let size: Size

    public init?(_ path: String?, _ size: Size) {
        guard let path, path.hasPrefix("/") else { return nil }
        self.path = path
        self.size = size
    }
}

/// Pictures on disk, so the library looks the same without a connection.
public actor ImageStore {
    /// TMDB's terms allow keeping its pictures for six months.
    static let longestAge: TimeInterval = 175 * 24 * 60 * 60

    private let downloads: URL
    private let frames: URL
    private var client: TMDBClient?
    private var running: [TMDBImage: Task<URL?, Never>] = [:]

    public init(directory: URL) {
        downloads = directory.appending(path: "TMDB")
        frames = directory.appending(path: "Frames")
        for folder in [downloads, frames] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    public func use(_ client: TMDBClient?) { self.client = client }

    /// The picture's file, downloading it if needed. `nil` if that is not possible now.
    public func file(for image: TMDBImage) async -> URL? {
        let url = downloads.appending(path: Self.name(image.size.rawValue + image.path))
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if let task = running[image] { return await task.value }
        guard let client else { return nil }
        let task = Task<URL?, Never> {
            guard let data = try? await client.image(image.path, size: image.size.rawValue),
                (try? data.write(to: url, options: .atomic)) != nil
            else { return nil }
            return url
        }
        running[image] = task
        let result = await task.value
        running[image] = nil
        return result
    }

    /// Where the frame grabbed from a video is kept, whether or not it is there yet.
    public nonisolated func frameFile(fingerprint: String) -> URL {
        frames.appending(path: Self.name(fingerprint) + ".jpg")
    }

    func removeExpired(now: Date = .now) {
        let files = try? FileManager.default.contentsOfDirectory(
            at: downloads, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files ?? [] {
            let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let saved, now.timeIntervalSince(saved) > Self.longestAge {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func name(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
