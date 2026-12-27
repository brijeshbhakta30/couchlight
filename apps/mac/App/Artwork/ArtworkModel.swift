import CouchlightCore
import Foundation
import Network
import Observation
import os

/// Descriptions, ratings and pictures: which services may be asked, the TMDB key, and what keeps it
/// all up to date.
@MainActor
@Observable
final class ArtworkModel {
    static let shared = ArtworkModel()
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "artwork")
    private nonisolated static let keyName = "TMDB API key"

    enum KeyState { case unknown, missing, checking, rejected, saved }

    private(set) var keyState = KeyState.unknown
    /// Whether TVmaze and Wikipedia may be asked. `nil` until the user has answered.
    private(set) var looksUp: Bool? = ArtworkModel.savedAnswer
    var mustAsk: Bool { looksUp == nil }
    /// Whether there is any service to ask.
    var canLookUp: Bool { looksUp == true || hasKey }
    private(set) var isUpdating = false
    /// Goes up when pictures that were missing may have arrived.
    private(set) var revision = 0
    var hasKey: Bool { keyState == .saved }

    @ObservationIgnored let images = ImageStore(directory: ArtworkModel.folder)
    @ObservationIgnored private(set) var frames: FrameGrabber?
    @ObservationIgnored private var metadata: Metadata?
    @ObservationIgnored private var tmdb: TMDBClient?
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
            tmdb = await Self.savedClient()
            keyState = tmdb == nil ? .missing : .saved
            await useServices()
            update()
        }
    }

    private static let looksUpKey = "looksUpOnline"
    private static var savedAnswer: Bool? {
        #if DEBUG
            if CommandLine.arguments.contains("--ask") { return nil }
            if isCheck { return argument("--tvmaze") != nil || argument("--wikipedia") != nil }
        #endif
        return UserDefaults.standard.object(forKey: looksUpKey) as? Bool
    }

    /// Checks use a library of their own, and must not reach the real services or settings.
    private static var isCheck: Bool {
        #if DEBUG
            argument("--database") != nil
        #else
            false
        #endif
    }

    /// The user's answer. What was already found stays.
    func setLooksUp(_ allowed: Bool) {
        looksUp = allowed
        if !Self.isCheck { UserDefaults.standard.set(allowed, forKey: Self.looksUpKey) }
        Task {
            await useServices()
            update()
        }
    }

    /// Tells the core which services it may ask.
    private func useServices() async {
        guard looksUp == true else { return await metadata?.use(tmdb: tmdb) ?? () }
        var tvmaze: TVmazeClient? = TVmazeClient(userAgent: AppInfo.userAgent)
        var wikipedia: WikipediaClient? = WikipediaClient(userAgent: AppInfo.userAgent)
        #if DEBUG
            if Self.isCheck {
                tvmaze = Self.argument("--tvmaze").flatMap(URL.init).map { .init(userAgent: AppInfo.userAgent, api: $0) }
                wikipedia = Self.argument("--wikipedia").flatMap(URL.init).map {
                    .init(userAgent: AppInfo.userAgent, api: $0)
                }
            }
        #endif
        await metadata?.use(tvmaze: tvmaze, wikipedia: wikipedia, tmdb: tmdb)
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
        isUpdating = canLookUp
        updating = Task {
            do {
                try await metadata.update()
            } catch MetadataError.invalidKey {
                keyState = .rejected
            } catch MetadataError.offline {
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
        guard !key.isEmpty else { return nil }
        let before = keyState
        keyState = .checking
        let client = TMDBClient(key: key)
        do {
            try await client.checkKey()
            try await Task.detached { try Keychain.save(key, as: Self.keyName) }.value
            tmdb = client
            await useServices()
            keyState = .saved
            update()
            return nil
        } catch {
            keyState = before
            return switch error {
            case MetadataError.invalidKey: "TMDB does not accept this key. Check that all of it was copied."
            case MetadataError.offline: "TMDB could not be reached. Check your connection and try again."
            case is Keychain.Failure: "The key could not be saved in your Keychain."
            default: "TMDB is not answering properly. Try again later."
            }
        }
    }

    /// Artwork that was already found stays.
    func removeKey() async {
        try? await Task.detached { try Keychain.save(nil, as: Self.keyName) }.value
        tmdb = nil
        await useServices()
        keyState = .missing
    }

    // MARK: - Fixing matches

    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle] {
        try await metadata?.search(kind, title, year: year) ?? []
    }

    func choose(_ title: FoundTitle?, for key: TitleKey) {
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
