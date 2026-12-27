import AetherEngine
import AppKit
import SwiftUI

/// Finds out why a file does not play, and says it plainly.
enum PlaybackProblem {
    static func explain(_ url: URL, _ error: Error?) async -> String {
        switch error as? AetherEngineError {
        case .encryptedWithoutKey, .decryptionFailed:
            return "This video is copy-protected, so only the app it came from can play it."
        case .noVideoStream: return "This file has no picture in it."
        default: break
        }
        return await Task.detached {
            guard FileManager.default.isReadableFile(atPath: url.path) else {
                return "This file could not be read. It may have been moved, or its drive disconnected."
            }
            guard let probe = try? AetherEngine.probe(url: url), probe.videoWidth > 0 else {
                return "This file is damaged, or is not a video."
            }
            guard let codec = probe.videoCodecName, !codec.isEmpty else {
                return "This video is in a format that \(AppInfo.displayName) does not know."
            }
            return "This video could not be played. It may be damaged, or \(AppInfo.displayName) may not support its format (\(codec.uppercased()))."
        }.value
    }

    /// Other players on this Mac that might manage.
    @MainActor static var otherPlayers: [(name: String, app: URL)] {
        [("VLC", "org.videolan.vlc"), ("IINA", "com.colliderli.iina")].compactMap { name, id in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { (name, $0) }
        }
    }
}

struct PlaybackProblemView: View {
    let message: String
    let url: URL?

    var body: some View {
        VStack(spacing: 14) {
            Text(message).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let url {
                HStack {
                    ForEach(PlaybackProblem.otherPlayers, id: \.name) { player in
                        Button("Open in \(player.name)") {
                            NSWorkspace.shared.open(
                                [url], withApplicationAt: player.app, configuration: .init())
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: 420)
        .background(.regularMaterial, in: .rect(cornerRadius: 10))
    }
}
