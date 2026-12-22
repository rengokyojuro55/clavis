import SwiftUI

extension View {
    /// Dà un nome a un elemento di vetro: due elementi con lo stesso nome si trasformano l'uno nell'altro.
    @ViewBuilder
    func glassID(_ id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 26.0, *) {
            glassEffectID(id, in: namespace)
        } else {
            matchedGeometryEffect(id: id, in: namespace)
        }
    }

    /// Entra dal basso con una molla leggera.
    func rising(delay: Double = 0) -> some View {
        modifier(Rising(delay: delay))
    }

    /// Le schede si rimpiccioliscono appena quando escono dallo schermo.
    func easingAtEdges() -> some View {
        modifier(EasingAtEdges())
    }
}

/// Con "Riduci movimento" attivo nell'iPhone resta solo la dissolvenza.
private struct Rising: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    let delay: Double

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible || reduceMotion ? 0 : 22)
            .scaleEffect(isVisible || reduceMotion ? 1 : 0.95)
            .onAppear {
                withAnimation(.spring(duration: 0.45, bounce: 0.22).delay(delay)) { isVisible = true }
            }
    }
}

private struct EasingAtEdges: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let amount = reduceMotion ? 0.0 : 0.05
        return content.scrollTransition(.interactive) { view, phase in
            view
                .scaleEffect(phase.isIdentity ? 1 : 1 - amount)
                .opacity(phase.isIdentity ? 1 : 1 - amount * 6)
        }
    }
}

/// Un pulsante che cede sotto il dito e torna su.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(duration: 0.3, bounce: 0.4), value: configuration.isPressed)
    }
}
