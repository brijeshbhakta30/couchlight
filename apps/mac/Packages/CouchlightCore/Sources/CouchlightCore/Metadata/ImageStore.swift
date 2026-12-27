import CryptoKit
import Foundation
import ImageIO

/// A picture at one of the services.
public struct RemoteImage: Hashable, Sendable {
    /// The sizes TMDB offers. Pictures from elsewhere are made as small after downloading.
    public enum Size: String, Sendable {
        case poster = "w500"
        case smallPoster = "w154"
        case backdrop = "w1280"
        case still = "w300"

        var longestSide: Int {
            switch self {
            case .poster: 750
            case .smallPoster: 231
            case .backdrop: 1280
            case .still: 300
            }
        }
    }

    /// Starts with a slash at TMDB, and is a whole address at TVmaze.
    public let path: String
    public let size: Size

    public init?(_ path: String?, _ size: Size) {
        guard let path, path.hasPrefix("/") || path.hasPrefix("http") else { return nil }
        self.path = path
        self.size = size
    }

    var service: MetadataService { path.hasPrefix("/") ? .tmdb : .tvmaze }
}

/// Pictures on disk, so the library looks the same without a connection.
public actor ImageStore {
    /// TMDB's terms allow keeping its pictures for six months.
    static let longestAge: TimeInterval = 175 * 24 * 60 * 60

    private let downloads: URL
    /// TVmaze's pictures may be kept for good.
    private let lasting: URL
    private let frames: URL
    private var clients: [MetadataService: any MetadataClient] = [:]
    private var running: [RemoteImage: Task<URL?, Never>] = [:]

    public init(directory: URL) {
        downloads = directory.appending(path: "TMDB")
        lasting = directory.appending(path: "TVmaze")
        frames = directory.appending(path: "Frames")
        for folder in [downloads, lasting, frames] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    func use(_ clients: [MetadataService: any MetadataClient]) { self.clients = clients }

    /// The picture's file, downloading it if needed. `nil` if that is not possible now.
    public func file(for image: RemoteImage) async -> URL? {
        let url = (image.service == .tmdb ? downloads : lasting).appending(path: Self.name(image.size.rawValue + image.path))
        if FileManager.default.fileExists(atPath: url.path) { return url }
        if let task = running[image] { return await task.value }
        guard let client = clients[image.service] else { return nil }
        let task = Task<URL?, Never> {
            guard var data = try? await client.image(image) else { return nil }
            if image.service != .tmdb { data = Self.smaller(data, longestSide: image.size.longestSide) ?? data }
            guard (try? data.write(to: url, options: .atomic)) != nil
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

    /// TVmaze offers posters either tiny or as large as they were uploaded.
    private static func smaller(_ data: Data, longestSide: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        let result = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let output = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            output, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(output) ? result as Data : nil
    }

    private static func name(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
