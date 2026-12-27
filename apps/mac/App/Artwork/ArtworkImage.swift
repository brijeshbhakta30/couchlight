import CouchlightCore
import ImageIO
import SwiftUI

/// Somewhere a picture can come from.
enum ArtworkSource: Hashable, Sendable {
    case tmdb(TMDBImage)
    case frame(FrameGrabber.Source)

    static func tmdb(_ path: String?, _ size: TMDBImage.Size) -> ArtworkSource? {
        TMDBImage(path, size).map(ArtworkSource.tmdb)
    }

    static func frame(of files: [MediaFile]) -> ArtworkSource? {
        files.lazy.compactMap(FrameGrabber.Source.init).first.map(ArtworkSource.frame)
    }
}

/// Fills its space with the first picture that can be had, or shows something else instead.
struct ArtworkImage<Placeholder: View>: View {
    let sources: [ArtworkSource]
    /// The longest side it is shown at, in pixels. Larger pictures are made smaller as they are read.
    let pixels: Int
    @ViewBuilder let placeholder: Placeholder
    @State private var loaded: (sources: [ArtworkSource], image: CGImage)?
    @State private var artwork = ArtworkModel.shared

    init(_ sources: [ArtworkSource?], pixels: Int, @ViewBuilder placeholder: () -> Placeholder) {
        self.sources = sources.compactMap { $0 }
        self.pixels = pixels
        self.placeholder = placeholder()
    }

    private struct Request: Equatable {
        let sources: [ArtworkSource]
        let revision: Int
    }

    var body: some View {
        let image = loaded?.sources == sources ? loaded?.image : ArtworkCache.image(sources, pixels)
        ZStack {
            if let image {
                Color.clear
                    .overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                    .clipped()
            } else {
                placeholder
            }
        }
        .task(id: Request(sources: sources, revision: artwork.revision)) {
            guard let image = await ArtworkCache.load(sources, pixels), !Task.isCancelled else { return }
            loaded = (sources, image)
        }
    }
}

/// Pictures that are ready to draw.
@MainActor
enum ArtworkCache {
    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }
    private struct Key: Hashable {
        let source: ArtworkSource
        let pixels: Int
    }
    private final class KeyBox: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }
    private static let cache = {
        let cache = NSCache<KeyBox, Entry>()
        cache.totalCostLimit = 200 << 20
        return cache
    }()

    /// Only the first source, because a better one than those after it may still arrive.
    static func image(_ sources: [ArtworkSource], _ pixels: Int) -> CGImage? {
        sources.first.flatMap { cache.object(forKey: KeyBox(Key(source: $0, pixels: pixels)))?.image }
    }

    static func load(_ sources: [ArtworkSource], _ pixels: Int) async -> CGImage? {
        for source in sources {
            let key = KeyBox(Key(source: source, pixels: pixels))
            if let entry = cache.object(forKey: key) { return entry.image }
            let artwork = ArtworkModel.shared
            let file: URL? =
                switch source {
                case .tmdb(let image): await artwork.images.file(for: image)
                case .frame(let frame): await artwork.frames?.file(for: frame)
                }
            guard !Task.isCancelled else { return nil }
            guard let file, let image = await Task.detached(operation: { decode(file, pixels) }).value
            else { continue }
            cache.setObject(Entry(image), forKey: key, cost: image.bytesPerRow * image.height)
            return image
        }
        return nil
    }

    /// Reads a picture at the size it is shown, so scrolling never waits for a large one.
    private nonisolated static func decode(_ url: URL, _ pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
