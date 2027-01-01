import SwiftUI
import UserNotifications

/// いつもの出る時刻、支度を始める通知、目覚ましからの自動開始をまとめた設定。
struct UsualDepartureSettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppPreferences.Key.usualDepartureMinutes.rawValue) private var usualMinutes: Int?
    @AppStorage(AppPreferences.Key.morningReminderEnabled.rawValue) private var morningReminderEnabled = false
    @AppStorage(AppPreferences.Key.morningLeadMinutes.rawValue) private var leadMinutes = 45

    @State private var draft = Self.date(minutes: 8 * 60)
    @State private var weekdays = AppPreferences.morningWeekdays

    private var usual: UsualDeparture? { usualMinutes.flatMap(UsualDeparture.init(minutesFromMidnight:)) }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                timeCard
                if usual != nil {
                    morningCard
                    automationCard
                    removeButton
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .navigationTitle(L10n.Usual.title)
        .navigationBarTitleDisplayMode(.inline)
        .dewAppBackground()
        .onAppear {
            if let usualMinutes { draft = Self.date(minutes: usualMinutes) }
        }
        .onChange(of: draft) { _, newValue in
            // 一度決めたあとは、変えたらそのまま保存する。
            guard usual != nil else { return }
            save(newValue)
        }
        .onChange(of: morningReminderEnabled) { _, isOn in
            if isOn { NotificationScheduler.requestPermission() }
            NotificationScheduler.rescheduleMorningReminders()
        }
        .onChange(of: leadMinutes) { _, _ in NotificationScheduler.rescheduleMorningReminders() }
        .onChange(of: weekdays) { _, newValue in
            AppPreferences.morningWeekdays = newValue
            NotificationScheduler.rescheduleMorningReminders()
        }
    }

    // MARK: - Sections

    private var timeCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 16) {
                SettingsSectionHeader(title: L10n.Usual.title, caption: L10n.Usual.caption)

                DatePicker(L10n.Usual.time, selection: $draft, displayedComponents: .hourAndMinute)
                    .font(.subheadline.weight(.medium))
                    .environment(\.locale, LocalizationManager.shared.locale)

                if usual == nil {
                    SettingsPrimaryButton(title: L10n.Usual.save) {
                        withAnimation(.easeOut(duration: 0.2)) { save(draft) }
                    }
                }
            }
        }
    }

    private var morningCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 16) {
                SettingsToggleRow(
                    title: L10n.Usual.morning,
                    subtitle: L10n.Usual.morningSubtitle,
                    isOn: $morningReminderEnabled
                )

                if morningReminderEnabled, let usual {
                    Divider()

                    HStack {
                        Text(L10n.Usual.lead)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Picker(L10n.Usual.lead, selection: $leadMinutes) {
                            ForEach(AppPreferences.morningLeadOptions, id: \.self) { minutes in
                                Text(L10n.NotificationSettings.minutesBefore(minutes)).tag(minutes)
                            }
                        }
                        .labelsHidden()
                    }

                    Text(L10n.Usual.summary(
                        start: L10n.clockTime(minutesFromMidnight: usual.minutesFromMidnight - leadMinutes),
                        leave: L10n.clockTime(usual)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.Usual.weekdays)
                            .font(.subheadline.weight(.medium))
                        weekdayPicker
                    }
                }
            }
        }
    }

    private var weekdayPicker: some View {
        var calendar = Calendar.current
        calendar.locale = LocalizationManager.shared.locale
        // 月曜始まりで並べる。
        return LazyVGrid(columns: .settingsChips(dynamicTypeSize.isAccessibilitySize ? 4 : 7), spacing: 6) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { weekday in
                let isSelected = weekdays.contains(weekday)
                Button {
                    if isSelected { weekdays.remove(weekday) } else { weekdays.insert(weekday) }
                } label: {
                    Text(calendar.veryShortStandaloneWeekdaySymbols[weekday - 1])
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .settingsChipBackground(isSelected: isSelected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday - 1])
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var automationCard: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 14) {
                SettingsSectionHeader(title: L10n.Usual.automationTitle, caption: L10n.Usual.automationCaption)

                step(1, L10n.Usual.automationStep1)
                step(2, L10n.Usual.automationStep2)
                step(3, L10n.Usual.automationStep3)

                Button {
                    if let url = URL(string: "shortcuts://") { openURL(url) }
                } label: {
                    Text(L10n.Usual.openShortcuts)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.subheadline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(.teal)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var removeButton: some View {
        Button(role: .destructive) {
            withAnimation(.easeOut(duration: 0.2)) {
                usualMinutes = nil
                morningReminderEnabled = false
            }
            NotificationScheduler.rescheduleMorningReminders()
        } label: {
            Text(L10n.Usual.remove)
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    // MARK: - Helpers

    private func save(_ date: Date) {
        usualMinutes = UsualDeparture(date: date).minutesFromMidnight
        NotificationScheduler.rescheduleMorningReminders()
    }

    private static func date(minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
    }
}

#Preview {
    NavigationStack { UsualDepartureSettingsView() }
}
