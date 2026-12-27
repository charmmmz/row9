import CryptoKit
import Foundation

enum TVPairError: LocalizedError {
    case expired, connection, permission, unavailable, session, invalid, temporary, limit

    var errorDescription: String? {
        switch self {
        case .expired: "二维码已过期，请在电视上刷新后重新扫描。"
        case .connection: "未能连接 Apple TV。请确认两台设备在同一局域网，并允许 Row 9 访问本地网络。"
        case .permission: "请在系统设置中允许 Row 9 访问本地网络，或改用手动登录。"
        case .unavailable: "服务器暂不支持扫码登录。请更新 Row 9 服务器，或在电视上手动登录。"
        case .session: "请在手机上重新登录 Row 9，再扫码授权。"
        case .invalid: "无法核对这次授权，请刷新电视上的二维码重试。"
        case .temporary: "手机使用临时登录，请关闭「保持登录」后重试。"
        case .limit: "请求过于频繁，请稍后重试。"
        }
    }
}

private extension Data {
    var tvHex: String { map { String(format: "%02x", $0) }.joined() }
}

// The code carries only a public recipient key, a verifier challenge and an expiry.
// The service name is derived locally. Scanning never opens a URL from the QR code.
struct TVPairCode: Equatable, Sendable {
    static let lifetime: TimeInterval = 120
    private let key: Data
    private let challengeBytes: Data
    let expiresAt: Date

    var challenge: String { challengeBytes.tvHex }
    var isExpired: Bool { expiresAt <= Date() }
    var text: String {
        "row9-tv:1:\(Int(expiresAt.timeIntervalSince1970)):" + (key + challengeBytes).base64EncodedString()
    }
    private var fingerprint: Data { Data(SHA256.hash(data: Data(text.utf8))) }
    var serviceName: String { "Row9-" + fingerprint.prefix(12).tvHex }
    var confirmation: String {
        let number = fingerprint.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%06u", number % 1_000_000)
    }

    fileprivate init(key: Data, verifier: String, now: Date) {
        self.key = key
        challengeBytes = Data(SHA256.hash(data: Data(verifier.utf8)))
        expiresAt = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 + Self.lifetime))
    }

    init?(scanned: String) {
        guard scanned.utf8.count <= 128 else { return nil }
        let fields = scanned.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "row9-tv", fields[1] == "1",
              fields[2].count == 10, let seconds = Int(fields[2]),
              let data = Data(base64Encoded: String(fields[3])), data.count == 64 else { return nil }
        key = data.prefix(32)
        challengeBytes = data.suffix(32)
        expiresAt = Date(timeIntervalSince1970: TimeInterval(seconds))
        guard text == scanned, expiresAt.timeIntervalSinceNow <= Self.lifetime + 30 else { return nil }
    }

    func seal(_ offer: TVLoginOffer) throws -> (packet: Data, receipt: Data) {
        guard !isExpired else { throw TVPairError.expired }
        let recipient = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
        var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: Data(text.utf8))
        let encrypted = try sender.seal(JSONEncoder().encode(offer))
        let receipt = try sender.exportSecret(context: Data("received".utf8), outputByteCount: 16)
        return (sender.encapsulatedKey + encrypted, receipt.withUnsafeBytes { Data($0) })
    }
}

struct TVPairInvitation: Sendable {
    private let key = Curve25519.KeyAgreement.PrivateKey()
    let verifier: String
    let code: TVPairCode

    init(now: Date = Date()) {
        verifier = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).tvHex }
        code = TVPairCode(key: key.publicKey.rawRepresentation, verifier: verifier, now: now)
    }

    func open(_ packet: Data) throws -> (offer: TVLoginOffer, receipt: Data) {
        guard !code.isExpired else { throw TVPairError.expired }
        guard (49...4096).contains(packet.count) else { throw TVPairError.invalid }
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: Data(code.text.utf8), encapsulatedKey: packet.prefix(32))
        let plaintext = try recipient.open(packet.dropFirst(32))
        let offer = try JSONDecoder().decode(TVLoginOffer.self, from: plaintext)
        try offer.validate()
        let receipt = try recipient.exportSecret(context: Data("received".utf8), outputByteCount: 16)
        return (offer, receipt.withUnsafeBytes { Data($0) })
    }
}

// The server ticket is bound to this invitation's verifier. Neither is an account token.
struct TVLoginOffer: Codable, Sendable, Equatable {
    let server: URL
    let username: String
    let ticket: String
    let remember: Bool

    func validate() throws {
        guard server.absoluteString.utf8.count <= 1024,
              ServerAddress.parse(server.absoluteString) == server,
              !username.isEmpty, username.utf8.count <= 256,
              !username.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              ticket.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw TVPairError.invalid }
    }
}
