import SwiftUI
import AuthenticationServices

struct DataManagementView: View {
    @Environment(AppDataStore.self) private var store

    @State private var showResetAllConfirm = false
    @State private var showResetAquariumConfirm = false
    @State private var saveError: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsSectionHeader(
                            title: L10n.DataManagement.saveStatus,
                            caption: L10n.DataManagement.saveStatusCaption,
                            systemImage: "externaldrive.fill",
                            tint: .teal
                        )

                        if store.isSaving || store.isLoading {
                            HStack(spacing: 12) {
                                ProgressView()
                                Text(store.isLoading ? L10n.DataManagement.loading : L10n.DataManagement.saving)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            HStack(spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Text(L10n.DataManagement.savedLocally)
                                    .font(.subheadline.weight(.medium))
                            }
                        }

                        if let message = store.errorMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }

                SettingsCard {
                    VStack(alignment: .leading, spacing: 16) {
                        SettingsSectionHeader(
                            title: L10n.DataManagement.partialReset,
                            caption: L10n.DataManagement.partialResetCaption,
                            systemImage: "arrow.counterclockwise",
                            tint: .orange
                        )

                        resetButton(
                            title: L10n.DataManagement.resetAquarium,
                            subtitle: L10n.DataManagement.resetAquariumSubtitle,
                            systemImage: "fish.fill"
                        ) {
                            showResetAquariumConfirm = true
                        }
                    }
                }

                SettingsCard(borderColor: .red) {
                    VStack(alignment: .leading, spacing: 16) {
                        SettingsSectionHeader(
                            title: L10n.DataManagement.dangerousOps,
                            caption: L10n.DataManagement.dangerousOpsCaption,
                            systemImage: "exclamationmark.triangle.fill",
                            tint: .red
                        )

                        Button {
                            showResetAllConfirm = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "trash.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.red)
                                    .frame(width: 40, height: 40)
                                    .background(Color.red.opacity(0.12), in: Circle())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.DataManagement.resetAll)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(L10n.DataManagement.resetAllSubtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if CloudBackendConfiguration.usesFirebase {
                    if AuthService.shared.deletionStates.values.contains(true) {
                        Text(L10n.Deletion.deviceCompleted).font(.subheadline)
                    }
                    NavigationLink {
                        DeletionRequestView(uid: AuthService.shared.currentUser?.id ?? "")
                    } label: {
                        HStack {
                            Text(L10n.Deletion.title)
                            Spacer()
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .foregroundStyle(.red)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .navigationTitle(L10n.DataManagement.title)
        .navigationBarTitleDisplayMode(.inline)
        .dewAppBackground()
        .alert(
            L10n.Common.saveError,
            isPresented: Binding(get: { saveError != nil }, set: { _ in saveError = nil })
        ) {
            Button(L10n.Common.ok, role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .confirmationDialog(
            L10n.DataManagement.resetAquariumConfirm,
            isPresented: $showResetAquariumConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.DataManagement.resetButton, role: .destructive) { resetAquarium() }
            Button(L10n.Common.cancel, role: .cancel) {}
        } message: {
            Text(L10n.DataManagement.resetAquariumMessage)
        }
        .confirmationDialog(
            L10n.DataManagement.resetAllConfirm,
            isPresented: $showResetAllConfirm,
            titleVisibility: .visible
        ) {
            Button(L10n.DataManagement.resetAllButton, role: .destructive) { resetAll() }
            Button(L10n.Common.cancel, role: .cancel) {}
        } message: {
            Text(L10n.DataManagement.resetAllMessage)
        }
    }

    private func resetButton(
        title: String,
        subtitle: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SettingsNavigationRow(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                iconTint: .orange,
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private func resetAquarium() {
        Task { await store.resetAquarium() }
    }

    private func resetAll() {
        Task { await store.resetAll() }
    }
}

#Preview {
    NavigationStack {
        DataManagementView()
    }
    .environment(AppDataStore())
}

private struct DeletionRequestView: View {
    @State private var uid: String
    @State private var password = ""
    @State private var nonce = ""
    @State private var busy = false
    @State private var confirmation = false
    @State private var error: String?
    @State private var authorizationCode: String?
    @State private var revokeFailed = false
    @Environment(\.colorScheme) private var scheme
    private let auth = AuthService.shared

    init(uid: String) {
        // 画面を開いた時点の本人に限定し、処理途中のアカウント切替を拒否する。
        _uid = State(initialValue: uid)
    }

    var body: some View {
        Form {
            if let receipt = auth.deletionReceipt(for: uid) {
                Section(L10n.Deletion.received) {
                    Text(auth.deletionStates[uid] == true ? L10n.Deletion.completed : L10n.Deletion.pending)
                    if revokeFailed { Text(L10n.Deletion.revoke) }
                    Button(L10n.Deletion.refresh) {
                        busy = true
                        error = nil
                        Task {
                            defer { busy = false }
                            do { try await auth.refreshDeletion(uid, receipt: receipt) }
                            catch { self.error = L10n.Deletion.statusError }
                        }
                    }.disabled(busy)
                    if let error { Text(error).foregroundStyle(.red) }
                }
            } else {
                Section { Text(L10n.Deletion.scope) }
                Section(L10n.Deletion.verify) {
                    switch auth.deletionProof(for: uid) {
                    case .apple:
                        SignInWithAppleButton(.continue) { request in
                            nonce = auth.generateNonceString()
                            request.nonce = auth.sha256(nonce)
                        } onCompletion: { result in
                            guard case .success(let authorization) = result,
                                  let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                                  let data = credential.identityToken,
                                  let token = String(data: data, encoding: .utf8) else {
                                error = L10n.Deletion.verifyError
                                return
                            }
                            guard let code = credential.authorizationCode,
                                  let value = String(data: code, encoding: .utf8) else {
                                error = L10n.Deletion.verifyError
                                return
                            }
                            authorizationCode = value
                            verify(token: token)
                        }
                        .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                        .frame(height: 48)
                    case let .password(email):
                        Text(email)
                        SecureField(L10n.Deletion.password, text: $password).textContentType(.password)
                        Button(L10n.Deletion.verify) { verify() }.disabled(password.isEmpty)
                    case .guest:
                        Text(L10n.Deletion.guest)
                        Button(L10n.Deletion.review) { verify() }
                    case nil:
                        Text(L10n.Deletion.unavailable)
                    }
                }
                .disabled(busy)
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(L10n.Deletion.title)
        .navigationBarTitleDisplayMode(.inline)
        .alert(L10n.Deletion.confirm, isPresented: $confirmation) {
            Button(L10n.Common.cancel, role: .cancel) { authorizationCode = nil }
            Button(L10n.Deletion.submit, role: .destructive) {
                busy = true
                Task {
                    defer { busy = false }
                    defer { authorizationCode = nil }
                    do {
                        _ = try await auth.requestAccountDeletion(for: uid)
                        if let code = authorizationCode {
                            do { try await auth.revokeAppleAccess(code) }
                            catch { revokeFailed = true }
                        }
                    }
                    catch { self.error = L10n.Deletion.submitError }
                }
            }
        } message: { Text(L10n.Deletion.scope) }
    }

    private func verify(token: String = "") {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false; password = ""; nonce = "" }
            do {
                try await auth.verifyDeletionOwner(uid, password: password, appleToken: token, nonce: nonce)
                confirmation = true
            } catch { self.error = L10n.Deletion.verifyError }
        }
    }
}
