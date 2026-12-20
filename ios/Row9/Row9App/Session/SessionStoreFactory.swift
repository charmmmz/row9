import Foundation

enum SessionStoreFactory {
    @MainActor static let current = make()
    @MainActor
    static func make() -> SessionStore {
        if ProcessInfo.processInfo.environment["ROW9_UI_TESTING"] == "1" {
            let store = VolatileCredentialStore()
            #if DEBUG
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
