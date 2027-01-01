import Foundation

/// 出発の結果。しずくの有無と遅れは、延長後の時刻ではなく最初に決めた時刻（rewardDeadline）で決まる。
struct DepartureOutcome: Equatable {
    let delaySeconds: Int
    let earnedDrop: Bool
    let feedAwarded: Bool

    /// - Parameter lateFeedAvailable: 遅刻の餌（1日1つまで）を今日まだ受け取っていないか。
    static func resolve(at date: Date, rewardDeadline: Date, lateFeedAvailable: Bool) -> DepartureOutcome {
        let delay = max(0, Int(date.timeIntervalSince(rewardDeadline)))
        let onTime = delay == 0
        return DepartureOutcome(
            delaySeconds: delay,
            earnedDrop: onTime,
            feedAwarded: onTime || lateFeedAvailable
        )
    }
}

/// 前回の出発の遅れ。比べるためだけに端末内に置き、クラウドへは送らない。
enum LastDepartureDelay {
    private static let key = "dew.timer.lastDelaySeconds"

    static var seconds: Int? {
        get { UserDefaults.standard.object(forKey: key) as? Int }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}
