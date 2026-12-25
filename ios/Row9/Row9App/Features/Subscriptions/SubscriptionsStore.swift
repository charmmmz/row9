import Foundation
import Observation

protocol SubscriptionsAPI: Sendable {
    func fetchMovieSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]>
    func fetchTVSubscriptions() async throws -> NastoolResultResponse<[String: SubscriptionItem]>
    func fetchBroadcasts(for source: SubscriptionSource, name: String) async throws -> [Broadcast]
    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse
    func removeSubscription(id: String, mediaType: AddSubscriptionRequest.MediaType) async throws -> NastoolCommandResponse
}

@MainActor
@Observable
final class SubscriptionsStore {
    private let api: SubscriptionsAPI

    private(set) var movies: [SubscriptionItem] = []
    private(set) var tvShows: [SubscriptionItem] = []
    private(set) var isLoading = false
    private(set) var isLoadingSchedule = false
    private(set) var events: [ScheduledSubscription] = []
    private(set) var eventsByDay: [Date: [ScheduledSubscription]] = [:]
    private(set) var scheduleFailures = 0
    private(set) var unscheduled: [SubscriptionItem] = []
    @ObservationIgnored private var revision = 0
    @ObservationIgnored var useSnapshot = false
    @ObservationIgnored private var saved: [String: [CalendarMonth.Air]] = [:]
    @ObservationIgnored private var cache: [SubscriptionSource: (loaded: Date, values: [Broadcast])] = [:]
    var errorMessage: String?

    init(api: SubscriptionsAPI) {
        self.api = api
    }

    func load(refresh: Bool = false) async {
        revision += 1
        let request = revision
        errorMessage = nil
        isLoading = true
        isLoadingSchedule = false
        defer {
            if request == revision {
                isLoading = false
                isLoadingSchedule = false
            }
        }

        do {
            let movieResponse = try await api.fetchMovieSubscriptions()
            let tvResponse = try await api.fetchTVSubscriptions()
            guard request == revision, !Task.isCancelled else { return }
            movies = sortedItems(movieResponse.result.values)
            tvShows = sortedItems(tvResponse.result.values)
            errorMessage = nil
            isLoading = false
            await loadSchedule(refresh: refresh, request: request)
        } catch {
            guard request == revision, !Task.isCancelled, !error.isRequestCancellation else { return }
            errorMessage = error.displayMessage
        }
    }

    func applySchedule(_ schedules: [String: [CalendarMonth.Air]]) {
        saved = schedules
        if useSnapshot { applySavedSchedule() }
    }

    private func applySavedSchedule() {
        let (titles, unknown) = sources()
        scheduleFailures = 0
        cache.removeAll()
        for source in titles.keys {
            let kind = source.isMovie ? "MOV" : "TV"
            let rows = saved["\(kind):\(source.mediaID):\(source.season)"] ?? []
            let dates = rows.compactMap { row -> Broadcast? in
                guard let date = BroadcastDay.parse(row.date) else { return nil }
                return Broadcast(date: date, episode: source.isMovie ? nil : row.n,
                                 label: source.isMovie ? row.name : String(format: "S%02dE%02d", source.season, row.n))
            }
            cache[source] = (.now, dates)
        }
        updateEvents(titles, unknown: unknown)
    }

    private func sources() -> ([SubscriptionSource: SubscriptionItem], [SubscriptionItem]) {
        var titles: [SubscriptionSource: SubscriptionItem] = [:]
        var unknown: [SubscriptionItem] = []
        for (kind, items) in [(AddSubscriptionRequest.MediaType.tv, tvShows), (.movie, movies)] {
            for item in items {
                if let key = SubscriptionSource(item, kind: kind) {
                    if titles[key]?.isPaused != false { titles[key] = item }
                } else {
                    unknown.append(item)
                }
            }
        }
        return (titles, unknown)
    }

    private func loadSchedule(refresh: Bool, request: Int) async {
        if useSnapshot { applySavedSchedule(); return }
        let (titles, unknown) = sources()
        cache = cache.filter { titles[$0.key] != nil }
        scheduleFailures = 0
        let pending = titles.keys.filter { key in
            guard !refresh, let previous = cache[key] else { return true }
            return Date.now.timeIntervalSince(previous.loaded) >= 600
        }
        isLoadingSchedule = !pending.isEmpty
        updateEvents(titles, unknown: unknown)
        guard !pending.isEmpty else { return }

        // Keep the list usable while reading air dates, even on large libraries.
        let api = self.api
        await withTaskGroup(of: (SubscriptionSource, [Broadcast]?).self) { group in
            var remaining = pending.makeIterator()
            func enqueue(_ key: SubscriptionSource) {
                let name = titles[key]?.name ?? ""
                group.addTask {
                    let dates = try? await api.fetchBroadcasts(for: key, name: name)
                    return (key, dates)
                }
            }
            for _ in 0..<4 {
                if let key = remaining.next() { enqueue(key) }
            }
            var completed = 0
            while let (key, result) = await group.next() {
                guard request == revision, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                if let result {
                    cache[key] = (.now, result)
                } else {
                    scheduleFailures += 1
                }
                if let key = remaining.next() { enqueue(key) }
                completed += 1
                if completed < pending.count && (completed == 1 || completed.isMultiple(of: 8)) {
                    updateEvents(titles, unknown: unknown)
                }
            }
        }
        guard request == revision, !Task.isCancelled else { return }
        updateEvents(titles, unknown: unknown)
    }

    private func updateEvents(_ titles: [SubscriptionSource: SubscriptionItem], unknown: [SubscriptionItem]) {
        var dated: [ScheduledSubscription] = []
        var waiting = unknown
        for (source, item) in titles {
            guard let values = cache[source]?.values else { continue }
            let inRange = values.filter { ($0.episode ?? item.firstEpisode) >= item.firstEpisode }
            if inRange.isEmpty { waiting.append(item) }
            for entry in Set(inRange) {
                dated.append(ScheduledSubscription(item: item, source: source, broadcast: entry))
            }
        }
        events = dated.sorted {
            if $0.broadcast.date != $1.broadcast.date { return $0.broadcast.date < $1.broadcast.date }
            if $0.item.name != $1.item.name { return $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
            if $0.source.season != $1.source.season { return $0.source.season < $1.source.season }
            return ($0.broadcast.episode ?? 0) < ($1.broadcast.episode ?? 0)
        }
        eventsByDay = Dictionary(grouping: events, by: \.broadcast.date)
        unscheduled = waiting.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func add(_ request: AddSubscriptionRequest) async {
        await performCommand {
            try await api.addSubscription(request)
        }
    }

    func remove(_ item: SubscriptionItem, mediaType: AddSubscriptionRequest.MediaType) async {
        await performCommand {
            try await api.removeSubscription(id: item.id, mediaType: mediaType)
        }
    }

    private func performCommand(_ command: () async throws -> NastoolCommandResponse) async {
        do {
            let response = try await command()
            guard response.isSuccess else {
                errorMessage = response.message ?? response.msg ?? response.retmsg ?? "Subscription command failed."
                return
            }
            errorMessage = nil
            await load()
        } catch {
            errorMessage = error.displayMessage
        }
    }

    private func sortedItems(_ items: Dictionary<String, SubscriptionItem>.Values) -> [SubscriptionItem] {
        items.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
