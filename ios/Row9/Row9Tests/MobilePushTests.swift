import XCTest
@testable import Row9

@MainActor
final class MobilePushTests: XCTestCase {
    func testDeviceTokenHexEncodingIsStable() {
        let data = Data([0x0a, 0xff, 0x10])

        XCTAssertEqual(MobilePushRegistrar.hexString(from: data), "0aff10")
    }

    func testLiveActivityRegistrationPayloadUsesTaskFields() async {
        let api = MobilePushAPISpy()
        let controller = LiveActivityController(
            mobilePushAPI: api,
            deviceIDProvider: { "device-1" },
            environmentProvider: { "development" }
        )
        let task = DownloadTask(
            id: "hash",
            name: "Raw",
            title: "Movie",
            speedText: "down",
            state: "Downloading",
            progress: 12
        )

        let result = await controller.register(task: task, activityID: "activity", pushToken: Data([0x01]))

        XCTAssertEqual(api.liveActivityRegistrations, [
            MobilePushAPISpy.LiveActivityRegistration(
                deviceID: "device-1",
                downloadID: "hash",
                activityID: "activity",
                pushToken: "01",
                environment: "development",
                title: "Movie",
                state: "Downloading",
                progress: 12,
                speed: "down"
            )
        ])
        XCTAssertEqual(result, .registered)
    }

    func testLiveActivityRegistrationFailureIsReported() async {
        let api = MobilePushAPISpy()
        api.liveActivityRegistrationError = URLError(.badServerResponse)
        let controller = LiveActivityController(
            mobilePushAPI: api,
            deviceIDProvider: { "device-1" },
            environmentProvider: { "development" }
        )
        let task = DownloadTask(id: "hash", title: "Movie", progress: 12)

        let result = await controller.register(task: task, activityID: "activity", pushToken: Data([0x01]))

        XCTAssertEqual(result, .registrationFailed("The operation couldn’t be completed. (NSURLErrorDomain error -1011.)"))
    }
}

private final class MobilePushAPISpy: MobilePushAPI, @unchecked Sendable {
    struct LiveActivityRegistration: Equatable {
        let deviceID: String
        let downloadID: String
        let activityID: String
        let pushToken: String
        let environment: String
        let title: String
        let state: String
        let progress: Double
        let speed: String
    }

    var liveActivityRegistrations: [LiveActivityRegistration] = []
    var liveActivityRegistrationError: Error?

    func fetchMobileSettings() async throws -> MobileSettingsResponse {
        MobileSettingsResponse(
            code: 0,
            success: true,
            message: nil,
            settings: MobileSettings(
                serviceStatus: [],
                downloadSettings: [],
                notificationClients: [],
                mobilePush: MobilePushSettings(
                    enabled: true,
                    pushAvailable: true,
                    bundleID: "com.charm.row9",
                    environment: "development",
                    completionNotificationsEnabled: true,
                    liveActivityUpdatesEnabled: true,
                    pollIntervalSeconds: 15
                ),
                externalServices: []
            )
        )
    }

    func registerDevice(
        deviceID: String,
        deviceToken: String,
        bundleID: String,
        environment: String,
        appVersion: String
    ) async throws -> MobilePushRegistrationResponse {
        MobilePushRegistrationResponse(
            code: 0,
            success: true,
            data: try JSONDecoder().decode(MobilePushRegistration.self, from: Data("""
            {
              "device_registered": true,
              "push_available": false,
              "bundle_id": "com.charm.row9",
              "environment": "development"
            }
            """.utf8))
        )
    }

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
    ) async throws -> MobileLiveActivityRegistrationResponse {
        if let liveActivityRegistrationError {
            throw liveActivityRegistrationError
        }
        liveActivityRegistrations.append(
            LiveActivityRegistration(
                deviceID: deviceID,
                downloadID: downloadID,
                activityID: activityID,
                pushToken: pushToken,
                environment: environment,
                title: title,
                state: state,
                progress: progress,
                speed: speed
            )
        )
        return MobileLiveActivityRegistrationResponse(
            code: 0,
            success: true,
            data: try JSONDecoder().decode(MobileLiveActivityRegistration.self, from: Data("""
            {
              "activity_registered": true,
              "push_available": true,
              "bundle_id": "com.charm.row9",
              "environment": "development"
            }
            """.utf8))
        )
    }
}
