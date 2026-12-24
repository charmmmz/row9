import Foundation

enum SessionStoreFactory {
    @MainActor static let current = make()
    @MainActor
    static func make() -> SessionStore {
        if ProcessInfo.processInfo.environment["ROW9_UI_TESTING"] == "1" {
            let store = VolatileCredentialStore()
            #if DEBUG
            if ProcessInfo.processInfo.environment["ROW9_TEST_OFFLINE"] == "1" {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [UnreachableServer.self]
                if let url = ServerAddress.parse("home.example.com:8443") {
                    try? store.save(StoredCredentials(serverURL: url, token: "test", apiKey: "", username: "Row 9"))
                }
                return SessionStore(credentialStore: store, session: URLSession(configuration: config))
            }
            if ProcessInfo.processInfo.environment["ROW9_TEST_SAVED"] == "1" {
                let servers = ["home", "studio"].compactMap { host -> SavedServer? in
                    guard let url = ServerAddress.parse("\(host).example.com:8443") else { return nil }
                    let account = StoredCredentials(serverURL: url, token: "", apiKey: "", username: "Charm")
                    return SavedServer(credentials: account, name: host == "home" ? "家里的 Row 9" : "工作室", remember: false)
                }
                try? store.write(SessionArchive(servers: servers))
            }
            #endif
            return SessionStore(credentialStore: store)
        }
        return SessionStore()
    }
}

#if DEBUG
private final class UnreachableServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}
#endif

final class VolatileCredentialStore: CredentialStore {
    private var archive = SessionArchive()

    func read() throws -> SessionArchive { archive }

    func write(_ archive: SessionArchive) throws { self.archive = archive }

    func load() throws -> StoredCredentials? {
        archive.active
    }

    func save(_ credentials: StoredCredentials) throws {
        archive = SessionArchive(servers: [SavedServer(credentials: credentials)], activeURL: credentials.serverURL)
    }

    func delete() throws {
        archive = SessionArchive()
    }
}
