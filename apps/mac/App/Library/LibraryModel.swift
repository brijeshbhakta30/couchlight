import AppKit
import CouchlightCore
import Observation
import os

/// The library as the screens see it, and what keeps it up to date.
@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "library")

    private(set) var outline = LibraryOutline()
    private(set) var isLoaded = false
    private(set) var isScanning = false
    var message: String?

    @ObservationIgnored private var library: Library?
    @ObservationIgnored private var history: WatchHistory?
    @ObservationIgnored private var askForOutline: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var scanning: Task<Void, Never>?
    @ObservationIgnored private var readingDetails: Task<Void, Never>?
    /// Folders waiting for a scan. `nil` inside means all of them.
    @ObservationIgnored private var waiting: Set<Int64?> = []

    /// Opens the library and shows it, then looks for changes.
    func start(at url: URL? = nil) {
        guard library == nil else { return }
        let url = url ?? Self.databaseURL
        Task {
            do {
                // Opening may upgrade the database, so it stays off the main thread.
                let database = try await Task.detached { try LibraryDatabase(at: url) }.value
                let library = Library(database: database, probe: MediaProbe.read)
                self.library = library
                let (refreshes, askForOutline) = AsyncStream<Void>.makeStream(
                    bufferingPolicy: .bufferingNewest(1))
                self.askForOutline = askForOutline
                followPlayer(WatchHistory(database: database))
                watcher = FolderWatcher { ids in
                    Task { @MainActor in LibraryModel.shared.rescan(ids) }
                }
                PlayerModel.shared.busyChanged = { isBusy in
                    Task { await library.setPaused(isBusy) }
                    ArtworkModel.shared.setPaused(isBusy)
                }
                ArtworkModel.shared.start(database: database, library: library)
                followDrives()
                rescan()
                for try await outline in database.outlines(refreshes: refreshes) {
                    self.outline = outline
                    isLoaded = true
                }
            } catch {
                message = "The library could not be opened."
                Self.log.error("Library failed: \(error, privacy: .private)")
            }
        }
    }

    private func followPlayer(_ history: WatchHistory) {
        self.history = history
        let player = PlayerModel.shared
        player.history = history
        player.progressSaved = { [weak self] in self?.showHistory() }
        player.findNextEpisode = { [weak self] url in
            guard let outline = self?.outline else { return nil }
            return outline.file(at: url).flatMap(outline.episode)
        }
        player.playEpisode = { [weak self] in self?.playBest(of: $0.episode.files) }
        player.driveLost = { [weak self] name, isEjecting in
            // An eject can still be refused, for example because another app uses the drive.
            self?.message =
                isEjecting
                ? "“\(name)” was closed so its drive can be ejected. Your place is saved."
                : "The drive with “\(name)” was disconnected. Your place is saved."
        }
        // Moments after which the app might not get another chance to save.
        for (center, name) in [
            (NotificationCenter.default, NSApplication.didResignActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.willPowerOffNotification),
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { PlayerModel.shared.saveProgress() }
            }
        }
    }

    /// Refreshes the screens once everything watched so far has been saved.
    private func showHistory() {
        history?.afterSaves { [askForOutline] in askForOutline?.yield() }
    }

    /// Marks every version of these videos, given in the order they are watched.
    func mark(_ files: [MediaFile], watched: Bool) {
        guard let library, let history else { return }
        Task {
            let fingerprints = try? await library.fingerprints(ofFiles: files.compactMap(\.id))
            let videos = files.compactMap { file in
                file.id.flatMap { fingerprints?[$0] }.map { ($0, file.duration ?? 0) }
            }
            history.mark(videos, watched: watched)
            showHistory()
            if videos.count < files.count {
                message = "Some videos could not be marked. Connect their drive and try again."
            }
        }
    }

    private static var databaseURL: URL {
        #if DEBUG
            if let path = CommandLine.arguments.first(where: { $0.hasPrefix("--database=") }) {
                return URL(filePath: String(path.dropFirst("--database=".count)))
            }
        #endif
        return URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "Couchlight")
            .appending(path: "library.sqlite")
    }

    // MARK: - Folders

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder of videos. Your files are never changed."
        panel.prompt = "Add"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls { self.add(url) }
        }
    }

    func add(_ url: URL) {
        guard let library else { return }
        Task {
            do {
                rescan([try await library.addFolder(url)])
            } catch Library.FolderError.alreadyAdded(let name) {
                message = "This folder is already in the library, as part of “\(name)”."
            } catch {
                message = "“\(url.lastPathComponent)” could not be read."
                Self.log.error("Adding a folder failed: \(error, privacy: .private)")
            }
        }
    }

    func remove(_ folder: LibraryFolder) {
        guard let library, let id = folder.id else { return }
        Task {
            do {
                try await library.removeFolder(id)
                watcher?.watch(try await library.availableFolders())
            } catch {
                message = "“\(folder.name)” could not be removed from the library."
                Self.log.error("Removing a folder failed: \(error, privacy: .private)")
            }
        }
    }

    // MARK: - Fixing what belongs together

    func merge(_ show: LibraryOutline.Show, into other: LibraryOutline.Show) {
        regroup { try await $0.merge(TitleKey(show.show), into: TitleKey(other.show)) }
    }

    func separate(_ part: ShowPart) { regroup { try await $0.separate(part.key) } }

    func undoSplit(_ show: LibraryOutline.Show) {
        regroup { try await $0.undoSplit(files: show.movedFiles.compactMap(\.id)) }
    }

    /// - Returns: what went wrong, or `nil`.
    func split(_ files: [MediaFile], from show: LibraryOutline.Show, to title: String) async -> String? {
        guard let library else { return nil }
        do {
            try await library.split(files: files.compactMap(\.id), from: TitleKey(show.show), to: title)
            ArtworkModel.shared.update()
            return nil
        } catch Library.GroupingError.sameName {
            return "Type a name that is different from the show’s own."
        } catch Library.GroupingError.unreadable {
            return "Some of these files could not be read. Connect their drive and try again."
        } catch {
            return "The show could not be split."
        }
    }

    private func regroup(_ change: @escaping @Sendable (Library) async throws -> Void) {
        guard let library else { return }
        Task {
            do { try await change(library) } catch {
                message = "The change could not be saved."
                Self.log.error("Regrouping failed: \(error, privacy: .private)")
            }
            ArtworkModel.shared.update()
        }
    }

    // MARK: - Scanning

    /// Looks for changes in some folders, or in all of them. Requests made during a scan wait for it.
    func rescan(_ ids: Set<Int64>? = nil) {
        if let ids { waiting.formUnion(ids) } else { waiting.insert(nil) }
        guard scanning == nil, library != nil else { return }
        isScanning = true
        scanning = Task {
            while !waiting.isEmpty, !Task.isCancelled { await scanWaiting() }
            // After a cancel, whoever cancelled asks for the next scan.
            scanning = nil
            isScanning = false
            readDetails()
            ArtworkModel.shared.update()
        }
    }

    private func scanWaiting() async {
        guard let library else { return }
        let ids = waiting.contains(nil) ? nil : Set(waiting.compactMap { $0 })
        waiting = []
        do {
            let unsettled = try await library.scan(ids)
            watcher?.watch(try await library.availableFolders())
            if !unsettled.isEmpty { rescan(unsettled, after: .seconds(5)) }
        } catch is CancellationError {
        } catch {
            Self.log.error("Scan failed: \(error, privacy: .private)")
        }
    }

    private func rescan(_ ids: Set<Int64>?, after delay: Duration) {
        Task {
            try? await Task.sleep(for: delay)
            rescan(ids)
        }
    }

    private func readDetails() {
        guard readingDetails == nil, let library else { return }
        readingDetails = Task {
            do {
                try await library.readDetails()
            } catch is CancellationError {
            } catch {
                Self.log.error("Reading details failed: \(error, privacy: .private)")
            }
            readingDetails = nil
        }
    }

    private func followDrives() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification,
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { LibraryModel.shared.rescan() }
            }
        }
        center.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
        ) { notification in
            let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let volume { PlayerModel.shared.driveRemoved(volume) } }
        }
        // Let go of the drive, or macOS would say it is in use.
        center.addObserver(
            forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main
        ) { notification in
            let volume = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated {
                if let volume { PlayerModel.shared.driveRemoved(volume, isEjecting: true) }
                let model = LibraryModel.shared
                model.scanning?.cancel()
                model.readingDetails?.cancel()
                let frames = ArtworkModel.shared.frames
                Task.detached { await frames?.letGo() }
                if let volume { LibraryModel.waitForOpenFiles(on: volume) }
                // In case the drive stays after all.
                model.rescan(nil, after: .seconds(5))
            }
        }
    }

    /// The player and the scanner close their files on other threads, shortly after they are told to
    /// stop. The eject goes ahead as soon as this returns, so it waits for them, but never for long.
    private static func waitForOpenFiles(on volume: URL) {
        let deadline = ContinuousClock.now + .seconds(2)
        while hasOpenFiles(on: volume), ContinuousClock.now < deadline { usleep(10_000) }
    }

    private static func hasOpenFiles(on volume: URL) -> Bool {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return (0..<getdtablesize()).contains { file in
            guard fcntl(file, F_GETPATH, &path) == 0 else { return false }
            let end = path.firstIndex(of: 0) ?? path.endIndex
            return String(decoding: path[..<end].map(UInt8.init(bitPattern:)), as: UTF8.self)
                .hasPrefix(volume.path + "/")
        }
    }

    // MARK: - Playing

    /// Plays the first of several versions, which is the best one that is available.
    func playBest(of files: [MediaFile], fromBeginning: Bool = false) {
        if let file = files.first { play(file, fromBeginning: fromBeginning) }
    }

    private func explainMissing(_ file: MediaFile) {
        if outline.isAvailable(file) {
            message = "“\(file.name)” is no longer there. It may have been moved or renamed, so the library is looking for it."
            rescan([file.folderID])
        } else {
            message = "“\(file.name)” is not available. Connect its drive and try again."
        }
    }

    func showInFinder(_ file: MediaFile) {
        guard let library, let id = file.id else { return }
        Task {
            if let url = try? await library.url(ofFile: id) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                explainMissing(file)
            }
        }
    }

    func findSubtitles(for file: MediaFile) {
        guard let library, let id = file.id else { return }
        Task {
            if let url = try? await library.url(ofFile: id) {
                SubtitleSearch.shared.target = .init(url: url)
            } else {
                explainMissing(file)
            }
        }
    }

    func play(_ file: MediaFile, fromBeginning: Bool = false) {
        guard let library, let id = file.id else { return }
        Task {
            if let url = try? await library.url(ofFile: id) {
                PlayerModel.shared.open(url, fromBeginning: fromBeginning)
            } else {
                explainMissing(file)
            }
        }
    }
}
