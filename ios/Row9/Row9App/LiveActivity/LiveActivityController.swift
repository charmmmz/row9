@preconcurrency import ActivityKit
import Foundation
import UIKit

extension DownloadActivityAttributes.ContentState {
    init(task: DownloadTask, posterURL: URL? = nil, posterImageData: Data? = nil) {
        self.init(
            title: task.liveActivityTitle,
            speedText: task.speedText,
            state: task.state,
            progress: task.progress,
            mediaInfoText: task.liveActivityMediaInfoText,
            posterURLString: posterURL?.absoluteString,
            posterImageData: posterImageData
        )
    }
}

enum LiveActivityPosterImageProcessor {
    static let maxAttributeFallbackByteCount = 2_500

    static func fallbackJPEGData(from data: Data, maxBytes: Int = maxAttributeFallbackByteCount) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let dimension = max(image.size.width, image.size.height)
        guard dimension > 0 else { return nil }

        // Prefer the largest image that fits the live activity's attribute budget.
        let sizes: [CGFloat] = [216, 192, 168, 156, 140, 128, 112, 96, 84, 72, 64, 56, 48, 40]
        let qualities: [CGFloat] = [0.64, 0.58, 0.50, 0.44, 0.38, 0.32]
        for size in sizes {
            let thumbnail = resizedImage(image, maxPixelSize: size, sourceMaxDimension: dimension)
            for quality in qualities {
                if let data = thumbnail.jpegData(compressionQuality: quality),
                   data.count <= maxBytes {
                    return data
                }
            }
        }
        return nil
    }

    private static func resizedImage(
        _ image: UIImage,
        maxPixelSize: CGFloat,
        sourceMaxDimension: CGFloat
    ) -> UIImage {
        let scale = min(1, maxPixelSize / sourceMaxDimension)
        let targetSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

enum LiveActivityPosterAttributeRefreshPolicy {
    static func shouldRecreateActivity(
        existingPosterURL: URL?,
        existingFallbackData: Data?,
        requestedPosterURL: URL?,
        requestedFallbackData: Data?
    ) -> Bool {
        if let requestedPosterURL, existingPosterURL != requestedPosterURL {
            return true
        }
        return existingFallbackData == nil && requestedFallbackData != nil
    }
}

enum LiveActivityPosterImageLoader {
    static func load(from url: URL?) async -> (key: UUID?, fallback: Data?)? {
        guard let url else {
            return nil
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 5
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse,
               !(200..<300).contains(httpResponse.statusCode) {
                return nil
            }
            guard data.count <= 10_000_000 else { return nil }
            let key = TicketArtwork.write(data)
            return (key, LiveActivityPosterImageProcessor.fallbackJPEGData(from: data, maxBytes: 1_300))
        } catch {
            return nil
        }
    }
}

enum LiveActivityTrackingResult: Equatable {
    case started
    case updated
    case registered
    case waitingForPushToken
    case localOnly
    case activitiesDisabled
    case registrationUnavailable
    case registrationFailed(String)
    case startFailed(String)

    var message: String {
        switch self {
        case .started:
            "Live Activity started."
        case .updated:
            "Live Activity updated."
        case .registered:
            "Live Activity tracking is connected to NAS."
        case .waitingForPushToken:
            "Live Activity started. Waiting for iOS push token."
        case .localOnly:
            "Live Activity started locally, but NAS push updates are unavailable."
        case .activitiesDisabled:
            "Live Activities are disabled for this app."
        case .registrationUnavailable:
            "Live Activity started, but NAS registration is unavailable."
        case .registrationFailed(let message):
            "Live Activity started, but NAS registration failed: \(message)"
        case .startFailed(let message):
            "Live Activity failed to start: \(message)"
        }
    }

    var isError: Bool {
        switch self {
        case .activitiesDisabled, .registrationFailed, .startFailed:
            true
        default:
            false
        }
    }
}

@MainActor
final class LiveActivityController {
    private let mobilePushAPI: MobilePushAPI?
    private let deviceIDProvider: () -> String
    private let environmentProvider: () -> String

    init(
        mobilePushAPI: MobilePushAPI? = nil,
        deviceIDProvider: @escaping () -> String = { MobilePushRegistrar.stableDeviceID() },
        environmentProvider: @escaping () -> String = { MobilePushRegistrar.apnsEnvironment() }
    ) {
        self.mobilePushAPI = mobilePushAPI
        self.deviceIDProvider = deviceIDProvider
        self.environmentProvider = environmentProvider
    }

    func startOrUpdate(task: DownloadTask, imageBaseURL: URL? = nil, ticket: DownloadTicket? = nil) async -> LiveActivityTrackingResult {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return .activitiesDisabled
        }

        let ticket = ticket ?? (mobilePushAPI as? NastoolAPIClient).map {
            QueueTransfer(legacy: task).ticket(api: $0, readOnly: true)
        }
        let posterURL = HomeImageURLResolver.resolvedURL(path: task.imagePath, baseURL: imageBaseURL)
        let artwork = await LiveActivityPosterImageLoader.load(from: posterURL)
        let fallbackData = artwork?.fallback
        let publicPoster = posterURL.flatMap { url -> URL? in
            guard url.host == "image.tmdb.org", url.query == nil, url.user == nil else { return nil }
            return url
        }
        let content = ActivityContent(
            state: DownloadActivityAttributes.ContentState(
                task: task,
                posterURL: publicPoster,
                posterImageData: nil
            ),
            staleDate: Calendar.current.date(byAdding: .minute, value: 10, to: .now)
        )

        if let activity = existingActivity(for: task.id, client: ticket?.client, identity: ticket?.identity) {
            let recoveredImage = artwork?.key != nil && TicketArtwork.image(activity.attributes.posterKey) == nil
            if recoveredImage || activity.attributes.ticket != ticket || LiveActivityPosterAttributeRefreshPolicy.shouldRecreateActivity(
                existingPosterURL: activity.attributes.posterURL,
                existingFallbackData: activity.attributes.posterFallbackImageData,
                requestedPosterURL: publicPoster,
                requestedFallbackData: activity.attributes.posterKey == nil ? fallbackData : nil
            ) {
                await end(activity)
            } else {
                await activity.update(content)
                return .updated
            }
        }

        var attributes = DownloadActivityAttributes(
            downloadID: task.id, posterURLString: publicPoster?.absoluteString,
            posterFallbackImageData: fallbackData, posterKey: artwork?.key, ticket: ticket)
        // Reserve space for a later, richer NAS update. Artwork in the shared cache is independent of APNs.
        let encoder = JSONEncoder()
        if (try? encoder.encode(attributes).count).map({ $0 > 2600 }) != false {
            attributes = DownloadActivityAttributes(downloadID: task.id, posterURLString: publicPoster?.absoluteString,
                                                    posterKey: artwork?.key, ticket: ticket)
        }
        do {
            let remoteUpdatesAvailable = await remoteLiveActivityUpdatesAvailable()
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: remoteUpdatesAvailable ? .token : nil
            )
            guard remoteUpdatesAvailable else {
                return .localOnly
            }
            observePushTokens(for: activity, task: task)
            guard mobilePushAPI != nil else {
                return .registrationUnavailable
            }
            guard let pushToken = activity.pushToken else {
                return .waitingForPushToken
            }
            return await register(task: task, activityID: activity.id, pushToken: pushToken, taskID: activity.attributes.ticket?.taskID)
        } catch {
            do {
                _ = try Activity.request(
                    attributes: attributes,
                    content: content,
                    pushType: nil
                )
                return .localOnly
            } catch {
                return .startFailed(error.localizedDescription)
            }
        }
    }

    private func remoteLiveActivityUpdatesAvailable() async -> Bool {
        guard let mobilePushAPI else {
            return false
        }
        guard let settings = try? await mobilePushAPI.fetchMobileSettings().settings.mobilePush else {
            return false
        }
        return settings.showsPushOptions && settings.liveActivityUpdatesEnabled
    }

    private func existingActivity(for downloadID: String, client: String?, identity: String?) -> Activity<DownloadActivityAttributes>? {
        let scope = (mobilePushAPI as? NastoolAPIClient)?.notificationScope(deviceID: deviceIDProvider())
        return Activity<DownloadActivityAttributes>.activities.first {
            guard $0.attributes.downloadID == downloadID else { return false }
            guard let ticket = $0.attributes.ticket else { return scope == nil && client == nil }
            return ticket.matches(scope: scope, client: client, identity: identity)
        }
    }

    func isTracking(_ job: QueueTransfer) -> Bool {
        existingActivity(for: job.trackingID, client: job.info?.client, identity: job.info?.identity) != nil
    }

    func end(_ job: QueueTransfer) async {
        if let activity = existingActivity(for: job.trackingID, client: job.info?.client, identity: job.info?.identity) {
            await end(activity)
        }
    }

    private func end(_ activity: Activity<DownloadActivityAttributes>) async {
        await activity.end(nil, dismissalPolicy: .immediate)
        if let api = mobilePushAPI as? NastoolAPIClient {
            _ = try? await api.endLiveActivity(deviceID: deviceIDProvider(), activityID: activity.id, reason: "user")
        }
    }

    private func observePushTokens(for activity: Activity<DownloadActivityAttributes>, task: DownloadTask) {
        guard mobilePushAPI != nil else {
            return
        }
        Task {
            for await pushToken in activity.pushTokenUpdates {
                _ = await self.register(task: task, activityID: activity.id, pushToken: pushToken, taskID: activity.attributes.ticket?.taskID)
            }
        }
    }

    func register(task: DownloadTask, activityID: String, pushToken: Data, taskID: Int? = nil) async -> LiveActivityTrackingResult {
        guard let mobilePushAPI else {
            return .registrationUnavailable
        }
        do {
            let response = try await mobilePushAPI.registerLiveActivity(
                deviceID: deviceIDProvider(),
                downloadID: task.id,
                taskID: taskID,
                activityID: activityID,
                pushToken: MobilePushRegistrar.hexString(from: pushToken),
                environment: environmentProvider(),
                title: task.liveActivityTitle,
                state: task.state,
                progress: task.progress,
                speed: task.speedText
            )
            let success = response.success ?? (response.code == 0)
            if success && response.data.activityRegistered {
                return .registered
            }
            return .registrationFailed("Server rejected the activity token.")
        } catch {
            return .registrationFailed(error.localizedDescription)
        }
    }
}

extension LiveActivityController {
    /// A LiveActivityIntent executes in the app process. Keep credentials there and
    /// resolve the immutable queue fingerprint again before sending a command.
    static func control(activityID: String, resume: Bool) async throws {
        let store = SessionStoreFactory.current
        try store.restore()
        let inactive = NastoolAPIError.serverMessage("任务或账号已变化，请在 Row 9 中查看下载。")
        guard let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.id == activityID }),
              let ticket = activity.attributes.ticket, ticket.canControl, let identity = ticket.identity, let client = ticket.client,
              let api = store.apiClient, let scope = ticket.scope,
              scope == api.notificationScope(deviceID: MobilePushRegistrar.stableDeviceID()) else { throw inactive }
        let workspace = store.workspaceID
        let session = CompanionSession(api: api)
        await session.connect()
        guard session.activityTools, session.can("下载管理"), workspace == store.workspaceID else { throw inactive }
        let queue = ActivityQueue()
        await queue.refresh(session)
        if queue.client != client { await queue.selectClient(client, session: session) }
        guard workspace == store.workspaceID, queue.client == client, !queue.readOnly,
              let job = queue.entries.first(where: { $0.id == identity && $0.trackingID == activity.attributes.downloadID }),
              job.action == (resume ? "resume" : "pause"),
              await queue.perform(job, session: session), workspace == store.workspaceID else { throw inactive }
        if let updated = queue.entries.first(where: { $0.id == identity }) {
            let content = DownloadActivityAttributes.ContentState(task: updated.liveTask)
            await activity.update(ActivityContent(state: content, staleDate: .now.addingTimeInterval(600)))
        }
    }
}
