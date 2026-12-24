import BackgroundTasks
import Foundation
import UserNotifications

/// Senza questo, iOS nasconde gli avvisi quando l'app è aperta.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, Sendable {
    static let shared = NotificationPresenter()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

/// Avvisi locali: li crea l'app stessa quando trova posta nuova. Non servono server né push.
enum Notifier {
    static let taskID = "app.lettera.refresh"
    static let enabledKey = "notifyNewMail"
    static let lastCheckKey = "lastBackgroundCheck"
    /// Quanti account non hanno risposto all'ultimo controllo.
    static let failuresKey = "lastCheckFailures"
    private static let lastKey = "lastSeenUID"
    /// iOS concede circa 30 secondi: ci si ferma prima, così il controllo finisce sempre bene.
    private static let maximumSeconds: UInt64 = 22

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func schedule() {
        guard isEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    /// Ricorda fin dove è arrivata la posta già mostrata.
    static func remember(_ headers: [MailHeader], account: String) {
        let key = lastKey + "." + account
        let newest = Int(headers.map { $0.uid }.max() ?? 0)
        // Anche una casella vuota si ricorda, altrimenti la prima email che arriva non avvisa.
        if UserDefaults.standard.object(forKey: key) == nil || newest > UserDefaults.standard.integer(forKey: key) {
            UserDefaults.standard.set(newest, forKey: key)
        }
    }

    static func reset(_ account: String) {
        UserDefaults.standard.removeObject(forKey: lastKey + "." + account)
    }

    /// Avvisa per i messaggi arrivati dopo l'ultimo già visto. Dice se ce n'erano.
    static func announce(_ headers: [MailHeader], account: String) async -> Bool {
        guard let last = UserDefaults.standard.object(forKey: lastKey + "." + account) as? Int else {
            remember(headers, account: account)
            return false
        }
        let fresh = headers.filter { Int($0.uid) > last }
        if isEnabled {
            for header in fresh where !header.isRead {
                await post(
                    id: account + "/" + header.id,
                    title: header.from.display,
                    body: header.subject.isEmpty ? "(senza oggetto)" : header.subject
                )
            }
        }
        // Dopo gli avvisi: se iOS ferma l'app prima, al prossimo controllo si riprova.
        remember(headers, account: account)
        return !fresh.isEmpty
    }

    static func remind(id: String, title: String, body: String, at date: Date) async {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        await post(id: "snooze-" + id, title: "Promemoria · " + title, body: body, trigger: trigger)
    }

    static func cancelReminder(id: String) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["snooze-" + id])
    }

    /// Un avviso di prova dopo cinque secondi, per avere il tempo di uscire dall'app.
    static func test() async {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        await post(id: "test", title: "Clavis", body: "Gli avvisi funzionano.", trigger: trigger)
    }

    /// Il controllo in background, quando iOS lo concede o quando lo chiede Comandi Rapidi.
    /// Gli account si controllano insieme: uno che non risponde non ferma gli altri.
    static func check(minimumGap: TimeInterval = 0) async {
        schedule()
        guard isEnabled else { return }
        let store = UserDefaults.standard
        let now = Date().timeIntervalSince1970
        let elapsed = now - store.double(forKey: lastCheckKey)
        if elapsed >= 0, elapsed < minimumGap { return }
        store.set(now, forKey: lastCheckKey)

        let saved = Keychain.load()
        if saved.isEmpty { return }
        let clients = saved.map { IMAPClient($0) }
        let (answers, sender) = AsyncStream<Bool>.makeStream()
        let work = zip(saved, clients).map { account, client in
            Task {
                let result = try? await client.headers(in: .inbox, limit: 20)
                if let headers = result?.headers, !Task.isCancelled {
                    _ = await announce(headers, account: account.email)
                }
                sender.yield(result != nil)
                await client.disconnect()
            }
        }
        let limit = Task {
            try? await Task.sleep(nanoseconds: maximumSeconds * 1_000_000_000)
            sender.finish()
        }
        var answered = 0
        var good = 0
        for await isGood in answers {
            answered += 1
            if isGood { good += 1 }
            if answered == saved.count { break }
        }
        limit.cancel()
        store.set(saved.count - good, forKey: failuresKey)
        if answered < saved.count {
            work.forEach { $0.cancel() }
            for client in clients { await client.disconnect() }
        }
    }

    private static func post(
        id: String, title: String, body: String, trigger: UNNotificationTrigger? = nil
    ) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
