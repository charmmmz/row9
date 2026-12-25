import Foundation
import Observation

protocol PlaybackAPI: Sendable {
    func fetchCurrentPlayback() async throws -> MobilePlaybackResponse
}

extension NastoolAPIClient: PlaybackAPI {}

extension MobilePlaybackSession {
    var isPlaying: Bool { state == "playing" }
    var isPaused: Bool { state == "paused" || state == "pause" }
}

@MainActor
@Observable
final class PlaybackStore {
    private let api: PlaybackAPI

    private(set) var sessions: [MobilePlaybackSession] = []
    var isPlaying: Bool { sessions.contains(where: \.isPlaying) }
    private var lastRefresh: ContinuousClock.Instant?
    private(set) var isLoading = false
    var errorMessage: String?

    init(api: PlaybackAPI) {
        self.api = api
    }

    func load(ifStale: Bool = false) async {
        guard !isLoading else { return }
        if ifStale, let lastRefresh, lastRefresh.duration(to: .now) < .seconds(5) { return }
        isLoading = true
        defer {
            isLoading = false
        }

        do {
            let response = try await api.fetchCurrentPlayback()
            try Task.checkCancellation()
            guard response.code == 0 else {
                sessions = []
                errorMessage = "Playback refresh failed."
                return
            }
            sessions = response.result.filter { $0.isPlaying || $0.isPaused }
            lastRefresh = .now
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, !error.isRequestCancellation else { return }
            sessions = []
            errorMessage = error.localizedDescription
        }
    }
}
