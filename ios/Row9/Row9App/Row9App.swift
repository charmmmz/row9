import SwiftUI

@main
struct Row9App: App {
    @State private var sessionStore = SessionStoreFactory.current
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(MobilePushAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            AppRootView()
                .environment(sessionStore)
                .onAppear { try? sessionStore.restore() }
                .onChange(of: scenePhase) { _, phase in
                    // A background launch before the first unlock can temporarily
                    // prevent Keychain access. Retry when the device becomes active.
                    if phase == .active { try? sessionStore.restore() }
                }
                .task(id: sessionStore.isAuthenticated ? sessionStore.workspaceID : nil) {
                    await configurePushRegistration()
                }
        }
        .commands { WorkspaceCommands() }
    }

    @MainActor
    private func configurePushRegistration() async {
        guard let apiClient = sessionStore.apiClient else {
            return
        }
        appDelegate.apiProvider = { sessionStore.apiClient }
        await MobilePushRegistrar(api: apiClient).requestAuthorizationAndRegisterForRemoteNotifications()
    }
}
