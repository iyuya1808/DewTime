import Foundation
import Testing
@testable import DewTime

/// 1.2.0 の出発タイマー（延長・遅刻の餌・通知・いつもの時刻）。
/// UserDefaults を共有するため、同じ直列の Suite に入れる。
extension DewTimeTests {
    private func makeStore(feed: Int = 0, departures: Int = 5) -> AppDataStore {
        let store = AppDataStore(enableCloudSync: false)
        store.profiles = [UserProfile(claimedAchievementRewardIds: Achievement.allCases.map(\.id))]
        store.aquariums = [Aquarium(totalDepartures: departures, bonusFeedStock: feed)]
        return store
    }

    private var tokyo: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        tokyo.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    /// 保存済みのタイマーを復元して、時刻を待たずに延長後・遅刻の状態を作る。
    private func restoredTimer(startedAgo: TimeInterval, deadlineIn: TimeInterval, targetIn: TimeInterval) -> TimerViewModel {
        let ud = UserDefaults.standard
        ud.set(Date.now.addingTimeInterval(-startedAgo), forKey: "dew.timer.startedAt")
        ud.set(Date.now.addingTimeInterval(deadlineIn), forKey: "dew.timer.rewardDeadline")
        ud.set(Date.now.addingTimeInterval(targetIn), forKey: "dew.timer.targetDepartureTime")
        return TimerViewModel()
    }

    // MARK: - 延長

    @Test func extendKeepsRewardDeadlineAndMatchesEveryDisplay() async throws {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = TimerViewModel()
        vm.start(minutes: 10)
        let deadline = vm.rewardDeadline
        vm.extend()

        #expect(vm.isExtended)
        #expect(vm.rewardDeadline == deadline)
        #expect(abs(vm.targetDepartureTime.timeIntervalSince(deadline) - 300) < 1)
        #expect(vm.remainingSeconds > 890)

        let attributes = try #require(vm.liveActivityAttributes())
        let state = vm.liveActivityContentState(store: makeStore())
        #expect(attributes.targetDepartureTime == deadline)
        #expect(state.extendedDepartureTime == vm.targetDepartureTime)
        #expect(attributes.applying(state).targetDepartureTime == vm.targetDepartureTime)
        vm.reset()
    }

    @Test func departingAfterDeadlineIsLateEvenWhenExtended() async throws {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let store = makeStore()
        let vm = restoredTimer(startedAgo: 600, deadlineIn: -120, targetIn: 180)
        #expect(vm.isRunning)
        #expect(!vm.isOverdue)
        #expect(!vm.isOnTimeForReward)

        await vm.depart(store: store)

        #expect(!vm.finalEarnedDrop)
        #expect(vm.finalBonusFeedAwarded)
        #expect((120...122).contains(vm.finalDelaySeconds))
        #expect(store.aquarium().totalDepartures == 5)
        #expect(store.aquarium().bonusFeedStock == 1)
        vm.reset()
    }

    @Test func extendStopsAtTwoHours() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = TimerViewModel()
        vm.start(minutes: 118)
        #expect(!vm.canExtend(minutes: 5))
        let target = vm.targetDepartureTime
        vm.extend()
        #expect(vm.targetDepartureTime == target)
        vm.reset()
    }

    @Test func extendingAnOverdueTimerCountsFromNow() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = restoredTimer(startedAgo: 1200, deadlineIn: -600, targetIn: -600)
        vm.extend()
        #expect((298...300).contains(vm.remainingSeconds))
        vm.reset()
    }

    @Test func extendedTimerSurvivesRelaunch() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = TimerViewModel()
        vm.start(minutes: 20)
        vm.extend()
        let restored = TimerViewModel()
        #expect(restored.isRunning)
        #expect(restored.isExtended)
        #expect(abs(restored.rewardDeadline.timeIntervalSince(vm.rewardDeadline)) < 0.01)
        #expect(abs(restored.targetDepartureTime.timeIntervalSince(vm.targetDepartureTime)) < 0.01)
        vm.reset()
        restored.reset()
    }

    /// 1.1 で始めたタイマーには rewardDeadline が無い。
    @Test func timerFromOlderVersionUsesTargetAsDeadline() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let target = Date.now.addingTimeInterval(600)
        UserDefaults.standard.set(Date.now.addingTimeInterval(-60), forKey: "dew.timer.startedAt")
        UserDefaults.standard.set(target, forKey: "dew.timer.targetDepartureTime")
        let vm = TimerViewModel()
        #expect(!vm.isExtended)
        #expect(vm.isOnTimeForReward)
        vm.reset()
    }

    @Test func forgottenTimerIsClearedOnlyAfterTwoHours() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let recent = restoredTimer(startedAgo: 7200, deadlineIn: -3600, targetIn: -3600)
        recent.resetIfAbandoned()
        #expect(recent.isRunning)
        recent.reset()

        let old = restoredTimer(startedAgo: 90000, deadlineIn: -86400, targetIn: -86400)
        old.resetIfAbandoned()
        #expect(!old.isRunning)
    }

    // MARK: - 始め方

    @Test(arguments: [1, 10, 20, 30, 120])
    func startAcceptsSupportedMinutes(_ minutes: Int) {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = TimerViewModel()
        vm.start(minutes: minutes)
        #expect(vm.isRunning)
        #expect(abs(vm.waterLevel - min(1, Double(minutes) / 30)) < 0.02)
        vm.reset()
    }

    @Test(arguments: [-5, 0, 121, 600])
    func startIgnoresUnsupportedMinutes(_ minutes: Int) {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let vm = TimerViewModel()
        vm.start(minutes: minutes)
        #expect(!vm.isRunning)
    }

    @Test func deepLinkAcceptsEveryWidgetButton() throws {
        for minutes in [1, 10, 20, 45, 120] {
            let router = QuickTimerDeepLinkRouter()
            router.handle(try #require(URL(string: "dewtime://start-timer?minutes=\(minutes)")))
            #expect(router.pendingRequest?.target == .minutes(minutes))
        }
        for value in ["0", "121", "-1", "abc", ""] {
            let router = QuickTimerDeepLinkRouter()
            router.handle(try #require(URL(string: "dewtime://start-timer?minutes=\(value)")))
            #expect(router.pendingRequest == nil)
        }
        let router = QuickTimerDeepLinkRouter()
        router.handle(try #require(URL(string: "dewtime://start-usual")))
        #expect(router.pendingRequest?.target == .usual)
    }

    // MARK: - 遅刻の餌

    /// メイン以外で完了を返すと、通知を押した直後にアプリが落ちる。
    @Test func notificationTapCompletesOnMainThread() async {
        let onMain = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                NotificationRouter.handleTap(startsUsual: false) {
                    continuation.resume(returning: Thread.isMainThread)
                }
            }
        }
        #expect(onMain)
    }

    @Test func lateFeedIsOncePerDayAndUndoReturnsIt() async {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let store = makeStore()
        #expect(store.lateFeedAvailable())
        await store.recordDeparture(earnedDrop: false)
        #expect(store.aquarium().bonusFeedStock == 1)
        #expect(!store.lateFeedAvailable())
        #expect(store.lateFeedAvailable(on: .now.addingTimeInterval(86400)))

        await store.recordDeparture(earnedDrop: false)
        #expect(store.aquarium().bonusFeedStock == 1)

        // 餌の無い2回目、餌のある1回目の順に取り消す。
        await store.undoLastDeparture()
        #expect(store.aquarium().bonusFeedStock == 1)
        await store.undoLastDeparture()
        #expect(store.aquarium().bonusFeedStock == 0)
        #expect(store.aquarium().totalDepartures == 5)
        #expect(store.lateFeedAvailable())
    }

    @Test func onTimeDepartureStillEarnsFeedAfterLateFeed() async {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let store = makeStore()
        await store.recordDeparture(earnedDrop: false)
        await store.recordDeparture(earnedDrop: true)
        #expect(store.aquarium().bonusFeedStock == 2)
        #expect(store.aquarium().totalDepartures == 6)
        #expect(store.onTimeDepartureCount == 1)
    }

    @Test func undoRemovesNewestRecordRegardlessOfOrder() async {
        resetLocalTestState()
        defer { resetLocalTestState() }

        let store = makeStore(feed: 2, departures: 7)
        // 同期後は新しい順に並ぶ。
        store.careRecords = [0, -86400].map { offset in
            FishCareRecord(
                speciesId: FishCareRecord.departureLogMarker,
                recordedAt: .now.addingTimeInterval(offset),
                departuresAfter: 7,
                earnedDrop: true,
                growthStage: .egg,
                completedGrowth: true
            )
        }
        await store.undoLastDeparture()
        #expect(store.careRecords.count == 1)
        #expect((store.careRecords.first?.recordedAt ?? .now) < .now.addingTimeInterval(-80000))
    }

    @Test func resultComparesWithPreviousDelay() {
        #expect(DepartureResultView.comparison(delaySeconds: 180, previous: nil) == nil)
        #expect(DepartureResultView.comparison(delaySeconds: 0, previous: 300) == nil)
        #expect(DepartureResultView.comparison(delaySeconds: 180, previous: 0) == L10n.Timer.lastWasOnTime)
        #expect(DepartureResultView.comparison(delaySeconds: 180, previous: 480) == L10n.Timer.betterThanLast(5))
        #expect(DepartureResultView.comparison(delaySeconds: 480, previous: 180) == L10n.Timer.worseThanLast(5))
        #expect(DepartureResultView.comparison(delaySeconds: 190, previous: 180) == L10n.Timer.sameAsLast)
        #expect(DepartureResultView.delayMinutes(20) == 1)
        #expect(DepartureResultView.delayMinutes(253) == 4)
    }

    // MARK: - 残り時間の通知

    @Test func remindersSkipPastTimes() {
        let now = date(4, 7, 55)
        let reminders = NotificationScheduler.upcomingReminders(departureAt: date(4, 8, 0), minutes: [30, 10, 5, 3, 1], now: now)
        #expect(reminders.map(\.minutes) == [3, 1])
        #expect(reminders.first?.date == date(4, 7, 57))
    }

    @Test func reminderMinutesInheritOldReminderSetting() {
        resetLocalTestState()
        defer { resetLocalTestState() }

        #expect(AppPreferences.reminderMinutes == [10, 5, 3, 1])
        UserDefaults.standard.set(15, forKey: "dew.preferences.departureReminderMinutes")
        #expect(AppPreferences.reminderMinutes == [15, 10, 5, 3, 1])
        AppPreferences.reminderMinutes = [1, 30]
        #expect(AppPreferences.reminderMinutes == [30, 1])
        AppPreferences.reminderMinutes = []
        #expect(AppPreferences.reminderMinutes.isEmpty)
    }

    // MARK: - いつもの時刻

    @Test func usualDepartureHandlesMidnightAndRange() throws {
        let morning = try #require(UsualDeparture(minutesFromMidnight: 8 * 60 + 10))
        #expect(morning.startableDate(now: date(4, 7, 30), calendar: tokyo) == date(4, 8, 10))
        #expect(morning.startableDate(now: date(4, 6, 10), calendar: tokyo) == date(4, 8, 10))
        #expect(morning.startableDate(now: date(4, 6, 9), calendar: tokyo) == nil)
        #expect(morning.startableDate(now: date(4, 8, 11), calendar: tokyo) == nil)

        let night = try #require(UsualDeparture(minutesFromMidnight: 20))
        #expect(night.startableDate(now: date(4, 23, 30), calendar: tokyo) == date(5, 0, 20))

        #expect(UsualDeparture(minutesFromMidnight: 1440) == nil)
        #expect(UsualDeparture(minutesFromMidnight: -1) == nil)
    }

    @Test func morningReminderMovesToPreviousDayAcrossMidnight() throws {
        let morning = try #require(UsualDeparture(minutesFromMidnight: 8 * 60))
        #expect(morning.morningTrigger(departureWeekday: 2, leadMinutes: 45) == DateComponents(hour: 7, minute: 15, weekday: 2))
        let night = try #require(UsualDeparture(minutesFromMidnight: 20))
        #expect(night.morningTrigger(departureWeekday: 1, leadMinutes: 45) == DateComponents(hour: 23, minute: 35, weekday: 7))
    }

    // MARK: - 旧バージョンの保存値

    @Test func olderWidgetAndLiveActivityStatesStillDecode() throws {
        let widget = Data("""
        {"scheduleName":"DewTime","startedAt":0,"targetDepartureTime":600,"fishEmoji":"","selectedSpeciesName":"","segments":[]}
        """.utf8)
        let state = try JSONDecoder().decode(SharedTimerWidgetState.self, from: widget)
        #expect(state.rewardDeadline == nil)
        #expect(state.waterLevel(at: Date(timeIntervalSinceReferenceDate: 300)) == 0.5)

        let activity = Data("""
        {"currentTaskName":"","aquariumTier":0,"aquariumTierName":"","aquariumDepartures":0,"bonusFeedStock":0,"waterLevel":1,"status":"running","phaseIndex":-1,"lastUpdatedAt":0}
        """.utf8)
        let content = try JSONDecoder().decode(DewTimerActivityAttributes.ContentState.self, from: activity)
        #expect(content.extendedDepartureTime == nil)
    }
}
