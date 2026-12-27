import CouchlightCore
import Foundation
import Observation

/// Finding subtitles on OpenSubtitles, for the video that is open or one in the library.
@MainActor
@Observable
final class SubtitleSearch {
    static let shared = SubtitleSearch()

    /// The video being searched for.
    struct Target: Identifiable {
        let url: URL
        var id: URL { url }
    }

    enum Access: Equatable { case unknown, missing, checking, ready(account: String?) }

    var target: Target?
    private(set) var access = Access.unknown
    /// Downloads left today. `nil` until OpenSubtitles has said.
    private(set) var remaining: Int?
    @ObservationIgnored private var client: OpenSubtitles?

    private nonisolated static let keyName = "OpenSubtitles API key"
    private nonisolated static let accountName = "OpenSubtitles account"
    static let savesBesideVideoKey = "savesSubtitlesBesideVideo"

    // MARK: - Folders

    private nonisolated static var folder: URL {
        #if DEBUG
            if let database = argument("--database") { return URL(filePath: database + "-subtitles") }
        #endif
        return URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "Couchlight")
            .appending(path: "Subtitles")
    }

    nonisolated static var downloads: DownloadedSubtitles { DownloadedSubtitles(directory: folder) }
    /// Copies in a form the player can read. macOS empties this folder by itself.
    nonisolated static let converted = FileManager.default.temporaryDirectory
        .appending(path: "Subtitles")

    #if DEBUG
        private nonisolated static func argument(_ name: String) -> String? {
            CommandLine.arguments.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
    #endif

    // MARK: - Opening

    /// Opens the search for the video that is playing, which waits meanwhile.
    func open(_ player: PlayerModel) {
        guard let url = player.url else { return }
        if player.isPlaying { player.togglePause() }
        target = Target(url: url)
    }

    // MARK: - The key and account

    /// Reads the Keychain the first time it is needed, because macOS may ask the user about it.
    func prepare() async {
        guard access == .unknown else { return }
        access = .checking
        #if DEBUG
            // Checks talk to a stand-in, and never touch the real key.
            if let server = Self.argument("--opensubtitles").flatMap(URL.init) {
                client = OpenSubtitles(key: "test", userAgent: Self.userAgent, api: server)
                return access = .ready(account: nil)
            }
            if Self.argument("--database") != nil { return access = .missing }
        #endif
        let (key, account) = await Task.detached {
            (Keychain.read(Self.keyName), Keychain.read(Self.accountName))
        }.value
        guard let key else { return access = .missing }
        let login = account.flatMap(Self.login)
        client = OpenSubtitles(key: key, login: login, userAgent: Self.userAgent)
        access = .ready(account: login?.name)
    }

    /// Checks the key, and the account if there is one, then keeps them in the Keychain.
    /// - Returns: what went wrong, or `nil`.
    func save(key: String, name: String, password: String) async -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.isEmpty == password.isEmpty else { return "Type both the username and the password, or neither." }
        let before = access
        access = .checking
        let login = name.isEmpty ? nil : OpenSubtitles.Login(name: name, password: password)
        let client = OpenSubtitles(key: key, login: login, userAgent: Self.userAgent)
        do {
            try await client.check()
            try await Task.detached {
                try Keychain.save(key, as: Self.keyName)
                try Keychain.save(login.map { "\($0.name)\n\($0.password)" }, as: Self.accountName)
            }.value
            self.client = client
            access = .ready(account: login?.name)
            remaining = nil
            return nil
        } catch {
            access = before
            return Self.explain(error)
        }
    }

    func removeKey() async {
        try? await Task.detached {
            try Keychain.save(nil, as: Self.keyName)
            try Keychain.save(nil, as: Self.accountName)
        }.value
        client = nil
        remaining = nil
        access = .missing
    }

    private nonisolated static func login(_ saved: String) -> OpenSubtitles.Login? {
        let parts = saved.split(separator: "\n", maxSplits: 1).map(String.init)
        return parts.count == 2 ? OpenSubtitles.Login(name: parts[0], password: parts[1]) : nil
    }

    private static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "\(AppInfo.displayName) v\(version ?? "0")"
    }

    // MARK: - Searching

    /// - Parameter text: what the user typed, or `nil` to go by the file itself.
    func search(_ url: URL, text: String?, language: String?) async throws -> [OnlineSubtitle] {
        guard let client else { return [] }
        let languages = language.map(OpenSubtitles.codes) ?? []
        let query = await Task.detached {
            let hash = try? OpenSubtitles.hash(of: url)
            return text.map { SubtitleQuery(hash: hash, text: $0, languages: languages) }
                ?? SubtitleQuery(file: url, hash: hash, languages: languages)
        }.value
        if remaining == nil { remaining = try? await client.remainingDownloads() }
        return try await client.search(query)
    }

    /// Downloads one subtitle, keeps it, and turns it on if its video is open.
    func download(_ subtitle: OnlineSubtitle, for url: URL) async throws {
        guard let client else { return }
        let download = try await client.download(subtitle)
        if let left = download.remaining { remaining = max(left, 0) }
        let savesBeside = UserDefaults.standard.bool(forKey: Self.savesBesideVideoKey)
        let saved = try await Task.detached {
            if savesBeside,
                let beside = try? DownloadedSubtitles.save(
                    download.data, for: subtitle, named: download.fileName, beside: url)
            { return beside }
            // Also when a file by that name is there already, or the folder cannot be written to.
            guard let fingerprint = try Library.fingerprint(of: url) else { throw OpenSubtitlesError.unavailable }
            return try Self.downloads.save(
                download.data, for: subtitle, named: download.fileName, fingerprint: fingerprint)
        }.value
        let player = PlayerModel.shared
        if player.url == url {
            player.addSubtitles(saved, language: subtitle.language.flatMap(LanguageTag.normalize))
        }
    }

    static func explain(_ error: any Error) -> String {
        switch error {
        case OpenSubtitlesError.invalidKey: "OpenSubtitles does not accept this key. Check that all of it was copied."
        case OpenSubtitlesError.wrongPassword: "OpenSubtitles does not accept this username and password."
        case OpenSubtitlesError.offline: "OpenSubtitles could not be reached. Check your connection and try again."
        case OpenSubtitlesError.limitReached(let resets):
            "You have used today’s downloads." + (resets.map { " There will be more in \($0)." } ?? "")
        case is Keychain.Failure: "This could not be saved in your Keychain."
        case is CocoaError: "The subtitle could not be saved."
        default: "OpenSubtitles is not answering properly. Try again later."
        }
    }
}
