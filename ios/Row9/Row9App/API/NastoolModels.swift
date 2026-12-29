import Foundation

struct LoginResponse: Decodable, Equatable {
    let code: Int
    let success: Bool
    let message: String?
    let data: LoginSession
}

struct LoginSession: Decodable, Equatable {
    let token: String
    let refreshToken: String?
    let expiresIn: Int?
    let apiKey: String
    let user: NastoolUser

    enum CodingKeys: String, CodingKey {
        case token
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case apiKey = "apikey"
        case user = "userinfo"
    }
}

struct RenewedTokens: Decodable, Sendable {
    let token: String
    let refreshToken: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case token
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

struct NastoolUser: Decodable, Equatable {
    let id: String
    let username: String
    let permissions: [String]

    enum CodingKeys: String, CodingKey {
        case id = "userid"
        case username
        case permissions = "userpris"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        username = try container.decode(String.self, forKey: .username)
        permissions = try container.decodeIfPresent([String].self, forKey: .permissions) ?? []
    }
}

struct NastoolResultResponse<Result: Decodable>: Decodable {
    let code: Int
    let success: Bool?
    let message: String?
    let msg: String?
    let total: Int?
    let result: Result

    enum CodingKeys: String, CodingKey {
        case code
        case success
        case message
        case msg
        case total
        case result
        case data
    }

    init(code: Int, success: Bool?, message: String?, msg: String?, total: Int?, result: Result) {
        self.code = code
        self.success = success
        self.message = message
        self.msg = msg
        self.total = total
        self.result = result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dataContainer = try? container.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)

        code = try container.decode(Int.self, forKey: .code)
        success = try? container.decode(Bool.self, forKey: .success)
        message = try? container.decode(String.self, forKey: .message)
        msg = try? container.decode(String.self, forKey: .msg)
        total = (try? container.decode(Int.self, forKey: .total))
            ?? (try? dataContainer?.decode(Int.self, forKey: .total))

        if let topLevelResult = try? container.decode(Result.self, forKey: .result) {
            result = topLevelResult
        } else if let nestedResult = try? dataContainer?.decode(Result.self, forKey: .result) {
            result = nestedResult
        } else {
            result = try container.decode(Result.self, forKey: .result)
        }
    }
}

struct NastoolCommandResponse: Decodable, Equatable {
    let code: Int?
    let retcode: Int?
    let success: Bool?
    let message: String?
    let msg: String?
    let retmsg: String?
    let searchID: String?

    enum CodingKeys: String, CodingKey {
        case code
        case retcode
        case success
        case message
        case msg
        case retmsg
        case searchID = "search_id"
        case data
    }

    enum DataCodingKeys: String, CodingKey {
        case searchID = "search_id"
    }

    init(
        code: Int?,
        retcode: Int?,
        success: Bool?,
        message: String?,
        msg: String?,
        retmsg: String?,
        searchID: String? = nil
    ) {
        self.code = code
        self.retcode = retcode
        self.success = success
        self.message = message
        self.msg = msg
        self.retmsg = retmsg
        self.searchID = searchID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dataContainer = try? container.nestedContainer(keyedBy: DataCodingKeys.self, forKey: .data)

        code = try? container.decode(Int.self, forKey: .code)
        retcode = try? container.decode(Int.self, forKey: .retcode)
        success = try? container.decode(Bool.self, forKey: .success)
        message = try? container.decode(String.self, forKey: .message)
        msg = try? container.decode(String.self, forKey: .msg)
        retmsg = try? container.decode(String.self, forKey: .retmsg)
        searchID = (try? container.decode(String.self, forKey: .searchID))
            ?? (try? dataContainer?.decode(String.self, forKey: .searchID))
    }

    var isSuccess: Bool {
        if let success {
            return success
        }
        if let code {
            return code == 0
        }
        if let retcode {
            return retcode == 0
        }
        return false
    }
}

struct MobileSettingsResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let settings: MobileSettings

    enum CodingKeys: String, CodingKey {
        case code
        case success
        case message
        case settings
        case data
    }

    init(code: Int, success: Bool?, message: String?, settings: MobileSettings) {
        self.code = code
        self.success = success
        self.message = message
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(Int.self, forKey: .code)
        success = try? container.decode(Bool.self, forKey: .success)
        message = try? container.decode(String.self, forKey: .message)
        if let nestedSettings = try? container.decode(MobileSettings.self, forKey: .data) {
            settings = nestedSettings
        } else {
            settings = try container.decode(MobileSettings.self, forKey: .settings)
        }
    }
}

struct MobileSettings: Decodable, Equatable {
    let serviceStatus: [MobileServiceStatus]
    let downloadSettings: [MobileDownloadSetting]
    let notificationClients: [MobileNotificationClient]
    var mobilePush: MobilePushSettings
    let externalServices: [MobileExternalService]
    var canManageSubtitleTiming = false
    var canManageDouban = false

    enum CodingKeys: String, CodingKey {
        case serviceStatus = "service_status"
        case downloadSettings = "download_settings"
        case notificationClients = "notification_clients"
        case mobilePush = "mobile_push"
        case externalServices = "external_services"
        case canManageSubtitleTiming = "can_manage_subtitle_timing"
        case canManageDouban = "can_manage_douban"
    }

    init(
        serviceStatus: [MobileServiceStatus],
        downloadSettings: [MobileDownloadSetting],
        notificationClients: [MobileNotificationClient],
        mobilePush: MobilePushSettings = .unavailable,
        externalServices: [MobileExternalService]
    ) {
        self.serviceStatus = serviceStatus
        self.downloadSettings = downloadSettings
        self.notificationClients = notificationClients
        self.mobilePush = mobilePush
        self.externalServices = externalServices
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serviceStatus = try container.decodeIfPresent([MobileServiceStatus].self, forKey: .serviceStatus) ?? []
        downloadSettings = try container.decodeIfPresent([MobileDownloadSetting].self, forKey: .downloadSettings) ?? []
        notificationClients = try container.decodeIfPresent([MobileNotificationClient].self, forKey: .notificationClients) ?? []
        mobilePush = try container.decodeIfPresent(MobilePushSettings.self, forKey: .mobilePush) ?? .unavailable
        externalServices = try container.decodeIfPresent([MobileExternalService].self, forKey: .externalServices) ?? []
        canManageSubtitleTiming = try container.decodeIfPresent(Bool.self, forKey: .canManageSubtitleTiming) ?? false
        canManageDouban = try container.decodeIfPresent(Bool.self, forKey: .canManageDouban) ?? false
    }
}

struct MobileServiceStatus: Decodable, Equatable, Identifiable, Hashable {
    let id: String
    let group: String
    let name: String
    let subtitle: String
    let configured: Bool
    let testCommand: String

    enum CodingKeys: String, CodingKey {
        case id
        case group
        case name
        case subtitle
        case configured
        case testCommand = "test_command"
    }
}

struct MobileDownloadSetting: Decodable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let downloader: String
    let category: String
    let isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case downloader
        case category
        case isDefault = "is_default"
    }
}

struct MobileNotificationClient: Decodable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: String
    let typeName: String
    let enabled: Bool
    let interactive: Bool
    let switchCount: Int

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case type
        case typeName = "type_name"
        case enabled
        case interactive
        case switchCount = "switch_count"
    }
}

struct MobilePushSettings: Decodable, Equatable, Hashable {
    let enabled: Bool
    let pushAvailable: Bool
    // Nil on servers that only expose the two shared push preferences.
    var deviceAllowed: Bool?
    var showsPushOptions: Bool { enabled && pushAvailable && deviceAllowed != false }
    let bundleID: String
    let environment: String
    let completionNotificationsEnabled: Bool
    let liveActivityUpdatesEnabled: Bool
    let pollIntervalSeconds: Int

    static let unavailable = MobilePushSettings(
        enabled: false,
        pushAvailable: false,
        bundleID: "",
        environment: "",
        completionNotificationsEnabled: false,
        liveActivityUpdatesEnabled: false,
        pollIntervalSeconds: 15
    )

    enum CodingKeys: String, CodingKey {
        case enabled
        case pushAvailable = "push_available"
        case deviceAllowed = "device_allowed"
        case bundleID = "bundle_id"
        case environment
        case completionNotificationsEnabled = "completion_notifications_enabled"
        case liveActivityUpdatesEnabled = "live_activity_updates_enabled"
        case pollIntervalSeconds = "poll_interval_seconds"
    }

    init(
        enabled: Bool,
        pushAvailable: Bool,
        bundleID: String,
        environment: String,
        completionNotificationsEnabled: Bool,
        liveActivityUpdatesEnabled: Bool,
        pollIntervalSeconds: Int,
        deviceAllowed: Bool? = nil
    ) {
        self.deviceAllowed = deviceAllowed
        self.enabled = enabled
        self.pushAvailable = pushAvailable
        self.bundleID = bundleID
        self.environment = environment
        self.completionNotificationsEnabled = completionNotificationsEnabled
        self.liveActivityUpdatesEnabled = liveActivityUpdatesEnabled
        self.pollIntervalSeconds = pollIntervalSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceAllowed = try container.decodeIfPresent(Bool.self, forKey: .deviceAllowed)
        enabled = try container.decodeFlexibleBoolIfPresent(forKey: .enabled) ?? false
        pushAvailable = try container.decodeFlexibleBoolIfPresent(forKey: .pushAvailable) ?? false
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        environment = try container.decodeIfPresent(String.self, forKey: .environment) ?? ""
        completionNotificationsEnabled = try container.decodeFlexibleBoolIfPresent(forKey: .completionNotificationsEnabled) ?? false
        liveActivityUpdatesEnabled = try container.decodeFlexibleBoolIfPresent(forKey: .liveActivityUpdatesEnabled) ?? false
        pollIntervalSeconds = try container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds) ?? 15
    }
}

enum MobilePushPreference: Equatable, Hashable, Sendable {
    case device
    case completionNotifications
    case liveActivityUpdates

    var formField: String {
        switch self {
        case .device: return "allowed"
        case .completionNotifications:
            return "completion_notifications_enabled"
        case .liveActivityUpdates:
            return "live_activity_updates_enabled"
        }
    }
}

struct MobileExternalService: Decodable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let configured: Bool
    let authorized: Bool
}

struct MobilePushRegistrationResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let data: MobilePushRegistration
}

struct MobilePushRegistration: Decodable, Equatable {
    let deviceRegistered: Bool
    let activityRegistered: Bool?
    let pushAvailable: Bool
    let enabled: Bool?
    let bundleID: String
    let environment: String

    enum CodingKeys: String, CodingKey {
        case deviceRegistered = "device_registered"
        case activityRegistered = "activity_registered"
        case pushAvailable = "push_available"
        case enabled
        case bundleID = "bundle_id"
        case environment
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceRegistered = try container.decodeFlexibleBoolIfPresent(forKey: .deviceRegistered) ?? false
        activityRegistered = try container.decodeFlexibleBoolIfPresent(forKey: .activityRegistered)
        pushAvailable = try container.decodeFlexibleBoolIfPresent(forKey: .pushAvailable) ?? false
        enabled = try container.decodeFlexibleBoolIfPresent(forKey: .enabled)
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        environment = try container.decodeIfPresent(String.self, forKey: .environment) ?? ""
    }
}

struct MobileLiveActivityRegistrationResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let data: MobileLiveActivityRegistration
}

struct MobileLiveActivityRegistration: Decodable, Equatable {
    let activityRegistered: Bool
    let pushAvailable: Bool
    let enabled: Bool?
    let bundleID: String
    let environment: String

    enum CodingKeys: String, CodingKey {
        case activityRegistered = "activity_registered"
        case pushAvailable = "push_available"
        case enabled
        case bundleID = "bundle_id"
        case environment
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        activityRegistered = try container.decodeFlexibleBoolIfPresent(forKey: .activityRegistered) ?? false
        pushAvailable = try container.decodeFlexibleBoolIfPresent(forKey: .pushAvailable) ?? false
        enabled = try container.decodeFlexibleBoolIfPresent(forKey: .enabled)
        bundleID = try container.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        environment = try container.decodeIfPresent(String.self, forKey: .environment) ?? ""
    }
}

struct MobilePlaybackResponse: Decodable, Equatable {
    let code: Int
    let result: [MobilePlaybackSession]
}

struct MobilePlaybackSession: Decodable, Equatable, Identifiable {
    let server: String
    let sessionID: String
    let user: String
    let device: String
    let client: String
    let title: String
    let subtitle: String?
    let state: String
    let positionSeconds: Int
    let durationSeconds: Int
    let progress: Double
    let imagePath: String?
    let updatedAt: String?

    var id: String { sessionID }

    enum CodingKeys: String, CodingKey {
        case server
        case sessionID = "session_id"
        case user
        case device
        case client
        case title
        case subtitle
        case state
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
        case progress
        case imagePath = "image"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        server = try container.decodeIfPresent(String.self, forKey: .server) ?? ""
        sessionID = try container.decodeFlexibleString(forKey: .sessionID)
        user = try container.decodeIfPresent(String.self, forKey: .user) ?? ""
        device = try container.decodeIfPresent(String.self, forKey: .device) ?? ""
        client = try container.decodeIfPresent(String.self, forKey: .client) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
        positionSeconds = try container.decodeFlexibleIntIfPresent(forKey: .positionSeconds) ?? 0
        durationSeconds = try container.decodeFlexibleIntIfPresent(forKey: .durationSeconds) ?? 0
        progress = try container.decodeFlexibleDoubleIfPresent(forKey: .progress) ?? 0
        imagePath = try container.decodeIfPresent(String.self, forKey: .imagePath)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    init(
        server: String = "",
        sessionID: String,
        user: String = "",
        device: String = "",
        client: String = "",
        title: String,
        subtitle: String? = nil,
        state: String = "",
        positionSeconds: Int = 0,
        durationSeconds: Int = 0,
        progress: Double = 0,
        imagePath: String? = nil,
        updatedAt: String? = nil
    ) {
        self.server = server
        self.sessionID = sessionID
        self.user = user
        self.device = device
        self.client = client
        self.title = title
        self.subtitle = subtitle
        self.state = state
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.progress = progress
        self.imagePath = imagePath
        self.updatedAt = updatedAt
    }
}

struct DownloadSnapshotEvent: Decodable {
    let type: String
    let data: NastoolResultResponse<[DownloadTask]>
}

struct DownloadTask: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String?
    let title: String?
    let speedText: String
    let state: String
    let progress: Double
    let imagePath: String?
    let tmdbID: String?
    let mediaType: String?
    let year: String?
    let resolutionText: String?
    let sourceText: String?
    let effectText: String?
    let videoCodec: String?
    let audioCodec: String?

    var displayTitle: String {
        if let title, !title.isEmpty {
            return title
        }
        return name ?? id
    }

    var liveActivityTitle: String {
        title?.nilIfEmpty ?? "Row 9 下载"
    }

    var liveActivityMediaInfoText: String {
        [
            year?.nilIfEmpty,
            resolutionText?.nilIfEmpty,
            sourceText?.nilIfEmpty,
            effectText?.nilIfEmpty,
            audioCodec?.nilIfEmpty
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    var mediaDetailItem: MediaDetailItem? {
        guard let tmdbID = tmdbID?.nilIfEmpty,
              let mediaType = mediaType?.nilIfEmpty else {
            return nil
        }
        return MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: mediaType,
            title: displayTitle,
            year: year?.nilIfEmpty,
            posterPath: imagePath?.nilIfEmpty,
            backdropPath: nil,
            overview: nil,
            voteText: nil,
            ratings: [],
            isFavorite: false,
            rssID: nil
        )
    }

    var isDownloading: Bool {
        !["stopped", "stoped", "paused"].contains(state.lowercased())
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case title
        case speedText = "speed"
        case state
        case progress
        case imagePath = "image"
        case tmdbID = "tmdbid"
        case tmdbIDAlt = "tmdb_id"
        case mediaType = "type"
        case mediaTypeAlt = "media_type"
        case year
        case resolutionText = "respix"
        case resolutionTextAlt = "pix"
        case sourceText = "restype"
        case effectText = "effect"
        case effectTextAlt = "reseffect"
        case videoCodec = "video_codec"
        case videoCodecAlt = "video_encode"
        case audioCodec = "audio_codec"
        case audioCodecAlt = "audio_encode"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        speedText = try container.decodeIfPresent(String.self, forKey: .speedText) ?? ""
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? ""
        progress = try container.decodeFlexibleDoubleIfPresent(forKey: .progress) ?? 0
        imagePath = try container.decodeIfPresent(String.self, forKey: .imagePath)
        tmdbID = (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbID))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbIDAlt))
        mediaType = (try? container.decodeFlexibleStringIfPresent(forKey: .mediaType))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .mediaTypeAlt))
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        resolutionText = (try? container.decodeFlexibleStringIfPresent(forKey: .resolutionText))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .resolutionTextAlt))
        sourceText = try? container.decodeFlexibleStringIfPresent(forKey: .sourceText)
        effectText = (try? container.decodeFlexibleStringIfPresent(forKey: .effectText))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .effectTextAlt))
        videoCodec = (try? container.decodeFlexibleStringIfPresent(forKey: .videoCodec))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .videoCodecAlt))
        audioCodec = (try? container.decodeFlexibleStringIfPresent(forKey: .audioCodec))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .audioCodecAlt))
    }

    init(
        id: String,
        name: String? = nil,
        title: String? = nil,
        speedText: String = "",
        state: String = "",
        progress: Double = 0,
        imagePath: String? = nil,
        tmdbID: String? = nil,
        mediaType: String? = nil,
        year: String? = nil,
        resolutionText: String? = nil,
        sourceText: String? = nil,
        effectText: String? = nil,
        videoCodec: String? = nil,
        audioCodec: String? = nil
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.speedText = speedText
        self.state = state
        self.progress = progress
        self.imagePath = imagePath
        self.tmdbID = tmdbID
        self.mediaType = mediaType
        self.year = year
        self.resolutionText = resolutionText
        self.sourceText = sourceText
        self.effectText = effectText
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
    }
}

struct DownloadHistoryResponse: Decodable, Equatable {
    let code: Int
    let items: [CompletedDownloadTask]

    enum CodingKeys: String, CodingKey {
        case code
        case items
        case itemsUpper = "Items"
        case result
        case data
    }

    init(code: Int, items: [CompletedDownloadTask]) {
        self.code = code
        self.items = items
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dataContainer = try? container.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)

        code = (try? container.decode(Int.self, forKey: .code))
            ?? (try? dataContainer?.decode(Int.self, forKey: .code))
            ?? 0

        items = (try? container.decode([CompletedDownloadTask].self, forKey: .itemsUpper))
            ?? (try? container.decode([CompletedDownloadTask].self, forKey: .items))
            ?? (try? container.decode([CompletedDownloadTask].self, forKey: .result))
            ?? (try? dataContainer?.decode([CompletedDownloadTask].self, forKey: .itemsUpper))
            ?? (try? dataContainer?.decode([CompletedDownloadTask].self, forKey: .items))
            ?? (try? dataContainer?.decode([CompletedDownloadTask].self, forKey: .result))
            ?? []
    }
}

struct CompletedDownloadTask: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let title: String
    let mediaType: String?
    let year: String?
    let voteText: String?
    let imagePath: String?
    let overview: String?
    let date: String?
    let site: String?
    let torrent: String?
    let tmdbID: String?

    var displayTitle: String {
        title.nilIfEmpty ?? tmdbID?.nilIfEmpty ?? id
    }

    var mediaDetailItem: MediaDetailItem? {
        guard let tmdbID = tmdbID?.nilIfEmpty,
              let mediaType = normalizedCompletedDownloadMediaType(mediaType) else {
            return nil
        }
        return MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: mediaType,
            title: displayTitle,
            year: year?.nilIfEmpty,
            posterPath: imagePath?.nilIfEmpty,
            backdropPath: nil,
            overview: nil,
            voteText: voteText?.nilIfEmpty,
            ratings: [],
            isFavorite: false,
            rssID: nil
        )
    }

    enum CodingKeys: String, CodingKey {
        case id
        case orgID = "orgid"
        case title
        case type
        case mediaType = "media_type"
        case year
        case vote
        case imagePath = "image"
        case overview
        case date
        case site
        case torrent
        case tmdbID = "tmdbid"
        case tmdbIDAlt = "tmdb_id"
    }

    init(
        id: String,
        title: String,
        mediaType: String? = nil,
        year: String? = nil,
        voteText: String? = nil,
        imagePath: String? = nil,
        overview: String? = nil,
        date: String? = nil,
        site: String? = nil,
        torrent: String? = nil,
        tmdbID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.mediaType = mediaType
        self.year = year
        self.voteText = voteText
        self.imagePath = imagePath
        self.overview = overview
        self.date = date
        self.site = site
        self.torrent = torrent
        self.tmdbID = tmdbID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedID = try container.decodeFlexibleStringIfPresent(forKey: .id)
        let orgID = try container.decodeFlexibleStringIfPresent(forKey: .orgID)
        tmdbID = (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbID))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbIDAlt))
            ?? orgID?.nilIfEmpty
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? tmdbID ?? decodedID ?? "Unknown"
        mediaType = (try? container.decodeFlexibleStringIfPresent(forKey: .type))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .mediaType))
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        voteText = try container.decodeFlexibleStringIfPresent(forKey: .vote)
        imagePath = try container.decodeIfPresent(String.self, forKey: .imagePath)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        site = try container.decodeIfPresent(String.self, forKey: .site)
        torrent = try container.decodeIfPresent(String.self, forKey: .torrent)
        let fallbackID = [title.nilIfEmpty, year?.nilIfEmpty, date?.nilIfEmpty]
            .compactMap { $0 }
            .joined(separator: "-")
            .nilIfEmpty
        id = decodedID?.nilIfEmpty
            ?? tmdbID?.nilIfEmpty
            ?? fallbackID
            ?? UUID().uuidString
    }
}

private func normalizedCompletedDownloadMediaType(_ value: String?) -> String? {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "mov", "movie", "movies", "电影":
        return "MOV"
    case "tv", "show", "shows", "series", "电视剧", "剧集":
        return "TV"
    default:
        return nil
    }
}

struct SearchResultsResponse: Decodable {
    let code: Int
    let total: Int?
    let result: [String: SearchMediaResult]
    let orderedResults: [SearchMediaResult]

    enum CodingKeys: String, CodingKey {
        case code
        case total
        case result
        case resultOrder = "result_order"
        case data
    }

    init(code: Int, total: Int?, result: [String: SearchMediaResult]) {
        self.code = code
        self.total = total
        self.result = result
        orderedResults = Array(result.values)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dataContainer = try? container.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)

        code = try container.decode(Int.self, forKey: .code)
        total = (try? container.decode(Int.self, forKey: .total))
            ?? (try? dataContainer?.decode(Int.self, forKey: .total))

        let entries: [(String, SearchMediaResult)]
        if let topLevelOrderedEntries = try? container.decode([SearchResultOrderEntry].self, forKey: .resultOrder) {
            entries = topLevelOrderedEntries.map { ($0.key, $0.value) }
        } else if let dataContainer,
                  let nestedOrderedEntries = try? dataContainer.decode([SearchResultOrderEntry].self, forKey: .resultOrder) {
            entries = nestedOrderedEntries.map { ($0.key, $0.value) }
        } else if let topLevelEntries = try? container.decodeOrderedEntries(SearchMediaResult.self, forKey: .result) {
            entries = topLevelEntries
        } else if let dataContainer,
                  let nestedEntries = try? dataContainer.decodeOrderedEntries(SearchMediaResult.self, forKey: .result) {
            entries = nestedEntries
        } else if let topLevelResult = try? container.decode([String: SearchMediaResult].self, forKey: .result) {
            entries = topLevelResult.map { ($0.key, $0.value) }
        } else if let dataContainer,
                  let nestedResult = try? dataContainer.decode([String: SearchMediaResult].self, forKey: .result) {
            entries = nestedResult.map { ($0.key, $0.value) }
        } else {
            let fallbackResult = try container.decode([String: SearchMediaResult].self, forKey: .result)
            entries = fallbackResult.map { ($0.key, $0.value) }
        }

        var resultMap: [String: SearchMediaResult] = [:]
        for (key, value) in entries {
            resultMap[key] = value
        }
        result = resultMap
        orderedResults = entries.map { $0.1 }
    }
}

private struct SearchResultOrderEntry: Decodable {
    let key: String
    let value: SearchMediaResult

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        key = try container.decode(String.self)
        value = try container.decode(SearchMediaResult.self)
    }
}

struct SearchHistoryResponse: Decodable {
    let code: Int
    let total: Int?
    let result: [SearchHistoryItem]

    enum CodingKeys: String, CodingKey {
        case code
        case total
        case result
        case data
    }

    init(code: Int, total: Int?, result: [SearchHistoryItem]) {
        self.code = code
        self.total = total
        self.result = result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dataContainer = try? container.nestedContainer(keyedBy: CodingKeys.self, forKey: .data)

        code = try container.decode(Int.self, forKey: .code)
        total = (try? container.decode(Int.self, forKey: .total))
            ?? (try? dataContainer?.decode(Int.self, forKey: .total))

        if let topLevelResult = try? container.decode([SearchHistoryItem].self, forKey: .result) {
            result = topLevelResult
        } else if let nestedResult = try? dataContainer?.decode([SearchHistoryItem].self, forKey: .result) {
            result = nestedResult
        } else {
            result = try container.decode([SearchHistoryItem].self, forKey: .result)
        }
    }
}

struct SearchMediaIdentity: Decodable, Equatable, Hashable {
    let title: String?
    let year: String?
    let mediaType: String?
    let tmdbID: String?

    enum CodingKeys: String, CodingKey {
        case title
        case year
        case type
        case mediaType = "media_type"
        case tmdbID = "tmdbid"
        case tmdbIDAlt = "tmdb_id"
    }

    init(title: String? = nil, year: String? = nil, mediaType: String? = nil, tmdbID: String? = nil) {
        self.title = title
        self.year = year
        self.mediaType = mediaType
        self.tmdbID = tmdbID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        mediaType = (try? container.decodeFlexibleStringIfPresent(forKey: .mediaType))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .type))
        tmdbID = (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbID))
            ?? (try? container.decodeFlexibleStringIfPresent(forKey: .tmdbIDAlt))
    }
}

struct SearchHistorySearchMeta: Decodable, Equatable, Hashable {
    let searchWord: String?
    let unident: Bool?
    let tmdbID: String?
    let mediaType: String?

    enum CodingKeys: String, CodingKey {
        case searchWord = "search_word"
        case unident
        case type
        case mediaType = "media_type"
        case tmdbID = "tmdbid"
        case tmdbIDAlt = "tmdb_id"
    }

    init(searchWord: String? = nil, unident: Bool? = nil, tmdbID: String? = nil, mediaType: String? = nil) {
        self.searchWord = searchWord
        self.unident = unident
        self.tmdbID = tmdbID
        self.mediaType = mediaType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searchWord = try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .searchWord)
        unident = try container.decodeFlexibleBoolIfPresent(forKey: .unident)
        tmdbID = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .tmdbID))
            ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .tmdbIDAlt))
        mediaType = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .mediaType))
            ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .type))
    }
}

struct SearchHistoryItem: Decodable, Equatable, Hashable, Identifiable {
    let searchID: String
    let title: String
    let mediaCount: Int
    let torrentCount: Int
    let siteCount: Int
    let hasResults: Bool
    let searchTime: String?
    let latestID: Int?
    let posterPath: String?
    let backdropPath: String?
    let mediaIdentities: [SearchMediaIdentity]
    let searchMeta: SearchHistorySearchMeta?

    var id: String { searchID }

    enum CodingKeys: String, CodingKey {
        case searchID = "search_id"
        case title
        case mediaCount = "media_count"
        case torrentCount = "torrent_count"
        case siteCount = "site_count"
        case hasResults = "has_results"
        case searchTime = "search_time"
        case latestID = "latest_id"
        case posterPath = "poster"
        case backdropPath = "backdrop"
        case mediaIdentities = "media_keys"
        case searchMeta = "search_meta"
    }

    init(
        searchID: String,
        title: String,
        mediaCount: Int,
        torrentCount: Int,
        siteCount: Int,
        hasResults: Bool = true,
        searchTime: String? = nil,
        latestID: Int? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        mediaIdentities: [SearchMediaIdentity] = [],
        searchMeta: SearchHistorySearchMeta? = nil
    ) {
        self.searchID = searchID
        self.title = title
        self.mediaCount = mediaCount
        self.torrentCount = torrentCount
        self.siteCount = siteCount
        self.hasResults = hasResults
        self.searchTime = searchTime
        self.latestID = latestID
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.mediaIdentities = mediaIdentities
        self.searchMeta = searchMeta
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searchID = try container.decodeFlexibleString(forKey: .searchID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? searchID
        mediaCount = try container.decodeFlexibleIntIfPresent(forKey: .mediaCount) ?? 0
        torrentCount = try container.decodeFlexibleIntIfPresent(forKey: .torrentCount) ?? 0
        siteCount = try container.decodeFlexibleIntIfPresent(forKey: .siteCount) ?? 0
        hasResults = (try container.decodeFlexibleBoolIfPresent(forKey: .hasResults)) ?? (torrentCount > 0)
        searchTime = try container.decodeIfPresent(String.self, forKey: .searchTime)
        latestID = try container.decodeFlexibleIntIfPresent(forKey: .latestID)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try container.decodeIfPresent(String.self, forKey: .backdropPath)
        mediaIdentities = try container.decodeIfPresent([SearchMediaIdentity].self, forKey: .mediaIdentities) ?? []
        searchMeta = try? container.decodeIfPresent(SearchHistorySearchMeta.self, forKey: .searchMeta)
    }
}

enum HomeFeedGroup: String, CaseIterable, Codable, Identifiable {
    case trending
    case popular
    case recommend

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recommend:
            "Recommend"
        case .trending:
            "Trending"
        case .popular:
            "Popular"
        }
    }
}

enum HomeFeedFilter: String, CaseIterable, Codable, Identifiable {
    case trakt
    case today
    case week
    case streaming
    case theaters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trakt:
            "Trakt"
        case .today:
            "Today"
        case .week:
            "This Week"
        case .streaming:
            "Streaming"
        case .theaters:
            "Theaters"
        }
    }
}

struct HomeFeedResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let data: HomeFeedPayload
}

struct HomeFeedPayload: Decodable, Equatable {
    let group: HomeFeedGroup
    let filter: HomeFeedFilter
    let region: String?
    let page: Int
    let hasMore: Bool
    let items: [HomePosterItem]

    enum CodingKeys: String, CodingKey {
        case group
        case filter
        case region
        case page
        case hasMore = "has_more"
        case items
    }
}

struct LibraryFeaturedMovieResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let data: LibraryFeaturedMoviePayload
}

struct LibraryFeaturedMoviePayload: Decodable, Equatable {
    let personalized: Bool
    let index: Int
    let total: Int
    let item: LibraryFeaturedMovie
}

struct LibraryFeaturedMovie: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let tmdbID: String
    let imdbID: String?
    let title: String
    let originalTitle: String?
    let year: String?
    let overview: String?
    let genres: [String]
    let runtimeMinutes: Int
    let posterPath: String?
    let backdropPath: String?
    let ratings: [HomeMediaRating]
    let reason: String?
    let score: Double?
    let tmdbURL: URL?
    let mediaServer: String?
    let mediaServerURL: URL?
    let playbackPositionTicks: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case tmdbID = "tmdbid"
        case imdbID = "imdbid"
        case title
        case originalTitle = "original_title"
        case year
        case overview
        case genres
        case runtimeMinutes = "runtime_minutes"
        case posterPath = "poster_proxy"
        case backdropPath = "backdrop_proxy"
        case ratings
        case reason
        case score
        case tmdbURL = "tmdb_url"
        case mediaServer = "media_server"
        case mediaServerURL = "media_server_url"
        case playbackPositionTicks = "playback_position_ticks"
    }

    init(
        id: String,
        tmdbID: String,
        imdbID: String? = nil,
        title: String,
        originalTitle: String? = nil,
        year: String? = nil,
        overview: String? = nil,
        genres: [String] = [],
        runtimeMinutes: Int = 0,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        ratings: [HomeMediaRating] = [],
        reason: String? = nil,
        score: Double? = nil,
        tmdbURL: URL? = nil,
        mediaServer: String? = nil,
        mediaServerURL: URL? = nil,
        playbackPositionTicks: Int64 = 0
    ) {
        self.id = id
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.overview = overview
        self.genres = genres
        self.runtimeMinutes = runtimeMinutes
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.ratings = ratings
        self.reason = reason
        self.score = score
        self.tmdbURL = tmdbURL
        self.mediaServer = mediaServer
        self.mediaServerURL = mediaServerURL
        self.playbackPositionTicks = playbackPositionTicks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        tmdbID = try container.decodeFlexibleString(forKey: .tmdbID)
        imdbID = try container.decodeFlexibleStringIfPresent(forKey: .imdbID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id
        originalTitle = try container.decodeIfPresent(String.self, forKey: .originalTitle)
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        runtimeMinutes = try container.decodeFlexibleIntIfPresent(forKey: .runtimeMinutes) ?? 0
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try container.decodeIfPresent(String.self, forKey: .backdropPath)
        ratings = try container.decodeIfPresent([HomeMediaRating].self, forKey: .ratings) ?? []
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        score = try container.decodeFlexibleDoubleIfPresent(forKey: .score)
        tmdbURL = try container.decodeIfPresent(URL.self, forKey: .tmdbURL)
        mediaServer = try container.decodeIfPresent(String.self, forKey: .mediaServer)
        mediaServerURL = try container.decodeIfPresent(URL.self, forKey: .mediaServerURL)
        playbackPositionTicks = Int64(
            try container.decodeFlexibleIntIfPresent(
                forKey: .playbackPositionTicks
            ) ?? 0
        )
    }
}

struct ForYouResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let data: ForYouPayload
}

struct ForYouPayload: Decodable, Equatable {
    let personalized: Bool
    let sections: [ForYouSection]
}

struct ForYouSection: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let title: String
    let subtitle: String?
    let items: [ForYouItem]
}

struct ForYouItem: Decodable, Equatable, Hashable, Identifiable {
    #if os(tvOS)
    private(set) var resumeSeason: Int?
    private(set) var resumeEpisode: Int?
    #endif
    let key: String
    let local: Bool
    let isTV: Bool
    let itemID: String
    let tmdbID: String
    let title: String
    let displayTitle: String?
    var headline: String { displayTitle?.nilIfEmpty ?? title }
    var secondTitle: String? { headline == title ? nil : title.nilIfEmpty }
    let year: String?
    let overview: String?
    let genres: [String]
    let runtimeMinutes: Int
    let imagePath: String?
    let backdropPath: String?
    let rating: HomeMediaRating?
    let reason: String?
    let mediaServer: String?
    let mediaServerURL: URL?
    let progressPercent: Double
    let playbackPositionTicks: Int64

    var id: String { key }

    enum CodingKeys: String, CodingKey {
        case key
        case local
        case type
        case itemID = "item_id"
        case tmdbID = "tmdbid"
        case title
        case displayTitle = "display_title"
        case year
        case overview
        case genres
        case runtimeMinutes = "runtime_minutes"
        case imagePath = "image"
        case backdropPath = "backdrop"
        case rating
        case reason
        case mediaServer = "media_server"
        case mediaServerURL = "media_server_url"
        case progressPercent = "progress_percent"
        case playbackPositionTicks = "playback_position_ticks"
        #if os(tvOS)
        case resumeSeason = "season"
        case resumeEpisode = "spec_episode"
        #endif
    }

    init(
        key: String,
        local: Bool,
        itemID: String,
        tmdbID: String,
        title: String,
        isTV: Bool = false,
        displayTitle: String? = nil,
        year: String? = nil,
        overview: String? = nil,
        genres: [String] = [],
        runtimeMinutes: Int = 0,
        imagePath: String? = nil,
        backdropPath: String? = nil,
        rating: HomeMediaRating? = nil,
        reason: String? = nil,
        mediaServer: String? = nil,
        mediaServerURL: URL? = nil,
        progressPercent: Double = 0,
        playbackPositionTicks: Int64 = 0
    ) {
        self.key = key
        self.local = local
        self.isTV = isTV
        self.itemID = itemID
        self.tmdbID = tmdbID
        self.title = title
        self.displayTitle = displayTitle
        self.year = year
        self.overview = overview
        self.genres = genres
        self.runtimeMinutes = runtimeMinutes
        self.imagePath = imagePath
        self.backdropPath = backdropPath
        self.rating = rating
        self.reason = reason
        self.mediaServer = mediaServer
        self.mediaServerURL = mediaServerURL
        self.progressPercent = progressPercent
        self.playbackPositionTicks = playbackPositionTicks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decodeFlexibleString(forKey: .key)
        local = try container.decodeFlexibleBoolIfPresent(forKey: .local) ?? false
        isTV = try container.decodeIfPresent(String.self, forKey: .type) == "TV"
        #if os(tvOS)
        if isTV, local, let season = try? container.decodeFlexibleIntIfPresent(forKey: .resumeSeason),
           let episode = try? container.decodeFlexibleIntIfPresent(forKey: .resumeEpisode),
           (1...999).contains(season), (1...9999).contains(episode) {
            resumeSeason = season
            resumeEpisode = episode
        }
        #endif
        itemID = try container.decodeFlexibleStringIfPresent(forKey: .itemID) ?? ""
        tmdbID = try container.decodeFlexibleStringIfPresent(forKey: .tmdbID) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? key
        displayTitle = try container.decodeIfPresent(String.self, forKey: .displayTitle)
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        genres = try container.decodeIfPresent(
            [String].self,
            forKey: .genres
        ) ?? []
        runtimeMinutes = try container.decodeFlexibleIntIfPresent(
            forKey: .runtimeMinutes
        ) ?? 0
        imagePath = try container.decodeIfPresent(String.self, forKey: .imagePath)
        backdropPath = try container.decodeIfPresent(String.self, forKey: .backdropPath)
        rating = try container.decodeIfPresent(HomeMediaRating.self, forKey: .rating)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        mediaServer = try container.decodeIfPresent(String.self, forKey: .mediaServer)
        let mediaServerURLString = try container.decodeIfPresent(
            String.self,
            forKey: .mediaServerURL
        )
        mediaServerURL = mediaServerURLString?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            .flatMap(URL.init(string:))
        progressPercent = try container.decodeFlexibleDoubleIfPresent(
            forKey: .progressPercent
        ) ?? 0
        playbackPositionTicks = Int64(
            try container.decodeFlexibleIntIfPresent(
                forKey: .playbackPositionTicks
            ) ?? 0
        )
    }
}

struct ForYouFeedbackResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let data: ForYouFeedbackPayload
}

struct ForYouFeedbackPayload: Decodable, Equatable {
    let undoToken: String?

    enum CodingKeys: String, CodingKey {
        case undoToken = "undo_token"
    }
}

struct HomeMediaRating: Decodable, Equatable, Hashable {
    let source: String
    let label: String
    let value: Double?
    let maxValue: Double?
    let displayText: String
    let url: URL?
    var traktID: String?

    enum CodingKeys: String, CodingKey {
        case source
        case label
        case value
        case maxValue = "max"
        case displayText = "display"
        case url
        case traktID = "trakt_id"
    }

    init(
        source: String,
        label: String,
        value: Double? = nil,
        maxValue: Double? = nil,
        displayText: String,
        url: URL? = nil
    ) {
        self.source = source
        self.label = label
        self.value = value
        self.maxValue = maxValue
        self.displayText = displayText
        self.url = url
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? source.uppercased()
        value = try container.decodeFlexibleDoubleIfPresent(forKey: .value)
        maxValue = try container.decodeFlexibleDoubleIfPresent(forKey: .maxValue)
        displayText = try container.decodeFlexibleStringIfPresent(forKey: .displayText)
            ?? HomeMediaRating.defaultDisplayText(for: value)
            ?? ""
        url = HomeMediaRating.ratingURL(from: try container.decodeFlexibleStringIfPresent(forKey: .url))
        traktID = try? container.decodeFlexibleStringIfPresent(forKey: .traktID)
    }

    private static func defaultDisplayText(for value: Double?) -> String? {
        guard let value else {
            return nil
        }
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }

    private static func ratingURL(from text: String?) -> URL? {
        guard let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedText.isEmpty,
              let url = URL(string: trimmedText),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else {
            return nil
        }
        return url
    }
}

struct HomePosterItem: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let tmdbID: String
    let title: String
    let type: String
    let mediaType: String?
    let year: String?
    let voteText: String?
    let ratings: [HomeMediaRating]
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let isFavorite: Bool
    let rssID: String?

    enum CodingKeys: String, CodingKey {
        case id
        case tmdbID = "tmdbid"
        case originalID = "orgid"
        case title
        case type
        case mediaType = "media_type"
        case year
        case vote
        case ratings
        case posterPath = "image"
        case backdropPath = "backdrop"
        case overview
        case isFavorite = "fav"
        case rssID = "rssid"
    }

    init(
        id: String,
        tmdbID: String? = nil,
        title: String,
        type: String,
        mediaType: String? = nil,
        year: String? = nil,
        voteText: String? = nil,
        ratings: [HomeMediaRating] = [],
        posterPath: String? = nil,
        backdropPath: String? = nil,
        overview: String? = nil,
        isFavorite: Bool = false,
        rssID: String? = nil
    ) {
        self.id = id
        self.tmdbID = tmdbID ?? id
        self.title = title
        self.type = type
        self.mediaType = mediaType
        self.year = year
        self.voteText = voteText
        self.ratings = ratings
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.overview = overview
        self.isFavorite = isFavorite
        self.rssID = rssID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        tmdbID = (try? container.decodeFlexibleString(forKey: .tmdbID)) ?? id
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType)
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        voteText = try container.decodeFlexibleStringIfPresent(forKey: .vote)
        var scores = try container.decodeIfPresent([HomeMediaRating].self, forKey: .ratings) ?? []
        // Legacy mobile/home carries Trakt's ID on the card. Older servers may copy the TMDB ID here.
        if let index = scores.firstIndex(where: { $0.visibleSource == "trakt" }), scores[index].traktID == nil,
           let original = try? container.decodeFlexibleStringIfPresent(forKey: .originalID),
           original != tmdbID, original != id {
            scores[index].traktID = original
        }
        ratings = scores
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try container.decodeIfPresent(String.self, forKey: .backdropPath)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        isFavorite = try container.decodeFlexibleBoolIfPresent(forKey: .isFavorite) ?? false
        rssID = try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .rssID)
    }

    func merged(with detail: HomeMediaDetail) -> HomePosterItem {
        HomePosterItem(
            id: id,
            tmdbID: detail.tmdbID.isEmpty ? tmdbID : detail.tmdbID,
            title: detail.title?.nilIfEmpty ?? title,
            type: type,
            mediaType: mediaType,
            year: detail.year?.nilIfEmpty ?? year,
            voteText: detail.voteText?.nilIfEmpty ?? voteText,
            ratings: detail.ratings.isEmpty ? ratings : detail.ratings,
            posterPath: detail.posterPath?.nilIfEmpty ?? posterPath,
            backdropPath: detail.backdropPath?.nilIfEmpty ?? backdropPath,
            overview: detail.overview?.nilIfEmpty ?? overview,
            isFavorite: detail.isFavorite ?? isFavorite,
            rssID: detail.rssID ?? rssID
        )
    }
}

struct HomeMediaDetailResponse: Decodable, Equatable {
    let code: Int
    let success: Bool?
    let message: String?
    let msg: String?
    let data: HomeMediaDetail?

    enum CodingKeys: String, CodingKey {
        case code
        case success
        case message
        case msg
        case data
    }

    private struct NestedDataEnvelope: Decodable, Equatable {
        let data: HomeMediaDetail?
    }

    init(code: Int, success: Bool? = nil, message: String? = nil, msg: String? = nil, data: HomeMediaDetail?) {
        self.code = code
        self.success = success
        self.message = message
        self.msg = msg
        self.data = data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decodeIfPresent(Int.self, forKey: .code) ?? 0
        success = try container.decodeIfPresent(Bool.self, forKey: .success)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        msg = try container.decodeIfPresent(String.self, forKey: .msg)

        if let directData = try? container.decode(HomeMediaDetail.self, forKey: .data),
           !directData.isEmptyPayload {
            data = directData
        } else {
            data = (try? container.decode(NestedDataEnvelope.self, forKey: .data))?.data
        }
    }
}

struct HomeMediaDetail: Decodable, Equatable, Hashable {
    let tmdbID: String
    let title: String?
    let year: String?
    let voteText: String?
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let isFavorite: Bool?
    let rssID: String?
    let ratings: [HomeMediaRating]
    let genres: [String]
    let runtime: String?
    let facts: [HomeMediaFact]
    let crews: [HomeMediaCrew]
    let actors: [HomeMediaActor]
    let link: URL?
    let doubanLink: URL?

    enum CodingKeys: String, CodingKey {
        case tmdbID = "tmdbid"
        case title
        case year
        case vote
        case posterPath = "image"
        case backdropPaths = "background"
        case overview
        case isFavorite = "fav"
        case rssID = "rssid"
        case ratings
        case genres
        case runtime
        case fact
        case crews
        case actors
        case link
        case doubanLink = "douban_link"
    }

    init(
        tmdbID: String,
        title: String? = nil,
        year: String? = nil,
        voteText: String? = nil,
        posterPath: String? = nil,
        backdropPath: String? = nil,
        overview: String? = nil,
        isFavorite: Bool? = nil,
        rssID: String? = nil,
        ratings: [HomeMediaRating] = [],
        genres: [String] = [],
        runtime: String? = nil,
        facts: [HomeMediaFact] = [],
        crews: [HomeMediaCrew] = [],
        actors: [HomeMediaActor] = [],
        link: URL? = nil,
        doubanLink: URL? = nil
    ) {
        self.tmdbID = tmdbID
        self.title = title
        self.year = year
        self.voteText = voteText
        self.posterPath = posterPath
        self.backdropPath = backdropPath
        self.overview = overview
        self.isFavorite = isFavorite
        self.rssID = rssID
        self.ratings = ratings
        self.genres = genres
        self.runtime = runtime
        self.facts = facts
        self.crews = crews
        self.actors = actors
        self.link = link
        self.doubanLink = doubanLink
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tmdbID = (try? container.decodeFlexibleString(forKey: .tmdbID)) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title)
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        voteText = try container.decodeFlexibleStringIfPresent(forKey: .vote)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try Self.firstBackdropPath(from: container)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        isFavorite = try container.decodeFlexibleBoolIfPresent(forKey: .isFavorite)
        rssID = try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .rssID)
        ratings = try container.decodeIfPresent([HomeMediaRating].self, forKey: .ratings) ?? []
        genres = Self.decodeGenres(from: container)
        runtime = try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .runtime)
        facts = Self.decodeKeyValueRows(from: container, forKey: .fact).map {
            HomeMediaFact(title: $0.title, value: $0.value)
        }
        crews = try container.decodeIfPresent([HomeMediaCrew].self, forKey: .crews) ?? []
        actors = try container.decodeIfPresent([HomeMediaActor].self, forKey: .actors) ?? []
        link = Self.externalURL(from: try container.decodeFlexibleStringIfPresent(forKey: .link))
        doubanLink = Self.externalURL(from: try container.decodeFlexibleStringIfPresent(forKey: .doubanLink))
    }

    private static func firstBackdropPath(from container: KeyedDecodingContainer<CodingKeys>) throws -> String? {
        if let paths = try? container.decode([String].self, forKey: .backdropPaths) {
            return paths.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .backdropPaths)
    }

    private static func decodeGenres(from container: KeyedDecodingContainer<CodingKeys>) -> [String] {
        if let values = try? container.decode([String].self, forKey: .genres) {
            return values.compactMap(\.nilIfEmpty)
        }
        if let text = try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .genres) {
            return text
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return []
    }

    private static func decodeKeyValueRows(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> [HomeMediaKeyValueRow] {
        guard let nested = try? container.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key) else {
            return []
        }
        return nested.allKeys.sorted { lhs, rhs in
            compareKeyValueRowTitles(lhs.stringValue, rhs.stringValue)
        }.compactMap { rowKey in
            guard let value = try? nested.decodeFlexibleStringIfPresent(forKey: rowKey)?.nilIfEmpty else {
                return nil
            }
            return HomeMediaKeyValueRow(title: rowKey.stringValue, value: value)
        }
    }

    private static func compareKeyValueRowTitles(_ lhs: String, _ rhs: String) -> Bool {
        let lhsRank = preferredKeyValueRowTitleRanks[lhs] ?? Int.max
        let rhsRank = preferredKeyValueRowTitleRanks[rhs] ?? Int.max
        if lhsRank != rhsRank {
            return lhsRank < rhsRank
        }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static let preferredKeyValueRowTitleRanks: [String: Int] = [
        "状态": 0,
        "Status": 0,
        "类型": 1,
        "Type": 1,
        "上映日期": 2,
        "首播日期": 2,
        "Release Date": 2,
        "Air Date": 2,
        "原始语言": 3,
        "Original Language": 3,
        "运行时间": 4,
        "Runtime": 4
    ]

    fileprivate static func externalURL(from text: String?) -> URL? {
        guard let text = text?.nilIfEmpty,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else {
            return nil
        }
        return url
    }

    fileprivate var isEmptyPayload: Bool {
        tmdbID.isEmpty &&
            title == nil &&
            year == nil &&
            voteText == nil &&
            posterPath == nil &&
            backdropPath == nil &&
            overview == nil &&
            isFavorite == nil &&
            rssID == nil &&
            ratings.isEmpty &&
            genres.isEmpty &&
            runtime == nil &&
            facts.isEmpty &&
            crews.isEmpty &&
            actors.isEmpty &&
            link == nil &&
            doubanLink == nil
    }
}

private struct HomeMediaKeyValueRow: Equatable, Hashable {
    let title: String
    let value: String
}

struct HomeMediaFact: Equatable, Hashable {
    let title: String
    let value: String
}

struct HomeMediaCrew: Decodable, Equatable, Hashable, Identifiable {
    let title: String
    let name: String

    var id: String { "\(title)-\(name)" }

    private enum CodingKeys: String, CodingKey {
        case title
        case name
        case job
        case role
    }

    init(title: String, name: String) {
        self.title = title
        self.name = name
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            let knownTitle = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .title))
                ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .name))
            let knownName = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .job))
                ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .role))
            if let knownTitle, let knownName {
                title = knownTitle
                name = knownName
                return
            }
        }

        let dynamicContainer = try decoder.container(keyedBy: DynamicCodingKey.self)
        guard let firstKey = dynamicContainer.allKeys.first,
              let value = try dynamicContainer.decodeFlexibleStringIfPresent(forKey: firstKey)?.nilIfEmpty else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected crew key-value row")
            )
        }
        title = firstKey.stringValue
        name = value
    }
}

struct HomeMediaActor: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String
    let originalName: String?
    let imagePath: String?
    let role: String?
    let profileURL: URL?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case originalName = "original_name"
        case imagePath = "image"
        case role
        case character
        case profile
        case profilePath = "profile_path"
    }

    init(
        id: String,
        name: String,
        originalName: String? = nil,
        imagePath: String? = nil,
        role: String? = nil,
        profileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.originalName = originalName
        self.imagePath = imagePath
        self.role = role
        self.profileURL = profileURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeFlexibleString(forKey: .id))
            ?? (try? container.decodeFlexibleString(forKey: .name))
            ?? UUID().uuidString
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        originalName = try container.decodeNonEmptyFlexibleStringIfPresent(forKey: .originalName)
        imagePath = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .imagePath))
            ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .profilePath))
        role = (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .role))
            ?? (try? container.decodeNonEmptyFlexibleStringIfPresent(forKey: .character))
        profileURL = HomeMediaDetail.externalURL(from: try container.decodeFlexibleStringIfPresent(forKey: .profile))
    }
}

private struct DynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

struct MediaCandidate: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let title: String
    let year: String?
    let mediaType: String?
    let vote: String?
    let posterPath: String?
    let tmdbID: String?
    let overview: String?
    let link: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case year
        case type
        case mediaType = "media_type"
        case vote
        case posterPath = "image"
        case tmdbID = "tmdb_id"
        case overview
        case link
    }

    init(
        id: String,
        title: String,
        year: String?,
        mediaType: String?,
        vote: String?,
        posterPath: String?,
        tmdbID: String?,
        overview: String?,
        link: String?
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.mediaType = mediaType
        self.vote = vote
        self.posterPath = posterPath
        self.tmdbID = tmdbID
        self.overview = overview
        self.link = link
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        mediaType = (try? container.decode(String.self, forKey: .mediaType))
            ?? (try? container.decode(String.self, forKey: .type))
        vote = try container.decodeFlexibleStringIfPresent(forKey: .vote)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        tmdbID = try container.decodeFlexibleStringIfPresent(forKey: .tmdbID)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        link = try container.decodeIfPresent(String.self, forKey: .link)
        id = (try? container.decodeFlexibleString(forKey: .id)) ?? tmdbID ?? title
    }
}

struct SearchMediaResult: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let title: String
    let year: String?
    let mediaType: String?
    let posterPath: String?
    let overview: String?
    let existsInLibrary: Bool
    let torrents: [SearchTorrent]
    let torrentSections: [SearchTorrentSeasonSection]

    enum CodingKeys: String, CodingKey {
        case id = "key"
        case title
        case year
        case mediaType = "type"
        case posterPath = "poster"
        case imagePath = "image"
        case overview
        case existsInLibrary = "exist"
        case torrentDict = "torrent_dict"
        case torrentOrder = "torrent_order"
    }

    init(
        id: String,
        title: String,
        year: String? = nil,
        mediaType: String? = nil,
        posterPath: String? = nil,
        overview: String? = nil,
        existsInLibrary: Bool = false,
        torrents: [SearchTorrent] = [],
        torrentSections: [SearchTorrentSeasonSection] = []
    ) {
        self.id = id
        self.title = title
        self.year = year
        self.mediaType = mediaType
        self.posterPath = posterPath
        self.overview = overview
        self.existsInLibrary = existsInLibrary
        self.torrents = torrents
        self.torrentSections = torrentSections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType)
        posterPath = (try? container.decode(String.self, forKey: .posterPath))
            ?? (try? container.decode(String.self, forKey: .imagePath))
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        existsInLibrary = try container.decodeIfPresent(Bool.self, forKey: .existsInLibrary) ?? false
        torrentSections = Self.decodeTorrentSections(from: container)
        torrents = torrentSections.flatMap(\.torrents)
    }

    private static func decodeTorrentSections(from container: KeyedDecodingContainer<CodingKeys>) -> [SearchTorrentSeasonSection] {
        if let seasonEntries = try? container.decode([SearchOrderedSeasonTorrentEntry].self, forKey: .torrentOrder) {
            return seasonEntries.map { entry in
                SearchTorrentSeasonSection(seasonKey: entry.seasonKey, groups: entry.qualityGroups)
            }
        }
        if let seasonEntries = try? container.decode([SearchSeasonTorrentEntry].self, forKey: .torrentDict) {
            return seasonEntries.map { entry in
                SearchTorrentSeasonSection(seasonKey: entry.seasonKey, groups: entry.qualityGroups)
            }
        }
        if let seasonEntries = try? container.decodeOrderedEntries(SearchTorrentGroupEntries.self, forKey: .torrentDict) {
            return seasonEntries.map { seasonKey, groupEntries in
                SearchTorrentSeasonSection(
                    seasonKey: seasonKey,
                    groups: SearchTorrentSeasonSection.qualityGroups(from: groupEntries.entries)
                )
            }
        }
        return []
    }
}

struct SearchTorrentSeasonSection: Equatable, Hashable, Identifiable {
    let seasonKey: String
    let groups: [SearchTorrentQualityGroup]

    var id: String { seasonKey }

    var isMovieSection: Bool {
        seasonKey == "MOV"
    }

    var displayTitle: String {
        isMovieSection ? "Movie" : seasonKey
    }

    var torrents: [SearchTorrent] {
        groups.flatMap(\.torrents)
    }

    fileprivate static func qualityGroups(from groupEntries: [(String, SearchTorrentGroup)]) -> [SearchTorrentQualityGroup] {
        groupEntries
            .map { groupKey, group in
                SearchTorrentQualityGroup(
                    groupKey: groupKey,
                    restype: group.restype,
                    respix: group.respix,
                    total: group.groupTotal ?? group.torrents.count,
                    torrents: group.torrents
                )
            }
    }
}

struct SearchTorrentQualityGroup: Equatable, Hashable, Identifiable {
    let groupKey: String
    let restype: String?
    let respix: String?
    let total: Int
    let torrents: [SearchTorrent]

    var id: String { groupKey }

    var restypeDisplay: String {
        normalized(restype) ?? normalized(torrents.first?.restype) ?? "Unknown Media"
    }

    var respixDisplay: String {
        normalized(respix) ?? normalized(torrents.first?.respix) ?? "Unknown Resolution"
    }

    private func normalized(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}

private struct SearchTorrentGroupInfo: Decodable {
    let restype: String?
    let respix: String?

    enum CodingKeys: String, CodingKey {
        case restype
        case respix
    }
}

private struct SearchSeasonTorrentEntry: Decodable {
    let seasonKey: String
    let groupEntries: [(String, SearchTorrentGroup)]

    var torrents: [SearchTorrent] {
        qualityGroups.flatMap(\.torrents)
    }

    var qualityGroups: [SearchTorrentQualityGroup] {
        SearchTorrentSeasonSection.qualityGroups(from: groupEntries)
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        seasonKey = try container.decode(String.self)
        groupEntries = try container.decode(SearchTorrentGroupEntries.self).entries
    }
}

private struct SearchOrderedSeasonTorrentEntry: Decodable {
    let seasonKey: String
    let groupEntries: [(String, SearchTorrentGroup)]

    var qualityGroups: [SearchTorrentQualityGroup] {
        SearchTorrentSeasonSection.qualityGroups(from: groupEntries)
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        seasonKey = try container.decode(String.self)
        groupEntries = try container.decode([SearchTorrentGroupEntry].self).map { ($0.key, $0.value) }
    }
}

private struct SearchTorrentGroupEntry: Decodable {
    let key: String
    let value: SearchTorrentGroup

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        key = try container.decode(String.self)
        value = try container.decode(SearchTorrentGroup.self)
    }
}

private struct SearchTorrentGroupEntries: Decodable {
    let entries: [(String, SearchTorrentGroup)]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicCodingKey.self)
        entries = try container.allKeys.map { key in
            (key.stringValue, try container.decode(SearchTorrentGroup.self, forKey: key))
        }
    }
}

private struct SearchTorrentGroup: Decodable {
    let groupInfo: SearchTorrentGroupInfo?
    let groupTotal: Int?
    let groupTorrentEntries: [(String, SearchTorrentUnique)]

    var restype: String? {
        groupInfo?.restype ?? torrents.first?.restype
    }

    var respix: String? {
        groupInfo?.respix ?? torrents.first?.respix
    }

    var torrents: [SearchTorrent] {
        groupTorrentEntries
            .flatMap { _, unique in
                unique.torrentList
            }
    }

    enum CodingKeys: String, CodingKey {
        case groupInfo = "group_info"
        case groupTotal = "group_total"
        case groupTorrents = "group_torrents"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groupInfo = try container.decodeIfPresent(SearchTorrentGroupInfo.self, forKey: .groupInfo)
        groupTotal = try container.decodeFlexibleIntIfPresent(forKey: .groupTotal)
        if let orderedEntries = try? container.decode([SearchTorrentUniqueEntry].self, forKey: .groupTorrents) {
            groupTorrentEntries = orderedEntries.map { ($0.key, $0.value) }
        } else {
            groupTorrentEntries = (try? container.decodeOrderedEntries(SearchTorrentUnique.self, forKey: .groupTorrents)) ?? []
        }
    }
}

private struct SearchTorrentUniqueEntry: Decodable {
    let key: String
    let value: SearchTorrentUnique

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        key = try container.decode(String.self)
        value = try container.decode(SearchTorrentUnique.self)
    }
}

private struct SearchTorrentUnique: Decodable {
    let torrentList: [SearchTorrent]

    enum CodingKeys: String, CodingKey {
        case torrentList = "torrent_list"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        torrentList = try container.decodeIfPresent([SearchTorrent].self, forKey: .torrentList) ?? []
    }
}

struct SearchTorrent: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let site: String?
    let torrentName: String
    let description: String?
    let pageURL: String?
    let size: String?
    let respix: String?
    let restype: String?
    let reseffect: String?
    let releasegroup: String?
    let videoEncode: String?
    let seeders: Int?
    let uploadValue: Double?
    let downloadValue: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case site
        case torrentName = "torrent_name"
        case description
        case pageURL = "pageurl"
        case size
        case respix
        case restype
        case reseffect
        case releasegroup
        case videoEncode = "video_encode"
        case seeders
        case uploadValue = "uploadvalue"
        case downloadValue = "downloadvalue"
    }

    init(
        id: String,
        site: String? = nil,
        torrentName: String,
        description: String? = nil,
        pageURL: String? = nil,
        size: String? = nil,
        respix: String? = nil,
        restype: String? = nil,
        reseffect: String? = nil,
        releasegroup: String? = nil,
        videoEncode: String? = nil,
        seeders: Int? = nil,
        uploadValue: Double? = nil,
        downloadValue: Double? = nil
    ) {
        self.id = id
        self.site = site
        self.torrentName = torrentName
        self.description = description
        self.pageURL = pageURL
        self.size = size
        self.respix = respix
        self.restype = restype
        self.reseffect = reseffect
        self.releasegroup = releasegroup
        self.videoEncode = videoEncode
        self.seeders = seeders
        self.uploadValue = uploadValue
        self.downloadValue = downloadValue
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        site = try container.decodeIfPresent(String.self, forKey: .site)
        torrentName = try container.decodeIfPresent(String.self, forKey: .torrentName) ?? id
        description = try container.decodeIfPresent(String.self, forKey: .description)
        pageURL = try container.decodeIfPresent(String.self, forKey: .pageURL)
        size = try container.decodeIfPresent(String.self, forKey: .size)
        respix = try container.decodeIfPresent(String.self, forKey: .respix)
        restype = try container.decodeIfPresent(String.self, forKey: .restype)
        reseffect = try container.decodeIfPresent(String.self, forKey: .reseffect)
        releasegroup = try container.decodeIfPresent(String.self, forKey: .releasegroup)
        videoEncode = try container.decodeIfPresent(String.self, forKey: .videoEncode)
        seeders = try container.decodeFlexibleIntIfPresent(forKey: .seeders)
        uploadValue = try container.decodeFlexibleDoubleIfPresent(forKey: .uploadValue)
        downloadValue = try container.decodeFlexibleDoubleIfPresent(forKey: .downloadValue)
    }
}

struct SubscriptionItem: Decodable, Equatable, Hashable, Identifiable {
    let id: String
    let tmdbID: String?
    let name: String
    let year: String?
    let season: String?
    let state: String?
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let totalEpisodes: Int?
    let currentEpisode: Int?
    let missingEpisodes: Int?
    let upgrading: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case tmdbID = "tmdbid"
        case name
        case year
        case season
        case state
        case posterPath = "poster"
        case image
        case total
        case overview
        case totalEpisodes = "total_ep"
        case currentEpisode = "current_ep"
        case missingEpisodes = "lack"
        case upgrading = "over_edition"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        tmdbID = try container.decodeFlexibleStringIfPresent(forKey: .tmdbID)?.nilIfEmpty
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        year = try container.decodeFlexibleStringIfPresent(forKey: .year)
        season = try container.decodeFlexibleStringIfPresent(forKey: .season)
        state = try container.decodeIfPresent(String.self, forKey: .state)
        backdropPath = try container.decodeIfPresent(String.self, forKey: .image)?.nilIfEmpty
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)?.nilIfEmpty ?? backdropPath
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        totalEpisodes = try container.decodeFlexibleIntIfPresent(forKey: .totalEpisodes)
            ?? container.decodeFlexibleIntIfPresent(forKey: .total)
        currentEpisode = try container.decodeFlexibleIntIfPresent(forKey: .currentEpisode)
        missingEpisodes = try container.decodeFlexibleIntIfPresent(forKey: .missingEpisodes)
        upgrading = try container.decodeFlexibleBoolIfPresent(forKey: .upgrading) ?? false
    }
}

struct AddSubscriptionRequest: Equatable {
    enum MediaType: String {
        case movie = "MOV"
        case tv = "TV"
    }

    var name: String
    var mediaType: MediaType
    var year: String?
    var keyword: String?
    var season: Int?
    var mediaID: String?

    var formFields: [String: String?] {
        [
            "name": name,
            "type": mediaType.rawValue,
            "year": year,
            "keyword": keyword,
            "season": season.map(String.init),
            "mediaid": mediaID
        ]
    }
}

enum NastoolAPIError: LocalizedError, Equatable {
    case invalidBaseURL
    case invalidResponse
    case httpStatus(Int)
    case authorizationFailure(String)
    case serverMessage(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            "Invalid server URL."
        case .invalidResponse:
            "Invalid server response."
        case .httpStatus(let status):
            "Server returned HTTP \(status)."
        case .authorizationFailure(let message):
            message
        case .serverMessage(let message):
            message
        }
    }
}

extension KeyedDecodingContainer {
    func decodeOrderedEntries<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> [(String, Value)] {
        let nested = try nestedContainer(keyedBy: DynamicCodingKey.self, forKey: key)
        return try nested.allKeys.map { nestedKey in
            (nestedKey.stringValue, try nested.decode(Value.self, forKey: nestedKey))
        }
    }

    func decodeFlexibleString(forKey key: Key) throws -> String {
        if let value = try? decode(String.self, forKey: key) {
            return value
        }
        if let value = try? decode(Int.self, forKey: key) {
            return String(value)
        }
        if let value = try? decode(Double.self, forKey: key) {
            return String(value)
        }
        throw DecodingError.valueNotFound(
            String.self,
            DecodingError.Context(codingPath: codingPath + [key], debugDescription: "Missing string-compatible value")
        )
    }

    func decodeFlexibleStringIfPresent(forKey key: Key) throws -> String? {
        if !contains(key) {
            return nil
        }
        if try decodeNil(forKey: key) {
            return nil
        }
        return try decodeFlexibleString(forKey: key)
    }

    func decodeNonEmptyFlexibleStringIfPresent(forKey key: Key) throws -> String? {
        guard let value = try decodeFlexibleStringIfPresent(forKey: key) else {
            return nil
        }

        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedValue.isEmpty || trimmedValue == "0" {
            return nil
        }
        return trimmedValue
    }

    func decodeFlexibleDoubleIfPresent(forKey key: Key) throws -> Double? {
        if !contains(key) {
            return nil
        }
        if try decodeNil(forKey: key) {
            return nil
        }
        if let value = try? decode(Double.self, forKey: key) {
            return value
        }
        if let value = try? decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let value = try? decode(String.self, forKey: key) {
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func decodeFlexibleIntIfPresent(forKey key: Key) throws -> Int? {
        if let intValue = try? decode(Int.self, forKey: key) {
            return intValue
        }
        if let stringValue = try? decode(String.self, forKey: key) {
            return Int(stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let doubleValue = try? decode(Double.self, forKey: key) {
            return Int(doubleValue)
        }
        return nil
    }

    func decodeFlexibleBoolIfPresent(forKey key: Key) throws -> Bool? {
        if !contains(key) {
            return nil
        }
        if try decodeNil(forKey: key) {
            return nil
        }
        if let boolValue = try? decode(Bool.self, forKey: key) {
            return boolValue
        }
        if let intValue = try? decode(Int.self, forKey: key) {
            return intValue != 0
        }
        if let stringValue = try? decode(String.self, forKey: key) {
            let normalized = stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "yes", "y"].contains(normalized) {
                return true
            }
            if ["false", "no", "n", ""].contains(normalized) {
                return false
            }
            if let intValue = Int(normalized) {
                return intValue != 0
            }
        }
        return nil
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : self
    }
}
