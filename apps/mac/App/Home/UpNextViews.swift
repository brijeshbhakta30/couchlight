import CouchlightCore
import SwiftUI

/// The last thing being watched, large at the top of the home screen.
struct HeroView: View {
    let next: LibraryOutline.UpNext
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let isAvailable = next.files.contains(where: LibraryModel.shared.outline.isAvailable)
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue watching").font(.callout.weight(.semibold)).foregroundStyle(theme.accent)
            Text(next.title.name).font(.system(size: 38, weight: .bold, design: .serif)).lineLimit(2)
            HStack(spacing: 10) {
                Text(next.details).foregroundStyle(theme.mutedText)
                QualityBadges(quality: next.files.first?.quality)
            }
            if let progress = next.state?.progress { ProgressLine(value: progress).frame(maxWidth: 320) }
            HStack(spacing: 12) {
                Button {
                    navigator.clearSelection()
                    LibraryModel.shared.playBest(of: next.files)
                } label: {
                    if isAvailable {
                        Label(next.state?.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                    } else {
                        Text("Not connected")
                    }
                }
                .buttonStyle(AccentButtonStyle())
                .disabled(!isAvailable)
                .selectionOutline(navigator.selection == .hero)
                .accessibilityLabel("\(next.state?.progress == nil ? "Play" : "Resume") \(next.title.name)")
                if case .episode(let episode) = next {
                    Button("All Episodes") {
                        navigator.clearSelection()
                        navigator.open(episode.show)
                    }
                    .buttonStyle(SurfaceButtonStyle())
                }
            }
            .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 230, alignment: .bottomLeading)
        .background {
            ArtworkImage(next.wideArtwork, pixels: 1600) {
                theme.surface.overlay {
                    RadialGradient(
                        colors: [theme.accent.opacity(0.3), .clear], center: .bottomLeading,
                        startRadius: 0, endRadius: 620)
                }
            }
            // Keeps the text readable on any picture.
            .overlay {
                if !next.wideArtwork.isEmpty {
                    LinearGradient(
                        stops: [
                            .init(color: theme.background.opacity(0.92), location: 0),
                            .init(color: theme.background.opacity(0.75), location: 0.45),
                            .init(color: theme.background.opacity(0.1), location: 1),
                        ], startPoint: .leading, endPoint: .trailing)
                }
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .contextMenu { FileMenu(files: next.files, state: next.state) }
    }
}

/// A show or film in the Continue Watching row. Clicking it carries on straight away.
struct UpNextCard: View {
    let next: LibraryOutline.UpNext
    let item: LibraryNavigator.Item
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let isAvailable = next.files.contains(where: LibraryModel.shared.outline.isAvailable)
        Button {
            navigator.clearSelection()
            LibraryModel.shared.playBest(of: next.files)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkImage(next.wideArtwork, pixels: 640) { Placeholder(title: next.title.name) }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) {
                        QualityBadges(quality: next.files.first?.quality).padding(8)
                    }
                    .overlay(alignment: .bottom) {
                        if let progress = next.state?.progress {
                            ProgressLine(value: progress).padding(.horizontal, 12).padding(.bottom, 6)
                        }
                    }
                    .opacity(isAvailable ? 1 : 0.45)
                    .selectionOutline(navigator.selection == item)
                VStack(alignment: .leading, spacing: 2) {
                    Text(next.title.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text(isAvailable ? next.details : "Not connected")
                        .font(.callout).foregroundStyle(theme.mutedText).lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if case .episode(let episode) = next {
                Button("Go to Show") { navigator.open(episode.show) }
            }
            if case .movie(let movie) = next.title {
                Button("About This Movie") { navigator.describing = movie }
            }
            FileMenu(files: next.files, state: next.state)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(next.title.name)
        .accessibilityValue(isAvailable ? next.details : "Not connected")
        .accessibilityAddTraits(navigator.selection == item ? [.isButton, .isSelected] : .isButton)
    }
}

struct ProgressLine: View {
    let value: Double
    @Environment(\.theme) private var theme

    var body: some View {
        Capsule().fill(theme.text.opacity(0.25))
            .overlay {
                GeometryReader { geometry in
                    Capsule().fill(theme.accent).frame(width: max(geometry.size.width * value, 4))
                }
            }
            .frame(height: 4)
            .accessibilityElement()
            .accessibilityLabel("Watched")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// A tick for something that has been watched.
struct WatchedTick: View {
    @Environment(\.theme) private var theme

    var body: some View {
        Image(systemName: "checkmark")
            .font(.caption.weight(.black))
            .foregroundStyle(theme.background)
            .padding(5)
            .background(theme.accent, in: .circle)
            .accessibilityLabel("Watched")
    }
}

extension LibraryOutline.UpNext {
    var wideArtwork: [ArtworkSource] {
        [.online(title.match?.backdropPath, .backdrop), .frame(of: files)].compactMap { $0 }
    }

    /// Such as "S1 E4 · The Title · 12 min left".
    var details: String {
        var parts: [String] = []
        if case .episode(let next) = self {
            parts.append(next.label)
            if let title = next.episode.title { parts.append(title) }
        }
        if let state, state.progress != nil {
            parts.append("\(TitleCard.length(state.duration - state.position)) left")
        }
        return parts.joined(separator: " · ")
    }
}
