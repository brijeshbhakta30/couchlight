import CouchlightCore
import SwiftUI

/// What is known about a movie. Opening a movie plays it, so this is asked for from its menu.
struct MovieView: View {
    let movie: LibraryOutline.Movie
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private var title: LibraryOutline.Title { .movie(movie) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 22) {
                ArtworkImage([.online(movie.match?.posterPath, .poster), .frame(of: movie.files)], pixels: 640) {
                    Placeholder(title: title.name)
                }
                .frame(width: 170, height: 255)
                .clipShape(.rect(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 10) {
                    Text(title.name).font(.system(size: 28, weight: .bold, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        Text(details).foregroundStyle(theme.mutedText)
                        QualityBadges(quality: title.quality)
                    }
                    Rating(match: movie.match)
                    ScrollView {
                        Text(movie.match?.overview ?? "No description yet.")
                            .foregroundStyle(movie.match?.overview == nil ? theme.mutedText : theme.text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack {
                if ArtworkModel.shared.canLookUp {
                    Button(movie.match?.titleID == nil ? "Choose Match…" : "Fix Match…") {
                        dismiss()
                        LibraryNavigator.shared.matching = title
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(movie.state?.progress == nil ? "Play" : "Resume") {
                    dismiss()
                    LibraryModel.shared.playBest(of: movie.files)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!movie.files.contains(where: LibraryModel.shared.outline.isAvailable))
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 600, height: 370)
        .background(theme.background)
    }

    private var details: String {
        var parts = [title.year.map(String.init)].compactMap { $0 }
        if let duration = movie.files.first?.duration, duration > 0 { parts.append(TitleCard.length(duration)) }
        return parts.joined(separator: " · ")
    }
}
