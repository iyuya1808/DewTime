import Foundation

/// 「いつもの出る時刻」。1つだけ保存する。
nonisolated struct UsualDeparture: Equatable {
    static let maxMinutesAhead = 120

    /// 0時からの分数（0...1439）。
    var minutesFromMidnight: Int

    init?(minutesFromMidnight: Int) {
        guard (0..<1440).contains(minutesFromMidnight) else { return nil }
        self.minutesFromMidnight = minutesFromMidnight
    }

    init(date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        minutesFromMidnight = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    var hour: Int { minutesFromMidnight / 60 }
    var minute: Int { minutesFromMidnight % 60 }

    /// 次にその時刻が来る日時（日付をまたぐ場合も含む）。
    func nextDate(after now: Date = .now, calendar: Calendar = .current) -> Date? {
        calendar.nextDate(
            after: now,
            matching: DateComponents(hour: hour, minute: minute, second: 0),
            matchingPolicy: .nextTime
        )
    }

    /// 今から始められるなら出発日時を返す。過ぎた時刻や120分より先は nil。
    func startableDate(now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard let next = nextDate(after: now, calendar: calendar),
              next.timeIntervalSince(now) <= TimeInterval(Self.maxMinutesAhead * 60) else { return nil }
        return next
    }

    /// 支度を始める通知の曜日と時刻。出発の曜日から引くので、0時をまたぐと前日になる。
    func morningTrigger(departureWeekday: Int, leadMinutes: Int) -> DateComponents {
        var minutes = minutesFromMidnight - leadMinutes
        var weekday = departureWeekday
        if minutes < 0 {
            minutes += 1440
            weekday = weekday == 1 ? 7 : weekday - 1
        }
        return DateComponents(hour: minutes / 60, minute: minutes % 60, weekday: weekday)
    }

    @MainActor static var current: UsualDeparture? {
        get {
            (UserDefaults.standard.object(forKey: AppPreferences.Key.usualDepartureMinutes.rawValue) as? Int)
                .flatMap(UsualDeparture.init(minutesFromMidnight:))
        }
        set {
            let key = AppPreferences.Key.usualDepartureMinutes.rawValue
            if let newValue {
                UserDefaults.standard.set(newValue.minutesFromMidnight, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}
