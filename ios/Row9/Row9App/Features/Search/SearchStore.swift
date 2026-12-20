import Foundation
import Observation

protocol SearchAPI: Sendable {
    func fetchMediaCandidates(keyword: String, source: String?) async throws -> NastoolResultResponse<[MediaCandidate]>
    func searchKeyword(
        _ keyword: String,
        quickMode: Bool,
        tmdbID: String?,
        mediaType: String?,
        searchID: String?
    ) async throws -> NastoolCommandResponse
    func fetchSearchResults(searchID: String?) async throws -> SearchResultsResponse
    func fetchSearchHistory() async throws -> SearchHistoryResponse
    func fetchDownloadHistory(page: Int) async throws -> DownloadHistoryResponse
    func deleteSearchHistory(searchID: String) async throws -> NastoolCommandResponse
    func downloadSearchResult(id: String, searchID: String?, directory: String?, setting: String?) async throws -> NastoolCommandResponse
}

extension NastoolAPIClient: SearchAPI {}

@MainActor
@Observable
final class SearchStore {
    private let api: SearchAPI
    private let resourceSearches: ResourceSearches?

    var query = ""
    private(set) var candidates: [MediaCandidate] = []
    private var savedHistory: [SearchHistoryItem] = []
    var submitted: [VersionEntry] {
        guard candidates.isEmpty else { return [] }
        return resourceSearches?.submitted ?? []
    }
    var histories: [SearchHistoryItem] {
        let pending = Set(submitted.map(\.searchID))
        return pending.isEmpty ? savedHistory : savedHistory.filter { !pending.contains($0.searchID) }
    }
    private(set) var isSearching = false
    private(set) var isLoadingHistory = false
    private(set) var downloadingIDs: Set<String> = []
    private(set) var statusMessage: String?
    var errorMessage: String?
    private(set) var activeSearchID: String?
    private var downloadedMediaKeys: Set<SearchDownloadedMediaKey> = []
    private var downloadedTitleYearKeys: Set<SearchDownloadedTitleYearKey> = []

    init(api: SearchAPI, resourceSearches: ResourceSearches? = nil) {
        self.api = api
        self.resourceSearches = resourceSearches
    }

    func loadHistory() async {
        isLoadingHistory = true
        defer { isLoadingHistory = false }

        do {
            let response = try await api.fetchSearchHistory()
            savedHistory = response.result
            await refreshDownloadedMarkers()
            errorMessage = nil
            statusMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func showHistory() {
        candidates = []
        activeSearchID = nil
        statusMessage = nil
    }

    func dismissStatusMessage() {
        statusMessage = nil
    }

    func submitSearch() async {
        await submitSearch(keyword: query)
    }

    func submitSearch(keyword: String) async {
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty else {
            return
        }

        query = trimmedKeyword
        isSearching = true
        defer { isSearching = false }

        do {
            let response = try await api.fetchMediaCandidates(keyword: trimmedKeyword, source: "tmdb")
            candidates = response.result
            await refreshDownloadedMarkers()
            activeSearchID = nil
            errorMessage = nil
            statusMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func searchResources(for candidate: MediaCandidate) async {
        guard !isSearching else { return }
        isSearching = true
        defer { isSearching = false }

        do {
            let command = try await api.searchKeyword(
                candidate.title,
                quickMode: false,
                tmdbID: candidate.tmdbID,
                mediaType: candidate.mediaType,
                searchID: nil
            )
            guard command.isSuccess else {
                errorMessage = command.message ?? command.msg ?? command.retmsg ?? "Search failed."
                statusMessage = nil
                return
            }

            candidates = []
            activeSearchID = command.searchID
            if let id = command.searchID {
                resourceSearches?.register(VersionEntry(title: candidate.title, year: candidate.year,
                                                        poster: candidate.posterPath, searchID: id))
            }
            errorMessage = nil
            statusMessage = command.message ?? command.msg ?? command.retmsg ?? "Search task submitted."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func openHistoryResultCard(_ history: SearchHistoryItem) async -> SearchMediaResult? {
        guard history.hasResults else {
            return nil
        }
        isSearching = true
        defer { isSearching = false }

        do {
            let response = try await api.fetchSearchResults(searchID: history.searchID)
            candidates = []
            activeSearchID = history.searchID
            errorMessage = nil
            statusMessage = nil
            return response.orderedResults.first
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
            return nil
        }
    }

    func deleteHistory(_ history: SearchHistoryItem) async {
        isSearching = true
        defer { isSearching = false }

        do {
            let response = try await api.deleteSearchHistory(searchID: history.searchID)
            guard response.isSuccess else {
                errorMessage = response.message ?? response.msg ?? response.retmsg ?? "Delete failed."
                statusMessage = nil
                return
            }

            savedHistory.removeAll { $0.searchID == history.searchID }
            if activeSearchID == history.searchID {
                activeSearchID = nil
            }
            errorMessage = nil
            statusMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func searchAgain(from history: SearchHistoryItem) async {
        guard !isSearching, let request = makeSearchAgainRequest(from: history) else {
            return
        }

        isSearching = true
        defer { isSearching = false }

        do {
            let command = try await api.searchKeyword(
                request.keyword,
                quickMode: request.quickMode,
                tmdbID: request.tmdbID,
                mediaType: request.mediaType,
                searchID: history.searchID
            )
            guard command.isSuccess else {
                errorMessage = command.message ?? command.msg ?? command.retmsg ?? "Search failed."
                statusMessage = nil
                return
            }

            candidates = []
            activeSearchID = command.searchID
            if let id = command.searchID {
                resourceSearches?.register(VersionEntry(title: history.title, backdrop: history.backdropPath,
                                                        poster: history.posterPath, searchID: id))
            }
            errorMessage = nil
            statusMessage = command.message ?? command.msg ?? command.retmsg ?? "Search task submitted."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func download(_ result: SearchMediaResult, directory: String? = nil) async {
        await download(id: result.id, directory: directory)
    }

    func download(_ torrent: SearchTorrent, directory: String? = nil) async {
        await download(id: torrent.id, directory: directory)
    }

    private func download(id: String, directory: String?) async {
        guard downloadingIDs.insert(id).inserted else { return }
        defer { downloadingIDs.remove(id) }

        do {
            let response = try await api.downloadSearchResult(id: id, searchID: activeSearchID, directory: directory, setting: nil)
            guard response.isSuccess else {
                errorMessage = response.message ?? response.msg ?? response.retmsg ?? "Download failed."
                statusMessage = nil
                return
            }
            errorMessage = nil
            statusMessage = nil
            await refreshDownloadedMarkers()
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    func isDownloaded(_ history: SearchHistoryItem) -> Bool {
        if history.mediaIdentities.contains(where: isDownloaded) {
            return true
        }
        return SearchDownloadedTitleYearKey(title: history.title, year: nil).map(downloadedTitleYearKeys.contains) ?? false
    }

    func isDownloaded(_ result: SearchMediaResult) -> Bool {
        if result.existsInLibrary {
            return true
        }
        if SearchDownloadedMediaKey(tmdbID: result.id, mediaType: result.mediaType).map(downloadedMediaKeys.contains) == true {
            return true
        }
        return SearchDownloadedTitleYearKey(title: result.title, year: result.year).map(downloadedTitleYearKeys.contains) ?? false
    }

    func isDownloaded(_ candidate: MediaCandidate) -> Bool {
        if SearchDownloadedMediaKey(tmdbID: candidate.tmdbID ?? candidate.id, mediaType: candidate.mediaType).map(downloadedMediaKeys.contains) == true {
            return true
        }
        return SearchDownloadedTitleYearKey(title: candidate.title, year: candidate.year).map(downloadedTitleYearKeys.contains) ?? false
    }

    private func refreshDownloadedMarkers() async {
        do {
            let response = try await api.fetchDownloadHistory(page: 1)
            downloadedMediaKeys = Set(response.items.compactMap {
                SearchDownloadedMediaKey(tmdbID: $0.tmdbID, mediaType: $0.mediaType)
            })
            downloadedTitleYearKeys = Set(response.items.compactMap {
                SearchDownloadedTitleYearKey(title: $0.title, year: $0.year)
            })
        } catch {
            downloadedMediaKeys = []
            downloadedTitleYearKeys = []
        }
    }

    private func isDownloaded(_ identity: SearchMediaIdentity) -> Bool {
        if SearchDownloadedMediaKey(tmdbID: identity.tmdbID, mediaType: identity.mediaType).map(downloadedMediaKeys.contains) == true {
            return true
        }
        return SearchDownloadedTitleYearKey(title: identity.title, year: identity.year).map(downloadedTitleYearKeys.contains) ?? false
    }

    private func makeSearchAgainRequest(from history: SearchHistoryItem) -> SearchAgainRequest? {
        guard let keyword = nonEmptySearchText(history.searchMeta?.searchWord) ?? nonEmptySearchText(history.title) else {
            return nil
        }

        let identity = history.mediaIdentities.first { nonEmptyIdentityValue($0.tmdbID) != nil }
        let tmdbID = nonEmptyIdentityValue(history.searchMeta?.tmdbID)
            ?? nonEmptyIdentityValue(identity?.tmdbID)
        let mediaType = nonEmptySearchText(history.searchMeta?.mediaType)
            ?? nonEmptySearchText(identity?.mediaType)
        let canAttemptServerIdentification = mediaType != nil && inferredSearchYear(from: keyword) != nil

        return SearchAgainRequest(
            keyword: keyword,
            quickMode: tmdbID == nil && !canAttemptServerIdentification ? (history.searchMeta?.unident ?? true) : false,
            tmdbID: tmdbID,
            mediaType: mediaType
        )
    }
}

private struct SearchAgainRequest {
    let keyword: String
    let quickMode: Bool
    let tmdbID: String?
    let mediaType: String?
}

private struct SearchDownloadedMediaKey: Hashable {
    let tmdbID: String
    let mediaType: String

    init?(tmdbID: String?, mediaType: String?) {
        guard let tmdbID = tmdbID?.nilIfEmpty,
              let mediaType = normalizedSearchMediaType(mediaType) else {
            return nil
        }
        self.tmdbID = tmdbID
        self.mediaType = mediaType
    }
}

private struct SearchDownloadedTitleYearKey: Hashable {
    let title: String
    let year: String?

    init?(title: String?, year: String?) {
        let rawTitle = title
        guard let title = normalizedSearchTitle(rawTitle)?.nilIfEmpty else {
            return nil
        }
        self.title = title
        self.year = year?.nilIfEmpty ?? rawTitle.flatMap(inferredSearchYear)
    }
}

private func normalizedSearchMediaType(_ value: String?) -> String? {
    switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "mov", "movie", "movies", "电影":
        return "MOV"
    case "tv", "show", "shows", "series", "电视剧", "剧集":
        return "TV"
    default:
        return nil
    }
}

private func normalizedSearchTitle(_ value: String?) -> String? {
    guard var title = value?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
        return nil
    }
    title = title.replacingOccurrences(
        of: #"\s*\(\d{4}\)\s*$"#,
        with: "",
        options: .regularExpression
    )
    return title
        .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

private func inferredSearchYear(from value: String) -> String? {
    guard let match = value.range(of: #"\((\d{4})\)\s*$"#, options: .regularExpression) else {
        return nil
    }
    let text = String(value[match])
    return text.filter(\.isNumber).nilIfEmpty
}

private func nonEmptySearchText(_ value: String?) -> String? {
    value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
}

private func nonEmptyIdentityValue(_ value: String?) -> String? {
    let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != "0" else {
        return nil
    }
    return trimmed?.nilIfEmpty
}
