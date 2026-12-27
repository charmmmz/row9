import XCTest
@testable import Row9

@MainActor
final class TVLoginFlowTests: XCTestCase {
    private func session(renewable: Bool = true) throws -> SessionStore {
        let archive = VolatileCredentialStore()
        let url = try XCTUnwrap(URL(string: "https://cinema.example.com:8443/row9"))
        let renewal = SessionRenewal(refreshToken: "test", accessExpiresAt: Date().addingTimeInterval(300))
        try archive.save(StoredCredentials(serverURL: url, token: "token", apiKey: "",
                                           username: "Alice", renewal: renewable ? renewal : nil))
        let session = SessionStore(credentialStore: archive)
        try session.restore()
        return session
    }

    func testScanRequiresLoginAndExplicitConfirmationForOneInvitation() async throws {
        XCTAssertNil(TVLoginFlow(session: SessionStore(credentialStore: VolatileCredentialStore())))
        let flow = try XCTUnwrap(TVLoginFlow(session: session()))
        XCTAssertEqual(flow.username, "Alice")
        XCTAssertEqual(flow.server.absoluteString, "https://cinema.example.com:8443/row9")
        XCTAssertTrue(flow.canRemember)
        XCTAssertFalse(flow.remember)

        flow.scan("https://example.com")
        XCTAssertEqual(flow.stage, .invalid)
        await flow.confirm { _, _ in XCTFail("Unrelated QR must never send a request") }
        flow.rescan()
        let invitation = TVPairInvitation().code
        flow.scan(invitation.text)
        flow.scan(TVPairInvitation().code.text)
        guard case .review(let code) = flow.stage else { return XCTFail("Missing confirmation screen") }
        XCTAssertEqual(code.text, invitation.text)
        XCTAssertEqual(code.confirmation, invitation.confirmation)
        await flow.confirm { sent, remember in
            XCTAssertEqual(sent, code)
            XCTAssertFalse(remember)
            await flow.confirm { _, _ in XCTFail("Duplicate submission") }
        }
        XCTAssertEqual(flow.stage, .sent)
        await flow.confirm { _, _ in XCTFail("Already sent") }
    }

    func testRenewalOptInResetsOnRescanAndCanRetryFailedSend() async throws {
        let flow = try XCTUnwrap(TVLoginFlow(session: session()))
        flow.scan(TVPairInvitation().code.text)
        flow.remember = true
        await flow.confirm { _, remember in
            XCTAssertTrue(remember)
            throw URLError(.cannotConnectToHost)
        }
        XCTAssertNotNil(flow.error)
        flow.rescan()
        XCTAssertFalse(flow.remember)
        XCTAssertNil(flow.error)
        flow.scan(TVPairInvitation().code.text)
        await flow.confirm { _, _ in throw URLError(.timedOut) }
        XCTAssertNotNil(flow.error)
        await flow.confirm { _, remember in XCTAssertFalse(remember) }
        XCTAssertNil(flow.error)
        XCTAssertEqual(flow.stage, .sent)
    }

    func testExpiredInvitationRequiresRescan() async throws {
        let flow = try XCTUnwrap(TVLoginFlow(session: session()))
        let old = TVPairInvitation(now: Date().addingTimeInterval(-600))
        flow.scan(old.code.text)
        XCTAssertEqual(flow.stage, .expired)
        await flow.confirm { _, _ in XCTFail("Expired invitation") }
        flow.rescan()
        flow.scan(TVPairInvitation().code.text)
        await flow.confirm { _, _ in throw TVPairError.expired }
        XCTAssertEqual(flow.stage, .expired)
    }

    func testTemporaryLoginNeverForwardsRememberPreference() async throws {
        let flow = try XCTUnwrap(TVLoginFlow(session: session(renewable: false)))
        XCTAssertFalse(flow.canRemember)
        flow.scan(TVPairInvitation().code.text)
        flow.remember = true
        await flow.confirm { _, remember in XCTAssertFalse(remember) }
        XCTAssertEqual(flow.stage, .sent)
    }

    func testWorkspaceChangeBlocksSubmissionAndStaleSuccess() async throws {
        let session = try session()
        let flow = try XCTUnwrap(TVLoginFlow(session: session))
        flow.scan(TVPairInvitation().code.text)
        session.refreshWorkspace()
        XCTAssertFalse(flow.isCurrent)
        await flow.confirm { _, _ in XCTFail("Stale account") }

        let current = try XCTUnwrap(TVLoginFlow(session: session))
        current.scan(TVPairInvitation().code.text)
        await current.confirm { _, _ in session.refreshWorkspace() }
        XCTAssertNotEqual(current.stage, .sent)
    }
}
