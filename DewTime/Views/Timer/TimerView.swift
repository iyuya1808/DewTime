import SwiftUI
import StoreKit

struct TimerView: View {
    /// 明るい水の上でも白い文字が読める濃さ（コントラスト比 4.5 以上）。
    private static let textBacking = Color.black.opacity(0.4)

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(AppDataStore.self) private var store
    @Environment(QuickTimerDeepLinkRouter.self) private var deepLinkRouter
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview

    @State private var viewModel: TimerViewModel?
    @State private var showCancelConfirm = false
    @State private var showDepartureConfirm = false
    /// 確認画面を開いた時点の判定。出発を記録すると受け取り済みに変わり、閉じる途中で表示が変わってしまう。
    @State private var lateFeedOffered = false
    @State private var rewardBurst: DepartureRewardBurst?
    @State private var draftLevel: Double = 1.0
    @State private var didAttemptDepartureRecovery = false
    @State private var showUsualSettings = false
    @State private var showTimePicker = false
    @State private var showLateResult = false
    @State private var plan: IdlePlan?
    @State private var idleNow = Date.now
    @AppStorage(AppPreferences.Key.usualDepartureMinutes.rawValue) private var usualMinutes: Int?

    /// 待機中に選んでいる出る時刻。nil なら、いつもの時刻が2時間以内のときはそれを使う。
    private enum IdlePlan: Equatable {
        case swipe
        case usual
        case date(Date)
    }

    private struct DepartureRewardBurst: Identifiable {
        let id = UUID()
        let bonusFeedAwarded: Bool
    }

    private var draftMinutes: Int { max(5, Int((draftLevel * 30).rounded())) }

    private var usual: UsualDeparture? { usualMinutes.flatMap(UsualDeparture.init(minutesFromMidnight:)) }

    private var usualStartDate: Date? { usual?.startableDate(now: idleNow) }

    /// スタートで始まる出発時刻。スワイプで決めるときは nil。
    private var plannedDate: Date? {
        switch plan {
        case .swipe: return nil
        case .date(let date) where date > idleNow: return date
        case .usual, .date, nil: return usualStartDate
        }
    }

    private var isUsualSelected: Bool {
        guard let usualStartDate else { return plan == .usual }
        return plannedDate == usualStartDate
    }

    private var idleLevel: Double {
        plannedDate.map { TimerViewModel.initialLevel(forSeconds: $0.timeIntervalSince(idleNow)) } ?? draftLevel
    }

    private var idleMinutes: Int {
        plannedDate.map { max(1, Int(ceil($0.timeIntervalSince(idleNow) / 60))) } ?? draftMinutes
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()

            if let vm = viewModel {
                mainContent(vm: vm)
            }

            if let burst = rewardBurst {
                DepartureRewardBurstView(bonusFeedAwarded: burst.bonusFeedAwarded) {
                    rewardBurst = nil
                    if store.onTimeDepartureCount >= 3 {
                        ReviewRequestManager.shared.tryRequest(for: .departureResult) { requestReview() }
                    }
                }
                .transition(.opacity)
            }
        }
        // 高さが決まった画面なので、文字の拡大はここまでにする（時刻はもともと大きい）。
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onAppear {
            ensureViewModel()
            handlePendingQuickTimerRequest()
            recoverDepartedSessionIfNeeded()
        }
        .onChange(of: deepLinkRouter.pendingRequest) { _, _ in
            handlePendingQuickTimerRequest()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                idleNow = .now
                viewModel?.resume(store: store)
            } else {
                viewModel?.pause()
            }
        }
        .task {
            // 待機中の「あと◯分」を進める。
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if viewModel?.startedAt == nil { idleNow = .now }
            }
        }
        .sheet(isPresented: $showUsualSettings) {
            NavigationStack {
                UsualDepartureSettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.Common.done) { showUsualSettings = false }
                        }
                    }
            }
        }
        .sheet(isPresented: $showTimePicker) {
            DepartureTimePickerSheet(initial: plannedDate) { date in
                idleNow = .now
                plan = .date(date)
            }
        }
        .sheet(isPresented: $showLateResult, onDismiss: {
            if let vm = viewModel, vm.departed { vm.reset() }
        }) {
            if let vm = viewModel {
                DepartureResultView(
                    earnedDrop: false,
                    bonusFeedAwarded: vm.finalBonusFeedAwarded,
                    delaySeconds: vm.finalDelaySeconds,
                    previousDelaySeconds: vm.previousDelaySeconds,
                    onDismiss: { showLateResult = false },
                    onResume: {
                        Task { await vm.resumeDeparture(store: store) }
                        showLateResult = false
                    }
                )
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .presentationDetents([
                    .height(DepartureResultView.preferredDetentHeight(bonusFeedAwarded: vm.finalBonusFeedAwarded, hasDelay: true, isLargeText: typeSize > .large)),
                    .large
                ])
                .presentationDragIndicator(.hidden)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalizationManager.languageDidChangeNotification)) { _ in
            viewModel?.handleLanguageChange()
        }
        .alert(
            L10n.Common.saveError,
            isPresented: Binding(get: { viewModel?.saveError != nil }, set: { _ in viewModel?.clearError() })
        ) {
            Button(L10n.Common.ok, role: .cancel) {}
        } message: {
            Text(viewModel?.saveError ?? "")
        }
        .sheet(isPresented: $showCancelConfirm) {
            if let vm = viewModel {
                TimerCancelConfirmView(
                    waterLevel: vm.waterLevel,
                    onReset: {
                        vm.reset()
                        showCancelConfirm = false
                    },
                    onContinue: { showCancelConfirm = false }
                )
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.hidden)
            }
        }
        .sheet(isPresented: $showDepartureConfirm) {
            if let vm = viewModel {
                let aquarium = vm.aquariumSnapshot(from: store)
                let departuresAfter = vm.projectedAquariumDepartures(from: store)
                let tierAfter = Aquarium(totalDepartures: departuresAfter).sizeTier
                DepartureConfirmView(
                    isOnTime: vm.isOnTimeForReward,
                    tierWillGrow: tierAfter > aquarium.sizeTier,
                    bonusFeedWillAward: vm.isOnTimeForReward || lateFeedOffered,
                    onConfirm: {
                        showDepartureConfirm = false
                        depart(vm: vm)
                    },
                    onCancel: { showDepartureConfirm = false }
                )
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .presentationDetents([
                    .height(DepartureConfirmView.preferredDetentHeight(tierWillGrow: tierAfter > aquarium.sizeTier))
                ])
                .presentationDragIndicator(.hidden)
            }
        }
    }

    // MARK: - Main layout

    @ViewBuilder
    private func mainContent(vm: TimerViewModel) -> some View {
        let isIdle = vm.startedAt == nil && !vm.departed
        let displayLevel = isIdle ? idleLevel : vm.waterLevel
        // 横向きは高さが足りず、縦に積むとボタンが下のタブと重なる。
        let isShort = verticalSizeClass == .compact
        let controls = isShort ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 20))
        ZStack {
            WaterTankView(
                waterLevel: displayLevel,
                isOverdue: false,
                cornerRadius: 0,
                showBorder: false,
                startDate: vm.isRunning ? vm.startedAt : nil,
                targetDate: vm.isRunning ? vm.targetDepartureTime : nil,
                initialWaterLevel: vm.isRunning ? vm.initialWaterLevel : 1.0,
                isDraggable: isIdle,
                onLevelChanged: isIdle ? { newLevel in
                    plan = .swipe
                    draftLevel = newLevel
                } : nil
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: isShort ? 0 : 72)

                centerInfoDisplay(vm: vm, isIdle: isIdle)

                Spacer()

                if isIdle {
                    controls {
                        planControls
                            .padding(.horizontal, isShort ? 0 : 24)

                        SluiceGateStartButton {
                            if let plannedDate {
                                start(vm: vm, departingAt: plannedDate)
                            } else {
                                start(vm: vm, departingAt: .now.addingTimeInterval(TimeInterval(draftMinutes * 60)))
                            }
                        }
                    }
                    .padding(.bottom, isShort ? 8 : 24)
                    .transition(.opacity)
                } else if !vm.departed {
                    controls {
                        extendButton(vm: vm)
                            .padding(.leading, isShort ? 28 : 0)
                        departureBottomButton(vm: vm)
                    }
                    .padding(.bottom, isShort ? 8 : 24)
                    .transition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .animation(.easeInOut(duration: 0.3), value: isIdle)
        }
    }

    @ViewBuilder
    private func centerInfoDisplay(vm: TimerViewModel, isIdle: Bool = false) -> some View {
        ZStack {
            if isIdle {
                VStack(spacing: 0) {
                    if let plannedDate {
                        Text(L10n.Timer.leaveAt(time: L10n.clockTime(plannedDate)))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Self.textBacking, in: Capsule())
                    } else {
                        Image(systemName: "hand.draw.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(.white.opacity(0.7))
                        Text(L10n.Timer.swipeToSet)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.top, 4)
                    }

                    HStack(alignment: .bottom, spacing: 4) {
                        Text(verbatim: "\(idleMinutes)")
                            .font(.system(size: 88, weight: .ultraLight, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.95))
                            .contentTransition(.numericText())
                            .animation(.interactiveSpring(), value: idleMinutes)
                        Text(L10n.Timer.minutesUnit)
                            .font(.system(size: 28, weight: .light, design: .rounded))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.bottom, 24)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 18)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(idleAccessibilityLabel)
                .accessibilityHint(L10n.Timer.swipeToSet)
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? 5 : -5
                    plan = .swipe
                    draftLevel = Double(min(30, max(5, min(30, idleMinutes) + step))) / 30
                }
                .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    Image(systemName: vm.isOverdue ? "exclamationmark.triangle.fill" : "figure.walk")
                        .font(.system(size: 22))
                        .foregroundStyle(vm.isOverdue ? Color.orange.opacity(0.9) : Color.white.opacity(0.55))

                    Text(vm.countdownText)
                        .font(.system(size: 88, weight: .ultraLight, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(vm.isOverdue ? Color.orange : Color.white.opacity(1.0))
                        .contentTransition(vm.isOverdue ? .numericText() : .numericText(countsDown: true))
                        .animation(.linear(duration: 1.0), value: vm.countdownText)
                        .padding(.top, 8)
                        .padding(.bottom, 4)

                    let target = L10n.clockTime(vm.targetDepartureTime)
                    VStack(spacing: 4) {
                        Text(vm.isOverdue ? L10n.Timer.wasLeavingAt(time: target) : L10n.Timer.leaveAt(time: target))
                            .font(.title3.weight(.semibold))

                        if vm.isExtended {
                            let deadline = L10n.clockTime(vm.rewardDeadline)
                            Text(vm.isOnTimeForReward ? L10n.Timer.rewardUntil(time: deadline) : L10n.Timer.rewardExpired(time: deadline))
                                .font(.subheadline)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Self.textBacking, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .padding(.bottom, 18)
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: isIdle)
        .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
    }

    private var idleAccessibilityLabel: String {
        guard let plannedDate else { return L10n.Timer.minutes(draftMinutes) }
        return L10n.Timer.leaveAt(time: L10n.clockTime(plannedDate)) + ", " + L10n.Timer.minutesToGo(idleMinutes)
    }

    /// いつもの時刻と、その日だけの時刻の選択。
    private var planControls: some View {
        VStack(spacing: 10) {
            if plan == .usual, usualStartDate == nil, let usual {
                Text(L10n.Timer.usualTooFar(time: L10n.clockTime(usual)))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                if let usual {
                    planButton(
                        L10n.Timer.usualAt(time: L10n.clockTime(usual)),
                        isSelected: isUsualSelected
                    ) {
                        idleNow = .now
                        plan = .usual
                    }
                } else {
                    planButton(L10n.Timer.setUsual, isSelected: false) { showUsualSettings = true }
                }

                planButton(L10n.Timer.pickTime, isSelected: plannedDate != nil && !isUsualSelected) {
                    showTimePicker = true
                }
            }
        }
    }

    private func planButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(isSelected ? Color.dewNavy : Color.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(isSelected ? Color.white.opacity(0.92) : Self.textBacking, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func extendButton(vm: TimerViewModel) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            vm.extend()
        } label: {
            Text(L10n.Timer.extend)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(Self.textBacking, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!vm.canExtend(minutes: 5))
        .accessibilityLabel(L10n.Timer.extendA11y)
    }

    private func start(vm: TimerViewModel, departingAt date: Date) {
        vm.start(departingAt: date)
        plan = nil
        // アラームの許可は、初めて自分で始めたときに一度だけ尋ねる。
        guard vm.isRunning, AppPreferences.departureAlarmEnabled, DepartureAlarm.permission == .notDetermined else { return }
        Task {
            if await DepartureAlarm.requestPermission() { vm.rescheduleAlerts() }
        }
    }

    private func departureBottomButton(vm: TimerViewModel) -> some View {
        HStack(spacing: 20) {
            Button { showCancelConfirm = true } label: {
                // 大きな文字では印を外し、文字が途中で切れないようにする。
                HStack(spacing: 6) {
                    if typeSize <= .large { Image(systemName: "xmark.circle") }
                    Text(L10n.Timer.cancel)
                }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .foregroundStyle(.white)
                    .frame(width: 110, height: 52)
                    .background(Self.textBacking, in: Capsule())
            }
            .disabled(vm.departed)
            .accessibilityLabel(L10n.Timer.cancel)

            Button {
                lateFeedOffered = store.lateFeedAvailable()
                showDepartureConfirm = true
            } label: {
                Label(L10n.Timer.depart, systemImage: "figure.walk.departure")
                    .font(.headline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.dewBlue, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .disabled(vm.departed)
            .accessibilityLabel(L10n.Timer.depart)
        }
        .padding(.horizontal, 28)
    }

    private func depart(vm: TimerViewModel) {
        guard !vm.departed else { return }
        vm.finalizeDeparture(store: store)

        // 遅れた日は結果を見せる。閉じるまで出発済みのままにして、誤って押したときに戻れるようにする。
        guard vm.finalEarnedDrop else {
            showLateResult = true
            Task { await vm.persistDeparture(store: store) }
            return
        }

        let bonusFeed = vm.finalBonusFeedAwarded
        vm.reset()
        rewardBurst = DepartureRewardBurst(bonusFeedAwarded: bonusFeed)

        Task {
            await store.recordDeparture(earnedDrop: true)
            if store.errorMessage != nil {
                viewModel?.reportSaveError(L10n.Timer.saveFailed)
            }
        }
    }

    private var background: some View {
        LinearGradient.dewTimeDark
    }

    private func handlePendingQuickTimerRequest() {
        guard let request = deepLinkRouter.pendingRequest, let vm = viewModel else { return }
        // 動いている間に来た依頼は捨てる。残しておくと、出発したあとに勝手に始まる。
        deepLinkRouter.consume(request)
        vm.resetIfAbandoned()
        guard !vm.isRunning, !vm.departed else { return }

        idleNow = .now
        switch request.target {
        case .minutes(let minutes):
            start(vm: vm, departingAt: .now.addingTimeInterval(TimeInterval(minutes * 60)))
        case .usual:
            if let date = usualStartDate {
                start(vm: vm, departingAt: date)
            } else if usual == nil {
                showUsualSettings = true
            } else {
                plan = .usual
            }
        }
    }

    private func ensureViewModel() {
        guard viewModel == nil else { return }
        let vm = TimerViewModel.shared
        vm.bindStore(store)
        viewModel = vm
        recoverDepartedSessionIfNeeded()
    }

    private func recoverDepartedSessionIfNeeded() {
        guard let vm = viewModel,
              vm.departed,
              !didAttemptDepartureRecovery else { return }
        didAttemptDepartureRecovery = true
        Task {
            await vm.recoverDepartedSession(store: store)
            await MainActor.run {
                vm.reset()
            }
        }
    }
}

#Preview {
    TimerView()
        .environment(AppDataStore())
        .environment(QuickTimerDeepLinkRouter())
}
