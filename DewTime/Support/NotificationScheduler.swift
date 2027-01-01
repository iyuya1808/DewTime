import UserNotifications
import CoreHaptics
import UIKit

enum NotificationScheduler {
    private static let center = UNUserNotificationCenter.current()
    private static let departureId = "dew.departure"
    private static let reminderPrefix = "dew.reminder."
    private static let morningPrefix = "dew.morning."

    /// アラームの予約と取り消しを順番に行う。
    private static var alarmTask: Task<Void, Never>?
    private static var generation = 0

    /// 通知の削除はシステムの返事を待つため、混んでいると起動を止めてしまう。メインの外で、頼まれた順に行う。
    private static let queue = DispatchQueue(label: "dew.notifications", qos: .userInitiated)

    private static func perform(_ operation: @escaping @Sendable (UNUserNotificationCenter) -> Void) {
        queue.async { operation(.current()) }
    }

    struct Reminder: Equatable {
        let minutes: Int
        let date: Date
    }

    static func requestPermission() {
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// これから送る残り時間の通知。もう過ぎた分は含めない。
    static func upcomingReminders(departureAt date: Date, minutes: [Int], now: Date = .now) -> [Reminder] {
        minutes
            .map { Reminder(minutes: $0, date: date.addingTimeInterval(TimeInterval(-$0 * 60))) }
            .filter { $0.date.timeIntervalSince(now) > 1 }
    }

    /// 出発までの通知と、出発時刻のアラーム（使えなければ通知）を予約する。
    static func schedule(departureAt date: Date) {
        cancelAll()

        if AppPreferences.notificationsEnabled {
            add(
                id: departureId,
                title: L10n.PushNotification.departureTitle,
                body: L10n.PushNotification.departureBody,
                at: date
            )
            if AppPreferences.departureReminderEnabled {
                for reminder in upcomingReminders(departureAt: date, minutes: AppPreferences.reminderMinutes) {
                    add(
                        id: reminderPrefix + String(reminder.minutes),
                        title: L10n.PushNotification.reminderTitle(reminder.minutes),
                        body: L10n.PushNotification.reminderBody(reminder.minutes),
                        at: reminder.date
                    )
                }
            }
        }

        // 先に通知を入れておき、アラームを予約できたときだけ通知を外す。失敗しても無音にならない。
        let current = generation
        enqueueAlarm {
            guard current == generation else { return }
            let scheduled = await DepartureAlarm.schedule(at: date)
            guard current == generation else { return DepartureAlarm.cancel() }
            if scheduled {
                let id = departureId
                perform { $0.removePendingNotificationRequests(withIdentifiers: [id]) }
            }
        }
    }

    /// 動いているタイマーの予約を消す。朝のお知らせには触らない。
    static func cancelAll() {
        generation += 1
        let ids = [departureId, "dew.reminder5"] + AppPreferences.reminderMinuteOptions.map { reminderPrefix + String($0) }
        perform {
            $0.removePendingNotificationRequests(withIdentifiers: ids)
            // 「あと5分」などが、出発や延長のあとも通知センターに残らないようにする。
            $0.removeDeliveredNotifications(withIdentifiers: ids)
        }
        enqueueAlarm { DepartureAlarm.cancel() }
    }

    static func waitForPendingUpdates() async {
        await alarmTask?.value
        await withCheckedContinuation { done in queue.async { done.resume() } }
        // 通知の予約が登録されるまで待つ。
        _ = await center.pendingNotificationRequests()
    }

    private static func enqueueAlarm(_ operation: @escaping @MainActor () async -> Void) {
        let previous = alarmTask
        alarmTask = Task {
            await previous?.value
            await operation()
        }
    }

    // MARK: - 朝のお知らせ

    /// 支度を始める時刻の通知を、今の設定で組み直す。
    static func rescheduleMorningReminders() {
        let ids = (1...7).map { morningPrefix + String($0) }
        perform { $0.removePendingNotificationRequests(withIdentifiers: ids) }
        guard AppPreferences.notificationsEnabled,
              AppPreferences.morningReminderEnabled,
              let usual = UsualDeparture.current else { return }

        let lead = AppPreferences.morningLeadMinutes
        for weekday in AppPreferences.morningWeekdays {
            let content = UNMutableNotificationContent()
            content.title = L10n.PushNotification.morningTitle
            content.body = L10n.PushNotification.morningBody(time: L10n.clockTime(usual), minutes: lead)
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.userInfo = [NotificationRouter.startUsualKey: true]
            let trigger = UNCalendarNotificationTrigger(
                dateMatching: usual.morningTrigger(departureWeekday: weekday, leadMinutes: lead),
                repeats: true
            )
            let request = UNNotificationRequest(identifier: morningPrefix + String(weekday), content: content, trigger: trigger)
            perform { $0.add(request) }
        }
    }

    private static func content(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return content
    }

    private static func add(id: String, title: String, body: String, at date: Date) {
        guard date > .now else { return }
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let request = UNNotificationRequest(
            identifier: id,
            content: content(title: title, body: body),
            trigger: trigger
        )
        perform { $0.add(request) }
    }
}

/// アプリを開いている間も通知を出し、朝のお知らせを押したらタイマーを始める。
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    nonisolated static let startUsualKey = "dew.startUsual"

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    // async 版は完了の返事がメイン以外から返り、UIKit が例外で落ちる。必ずメインで返す。
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let startsUsual = response.notification.request.content.userInfo[Self.startUsualKey] as? Bool == true
        Self.handleTap(startsUsual: startsUsual, completion: completionHandler)
    }

    nonisolated static func handleTap(startsUsual: Bool, completion: @escaping @Sendable () -> Void) {
        Task { @MainActor in
            if startsUsual { QuickTimerDeepLinkRouter.shared.requestUsualStart() }
            completion()
        }
    }
}

@MainActor
enum ScheduleHaptics {
    private static var engine: CHHapticEngine?

    static func prepare() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let newEngine = try CHHapticEngine()
            newEngine.stoppedHandler = { _ in
                Task { @MainActor in engine = nil }
            }
            newEngine.resetHandler = {
                Task { @MainActor in try? engine?.start() }
            }
            try newEngine.start()
            engine = newEngine
        } catch {
            engine = nil
        }
    }

    static func playPhaseKnock() {
        play(events: [
            transient(intensity: 0.38, sharpness: 0.18, at: 0),
            transient(intensity: 0.50, sharpness: 0.26, at: 0.13),
            transient(intensity: 0.34, sharpness: 0.16, at: 0.31)
        ], fallback: .medium)
    }

    static func playOverdueWarning() {
        var events: [CHHapticEvent] = []
        for index in 0..<8 {
            events.append(transient(intensity: 0.58, sharpness: 0.88, at: Double(index) * 0.045))
        }
        play(events: events, fallback: .heavy)
    }

    private static func play(events: [CHHapticEvent], fallback: UIImpactFeedbackGenerator.FeedbackStyle) {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            UIImpactFeedbackGenerator(style: fallback).impactOccurred()
            return
        }

        if engine == nil { prepare() }
        do {
            guard let engine else { return }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            UIImpactFeedbackGenerator(style: fallback).impactOccurred()
        }
    }

    private static func transient(intensity: Float, sharpness: Float, at time: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: time
        )
    }
}
