import Foundation
@preconcurrency import UserNotifications

/// Какие уведомления человек хочет получать. Настройка своя у каждого телефона.
enum NotificationSetting: String, CaseIterable, Identifiable {
    case messages = "notify.messages"
    case wishes = "notify.wishes"
    case events = "notify.events"
    case dates = "notify.dates"

    var id: Self { self }

    var title: String {
        switch self {
        case .messages: "Новые сообщения"
        case .wishes: "Новые желания"
        case .events: "Изменения в датах"
        case .dates: "Годовщины и важные даты"
        }
    }

    var isOn: Bool {
        UserDefaults.standard.object(forKey: rawValue) as? Bool ?? true
    }

    /// За сколько дней напоминать о дате заранее. 0 — только в сам день.
    static let daysBeforeKey = "notify.daysBefore"
    static var daysBefore: Int {
        UserDefaults.standard.object(forKey: daysBeforeKey) as? Int ?? 3
    }
}

/// Уведомления на телефоне: о датах по расписанию, о сообщениях и желаниях — когда они приходят.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Человек нажал на уведомление: какой раздел открыть.
    var onOpen: (String) -> Void = { _ in }

    private let center = UNUserNotificationCenter.current()
    private static let datePrefix = "date-"

    override init() {
        super.init()
        center.delegate = self
    }

    /// Спрашивает разрешение, если ещё не спрашивали.
    @discardableResult
    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func isAllowed() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    /// Показывает уведомление сейчас.
    func post(_ setting: NotificationSetting, id: String, title: String, body: String, tab: String) {
        guard setting.isOn else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["tab": tab]
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func setBadge(_ count: Int) {
        center.setBadgeCount(count)
    }

    /// Пересобирает напоминания о датах: в сам день и за несколько дней до него.
    /// Ежегодные события повторяются сами, даже если приложение долго не открывали.
    func schedule(_ occurrences: [Occurrence], calendar: Calendar = .current) async {
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(Self.datePrefix) }
        center.removePendingNotificationRequests(withIdentifiers: old)
        guard NotificationSetting.dates.isOn else { return }

        let daysBefore = NotificationSetting.daysBefore
        // Система хранит не больше 64 напоминаний на приложение.
        for occurrence in occurrences.prefix(28) {
            let event = occurrence.event
            add(event, on: occurrence.day, title: "Сегодня: \(event.title)", suffix: "day", calendar: calendar)
            if daysBefore > 0, occurrence.daysLeft >= daysBefore || event.repeatsYearly {
                add(
                    event, on: occurrence.day.adding(days: -daysBefore, calendar: calendar),
                    title: "Через \(Plural.days(daysBefore)): \(event.title)", suffix: "before", calendar: calendar
                )
            }
        }
    }

    private func add(_ event: CoupleEvent, on day: Day, title: String, suffix: String, calendar: Calendar) {
        var components = DateComponents(month: day.month, day: day.day, hour: 10)
        if !event.repeatsYearly {
            components.year = day.year
            guard let date = calendar.date(from: components), date > .now else { return }
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = event.note.isEmpty ? event.kind.title : event.note
        content.sound = .default
        content.userInfo = ["tab": "dates"]
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: event.repeatsYearly)
        center.add(UNNotificationRequest(identifier: "\(Self.datePrefix)\(event.id)-\(suffix)", content: content, trigger: trigger))
    }

    // Приложение открыто: уведомление всё равно показывается баннером.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        guard let tab = response.notification.request.content.userInfo["tab"] as? String else { return }
        await MainActor.run { onOpen(tab) }
    }
}
