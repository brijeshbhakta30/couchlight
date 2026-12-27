import CouchlightCore
import SwiftUI

/// Offers the next episode near the end of this one.
struct NextEpisodeCard: View {
    let player: PlayerModel
    let next: LibraryOutline.EpisodeInShow
    @Environment(\.theme) private var theme

    var body: some View {
        let seconds = Int((player.countdown ?? 0).rounded(.up))
        HStack(spacing: 14) {
            ArtworkImage(
                [.online(next.episode.info?.stillPath, .still), .online(next.show.match?.backdropPath, .backdrop)],
                pixels: 400
            ) { theme.surface.overlay { Image(systemName: "film").foregroundStyle(theme.mutedText) } }
            .frame(width: 128, height: 72)
            .clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text("Next episode in \(seconds) s").font(.callout.monospacedDigit())
                    .foregroundStyle(theme.mutedText)
                Text([next.label, next.episode.title].compactMap { $0 }.joined(separator: " · "))
                    .font(.headline).lineLimit(1)
                HStack {
                    Button("Play Now") { player.playNext() }.buttonStyle(AccentButtonStyle())
                    Button("Cancel") { player.declineNext() }.buttonStyle(SurfaceButtonStyle())
                }
            }
        }
        .foregroundStyle(theme.text)
        .padding(14)
        .frame(maxWidth: 420)
        .fixedSize(horizontal: true, vertical: true)
        .background(theme.background.opacity(0.94), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Next episode")
    }
}
