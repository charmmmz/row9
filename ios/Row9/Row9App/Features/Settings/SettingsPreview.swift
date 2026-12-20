#if DEBUG
import SwiftUI

#Preview {
    let store = VolatileCredentialStore()
    let sessionStore = SessionStore(credentialStore: store)
    try? store.save(
        StoredCredentials(
            serverURL: URL(string: "https://nas.example.com")!,
            token: "token",
            apiKey: "api-key",
            username: "admin"
        )
    )
    try? sessionStore.restore()

    return SettingsView(api: PreviewSettingsAPI()).environment(sessionStore)
}

private struct PreviewSettingsAPI: SettingsAPI {
    func fetchMobileSettings() async throws -> MobileSettingsResponse {
        MobileSettingsResponse(
            code: 0,
            success: true,
            message: nil,
            settings: MobileSettings(
                serviceStatus: [
                    MobileServiceStatus(id: "downloader.qbittorrent", group: "downloaders", name: "Qbittorrent", subtitle: "127.0.0.1:8080", configured: true, testCommand: ""),
                    MobileServiceStatus(id: "indexer.jackett", group: "indexers", name: "Jackett", subtitle: "http://127.0.0.1:9117", configured: false, testCommand: "")
                ],
                downloadSettings: [
                    MobileDownloadSetting(id: "1", name: "Movies", downloader: "Qbittorrent", category: "movie", isDefault: true),
                    MobileDownloadSetting(id: "2", name: "Shows", downloader: "Transmission", category: "tv", isDefault: false)
                ],
                notificationClients: [
                    MobileNotificationClient(id: "7", name: "TG", type: "telegram", typeName: "Telegram", enabled: true, interactive: false, switchCount: 4)
                ],
                mobilePush: MobilePushSettings(
                    enabled: true,
                    pushAvailable: true,
                    bundleID: "com.charm.row9",
                    environment: "development",
                    completionNotificationsEnabled: true,
                    liveActivityUpdatesEnabled: true,
                    pollIntervalSeconds: 15, deviceAllowed: true
                ),
                externalServices: [
                    MobileExternalService(id: "trakt", name: "Trakt", configured: true, authorized: true),
                    MobileExternalService(id: "douban", name: "豆瓣", configured: true, authorized: false),
                    MobileExternalService(id: "mdblist", name: "MDBList", configured: false, authorized: false)
                ]
            )
        )
    }

    func testConfig(command: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setDefaultDownloadSetting(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setMessageClientEnabled(id: String, type: String, enabled: Bool) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setMobilePushPreference(_ preference: MobilePushPreference, enabled: Bool) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }
}
#endif
