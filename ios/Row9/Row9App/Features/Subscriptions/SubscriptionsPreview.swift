#if DEBUG
import SwiftUI

#Preview {
    NavigationStack {
        SubscriptionsView(api: PreviewSubscriptionsAPI())
    }
}

private struct PreviewSubscriptionsAPI: SubscriptionsAPI {
    func fetchBroadcasts(for source: SubscriptionSource, name: String) async throws -> [Broadcast] { [] }

    func fetchMovieSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        let item = try previewItem(id: "movie", name: "Example Movie")
        return NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: 1, result: [item.id: item])
    }

    func fetchTVSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]> {
        let item = try previewItem(id: "tv", name: "Example Show", season: "1")
        return NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: 1, result: [item.id: item])
    }

    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func removeSubscription(id: String, mediaType: AddSubscriptionRequest.MediaType) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    private func previewItem(id: String, name: String, season: String? = nil) throws -> SubscriptionItem {
        let seasonJSON = season.map { "\"season\": \"\($0)\"," } ?? ""
        let data = Data("""
        {
          "id": "\(id)",
          "name": "\(name)",
          "year": "2024",
          \(seasonJSON)
          "state": "R",
          "poster": "/poster.jpg",
          "overview": "Subscribed.",
          "total_ep": 10,
          "current_ep": 3,
          "lack": 7
        }
        """.utf8)
        return try JSONDecoder().decode(SubscriptionItem.self, from: data)
    }
}
#endif
