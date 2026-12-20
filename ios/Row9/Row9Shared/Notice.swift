import Foundation

/// The notification service never needs a NAS credential, path, or a server-supplied origin.
struct ActivityNotice: Decodable, Equatable, Sendable {
    struct Formats: Decodable, Equatable, Sendable {
        let resolution, effect, sound, carrier: String?
        let enhanced: Bool?
    }

    let task, revision: Int
    let scope, title, subtitle, status, body: String
    let art: String?
    let formats: Formats

    static func parse(_ userInfo: [AnyHashable: Any]) -> Self? {
        guard let object = userInfo["row9"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              value.task > 0, value.revision > 0, !value.scope.isEmpty, !value.title.isEmpty else { return nil }
        return value
    }

    var artworkURL: URL? {
        guard let art, art.wholeMatch(of: /[A-Za-z0-9_-]{1,96}\.(?:jpg|png|webp)/) != nil else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/w780/" + art)
    }
}
