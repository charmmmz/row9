import Foundation
import CryptoKit
import OSLog

private let mobileDownloadDebugLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.charm.row9",
    category: "MobileDownloadDebug"
)

enum SessionRenewalError: Error { case revoked }

enum FilmSearchProvider: String, CaseIterable, Sendable {
    case tmdb, douban

    var title: String { self == .tmdb ? "TMDB" : "豆瓣" }
}

final class NastoolAPIClient: @unchecked Sendable {
    typealias TokenProvider = @MainActor @Sendable (_ rejected: String?) async throws -> String
    let baseURL: URL
    private let accountName: String?

    var homeLayoutKey: String? {
        accountScope().map { "discovery.layout." + $0 }
    }

    var calendarFiltersKey: String? {
        accountScope().map { "calendar.filters." + $0 }
    }

    func notificationScope(deviceID: String) -> String? {
        accountScope(deviceID: deviceID)
    }

    private func accountScope(deviceID: String? = nil) -> String? {
        guard let accountName else { return nil }
        let value = [baseURL.absoluteString, accountName, deviceID].compactMap { $0 }.joined(separator: "\n")
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private let session: URLSession
    private let token: String?
    private let fallbackToken: String?
    private let decoder: JSONDecoder
    private let tokenProvider: TokenProvider?
    private let onSessionExpired: @MainActor @Sendable () -> Void

    init(
        baseURL: URL,
        accountName: String? = nil,
        session: URLSession = .shared,
        token: String? = nil,
        fallbackToken: String? = nil,
        decoder: JSONDecoder = JSONDecoder(),
        tokenProvider: TokenProvider? = nil,
        onSessionExpired: @escaping @MainActor @Sendable () -> Void = {}
    ) {
        self.baseURL = baseURL
        self.accountName = accountName
        self.session = session
        self.token = token
        self.fallbackToken = fallbackToken
        self.decoder = decoder
        self.tokenProvider = tokenProvider
        self.onSessionExpired = onSessionExpired
    }

    // This surface is always personal. Never retry a failed session with the server API key.
    func companion<Value: Decodable>(
        _ path: String, query: [String: String] = [:], body: [String: any Sendable]? = nil
    ) async throws -> Value {
        try await personal(path: "/api/v1/mobile/companion/" + path, query: query, body: body)
    }

    func searchFilms(
        _ term: String, library: Bool, page: Int, filters: [String: String] = [:], provider: FilmSearchProvider = .tmdb
    ) async throws -> CompanionPage {
        var query = ["q": term, "scope": library ? "library" : "online",
                     "source": library ? "tmdb" : provider.rawValue, "page": String(page)]
        if library {
            for key in ["lossless_surround", "resolution", "effect", "subtitles", "copies", "type", "sort"] {
                query[key] = filters[key]
            }
        }
        return try await personal(path: "/api/v1/search/films", query: query, body: nil)
    }

    private func personal<Value: Decodable>(
        path: String, query: [String: String], body: [String: any Sendable]?
    ) async throws -> Value {
        let endpoint = try endpointURL(path: path)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw NastoolAPIError.invalidBaseURL
        }
        if !query.isEmpty {
            parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = parts.url else { throw NastoolAPIError.invalidBaseURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await perform(request: request, acceptSuccessfulCommandBodyOnHTTPError: false)
    }

    func makeFormRequest(path: String, fields: [String: String?] = [:], includeAuth: Bool = true) throws -> URLRequest {
        try makeFormRequest(path: path, fields: fields, includeAuth: includeAuth, authorization: token)
    }

    private func makeFormRequest(
        path: String,
        fields: [String: String?],
        includeAuth: Bool,
        authorization: String?
    ) throws -> URLRequest {
        var request = URLRequest(
            url: try endpointURL(path: path),
            cachePolicy: .reloadIgnoringLocalCacheData
        )
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if includeAuth, let authorization, !authorization.isEmpty {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = formEncoded(fields: fields)
        return request
    }

    func makeWebSocketRequest(path: String, includeAuth: Bool = true) throws -> URLRequest {
        let httpURL = try endpointURL(path: path)
        guard var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false) else {
            throw NastoolAPIError.invalidBaseURL
        }

        switch components.scheme?.lowercased() {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        default:
            throw NastoolAPIError.invalidBaseURL
        }

        guard let url = components.url else {
            throw NastoolAPIError.invalidBaseURL
        }

        var request = URLRequest(url: url)
        if includeAuth, let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func postForm<Response: Decodable>(
        path: String,
        fields: [String: String?] = [:],
        includeAuth: Bool = true,
        acceptSuccessfulCommandBodyOnHTTPError: Bool = false
    ) async throws -> Response {
        let request = try makeFormRequest(path: path, fields: fields, includeAuth: includeAuth, authorization: token)
        do {
            return try await perform(
                request: request,
                acceptSuccessfulCommandBodyOnHTTPError: acceptSuccessfulCommandBodyOnHTTPError
            )
        } catch let error as NastoolAPIError {
            // Do not retry a personal operation as the server-wide API key.
            let personal = path.hasPrefix("/api/v1/mobile/for-you")
                || path.hasPrefix("/api/v1/user/tv/")
                || path.hasPrefix("/api/v1/mobile/home/featured")
                || path.hasPrefix("/api/v1/mobile/playback/")
                || path.hasPrefix("/api/v1/mobile/device/") || path == "/api/v1/mobile/settings"
                || path.hasPrefix("/api/v1/mobile/live-activity/")
                || path.hasPrefix("/api/v1/search/")
                || path == "/api/v1/subscribe/movie/date" || path == "/api/v1/subscribe/tv/date"
                || path == "/api/v1/download/search" || path == "/api/v1/mobile/viewing"
            guard includeAuth, tokenProvider == nil, !personal, case .authorizationFailure = error, let fallbackAuthorization else {
                throw error
            }
            let fallbackRequest = try makeFormRequest(
                path: path,
                fields: fields,
                includeAuth: includeAuth,
                authorization: fallbackAuthorization
            )
            return try await perform(
                request: fallbackRequest,
                acceptSuccessfulCommandBodyOnHTTPError: acceptSuccessfulCommandBodyOnHTTPError
            )
        }
    }

    private func perform<Response: Decodable>(
        request: URLRequest,
        acceptSuccessfulCommandBodyOnHTTPError: Bool = false
    ) async throws -> Response {
        var request = request
        let provider = request.value(forHTTPHeaderField: "Authorization") == nil ? nil : tokenProvider
        if let provider {
            request.setValue(try await provider(nil), forHTTPHeaderField: "Authorization")
        }
        var (data, httpResponse) = try await send(request)
        var status = try? decoder.decode(NastoolEnvelopeStatus.self, from: data)
        let path = request.url?.path ?? ""
        let personal = path.contains("/mobile/companion/") || path.hasSuffix("/api/v1/search/films")
        if let provider, let rejected = request.value(forHTTPHeaderField: "Authorization") {
            // Only replay writes on an explicit pre-dispatch session rejection.
            // A proxy error, timeout or a permission denial must never repeat a command.
            let invalid = [200, 401, 403].contains(httpResponse.statusCode) && status?.isInvalidSession == true
            if invalid || (httpResponse.statusCode == 401 && request.httpMethod == "GET" && personal) {
                request.setValue(try await provider(rejected), forHTTPHeaderField: "Authorization")
                (data, httpResponse) = try await send(request)
                status = try? decoder.decode(NastoolEnvelopeStatus.self, from: data)
            }
        }
        logDownloadSearchResponseIfNeeded(
            request: request,
            statusCode: httpResponse.statusCode,
            data: data
        )
        guard (200..<300).contains(httpResponse.statusCode) else {
            if personal, httpResponse.statusCode == 401 {
                if provider != nil { throw NastoolAPIError.httpStatus(401) }
                await onSessionExpired()
                throw NastoolAPIError.authorizationFailure("登录已失效，请重新登录。")
            }
            // A failed response after dispatch is inconclusive. Check the reference before any retry.
            if httpResponse.statusCode >= 500,
               request.url?.path.hasSuffix("/downloads/confirm/submit") == true {
                throw NastoolAPIError.httpStatus(httpResponse.statusCode)
            }
            if personal,
               let problem = try? JSONDecoder().decode([String: String].self, from: data),
               let message = problem["msg"] {
                throw NastoolAPIError.serverMessage(message)
            }
            if acceptSuccessfulCommandBodyOnHTTPError {
                do {
                    let command = try decoder.decode(NastoolCommandResponse.self, from: data)
                    debugLogDownloadCommandDecode(command, statusCode: httpResponse.statusCode)
                    if command.isSuccess, let response = command as? Response {
                        return response
                    }
                } catch {
                    debugLogDownloadCommandDecodeFailure(error, statusCode: httpResponse.statusCode)
                }
            }
            throw NastoolAPIError.httpStatus(httpResponse.statusCode)
        }
        if let status, status.isFailure {
            if status.isAuthorizationFailure {
                // Older servers return HTTP 200 and a 403 envelope for an unknown session.
                if provider == nil && (status.error == "invalid_session" ||
                    (personal && (status.code == 401 || status.message == "安全认证未通过，请检查Token"))) {
                    await onSessionExpired()
                }
                throw NastoolAPIError.authorizationFailure(status.displayMessage)
            }
            throw NastoolAPIError.serverMessage(status.displayMessage)
        }
        return try decoder.decode(Response.self, from: data)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request, delegate: Row9RedirectPolicy.shared)
        guard let http = response as? HTTPURLResponse else { throw NastoolAPIError.invalidResponse }
        return (data, http)
    }

    private func logDownloadSearchResponseIfNeeded(request: URLRequest, statusCode: Int, data: Data) {
        guard request.url?.path == "/api/v1/download/search" else {
            return
        }
        let requestBody = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "<empty>"
        let responseBody = String(data: data.prefix(2048), encoding: .utf8) ?? "<non-utf8 \(data.count) bytes>"
        mobileDownloadDebugLog("[MobileDownloadDebug] request path=\(request.url?.path ?? "-") body=\(requestBody)")
        mobileDownloadDebugLog("[MobileDownloadDebug] response status=\(statusCode) bytes=\(data.count) body=\(responseBody)")
    }

    private func debugLogDownloadCommandDecode(_ command: NastoolCommandResponse, statusCode: Int) {
        mobileDownloadDebugLog(
            "[MobileDownloadDebug] decoded command on HTTP \(statusCode): " +
            "success=\(String(describing: command.success)) " +
            "code=\(String(describing: command.code)) " +
            "retcode=\(String(describing: command.retcode)) " +
            "message=\(String(describing: command.message)) " +
            "msg=\(String(describing: command.msg)) " +
            "retmsg=\(String(describing: command.retmsg)) " +
            "isSuccess=\(command.isSuccess)"
        )
    }

    private func debugLogDownloadCommandDecodeFailure(_ error: Error, statusCode: Int) {
        mobileDownloadDebugLog("[MobileDownloadDebug] command decode failed on HTTP \(statusCode): \(error.localizedDescription)")
    }

    private func mobileDownloadDebugLog(_ message: String) {
        print(message)
        mobileDownloadDebugLogger.info("\(message, privacy: .public)")
    }

    private func renewalRequest(_ renewal: SessionRenewal, path: String) throws -> URLRequest {
        try makeFormRequest(path: path, fields: ["request_id": renewal.requestID],
                            includeAuth: true, authorization: "Bearer " + renewal.refreshToken)
    }

    func renewSession(_ renewal: SessionRenewal) async throws -> RenewedTokens {
        struct Reply: Decodable { let code: Int; let success: Bool; let data: RenewedTokens }
        var request = try renewalRequest(renewal, path: "/api/v1/user/refresh")
        request.timeoutInterval = 15
        let (data, response) = try await send(request)
        if [200, 401, 403].contains(response.statusCode),
           let status = try? decoder.decode(NastoolEnvelopeStatus.self, from: data),
           status.isInvalidSession {
            throw SessionRenewalError.revoked
        }
        guard response.statusCode == 200 else { throw NastoolAPIError.httpStatus(response.statusCode) }
        let reply = try decoder.decode(Reply.self, from: data)
        guard reply.code == 0, reply.success, !reply.data.token.isEmpty, !reply.data.refreshToken.isEmpty,
              reply.data.expiresIn >= 0 else { throw NastoolAPIError.invalidResponse }
        return reply.data
    }

    func revokeSession(_ renewal: SessionRenewal? = nil) async throws {
        var request = try renewal.map { try renewalRequest($0, path: "/api/v1/user/revoke") }
            ?? makeFormRequest(path: "/api/v1/system/logout")
        request.timeoutInterval = 10
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw NastoolAPIError.httpStatus(response.statusCode) }
        let result = try decoder.decode(NastoolCommandResponse.self, from: data)
        guard result.isSuccess else { throw NastoolAPIError.invalidResponse }
    }

    func login(username: String, password: String, remember: Bool? = nil) async throws -> LoginResponse {
        try await postForm(
            path: "/api/v1/user/login",
            fields: [
                "username": username,
                "password": password,
                "remember": remember.map { $0 ? "1" : "0" }
            ],
            includeAuth: false
        )
    }

    func fetchDownloading() async throws -> NastoolResultResponse<[DownloadTask]> {
        try await postForm(path: "/api/v1/download/now")
    }

    func fetchDownloadHistory(page: Int = 1) async throws -> DownloadHistoryResponse {
        try await postForm(path: "/api/v1/download/history", fields: ["page": String(page)])
    }

    func downloadSnapshots() -> AsyncThrowingStream<[DownloadTask], Error> {
        AsyncThrowingStream { continuation in
            let receiveTask = Task {
                do {
                    var request = try makeWebSocketRequest(path: "/api/v1/mobile/downloads/ws")
                    if let tokenProvider {
                        request.setValue(try await tokenProvider(nil), forHTTPHeaderField: "Authorization")
                    }
                    var retrying = false
                    while !Task.isCancelled {
                        let socket = session.webSocketTask(with: request)
                        defer { socket.cancel(with: .goingAway, reason: nil) }
                        socket.resume()
                        do {
                            try await withTaskCancellationHandler {
                                while !Task.isCancelled {
                                    let data: Data
                                    switch try await socket.receive() {
                                    case .data(let bytes): data = bytes
                                    case .string(let message): data = Data(message.utf8)
                                    @unknown default: continue
                                    }
                                    let envelope = try decoder.decode(WebSocketEventEnvelope.self, from: data)
                                    if envelope.error == "invalid_session" { throw SessionRenewalError.revoked }
                                    guard envelope.type == "downloads.snapshot" else { continue }
                                    let event = try decoder.decode(DownloadSnapshotEvent.self, from: data)
                                    continuation.yield(event.data.result)
                                    retrying = false
                                }
                            } onCancel: {
                                socket.cancel(with: .goingAway, reason: nil)
                            }
                        } catch SessionRenewalError.revoked {
                            guard let tokenProvider else {
                                await onSessionExpired()
                                throw NastoolAPIError.authorizationFailure("登录已失效，请重新登录。")
                            }
                            guard !retrying else { throw NastoolAPIError.httpStatus(401) }
                            retrying = true
                            let next = try await tokenProvider(request.value(forHTTPHeaderField: "Authorization"))
                            request.setValue(next, forHTTPHeaderField: "Authorization")
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? nil : error)
                }
            }
            continuation.onTermination = { @Sendable _ in receiveTask.cancel() }
        }
    }

    func startDownload(id: String) async throws -> NastoolCommandResponse {
        try await postForm(path: "/api/v1/download/start", fields: ["id": id])
    }

    func stopDownload(id: String) async throws -> NastoolCommandResponse {
        try await postForm(path: "/api/v1/download/stop", fields: ["id": id])
    }

    func removeDownload(id: String) async throws -> NastoolCommandResponse {
        try await postForm(path: "/api/v1/download/remove", fields: ["id": id])
    }

    func fetchMediaCandidates(keyword: String, source: String? = "tmdb") async throws -> NastoolResultResponse<[MediaCandidate]> {
        try await postForm(
            path: "/api/v1/media/search",
            fields: [
                "keyword": keyword,
                "searchtype": source
            ]
        )
    }

    func fetchHomeFeed(
        group: HomeFeedGroup,
        filter: HomeFeedFilter,
        region: String?,
        page: Int
    ) async throws -> HomeFeedResponse {
        try await postForm(
            path: "/api/v1/mobile/home",
            fields: [
                "group": group.rawValue,
                "filter": filter.rawValue,
                "page": String(page),
                "region": region
            ]
        )
    }

    func fetchLibraryFeaturedMovie(offset: Int) async throws -> LibraryFeaturedMovieResponse {
        try await postForm(
            path: "/api/v1/mobile/home/featured",
            fields: ["offset": String(max(0, offset))]
        )
    }

    func addLibraryFeaturedMovieToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/mobile/home/featured/continue",
            fields: ["item_id": itemID]
        )
    }

    func fetchForYou(limit: Int = 10) async throws -> ForYouResponse {
        var fields = ["limit": String(min(20, max(4, limit)))]
        #if os(tvOS)
        fields["resume_episodes"] = "1"
        #endif
        return try await postForm(path: "/api/v1/mobile/for-you", fields: fields)
    }

    func fetchAuthenticatedImage(from url: URL) async throws -> Data {
        try await loadImage(url).data
    }

    func fetchFramedImage(from url: URL, portrait: Bool = false) async throws -> StillResponse {
        guard isSameOriginAsBaseURL(url), url.path == "/tmdb/image" || (!portrait && url.path == "/mediaserver/image"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return try await loadImage(url)
        }
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "framing" } + [
            URLQueryItem(name: "framing", value: portrait ? "portrait" : "1")
        ]
        return try await loadImage(parts.url ?? url)
    }

    private func loadImage(_ url: URL) async throws -> StillResponse {
        let sendsAuthorization = isSameOriginAsBaseURL(url)
        if sendsAuthorization, let tokenProvider {
            let current = try await tokenProvider(nil)
            do {
                return try await performImageRequest(url: url, authorization: current)
            } catch SessionRenewalError.revoked {
                return try await performImageRequest(url: url, authorization: try await tokenProvider(current))
            }
        }
        do {
            return try await performImageRequest(
                url: url,
                authorization: sendsAuthorization ? token : nil
            )
        } catch let error as NastoolAPIError {
            guard sendsAuthorization,
                  case .authorizationFailure = error,
                  let fallbackAuthorization else {
                throw error
            }
            return try await performImageRequest(
                url: url,
                authorization: fallbackAuthorization
            )
        }
    }

    func hideForYouItem(
        itemKey: String,
        section: String
    ) async throws -> ForYouFeedbackResponse {
        try await postForm(
            path: "/api/v1/mobile/for-you/hide",
            fields: [
                "item_key": itemKey,
                "section": section
            ]
        )
    }

    func undoForYouFeedback(
        token: String
    ) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/mobile/for-you/undo",
            fields: ["undo_token": token]
        )
    }

    func addForYouItemToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/mobile/for-you/continue",
            fields: ["item_id": itemID]
        )
    }

    func fetchHomeMediaDetail(tmdbID: String, mediaType: String) async throws -> HomeMediaDetailResponse {
        try await postForm(
            path: "/api/v1/media/detail",
            fields: [
                "tmdbid": tmdbID,
                "type": mediaType
            ]
        )
    }

    func searchKeyword(
        _ keyword: String,
        quickMode: Bool = true,
        tmdbID: String? = nil,
        mediaType: String? = nil,
        searchID: String? = nil
    ) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/search/keyword",
            fields: [
                "async": "1",
                "search_word": keyword,
                "unident": quickMode ? "1" : nil,
                "tmdbid": tmdbID,
                "media_type": mediaType,
                "search_id": searchID
            ]
        )
    }

    func fetchSearchResults(searchID: String? = nil) async throws -> SearchResultsResponse {
        try await postForm(
            path: "/api/v1/search/result",
            fields: [
                "ordered": "1",
                "search_id": searchID
            ]
        )
    }

    func fetchSearchHistory() async throws -> SearchHistoryResponse {
        try await postForm(
            path: "/api/v1/search/history",
            fields: [:]
        )
    }

    func deleteSearchHistory(searchID: String) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/search/history/delete",
            fields: [
                "search_id": searchID
            ]
        )
    }

    #if os(iOS)
    func fetchMobileSettings() async throws -> MobileSettingsResponse {
        try await postForm(
            path: "/api/v1/mobile/settings",
            fields: ["device_id": await MobilePushRegistrar.stableDeviceID()]
        )
    }

    func registerDevice(
        deviceID: String,
        deviceToken: String,
        bundleID: String,
        environment: String,
        appVersion: String
    ) async throws -> MobilePushRegistrationResponse {
        try await postForm(
            path: "/api/v1/mobile/device/register",
            fields: [
                "device_id": deviceID,
                "device_token": deviceToken,
                "scope": notificationScope(deviceID: deviceID),
                "bundle_id": bundleID,
                "environment": environment,
                "app_version": appVersion
            ]
        )
    }

    func registerLiveActivity(
        deviceID: String,
        downloadID: String,
        taskID: Int? = nil,
        activityID: String,
        pushToken: String,
        environment: String,
        title: String,
        state: String,
        progress: Double,
        speed: String
    ) async throws -> MobileLiveActivityRegistrationResponse {
        try await postForm(
            path: "/api/v1/mobile/live-activity/register",
            fields: [
                "device_id": deviceID,
                "download_id": downloadID,
                "task_id": taskID.map(String.init),
                "activity_id": activityID,
                "push_token": pushToken,
                "environment": environment,
                "title": title,
                "state": state,
                "progress": String(progress),
                "speed": speed
            ]
        )
    }

    func endLiveActivity(deviceID: String, activityID: String, reason: String? = nil) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/mobile/live-activity/end",
            fields: [
                "device_id": deviceID,
                "activity_id": activityID,
                "reason": reason
            ]
        )
    }
    #endif

    func fetchCurrentPlayback() async throws -> MobilePlaybackResponse {
        try await postForm(
            path: "/api/v1/mobile/playback/now",
            fields: [:]
        )
    }

    func testConfig(command: String) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/config/test",
            fields: [
                "command": command
            ]
        )
    }

    func setDefaultDownloadSetting(id: String) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/mobile/settings/default-download",
            fields: [
                "id": id
            ]
        )
    }

    func setMessageClientEnabled(id: String, type: String, enabled: Bool) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/message/client/status",
            fields: [
                "flag": "enable",
                "cid": id,
                "checked": enabled ? "1" : "0",
                "type": type
            ]
        )
    }

    #if os(iOS)
    func setMobilePushPreference(_ preference: MobilePushPreference, enabled: Bool) async throws -> NastoolCommandResponse {
        if preference == .device {
            return try await postForm(
                path: "/api/v1/mobile/device/push",
                fields: ["device_id": await MobilePushRegistrar.stableDeviceID(), "allowed": enabled ? "1" : "0"]
            )
        }
        return try await postForm(
            path: "/api/v1/mobile/settings/push",
            fields: [
                preference.formField: enabled ? "1" : "0"
            ]
        )
    }
    #endif

    func downloadSearchResult(
        id: String,
        searchID: String? = nil,
        directory: String? = nil,
        setting: String? = nil
    ) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/download/search",
            fields: [
                "id": id,
                "search_id": searchID,
                "dir": directory,
                "setting": setting
            ],
            acceptSuccessfulCommandBodyOnHTTPError: true
        )
    }

    func fetchMovieSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        try await postForm(path: "/api/v1/subscribe/movie/list")
    }

    func fetchTVSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        try await postForm(path: "/api/v1/subscribe/tv/list")
    }

    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse {
        try await postForm(path: "/api/v1/subscribe/add", fields: request.formFields)
    }

    func removeSubscription(id: String, mediaType: AddSubscriptionRequest.MediaType) async throws -> NastoolCommandResponse {
        try await postForm(
            path: "/api/v1/subscribe/delete",
            fields: [
                "rssid": id,
                "type": mediaType.rawValue
            ]
        )
    }

    private func endpointURL(path: String) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw NastoolAPIError.invalidBaseURL
        }

        let basePath = components.path.trimmingSlashes
        let endpointPath = path.trimmingSlashes
        if basePath.isEmpty {
            components.path = "/" + endpointPath
        } else {
            components.path = "/" + [basePath, endpointPath].joined(separator: "/")
        }

        guard let url = components.url else {
            throw NastoolAPIError.invalidBaseURL
        }
        return url
    }

    private func performImageRequest(
        url: URL,
        authorization: String?
    ) async throws -> StillResponse {
        var request = URLRequest(
            url: url,
            cachePolicy: .useProtocolCachePolicy
        )
        request.httpMethod = "GET"
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        if let authorization, !authorization.isEmpty {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }

        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request, delegate: authorization == nil ? nil : Row9RedirectPolicy.shared)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NastoolAPIError.invalidResponse
        }
        if [401, 403].contains(httpResponse.statusCode) {
            throw NastoolAPIError.authorizationFailure("登录已失效")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw NastoolAPIError.httpStatus(httpResponse.statusCode)
        }
        if let status = try? decoder.decode(
            NastoolEnvelopeStatus.self,
            from: data
        ), status.isAuthorizationFailure {
            if authorization != nil, tokenProvider != nil, status.error == "invalid_session" {
                throw SessionRenewalError.revoked
            }
            throw NastoolAPIError.authorizationFailure(status.displayMessage)
        }
        guard httpResponse.mimeType?.lowercased().hasPrefix("image/") == true else {
            throw NastoolAPIError.invalidResponse
        }
        guard !data.isEmpty else {
            throw NastoolAPIError.invalidResponse
        }
        return StillResponse(data, header: httpResponse.value(forHTTPHeaderField: "X-Row9-Frame"),
                             facesHeader: httpResponse.value(forHTTPHeaderField: "X-Row9-Faces"))
    }

    private func isSameOriginAsBaseURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == baseURL.scheme?.lowercased()
            && url.host?.lowercased() == baseURL.host?.lowercased()
            && url.port == baseURL.port
    }

    private func formEncoded(fields: [String: String?]) -> Data {
        let body = fields
            .compactMap { key, value -> (String, String)? in
                guard let value else {
                    return nil
                }
                return (key, value)
            }
            .sorted { lhs, rhs in lhs.0 < rhs.0 }
            .map { key, value in
                "\(percentEncode(key))=\(percentEncode(value))"
            }
            .joined(separator: "&")

        return Data(body.utf8)
    }

    private func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ":#[]@!$&'()*+,;=")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private var fallbackAuthorization: String? {
        let primary = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = fallbackToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fallback, !fallback.isEmpty, fallback != primary else {
            return nil
        }
        return fallback
    }
}

private struct WebSocketEventEnvelope: Decodable {
    let type: String
    let error: String?
}

private struct NastoolEnvelopeStatus: Decodable {
    let code: Int?
    let error: String?
    let success: Bool?
    let message: String?
    let msg: String?
    let retmsg: String?

    var isFailure: Bool {
        isAuthorizationFailure || code.map { $0 != 0 } == true || success == false
    }

    var isAuthorizationFailure: Bool {
        code == 401 || code == 403
    }

    var isInvalidSession: Bool {
        isAuthorizationFailure && error == "invalid_session"
    }

    var displayMessage: String {
        message ?? msg ?? retmsg ?? "Authorization failed."
    }
}

private extension String {
    var trimmingSlashes: String {
        trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
