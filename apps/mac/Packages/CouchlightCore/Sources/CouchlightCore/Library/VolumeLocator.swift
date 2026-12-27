import Foundation

/// Finds library folders by the drive they are on, wherever it is connected.
public struct VolumeLocator: Sendable {
    public struct Place: Equatable, Sendable {
        public let volumeID: String
        public let path: String

        public init(volumeID: String, path: String) {
            self.volumeID = volumeID
            self.path = path
        }
    }

    /// The drive a folder is on, or `nil` if the folder cannot be reached.
    let identify: @Sendable (URL) -> Place?
    /// Where drives are connected now.
    let mounted: @Sendable () -> [URL]

    public init(
        identify: @escaping @Sendable (URL) -> Place?, mounted: @escaping @Sendable () -> [URL]
    ) {
        self.identify = identify
        self.mounted = mounted
    }

    public static let system = VolumeLocator(
        identify: { url in
            let keys: Set<URLResourceKey> = [
                .volumeURLKey, .volumeUUIDStringKey, .volumeURLForRemountingKey, .volumeNameKey,
            ]
            // A fresh URL, because a used one remembers its old answers.
            let url = URL(filePath: url.path)
            guard let values = try? url.resourceValues(forKeys: keys), let volume = values.volume else {
                return nil
            }
            // Network drives have no ID of their own, but do have an address.
            guard
                let id = values.volumeUUIDString
                    ?? values.volumeURLForRemounting?.absoluteString ?? values.volumeName
            else { return nil }
            var path = url.standardizedFileURL.path
            let root = volume.standardizedFileURL.path
            if root != "/", path == root || path.hasPrefix(root + "/") {
                path = String(path.dropFirst(root.count))
            }
            return Place(volumeID: id, path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
        },
        mounted: {
            FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        })

    /// Where the folder is now, or `nil` if its drive is not connected or the folder is gone.
    func locate(_ folder: LibraryFolder) -> URL? {
        // The drive must match too. Another one can appear at the same path.
        let last = URL(filePath: folder.lastPath)
        if identify(last)?.volumeID == folder.volumeID { return last }
        for volume in mounted() where identify(volume)?.volumeID == folder.volumeID {
            let url = volume.appending(path: folder.volumePath)
            if identify(url) != nil { return url }
        }
        return nil
    }
}
