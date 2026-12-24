import XCTest
@testable import Row9

@MainActor
final class SessionStoreTests: XCTestCase {
    func testConnectionMessagesDistinguishOfflineTimeoutAndSecureConnection() {
        XCTAssertEqual(ServerConnectionIssue(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(ServerConnectionIssue(URLError(.cannotFindHost)), .unreachable)
        XCTAssertEqual(ServerConnectionIssue(URLError(.networkConnectionLost)), .interrupted)
        XCTAssertEqual(ServerConnectionIssue(URLError(.serverCertificateUntrusted)), .secureConnection)
        XCTAssertEqual(ServerConnectionIssue(URLError(.timedOut)), .timeout)
        XCTAssertEqual(ServerConnectionIssue(NastoolAPIError.httpStatus(504)), .timeout)
        XCTAssertEqual(ServerConnectionIssue(NastoolAPIError.httpStatus(502)), .unavailable)
        XCTAssertNil(ServerConnectionIssue(NastoolAPIError.httpStatus(401)))
        XCTAssertNil(ServerConnectionIssue(URLError(.cancelled)))
        XCTAssertEqual(NastoolAPIError.authorizationFailure("密码错误").displayMessage, "密码错误")
    }

    func testConnectionFailureKeepsSavedLoginAndCanSwitchServers() async throws {
        let vault = TestCredentialStore()
        let url = try XCTUnwrap(ServerAddress.parse("home.example:8443"))
        try vault.save(StoredCredentials(serverURL: url, token: "saved", apiKey: "", username: "test"))
        let session = SessionStore(credentialStore: vault, session: sessionForLogout())
        try session.restore()
        let companion = CompanionSession(api: try XCTUnwrap(session.apiClient))
        await companion.connect()
        XCTAssertEqual(companion.initialConnectionIssue, .offline)
        XCTAssertFalse(companion.isConnecting)
        XCTAssertTrue(session.isAuthenticated)
        try session.disconnect()
        XCTAssertFalse(session.isAuthenticated)
        try session.reconnect(url)
        XCTAssertEqual(session.credentials?.token, "saved")
    }

    func testLoginNetworkErrorIsReadableAndCancelledRequestIsSilent() async throws {
        let url = try XCTUnwrap(ServerAddress.parse("home.example:8443"))
        let sessions = SessionStore(credentialStore: TestCredentialStore()) { _, user, _, _ in
            throw URLError(user == "first" ? .cannotConnectToHost : .cancelled)
        }
        await sessions.login(serverURL: url, username: "first", password: "test")
        XCTAssertEqual(sessions.errorMessage, "无法连接服务器。请检查网络，并确认服务器正在运行。")
        await sessions.login(serverURL: url, username: "second", password: "test")
        XCTAssertNil(sessions.errorMessage)
        XCTAssertFalse(sessions.isLoading)
    }

    private func sessionForLogout() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineLogout.self]
        return URLSession(configuration: config)
    }

    func testDeviceKeychainPersistsAndClearsOnlyChosenLogin() async throws {
        let vault = KeychainStore(service: "row9.test.\(UUID().uuidString)")
        defer { try? vault.delete() }
        let url = try XCTUnwrap(ServerAddress.parse("https://home.example:8443"))
        let sessions = SessionStore(credentialStore: vault) { _, _, _, _ in
            try Self.makeLoginResponse(token: "test-token", apiKey: "")
        }
        await sessions.login(serverURL: url, username: "admin", password: "test")
        let restored = SessionStore(credentialStore: vault, session: sessionForLogout())
        try restored.restore()
        XCTAssertEqual(restored.credentials?.token, "test-token")
        try restored.logout()
        XCTAssertNil(try vault.read().active)
        XCTAssertFalse(try XCTUnwrap(vault.read().servers.first).remembered)
        try restored.removeSavedLogin(url, forget: true)
        XCTAssertTrue(try vault.read().servers.isEmpty)
    }

    func testDisconnectAndLogoutOnlyAffectSelectedServer() async throws {
        let first = try XCTUnwrap(ServerAddress.parse("first.example"))
        let second = try XCTUnwrap(ServerAddress.parse("second.example"))
        let store = TestCredentialStore()
        let sessions = SessionStore(credentialStore: store, session: sessionForLogout()) { url, _, _, _ in
            try Self.makeLoginResponse(token: url == first ? "first-token" : "second-token", apiKey: "")
        }
        await sessions.login(serverURL: first, username: "admin", password: "input", name: "书房")
        try sessions.disconnect()
        XCTAssertNil(try store.load())
        XCTAssertTrue(try store.read().servers[0].remembered)
        await sessions.login(serverURL: second, username: "admin", password: "input")
        let staleWorkspace = sessions.workspaceID
        try sessions.disconnect()
        try sessions.reconnect(first)
        sessions.expireSession(in: staleWorkspace)
        XCTAssertEqual(sessions.credentials?.token, "first-token")
        XCTAssertEqual(sessions.servers.map(\.url), [first, second])
        try sessions.logout()
        let restored = SessionStore(credentialStore: store)
        try restored.restore()
        XCTAssertNil(restored.credentials)
        XCTAssertEqual(restored.servers.first?.name, "书房")
        XCTAssertFalse(restored.servers[0].remembered)
        try restored.reconnect(first)
        XCTAssertFalse(restored.isAuthenticated)
        try restored.removeSavedLogin(first, forget: true)
        try restored.reconnect(second)
        XCTAssertEqual(restored.credentials?.token, "second-token")
        XCTAssertEqual(try store.read().servers.map(\.url), [second])
    }

    func testSessionWithoutRememberingPersistsOnlyServerAndAccount() async throws {
        let url = try XCTUnwrap(ServerAddress.parse("https://nas.example/"))
        let store = TestCredentialStore()
        let sessions = SessionStore(credentialStore: store) { _, _, _, _ in
            try Self.makeLoginResponse(token: "personal-token", apiKey: "shared-token")
        }
        await sessions.login(serverURL: url, username: "admin", password: "input-password", remember: false)
        XCTAssertTrue(sessions.isAuthenticated)
        let archive = try store.read()
        let data = try JSONEncoder().encode(archive)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("personal-token") || text.contains("shared-token") || text.contains("input-password"))
        XCTAssertNil(archive.active)
        let restored = SessionStore(credentialStore: store)
        try restored.restore()
        XCTAssertEqual(restored.servers.first?.username, sessions.credentials?.username)
        XCTAssertFalse(restored.isAuthenticated)
        try restored.removeSavedLogin(url, forget: true)
        XCTAssertTrue(try store.read().servers.isEmpty)
    }

    func testLegacyKeychainItemOpensAsSavedServer() throws {
        let url = try XCTUnwrap(ServerAddress.parse("https://nas.example"))
        let login = StoredCredentials(serverURL: url, token: "old", apiKey: "", username: "me")
        let archive = try SessionArchive.decode(JSONEncoder().encode(login))
        XCTAssertEqual(archive.active, login)
        XCTAssertEqual(archive.servers.map(\.url), [url])
        XCTAssertEqual(try SessionArchive.decode(JSONEncoder().encode(archive)), archive)
    }

    func testParsesServerAddressesAndRejectsSecrets() throws {
        XCTAssertEqual(ServerAddress.parse(" NAS.EXAMPLE:8443/row9/ ")?.absoluteString, "https://nas.example:8443/row9")
        XCTAssertEqual(ServerAddress.parse("http://192.168.1.5:3000")?.port, 3000)
        XCTAssertEqual(ServerAddress.parse("https://nas.example:443/")?.absoluteString, "https://nas.example")
        for value in ["", "http://", "https://example:0", "http://a:70000", "https://a:", "user:pass@example.com",
                      "https://a/?token=x", "https://a/#/login", "ftp://nas", "bad host", "a/../b", "a\\b"] {
            XCTAssertNil(ServerAddress.parse(value), value)
        }
    }

    func testDiscoveryRequiresMatchingHostAndSecurePreferredAddress() throws {
        var txt = ["id": "0123456789abcdef", "host": "row9-0123456789abcdef.local",
                   "port": "3000", "scheme": "http", "url": "https://media.example:8443/"]
        let server = try XCTUnwrap(NearbyServer(name: "客厅", txt: txt))
        XCTAssertEqual(server.local.absoluteString, "http://row9-0123456789abcdef.local:3000")
        XCTAssertEqual(server.preferred?.absoluteString, "https://media.example:8443")
        txt["url"] = "http://media.example"
        XCTAssertNil(NearbyServer(name: "客厅", txt: txt)?.preferred)
        txt["host"] = "unrelated.example"
        XCTAssertNil(NearbyServer(name: "客厅", txt: txt))
    }

    func testSessionExpiryRemovesSecretsAndIgnoresLateResponses() async throws {
        let store = TestCredentialStore()
        let url = try XCTUnwrap(URL(string: "https://nas.example.com"))
        try store.save(StoredCredentials(serverURL: url, token: "old", apiKey: "shared", username: "admin"))
        let sessions = SessionStore(credentialStore: store) { _, _, _, _ in
            try Self.makeLoginResponse(token: "new", apiKey: "")
        }
        try sessions.restore()
        let original = sessions.workspaceID
        sessions.expireSession(in: original)
        XCTAssertNil(sessions.apiClient)
        XCTAssertNil(try store.load())
        XCTAssertEqual(sessions.loginHint?.username, "admin")
        XCTAssertEqual(sessions.loginHint?.serverURL, url)
        XCTAssertEqual(sessions.errorMessage, "登录已失效，请重新登录。")

        await sessions.login(serverURL: url, username: "admin", password: "test")
        sessions.expireSession(in: original)
        XCTAssertEqual(try store.load()?.token, "new")
        XCTAssertNil(sessions.loginHint)
        XCTAssertNil(sessions.errorMessage)
    }

    func testRestoreLoadsSavedCredentials() throws {
        let credentials = StoredCredentials(
            serverURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            token: "jwt-token",
            apiKey: "api-key",
            username: "admin"
        )
        let credentialStore = TestCredentialStore()
        try credentialStore.save(credentials)
        let sessionStore = SessionStore(credentialStore: credentialStore)

        try sessionStore.restore()

        XCTAssertTrue(sessionStore.isAuthenticated)
        XCTAssertEqual(sessionStore.credentials, credentials)
        XCTAssertEqual(sessionStore.apiClient?.baseURL, credentials.serverURL)
    }

    func testRestoredSessionUsesPersonalTokenBeforeSharedAPIKey() throws {
        let credentials = StoredCredentials(
            serverURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            token: "jwt-token",
            apiKey: "api-key",
            username: "admin"
        )
        let credentialStore = TestCredentialStore()
        try credentialStore.save(credentials)
        let sessionStore = SessionStore(credentialStore: credentialStore)
        try sessionStore.restore()

        let request = try XCTUnwrap(sessionStore.apiClient).makeFormRequest(path: "/api/v1/mobile/home")

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
    }

    func testAPIClientUsesFreshLoginTokenForAuthorization() async throws {
        let credentialStore = TestCredentialStore()
        let sessionStore = SessionStore(
            credentialStore: credentialStore,
            loginHandler: { _, _, _, _ in
                try Self.makeLoginResponse(token: "jwt-token", apiKey: "api-key")
            }
        )

        await sessionStore.login(
            serverURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            username: "admin",
            password: "password"
        )

        let request = try XCTUnwrap(sessionStore.apiClient).makeFormRequest(path: "/api/v1/mobile/home")

        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "jwt-token")
    }

    private static func makeLoginResponse(token: String, apiKey: String) throws -> LoginResponse {
        let data = """
        {
          "code": 0,
          "success": true,
          "message": null,
          "data": {
            "token": "\(token)",
            "apikey": "\(apiKey)",
            "userinfo": {
              "userid": "1",
              "username": "admin",
              "userpris": []
            }
          }
        }
        """.data(using: .utf8)!
        return try JSONDecoder().decode(LoginResponse.self, from: data)
    }

    func testLogoutClearsStoredCredentials() throws {
        let credentials = StoredCredentials(
            serverURL: try XCTUnwrap(URL(string: "https://nas.example.com")),
            token: "jwt-token",
            apiKey: "api-key",
            username: "admin"
        )
        let credentialStore = TestCredentialStore()
        try credentialStore.save(credentials)
        let sessionStore = SessionStore(credentialStore: credentialStore, session: sessionForLogout())
        try sessionStore.restore()

        try sessionStore.logout()

        XCTAssertFalse(sessionStore.isAuthenticated)
        XCTAssertNil(sessionStore.credentials)
        XCTAssertNil(try credentialStore.load())
    }
}

private typealias TestCredentialStore = VolatileCredentialStore

private final class OfflineLogout: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
