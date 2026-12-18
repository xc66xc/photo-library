import SwiftUI

enum AppTheme {
    static let canvas = Color(red: 0.969, green: 0.961, blue: 0.941)
    static let sidebar = Color(red: 0.922, green: 0.910, blue: 0.882)
    static let surface = Color(red: 0.992, green: 0.988, blue: 0.976)
    static let surfaceMuted = Color(red: 0.945, green: 0.933, blue: 0.906)
    static let border = Color(red: 0.851, green: 0.831, blue: 0.792)
    static let borderSoft = Color(red: 0.906, green: 0.890, blue: 0.855)
    static let text = Color(red: 0.122, green: 0.129, blue: 0.122)
    static let textSoft = Color(red: 0.400, green: 0.392, blue: 0.369)
    static let textFaint = Color(red: 0.549, green: 0.537, blue: 0.506)
    static let accent = Color(red: 0.122, green: 0.435, blue: 0.412)
    static let accentStrong = Color(red: 0.094, green: 0.365, blue: 0.345)
    static let accentSoft = Color(red: 0.875, green: 0.933, blue: 0.922)
    static let danger = Color(red: 0.706, green: 0.322, blue: 0.263)
}

struct PanelButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Color.white : AppTheme.text)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        prominent
                            ? AppTheme.accent.opacity(configuration.isPressed ? 0.82 : 1)
                            : AppTheme.surface
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(prominent ? Color.clear : AppTheme.border, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.86 : 1)
    }
}

struct QuietIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(configuration.isPressed ? AppTheme.surfaceMuted : Color.clear)
            )
            .foregroundStyle(AppTheme.textSoft)
    }
}
