import SwiftUI

/// L'informativa in breve, leggibile anche senza rete. Il testo completo è in PRIVACY.md:
/// se cambia uno va aggiornato anche l'altro.
struct PrivacySections: View {
    private static let page = "https://github.com/rengokyojuro55/clavis"

    var body: some View {
        Section("In breve") {
            row("server.rack", "Clavis non ha un suo server e chi la sviluppa non riceve i tuoi dati. Niente pubblicità né statistiche.")
            row("key.fill", "Le password restano nel Portachiavi di questo iPhone e vanno solo al tuo servizio di posta.")
            row("tray.full.fill", "La posta già vista è salvata sul telefono, per leggerla anche senza rete.")
        }
        Section("Quando i dati escono dal telefono") {
            row("envelope.fill", "Verso il tuo servizio di posta, per leggere e spedire.")
            row("sparkles", "Verso Google, solo se colleghi Gemini, dai il consenso e usi una sua funzione.")
            row("photo.fill", "Verso i siti scelti dal mittente, se carichi le immagini o apri un collegamento.")
        }
        Section("Cancellare i dati") {
            Text("Togliendo un account spariscono la sua password, la posta salvata e le email non spedite. Fallo prima di eliminare l'app, perché iOS può conservare il Portachiavi.")
        }
        Section {
            Link("Informativa completa", destination: URL(string: Self.page + "/blob/main/PRIVACY.md")!)
            Link("Assistenza", destination: URL(string: Self.page + "/issues")!)
        } footer: {
            Text("La pagina di assistenza è pubblica: non scriverci password o il contenuto delle tue email.")
        }
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
    }
}

struct PrivacyView: View {
    var body: some View {
        Form { PrivacySections() }
            .auraBackground()
            .navigationTitle("Privacy")
            .navigationBarTitleDisplayMode(.inline)
    }
}
