import PDFKit
import SwiftUI

/// Le copie che servono per vedere o condividere un allegato: durano finché è aperto.
enum AttachmentFile {
    private static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Allegati") }

    /// Il nome arriva dal mittente: niente barre, così il file resta nella sua cartella.
    static func save(_ data: Data, name: String) throws -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
        let file = folder.appendingPathComponent(clean.hasPrefix(".") ? "Allegato" + clean : clean)
        try data.write(to: file, options: .completeFileProtection)
        return file
    }

    static func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// All'avvio toglie le copie rimaste, comprese quelle delle versioni fino alla 22.
    static func removeAll() {
        let files = FileManager.default
        try? files.removeItem(at: root)
        let old = (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in old where UUID(uuidString: folder.lastPathComponent) != nil {
            try? files.removeItem(at: folder)
        }
    }
}

/// Gli allegati di un messaggio. I PDF si vedono direttamente, gli altri si aprono con un tocco.
struct AttachmentList: View {
    let attachments: [MailAttachment]
    let load: (MailAttachment) async throws -> Data
    let open: (MailAttachment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(attachments) { item in
                if item.name.lowercased().hasSuffix(".pdf") {
                    PDFCard(item: item, load: load)
                } else if PhotoCard.canShow(item) {
                    PhotoCard(item: item, load: load, open: open)
                } else {
                    Button {
                        open(item)
                    } label: {
                        AttachmentLabel(item: item, symbol: "paperclip")
                            .background(
                                Color(.tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Una foto allegata, visibile direttamente; con un tocco si apre a tutto schermo.
struct PhotoCard: View {
    @State private var photo: UIImage?
    @State private var isLoading = false

    let item: MailAttachment
    let load: (MailAttachment) async throws -> Data
    let open: (MailAttachment) -> Void

    static func canShow(_ item: MailAttachment) -> Bool {
        let kind = (item.name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp"].contains(kind)
    }

    var body: some View {
        Button {
            open(item)
        } label: {
            VStack(spacing: 0) {
                if let photo = photo {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 320)
                } else if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 90)
                }
                AttachmentLabel(item: item, symbol: "photo")
            }
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .animation(.smooth, value: photo == nil)
        .task {
            if photo != nil || item.size > 12_000_000 || NetworkMonitor.shared.isExpensive && item.size > 1_500_000 { return }
            isLoading = true
            defer { isLoading = false }
            if let data = try? await load(item), let image = UIImage(data: data) {
                photo = await image.byPreparingThumbnail(ofSize: fitted(image.size)) ?? image
            }
        }
    }

    /// Una copia piccola basta per l'anteprima e non occupa memoria.
    private func fitted(_ size: CGSize) -> CGSize {
        let scale = min(1, 1400 / max(size.width, size.height, 1))
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

struct AttachmentLabel: View {
    let item: MailAttachment
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(item.name).lineLimit(1)
            Spacer(minLength: 4)
            Text(Int64(item.size).formatted(.byteCount(style: .file)))
                .foregroundStyle(Color.secondary)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

struct OpenedPDF: Identifiable {
    let id = UUID()
    var url: URL
    var document: PDFDocument
}

/// La prima pagina di un PDF dentro l'email; con un tocco si legge tutto.
struct PDFCard: View {
    @State private var page: UIImage?
    @State private var pdf: PDFDocument?
    @State private var data: Data?
    @State private var reading: OpenedPDF?
    @State private var copy: URL?
    @State private var isLoading = false
    @State private var errorText: String?
    @Namespace private var zoom

    let item: MailAttachment
    let load: (MailAttachment) async throws -> Data

    /// In Wi-Fi i PDF leggeri compaiono da soli.
    private static let automaticSize = 5_000_000

    var body: some View {
        Button {
            Task {
                await prepare()
                read()
            }
        } label: {
            VStack(spacing: 0) {
                if let page = page {
                    Image(uiImage: page)
                        .resizable()
                        .scaledToFill()
                        .frame(height: 220, alignment: .top)
                        .frame(maxWidth: .infinity)
                        .clipped()
                } else if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 90)
                }
                AttachmentLabel(item: item, symbol: "doc.richtext")
                if let errorText = errorText {
                    Text(errorText).font(.caption).foregroundStyle(Color.red).padding(.bottom, 8)
                } else {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .matchedTransitionSource(id: "pdf", in: zoom)
        .animation(.smooth, value: page == nil)
        .task {
            if item.size < PDFCard.automaticSize, !NetworkMonitor.shared.isExpensive { await prepare() }
        }
        .sheet(item: $reading, onDismiss: removeCopy) { opened in
            PDFReader(name: item.name, pdf: opened)
                .navigationTransition(.zoom(sourceID: "pdf", in: zoom))
        }
    }

    private var caption: String {
        guard let count = pdf?.pageCount else { return "Tocca per leggere" }
        return (count == 1 ? "1 pagina" : "\(count) pagine") + " · Tocca per leggere"
    }

    private func prepare() async {
        if pdf != nil || isLoading { return }
        isLoading = true
        errorText = nil
        defer { isLoading = false }
        do {
            let content = try await load(item)
            guard let document = PDFDocument(data: content) else {
                errorText = "Questo PDF non si può leggere."
                return
            }
            data = content
            pdf = document
            page = document.page(at: 0)?.thumbnail(of: CGSize(width: 900, height: 1200), for: .cropBox)
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// La copia su disco serve solo per condividere, quindi nasce quando il PDF si apre.
    private func read() {
        guard reading == nil, let pdf = pdf, let data = data else { return }
        do {
            let url = try AttachmentFile.save(data, name: item.name)
            copy = url
            reading = OpenedPDF(url: url, document: pdf)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func removeCopy() {
        if let copy = copy { AttachmentFile.remove(copy) }
        copy = nil
    }
}

struct PDFReader: View {
    @Environment(\.dismiss) private var dismiss
    let name: String
    let pdf: OpenedPDF

    var body: some View {
        NavigationStack {
            PDFPages(document: pdf.document)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        ShareLink(item: pdf.url)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fine") { dismiss() }
                    }
                }
        }
    }
}

struct PDFPages: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) { }
}
