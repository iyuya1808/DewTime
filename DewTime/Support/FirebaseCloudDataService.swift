import Foundation
import CryptoKit
import FirebaseCore
import FirebaseAppCheck
import FirebaseAuth
import FirebaseFunctions

/// Rollout is deliberately opt-in until the backup import and migration endpoint are verified.
@MainActor
enum CloudBackendConfiguration {
    #if DEBUG
    static var checksMigration: Bool {
        !usesEmulators && ProcessInfo.processInfo.arguments.contains("--check-firebase-migration")
    }
    static var usesEmulators: Bool {
        ProcessInfo.processInfo.arguments.contains("--firebase-emulators") ||
            ProcessInfo.processInfo.environment["DEWTIME_FIREBASE_EMULATORS"] == "1"
    }
    #endif
    static var usesFirebase: Bool {
        #if DEBUG
        if usesEmulators || checksMigration || ProcessInfo.processInfo.arguments.contains("--firebase-device-qa") { return true }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "DewTimeFirebaseEnabled") as? Bool == true
    }
    static var canUseLegacyAuthentication: Bool {
        #if DEBUG
        if usesEmulators { return false }
        #endif
        return true
    }
    static func configure() {
        guard usesFirebase, FirebaseApp.app() == nil else { return }
        #if DEBUG
        if usesEmulators {
            guard let options = FirebaseOptions.defaultOptions() else { preconditionFailure("Missing Firebase configuration") }
            options.projectID = "demo-dewtime"
            FirebaseApp.configure(options: options)
            Auth.auth().useEmulator(withHost: "127.0.0.1", port: 9099)
            Functions.functions(region: "asia-northeast1").useEmulator(withHost: "127.0.0.1", port: 5001)
            return
        }
        #endif
        #if !targetEnvironment(simulator) && !DEBUG
        AppCheck.setAppCheckProviderFactory(AppAttestProviderFactory())
        #endif
        FirebaseApp.configure()
    }
    static var dataService: CloudDataServicing {
        usesFirebase ? FirebaseCloudDataService.shared : SupabaseDataService.shared
    }
}

@MainActor
final class FirebaseCloudDataService: CloudDataServicing {
    static let shared = FirebaseCloudDataService()
    private lazy var functions = Functions.functions(region: "asia-northeast1")
    private var revisions: [String: Int] = [:]
    private var loadedRevisions: [String: Int] = [:]
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .secondsSince1970; encoder.outputFormatting = .sortedKeys; return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970; return decoder
    }()
    private func expectedRevision(for userId: String) -> Int {
        revisions[userId] ?? UserDefaults.standard.integer(forKey: "firebase_revision_" + userId)
    }
    private func rememberRevision(_ revision: Int, userId: String) {
        revisions[userId] = revision
        UserDefaults.standard.set(revision, forKey: "firebase_revision_" + userId)
    }
    func loadAll(userId: String) async throws -> CloudSnapshot {
        let result = try await call("loadCloudSnapshot", data: [:], userId: userId)
        loadedRevisions[userId] = result["revision"] as? Int ?? 0
        let data = try JSONSerialization.data(withJSONObject: result["snapshot"] ?? [:])
        return try decoder.decode(CloudSnapshot.self, from: data)
    }
    func didApplyLoadedSnapshot(userId: String) {
        if let revision = loadedRevisions[userId] { rememberRevision(revision, userId: userId) }
    }
    func saveAll(snapshot: CloudSnapshot, userId: String) async throws {
        let encoded = try encoder.encode(snapshot)
        let payload = try JSONSerialization.jsonObject(with: encoded)
        let requestId = SHA256.hash(data: encoded + Data(String(expectedRevision(for: userId)).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let result = try await call("saveCloudSnapshot", data: [
            "snapshot": payload, "expectedRevision": expectedRevision(for: userId),
            "requestId": requestId
        ], userId: userId)
        rememberRevision(result["revision"] as? Int ?? 0, userId: userId)
    }
    func deleteAquariumData(userId: String) async throws {
        var snapshot = try await loadAll(userId: userId)
        snapshot.activeFishes = []; snapshot.collectedFishes = []; snapshot.careRecords = []; snapshot.aquariums = []
        try await saveAll(snapshot: snapshot, userId: userId)
    }
    func deleteAll(userId: String) async throws {
        try await saveAll(snapshot: CloudSnapshot(), userId: userId)
    }
    func loadPurchases(userId: String) async throws -> [CloudPurchase] {
        let result = try await call("loadCloudPurchases", data: [:], userId: userId)
        return try decoder.decode([CloudPurchase].self, from: JSONSerialization.data(withJSONObject: result["purchases"] ?? []))
    }
    func savePurchase(_ purchase: CloudPurchase) async throws {
        let data = try JSONSerialization.jsonObject(with: encoder.encode(purchase))
        _ = try await call("saveCloudPurchase", data: ["purchase": data], userId: purchase.userId)
    }
    private func call(_ name: String, data: [String: Any], userId: String) async throws -> [String: Any] {
        guard Auth.auth().currentUser?.uid == userId else { throw CloudDataError.unauthenticated }
        let result = try await functions.httpsCallable(name).call(data)
        guard Auth.auth().currentUser?.uid == userId else { throw CloudDataError.unauthenticated }
        guard let payload = result.data as? [String: Any] else { throw CloudDataError.unauthenticated }
        return payload
    }
}
