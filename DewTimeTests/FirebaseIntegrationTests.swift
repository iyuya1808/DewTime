import Testing
import Foundation
import FirebaseAuth
import FirebaseFunctions
@testable import DewTime

/// Opt-in local integration test. Release builds cannot enable emulator routing.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DEWTIME_FIREBASE_EMULATORS"] == "1"))
struct FirebaseIntegrationTests {
    @Test func nativeSDKPreservesAccountsAndRejectsStaleWrites() async throws {
        #expect(CloudBackendConfiguration.usesFirebase)
        #expect(CloudBackendConfiguration.usesEmulators)
        CloudBackendConfiguration.configure()
        let auth = Auth.auth()
        try auth.signOut()
        let first = try await auth.signInAnonymously().user
        let email = "\(UUID().uuidString.lowercased())@dewtime.test"
        let password = UUID().uuidString
        _ = try await first.link(with: EmailAuthProvider.credential(withEmail: email, password: password))
        let owner = first.uid
        let service = FirebaseCloudDataService.shared
        var store = AppDataStore(cloudDataService: service, enableCloudSync: true, cloudUserIdProvider: {
            guard let uid = auth.currentUser?.uid else { throw CloudDataError.unauthenticated }
            return uid
        })
        await store.load()
        // Isolate persistence from retroactive achievement awards in the restored fixture.
        store.profiles = [UserProfile(nickname: "Native account A", claimedAchievementRewardIds: Achievement.allCases.map(\.id))]
        store.aquariums = [Aquarium(totalDepartures: 7, bonusFeedStock: 3)]
        let aquariumID = store.aquariums[0].id
        await store.saveAll()
        #expect(store.errorMessage == nil)
        let restored = AppDataStore(cloudDataService: service, enableCloudSync: true, cloudUserIdProvider: { owner })
        await restored.load()
        #expect(restored.aquariums.first?.id == aquariumID)
        #expect(restored.aquariums.first?.totalDepartures == 7)
        #expect(restored.aquariums.first?.bonusFeedStock == 3)
        #expect(restored.profiles.first?.nickname == "Native account A")
        #expect(Set(restored.profiles[0].claimedAchievementRewardIds) == Set(Achievement.allCases.map(\.id)))

        // A closed local port produces an actual SDK transport failure, without touching production.
        let functions = Functions.functions(region: "asia-northeast1")
        functions.useEmulator(withHost: "127.0.0.1", port: 59999)
        defer { functions.useEmulator(withHost: "127.0.0.1", port: 5001) }
        await store.updateProfile(nickname: "Offline account A", avatarEmoji: "🐟")
        #expect(store.errorMessage != nil)
        functions.useEmulator(withHost: "127.0.0.1", port: 5001)
        // Recreate the store to exercise the persisted pending queue after process restart.
        store = AppDataStore(cloudDataService: service, enableCloudSync: true, cloudUserIdProvider: {
            guard let uid = auth.currentUser?.uid else { throw CloudDataError.unauthenticated }
            return uid
        })
        await store.load()
        #expect(store.errorMessage == nil)
        #expect(store.profiles.first?.nickname == "Offline account A")
        let retried = try await service.loadAll(userId: owner)
        #expect(retried.profiles.first?.nickname == "Offline account A")
        await store.updateProfile(nickname: "Native account A", avatarEmoji: "🐟")

        await AuthService.shared.signOut()
        let other = try #require(auth.currentUser?.uid)
        #expect(other != owner)
        #expect(AuthService.shared.errorMessage == nil)
        await store.load()
        #expect(store.profiles.first?.nickname != "Native account A")
        await store.updateProfile(nickname: "Native account B", avatarEmoji: "🐟")
        #expect(store.errorMessage == nil)
        do {
            _ = try await service.loadAll(userId: owner)
            Issue.record("SDK adapter allowed another UID")
        } catch { /* The adapter must refuse requests for a different current user. */ }

        _ = try await auth.signIn(withEmail: email, password: password)
        await store.load()
        #expect(store.profiles.first?.nickname == "Native account A")
        #expect(store.aquariums.first?.id == aquariumID)

        // Two independent adapters represent separate device revision caches.
        let secondDevice = FirebaseCloudDataService()
        _ = try await secondDevice.loadAll(userId: owner)
        secondDevice.didApplyLoadedSnapshot(userId: owner)
        await store.updateProfile(nickname: "Newer account A", avatarEmoji: "🐠")
        #expect(store.errorMessage == nil)
        var stale = try await service.loadAll(userId: owner)
        stale.profiles[0].nickname = "Stale device overwrite"
        do {
            try await secondDevice.saveAll(snapshot: stale, userId: owner)
            Issue.record("Stale revision overwrote newer data")
        } catch { /* Aborted commits leave the current generation intact. */ }
        let latest = try await service.loadAll(userId: owner)
        #expect(latest.profiles.first?.nickname == "Newer account A")
        #expect(latest.aquariums.first?.id == aquariumID)
        try auth.signOut()
    }
}
