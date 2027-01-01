import AppIntents
import Foundation

/// 目覚ましを止めたときの自動化などから、アプリを開かずにタイマーを始める。
/// LiveActivityIntent にすると、裏からでも Live Activity を始められる。
/// 確認の文（dialog）は閉じるまで画面に残り、毎朝の自動開始で邪魔になるため返さない。
struct StartUsualTimerIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("intent.start_usual.title", defaultValue: "いつもの時刻で始める")
    static let description = IntentDescription(
        LocalizedStringResource("intent.start_usual.description", defaultValue: "いつもの出る時刻までのタイマーを始めます。")
    )

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let usual = UsualDeparture.current else { throw TimerIntentError.usualNotSet }
        guard let date = usual.startableDate() else { throw TimerIntentError.tooFar }
        try await TimerIntentRunner.start(departingAt: date)
        return .result()
    }
}

struct StartTimerIntent: LiveActivityIntent {
    static let title = LocalizedStringResource("intent.start_minutes.title", defaultValue: "分数を決めて始める")
    static let description = IntentDescription(
        LocalizedStringResource("intent.start_minutes.description", defaultValue: "決めた分数のあとに出発するタイマーを始めます。")
    )

    @Parameter(
        title: LocalizedStringResource("intent.start_minutes.parameter", defaultValue: "分数"),
        default: 30,
        inclusiveRange: (1, 120)
    )
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("intent.start_minutes.summary \(\.$minutes)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let date = Date.now.addingTimeInterval(TimeInterval(minutes * 60))
        try await TimerIntentRunner.start(departingAt: date)
        return .result()
    }
}

struct DewTimeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartUsualTimerIntent(),
            phrases: [
                "Start my usual departure in \(.applicationName)",
                "Start \(.applicationName)"
            ],
            shortTitle: LocalizedStringResource("intent.start_usual.title", defaultValue: "いつもの時刻で始める"),
            systemImageName: "figure.walk.departure"
        )
        AppShortcut(
            intent: StartTimerIntent(),
            phrases: ["Start a departure timer in \(.applicationName)"],
            shortTitle: LocalizedStringResource("intent.start_minutes.title", defaultValue: "分数を決めて始める"),
            systemImageName: "timer"
        )
    }
}

enum TimerIntentError: Error, CustomLocalizedStringResourceConvertible {
    case usualNotSet, tooFar, alreadyRunning

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .usualNotSet: return LocalizedStringResource(stringLiteral: L10n.Intent.usualNotSet)
        case .tooFar: return LocalizedStringResource(stringLiteral: L10n.Intent.tooFar)
        case .alreadyRunning: return LocalizedStringResource(stringLiteral: L10n.Intent.alreadyRunning)
        }
    }
}

@MainActor
enum TimerIntentRunner {
    static func start(departingAt date: Date) async throws {
        let viewModel = TimerViewModel.shared
        viewModel.resetIfAbandoned()
        guard !viewModel.isRunning, !viewModel.departed else { throw TimerIntentError.alreadyRunning }
        await AppDataStore.shared.loadLocalCacheIfNeeded()
        viewModel.bindStore(AppDataStore.shared)
        viewModel.start(departingAt: date)
        await viewModel.waitForPendingUpdates()
    }
}
