import Foundation
import UserNotifications

/// Data wygaśnięcia podpisu aplikacji zainstalowanej przez Sideloadly (embedded.mobileprovision).
enum Expiry {
    static var date: Date? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return nil }
        let plist = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let obj = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String: Any] else { return nil }
        return obj["ExpirationDate"] as? Date
    }

    static func daysLeft() -> Int? {
        guard let d = date else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: d).day
    }

    /// Powiadomienie na dobę przed wygaśnięciem podpisu.
    static func scheduleReminder(completion: @escaping (Bool) -> Void) {
        guard let d = date else { completion(false); return }
        let c = UNUserNotificationCenter.current()
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { completion(false); return }
            c.removePendingNotificationRequests(withIdentifiers: ["expiry"])
            let fire = d.addingTimeInterval(-24 * 3600)
            guard fire > Date() else { completion(false); return }
            let content = UNMutableNotificationContent()
            content.title = "Muzyka"
            content.body = "Podpis aplikacji wygasa jutro. Odnów go w Sideloadly."
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            c.add(UNNotificationRequest(identifier: "expiry", content: content, trigger: trigger)) { _ in
                completion(true)
            }
        }
    }
}
