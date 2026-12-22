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
    private static let lastKey = "lastSeenUID"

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
        if newest > UserDefaults.standard.integer(forKey: key) {
            UserDefaults.standard.set(newest, forKey: key)
        }
    }

    static func reset(_ account: String) {
        UserDefaults.standard.removeObject(forKey: lastKey + "." + account)
    }

    /// Avvisa per i messaggi arrivati dopo l'ultimo già visto. Dice se ce n'erano.
    static func announce(_ headers: [MailHeader], account: String) async -> Bool {
        let last = UserDefaults.standard.integer(forKey: lastKey + "." + account)
        remember(headers, account: account)
        if last == 0 { return false }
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

    /// Il controllo in background, quando iOS lo concede.
    static func check() async {
        schedule()
        guard isEnabled else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        for saved in Keychain.load() {
            let client = IMAPClient(saved)
            let result = try? await client.headers(in: .inbox, limit: 20)
            await client.disconnect()
            if let headers = result?.headers {
                _ = await announce(headers, account: saved.email)
            }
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
