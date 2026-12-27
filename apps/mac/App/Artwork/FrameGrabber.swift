import AetherEngine
import CouchlightCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Takes a picture from a video that has no artwork. Two at a time, and never while one plays.
actor FrameGrabber {
    struct Source: Hashable, Sendable {
        let fileID: Int64
        let fingerprint: String
        let duration: Double

        init?(_ file: MediaFile?) {
            guard let file, let id = file.id, let fingerprint = file.fingerprint,
                let duration = file.duration, duration > 0
            else { return nil }
            (fileID, self.fingerprint, self.duration) = (id, fingerprint, duration)
        }
    }

    private let images: ImageStore
    private let library: Library
    private let limiter = Limiter(2)
    private var isPaused = false
    private var isLettingGo = false
    private var open: [ObjectIdentifier: FrameExtractor] = [:]
    private var running: [Source: Task<URL?, Never>] = [:]

    init(images: ImageStore, library: Library) {
        self.images = images
        self.library = library
    }

    func setPaused(_ paused: Bool) async {
        isPaused = paused
        if paused { await closeFiles() }
    }

    /// Closes every video, so that a drive can be ejected, and opens no others for a moment.
    func letGo() async {
        isLettingGo = true
        await closeFiles()
        try? await Task.sleep(for: .seconds(5))
        isLettingGo = false
    }

    private func closeFiles() async {
        for extractor in open.values { await extractor.shutdown() }
    }

    /// The picture's file, taking it if needed. `nil` if the video cannot be read.
    func file(for source: Source) async -> URL? {
        let url = images.frameFile(fingerprint: source.fingerprint)
        switch Self.size(of: url) {
        case 1...: return url
        // Tried before without success. The video may even have crashed the app.
        case 0 where Self.age(of: url) < 24 * 60 * 60: return nil
        default: break
        }
        if let task = running[source] { return await task.value }
        let task = Task { await grab(source, to: url) }
        running[source] = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        running[source] = nil
        return result
    }

    private func grab(_ source: Source, to url: URL) async -> URL? {
        await limiter.enter()
        defer { Task { [limiter] in await limiter.leave() } }
        while isPaused || isLettingGo {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
        }
        guard !Task.isCancelled, let video = try? await library.url(ofFile: source.fileID),
            !isPaused, !isLettingGo
        else { return nil }
        // An empty file marks the attempt until there is a picture to replace it.
        try? Data().write(to: url)
        let extractor = FrameExtractor(url: video)
        open[ObjectIdentifier(extractor)] = extractor
        var picture: CGImage?
        for part in [0.2, 0.3, 0.4] {
            guard !isPaused, !isLettingGo, !Task.isCancelled else { break }
            guard let frame = await extractor.thumbnail(at: source.duration * part, maxWidth: 640) else { continue }
            picture = frame
            if !Self.isDark(frame) { break }
        }
        await extractor.shutdown()
        open[ObjectIdentifier(extractor)] = nil
        if let picture, Self.save(picture, to: url) { return url }
        // Interrupted, which says nothing about the video.
        if isPaused || isLettingGo || Task.isCancelled { try? FileManager.default.removeItem(at: url) }
        return nil
    }

    private static func size(of url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? -1
    }

    private static func age(of url: URL) -> TimeInterval {
        let date = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        return date.map { Date.now.timeIntervalSince($0) } ?? .infinity
    }

    private static func save(_ image: CGImage, to url: URL) -> Bool {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) && (try? (data as Data).write(to: url, options: .atomic)) != nil
    }

    /// Whether the picture is nearly black, as in a fade between scenes.
    static func isDark(_ image: CGImage) -> Bool {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                    bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return isDrawn && pixels.reduce(0) { $0 + Int($1) } / pixels.count < 18
    }
}
