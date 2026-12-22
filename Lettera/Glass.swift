import SwiftUI

extension View {
    /// Liquid Glass da iOS 26, materiale sfocato sulle versioni precedenti.
    @ViewBuilder
    func glassy<S: Shape>(in shape: S, tint: Color? = nil, isInteractive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(Glass.regular.tint(tint).interactive(isInteractive), in: shape)
        } else {
            background(
                tint.map { AnyShapeStyle($0.gradient) } ?? AnyShapeStyle(.ultraThinMaterial),
                in: shape
            )
            .overlay(shape.stroke(Color.white.opacity(0.15), lineWidth: 1))
        }
    }

    /// Da iOS 26 la barra in basso si restringe mentre scorri.
    @ViewBuilder
    func shrinkingTabBar() -> some View {
        if #available(iOS 26.0, *) {
            tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
    }

    /// Lo sfondo colorato dietro a elenchi e moduli.
    func auraBackground() -> some View {
        scrollContentBackground(.hidden)
            .background { AuraBackground().ignoresSafeArea() }
    }
}

/// Avvicina più elementi di vetro, che così si fondono fra loro.
struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// Un alone sfumato nei colori del tema: dà al vetro qualcosa da riflettere.
struct AuraBackground: View {
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let theme = Theme.named(themeRaw)
        let strength = scheme == .dark ? 0.42 : 0.26
        ZStack {
            Color(.systemGroupedBackground)
            RadialGradient(
                colors: [theme.color.opacity(strength), Color.clear],
                center: .topLeading, startRadius: 0, endRadius: 460
            )
            RadialGradient(
                colors: [theme.accent.opacity(strength), Color.clear],
                center: UnitPoint(x: 1.05, y: 0.22), startRadius: 0, endRadius: 380
            )
            RadialGradient(
                colors: [theme.color.opacity(strength * 0.7), Color.clear],
                center: .bottomTrailing, startRadius: 0, endRadius: 420
            )
        }
        .animation(.smooth(duration: 0.7), value: themeRaw)
    }
}

/// Il saluto in cima alla posta in arrivo.
struct InboxHero: View {
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue

    let unread: Int
    let isLoading: Bool

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<13: return "Buongiorno"
        case 13..<18: return "Buon pomeriggio"
        case 18..<23: return "Buonasera"
        default: return "Buonanotte"
        }
    }

    private var status: String {
        if isLoading { return "Controllo la posta…" }
        switch unread {
        case 0: return "Hai letto tutto"
        case 1: return "1 conversazione da leggere"
        default: return "\(unread) conversazioni da leggere"
        }
    }

    var body: some View {
        let theme = Theme.named(themeRaw)
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting)
                    .font(.system(.title, design: .rounded, weight: .bold))
                Text(status)
                    .font(.subheadline.weight(.medium))
                    .opacity(0.9)
                    .contentTransition(.numericText())
            }
            Spacer()
            Image(systemName: unread == 0 ? "checkmark.seal.fill" : "envelope.open.fill")
                .font(.system(size: 38))
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .background(theme.gradient, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: theme.color.opacity(0.35), radius: 14, y: 6)
        .animation(.snappy, value: unread)
        .accessibilityElement(children: .combine)
    }
}
