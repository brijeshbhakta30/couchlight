import SwiftUI

/// How subtitles look. The same for every video.
struct SubtitleStyle: Codable, Equatable {
    enum TextColor: String, Codable, CaseIterable {
        case white, yellow, cyan, green, grey

        var color: Color {
            switch self {
            case .white: .white
            case .yellow: Color(.sRGB, red: 1, green: 0.88, blue: 0.3)
            case .cyan: Color(.sRGB, red: 0.5, green: 0.93, blue: 1)
            case .green: Color(.sRGB, red: 0.55, green: 0.95, blue: 0.55)
            case .grey: Color(.sRGB, red: 0.78, green: 0.78, blue: 0.78)
            }
        }
        var title: String { rawValue.capitalized }
    }

    enum Background: String, Codable, CaseIterable {
        case outline, shaded, solid

        var opacity: Double {
            switch self {
            case .outline: 0
            case .shaded: 0.6
            case .solid: 1
            }
        }
        var title: String {
            switch self {
            case .outline: "None, with a dark edge"
            case .shaded: "See-through black"
            case .solid: "Black"
            }
        }
    }

    /// Text size, where 1 is normal.
    var scale = 1.0
    /// `nil` for the Mac's own font.
    var font: String?
    var color = TextColor.white
    var background = Background.outline
    /// How far up from the usual place, as a part of the picture's height.
    var raise = 0.0

    func font(size: Double) -> Font {
        font.map { .custom($0, fixedSize: size).weight(.semibold) } ?? .system(size: size, weight: .semibold)
    }

    private static let key = "subtitleStyle"

    static func saved() -> Self {
        let saved = UserDefaults.standard.data(forKey: key)
        var style = saved.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
        // Where the size was kept before there was anything else to set.
        if saved == nil, let old = UserDefaults.standard.object(forKey: "subtitleScale") as? Double {
            style.scale = old
        }
        style.scale = min(max(style.scale, 0.5), 3)
        style.raise = min(max(style.raise, 0), 0.4)
        return style
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}

/// One line of subtitle text, the same over the video and in Settings.
struct SubtitleLook: ViewModifier {
    let style: SubtitleStyle
    /// The height of the picture the text is on.
    let height: Double

    func body(content: Content) -> some View {
        let size = max(height * 0.05, 12) * style.scale
        let outline = max(height * 0.002, 0.5)
        // Only drawn when there is no box, which has contrast enough of its own.
        let edge = Color.black.opacity(style.background == .outline ? 1 : 0)
        content
            .font(style.font(size: size))
            .foregroundStyle(style.color.color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, style.background == .outline ? 0 : size * 0.3)
            .background(.black.opacity(style.background.opacity), in: .rect(cornerRadius: size * 0.12))
            .shadow(color: edge, radius: outline)
            .shadow(color: edge, radius: outline)
            .shadow(color: edge, radius: outline * 2, y: outline)
    }
}
