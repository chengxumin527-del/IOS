import SwiftUI

enum AnalyzerTheme {
    static let background = Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)
    static let surface = Color(red: 30 / 255, green: 41 / 255, blue: 59 / 255)
    static let surface2 = Color(red: 51 / 255, green: 65 / 255, blue: 85 / 255)
    static let text = Color(red: 248 / 255, green: 250 / 255, blue: 252 / 255)
    static let muted = Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255)
    static let accent = Color(red: 34 / 255, green: 197 / 255, blue: 94 / 255)
    static let accentInk = Color(red: 5 / 255, green: 46 / 255, blue: 22 / 255)
    static let warning = Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
    static let danger = Color(red: 251 / 255, green: 113 / 255, blue: 133 / 255)
    static let info = Color(red: 125 / 255, green: 211 / 255, blue: 252 / 255)

    static let mono = Font.system(.body, design: .monospaced)
    static let monoSmall = Font.system(.footnote, design: .monospaced)
}

struct Card<Content: View>: View {
    var content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AnalyzerTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
    }
}

struct Chip: View {
    var title: String
    var systemImage: String?
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
            }
            Text(title)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(filled ? AnalyzerTheme.accentInk : AnalyzerTheme.text)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(filled ? AnalyzerTheme.accent : AnalyzerTheme.surface2)
        .clipShape(Capsule())
        .accessibilityElement(children: .combine)
    }
}
