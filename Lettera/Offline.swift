import CryptoKit
import Foundation
import Network
import SwiftUI

/// Sa se il telefono è in rete.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var isOnline = true
    /// Rete cellulare o a consumo: niente download anticipati.
    private(set) var isExpensive = false
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            let expensive = path.isExpensive || path.isConstrained
            Task { @MainActor in
                NetworkMonitor.shared.isExpensive = expensive
                if NetworkMonitor.shared.isOnline != online {
                    withAnimation { NetworkMonitor.shared.isOnline = online }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "lettera.network"))
    }
}

/// La posta già vista, conservata sul telefono per leggerla subito e anche senza rete.
enum MailCache {
    private static let maximumFiles = 200

    private static var root: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Posta")
    }

    private static func safe(_ name: String) -> String {
        name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "x"
    }

    /// Ogni account ha la sua cartella; ciò che non dipende dall'account sta in "comune".
    private static func file(_ kind: String, _ name: String, account: String = "comune") -> URL {
        // I nomi lunghi si riducono a un'impronta, così due diversi non si confondono.
        let short = safe(name).count > 180 ? key(name) : safe(name)
        return folder(kind, account).appendingPathComponent(short + ".json")
    }

    private static func folder(_ kind: String, _ account: String) -> URL {
        root.appendingPathComponent(safe(account)).appendingPathComponent(kind)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private static func read<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    static func saveHeaders(_ headers: [MailHeader], folder: MailFolder, account: String) {
        write(headers, to: file("cartelle", folder.id, account: account))
    }

    static func headers(folder: MailFolder, account: String) -> [MailHeader] {
        read([MailHeader].self, from: file("cartelle", folder.id, account: account)) ?? []
    }

    /// Asincrone, quindi fuori dal thread dell'interfaccia: una conversazione può pesare qualche MB.
    static func saveConversation(_ messages: [FullMessage], id: String, account: String) async {
        write(messages, to: file("conversazioni", id, account: account))
        prune("conversazioni", account, maximum: maximumFiles)
    }

    static func conversation(id: String, account: String) async -> [FullMessage] {
        read([FullMessage].self, from: file("conversazioni", id, account: account)) ?? []
    }

    // Le traduzioni già fatte tornano all'istante.
    private static func key(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Il numero cambia quando cambia il modo di tradurre, così le traduzioni vecchie non tornano.
    private static func translationKey(_ text: String) -> String { key("2|" + text) }

    static func saveTranslation(_ translation: String, of text: String) async {
        write([translation], to: file("traduzioni", translationKey(text)))
        prune("traduzioni", "comune", maximum: maximumFiles)
    }

    static func translation(of text: String) async -> String? {
        read([String].self, from: file("traduzioni", translationKey(text)))?.first
    }

    // Gli allegati già aperti non si riscaricano.
    static func saveAttachment(_ data: Data, id: String, account: String) async {
        let url = file("allegati", id, account: account)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        prune("allegati", account, maximum: 30)
    }

    static func attachment(id: String, account: String) async -> Data? {
        try? Data(contentsOf: file("allegati", id, account: account))
    }

    static func clear(_ account: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(safe(account)))
        try? FileManager.default.removeItem(at: root.appendingPathComponent("comune"))
    }

    /// Tiene solo i file salvati più di recente.
    private static func prune(_ kind: String, _ account: String, maximum: Int) {
        let folder = MailCache.folder(kind, account)
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key]),
              files.count > maximum
        else { return }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: [key]))?.contentModificationDate ?? Date.distantPast)
        }
        for item in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(maximum) {
            try? FileManager.default.removeItem(at: item.0)
        }
    }
}

/// Una riga discreta al posto di un avviso che blocca lo schermo.
struct ConnectionBanner: View {
    let isOnline: Bool
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isOnline ? "exclamationmark.icloud" : "wifi.slash")
            Text(isOnline ? "Il server non risponde. Vedi la posta salvata." : "Sei offline. Vedi la posta salvata.")
                .font(.subheadline)
            Spacer(minLength: 4)
            if isOnline {
                Button("Riprova", action: retry).font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .glassy(in: Capsule())
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}
