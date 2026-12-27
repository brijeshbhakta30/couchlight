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
                watcher = FolderWatcher { ids in
                    Task { @MainActor in LibraryModel.shared.rescan(ids) }
                }
                PlayerModel.shared.busyChanged = { isBusy in
                    Task { await library.setPaused(isBusy) }
                }
                followDrives()
                rescan()
                for try await outline in database.outlines() {
                    self.outline = outline
                    isLoaded = true
                }
            } catch {
                message = "The library could not be opened."
                Self.log.error("Library failed: \(error, privacy: .private)")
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
        // Let go of the drive, or macOS would say it is in use.
        center.addObserver(
            forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                let model = LibraryModel.shared
                model.scanning?.cancel()
                model.readingDetails?.cancel()
                // In case the drive stays after all.
                model.rescan(nil, after: .seconds(5))
            }
        }
    }

    // MARK: - Playing

    /// Plays the first of several versions, which is the best one that is available.
    func playBest(of files: [MediaFile]) {
        if let file = files.first { play(file) }
    }

    func showInFinder(_ file: MediaFile) {
        guard let library, let id = file.id else { return }
        Task {
            if let url = try? await library.url(ofFile: id) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                message = "“\(file.name)” is not available. Connect its drive and try again."
            }
        }
    }

    func play(_ file: MediaFile) {
        guard let library, let id = file.id else { return }
        Task {
            if let url = try? await library.url(ofFile: id) {
                PlayerModel.shared.open(url)
            } else {
                message = "“\(file.name)” is not available. Connect its drive and try again."
            }
        }
    }
}
