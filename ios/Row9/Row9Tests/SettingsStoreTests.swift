import XCTest
@testable import Row9

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testSharedCredentialsOnlySubmitOneServiceAndDisplayedVersion() throws {
        let payload = Data("""
        {"wish":{"configured":true,"enabled":false},
         "services":{"mdblist":{"configured":true,"version":"one"},
                     "assrt":{"configured":true,"active":false,"version":"two"}}}
        """.utf8)
        let links = try JSONDecoder().decode(AccountLinks.self, from: payload)
        XCTAssertEqual(links.wish?.value, "已关闭")
        XCTAssertEqual(links.services?["assrt"]?.active, false)
        let service = try XCTUnwrap(links.services?["mdblist"])
        XCTAssertNil(service.replacement(for: .mdblist, value: "  "))
        XCTAssertNil(service.replacement(for: .mdblist, value: "two keys"))
        let body = try XCTUnwrap(service.replacement(for: .mdblist, value: " demo "))
        XCTAssertEqual(Set(body.keys), ["action", "service", "confirm", "version", "value"])
        XCTAssertEqual(body["service"] as? String, "mdblist")
        XCTAssertEqual(body["version"] as? String, "one")
        XCTAssertEqual(body["value"] as? String, "demo")
        XCTAssertEqual(body["confirm"] as? Bool, true)
    }

    func testAccountLinksRestrictAssignmentsToAvailableAccounts() throws {
        let payload = Data("""
        {"media":{"server":"emby","bound":true,"enabled":true,"name":"客厅","current":"one","revision":"v2",
                  "choices":[{"id":"one","name":"客厅"},{"id":"two","name":"卧室"}]},
         "trakt":{"configured":true,"connected":false,"partial":true}}
        """.utf8)
        let links = try JSONDecoder().decode(AccountLinks.self, from: payload)
        let media = try XCTUnwrap(links.media)
        XCTAssertEqual(media.title, "Emby")
        XCTAssertNil(media.assignment("one"))
        XCTAssertNil(media.assignment("occupied"))
        let replacement = try XCTUnwrap(media.assignment("two"))
        XCTAssertEqual(replacement["mediaUser"] as? String, "two")
        XCTAssertEqual(replacement["confirm"] as? Bool, true)
        XCTAssertEqual(replacement["revision"] as? String, "v2")
        XCTAssertEqual(media.assignment("")?["mediaUser"] as? String, "")
        XCTAssertEqual(links.trakt?.value, "需重新授权")
    }

    func testPersonalAccountLinksDoNotRequireAdminFields() throws {
        let data = Data("""
        {"media":{"server":"jellyfin","bound":false,"enabled":false,"name":"","revision":"v1"},"trakt":null}
        """.utf8)
        let links = try JSONDecoder().decode(AccountLinks.self, from: data)
        let media = try XCTUnwrap(links.media)
        XCTAssertEqual(media.value, "未绑定")
        XCTAssertNil(media.assignment(""))
        XCTAssertNil(media.assignment("two"))
        XCTAssertNil(links.trakt)
    }

    func testSubtitleTimingRequiresCapabilityAndCountsTerminalResults() throws {
        let decoder = JSONDecoder()
        XCTAssertFalse(try decoder.decode(MobileSettings.self, from: Data("{}".utf8)).canManageSubtitleTiming)
        XCTAssertTrue(try decoder.decode(MobileSettings.self, from: Data(#"{"can_manage_subtitle_timing":true}"#.utf8)).canManageSubtitleTiming)
        let result = try decoder.decode(SubtitleAutomationStatus.self, from: Data("""
        {"available":true,"enabled":false,"pending":1,
         "batch":{"state":"stopping","scope":"episodes","scanned":12,"total":12,
         "candidates":10,"aligned":2,"synced":1,"skipped":2,"review":1,"failed":1,"unavailable":3}}
        """.utf8))
        let batch = try XCTUnwrap(result.batch)
        XCTAssertTrue(batch.active)
        XCTAssertEqual(batch.completed, 7)
        XCTAssertEqual(batch.scope.startRequest["scope"] as? String, "episodes")
        XCTAssertEqual(batch.scope.startRequest["confirmed"] as? Bool, true)
        XCTAssertFalse(result.enabled)
    }

    func testWishPreferencesAreAdminOnlyAndKeepIndependentRules() throws {
        let decoder = JSONDecoder()
        XCTAssertFalse(try decoder.decode(MobileSettings.self, from: Data("{}".utf8)).canManageDouban)
        XCTAssertTrue(try decoder.decode(MobileSettings.self, from: Data(#"{"can_manage_douban":true}"#.utf8)).canManageDouban)
        let settings = try decoder.decode(WishSettings.self, from: Data("""
        {"revision":"before","warning":"","days":"2","interval":"1","configured":false,
         "choices":{"source":["WEB-DL"],"hdr":["HDR10+"],"audio":["Atmos"]},
         "preferences":{"enabled":false,
           "film":{"target":"2160","fallback":"wait","library":"skip","source":[],"hdr":[],"audio":[]},
           "tv":{"target":"1080","fallback":"lower","library":"skip","source":["WEB-DL"],"hdr":["HDR10+"],"audio":["Atmos"]}}}
        """.utf8))
        var draft = settings.preferences
        draft.enabled = true
        draft.film.library = "upgrade"
        let request = settings.saveRequest(draft)
        XCTAssertEqual(request["revision"] as? String, "before")
        XCTAssertEqual(request["confirm"] as? Bool, true)
        let encoded = try JSONSerialization.data(withJSONObject: XCTUnwrap(request["preferences"]))
        XCTAssertEqual(try decoder.decode(WishPreferences.self, from: encoded), draft)
        XCTAssertEqual(draft.tv, settings.preferences.tv)
        XCTAssertFalse(settings.preferences.enabled)
    }

    func testTMDBLanguageFollowsServerUntilExplicitlySet() throws {
        let inherited = try JSONDecoder().decode(TMDBPreferences.self, from: Data(
            #"{"region":"TW","language":"inherit","serverLanguage":"en-US"}"#.utf8))
        XCTAssertEqual(inherited.summary, "中国台湾 · English")
        XCTAssertEqual(inherited[.language], "inherit")
        let explicit = TMDBPreferences(region: "JP", language: "zh-TW", serverLanguage: "en-US")
        XCTAssertEqual(explicit.summary, "日本 · 繁體中文")
        XCTAssertEqual(explicit.effectiveLanguage, "zh-TW")
        XCTAssertEqual(TMDBPreferences.Field.allCases, [.region, .language])
    }

    func testSettingsNavigationKeepsLocalChoicesAvailableOffline() {
        XCTAssertEqual(SettingsPage.allCases.filter { !$0.needsServer }, [.appearance, .account])
        XCTAssertEqual(SettingsPage.allCases.filter(\.needsServer), [.tmdb, .connections, .notifications, .downloads, .status])
    }

    func testNarrowWindowsAndAccessibilitySizesUseDrillDown() {
        XCTAssertTrue(SettingsPage.split(width: 720, accessibility: false))
        XCTAssertFalse(SettingsPage.split(width: 402, accessibility: false))
        XCTAssertFalse(SettingsPage.split(width: 720, accessibility: true))
    }

    func testPausingPushHidesSharedChoicesAndKeepsTheirValuesAndChannels() async throws {
        let api = SettingsAPISpy()
        let store = SettingsStore(api: api)
        func response(_ allowed: Bool) throws -> MobileSettings {
            try JSONDecoder().decode(MobileSettings.self, from: Data("""
            {"mobile_push":{"enabled":true,"push_available":true,"device_allowed":\(allowed),
            "completion_notifications_enabled":true,"live_activity_updates_enabled":false}}
            """.utf8))
        }
        api.settings = try response(true)
        await store.load()
        XCTAssertTrue(store.showPushOptions)
        api.settings = try response(false)
        await store.setMobilePushPreference(.device, enabled: false)
        XCTAssertFalse(store.showPushOptions)
        XCTAssertEqual(store.settings?.mobilePush.completionNotificationsEnabled, true)
        XCTAssertEqual(store.settings?.mobilePush.liveActivityUpdatesEnabled, false)
        api.settings = try response(true)
        await store.setMobilePushPreference(.device, enabled: true)
        XCTAssertTrue(store.showPushOptions)
        XCTAssertEqual(api.mobilePushPreferenceRequests.map(\.preference), [.device, .device])
        XCTAssertTrue(api.notificationStatusRequests.isEmpty)
        api.error = URLError(.notConnectedToInternet)
        await store.setMobilePushPreference(.device, enabled: false)
        XCTAssertTrue(store.showPushOptions)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(MobilePushSettings.unavailable.showsPushOptions)
    }

    func testStatusSectionsGroupConfiguredServicesByTypeBeforeExternalAPIs() {
        let downloader = MobileServiceStatus(id: "downloader.qbittorrent", group: "downloaders", name: "Qbittorrent", subtitle: "127.0.0.1:8080", configured: true, testCommand: "app.downloader.client.qbittorrent|Qbittorrent")
        let indexer = MobileServiceStatus(id: "indexer.jackett", group: "indexers", name: "Jackett", subtitle: "http://127.0.0.1:9117", configured: true, testCommand: "app.indexer.client.jackett|Jackett")
        let mediaServer = MobileServiceStatus(id: "mediaserver.emby", group: "mediaservers", name: "Emby", subtitle: "http://emby.local:8096", configured: true, testCommand: "app.mediaserver.client.emby|Emby")
        let settings = MobileSettings(
            serviceStatus: [downloader, indexer, mediaServer],
            downloadSettings: [],
            notificationClients: [],
            mobilePush: .unavailable,
            externalServices: [
                MobileExternalService(id: "trakt", name: "Trakt", configured: true, authorized: true)
            ]
        )

        let sections = SettingsStatusSection.sections(for: settings)

        XCTAssertEqual(sections.map(\.title), ["下载器", "索引器", "媒体服务器", "外部服务"])
        XCTAssertEqual(sections[0], .serviceGroup(SettingsServiceStatusGroup(group: "downloaders", title: "下载器", services: [downloader])))
        XCTAssertEqual(sections[1], .serviceGroup(SettingsServiceStatusGroup(group: "indexers", title: "索引器", services: [indexer])))
        XCTAssertEqual(sections[2], .serviceGroup(SettingsServiceStatusGroup(group: "mediaservers", title: "媒体服务器", services: [mediaServer])))
        XCTAssertEqual(sections[3], .externalAPIs(settings.externalServices))
    }

    func testLoadSettingsUpdatesSections() async {
        let api = SettingsAPISpy()
        api.settings = MobileSettings(
            serviceStatus: [
                MobileServiceStatus(id: "downloader.qbittorrent", group: "downloaders", name: "Qbittorrent", subtitle: "127.0.0.1:8080", configured: true, testCommand: "app.downloader.client.qbittorrent|Qbittorrent")
            ],
            downloadSettings: [
                MobileDownloadSetting(id: "1", name: "Movies", downloader: "Qbittorrent", category: "movie", isDefault: true)
            ],
            notificationClients: [
                MobileNotificationClient(id: "7", name: "TG", type: "telegram", typeName: "Telegram", enabled: true, interactive: false, switchCount: 2)
            ],
            mobilePush: MobilePushSettings(
                enabled: true,
                pushAvailable: true,
                bundleID: "com.charm.row9",
                environment: "development",
                completionNotificationsEnabled: false,
                liveActivityUpdatesEnabled: true,
                pollIntervalSeconds: 15
            ),
            externalServices: [
                MobileExternalService(id: "trakt", name: "Trakt", configured: true, authorized: true)
            ]
        )
        let store = SettingsStore(api: api)

        await store.load()

        XCTAssertEqual(api.fetchCallCount, 1)
        XCTAssertEqual(store.settings?.serviceStatus.map(\.name), ["Qbittorrent"])
        XCTAssertEqual(store.settings?.downloadSettings.first?.id, "1")
        XCTAssertEqual(store.settings?.notificationClients.first?.enabled, true)
        XCTAssertEqual(store.settings?.mobilePush.completionNotificationsEnabled, false)
        XCTAssertFalse(store.isLoading)
        XCTAssertNil(store.errorMessage)
    }

    func testTestServiceUsesConfiguredCommand() async {
        let api = SettingsAPISpy()
        let store = SettingsStore(api: api)
        let service = MobileServiceStatus(
            id: "indexer.jackett",
            group: "indexers",
            name: "Jackett",
            subtitle: "http://127.0.0.1:9117",
            configured: true,
            testCommand: "app.indexer.client.jackett|Jackett"
        )

        await store.test(service)

        XCTAssertEqual(api.testedCommands, ["app.indexer.client.jackett|Jackett"])
        XCTAssertEqual(store.testResults["indexer.jackett"], true)
    }

    func testSetDefaultDownloadSettingReloadsSettings() async {
        let api = SettingsAPISpy()
        let store = SettingsStore(api: api)

        await store.setDefaultDownloadSetting("2")

        XCTAssertEqual(api.defaultDownloadSettingIDs, ["2"])
        XCTAssertEqual(api.fetchCallCount, 1)
    }

    func testToggleNotificationClientReloadsSettings() async {
        let api = SettingsAPISpy()
        let store = SettingsStore(api: api)
        let client = MobileNotificationClient(
            id: "7",
            name: "TG",
            type: "telegram",
            typeName: "Telegram",
            enabled: false,
            interactive: false,
            switchCount: 1
        )

        await store.setNotification(client, enabled: true)

        XCTAssertEqual(api.notificationStatusRequests, [
            SettingsAPISpy.NotificationStatusRequest(id: "7", type: "telegram", enabled: true)
        ])
        XCTAssertEqual(api.fetchCallCount, 1)
    }

    func testToggleMobilePushPreferenceReloadsSettings() async {
        let api = SettingsAPISpy()
        let store = SettingsStore(api: api)

        await store.setMobilePushPreference(.completionNotifications, enabled: false)

        XCTAssertEqual(api.mobilePushPreferenceRequests, [
            SettingsAPISpy.MobilePushPreferenceRequest(preference: .completionNotifications, enabled: false)
        ])
        XCTAssertEqual(api.fetchCallCount, 1)
    }
}

private final class SettingsAPISpy: SettingsAPI, @unchecked Sendable {
    struct NotificationStatusRequest: Equatable {
        let id: String
        let type: String
        let enabled: Bool
    }

    struct MobilePushPreferenceRequest: Equatable {
        let preference: MobilePushPreference
        let enabled: Bool
    }

    var settings = MobileSettings(serviceStatus: [], downloadSettings: [], notificationClients: [], mobilePush: .unavailable, externalServices: [])
    var fetchCallCount = 0
    var testedCommands: [String] = []
    var defaultDownloadSettingIDs: [String] = []
    var notificationStatusRequests: [NotificationStatusRequest] = []
    var mobilePushPreferenceRequests: [MobilePushPreferenceRequest] = []
    var error: Error?

    func fetchMobileSettings() async throws -> MobileSettingsResponse {
        if let error {
            throw error
        }
        fetchCallCount += 1
        return MobileSettingsResponse(code: 0, success: true, message: nil, settings: settings)
    }

    func testConfig(command: String) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        testedCommands.append(command)
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setDefaultDownloadSetting(id: String) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        defaultDownloadSettingIDs.append(id)
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setMessageClientEnabled(id: String, type: String, enabled: Bool) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        notificationStatusRequests.append(NotificationStatusRequest(id: id, type: type, enabled: enabled))
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func setMobilePushPreference(_ preference: MobilePushPreference, enabled: Bool) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        mobilePushPreferenceRequests.append(MobilePushPreferenceRequest(preference: preference, enabled: enabled))
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }
}
