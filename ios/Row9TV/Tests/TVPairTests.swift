import Foundation
import Testing
@testable import Row9TV

struct TVPairTests {
    private let server = URL(string: "https://tv.invalid/row9")!
    private let ticket = String(repeating: "a", count: 64)

    @Test func codeContainsNoServerOrBearerSecret() throws {
        let invitation = TVPairInvitation()
        let text = invitation.code.text
        let parsed = try #require(TVPairCode(scanned: text))
        #expect(parsed == invitation.code)
        #expect(parsed.confirmation.count == 6)
        #expect(![invitation.verifier, server.absoluteString, "r9a.", ticket].contains(where: text.contains))
        #expect(TVPairCode(scanned: server.absoluteString) == nil)
        #expect(TVPairCode(scanned: text + "\n") == nil)
        #expect(TVPairCode(scanned: text.replacingOccurrences(of: "row9-tv:1:", with: "row9-tv:2:")) == nil)
        #expect(TVPairCode(scanned: TVPairInvitation(now: Date().addingTimeInterval(180)).code.text) == nil)
        let old = TVPairInvitation(now: Date().addingTimeInterval(-180))
        #expect(old.code.isExpired)
        #expect(throws: TVPairError.expired) { try old.code.seal(self.offer) }
    }

    private var offer: TVLoginOffer {
        TVLoginOffer(server: server, username: "星河", ticket: ticket, remember: false)
    }

    @Test func transferOnlyOpensOnTheInvitingTV() throws {
        let invitation = TVPairInvitation()
        let code = try #require(TVPairCode(scanned: invitation.code.text))
        let sealed = try code.seal(offer)
        let opened = try invitation.open(sealed.packet)
        #expect(opened.offer == offer)
        #expect(opened.receipt == sealed.receipt)
        #expect(sealed.packet.range(of: Data(ticket.utf8)) == nil)
        #expect(throws: (any Error).self) { try TVPairInvitation().open(sealed.packet) }
        var changed = sealed.packet
        changed[changed.count - 1] ^= 1
        #expect(throws: (any Error).self) { try invitation.open(changed) }
        #expect(throws: TVPairError.invalid) { try invitation.open(Data()) }
    }

    @Test(arguments: ["file:///bad", "https://tv.invalid/?token=secret", "https://foo:bar@tv.invalid",
                      "https://tv.invalid/#login", "https://tv.invalid/\u{202e}host"])
    func rejectNonServerOrEmbeddedCredentials(_ address: String) throws {
        let url = try #require(URL(string: address))
        let bad = TVLoginOffer(server: url, username: "星河", ticket: ticket, remember: false)
        #expect(throws: TVPairError.invalid) { try bad.validate() }
    }

    private func transport() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PairingAPI.self]
        return URLSession(configuration: configuration)
    }

    @MainActor @Test(arguments: [false, true]) func separateTVSession(remember: Bool) async throws {
        let phoneStore = VolatileCredentialStore()
        let phoneCredentials = StoredCredentials(
            serverURL: server, token: "r9a.phone", apiKey: "never-forward", username: "星河",
            renewal: remember ? SessionRenewal(refreshToken: "r9r.phone", accessExpiresAt: .distantFuture) : nil
        )
        try phoneStore.save(phoneCredentials)
        let phone = SessionStore(credentialStore: phoneStore, session: transport())
        try phone.restore()
        let invitation = TVPairInvitation()
        let pending = try await phone.authorizeTVLogin(invitation.code, remember: remember)
        #expect(pending.server == server && pending.username == "星河")
        if !remember {
            await #expect(throws: TVPairError.temporary) {
                try await phone.authorizeTVLogin(invitation.code, remember: true)
            }
        }
        let saved = VolatileCredentialStore()
        let tv = SessionStore(credentialStore: saved, session: transport())
        await tv.login(offer: pending, invitation: invitation)
        let result = try #require(tv.credentials)
        #expect(result.serverURL == server && result.username == "星河")
        #expect(result.apiKey.isEmpty && result.token != phoneCredentials.token)
        #expect((result.renewal != nil) == remember)
        let reopened = SessionStore(credentialStore: saved, session: transport())
        try reopened.restore()
        #expect(reopened.isAuthenticated == remember)
        #expect(phone.credentials == phoneCredentials)
    }

    @MainActor @Test func wrongAccountAndExpiredPairsCannotSignIn() async throws {
        let tv = SessionStore(credentialStore: VolatileCredentialStore(), session: transport())
        let wrong = TVLoginOffer(server: server, username: "else", ticket: ticket, remember: false)
        await tv.login(offer: wrong, invitation: TVPairInvitation())
        #expect(tv.errorMessage == TVPairError.invalid.localizedDescription)
        #expect(tv.credentials == nil)
        await tv.login(offer: offer, invitation: TVPairInvitation(now: Date().addingTimeInterval(-140)))
        #expect(tv.errorMessage == TVPairError.expired.localizedDescription)
        #expect(tv.credentials == nil)
    }

    @MainActor @Test func noFallbackToServerKey() async throws {
        let store = VolatileCredentialStore()
        for token in ["", "r9a.revoked"] {
            try store.save(StoredCredentials(serverURL: server, token: token, apiKey: "never-forward", username: "星河"))
            let phone = SessionStore(credentialStore: store, session: transport())
            try phone.restore()
            await #expect(throws: TVPairError.session) {
                try await phone.authorizeTVLogin(TVPairInvitation().code, remember: false)
            }
        }
    }
}

private final class PairingAPI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "tv.invalid", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
        }
        let form = String(decoding: data, as: UTF8.self)
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let json: String
        switch url.path {
        case "/row9/api/v1/user/tv/authorize":
            #expect(form.contains(/challenge=[a-f0-9]{64}/) && form.contains(/remember=[01]/))
            #expect(!form.contains("phone"))
            #expect(auth != "never-forward")
            if auth == "r9a.revoked" {
                json = #"{"code":403,"success":false,"error":"invalid_session"}"#
            } else {
                #expect(auth == "r9a.phone")
                let ticket = String(repeating: form.contains("remember=1") ? "b" : "a", count: 64)
                json = #"{"code":0,"success":true,"data":{"ticket":"\#(ticket)","expires_in":120}}"#
            }
        case "/row9/api/v1/user/tv/redeem":
            #expect(form.contains(/ticket=[ab]{64}/) && form.contains(/verifier=[a-f0-9]{64}/))
            #expect(auth == nil)
            let suffix = String(repeating: "c", count: 32) + "." + String(repeating: "d", count: 64)
            let refresh = form.contains("ticket=b") ? #""refresh_token":"r9r.\#(suffix)","# : ""
            json = #"{"code":0,"success":true,"data":{\#(refresh)"token":"r9a.\#(suffix)","expires_in":900,"apikey":"","userinfo":{"username":"星河","userid":1}}}"#
        default:
            Issue.record("Unexpected request")
            json = "{}"
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
