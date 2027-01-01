import Foundation
import Observation

struct QuickTimerRequest: Equatable, Identifiable {
    enum Target: Equatable {
        case minutes(Int)
        case usual
    }

    let id = UUID()
    let target: Target
}

@Observable
@MainActor
final class QuickTimerDeepLinkRouter {
    static let shared = QuickTimerDeepLinkRouter()

    private(set) var pendingRequest: QuickTimerRequest?

    func handle(_ url: URL) {
        guard url.scheme?.lowercased() == "dewtime" else { return }

        switch url.host?.lowercased() {
        case "start-usual":
            requestUsualStart()
        case "start-timer":
            let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first(where: { $0.name == "minutes" })?
                .value
            guard let value, let minutes = Int(value),
                  (1...UsualDeparture.maxMinutesAhead).contains(minutes) else { return }
            pendingRequest = QuickTimerRequest(target: .minutes(minutes))
        default:
            return
        }
    }

    func requestUsualStart() {
        pendingRequest = QuickTimerRequest(target: .usual)
    }

    func consume(_ request: QuickTimerRequest) {
        guard pendingRequest == request else { return }
        pendingRequest = nil
    }
}
