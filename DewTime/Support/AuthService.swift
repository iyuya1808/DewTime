import Foundation
import Observation
import Supabase
import CryptoKit
import FirebaseAuth
import FirebaseFunctions

struct AuthenticatedUser {
    let id: String
    let email: String?
    let isAnonymous: Bool
    init(_ user: Supabase.User) {
        id = user.id.uuidString.lowercased(); email = user.email; isAnonymous = user.isAnonymous
    }
    init(_ user: FirebaseAuth.User) {
        id = user.uid; email = user.email
        isAnonymous = user.isAnonymous || user.providerData.isEmpty
    }
}

@Observable
@MainActor
final class AuthService {
    static let shared = AuthService()
    
    var currentUser: AuthenticatedUser?
    var isAnonymous = false
    var isProcessing = false
    var errorMessage: String?
    
    private let supabase = SupabaseManager.shared.client
    private var signingOut = false
    var isLocalAnonymousSession: Bool {
        if CloudBackendConfiguration.usesFirebase { return Auth.auth().currentUser?.isAnonymous == true }
        return supabase.auth.currentSession?.user.isAnonymous == true
    }
    var localSessionId: String? {
        if signingOut { return nil }
        if CloudBackendConfiguration.usesFirebase {
            if let uid = Auth.auth().currentUser?.uid { return uid }
            guard CloudBackendConfiguration.canUseLegacyAuthentication,
                  !UserDefaults.standard.bool(forKey: "dewtime_did_sign_out") else { return nil }
        }
        return supabase.auth.currentSession?.user.id.uuidString.lowercased()
    }
    private var authenticationTask: Task<AuthenticatedUser, Error>?

    private(set) var deletionStates = [String: Bool]()
    private var firebaseListener: AuthStateDidChangeListenerHandle?
    init() {
        if CloudBackendConfiguration.usesFirebase {
            Task { [weak self] in
                let requests = UserDefaults.standard.dictionary(forKey: "deletionReceipts") as? [String: String] ?? [:]
                for (uid, id) in requests { try? await self?.refreshDeletion(uid, receipt: id) }
            }
            firebaseListener = Auth.auth().addStateDidChangeListener { [weak self] _, _ in
                Task { @MainActor in
                    // A queued notification must not restore an account that has since signed out.
                    self?.currentUser = Auth.auth().currentUser.map(AuthenticatedUser.init)
                    self?.isAnonymous = self?.currentUser?.isAnonymous ?? false
                }
            }
        } else {
            Task {
                for await state in supabase.auth.authStateChanges {
                    currentUser = state.session.map { AuthenticatedUser($0.user) }
                    isAnonymous = currentUser?.isAnonymous ?? false
                }
            }
        }
    }
    /// ① アカウントなしで利用開始する（匿名サインイン）
    func signInAnonymously() async {
        if CloudBackendConfiguration.usesFirebase {
            await runFirebaseAction { _ = try await self.ensureFirebaseUser() }; return
        }
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        
        do {
            let session = try await supabase.auth.signInAnonymously()
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = true
        } catch {
            self.errorMessage = L10n.Auth.anonymousSignInFailed(error.localizedDescription)
        }
        isProcessing = false
    }

    /// クラウドデータ同期前に、既存セッションまたは匿名ログイン済みユーザーを確保する。
    func ensureAuthenticated() async throws -> AuthenticatedUser {
        guard !signingOut else { throw CloudDataError.unauthenticated }
        if CloudBackendConfiguration.usesFirebase {
            if let user = Auth.auth().currentUser {
                let mapped = AuthenticatedUser(user)
                currentUser = mapped; isAnonymous = mapped.isAnonymous
                return mapped
            }
            if let authenticationTask { return try await authenticationTask.value }
            let task = Task { @MainActor in try await self.ensureFirebaseUser() }
            authenticationTask = task
            defer { authenticationTask = nil }
            return try await task.value
        }
        if let currentUser { return currentUser }

        if let session = supabase.auth.currentSession {
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = session.user.isAnonymous
            return AuthenticatedUser(session.user)
        }

        if let authenticationTask {
            return try await authenticationTask.value
        }

        let task = Task { @MainActor in
            try await self.signInAnonymouslyForUser()
        }
        authenticationTask = task
        defer { authenticationTask = nil }
        return try await task.value
    }

    func ensureAuthenticatedUserId() async throws -> String {
        try await ensureAuthenticated().id
    }
    
    /// ② 匿名アカウントからメール・パスワードの正式アカウントにアップグレードする
    func signUpWithEmail(email: String, password: String) async {
        if CloudBackendConfiguration.usesFirebase {
            await runFirebaseAction {
                _ = try await self.ensureFirebaseUser()
                guard let user = Auth.auth().currentUser else { throw CloudDataError.unauthenticated }
                _ = try await user.link(with: EmailAuthProvider.credential(withEmail: email, password: password))
            }; return
        }
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        
        do {
            let attributes = UserAttributes(email: email, password: password)
            _ = try await supabase.auth.update(user: attributes)
            
        } catch {
            self.errorMessage = L10n.Auth.signUpFailed(error.localizedDescription)
        }
        isProcessing = false
    }
    
    /// ③ 登録済みのメールアドレスとパスワードでサインインする
    func signInWithEmail(email: String, password: String) async {
        if CloudBackendConfiguration.usesFirebase {
            await runFirebaseAction {
                do { _ = try await Auth.auth().signIn(withEmail: email, password: password) }
                catch {
                    guard CloudBackendConfiguration.canUseLegacyAuthentication else { throw error }
                    // Legacy users can prove ownership using their existing Supabase credentials.
                    let session = try await self.supabase.auth.signIn(email: email, password: password)
                    try await self.migrateLegacySession(session)
                }
            }; return
        }
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        
        do {
            let session = try await supabase.auth.signIn(email: email, password: password)
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = false
        } catch {
            self.errorMessage = L10n.Auth.signInFailed(error.localizedDescription)
        }
        isProcessing = false
    }
    
    /// ③ Apple ID を使ってサインインまたは匿名アカウントをアップグレードする
    func signInWithApple(idToken: String, nonce: String) async {
        if CloudBackendConfiguration.usesFirebase {
            await runFirebaseAction {
                _ = try await self.ensureFirebaseUser()
                let credential = OAuthProvider.appleCredential(withIDToken: idToken, rawNonce: nonce, fullName: nil)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--firebase-device-qa") {
                    guard let existing = Auth.auth().currentUser,
                          existing.providerData.contains(where: { $0.providerID == "apple.com" }) else {
                        throw CloudDataError.unauthenticated
                    }
                    let result = try await existing.reauthenticate(with: credential)
                    guard result.user.uid == existing.uid else { throw CloudDataError.unauthenticated }
                    try Data("verified".utf8).write(to: URL.cachesDirectory.appendingPathComponent("apple-qa.txt"), options: .atomic)
                    return
                }
                #endif
                if self.currentUser?.isAnonymous == true, let user = Auth.auth().currentUser {
                    do { _ = try await user.link(with: credential) }
                    catch {
                        let authError = error as NSError
                        guard AuthErrorCode(rawValue: authError.code) == .credentialAlreadyInUse,
                              let updated = authError.userInfo[AuthErrors.userInfoUpdatedCredentialKey] as? AuthCredential else { throw error }
                        // Existing Apple accounts retain their imported UID. Guest data stays in its own cache.
                        _ = try await Auth.auth().signIn(with: updated)
                    }
                } else { _ = try await Auth.auth().signIn(with: credential) }
            }; return
        }
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        
        do {
            let credentials = OpenIDConnectCredentials(
                provider: .apple,
                idToken: idToken,
                accessToken: nil,
                nonce: nonce
            )
            let session = try await supabase.auth.signInWithIdToken(credentials: credentials)
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = false
        } catch {
            self.errorMessage = L10n.Auth.appleSignInFailed(error.localizedDescription)
        }
        isProcessing = false
    }
    
    /// ④ アカウントからサインアウトし、新しい匿名アカウントを作成する
    func signOut(onSignedOut: () -> Void = {}) async {
        guard !isProcessing, !signingOut else { return }
        signingOut = true
        defer { signingOut = false }
        if CloudBackendConfiguration.usesFirebase {
            await runFirebaseAction {
                try Auth.auth().signOut()
                UserDefaults.standard.set(true, forKey: "dewtime_did_sign_out")
                self.currentUser = nil
                onSignedOut()
                if CloudBackendConfiguration.canUseLegacyAuthentication, self.supabase.auth.currentSession != nil {
                    do { try await self.supabase.auth.signOut(scope: .local) }
                    catch {
                        // Supabase clears local credentials before requesting server revocation.
                        // A network failure after that must not keep the old identity visible.
                        guard self.supabase.auth.currentSession == nil else { throw error }
                    }
                }
                let result = try await Auth.auth().signInAnonymously()
                self.currentUser = AuthenticatedUser(result.user)
            }; return
        }
        guard !isProcessing else { return }
        isProcessing = true
        errorMessage = nil
        
        do {
            try await supabase.auth.signOut()
            currentUser = nil
            onSignedOut()
            let session = try await supabase.auth.signInAnonymously()
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = true
        } catch {
            self.errorMessage = L10n.Auth.signOutFailed(error.localizedDescription)
        }
        isProcessing = false
    }
    
    private func runFirebaseAction(_ action: () async throws -> Void) async {
        guard !isProcessing else { return }
        isProcessing = true; errorMessage = nil
        defer {
            currentUser = Auth.auth().currentUser.map(AuthenticatedUser.init)
            isAnonymous = currentUser?.isAnonymous ?? false
            isProcessing = false
        }
        do {
            try await action()
        } catch { errorMessage = L10n.Auth.signInFailed(error.localizedDescription) }
    }

    private func ensureFirebaseUser() async throws -> AuthenticatedUser {
        if let user = Auth.auth().currentUser {
            let mapped = AuthenticatedUser(user)
            currentUser = mapped; isAnonymous = mapped.isAnonymous
            return mapped
        }
        if CloudBackendConfiguration.canUseLegacyAuthentication, !UserDefaults.standard.bool(forKey: "dewtime_did_sign_out"), supabase.auth.currentSession != nil {
            // Refresh, rather than minting a new user when a legacy session expires.
            let session = try await supabase.auth.session
            try await migrateLegacySession(session)
        } else {
            let result = try await Auth.auth().signInAnonymously()
            currentUser = AuthenticatedUser(result.user)
        }
        guard let user = Auth.auth().currentUser else { throw CloudDataError.unauthenticated }
        currentUser = AuthenticatedUser(user); isAnonymous = currentUser!.isAnonymous
        return currentUser!
    }

    #if DEBUG
    // 既存セッションのみ検証し、新規登録・ローカルキャッシュの反映・クラウド保存は行わない。
    func checkMigration() async {
        guard CloudBackendConfiguration.checksMigration else { return }
        let file = URL.cachesDirectory.appendingPathComponent("migration-check.txt")
        func report(_ status: String) {
            try? Data(status.utf8).write(to: file, options: .atomic)
        }
        var stage = "session"
        report("started")
        do {
            guard supabase.auth.currentSession != nil else { report("no-session"); return }
            let session = try await supabase.auth.session
            let id = session.user.id.uuidString.lowercased()
            if let current = Auth.auth().currentUser, current.uid != id {
                report("different-account"); return
            }
            stage = "legacy-read"
            let original = try await SupabaseDataService.shared.loadAll(userId: id)
            stage = "exchange"
            try await migrateLegacySession(session)
            guard Auth.auth().currentUser?.uid == id else { report("uid-mismatch"); return }
            stage = "firebase-read"
            let migrated = try await FirebaseCloudDataService.shared.loadAll(userId: id)
            stage = "purchases"
            let before = try await SupabaseDataService.shared.loadPurchases(userId: id)
            let after = try await FirebaseCloudDataService.shared.loadPurchases(userId: id)
            // 両サービスの返却順は異なるので、同じIDの行同士で比較する。
            func same<T: Identifiable & Equatable & Encodable>(_ a: [T], _ b: [T]) -> String where T.ID == UUID {
                let left = a.sorted { $0.id < $1.id }
                let right = b.sorted { $0.id < $1.id }
                if left == right { return "exact" }
                guard left.map(\.id) == right.map(\.id) else { return "ids" }
                // 旧版の日時はマイクロ秒、取込時の Date.parse はミリ秒まで保持する。
                func rows(_ values: [T]) throws -> [[String: Any]] {
                    let json = JSONEncoder()
                    json.dateEncodingStrategy = .secondsSince1970
                    guard let rows = try JSONSerialization.jsonObject(with: json.encode(values)) as? [[String: Any]] else { throw CloudDataError.unauthenticated }
                    return rows
                }
                do {
                    var changed = Set<String>()
                    for (x, y) in zip(try rows(left), try rows(right)) {
                        for key in Set(x.keys).union(y.keys) {
                            guard let l = x[key] as? NSObject, let r = y[key] as? NSObject else {
                                changed.insert(key); continue
                            }
                            if l.isEqual(r) { continue }
                            if ["created_at","updated_at","started_at","last_watered_at","recorded_at"].contains(key),
                               let t = l as? NSNumber, let u = r as? NSNumber,
                               abs(t.doubleValue - u.doubleValue) < 0.001 { continue }
                            changed.insert(key)
                        }
                    }
                    return changed.isEmpty ? "sub-ms" : changed.sorted().joined(separator: ",")
                } catch { return "encoding-error" }
            }
            let checks = [
                "active": same(original.activeFishes, migrated.activeFishes),
                "collected": same(original.collectedFishes, migrated.collectedFishes),
                "care": same(original.careRecords, migrated.careRecords),
                "aquariums": same(original.aquariums, migrated.aquariums),
                "profiles": same(original.profiles, migrated.profiles),
                "purchases": same(before, after)
            ]
            report("uid-ok " + checks.keys.sorted().map { "\($0)=\(checks[$0] ?? "unknown")" }.joined(separator: " "))
        } catch {
            report("\(stage) error=\((error as NSError).code)")
        }
    }
    #endif

    private func migrateLegacySession(_ session: Session) async throws {
        let result = try await Functions.functions(region: "asia-northeast1")
            .httpsCallable("exchangeLegacySession").call(["accessToken": session.accessToken])
        guard let data = result.data as? [String: Any], let token = data["token"] as? String,
              data["uid"] as? String == session.user.id.uuidString.lowercased() else {
            throw CloudDataError.unauthenticated
        }
        _ = try await Auth.auth().signIn(withCustomToken: token)
    }

    // MARK: - Nonce & SHA256 Helpers
    
    func generateNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let err = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        if err != errSecSuccess {
            fatalError("Unable to generate input bytes: \(err)")
        }

        let charset: [Character] =
            Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._~")

        let nonce = randomBytes.map { byte in
            charset[Int(byte) % charset.count]
        }

        return String(nonce)
    }

    func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        let hashString = hashedData.compactMap {
            String(format: "%02x", $0)
        }.joined()
        return hashString
    }

    private func signInAnonymouslyForUser() async throws -> AuthenticatedUser {
        guard !isProcessing else {
            throw CloudDataError.unauthenticated
        }
        isProcessing = true
        errorMessage = nil
        defer { isProcessing = false }

        do {
            let session = try await supabase.auth.signInAnonymously()
            self.currentUser = AuthenticatedUser(session.user)
            self.isAnonymous = true
            return AuthenticatedUser(session.user)
        } catch {
            self.errorMessage = L10n.Auth.anonymousSignInFailed(error.localizedDescription)
            throw error
        }
    }
}

extension AuthService {
    enum DeletionProof {
        case apple
        case password(String)
        case guest
    }

    func deletionProof(for uid: String) -> DeletionProof? {
        guard CloudBackendConfiguration.usesFirebase,
              let user = Auth.auth().currentUser, user.uid == uid, currentUser?.id == uid else { return nil }
        let providers = user.providerData.map(\.providerID)
        if providers.contains("apple.com") { return .apple }
        if providers.contains("password"), let email = user.email { return .password(email) }
        if providers.isEmpty && user.email == nil { return .guest }
        return nil
    }

    func verifyDeletionOwner(_ uid: String, password: String = "", appleToken: String = "", nonce: String = "") async throws {
        guard let proof = deletionProof(for: uid), let user = Auth.auth().currentUser,
              user.uid == uid else { throw CloudDataError.unauthenticated }
        let credential: AuthCredential
        switch proof {
        case .guest: return
        case .apple:
            guard !appleToken.isEmpty, !nonce.isEmpty else { throw CloudDataError.unauthenticated }
            credential = OAuthProvider.appleCredential(withIDToken: appleToken, rawNonce: nonce, fullName: nil)
        case let .password(email):
            guard !password.isEmpty else { throw CloudDataError.unauthenticated }
            credential = EmailAuthProvider.credential(withEmail: email, password: password)
        }
        let result = try await user.reauthenticate(with: credential)
        guard result.user.uid == uid else { throw CloudDataError.unauthenticated }
    }

    func requestAccountDeletion(for uid: String) async throws -> String {
        guard deletionProof(for: uid) != nil, let user = Auth.auth().currentUser, user.uid == uid else {
            throw CloudDataError.unauthenticated
        }
        _ = try await user.getIDToken(forcingRefresh: true)
        guard Auth.auth().currentUser?.uid == uid else { throw CloudDataError.unauthenticated }
        let result = try await Functions.functions(region: "asia-northeast1")
            .httpsCallable("requestAccountDeletion").call([String: String]())
        guard let response = result.data as? [String: Any], response["status"] as? String == "pending",
              let id = response["requestId"] as? String, !id.isEmpty else { throw CloudDataError.unauthenticated }
        var requests = UserDefaults.standard.dictionary(forKey: "deletionReceipts") as? [String: String] ?? [:]
        requests[uid] = id
        UserDefaults.standard.set(requests, forKey: "deletionReceipts")
        deletionStates[uid] = false
        return id
    }

    func deletionReceipt(for uid: String) -> String? {
        UserDefaults.standard.dictionary(forKey: "deletionReceipts")?[uid] as? String
    }

    func refreshDeletion(_ uid: String, receipt: String) async throws {
        let result = try await Functions.functions(region: "asia-northeast1")
            .httpsCallable("getAccountDeletionStatus").call(["requestId": receipt])
        guard let response = result.data as? [String: Any],
              let status = response["status"] as? String,
              ["completed", "pending"].contains(status) else { throw CloudDataError.unauthenticated }
        deletionStates[uid] = status == "completed"
    }

    func revokeAppleAccess(_ code: String) async throws {
        try await Auth.auth().revokeToken(withAuthorizationCode: code)
    }
}
