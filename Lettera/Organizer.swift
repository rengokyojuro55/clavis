import SwiftUI
import UserNotifications

/// Una conversazione nascosta fino a una certa ora.
struct SnoozedThread: Codable, Hashable {
    var thread: MailThread
    var until: Date
}

/// Ciò che Lettera ricorda da sola: conversazioni fissate, posticipate e mittenti prioritari.
@MainActor
final class Organizer: ObservableObject {
    static let shared = Organizer()

    private struct Saved: Codable {
        var pinned: [MailThread] = []
        var snoozed: [SnoozedThread] = []
        var priority: Set<String> = []
    }

    @Published private var saved: Saved {
        didSet { save() }
    }

    private static let key = "organizer"
    /// L'account a cui appartengono i dati aperti.
    private(set) var owner = ""

    private init() {
        saved = Saved()
    }

    func open(_ account: String) {
        if owner == account { return }
        owner = ""
        let store = UserDefaults.standard
        // I dati della versione con un solo account passano al primo che si apre.
        let old = store.data(forKey: Organizer.key)
        let data = store.data(forKey: Organizer.key + "." + account) ?? old ?? Data()
        store.removeObject(forKey: Organizer.key)
        let loaded = (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
        owner = account
        saved = loaded
    }

    func erase(_ account: String) {
        let data = UserDefaults.standard.data(forKey: Organizer.key + "." + account) ?? Data()
        for item in (try? JSONDecoder().decode(Saved.self, from: data))?.snoozed ?? [] {
            Notifier.cancelReminder(id: item.thread.id)
        }
        if owner == account {
            owner = ""
            saved = Saved()
        }
        UserDefaults.standard.removeObject(forKey: Organizer.key + "." + account)
    }

    var pinned: [MailThread] { saved.pinned }
    var snoozed: [SnoozedThread] { saved.snoozed }

    // MARK: Fissate

    func isPinned(_ thread: MailThread) -> Bool {
        saved.pinned.contains { $0.id == thread.id }
    }

    func togglePin(_ thread: MailThread) {
        if isPinned(thread) {
            saved.pinned.removeAll { $0.id == thread.id }
        } else {
            saved.pinned.append(thread)
        }
    }

    // MARK: Mittenti prioritari

    static func sender(of thread: MailThread, me: String) -> MailAddress? {
        thread.messages.last { $0.from.email.lowercased() != me }?.from
    }

    func isPriority(_ thread: MailThread, me: String) -> Bool {
        guard let sender = Organizer.sender(of: thread, me: me) else { return false }
        return saved.priority.contains(sender.email.lowercased())
    }

    func togglePriority(_ thread: MailThread, me: String) {
        guard let email = Organizer.sender(of: thread, me: me)?.email.lowercased() else { return }
        if saved.priority.contains(email) {
            saved.priority.remove(email)
        } else {
            saved.priority.insert(email)
        }
    }

    // MARK: Posticipate

    /// Dice se l'avviso si può mostrare. L'avviso arriva anche con l'app chiusa: lo tiene iOS.
    func snooze(_ thread: MailThread, until date: Date) async -> Bool {
        saved.snoozed.removeAll { $0.thread.id == thread.id }
        saved.snoozed.append(SnoozedThread(thread: thread, until: date))
        guard await Notifier.requestPermission() else { return false }
        await Notifier.remind(id: thread.id, title: thread.messages.last?.from.display ?? "Clavis", body: thread.subject, at: date)
        return true
    }

    func wake(_ id: String) {
        if !saved.snoozed.contains(where: { $0.thread.id == id }) { return }
        saved.snoozed.removeAll { $0.thread.id == id }
        Notifier.cancelReminder(id: id)
    }

    /// Un promemoria scaduto ha finito il suo lavoro quando apri la conversazione.
    func opened(_ id: String) {
        if saved.snoozed.contains(where: { $0.thread.id == id && $0.until <= Date() }) { wake(id) }
    }

    // MARK: Aggiornamento

    /// Aggiorna le copie salvate; se arriva una risposta, la conversazione posticipata torna visibile.
    func refresh(with threads: [MailThread]) {
        var copy = saved
        for thread in threads {
            if let index = copy.pinned.firstIndex(where: { $0.id == thread.id }) {
                copy.pinned[index] = thread
            }
            if let index = copy.snoozed.firstIndex(where: { $0.thread.id == thread.id }) {
                if thread.date > copy.snoozed[index].thread.date {
                    copy.snoozed.remove(at: index)
                    Notifier.cancelReminder(id: thread.id)
                } else {
                    copy.snoozed[index].thread = thread
                }
            }
        }
        if copy.pinned != saved.pinned || copy.snoozed != saved.snoozed { saved = copy }
    }

    func forget(_ ids: Set<String>) {
        for id in ids { wake(id) }
        if saved.pinned.contains(where: { ids.contains($0.id) }) {
            saved.pinned.removeAll { ids.contains($0.id) }
        }
    }

    private func save() {
        if owner.isEmpty { return }
        if let data = try? JSONEncoder().encode(saved) {
            UserDefaults.standard.set(data, forKey: Organizer.key + "." + owner)
        }
    }
}

/// Divide la posta in arrivo in gruppi: prima ciò che conta, poi il resto.
enum SmartInbox {
    static let enabledKey = "smartInbox"

    private enum Kind { case person, notice, newsletter }

    private static func kind(of thread: MailThread) -> Kind {
        guard let last = thread.messages.last else { return .person }
        if last.isBulk { return .newsletter }
        let name = last.from.email.lowercased().components(separatedBy: "@")[0]
        let signs = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "notif", "alert", "mailer", "automat", "newsletter"]
        return signs.contains { name.contains($0) } ? .notice : .person
    }

    @MainActor
    static func sections(_ threads: [MailThread], organizer: Organizer, isSmart: Bool, me: String) -> [ThreadSection] {
        let now = Date()
        let awake = organizer.snoozed.filter { $0.until <= now }.map { $0.thread }
        let asleep = organizer.snoozed.filter { $0.until > now }.sorted { $0.until < $1.until }.map { $0.thread }
        var used = Set((awake + asleep).map { $0.id })
        var result: [ThreadSection] = []

        func add(_ title: String, _ symbol: String, _ items: [MailThread], isBundle: Bool = false) {
            if items.isEmpty { return }
            used.formUnion(items.map { $0.id })
            result.append(ThreadSection(id: title, threads: items, symbol: symbol, isBundle: isBundle))
        }

        if !awake.isEmpty { add("Promemoria", "clock.badge.exclamationmark.fill", awake) }
        add("Fissate", "pin.fill", organizer.pinned.filter { !used.contains($0.id) })
        if isSmart {
            let unread = threads.filter { !used.contains($0.id) && !$0.isRead }
            let priority = unread.filter { organizer.isPriority($0, me: me) }
            let others = unread.filter { !organizer.isPriority($0, me: me) }
            add("Prioritarie", "star.circle.fill", priority)
            add("Persone", "person.2.fill", others.filter { kind(of: $0) == .person })
            add("Notifiche", "bell.fill", others.filter { kind(of: $0) == .notice }, isBundle: true)
            add("Newsletter", "newspaper.fill", others.filter { kind(of: $0) == .newsletter }, isBundle: true)
        }
        let rest = ThreadSection.byDay(threads.filter { !used.contains($0.id) })
        for (index, section) in rest.enumerated() {
            var copy = section
            if isSmart, index == 0 { copy.symbol = "checkmark.circle" }
            copy.title = isSmart ? "Già lette · " + section.id : section.id
            result.append(copy)
        }
        if !asleep.isEmpty {
            result.append(ThreadSection(
                id: "Posticipate", threads: asleep, symbol: "clock.fill", isBundle: true, isAsleep: true
            ))
        }
        return result
    }
}

/// Il titolo di un gruppo, con i pulsanti per aprirlo e archiviarlo.
struct SectionHeader: View {
    let section: ThreadSection
    let isOpen: Bool
    let toggle: () -> Void
    let archive: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let symbol = section.symbol {
                Image(systemName: symbol).foregroundStyle(.tint)
            }
            Text(section.title ?? section.id)
            if section.isBundle {
                Text("\(section.threads.count)").foregroundStyle(Color.secondary)
            }
            Spacer()
            if section.isBundle {
                if !section.isAsleep {
                    Button("Fatto", action: archive)
                        .accessibilityLabel("Archivia tutte: \(section.id)")
                }
                if section.isAsleep || section.threads.count > ThreadSection.bundlePreview {
                    Button(isOpen ? "Chiudi" : "Mostra", action: toggle)
                }
            }
        }
        .font(.system(.subheadline, design: .rounded, weight: .bold))
        .buttonStyle(.borderless)
        .textCase(nil)
    }
}

/// La scelta di quando far tornare un'email.
struct SnoozeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var custom = Date().addingTimeInterval(3 * 3600)

    var title = "Posticipa"
    var customAction = "Posticipa a quest'ora"
    let choose: (Date) -> Void

    private struct Option: Identifiable {
        var title: String
        var symbol: String
        var date: Date
        var id: String { title }
    }

    private var options: [Option] {
        let calendar = Calendar.current
        let now = Date()
        func at(_ hour: Int, _ base: Date) -> Date {
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        let monday = calendar.nextDate(
            after: now, matching: DateComponents(hour: 8, weekday: 2), matchingPolicy: .nextTime
        ) ?? tomorrow
        var result = [
            Option(title: "Tra un'ora", symbol: "clock", date: now.addingTimeInterval(3600)),
        ]
        if at(19, now) > now { result.append(Option(title: "Stasera", symbol: "moon.stars", date: at(19, now))) }
        result.append(Option(title: "Domani mattina", symbol: "sunrise", date: at(8, tomorrow)))
        result.append(Option(title: "Lunedì", symbol: "briefcase", date: monday))
        return result
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(options) { option in
                        Button {
                            pick(option.date)
                        } label: {
                            HStack {
                                Label(option.title, systemImage: option.symbol)
                                Spacer()
                                Text(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                    }
                }
                Section("Scegli tu") {
                    DatePicker("Quando", selection: $custom, in: Date()...)
                    Button(customAction) { pick(custom) }
                }
            }
            .auraBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pick(_ date: Date) {
        choose(max(date, Date().addingTimeInterval(60)))
        dismiss()
    }
}
