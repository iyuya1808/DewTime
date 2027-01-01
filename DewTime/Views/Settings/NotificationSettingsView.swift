import SwiftUI
import UserNotifications

struct NotificationSettingsView: View {
    @AppStorage(AppPreferences.Key.notificationsEnabled.rawValue) private var notificationsEnabled = true
    @AppStorage(AppPreferences.Key.departureReminderEnabled.rawValue) private var departureReminderEnabled = true
    @AppStorage(AppPreferences.Key.departureAlarmEnabled.rawValue) private var departureAlarmEnabled = true
    @AppStorage(AppPreferences.Key.hapticsEnabled.rawValue) private var hapticsEnabled = true

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @State private var alarmPermission = DepartureAlarm.permission
    @State private var reminderMinutes = AppPreferences.reminderMinutes

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                NotificationAuthorizationBanner(status: authorizationStatus)

                SettingsCard {
                    VStack(alignment: .leading, spacing: 16) {
                        SettingsSectionHeader(
                            title: L10n.NotificationSettings.sectionTitle,
                            caption: L10n.NotificationSettings.sectionCaption,
                            systemImage: "bell.fill",
                            tint: .orange
                        )

                        SettingsToggleRow(
                            title: L10n.NotificationSettings.enable,
                            subtitle: L10n.NotificationSettings.enableSubtitle,
                            isOn: $notificationsEnabled
                        )

                        Divider()

                        SettingsToggleRow(
                            title: L10n.NotificationSettings.reminder,
                            subtitle: L10n.NotificationSettings.reminderSubtitle,
                            isOn: $departureReminderEnabled,
                            isDisabled: !notificationsEnabled
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.NotificationSettings.reminderTiming)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            reminderMinutePicker
                        }
                        .disabled(!notificationsEnabled || !departureReminderEnabled)
                        .opacity(notificationsEnabled && departureReminderEnabled ? 1 : 0.45)

                        if authorizationStatus == .notDetermined {
                            SettingsPrimaryButton(
                                title: L10n.NotificationSettings.checkPermission,
                                systemImage: "bell.badge.fill",
                                tint: .orange
                            ) {
                                requestNotificationPermission()
                            }
                        } else if authorizationStatus == .denied {
                            openSettingsButton
                        }
                    }
                }

                alarmCard

                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsSectionHeader(
                            title: L10n.NotificationSettings.hapticsSection,
                            caption: L10n.NotificationSettings.hapticsCaption,
                            systemImage: "hand.tap.fill",
                            tint: .teal
                        )

                        SettingsToggleRow(
                            title: L10n.NotificationSettings.hapticsEnable,
                            isOn: $hapticsEnabled
                        )
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .navigationTitle(L10n.NotificationSettings.title)
        .navigationBarTitleDisplayMode(.inline)
        .dewAppBackground()
        .task {
            await refreshAuthorizationStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            alarmPermission = DepartureAlarm.permission
            Task { await refreshAuthorizationStatus() }
        }
        .onChange(of: notificationsEnabled) { _, _ in
            applyToRunningTimer()
            NotificationScheduler.rescheduleMorningReminders()
        }
        .onChange(of: departureReminderEnabled) { _, _ in applyToRunningTimer() }
        .onChange(of: departureAlarmEnabled) { _, _ in applyToRunningTimer() }
        .onChange(of: reminderMinutes) { _, newValue in
            AppPreferences.reminderMinutes = newValue
            applyToRunningTimer()
        }
    }

    private var reminderMinutePicker: some View {
        LazyVGrid(columns: .settingsChips(dynamicTypeSize.isAccessibilitySize ? 2 : 6), spacing: 6) {
            ForEach(AppPreferences.reminderMinuteOptions, id: \.self) { minutes in
                let isSelected = reminderMinutes.contains(minutes)
                Button {
                    if isSelected { reminderMinutes.removeAll { $0 == minutes } } else { reminderMinutes.append(minutes) }
                } label: {
                    Text(L10n.Timer.minutes(minutes))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .settingsChipBackground(isSelected: isSelected)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var alarmCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                SettingsToggleRow(
                    title: L10n.NotificationSettings.alarm,
                    subtitle: L10n.NotificationSettings.alarmSubtitle,
                    isOn: $departureAlarmEnabled,
                    isDisabled: alarmPermission == .unsupported
                )

                switch alarmPermission {
                case .unsupported:
                    alarmNote(L10n.NotificationSettings.alarmUnsupported)
                case .denied where departureAlarmEnabled:
                    alarmNote(L10n.NotificationSettings.alarmDenied)
                    openSettingsButton
                case .notDetermined where departureAlarmEnabled:
                    Button {
                        Task {
                            await DepartureAlarm.requestPermission()
                            alarmPermission = DepartureAlarm.permission
                            applyToRunningTimer()
                        }
                    } label: {
                        linkLabel(L10n.NotificationSettings.alarmAllow)
                    }
                default:
                    EmptyView()
                }
            }
        }
    }

    private func alarmNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var openSettingsButton: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            linkLabel(L10n.NotificationSettings.openSettings)
        }
    }

    private func linkLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func applyToRunningTimer() {
        TimerViewModel.shared.rescheduleAlerts()
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            Task { @MainActor in
                await refreshAuthorizationStatus()
            }
        }
    }

    private func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }
}

#Preview {
    NavigationStack {
        NotificationSettingsView()
    }
}
