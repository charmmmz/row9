import Foundation
import Observation

protocol HomeAPI: Sendable {
    func fetchHomeFeed(
        group: HomeFeedGroup,
        filter: HomeFeedFilter,
        region: String?,
        page: Int
    ) async throws -> HomeFeedResponse
}

extension NastoolAPIClient: HomeAPI {}

protocol HomeFeaturedAPI: Sendable {
    func fetchLibraryFeaturedMovie(offset: Int) async throws -> LibraryFeaturedMovieResponse
    func addLibraryFeaturedMovieToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse
}

extension NastoolAPIClient: HomeFeaturedAPI {}

protocol ForYouAPI: Sendable {
    func fetchForYou(limit: Int) async throws -> ForYouResponse
    func hideForYouItem(
        itemKey: String,
        section: String
    ) async throws -> ForYouFeedbackResponse
    func undoForYouFeedback(token: String) async throws -> NastoolCommandResponse
    func addForYouItemToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse
}

extension NastoolAPIClient: ForYouAPI {}

protocol AuthenticatedImageAPI: Sendable {
    func fetchAuthenticatedImage(from url: URL) async throws -> Data
    func fetchFramedImage(from url: URL, portrait: Bool) async throws -> StillResponse
}

extension AuthenticatedImageAPI {
    func fetchFramedImage(from url: URL, portrait: Bool) async throws -> StillResponse {
        StillResponse(try await fetchAuthenticatedImage(from: url))
    }
}

extension NastoolAPIClient: AuthenticatedImageAPI {}

protocol HomeDetailAPI: Sendable {
    func fetchHomeMediaDetail(tmdbID: String, mediaType: String) async throws -> HomeMediaDetailResponse
    func searchKeyword(
        _ keyword: String,
        quickMode: Bool,
        tmdbID: String?,
        mediaType: String?,
        searchID: String?
    ) async throws -> NastoolCommandResponse
    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse
}

extension NastoolAPIClient: HomeDetailAPI {}

struct MediaDetailItem: Identifiable, Equatable, Hashable {
    let tmdbID: String
    let mediaType: String
    let title: String
    let year: String?
    let posterPath: String?
    let backdropPath: String?
    let overview: String?
    let voteText: String?
    let ratings: [HomeMediaRating]
    let isFavorite: Bool
    let rssID: String?
    var libraryItemID: String? = nil
    var libraryServer: String? = nil
    var libraryURL: URL? = nil
    var inProgress = false

    var id: String {
        if tmdbID.isEmpty, let libraryItemID { return "local:" + libraryItemID }
        return "\(mediaType.uppercased())-\(tmdbID)"
    }

    func merged(with detail: HomeMediaDetail) -> MediaDetailItem {
        MediaDetailItem(
            tmdbID: detail.tmdbID.nilIfEmpty ?? tmdbID,
            mediaType: mediaType,
            title: detail.title?.nilIfEmpty ?? title,
            year: detail.year?.nilIfEmpty ?? year,
            posterPath: detail.posterPath?.nilIfEmpty ?? posterPath,
            backdropPath: detail.backdropPath?.nilIfEmpty ?? backdropPath,
            overview: detail.overview?.nilIfEmpty ?? overview,
            voteText: detail.voteText?.nilIfEmpty ?? voteText,
            ratings: detail.ratings.isEmpty ? ratings : detail.ratings,
            isFavorite: detail.isFavorite ?? isFavorite,
            rssID: detail.rssID ?? rssID, libraryItemID: libraryItemID, libraryServer: libraryServer,
            libraryURL: libraryURL, inProgress: inProgress
        )
    }
}

extension HomePosterItem {
    var mediaDetailItem: MediaDetailItem {
        MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: type,
            title: title,
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            overview: overview,
            voteText: voteText,
            ratings: ratings,
            isFavorite: isFavorite,
            rssID: rssID
        )
    }
}

extension LibraryFeaturedMovie {
    var mediaDetailItem: MediaDetailItem {
        MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: "MOV",
            title: title,
            year: year,
            posterPath: posterPath,
            backdropPath: backdropPath,
            overview: overview,
            voteText: ratings.first {
                $0.source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "tmdb"
            }?.displayText,
            ratings: ratings,
            isFavorite: true,
            rssID: nil, libraryItemID: id.nilIfEmpty, libraryServer: mediaServer
        )
    }
}

extension ForYouItem {
    var visibleRating: HomeMediaRating? {
        guard let rating, rating.visibleSource != nil else { return nil }
        return rating
    }

    var mediaDetailItem: MediaDetailItem? {
        guard let tmdbID = tmdbID.nilIfEmpty else { return nil }
        return makeDetail(tmdbID: tmdbID)
    }

    // Continue Watching can include local files with no catalog match.
    var resumeDetailItem: MediaDetailItem {
        var item = makeDetail(tmdbID: tmdbID.nilIfEmpty ?? "")
        item.libraryURL = playbackLink
        return item
    }

    private func makeDetail(tmdbID: String) -> MediaDetailItem {
        let rating = visibleRating
        return MediaDetailItem(
            tmdbID: tmdbID,
            mediaType: isTV ? "TV" : "MOV",
            title: headline,
            year: year,
            posterPath: imagePath,
            backdropPath: heroPath,
            overview: overview,
            voteText: rating?.displayText.nilIfEmpty,
            ratings: rating.map { [$0] } ?? [],
            isFavorite: local,
            rssID: nil, libraryItemID: local ? itemID.nilIfEmpty : nil, libraryServer: local ? mediaServer : nil,
            inProgress: local && (progressPercent > 0 || playbackPositionTicks > 0)
        )
    }
}

struct ForYouDeckCard: Equatable, Hashable, Identifiable {
    let item: ForYouItem
    let sectionID: String
    let sectionTitle: String

    var id: String { "\(sectionID):\(item.key)" }
}

enum ForYouDeckBuilder {
    static func cards(
        from sections: [ForYouSection],
        date: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [ForYouDeckCard] {
        let preferredSections = sections.filter { $0.id != "continue" }
        var seenKeys = Set<String>()
        let cards = preferredSections.flatMap { section in
            section.items.compactMap { item -> ForYouDeckCard? in
                guard item.local,
                      !item.itemID.isEmpty,
                      seenKeys.insert(item.key).inserted else {
                    return nil
                }
                return ForYouDeckCard(
                    item: item,
                    sectionID: section.id,
                    sectionTitle: section.title
                )
            }
        }

        let components = calendar.dateComponents(
            [.year, .month, .day],
            from: date
        )
        let dayKey = [
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        ]
        .map(String.init)
        .joined(separator: "-")

        return cards.sorted { lhs, rhs in
            let leftScore = stableScore(for: "\(dayKey)|\(lhs.item.key)")
            let rightScore = stableScore(for: "\(dayKey)|\(rhs.item.key)")
            if leftScore == rightScore {
                return lhs.id < rhs.id
            }
            return leftScore < rightScore
        }
    }

    private static func stableScore(for value: String) -> UInt64 {
        value.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}

enum ForYouDrawDuration: String, CaseIterable, Identifiable {
    case any
    case short
    case standard
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any:
            "不限"
        case .short:
            "少于 105 分钟"
        case .standard:
            "105–145 分钟"
        case .long:
            "超过 145 分钟"
        }
    }

    func matches(runtimeMinutes: Int) -> Bool {
        guard runtimeMinutes > 0 else {
            return false
        }
        switch self {
        case .any:
            return true
        case .short:
            return runtimeMinutes < 105
        case .standard:
            return (105...145).contains(runtimeMinutes)
        case .long:
            return runtimeMinutes > 145
        }
    }
}

enum ForYouDrawGenre: String, CaseIterable, Identifiable {
    case any
    case action
    case suspense
    case scienceFiction
    case comedy
    case drama
    case animation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any:
            "不限"
        case .action:
            "动作冒险"
        case .suspense:
            "悬疑犯罪"
        case .scienceFiction:
            "科幻奇幻"
        case .comedy:
            "喜剧"
        case .drama:
            "剧情爱情"
        case .animation:
            "动画"
        }
    }

    fileprivate var keywords: Set<String> {
        switch self {
        case .any:
            []
        case .action:
            ["action", "adventure", "动作", "冒险"]
        case .suspense:
            ["thriller", "mystery", "crime", "悬疑", "惊悚", "犯罪"]
        case .scienceFiction:
            [
                "science fiction",
                "sci-fi",
                "fantasy",
                "科幻",
                "奇幻"
            ]
        case .comedy:
            ["comedy", "喜剧"]
        case .drama:
            ["drama", "romance", "剧情", "爱情"]
        case .animation:
            ["animation", "动画"]
        }
    }
}

enum ForYouDrawMood: String, CaseIterable, Identifiable {
    case anything
    case relax
    case exciting
    case thoughtful

    var id: String { rawValue }

    var title: String {
        switch self {
        case .anything:
            "不限"
        case .relax:
            "轻松"
        case .exciting:
            "紧张"
        case .thoughtful:
            "悬疑"
        }
    }

    fileprivate var keywords: Set<String> {
        switch self {
        case .anything:
            []
        case .relax:
            [
                "comedy",
                "family",
                "animation",
                "romance",
                "喜剧",
                "家庭",
                "动画",
                "爱情"
            ]
        case .exciting:
            [
                "action",
                "adventure",
                "thriller",
                "horror",
                "动作",
                "冒险",
                "惊悚",
                "恐怖"
            ]
        case .thoughtful:
            [
                "mystery",
                "crime",
                "science fiction",
                "documentary",
                "悬疑",
                "犯罪",
                "科幻",
                "纪录"
            ]
        }
    }
}

struct ForYouDrawPreferences: Equatable {
    var duration: ForYouDrawDuration = .any
    var genre: ForYouDrawGenre = .any
    var mood: ForYouDrawMood = .anything
}

enum ForYouDrawBuilder {
    private static func candidates(in cards: [ForYouDeckCard], genre: ForYouDrawGenre) -> [ForYouDeckCard] {
        let keywords = genre.keywords
        guard !keywords.isEmpty else { return cards }
        return cards.filter { !normalizedGenres(for: $0).isDisjoint(with: keywords) }
    }

    static func draw(
        from cards: [ForYouDeckCard],
        preferences: ForYouDrawPreferences,
        seed: Int,
        count: Int = 3,
        avoiding previous: Set<String> = []
    ) -> [ForYouDeckCard] {
        candidates(in: cards, genre: preferences.genre)
            .map { card in
                (
                    card: card,
                    repeatFilm: previous.contains(card.item.key),
                    preferenceScore: preferenceScore(
                        card,
                        preferences: preferences
                    ),
                    shuffleScore: stableScore(
                        for: "\(seed)|\(card.id)"
                    )
                )
            }
            .sorted { lhs, rhs in
                // On an explicit redraw, reuse a film only if fewer than three others qualify.
                if lhs.repeatFilm != rhs.repeatFilm { return !lhs.repeatFilm }
                if lhs.preferenceScore != rhs.preferenceScore {
                    return lhs.preferenceScore > rhs.preferenceScore
                }
                if lhs.shuffleScore != rhs.shuffleScore {
                    return lhs.shuffleScore < rhs.shuffleScore
                }
                return lhs.card.id < rhs.card.id
            }
            .prefix(max(0, count))
            .map(\.card)
    }

    private static func preferenceScore(
        _ card: ForYouDeckCard,
        preferences: ForYouDrawPreferences
    ) -> Int {
        var score = 0
        if preferences.duration != .any,
           preferences.duration.matches(
               runtimeMinutes: card.item.runtimeMinutes
           ) {
            score += 8
        }
        if !preferences.mood.keywords.isEmpty,
           !normalizedGenres(for: card).isDisjoint(
               with: preferences.mood.keywords
           ) {
            score += 4
        }
        return score
    }

    private static func normalizedGenres(
        for card: ForYouDeckCard
    ) -> Set<String> {
        Set(
            card.item.genres.map {
                $0.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).lowercased()
            }
        )
    }

    private static func stableScore(for value: String) -> UInt64 {
        value.utf8.reduce(14_695_981_039_346_656_037) { hash, byte in
            (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
    }
}

@MainActor
@Observable
final class ForYouStore {
    // Shared by the lineup and the ticket sheet for this signed-in workspace only.
    let artwork = LineupArtwork()

    private struct HiddenCard {
        let card: ForYouDeckCard
        let index: Int
        let undoToken: String
    }

    private let api: ForYouAPI
    private var didAttemptInitialLoad = false
    private var hiddenCard: HiddenCard?
    private var continueWatchingItemIDs = Set<String>()

    private(set) var sections: [ForYouSection] = []
    private(set) var festival: WeeklyFestival?
    private(set) var cards: [ForYouDeckCard] = [] {
        didSet {
            // Rebuild on load, hide and undo, never from the shuffled order of the draw.
            festival = WeeklyFestival(sections: sections, available: Set(cards.map(\.item.key)))
        }
    }
    private var loadingFeed = false

    // Preserve the server's curation order. Only the separate draw uses the daily shuffle.
    private var lineupSection: ForYouSection? {
        let available = Set(cards.map { $0.item.key })
        let candidates = sections.filter { section in
            section.id != "continue" && section.items.contains { available.contains($0.key) }
        }
        // A configurable shelf must not reappear in the fixed slot when top picks are absent.
        return candidates.first { $0.id == "top_picks" } ?? candidates.first { HomeShelf(rawValue: $0.id) == nil }
    }

    var lineupTitle: String {
        lineupSection?.title.nilIfEmpty ?? "为你推荐"
    }

    var lineup: [ForYouItem] {
        var available = Set(cards.map { $0.item.key })
        let items = lineupSection?.items ?? []
        return Array(items.filter { available.remove($0.key) != nil }.prefix(10))
    }

    var inProgress: [ForYouItem] {
        sections.first { $0.id == "continue" }?.items ?? []
    }

    func homeItems(_ shelf: HomeShelf) -> [ForYouItem] {
        guard let source = sections.first(where: { $0.id == shelf.rawValue }) else { return [] }
        var seen = Set<String>()
        let available = Set(cards.map(\.item.key))
        return Array(source.items.filter {
            (!$0.local || available.contains($0.key)) && seen.insert($0.key).inserted
        }.prefix(10))
    }

    var localPicks: [ForYouItem] {
        var seen = Set<String>()
        let available = Set(cards.map { $0.item.key })
        return sections.flatMap(\.items).filter {
            $0.local && !$0.itemID.isEmpty &&
                (available.contains($0.key) || $0.playbackPositionTicks > 0 || $0.progressPercent > 0) &&
                seen.insert($0.itemID).inserted
        }
    }

    func select(_ item: ForYouItem) {
        guard !isSendingFeedback, !isAddingToContinue,
              let index = cards.firstIndex(where: { $0.item.key == item.key }) else { return }
        currentIndex = index
    }

    private(set) var currentIndex = 0
    private(set) var personalized = false
    private(set) var isLoading = true
    private(set) var isSendingFeedback = false
    private(set) var isAddingToContinue = false
    private(set) var errorMessage: String?

    init(api: ForYouAPI) {
        self.api = api
    }

    var currentCard: ForYouDeckCard? {
        guard cards.indices.contains(currentIndex) else {
            return nil
        }
        return cards[currentIndex]
    }

    var canUndoFeedback: Bool {
        hiddenCard != nil && !isSendingFeedback
    }

    func isInContinueWatching(_ item: ForYouItem) -> Bool {
        item.playbackPositionTicks > 0 || continueWatchingItemIDs.contains(item.itemID)
    }

    func loadIfNeeded() async {
        guard !didAttemptInitialLoad else {
            return
        }
        didAttemptInitialLoad = true
        await load()
    }

    func reload() async {
        didAttemptInitialLoad = true
        await load()
    }

    func hideCurrent() async {
        guard let card = currentCard, !isSendingFeedback, !loadingFeed else {
            return
        }
        isSendingFeedback = true
        defer {
            isSendingFeedback = false
        }
        do {
            let response = try await api.hideForYouItem(
                itemKey: card.item.key,
                section: card.sectionID
            )
            guard response.code == 0,
                  let undoToken = response.data.undoToken?.nilIfEmpty else {
                errorMessage = response.message ?? "无法提交不感兴趣反馈。"
                return
            }

            guard let removedIndex = cards.firstIndex(where: { $0.id == card.id }) else { return }
            hiddenCard = HiddenCard(
                card: card,
                index: removedIndex,
                undoToken: undoToken
            )
            cards.remove(at: removedIndex)
            if cards.isEmpty {
                currentIndex = 0
            } else if currentIndex >= cards.count {
                currentIndex = 0
            }
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            errorMessage = error.displayMessage
        }
    }

    func undoLastFeedback() async {
        guard let hiddenCard, !isSendingFeedback, !loadingFeed else {
            return
        }
        isSendingFeedback = true
        defer {
            isSendingFeedback = false
        }
        do {
            let response = try await api.undoForYouFeedback(
                token: hiddenCard.undoToken
            )
            guard response.isSuccess else {
                errorMessage = response.message
                    ?? response.msg
                    ?? response.retmsg
                    ?? "无法撤销反馈。"
                return
            }

            let insertionIndex = min(hiddenCard.index, cards.count)
            cards.insert(hiddenCard.card, at: insertionIndex)
            currentIndex = insertionIndex
            self.hiddenCard = nil
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            errorMessage = error.displayMessage
        }
    }

    func addCurrentToContinueWatching() async {
        guard let item = currentCard?.item,
              !item.itemID.isEmpty,
              !isAddingToContinue,
              !isInContinueWatching(item) else {
            return
        }
        isAddingToContinue = true
        defer {
            isAddingToContinue = false
        }
        do {
            let response = try await api.addForYouItemToContinue(
                itemID: item.itemID
            )
            guard response.isSuccess else {
                errorMessage = response.message
                    ?? response.msg
                    ?? response.retmsg
                    ?? "无法加入继续播放。"
                return
            }
            continueWatchingItemIDs.insert(item.itemID)
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            errorMessage = error.displayMessage
        }
    }

    private func load() async {
        guard !loadingFeed, !isSendingFeedback, !isAddingToContinue else {
            return
        }
        loadingFeed = true
        isLoading = true
        defer {
            loadingFeed = false
            if sections.isEmpty && (Task.isCancelled || errorMessage != nil) { didAttemptInitialLoad = false }
            isLoading = false
        }
        do {
            let response = try await api.fetchForYou(limit: 20)
            guard response.code == 0 else {
                errorMessage = response.message ?? "为你推荐加载失败。"
                return
            }
            personalized = response.data.personalized
            sections = response.data.sections
            cards = ForYouDeckBuilder.cards(from: response.data.sections)
            currentIndex = 0
            hiddenCard = nil
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return
            }
            errorMessage = error.displayMessage
        }
    }
}

struct HomeMediaDetailCacheKey: Hashable {
    let tmdbID: String
    let mediaType: String

    init(tmdbID: String, mediaType: String) {
        self.tmdbID = tmdbID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.mediaType = mediaType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    init(item: MediaDetailItem) {
        self.init(tmdbID: item.tmdbID, mediaType: item.mediaType)
    }

    init(item: HomePosterItem) {
        self.init(tmdbID: item.tmdbID, mediaType: item.type)
    }
}

struct HomeMediaDetailCache {
    private var storage: [HomeMediaDetailCacheKey: HomeMediaDetail] = [:]

    func detail(for key: HomeMediaDetailCacheKey) -> HomeMediaDetail? {
        storage[key]
    }

    @discardableResult
    mutating func store(_ detail: HomeMediaDetail, for key: HomeMediaDetailCacheKey) -> Bool {
        guard detail.isCacheableHomeDetail else {
            return false
        }
        storage[key] = detail
        return true
    }
}

private extension HomeMediaDetail {
    var isCacheableHomeDetail: Bool {
        !tmdbID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            Self.hasText(title) ||
            Self.hasText(year) ||
            Self.hasText(voteText) ||
            Self.hasText(posterPath) ||
            Self.hasText(backdropPath) ||
            Self.hasText(overview) ||
            isFavorite != nil ||
            rssID != nil ||
            !ratings.isEmpty
    }

    static func hasText(_ value: String?) -> Bool {
        guard let value else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

protocol HomeFeaturedPositionStorage {
    func loadOffset() -> Int
    func saveOffset(_ offset: Int)
}

struct UserDefaultsHomeFeaturedPositionStorage: HomeFeaturedPositionStorage {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "home.library-featured.offset") {
        self.defaults = defaults
        self.key = key
    }

    func loadOffset() -> Int {
        max(0, defaults.integer(forKey: key))
    }

    func saveOffset(_ offset: Int) {
        defaults.set(max(0, offset), forKey: key)
    }
}

@MainActor
@Observable
final class HomeFeaturedStore {
    private let api: HomeFeaturedAPI
    private let positionStorage: HomeFeaturedPositionStorage
    private var didAttemptInitialLoad = false
    private var continueWatchingItemIDs = Set<String>()

    private(set) var movie: LibraryFeaturedMovie?
    private(set) var index = 0
    private(set) var total = 0
    private(set) var personalized = false
    private(set) var isLoading = true
    private(set) var isSwitching = false
    private(set) var isAddingToContinue = false
    private(set) var errorMessage: String?

    init(
        api: HomeFeaturedAPI,
        positionStorage: HomeFeaturedPositionStorage = UserDefaultsHomeFeaturedPositionStorage()
    ) {
        self.api = api
        self.positionStorage = positionStorage
    }

    var canLoadNext: Bool {
        total > 1 && !isLoading
    }

    var isCurrentInContinueWatching: Bool {
        guard let movie else {
            return false
        }
        return movie.playbackPositionTicks > 0
            || continueWatchingItemIDs.contains(movie.id)
    }

    func loadIfNeeded() async {
        guard !didAttemptInitialLoad else {
            return
        }
        didAttemptInitialLoad = true
        await load(offset: positionStorage.loadOffset())
    }

    func reloadCurrent() async {
        didAttemptInitialLoad = true
        await load(offset: index)
    }

    func loadNext() async {
        guard canLoadNext else {
            return
        }
        await load(offset: index + 1)
    }

    func addCurrentToContinueWatching() async {
        guard let movie,
              !isAddingToContinue,
              !isCurrentInContinueWatching else {
            return
        }
        isAddingToContinue = true
        defer {
            isAddingToContinue = false
        }
        do {
            let response = try await api.addLibraryFeaturedMovieToContinue(
                itemID: movie.id
            )
            guard response.isSuccess else {
                errorMessage = response.message
                    ?? response.msg
                    ?? response.retmsg
                    ?? "Failed to add to Continue Watching."
                return
            }
            continueWatchingItemIDs.insert(movie.id)
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            errorMessage = error.displayMessage
        }
    }

    private func load(offset: Int) async {
        guard !isLoading || movie == nil else {
            return
        }

        isLoading = true
        isSwitching = movie != nil
        defer {
            if movie == nil && (Task.isCancelled || errorMessage != nil) { didAttemptInitialLoad = false }
            isLoading = false
            isSwitching = false
        }

        do {
            let response = try await api.fetchLibraryFeaturedMovie(offset: max(0, offset))
            guard response.code == 0 else {
                errorMessage = response.message ?? "Library recommendation failed."
                return
            }

            personalized = response.data.personalized
            index = max(0, response.data.index)
            total = max(0, response.data.total)
            movie = response.data.item
            positionStorage.saveOffset(index)
            errorMessage = nil
        } catch {
            if error is CancellationError {
                return
            }
            if let urlError = error as? URLError, urlError.code == .cancelled {
                return
            }
            errorMessage = error.displayMessage
        }
    }
}

enum HomeRegionSelection: Equatable, Hashable {
    case automatic
    case region(String)

    var storedRegionCode: String? {
        switch self {
        case .automatic:
            nil
        case .region(let code):
            Self.normalizedRegionCode(code)
        }
    }

    static func normalizedRegionCode(_ code: String?) -> String? {
        guard let code else {
            return nil
        }

        let normalized = code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard normalized.count == 2, normalized.allSatisfy(\.isLetter) else {
            return nil
        }
        return normalized
    }
}

protocol HomeRegionStorage {
    func loadRegionCode() -> String?
    func saveRegionCode(_ regionCode: String?)
}

struct UserDefaultsHomeRegionStorage: HomeRegionStorage {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "home.region.override") {
        self.defaults = defaults
        self.key = key
    }

    func loadRegionCode() -> String? {
        HomeRegionSelection.normalizedRegionCode(defaults.string(forKey: key))
    }

    func saveRegionCode(_ regionCode: String?) {
        if let regionCode = HomeRegionSelection.normalizedRegionCode(regionCode) {
            defaults.set(regionCode, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

extension HomeFeedFilter {
    static let exploreTabs: [Self] = [.today, .week, .streaming, .theaters, .trakt]

    var exploreTitle: String {
        switch self {
        case .today: "今日"
        case .week: "本周"
        case .streaming: "流媒体"
        case .theaters: "院线"
        case .trakt: "推荐"
        }
    }

    var group: HomeFeedGroup {
        switch self {
        case .today, .week: .trending
        case .streaming, .theaters: .popular
        case .trakt: .recommend
        }
    }
}

extension HomePosterItem {
    var exploreKey: String { "\(type):\(id)" }
}

@MainActor
@Observable
final class HomeStore {
    private let api: HomeAPI
    private let localeRegionProvider: () -> String?
    private let regionStorage: HomeRegionStorage
    private var loadGeneration = 0
    private(set) var loadedFeedKey: HomeFeedRequestKey?

    var selectedGroup: HomeFeedGroup = .trending
    var selectedFilter: HomeFeedFilter = .today
    var regionSelection: HomeRegionSelection {
        didSet {
            regionStorage.saveRegionCode(regionSelection.storedRegionCode)
        }
    }

    private(set) var items: [HomePosterItem] = []
    private(set) var page = 0
    private(set) var hasMore = false
    private(set) var isLoading = false
    private(set) var isRefreshingItems = false
    private(set) var failedLoadingMore = false
    var errorMessage: String?

    init(
        api: HomeAPI,
        localeRegionProvider: @escaping () -> String? = {
            Locale.autoupdatingCurrent.region?.identifier
        },
        regionStorage: HomeRegionStorage = UserDefaultsHomeRegionStorage()
    ) {
        self.api = api
        self.localeRegionProvider = localeRegionProvider
        self.regionStorage = regionStorage

        if let storedRegionCode = regionStorage.loadRegionCode() {
            regionSelection = .region(storedRegionCode)
        } else {
            regionSelection = .automatic
        }
    }

    var filters: [HomeFeedFilter] {
        switch selectedGroup {
        case .recommend:
            []
        case .trending:
            [.today, .week]
        case .popular:
            [.streaming, .theaters]
        }
    }

    var effectiveRegion: String? {
        switch regionSelection {
        case .automatic:
            HomeRegionSelection.normalizedRegionCode(localeRegionProvider())
        case .region(let code):
            HomeRegionSelection.normalizedRegionCode(code)
        }
    }

    var requestRegion: String? {
        switch selectedGroup {
        case .recommend, .trending:
            nil
        case .popular:
            effectiveRegion
        }
    }

    func select(explore filter: HomeFeedFilter) {
        selectedGroup = filter.group
        selectedFilter = filter
    }

    func select(group: HomeFeedGroup) {
        selectedGroup = group
        selectedFilter = defaultFilter(for: group)
    }

    func select(filter: HomeFeedFilter) {
        guard filters.contains(filter) else {
            return
        }
        selectedFilter = filter
    }

    func loadInitial() async {
        loadGeneration += 1
        await load(page: 1, replacingExistingItems: true, generation: loadGeneration)
    }

    func loadIfNeeded() async {
        let feedKey = currentFeedKey
        guard loadedFeedKey != feedKey || page == 0 else {
            return
        }
        await loadInitial()
    }

    func loadMore() async {
        guard hasMore, !isLoading, loadedFeedKey == currentFeedKey else {
            return
        }
        await load(page: page + 1, replacingExistingItems: false, generation: loadGeneration)
    }

    private func load(page: Int, replacingExistingItems: Bool, generation: Int) async {
        let requested = currentFeedKey
        errorMessage = nil
        failedLoadingMore = false
        isLoading = true
        if replacingExistingItems {
            isRefreshingItems = true
        }
        defer {
            if generation == loadGeneration {
                isLoading = false
                if replacingExistingItems {
                    isRefreshingItems = false
                }
            }
        }

        do {
            let requestStartedAt = Date()
            print("[HomeStore] feed load start group=\(selectedGroup.rawValue) filter=\(selectedFilter.rawValue) page=\(page) region=\(requestRegion ?? "nil")")
            let response = try await api.fetchHomeFeed(
                group: selectedGroup,
                filter: selectedFilter,
                region: requestRegion,
                page: page
            )
            print("[HomeStore] feed load response group=\(selectedGroup.rawValue) filter=\(selectedFilter.rawValue) page=\(page) code=\(response.code) items=\(response.data.items.count) cost=\(String(format: "%.2f", Date().timeIntervalSince(requestStartedAt)))s")

            guard generation == loadGeneration, requested == currentFeedKey else {
                return
            }

            guard response.code == 0 else {
                failedLoadingMore = !replacingExistingItems
                errorMessage = response.message ?? "暂时无法读取片单。"
                return
            }

            self.page = response.data.page
            hasMore = response.data.hasMore
            // Charts can move between page requests. Movies and shows may also share a TMDB number.
            if replacingExistingItems {
                items = []
                loadedFeedKey = requested
            }
            var seen = Set(items.map(\.exploreKey))
            items.append(contentsOf: response.data.items.filter { seen.insert($0.exploreKey).inserted })
            errorMessage = nil
        } catch {
            guard generation == loadGeneration, requested == currentFeedKey,
                  !Task.isCancelled, !error.isRequestCancellation else { return }
            print("[HomeStore] feed load failed group=\(selectedGroup.rawValue) filter=\(selectedFilter.rawValue) page=\(page) error=\(error.localizedDescription)")
            failedLoadingMore = !replacingExistingItems
            errorMessage = error.displayMessage
        }
    }

    private func defaultFilter(for group: HomeFeedGroup) -> HomeFeedFilter {
        switch group {
        case .recommend:
            .trakt
        case .trending:
            .today
        case .popular:
            .streaming
        }
    }

    private var currentFeedKey: HomeFeedRequestKey {
        HomeFeedRequestKey(
            group: selectedGroup,
            filter: selectedFilter,
            region: requestRegion
        )
    }
}

struct HomeFeedRequestKey: Hashable {
    let group: HomeFeedGroup
    let filter: HomeFeedFilter
    let region: String?
}
