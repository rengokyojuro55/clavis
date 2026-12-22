import SwiftUI

enum Theme: String, CaseIterable, Identifiable {
    case blue, purple, pink, orange, green, graphite

    var id: String { rawValue }

    static func named(_ raw: String) -> Theme { Theme(rawValue: raw) ?? .blue }

    var title: String {
        switch self {
        case .blue: return "Blu"
        case .purple: return "Viola"
        case .pink: return "Rosa"
        case .orange: return "Arancio"
        case .green: return "Verde"
        case .graphite: return "Grafite"
        }
    }

    var color: Color {
        switch self {
        case .blue: return Color(red: 0.16, green: 0.45, blue: 0.96)
        case .purple: return Color(red: 0.50, green: 0.33, blue: 0.93)
        case .pink: return Color(red: 0.90, green: 0.26, blue: 0.52)
        case .orange: return Color(red: 0.92, green: 0.42, blue: 0.13)
        case .green: return Color(red: 0.10, green: 0.58, blue: 0.42)
        case .graphite: return Color(red: 0.42, green: 0.46, blue: 0.54)
        }
    }

    /// Il secondo colore delle sfumature.
    var accent: Color {
        switch self {
        case .blue: return Color(red: 0.38, green: 0.30, blue: 0.95)
        case .purple: return Color(red: 0.86, green: 0.30, blue: 0.80)
        case .pink: return Color(red: 0.98, green: 0.45, blue: 0.30)
        case .orange: return Color(red: 0.88, green: 0.22, blue: 0.38)
        case .green: return Color(red: 0.06, green: 0.46, blue: 0.66)
        case .graphite: return Color(red: 0.26, green: 0.30, blue: 0.40)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [color, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Un colore stabile per un nome.
    static func color(for name: String) -> Color {
        let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .red]
        let sum = name.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 9973 }
        return palette[sum % palette.count]
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Automatico"
        case .light: return "Chiaro"
        case .dark: return "Scuro"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

extension MailFolder {
    var color: Color {
        switch self {
        case .inbox: return .blue
        case .starred: return .orange
        case .important: return .yellow
        case .sent: return .teal
        case .drafts: return .gray
        case .all: return .indigo
        case .spam: return .red
        case .trash: return .gray
        case .label: return .green
        }
    }
}

extension MailCategory {
    var color: Color {
        switch self {
        case .all: return .gray
        case .primary: return .blue
        case .promotions: return .green
        case .social: return .indigo
        case .updates: return .orange
        case .forums: return .purple
        case .purchases: return .pink
        case .snoozed: return .indigo
        case .scheduled: return .teal
        }
    }
}

struct ThemePicker: View {
    @Binding var selection: String
    @Namespace private var ring

    var body: some View {
        HStack {
            ForEach(Theme.allCases) { theme in
                Button {
                    withAnimation(.spring(duration: 0.4, bounce: 0.35)) { selection = theme.rawValue }
                } label: {
                    Circle()
                        .fill(theme.gradient)
                        .frame(width: 34, height: 34)
                        .overlay {
                            if selection == theme.rawValue {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(Color.white)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        .background {
                            if selection == theme.rawValue {
                                Circle()
                                    .stroke(theme.color, lineWidth: 3)
                                    .padding(-5)
                                    .matchedGeometryEffect(id: "anello", in: ring)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(theme.title)
            }
        }
    }
}

struct AvatarView: View {
    let name: String
    var size: CGFloat = 44

    private var initials: String {
        let letters = name
            .replacingOccurrences(of: "A: ", with: "")
            .split(separator: " ")
            .prefix(2)
            .compactMap { $0.first(where: { $0.isLetter || $0.isNumber }) }
        return String(letters).uppercased()
    }

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.white)
            .frame(width: size, height: size)
            .background(Theme.color(for: name).gradient, in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
    }
}
