import AppIntents

/// L'azione per Comandi Rapidi: con un'automazione la posta si controlla più spesso
/// di quanto iOS concede da solo, senza aprire l'app.
struct CheckMailIntent: AppIntent {
    static let title: LocalizedStringResource = "Controlla la posta"
    static let description = IntentDescription("Cerca nuove email in tutti gli account e avvisa se ce ne sono.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await Notifier.check(minimumGap: 180)
        return .result()
    }
}

struct ClavisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckMailIntent(),
            phrases: ["Controlla la posta con \(.applicationName)"],
            shortTitle: "Controlla la posta",
            systemImageName: "envelope.badge"
        )
    }
}
