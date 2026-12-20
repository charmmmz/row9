import Foundation
import UserNotifications
import UIKit

protocol MobilePushAPI: Sendable {
    func fetchMobileSettings() async throws -> MobileSettingsResponse

    func registerDevice(
        deviceID: String,
        deviceToken: String,
        bundleID: String,
        environment: String,
        appVersion: String
    ) async throws -> MobilePushRegistrationResponse

    func registerLiveActivity(
        deviceID: String,
        downloadID: String,
        taskID: Int?,
        activityID: String,
        pushToken: String,
        environment: String,
        title: String,
        state: String,
        progress: Double,
        speed: String
    ) async throws -> MobileLiveActivityRegistrationResponse
}

extension NastoolAPIClient: MobilePushAPI {}

@MainActor
final class MobilePushRegistrar {
    private let api: MobilePushAPI
    private let notificationCenter: UNUserNotificationCenter
    private let application: UIApplication
    private let defaults: UserDefaults

    init(
        api: MobilePushAPI,
        notificationCenter: UNUserNotificationCenter = .current(),
        application: UIApplication = .shared,
        defaults: UserDefaults = .standard
    ) {
        self.api = api
        self.notificationCenter = notificationCenter
        self.application = application
        self.defaults = defaults
    }

    static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func stableDeviceID(defaults: UserDefaults = .standard) -> String {
        let key = "row9.device-id"
        if let existing = defaults.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: key)
        return id
    }

    func requestAuthorizationAndRegisterForRemoteNotifications() async {
        guard
            let settings = try? await api.fetchMobileSettings().settings.mobilePush,
            settings.showsPushOptions,
            settings.completionNotificationsEnabled
        else {
            return
        }
        let granted = (try? await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else {
            return
        }
        application.registerForRemoteNotifications()
    }

    func registerDeviceToken(_ deviceToken: Data) async {
        _ = try? await api.registerDevice(
            deviceID: Self.stableDeviceID(defaults: defaults),
            deviceToken: Self.hexString(from: deviceToken),
            bundleID: Bundle.main.bundleIdentifier ?? "com.charm.row9",
            environment: Self.apnsEnvironment(),
            appVersion: Self.appVersion()
        )
    }

    static func apnsEnvironment() -> String {
        #if DEBUG
        return "development"
        #else
        return "production"
        #endif
    }

    static func appVersion() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        if version.isEmpty {
            return build
        }
        if build.isEmpty {
            return version
        }
        return "\(version) (\(build))"
    }
}

final class MobilePushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor var apiProvider: () -> MobilePushAPI? = { nil }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            Self.category("ROW9_WATCH", title: "加入待播", symbol: "plus", action: "ADD_LATER"),
            Self.category("ROW9_TASK", title: "查看任务", symbol: "arrow.right"),
            Self.category("ROW9_REVIEW", title: "查看待处理", symbol: "arrow.right")
        ])
        return true
    }

    private static func category(_ id: String, title: String, symbol: String, action: String = "OPEN_TASK")
        -> UNNotificationCategory {
        let button = UNNotificationAction(identifier: action, title: title,
                                          options: [.foreground, .authenticationRequired],
                                          icon: .init(systemImageName: symbol))
        return UNNotificationCategory(identifier: id, actions: [button], intentIdentifiers: [], options: [])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        let content = response.notification.request.content
        let notice = ActivityNotice.parse(content.userInfo)
        let add = response.actionIdentifier == "ADD_LATER" && content.categoryIdentifier == "ROW9_WATCH"
        let legacy = content.userInfo["target"] as? String
        if let notice {
            await NoticeRouter.shared.open(notice, add: add)
        } else if legacy == "downloads" || legacy == "activity" {
            await NoticeRouter.shared.openInbox()
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor [weak self] in
            guard let api = self?.apiProvider() else {
                return
            }
            await MobilePushRegistrar(api: api).registerDeviceToken(deviceToken)
        }
    }
}
