import SwiftUI
import UserNotifications

@main
struct LetteraApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var session = Session()

    init() {
        AttachmentFile.removeAll()
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(session)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Notifier.schedule()
                Outbox.shared.flush()
                let accounts = session.accounts
                Task {
                    for account in accounts { await account.expireConnections() }
                }
            }
        }
        .backgroundTask(.appRefresh(Notifier.taskID)) {
            await Notifier.check()
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var outbox = Outbox.shared
    @ObservedObject private var network = NetworkMonitor.shared
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue

    var body: some View {
        content
            .tint(Theme.named(themeRaw).color)
            .task(id: scenePhase) {
                if scenePhase == .active { await session.watchInbox() }
            }
            .preferredColorScheme((Appearance(rawValue: appearanceRaw) ?? .system).scheme)
    }

    private var isShowingFailure: Binding<Bool> {
        Binding(get: { outbox.failure != nil }, set: { if !$0 { outbox.failure = nil } })
    }

    @ViewBuilder
    private var content: some View {
        if let account = session.account {
            TabView {
                NavigationStack {
                    MailListView(folder: .inbox, account: account)
                }
                .tabItem { Label("Posta", systemImage: "tray.full") }
                .badge(session.unread)

                FoldersView(account: account)
                    .tabItem { Label("Cartelle", systemImage: "folder") }

                SettingsView(account: account)
                    .tabItem { Label("Impostazioni", systemImage: "gearshape") }
            }
            .shrinkingTabBar()
            .id(account.email)
            .overlay(alignment: .top) {
                if outbox.pending != nil {
                    OutboxBanner { outbox.cancel() }
                }
            }
            .animation(.spring(duration: 0.4, bounce: 0.25), value: outbox.pending == nil)
            .alert("Email non inviata", isPresented: isShowingFailure) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(outbox.failure ?? "")
            }
            .task(id: network.isOnline) {
                if network.isOnline { await outbox.retryAll(accounts: session.accounts) }
            }
            .sheet(item: $outbox.reopened) { draft in
                ComposeView(account: account, draft: draft)
            }
        } else {
            SignInView()
        }
    }
}
