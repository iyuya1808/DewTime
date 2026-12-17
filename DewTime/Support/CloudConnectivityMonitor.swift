import Network
import Foundation

/// A restored network path retries the account-scoped durable queue.
final class CloudConnectivityMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    func start(onReconnect: @escaping @MainActor @Sendable () async -> Void) {
        monitor.pathUpdateHandler = { path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await onReconnect() }
        }
        monitor.start(queue: DispatchQueue(label: "com.technophere.DewTime.connectivity"))
    }
    deinit { monitor.cancel() }
}
