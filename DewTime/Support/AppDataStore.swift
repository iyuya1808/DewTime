import Foundation
import Observation

enum AppDataStoreError: LocalizedError {
    case invalidLocalData(String)

    var errorDescription: String? {
        switch self {
        case .invalidLocalData(let name):
            return "ローカルデータが壊れています: \(name)"
        }
    }
}

@Observable
@MainActor
final class AppDataStore {
    /// 画面とショートカット（App Intents）で同じデータを使うための共有インスタンス。
    static let shared: AppDataStore = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--screen-audit") { return AppDataStore(enableCloudSync: false) }
        #endif
        return AppDataStore()
    }()

    private var didLoadLocalCache = false
    var activeFishes: [ActiveFish] = []
    var collectedFishes: [CollectedFish] = []
    var careRecords: [FishCareRecord] = []
    var aquariums: [Aquarium] = []
    var profiles: [UserProfile] = []
    var isDeveloperSupported = false
    var isLoading = false
    var isSaving = false
    var isCloudSyncing = false
    var errorMessage: String?

    private var isFeedGachaInFlight = false
    private var localRevision = 0
    private var hasPendingChanges = false
    private var activeAccountId: String?
    private var pendingPurchases: [CloudPurchase] = []
    private struct AccountCache: Codable {
        var snapshot: CloudSnapshot
        var pending: Bool
        var supported: Bool
        var purchases: [CloudPurchase]
    }
    private func accountCacheKey(_ id: String?) -> String {
        if id == nil, storedCloudUserId() != nil { return "dewtime_account_cache_signedOut" }
        return "dewtime_account_cache_" + Data((id ?? "unclaimed").utf8).base64EncodedString()
    }
    private func persistAccountCache() throws {
        if activeAccountId == nil, storedCloudUserId() != nil, !enableCloudSync { return }
        let cache = AccountCache(snapshot: makeCloudSnapshot(userId: activeAccountId ?? "unclaimed"),
                                 pending: hasPendingChanges, supported: isDeveloperSupported,
                                 purchases: pendingPurchases)
        UserDefaults.standard.set(try JSONEncoder().encode(cache), forKey: accountCacheKey(activeAccountId))
    }
    private func restoreAccountCache(_ id: String?) throws -> Bool {
        guard let data = UserDefaults.standard.data(forKey: accountCacheKey(id)) else { return false }
        let cache = try JSONDecoder().decode(AccountCache.self, from: data)
        applyCloudSnapshot(cache.snapshot)
        hasPendingChanges = cache.pending
        isDeveloperSupported = cache.supported
        pendingPurchases = cache.purchases
        return true
    }
    /// A signed-out device may still have pending saves. Keep them under their
    /// owner's key, but never expose them through the next anonymous session.
    func detachAccount(signedOutUserId: String? = nil) {
        // Sign-out can precede the very first successful cloud load.
        if activeAccountId == nil, storedCloudUserId() == nil, let signedOutUserId {
            activeAccountId = signedOutUserId
            UserDefaults.standard.set(signedOutUserId, forKey: cloudUserIdDefaultsKey)
            for i in pendingPurchases.indices { pendingPurchases[i].userId = signedOutUserId }
        }
        if activeAccountId != nil { try? persistAccountCache() }
        activeAccountId = nil
        activeFishes = []; collectedFishes = []; careRecords = []; aquariums = []; profiles = []
        pendingPurchases = []; isDeveloperSupported = false; hasPendingChanges = false
        localRevision += 1
    }

    private func activateAccount(_ userId: String) throws {
        if let localSessionId, localSessionId() != userId { throw CloudDataError.unauthenticated }
        guard activeAccountId != userId else { return }
        if activeAccountId != nil || storedCloudUserId() != nil {
            detachAccount()
            // Migrate a pre-account-cache installation without displaying the old owner.
            if let owner = storedCloudUserId(),
               UserDefaults.standard.data(forKey: accountCacheKey(owner)) == nil {
                let legacy = AppDataStore(enableCloudSync: false)
                legacy.activeAccountId = owner
                try legacy.loadFromLocal()
                try legacy.persistAccountCache()
            }
            // Offline work after logout belongs only to a fresh anonymous session.
            if try !restoreAccountCache(userId),
               isAnonymousSession(),
               try restoreAccountCache(nil) {
                for i in pendingPurchases.indices { pendingPurchases[i].userId = userId }
            }
        } else {
            // Only the never-associated first-install cache may be adopted.
            for i in pendingPurchases.indices { pendingPurchases[i].userId = userId }
        }
        activeAccountId = userId
        UserDefaults.standard.set(userId, forKey: cloudUserIdDefaultsKey)
        localRevision += 1
        try persistAccountCache()
        UserDefaults.standard.removeObject(forKey: accountCacheKey(nil))
    }
    private let schemaVersion = 1
    private let cloudUserIdDefaultsKey = "local_cloud_user_id"
    private let cloudDataService: CloudDataServicing?
    private let enableCloudSync: Bool
    private let isAnonymousSession: () -> Bool
    private let localSessionId: (() -> String?)?
    private let cloudUserIdProvider: () async throws -> String

    init(
        cloudDataService: CloudDataServicing? = nil,
        enableCloudSync: Bool? = nil,
        isAnonymousSession: (() -> Bool)? = nil,
        cloudUserIdProvider: (() async throws -> String)? = nil
    ) {
        self.cloudDataService = cloudDataService ?? CloudBackendConfiguration.dataService
        self.enableCloudSync = enableCloudSync ?? !AppDataStore.isRunningTests
        self.cloudUserIdProvider = cloudUserIdProvider ?? { try await AuthService.shared.ensureAuthenticatedUserId() }
        self.isAnonymousSession = isAnonymousSession ?? {
            cloudUserIdProvider == nil && AuthService.shared.isLocalAnonymousSession
        }
        if cloudUserIdProvider == nil {
            self.localSessionId = { AuthService.shared.localSessionId }
        } else {
            self.localSessionId = nil
        }
    }

    var isConfigured: Bool {
        return true
    }

    /// 起動直後に端末内キャッシュだけ読み込む（ネットワーク待ちなし）。
    func loadLocalCacheIfNeeded() async {
        guard !didLoadLocalCache else { return }
        await loadLocalCache()
    }

    func loadLocalCache() async {
        guard !isLoading else { return }
        didLoadLocalCache = true
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            if enableCloudSync, storedCloudUserId() != nil {
                let uid: String?
                if let localSessionId { uid = localSessionId() }
                else { uid = try? await cloudUserIdProvider() }
                guard let uid else {
                    detachAccount()
                    _ = try restoreAccountCache(nil)
                    return
                }
                try activateAccount(uid)
            } else {
                if activeAccountId == nil { activeAccountId = storedCloudUserId() }
                if try !restoreAccountCache(activeAccountId) { try loadFromLocal() }
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "ローカルデータの読み込みに失敗しました"
        }
    }

    /// Keeps dirty local changes until a complete cloud commit succeeds.
    func syncFromCloud() async {
        guard enableCloudSync, let cloudDataService, !isCloudSyncing, !isSaving else { return }
        isCloudSyncing = true
        errorMessage = nil
        do {
            let userId = try await cloudUserIdProvider()
            try activateAccount(userId)
            let revision = localRevision
            let snapshot = try await cloudDataService.loadAll(userId: userId)
            guard activeAccountId == userId else { isCloudSyncing = false; return }
            if !hasPendingChanges && revision == localRevision {
                if snapshot.isEmpty {
                    hasPendingChanges = true
                    cloudDataService.didApplyLoadedSnapshot(userId: userId)
                    try persistAccountCache()
                } else {
                    applyCloudSnapshot(snapshot)
                    cloudDataService.didApplyLoadedSnapshot(userId: userId)
                    try saveToLocal()
                    try persistAccountCache()
                }
            }
            if let purchases = try? await cloudDataService.loadPurchases(userId: userId), activeAccountId == userId {
                isDeveloperSupported = !purchases.isEmpty || !pendingPurchases.isEmpty || isDeveloperSupported
            }
        } catch {
            errorMessage = L10n.Cloud.syncFailed
        }
        isCloudSyncing = false
        if hasPendingChanges || !pendingPurchases.isEmpty { await flushPendingChanges() }
    }

    func load() async {
        await loadLocalCache()
        // Login/logout must isolate the visible cache even while a previous account save is waiting.
        if enableCloudSync, let userId = try? await cloudUserIdProvider() {
            do { try activateAccount(userId) }
            catch { errorMessage = L10n.Cloud.syncFailed; return }
        }
        await syncFromCloud()
    }

    func saveAll() async {
        localRevision += 1
        hasPendingChanges = true
        do {
            try saveToLocal()
            try persistAccountCache()
        } catch {
            errorMessage = L10n.Cloud.saveFailed
            return
        }
        await flushPendingChanges()
    }

    /// Subsequent saves during a network wait persist immediately and are drained in order.
    private func flushPendingChanges() async {
        guard enableCloudSync, let cloudDataService, !isSaving, !isCloudSyncing else { return }
        isSaving = true
        let startingAccount = activeAccountId
        defer {
            isSaving = false
            if startingAccount != nil && activeAccountId != startingAccount { Task { await self.syncFromCloud() } }
        }
        errorMessage = nil
        do {
            let userId = try await cloudUserIdProvider()
            try activateAccount(userId)
            while hasPendingChanges && activeAccountId == userId {
                let revision = localRevision
                let snapshot = makeCloudSnapshot(userId: userId)
                try await cloudDataService.saveAll(snapshot: snapshot, userId: userId)
                guard activeAccountId == userId else { return }
                if revision == localRevision { hasPendingChanges = false }
                try persistAccountCache()
            }
            while let purchase = pendingPurchases.first, activeAccountId == userId {
                try await cloudDataService.savePurchase(purchase)
                guard activeAccountId == userId else { return }
                pendingPurchases.removeAll { $0.id == purchase.id }
                try persistAccountCache()
            }
        } catch {
            errorMessage = L10n.Cloud.saveFailed
        }
    }

    func resetAquarium() async {
        activeFishes.removeAll(); collectedFishes.removeAll(); careRecords.removeAll(); aquariums.removeAll()
        await saveAll()
    }

    func resetAll() async {
        activeFishes.removeAll(); collectedFishes.removeAll(); careRecords.removeAll()
        aquariums.removeAll(); profiles.removeAll()
        // StoreKit support remains an entitlement even after resetting app data.
        await saveAll()
    }

    func activeFish(for species: FishSpecies) -> ActiveFish? {
        activeFishes
            .filter { !$0.isCompleted && $0.species == species }
            .sorted { $0.startedAt > $1.startedAt }
            .first
    }

    func latestActiveFish() -> ActiveFish? {
        activeFishes
            .filter { !$0.isCompleted }
            .sorted { $0.startedAt > $1.startedAt }
            .first
    }

    func createActiveFish(for species: FishSpecies) -> ActiveFish {
        if let existing = activeFish(for: species) {
            return existing
        }

        activeFishes
            .filter { !$0.isCompleted }
            .forEach { $0.isCompleted = true }

        let fish = ActiveFish(
            speciesId: species.rawValue,
            name: species.displayName
        )
        activeFishes.append(fish)
        return fish
    }

    func aquarium() -> Aquarium {
        if let existing = aquariums.first {
            return existing
        }
        let aquarium = Aquarium()
        aquariums.append(aquarium)
        return aquarium
    }

    func aquariumFish() -> [CollectedFish] {
        let capacity = aquarium().fishCapacity
        return Array(
            collectedFishes
                .sorted { $0.recordedAt > $1.recordedAt }
                .prefix(capacity)
        )
    }

    func discoveredSpeciesIds() -> Set<String> {
        Set(collectedFishes.map(\.speciesId))
    }

    @discardableResult
    func consumeBonusFeedIfAvailable() -> Bool {
        let aquarium = aquarium()
        guard aquarium.bonusFeedStock > 0 else { return false }
        aquarium.bonusFeedStock -= 1
        aquarium.updatedAt = .now
        return true
    }

    /// 新規解除された実績の餌報酬を水槽へ付与する（二重付与なし）。
    @discardableResult
    func syncAchievementFeedRewards() -> Int {
        let profile = profile()
        var claimed = Set(profile.claimedAchievementRewardIds)
        var granted = 0

        for achievement in Achievement.allCases {
            guard achievement.isUnlocked(in: self) else { continue }
            guard !claimed.contains(achievement.id) else { continue }
            let reward = achievement.feedReward
            guard reward > 0 else { continue }

            aquarium().bonusFeedStock += reward
            claimed.insert(achievement.id)
            granted += reward
        }

        guard granted > 0 else { return 0 }

        profile.claimedAchievementRewardIds = Array(claimed).sorted()
        aquarium().updatedAt = .now
        return granted
    }

    func spawnFishFromFeed() async -> CollectedFish? {
        guard !isFeedGachaInFlight else { return nil }
        let aquarium = aquarium()
        guard aquariumFish().count < aquarium.fishCapacity else { return nil }

        isFeedGachaInFlight = true
        defer { isFeedGachaInFlight = false }

        let species = FishGachaService.rollSpecies(tier: aquarium.sizeTier)
        let fish = CollectedFish(
            name: species.displayName,
            speciesId: species.rawValue,
            recordedAt: .now,
            succeeded: true,
            waterRatio: 1.0
        )
        collectedFishes.append(fish)
        aquarium.updatedAt = .now
        await saveAll()
        return fish
    }

    func profile() -> UserProfile {
        if let existing = profiles.first {
            return existing
        }
        let profile = UserProfile()
        profiles.append(profile)
        return profile
    }

    func updateProfile(nickname: String, avatarEmoji: String) async {
        let profile = profile()
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.nickname = trimmed.isEmpty ? L10n.Profile.defaultNickname : trimmed
        profile.avatarEmoji = avatarEmoji
        await saveAll()
    }

    func renameActiveFish(_ fish: ActiveFish, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        fish.name = trimmed.isEmpty ? fish.species.displayName : trimmed
        await saveAll()
    }

    func renameCollectedFish(_ fish: CollectedFish, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let speciesName = FishSpecies(rawValue: fish.speciesId)?.displayName ?? L10n.Fish.generic
        fish.name = trimmed.isEmpty ? speciesName : trimmed
        await saveAll()
    }

    /// 遅刻の餌は1日1つまで。記録は earnedDrop = false・completedGrowth = true で表す。
    func lateFeedAvailable(on date: Date = .now) -> Bool {
        !careRecords.contains {
            $0.isDepartureLog && !$0.earnedDrop && $0.bonusFeedAwarded
                && Calendar.current.isDate($0.recordedAt, inSameDayAs: date)
        }
    }

    /// 時間どおりの出発回数（評価のお願いの判断に使う）。
    var onTimeDepartureCount: Int {
        careRecords.filter { $0.isDepartureLog && $0.earnedDrop }.count
    }

    func recordDeparture(earnedDrop: Bool) async {
        let feedAwarded = earnedDrop || lateFeedAvailable()
        let aquarium = aquarium()
        if earnedDrop { aquarium.totalDepartures += 1 }
        if feedAwarded { aquarium.bonusFeedStock += 1 }
        aquarium.updatedAt = .now

        careRecords.append(
            FishCareRecord(
                speciesId: FishCareRecord.departureLogMarker,
                departuresAfter: aquarium.totalDepartures,
                earnedDrop: earnedDrop,
                growthStage: .egg,
                completedGrowth: feedAwarded
            )
        )

        await saveAll()
    }

    /// 直前の出発を取り消す。戻す分は記録そのものから決める。
    func undoLastDeparture() async {
        // 同期後は並びが新しい順になるため、位置ではなく日時で直前の記録を選ぶ。
        guard let index = careRecords.indices
            .filter({ careRecords[$0].isDepartureLog })
            .max(by: { careRecords[$0].recordedAt < careRecords[$1].recordedAt }) else { return }
        let record = careRecords.remove(at: index)

        if record.earnedDrop || record.bonusFeedAwarded {
            let aquarium = aquarium()
            if record.earnedDrop { aquarium.totalDepartures = max(0, aquarium.totalDepartures - 1) }
            if record.bonusFeedAwarded { aquarium.bonusFeedStock = max(0, aquarium.bonusFeedStock - 1) }
            aquarium.updatedAt = .now
        }

        await saveAll()
    }

    // MARK: - Cloud Snapshot Mapping

    func makeCloudSnapshot(userId: String, now: Date = .now) -> CloudSnapshot {
        CloudSnapshot(
            activeFishes: activeFishes.map { fish in
                CloudActiveFish(
                    id: fish.id,
                    userId: userId,
                    speciesId: fish.speciesId,
                    name: fish.name,
                    startedAt: fish.startedAt,
                    lastWateredAt: fish.lastWateredAt,
                    departures: fish.departures,
                    isCompleted: fish.isCompleted,
                    createdAt: fish.startedAt,
                    updatedAt: fish.lastWateredAt ?? fish.startedAt
                )
            },
            collectedFishes: collectedFishes.map { fish in
                CloudCollectedFish(
                    id: fish.id,
                    userId: userId,
                    name: fish.name,
                    speciesId: fish.speciesId,
                    recordedAt: fish.recordedAt,
                    succeeded: fish.succeeded,
                    waterRatio: fish.waterRatio,
                    createdAt: fish.recordedAt,
                    updatedAt: fish.recordedAt
                )
            },
            careRecords: careRecords.map { record in
                CloudCareRecord(
                    id: record.id,
                    userId: userId,
                    speciesId: record.speciesId,
                    recordedAt: record.recordedAt,
                    departuresAfter: record.departuresAfter,
                    earnedDrop: record.earnedDrop,
                    growthStageRawValue: record.growthStageRawValue,
                    completedGrowth: record.completedGrowth,
                    createdAt: record.recordedAt,
                    updatedAt: record.recordedAt
                )
            },
            aquariums: aquariums.map { aquarium in
                CloudAquarium(
                    id: aquarium.id,
                    userId: userId,
                    totalDepartures: aquarium.totalDepartures,
                    bonusFeedStock: aquarium.bonusFeedStock,
                    createdAt: aquarium.createdAt,
                    updatedAt: aquarium.updatedAt
                )
            },
            profiles: profiles.map { profile in
                CloudProfile(
                    id: profile.id,
                    userId: userId,
                    nickname: profile.nickname,
                    avatarEmoji: profile.avatarEmoji,
                    claimedAchievementRewardIds: profile.claimedAchievementRewardIds,
                    createdAt: profile.createdAt,
                    updatedAt: profile.createdAt
                )
            }
        )
    }

    func applyCloudSnapshot(_ snapshot: CloudSnapshot) {
        activeFishes = snapshot.activeFishes.map { row in
            ActiveFish(
                id: row.id,
                speciesId: row.speciesId,
                name: row.name,
                startedAt: row.startedAt,
                lastWateredAt: row.lastWateredAt,
                departures: row.departures,
                isCompleted: row.isCompleted
            )
        }.sorted { $0.startedAt > $1.startedAt }

        collectedFishes = snapshot.collectedFishes.map { row in
            CollectedFish(
                id: row.id,
                name: row.name,
                speciesId: row.speciesId,
                recordedAt: row.recordedAt,
                succeeded: row.succeeded,
                waterRatio: row.waterRatio
            )
        }.sorted { $0.recordedAt > $1.recordedAt }

        careRecords = snapshot.careRecords.map { row in
            FishCareRecord(
                id: row.id,
                speciesId: row.speciesId,
                recordedAt: row.recordedAt,
                departuresAfter: row.departuresAfter,
                earnedDrop: row.earnedDrop,
                growthStage: GrowthStage(rawValue: row.growthStageRawValue) ?? .egg,
                completedGrowth: row.completedGrowth
            )
        }.sorted { $0.recordedAt > $1.recordedAt }

        aquariums = snapshot.aquariums.map { row in
            Aquarium(
                id: row.id,
                totalDepartures: row.totalDepartures,
                bonusFeedStock: row.bonusFeedStock,
                createdAt: row.createdAt,
                updatedAt: row.updatedAt
            )
        }

        profiles = snapshot.profiles.map { row in
            UserProfile(
                id: row.id,
                nickname: row.nickname,
                avatarEmoji: row.avatarEmoji,
                createdAt: row.createdAt,
                claimedAchievementRewardIds: row.claimedAchievementRewardIds
            )
        }
        syncAchievementFeedRewards()
    }

    // MARK: - Local Save / Load

    private func loadFromLocal() throws {
        let defaults = UserDefaults.standard
        self.isDeveloperSupported = defaults.bool(forKey: "local_is_developer_supported")
        defaults.removeObject(forKey: "local_schedules")
        defaults.removeObject(forKey: "local_routine_items")

        // activeFishes
        if let activeFishesData = defaults.array(forKey: "local_active_fishes") as? [[String: Any]] {
            activeFishes = try activeFishesData.map { data in
                let id = data["id"] as? String ?? UUID().uuidString
                return try decodeActiveFish(id: id, data: data)
            }.sorted { $0.startedAt > $1.startedAt }
        }

        // collectedFishes
        if let collectedFishesData = defaults.array(forKey: "local_collected_fishes") as? [[String: Any]] {
            collectedFishes = try collectedFishesData.map { data in
                let id = data["id"] as? String ?? UUID().uuidString
                return try decodeCollectedFish(id: id, data: data)
            }.sorted { $0.recordedAt > $1.recordedAt }
        }

        // careRecords
        if let careRecordsData = defaults.array(forKey: "local_care_records") as? [[String: Any]] {
            careRecords = try careRecordsData.map { data in
                let id = data["id"] as? String ?? UUID().uuidString
                return try decodeCareRecord(id: id, data: data)
            }.sorted { $0.recordedAt > $1.recordedAt }
        }

        // aquariums
        if let aquariumsData = defaults.array(forKey: "local_aquariums") as? [[String: Any]] {
            aquariums = try aquariumsData.map { data in
                let id = data["id"] as? String ?? UUID().uuidString
                return try decodeAquarium(id: id, data: data)
            }
        }

        // profiles
        if let profilesData = defaults.array(forKey: "local_profiles") as? [[String: Any]] {
            profiles = try profilesData.map { data in
                let id = data["id"] as? String ?? UUID().uuidString
                return try decodeProfile(id: id, data: data)
            }
        }

        syncAchievementFeedRewards()
    }

    private func saveToLocal() throws {
        syncAchievementFeedRewards()
        let defaults = UserDefaults.standard
        guard activeAccountId == nil, storedCloudUserId() == nil else { return }
        defaults.set(isDeveloperSupported, forKey: "local_is_developer_supported")
        defaults.removeObject(forKey: "local_schedules")
        defaults.removeObject(forKey: "local_routine_items")

        defaults.set(activeFishes.map { encode(activeFish: $0) }, forKey: "local_active_fishes")
        defaults.set(collectedFishes.map { encode(collectedFish: $0) }, forKey: "local_collected_fishes")
        defaults.set(careRecords.map { encode(careRecord: $0) }, forKey: "local_care_records")
        defaults.set(aquariums.map { encode(aquarium: $0) }, forKey: "local_aquariums")
        defaults.set(profiles.map { encode(profile: $0) }, forKey: "local_profiles")
    }

    // MARK: - Developer Support

    func updateDeveloperSupportStatus(productId: String, originalTransactionId: String, purchasedAt: Date = .now) async {
        isDeveloperSupported = true
        let userId = activeAccountId ?? "unclaimed"
        if !pendingPurchases.contains(where: { $0.originalTransactionId == originalTransactionId }) {
            pendingPurchases.append(CloudPurchase(id: UUID(), userId: userId, productId: productId,
                                                 originalTransactionId: originalTransactionId,
                                                 purchasedAt: purchasedAt, createdAt: .now))
        }
        await saveAll()
    }

    // MARK: - Encoders

    private func encode(activeFish: ActiveFish) -> [String: Any] {
        var data: [String: Any] = [
            "id": activeFish.id.uuidString,
            "speciesId": activeFish.speciesId,
            "name": activeFish.name,
            "startedAt": activeFish.startedAt,
            "departures": activeFish.departures,
            "isCompleted": activeFish.isCompleted
        ]
        if let lastWateredAt = activeFish.lastWateredAt {
            data["lastWateredAt"] = lastWateredAt
        }
        return data
    }

    private func encode(collectedFish: CollectedFish) -> [String: Any] {
        [
            "id": collectedFish.id.uuidString,
            "name": collectedFish.name,
            "speciesId": collectedFish.speciesId,
            "recordedAt": collectedFish.recordedAt,
            "succeeded": collectedFish.succeeded,
            "waterRatio": collectedFish.waterRatio
        ]
    }

    private func encode(careRecord: FishCareRecord) -> [String: Any] {
        [
            "id": careRecord.id.uuidString,
            "speciesId": careRecord.speciesId,
            "recordedAt": careRecord.recordedAt,
            "departuresAfter": careRecord.departuresAfter,
            "earnedDrop": careRecord.earnedDrop,
            "growthStageRawValue": careRecord.growthStageRawValue,
            "completedGrowth": careRecord.completedGrowth
        ]
    }

    private func encode(aquarium: Aquarium) -> [String: Any] {
        [
            "id": aquarium.id.uuidString,
            "totalDepartures": aquarium.totalDepartures,
            "bonusFeedStock": aquarium.bonusFeedStock,
            "createdAt": aquarium.createdAt,
            "updatedAt": aquarium.updatedAt
        ]
    }

    private func encode(profile: UserProfile) -> [String: Any] {
        [
            "id": profile.id.uuidString,
            "nickname": profile.nickname,
            "avatarEmoji": profile.avatarEmoji,
            "createdAt": profile.createdAt,
            "claimedAchievementRewardIds": profile.claimedAchievementRewardIds
        ]
    }

    // MARK: - Decoders

    private func decodeActiveFish(id: String, data: [String: Any]) throws -> ActiveFish {
        ActiveFish(
            id: try uuid(id, label: "activeFish.id"),
            speciesId: string(data["speciesId"], default: FishSpecies.medaka.rawValue),
            name: string(data["name"], default: FishSpecies.medaka.displayName),
            startedAt: try date(data["startedAt"], label: "activeFish.startedAt"),
            lastWateredAt: optionalDate(data["lastWateredAt"]),
            departures: int(data["departures"], default: 0),
            isCompleted: bool(data["isCompleted"], default: false)
        )
    }

    private func decodeCollectedFish(id: String, data: [String: Any]) throws -> CollectedFish {
        CollectedFish(
            id: try uuid(id, label: "collectedFish.id"),
            name: string(data["name"], default: FishSpecies.medaka.displayName),
            speciesId: string(data["speciesId"], default: FishSpecies.medaka.rawValue),
            recordedAt: try date(data["recordedAt"], label: "collectedFish.recordedAt"),
            succeeded: bool(data["succeeded"], default: false),
            waterRatio: double(data["waterRatio"], default: 0)
        )
    }

    private func decodeCareRecord(id: String, data: [String: Any]) throws -> FishCareRecord {
        FishCareRecord(
            id: try uuid(id, label: "careRecord.id"),
            speciesId: string(data["speciesId"], default: FishSpecies.medaka.rawValue),
            recordedAt: try date(data["recordedAt"], label: "careRecord.recordedAt"),
            departuresAfter: int(data["departuresAfter"], default: 0),
            earnedDrop: bool(data["earnedDrop"], default: true),
            growthStage: GrowthStage(rawValue: string(data["growthStageRawValue"], default: GrowthStage.egg.rawValue)) ?? .egg,
            completedGrowth: bool(data["completedGrowth"], default: false)
        )
    }

    private func decodeAquarium(id: String, data: [String: Any]) throws -> Aquarium {
        Aquarium(
            id: try uuid(id, label: "aquarium.id"),
            totalDepartures: int(data["totalDepartures"], default: 0),
            bonusFeedStock: int(data["bonusFeedStock"], default: 0),
            createdAt: try date(data["createdAt"], label: "aquarium.createdAt"),
            updatedAt: try date(data["updatedAt"], label: "aquarium.updatedAt")
        )
    }

    private func decodeProfile(id: String, data: [String: Any]) throws -> UserProfile {
        UserProfile(
            id: try uuid(id, label: "profile.id"),
            nickname: string(data["nickname"], default: L10n.Profile.defaultNickname),
            avatarEmoji: string(data["avatarEmoji"], default: "🐟"),
            createdAt: try date(data["createdAt"], label: "profile.createdAt"),
            claimedAchievementRewardIds: stringArray(data["claimedAchievementRewardIds"])
        )
    }

    // MARK: - Value helpers

    private func uuid(_ value: String, label: String) throws -> UUID {
        guard let uuid = UUID(uuidString: value) else {
            throw AppDataStoreError.invalidLocalData(label)
        }
        return uuid
    }

    private func string(_ value: Any?, default defaultValue: String) -> String {
        value as? String ?? defaultValue
    }

    private func stringArray(_ value: Any?) -> [String] {
        value as? [String] ?? []
    }

    private func bool(_ value: Any?, default defaultValue: Bool) -> Bool {
        value as? Bool ?? defaultValue
    }

    private func int(_ value: Any?, default defaultValue: Int) -> Int {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        return defaultValue
    }

    private func double(_ value: Any?, default defaultValue: Double) -> Double {
        if let double = value as? Double { return double }
        if let number = value as? NSNumber { return number.doubleValue }
        return defaultValue
    }

    private func date(_ value: Any?, label: String) throws -> Date {
        if let date = optionalDate(value) { return date }
        throw AppDataStoreError.invalidLocalData(label)
    }

    private func optionalDate(_ value: Any?) -> Date? {
        if value is NSNull { return nil }
        if let date = value as? Date { return date }
        if let seconds = value as? TimeInterval { return Date(timeIntervalSince1970: seconds) }
        if let number = value as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        return nil
    }

    private func currentCloudUserId() async -> String? {
        do {
            return try await cloudUserIdProvider()
        } catch {
            return nil
        }
    }

    private func storedCloudUserId() -> String? {
        guard let raw = UserDefaults.standard.string(forKey: cloudUserIdDefaultsKey) else { return nil }
        return UUID(uuidString: raw)?.uuidString.lowercased() ?? raw
    }

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }
}
