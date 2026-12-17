import SwiftUI

@main
struct DewTimeApp: App {
    @State private var dataStore: AppDataStore
    private let connectivity = CloudConnectivityMonitor()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        CloudBackendConfiguration.configure()
        #if DEBUG
        _dataStore = State(initialValue: AppDataStore(enableCloudSync: ProcessInfo.processInfo.arguments.contains("--screen-audit") ? false : nil))
        #else
        _dataStore = State(initialValue: AppDataStore())
        #endif
    }
    @State private var deepLinkRouter = QuickTimerDeepLinkRouter()
    @State private var isDataReady = false
    @State private var isShellReady = false
    @State private var showLaunchOverlay = true
    @AppStorage(AppPreferences.Key.appTheme.rawValue) private var appTheme = AppTheme.system.rawValue
    @AppStorage(AppPreferences.Key.appLanguage.rawValue) private var appLanguageRaw = AppLanguage.system.rawValue

    #if DEBUG
    @State private var verifyApple = ProcessInfo.processInfo.arguments.contains("--firebase-device-qa")
    #endif

    private var isLaunchReady: Bool {
        isDataReady && isShellReady
    }

    private var colorScheme: ColorScheme? {
        switch AppTheme(rawValue: appTheme) {
        case .light: return .light
        case .dark: return .dark
        default: return nil
        }
    }

    private var activeLocale: Locale {
        LocalizationManager.shared.locale
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if isDataReady {
                    ContentView()
                        .environment(dataStore)
                        .environment(deepLinkRouter)
                        #if DEBUG
                        .sheet(isPresented: $verifyApple) {
                            NavigationStack { AccountRegistrationView().environment(dataStore) }
                        }
                        #endif
                        .preferredColorScheme(colorScheme)
                        .environment(\.locale, activeLocale)
                        .id(appLanguageRaw)
                        .onOpenURL { url in
                            deepLinkRouter.handle(url)
                        }
                        .onAppear {
                            LocalizationManager.shared.language = AppLanguage(rawValue: appLanguageRaw) ?? .system
                        }
                        .task {
                            await Task.yield()
                            isShellReady = true
                        }
                }

                if showLaunchOverlay {
                    AppLaunchLoadingView(
                        bootstrapComplete: isLaunchReady,
                        onDismissed: {
                            showLaunchOverlay = false
                            NotificationScheduler.requestPermission()
                        }
                    )
                    .zIndex(1)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && isDataReady { Task { await dataStore.syncFromCloud() } }
            }
            .task {
                await runBootstrap()
            }
        }
    }

    @MainActor
    private func runBootstrap() async {
        #if DEBUG
        if CloudBackendConfiguration.checksMigration {
            await AuthService.shared.checkMigration()
            return
        }
        #endif
        await dataStore.loadLocalCache()
        isDataReady = true
        connectivity.start { await dataStore.syncFromCloud() }
        Task {
            await dataStore.syncFromCloud()
        }
    }
}
