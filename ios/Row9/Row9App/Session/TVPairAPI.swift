import Foundation

private struct TVAuthorization: Decodable {
    struct Grant: Decodable { let ticket: String }
    let code: Int
    let success: Bool
    let data: Grant
}

extension NastoolAPIClient {
    func authorizeTV(_ code: TVPairCode, remember: Bool) async throws -> String {
        let response: TVAuthorization = try await tvForm(
            "authorize", fields: ["challenge": code.challenge, "remember": remember ? "1" : "0"], authenticated: true
        )
        guard response.success, response.code == 0 else { throw TVPairError.invalid }
        return response.data.ticket
    }

    func redeemTV(_ offer: TVLoginOffer, invitation: TVPairInvitation) async throws -> LoginResponse {
        try offer.validate()
        guard !invitation.code.isExpired else { throw TVPairError.expired }
        let response: LoginResponse = try await tvForm(
            "redeem", fields: ["ticket": offer.ticket, "verifier": invitation.verifier], authenticated: false
        )
        let login = response.data
        guard response.success, response.code == 0, login.apiKey.isEmpty,
              login.user.username == offer.username, (login.expiresIn ?? 0) > 0,
              login.token.wholeMatch(of: /r9a\.[0-9a-f]{32}\.[0-9a-f]{64}/) != nil else { throw TVPairError.invalid }
        if offer.remember {
            guard let refresh = login.refreshToken,
                  refresh.wholeMatch(of: /r9r\.[0-9a-f]{32}\.[0-9a-f]{64}/) != nil,
                  refresh.dropFirst(4).prefix(32) == login.token.dropFirst(4).prefix(32) else { throw TVPairError.invalid }
        } else if login.refreshToken != nil {
            throw TVPairError.invalid
        }
        return response
    }

    private func tvForm<Value: Decodable>(_ action: String, fields: [String: String?],
                                          authenticated: Bool) async throws -> Value {
        do {
            return try await postForm(path: "/api/v1/user/tv/" + action, fields: fields, includeAuth: authenticated)
        } catch NastoolAPIError.httpStatus(401), NastoolAPIError.authorizationFailure {
            throw TVPairError.session
        } catch NastoolAPIError.httpStatus(403) where authenticated {
            throw TVPairError.temporary
        } catch NastoolAPIError.httpStatus(404), NastoolAPIError.httpStatus(405), is DecodingError {
            throw TVPairError.unavailable
        } catch NastoolAPIError.httpStatus(429) {
            throw TVPairError.limit
        } catch NastoolAPIError.httpStatus(400), NastoolAPIError.serverMessage {
            throw TVPairError.invalid
        }
    }
}
