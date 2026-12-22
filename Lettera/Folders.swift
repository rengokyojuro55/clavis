import SwiftUI

/// Le caselle che tiene Clavis, non il server.
enum LocalBox: Hashable {
    case snoozed, outbox
}

struct FoldersView: View {
    @EnvironmentObject private var session: Session
    @ObservedObject private var outbox = Outbox.shared
    @ObservedObject private var organizer = Organizer.shared
    @Namespace private var zoom
    let account: Account

    private var folders: Set<MailFolder> { Set(account.folders) }

    var body: some View {
        NavigationStack {
            List {
                if account.isGmail {
                    Section {
                        ForEach(MailCategory.main) { categoryRow($0) }
                    }
                }
                Section {
                    folderRows([.inbox, .starred])
                    localRow(.snoozed, "Posticipati", "clock.fill", .indigo, organizer.snoozed.count)
                    folderRows([.important])
                    if account.isGmail { categoryRow(.purchases) }
                    folderRows([.sent])
                    if account.isGmail { categoryRow(.scheduled) }
                    localRow(.outbox, "Posta in uscita", "tray.and.arrow.up.fill", .orange, outbox.waiting.count)
                    folderRows([.drafts, .all, .spam, .trash])
                }
                if !session.labels.isEmpty {
                    Section(account.isGmail ? "Etichette" : "Altre cartelle") {
                        ForEach(session.labels) { label in
                            folderRow(label, color: Theme.color(for: label.title))
                        }
                    }
                }
            }
            .auraBackground()
            .navigationTitle("Cartelle")
            .navigationDestination(for: MailFolder.self) { folder in
                MailListView(folder: folder, account: account)
                    .navigationTransition(.zoom(sourceID: folder, in: zoom))
            }
            .navigationDestination(for: MailCategory.self) { category in
                MailListView(folder: category.folder, account: account, category: category)
                    .navigationTransition(.zoom(sourceID: category, in: zoom))
            }
            .navigationDestination(for: LocalBox.self) { box in
                localPage(box).navigationTransition(.zoom(sourceID: box, in: zoom))
            }
            .task { await session.loadOverview() }
            .refreshable { await session.loadOverview() }
        }
    }

    @ViewBuilder
    private func localPage(_ box: LocalBox) -> some View {
        switch box {
        case .snoozed: SnoozedView(account: account)
        case .outbox: OutboxView()
        }
    }

    private func folderRows(_ wanted: [MailFolder]) -> some View {
        ForEach(wanted.filter { folders.contains($0) }) { folder in
            folderRow(folder, color: folder.color)
        }
    }

    private func folderRow(_ folder: MailFolder, color: Color) -> some View {
        NavigationLink(value: folder) {
            FolderLabel(
                title: account.title(of: folder), symbol: folder.symbol, color: color,
                count: session.unreadByFolder[folder] ?? 0
            )
        }
        .matchedTransitionSource(id: folder, in: zoom)
    }

    private func categoryRow(_ category: MailCategory) -> some View {
        NavigationLink(value: category) {
            FolderLabel(
                title: category.title, symbol: category.symbol, color: category.color,
                count: session.unreadByCategory[category] ?? 0,
                isHighlighted: [.social, .promotions, .updates, .forums].contains(category)
            )
        }
        .matchedTransitionSource(id: category, in: zoom)
    }

    private func localRow(
        _ box: LocalBox, _ title: String, _ symbol: String, _ color: Color, _ count: Int
    ) -> some View {
        NavigationLink(value: box) {
            FolderLabel(title: title, symbol: symbol, color: color, count: count)
        }
        .matchedTransitionSource(id: box, in: zoom)
    }
}

struct FolderLabel: View {
    let title: String
    let symbol: String
    let color: Color
    let count: Int
    var isHighlighted = false

    private var number: String { count > 99 ? "99+" : String(count) }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title)
            Spacer()
            if count > 0 {
                if isHighlighted {
                    Text(number + " da leggere")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(color.opacity(0.18), in: Capsule())
                } else {
                    Text(number)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                        .contentTransition(.numericText())
                }
            }
        }
    }
}

/// Le email rimandate in Clavis e, con Gmail, anche quelle posticipate dall'app di Gmail.
struct SnoozedView: View {
    @ObservedObject private var organizer = Organizer.shared
    @StateObject private var inbox: MailListModel
    let account: Account

    init(account: Account) {
        self.account = account
        _inbox = StateObject(wrappedValue: MailListModel(folder: .inbox, account: account))
    }

    var body: some View {
        List {
            Section("Posticipate in Clavis") {
                if organizer.snoozed.isEmpty {
                    Text("Nessuna").foregroundStyle(Color.secondary)
                }
                ForEach(organizer.snoozed, id: \.thread.id) { item in
                    NavigationLink {
                        ConversationView(thread: item.thread, list: inbox)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.thread.counterpart(me: account.email)).font(.headline).lineLimit(1)
                            Text(item.thread.subject).font(.subheadline).lineLimit(1)
                            Label("Torna: " + item.until.fullLabel, systemImage: "clock")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Riporta in arrivo") {
                            withAnimation { organizer.wake(item.thread.id) }
                        }
                        .tint(.green)
                    }
                }
            }
            if account.isGmail {
                Section {
                    NavigationLink("Posticipati da Gmail") {
                        MailListView(folder: .all, account: account, category: .snoozed)
                    }
                }
            }
        }
        .auraBackground()
        .navigationTitle("Posticipati")
    }
}

/// Le email che non sono ancora partite.
struct OutboxView: View {
    @EnvironmentObject private var session: Session
    @ObservedObject private var outbox = Outbox.shared

    var body: some View {
        List {
            ForEach(outbox.waiting) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.mail.subject.isEmpty ? "(senza oggetto)" : item.mail.subject).font(.headline)
                    Text("Da \(item.email) a \(item.mail.recipients.joined(separator: ", "))")
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                    Text(item.reason).font(.footnote).foregroundStyle(Color.red)
                    HStack(spacing: 8) {
                        if outbox.sending.contains(item.id) {
                            ProgressView()
                        } else {
                            Button("Riprova") {
                                Task { await outbox.retry(item, accounts: session.accounts) }
                            }
                            Button("Modifica") { outbox.edit(item) }
                        }
                    }
                    .buttonStyle(ChipStyle())
                }
                .padding(.vertical, 4)
                .swipeActions {
                    Button("Elimina", role: .destructive) { outbox.remove(item) }
                }
            }
        }
        .auraBackground()
        .overlay {
            if outbox.waiting.isEmpty {
                ContentUnavailableView(
                    "Tutto inviato",
                    systemImage: "paperplane.fill",
                    description: Text("Se un'email non parte la trovi qui, e con la rete riparte da sola.")
                )
                .allowsHitTesting(false)
            }
        }
        .navigationTitle("Posta in uscita")
    }
}
