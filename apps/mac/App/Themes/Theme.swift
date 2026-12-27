import SwiftUI

/// Every colour the app uses outside the player, which is always black.
struct Theme: Equatable {
    let name: String
    let background: Color
    let surface: Color
    let text: Color
    let mutedText: Color
    /// For buttons and the selection. Text on it uses the background colour.
    let accent: Color
    let isDark: Bool

    static let lamplight = Theme(
        name: "Lamplight", background: Color(hex: 0x16110D), surface: Color(hex: 0x221A14),
        text: Color(hex: 0xF5EBDD), mutedText: Color(hex: 0xB5A594), accent: Color(hex: 0xFFB454),
        isDark: true)
    static let midnight = Theme(
        name: "Midnight", background: Color(hex: 0x0C1220), surface: Color(hex: 0x161F33),
        text: Color(hex: 0xE8EEFA), mutedText: Color(hex: 0x9BA9C4), accent: Color(hex: 0x6EA8FF),
        isDark: true)
    static let aurora = Theme(
        name: "Aurora", background: Color(hex: 0x0B1716), surface: Color(hex: 0x142523),
        text: Color(hex: 0xE4F3EF), mutedText: Color(hex: 0x93B0AA), accent: Color(hex: 0x4FE0B5),
        isDark: true)
    static let velvet = Theme(
        name: "Velvet", background: Color(hex: 0x180D18), surface: Color(hex: 0x271628),
        text: Color(hex: 0xF7E9F3), mutedText: Color(hex: 0xBCA0B6), accent: Color(hex: 0xFF7EB6),
        isDark: true)
    static let blackout = Theme(
        name: "Blackout", background: Color(hex: 0x000000), surface: Color(hex: 0x121212),
        text: Color(hex: 0xF2F2F2), mutedText: Color(hex: 0xA3A3A3), accent: Color(hex: 0xFFD166),
        isDark: true)
    static let paper = Theme(
        name: "Paper", background: Color(hex: 0xFAF6EF), surface: Color(hex: 0xFFFFFF),
        text: Color(hex: 0x231D17), mutedText: Color(hex: 0x6B5F53), accent: Color(hex: 0xA84A00),
        isDark: false)

    static let all = [lamplight, midnight, aurora, velvet, blackout, paper]
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

extension EnvironmentValues {
    @Entry var theme = Theme.lamplight
}

/// The main button on a screen.
struct AccentButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .foregroundStyle(theme.background)
            .background(theme.accent, in: .rect(cornerRadius: 10))
            .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

/// Other buttons.
struct SurfaceButtonStyle: ButtonStyle {
    var isOn = false
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(isOn ? theme.background : theme.text)
            .background(isOn ? theme.text : theme.surface, in: .rect(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

/// The outline around the item chosen with the arrow keys.
struct SelectionOutline: ViewModifier {
    let isSelected: Bool
    let cornerRadius: Double
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: cornerRadius + 4)
                    .strokeBorder(theme.accent, lineWidth: 3)
                    .padding(-6)
            }
        }
    }
}

extension View {
    func selectionOutline(_ isSelected: Bool, cornerRadius: Double = 10) -> some View {
        modifier(SelectionOutline(isSelected: isSelected, cornerRadius: cornerRadius))
    }
}
