import CouchlightCore
import SwiftUI

/// A title's rating, with a link to the page it came from. TVmaze and Wikipedia ask to be credited.
struct Rating: View {
    let match: TitleMatch?
    @Environment(\.theme) private var theme

    var body: some View {
        if let match, let service = match.titleID?.service, match.title != nil {
            HStack(spacing: 10) {
                if let rating = match.rating {
                    Text(Self.text(rating)).font(.headline).foregroundStyle(theme.accent)
                        .accessibilityLabel("Rated \(Self.number(rating)) out of 10")
                }
                if let page = match.pageURL.flatMap(URL.init) {
                    Link("From \(service.name)", destination: page)
                        .font(.callout).foregroundStyle(theme.mutedText)
                }
            }
        }
    }

    /// Such as "★ 8.4".
    static func text(_ rating: Double) -> String { "★ \(number(rating))" }
    private static func number(_ rating: Double) -> String { rating.formatted(.number.precision(.fractionLength(1))) }
}

extension MetadataService {
    var name: String {
        switch self {
        case .tvmaze: "TVmaze"
        case .wikipedia: "Wikipedia"
        case .tmdb: "TMDB"
        }
    }
}

/// Asks once whether titles may be looked up online, before anything is sent.
struct LookUpQuestion: ViewModifier {
    let isActive: Bool
    @State private var artwork = ArtworkModel.shared

    func body(content: Content) -> some View {
        content.alert(
            "Look up your shows and movies online?",
            isPresented: Binding(get: { isActive && artwork.mustAsk }, set: { _ in })
        ) {
            Button("Look Up") { artwork.setLooksUp(true) }.keyboardShortcut(.defaultAction)
            Button("Not Now", role: .cancel) { artwork.setLooksUp(false) }
        } message: {
            Text(
                "\(AppInfo.displayName) can add descriptions, ratings and pictures. It would send the titles of your shows to TVmaze, and the titles and years of your movies to Wikipedia. Nothing else is sent. You can change this in Settings."
            )
        }
    }
}
