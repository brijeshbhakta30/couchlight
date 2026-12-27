import CouchlightCore
import Foundation
import Network
import Observation
import os

/// Descriptions and pictures: the TMDB key, and what keeps the artwork up to date.
@MainActor
@Observable
final class ArtworkModel {
    static let shared = ArtworkModel()
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "artwork")
    private nonisolated static let keyName = "TMDB API key"

    enum KeyState { case unknown, missing, checking, rejected, saved }

    private(set) var keyState = KeyState.unknown
    private(set) var isUpdating = false
    /// Goes up when pictures that were missing may have arrived.
    private(set) var revision = 0
    var hasKey: Bool { keyState == .saved }

    @ObservationIgnored let images = ImageStore(directory: ArtworkModel.folder)
    @ObservationIgnored private(set) var frames: FrameGrabber?
    @ObservationIgnored private var metadata: Metadata?
    @ObservationIgnored private var updating: Task<Void, Never>?
    @ObservationIgnored private var mustUpdateAgain = false
    @ObservationIgnored private var wasOffline = false
    @ObservationIgnored private let network = NWPathMonitor()

    /// macOS may empty this folder when the disk is full. Everything in it can be fetched again.
    private static var folder: URL {
        #if DEBUG
            if let database = argument("--database") { return URL(filePath: database + "-artwork") }
        #endif
        return URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Couchlight")
            .appending(path: "Artwork")
    }

    #if DEBUG
        private static func argument(_ name: String) -> String? {
            CommandLine.arguments.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
    #endif

    func start(database: LibraryDatabase, library: Library) {
        let metadata = Metadata(database: database, images: images)
        self.metadata = metadata
        frames = FrameGrabber(images: images, library: library)
        network.pathUpdateHandler = { path in
            let isOnline = path.status == .satisfied
            Task { @MainActor in ArtworkModel.shared.networkChanged(isOnline: isOnline) }
        }
        network.start(queue: .global(qos: .utility))
        Task {
            if let client = await Self.savedClient() {
                await metadata.use(client)
                keyState = .saved
            } else {
                keyState = .missing
            }
            update()
        }
    }

    private static func savedClient() async -> TMDBClient? {
        #if DEBUG
            // Checks talk to a stand-in, and never touch the real key.
            if let server = argument("--tmdb").flatMap(URL.init) { return TMDBClient(key: "test", api: server) }
            if argument("--database") != nil { return nil }
        #endif
        return await Task.detached { Keychain.read(Self.keyName) }.value.map { TMDBClient(key: $0) }
    }

    private func networkChanged(isOnline: Bool) {
        if isOnline, wasOffline { update() }
        wasOffline = !isOnline
    }

    func setPaused(_ paused: Bool) {
        Task { [metadata, frames] in
            await metadata?.setPaused(paused)
            await frames?.setPaused(paused)
        }
    }

    /// Looks up whatever is new in the library.
    func update() {
        guard let metadata else { return }
        guard updating == nil else { return mustUpdateAgain = true }
        isUpdating = hasKey
        updating = Task {
            do {
                try await metadata.update()
            } catch TMDBError.invalidKey {
                keyState = .rejected
            } catch TMDBError.offline {
                wasOffline = true
            } catch {
                Self.log.error("Artwork failed: \(error, privacy: .private)")
            }
            updating = nil
            isUpdating = false
            revision += 1
            if mustUpdateAgain {
                mustUpdateAgain = false
                update()
            }
        }
    }

    // MARK: - The key

    /// Checks the key with TMDB and keeps it in the Keychain.
    /// - Returns: what went wrong, or `nil`.
    func saveKey(_ key: String) async -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let metadata else { return nil }
        let before = keyState
        keyState = .checking
        let client = TMDBClient(key: key)
        do {
            try await client.checkKey()
            try await Task.detached { try Keychain.save(key, as: Self.keyName) }.value
            await metadata.use(client)
            keyState = .saved
            update()
            return nil
        } catch {
            keyState = before
            return switch error {
            case TMDBError.invalidKey: "TMDB does not accept this key. Check that all of it was copied."
            case TMDBError.offline: "TMDB could not be reached. Check your connection and try again."
            case is Keychain.Failure: "The key could not be saved in your Keychain."
            default: "TMDB is not answering properly. Try again later."
            }
        }
    }

    /// Artwork that was already found stays.
    func removeKey() async {
        try? await Task.detached { try Keychain.save(nil, as: Self.keyName) }.value
        await metadata?.use(nil)
        keyState = .missing
    }

    // MARK: - Fixing matches

    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [TMDBTitle] {
        try await metadata?.search(kind, title, year: year) ?? []
    }

    func choose(_ title: TMDBTitle?, for key: TitleKey) {
        change { try await $0.choose(title, for: key) }
    }

    func matchAutomatically(_ key: TitleKey) {
        change { try await $0.matchAutomatically(key) }
    }

    private func change(_ change: @escaping @Sendable (Metadata) async throws -> Void) {
        guard let metadata else { return }
        Task {
            do { try await change(metadata) } catch {
                LibraryModel.shared.message = "The match could not be saved."
            }
            update()
        }
    }
}
