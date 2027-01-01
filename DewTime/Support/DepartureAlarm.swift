import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI

/// 出発時刻に必ず鳴らすアラーム（iOS 26以降）。マナーモードや集中モードでも鳴る。
/// 使えない・許可がないときは、呼び出し側が通知で知らせる。
enum DepartureAlarm {
    private static let id = UUID(uuidString: "6D1B6C1E-7E0B-4B62-9C56-0DE771ED0A11")!

    enum Permission {
        case unsupported, notDetermined, denied, authorized
    }

    static var permission: Permission {
        guard #available(iOS 26.0, *) else { return .unsupported }
        switch AlarmManager.shared.authorizationState {
        case .authorized: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    /// 画面を操作しているときだけ呼ぶ。許可の画面が出ることがある。
    @discardableResult
    static func requestPermission() async -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        return (try? await AlarmManager.shared.requestAuthorization()) == .authorized
    }

    /// 予約できたら true。
    static func schedule(at date: Date) async -> Bool {
        cancel()
        guard #available(iOS 26.0, *),
              AppPreferences.departureAlarmEnabled,
              permission == .authorized,
              date > .now else { return false }

        let attributes = AlarmAttributes<DepartureAlarmMetadata>(
            presentation: AlarmPresentation(alert: alert),
            metadata: DepartureAlarmMetadata(),
            tintColor: Color.dewBlue
        )
        do {
            _ = try await AlarmManager.shared.schedule(
                id: id,
                configuration: .alarm(schedule: .fixed(date), attributes: attributes)
            )
            return true
        } catch {
            print("[DewTime] 出発アラームの予約に失敗しました: \(error)")
            return false
        }
    }

    /// 予約中なら取り消し、鳴っていれば止める。
    static func cancel() {
        guard #available(iOS 26.0, *) else { return }
        try? AlarmManager.shared.stop(id: id)
        try? AlarmManager.shared.cancel(id: id)
    }

    @available(iOS 26.0, *)
    private static var alert: AlarmPresentation.Alert {
        let title = LocalizedStringResource(stringLiteral: L10n.PushNotification.departureTitle)
        if #available(iOS 26.1, *) {
            return AlarmPresentation.Alert(title: title)
        }
        return AlarmPresentation.Alert(
            title: title,
            stopButton: AlarmButton(
                text: LocalizedStringResource(stringLiteral: L10n.Common.ok),
                textColor: .white,
                systemImageName: "stop.fill"
            )
        )
    }
}

@available(iOS 26.0, *)
nonisolated struct DepartureAlarmMetadata: AlarmMetadata {}
