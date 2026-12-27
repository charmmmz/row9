import Foundation
import Observation

protocol CredentialStore: AnyObject {
    func read() throws -> SessionArchive
    func write(_ archive: SessionArchive) throws
    func delete() throws
}

struct StoredCredentials: Codable, Equatable, Sendable {
    let serverURL: URL
    var token: String
    let apiKey: String
    let username: String
    var renewal: SessionRenewal? = nil
}

struct SessionRenewal: Codable, Equatable, Sendable {
    let refreshToken: String
    let accessExpiresAt: Date
    // Persist this before the first attempt so even a lost reply or process
    // termination can retry the same rotation after reopening the app.
    var requestID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
}

struct SavedServer: Codable, Equatable, Identifiable, Sendable {
    let url: URL
    let name: String
    let username: String
    var id: URL { url }
    fileprivate var credentials: StoredCredentials?
    var remembered: Bool { credentials != nil }

    init(credentials: StoredCredentials, name: String? = nil, remember: Bool = true) {
        url = credentials.serverURL
        self.name = name ?? url.host ?? url.absoluteString
        username = credentials.username
        self.credentials = remember ? credentials : nil
    }
}

// One Keychain write keeps the active pointer and its server-bound tokens consistent.
struct SessionArchive: Codable, Equatable, Sendable {
    var servers: [SavedServer] = []
    var activeURL: URL?

    var active: StoredCredentials? {
        servers.first { $0.url == activeURL }?.credentials
    }

    static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        if let legacy = try? decoder.decode(StoredCredentials.self, from: data) {
            return Self(servers: [SavedServer(credentials: legacy)], activeURL: legacy.serverURL)
        }
        let archive = try decoder.decode(Self.self, from: data)
        guard archive.servers.allSatisfy({ server in
            guard let credentials = server.credentials else { return true }
            return credentials.serverURL == server.url && credentials.username == server.username
        }) else { throw KeychainStoreError.invalidData }
        return archive
    }
}

@MainActor
@Observable
final class SessionStore {
    private let credentialStore: CredentialStore
    private let session: URLSession
    private let loginHandler: (URL, String, String, Bool) async throws -> LoginResponse
    @ObservationIgnored private var renewalTask: Task<String, Error>?

    private(set) var credentials: StoredCredentials? {
        didSet {
            if oldValue?.serverURL != credentials?.serverURL || oldValue?.username != credentials?.username {
                viewingWarning = nil
            }
        }
    }
    var viewingWarning: String?
    private var archive = SessionArchive()
    var servers: [SavedServer] { archive.servers }
    private var restored = false
    private(set) var loginHint: (serverURL: URL, username: String, remember: Bool)?
    private(set) var workspaceID = UUID()

    func refreshWorkspace() {
        renewalTask = nil
        workspaceID = UUID()
    }
    private(set) var isLoading = false
    var errorMessage: String?

    var isAuthenticated: Bool {
        credentials != nil
    }

    var apiClient: NastoolAPIClient? {
        guard let credentials else {
            return nil
        }
        let authorization = authorizationTokens(for: credentials)
        var provider: NastoolAPIClient.TokenProvider?
        if credentials.renewal != nil {
            provider = { [weak self, workspaceID] rejected in
                guard let self else { throw CancellationError() }
                return try await self.accessToken(in: workspaceID, rejected: rejected)
            }
        }
        return NastoolAPIClient(
            baseURL: credentials.serverURL,
            accountName: credentials.username,
            session: session,
            token: authorization.primary,
            fallbackToken: authorization.fallback,
            tokenProvider: provider,
            onSessionExpired: { [weak self, workspaceID] in
                self?.expireSession(in: workspaceID)
            }
        )
    }

    // All clients in this workspace share a single rotation, including clients
    // retained by screens created before the latest Keychain update.
    private func accessToken(in workspace: UUID, rejected: String?) async throws -> String {
        try Task.checkCancellation()
        guard workspace == workspaceID, let current = credentials, let renewal = current.renewal else {
            throw CancellationError()
        }
        let task: Task<String, Error>
        if let pending = renewalTask {
            task = pending
        } else {
            if current.token != rejected && renewal.accessExpiresAt.timeIntervalSinceNow > 60 {
                return current.token
            }
            task = Task {
                defer { if workspace == workspaceID { renewalTask = nil } }
                do {
                    return try await rotateCredentials(in: workspace)
                } catch SessionRenewalError.revoked {
                    expireSession(in: workspace)
                    throw NastoolAPIError.authorizationFailure("登录已失效，请重新登录。")
                }
            }
            renewalTask = task
        }
        let token = try await task.value
        try Task.checkCancellation()
        guard workspace == workspaceID else { throw CancellationError() }
        return token
    }

    private func rotateCredentials(in workspace: UUID) async throws -> String {
        // A reply lost overnight may be recovered after its access token expired.
        // Save that grant first, then rotate it once before dispatching any work.
        for _ in 0..<2 {
            guard workspace == workspaceID, let current = credentials, let renewal = current.renewal else {
                throw CancellationError()
            }
            let api = NastoolAPIClient(baseURL: current.serverURL, session: session)
            let tokens = try await api.renewSession(renewal)
            guard workspace == workspaceID, archive.active == current,
                  let index = servers.firstIndex(where: { $0.url == current.serverURL }) else {
                throw CancellationError()
            }
            var updated = current
            updated.token = tokens.token
            updated.renewal = SessionRenewal(refreshToken: tokens.refreshToken,
                                             accessExpiresAt: Date().addingTimeInterval(Double(tokens.expiresIn)))
            var next = archive
            next.servers[index].credentials = updated
            try persist(next)
            credentials = updated
            if tokens.expiresIn > 0 { return tokens.token }
        }
        throw NastoolAPIError.invalidResponse
    }

    func expireSession(in workspace: UUID) {
        guard workspace == workspaceID, let credentials else { return }
        loginHint = (credentials.serverURL, credentials.username, archive.active != nil)
        var next = archive
        next.activeURL = nil
        if let index = next.servers.firstIndex(where: { $0.url == credentials.serverURL }) {
            next.servers[index].credentials = nil
        }
        do {
            try persist(next)
            errorMessage = "登录已失效，请重新登录。"
        } catch {
            archive = next
            errorMessage = "登录已失效，未能更新钥匙串。请解锁设备后重试。"
        }
        self.credentials = nil
        refreshWorkspace()
    }

    init(
        credentialStore: CredentialStore = KeychainStore(),
        session: URLSession = .shared,
        loginHandler: ((URL, String, String, Bool) async throws -> LoginResponse)? = nil
    ) {
        self.credentialStore = credentialStore
        self.session = session
        self.loginHandler = loginHandler ?? { serverURL, username, password, remember in
            try await NastoolAPIClient(baseURL: serverURL, session: session)
                .login(username: username, password: password, remember: remember)
        }
    }

    func restore() throws {
        guard !restored else { return }
        archive = try credentialStore.read()
        credentials = archive.active
        restored = true
    }

    private func persist(_ next: SessionArchive) throws {
        if next.servers.isEmpty {
            try credentialStore.delete()
        } else {
            try credentialStore.write(next)
        }
        archive = next
        restored = true
    }

    func login(serverURL: URL, username: String, password: String,
               name: String? = nil, remember: Bool = true) async {
        await authenticate(serverURL: serverURL, name: name, remember: remember) {
            try await loginHandler(serverURL, username, password, remember)
        }
    }

    func sendTVLogin(_ code: TVPairCode, remember: Bool) async throws {
        let offer = try await authorizeTVLogin(code, remember: remember)
        try await TVPairLink.send(offer, to: code)
    }

    func authorizeTVLogin(_ code: TVPairCode, remember: Bool) async throws -> TVLoginOffer {
        guard !code.isExpired else { throw TVPairError.expired }
        guard let credentials, credentials.token.hasPrefix("r9a."), let api = apiClient else {
            throw TVPairError.session
        }
        guard !remember || credentials.renewal != nil else { throw TVPairError.temporary }
        let workspace = workspaceID
        let ticket = try await api.authorizeTV(code, remember: remember)
        try Task.checkCancellation()
        guard workspace == workspaceID else { throw TVPairError.session }
        guard !code.isExpired else { throw TVPairError.expired }
        let offer = TVLoginOffer(server: credentials.serverURL, username: credentials.username,
                                 ticket: ticket, remember: remember)
        try offer.validate()
        return offer
    }

    func login(offer: TVLoginOffer, invitation: TVPairInvitation) async {
        guard credentials == nil else { return }
        await authenticate(serverURL: offer.server, name: nil, remember: offer.remember) {
            guard credentials == nil else { throw TVPairError.invalid }
            return try await NastoolAPIClient(baseURL: offer.server, session: session)
                .redeemTV(offer, invitation: invitation)
        }
    }

    private func authenticate(serverURL: URL, name: String?, remember: Bool,
                              request: () async throws -> LoginResponse) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            try restore()
            let workspace = workspaceID
            let response = try await request()
            guard workspaceID == workspace, !Task.isCancelled else { return }
            guard response.code == 0, response.success else {
                errorMessage = response.message ?? "登录失败，请检查用户名和密码。"
                return
            }

            var credentials = StoredCredentials(
                serverURL: serverURL,
                token: response.data.token,
                apiKey: response.data.apiKey,
                username: response.data.user.username
            )
            if remember, let refresh = response.data.refreshToken {
                guard !refresh.isEmpty, let lifetime = response.data.expiresIn, lifetime > 0,
                      !credentials.token.isEmpty else { throw NastoolAPIError.invalidResponse }
                credentials.renewal = SessionRenewal(refreshToken: refresh,
                                                     accessExpiresAt: Date().addingTimeInterval(Double(lifetime)))
            }
            var next = archive
            let replaced = servers.first { $0.url == serverURL }?.credentials
            next.servers.removeAll { $0.url == serverURL }
            next.servers.insert(SavedServer(credentials: credentials, name: name, remember: remember), at: 0)
            next.activeURL = remember ? serverURL : nil
            try persist(next)
            loginHint = nil
            self.credentials = credentials
            refreshWorkspace()
            if let replaced, replaced.renewal != nil, replaced.token != credentials.token {
                revoke(replaced)
            }
        } catch {
            guard !Task.isCancelled, !error.isRequestCancellation else { return }
            errorMessage = error.displayMessage
        }
    }

    func reconnect(_ url: URL) throws {
        guard !isLoading, credentials == nil,
              let index = servers.firstIndex(where: { $0.url == url }),
              let saved = servers[index].credentials, saved.serverURL == url else { return }
        var next = archive
        let server = next.servers.remove(at: index)
        next.servers.insert(server, at: 0)
        next.activeURL = url
        try persist(next)
        credentials = saved
        loginHint = nil
        errorMessage = nil
        refreshWorkspace()
    }

    func removeSavedLogin(_ url: URL, forget: Bool) throws {
        guard let index = servers.firstIndex(where: { $0.url == url }), credentials?.serverURL != url else { return }
        var next = archive
        let old = servers[index].credentials
        if forget { next.servers.remove(at: index) }
        else { next.servers[index].credentials = nil }
        try persist(next)
        if loginHint?.serverURL == url { loginHint = nil }
        if let old { revoke(old) }
    }

    private func revoke(_ old: StoredCredentials) {
        guard !old.token.isEmpty else { return }
        let api = NastoolAPIClient(baseURL: old.serverURL, session: session, token: old.token)
        Task { try? await api.revokeSession(old.renewal) }
    }

    func disconnect() throws {
        try endSession(clearToken: false)
    }

    func logout() throws {
        let old = credentials
        try endSession(clearToken: true)
        if let old { revoke(old) }
    }

    private func endSession(clearToken: Bool) throws {
        var next = archive
        next.activeURL = nil
        if clearToken, let index = servers.firstIndex(where: { $0.url == credentials?.serverURL }) {
            next.servers[index].credentials = nil
        }
        try persist(next)
        credentials = nil
        loginHint = nil
        errorMessage = nil
        refreshWorkspace()
    }

    private func authorizationTokens(for credentials: StoredCredentials) -> (primary: String, fallback: String?) {
        let token = credentials.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiKey = credentials.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let primary = token.isEmpty ? apiKey : token
        return (primary, usableFallback(apiKey, primary: primary))
    }

    private func usableFallback(_ fallback: String, primary: String) -> String? {
        guard !fallback.isEmpty, fallback != primary else {
            return nil
        }
        return fallback
    }
}
