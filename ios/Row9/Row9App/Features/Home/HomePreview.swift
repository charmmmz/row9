#if DEBUG
import SwiftUI

#Preview {
    NavigationStack {
        HomeView(api: PreviewHomeAPI(), imageBaseURL: URL(string: "https://nas.example.com"))
    }
}

private struct PreviewHomeAPI: HomeViewAPI {
    func fetchLibraryFeaturedMovie(offset: Int) async throws -> LibraryFeaturedMovieResponse {
        LibraryFeaturedMovieResponse(
            code: 0,
            success: true,
            message: nil,
            data: LibraryFeaturedMoviePayload(
                personalized: true,
                index: offset,
                total: 8,
                item: LibraryFeaturedMovie(
                    id: "featured-1",
                    tmdbID: "10404",
                    title: "大红灯笼高高挂",
                    year: "1991",
                    overview: "A young woman enters a powerful household where attention and privilege are fiercely contested.",
                    genres: ["剧情"],
                    runtimeMinutes: 125,
                    posterPath: nil,
                    backdropPath: nil,
                    ratings: [
                        HomeMediaRating(
                            source: "tmdb",
                            label: "TMDB",
                            value: 7.9,
                            maxValue: 10,
                            displayText: "7.9",
                            url: URL(string: "https://www.themoviedb.org/movie/10404")
                        )
                    ],
                    reason: "因为你常看剧情 · 高分未看"
                )
            )
        )
    }

    func addLibraryFeaturedMovieToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(
            code: 0,
            retcode: nil,
            success: true,
            message: "Added to Continue Watching",
            msg: nil,
            retmsg: nil
        )
    }

    func fetchHomeFeed(
        group: HomeFeedGroup,
        filter: HomeFeedFilter,
        region: String?,
        page: Int
    ) async throws -> HomeFeedResponse {
        HomeFeedResponse(
            code: 0,
            success: true,
            message: nil,
            data: HomeFeedPayload(
                group: group,
                filter: filter,
                region: region,
                page: page,
                hasMore: false,
                items: [
                    HomePosterItem(
                        id: "movie-1",
                        title: "The Electric State",
                        type: "MOV",
                        mediaType: "Movie",
                        year: "2025",
                        voteText: "7.2",
                        posterPath: nil,
                        overview: "A drifter searches for a missing sibling across a strange machine-haunted landscape."
                    ),
                    HomePosterItem(
                        id: "tv-1",
                        title: "The Last of Us",
                        type: "TV",
                        mediaType: "TV",
                        year: "2025",
                        voteText: "8.6",
                        posterPath: nil,
                        overview: "Survivors cross a changed world."
                    )
                ]
            )
        )
    }

    func searchKeyword(
        _ keyword: String,
        quickMode: Bool,
        tmdbID: String?,
        mediaType: String?,
        searchID: String?
    ) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func fetchHomeMediaDetail(tmdbID: String, mediaType: String) async throws -> HomeMediaDetailResponse {
        HomeMediaDetailResponse(
            code: 0,
            success: true,
            message: nil,
            msg: nil,
            data: HomeMediaDetail(
                tmdbID: tmdbID,
                title: nil,
                year: nil,
                voteText: "7.2",
                posterPath: nil,
                backdropPath: nil,
                overview: nil,
                ratings: [
                    HomeMediaRating(source: "tmdb", label: "TMDB", value: 7.2, maxValue: 10, displayText: "7.2")
                ]
            )
        )
    }

    func addSubscription(_ request: AddSubscriptionRequest) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func fetchForYou(limit: Int) async throws -> ForYouResponse {
        ForYouResponse(
            code: 0,
            success: true,
            message: nil,
            data: ForYouPayload(
                personalized: true,
                sections: [
                    ForYouSection(
                        id: "top_picks",
                        title: "馆内精选",
                        subtitle: "优先从你的媒体库中挑选",
                        items: [
                            ForYouItem(
                                key: "local:preview-1",
                                local: true,
                                itemID: "preview-1",
                                tmdbID: "10404",
                                title: "大红灯笼高高挂",
                                year: "1991",
                                overview: "在一座深宅里，目光、规矩与命运交错。",
                                imagePath: "/preview-poster",
                                rating: HomeMediaRating(
                                    source: "vote",
                                    label: "媒体库",
                                    value: 8.2,
                                    maxValue: 10,
                                    displayText: "8.2"
                                ),
                                reason: "因为你常看剧情",
                                mediaServer: "emby",
                                mediaServerURL: URL(
                                    string:
                                        "https://emby.example.com/web/index.html#!/item?id=preview-1"
                                )
                            ),
                            ForYouItem(
                                key: "local:preview-2",
                                local: true,
                                itemID: "preview-2",
                                tmdbID: "12493",
                                title: "霸王别姬",
                                year: "1993",
                                overview: "半个世纪的舞台与人生。",
                                imagePath: "/preview-poster",
                                reason: "高分未看",
                                mediaServer: "emby",
                                mediaServerURL: URL(
                                    string:
                                        "https://emby.example.com/web/index.html#!/item?id=preview-2"
                                )
                            )
                        ]
                    )
                ]
            )
        )
    }

    func hideForYouItem(
        itemKey: String,
        section: String
    ) async throws -> ForYouFeedbackResponse {
        ForYouFeedbackResponse(
            code: 0,
            success: true,
            message: nil,
            data: ForYouFeedbackPayload(undoToken: "preview-undo")
        )
    }

    func undoForYouFeedback(
        token: String
    ) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(
            code: 0,
            retcode: nil,
            success: true,
            message: nil,
            msg: nil,
            retmsg: nil
        )
    }

    func addForYouItemToContinue(
        itemID: String
    ) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(
            code: 0,
            retcode: nil,
            success: true,
            message: nil,
            msg: nil,
            retmsg: nil
        )
    }

    func fetchAuthenticatedImage(from url: URL) async throws -> Data {
        let size = CGSize(width: 720, height: 1080)
        return UIGraphicsImageRenderer(size: size).jpegData(
            withCompressionQuality: 0.9
        ) { context in
            let colors = [
                UIColor(red: 0.12, green: 0.08, blue: 0.24, alpha: 1).cgColor,
                UIColor(red: 0.58, green: 0.10, blue: 0.22, alpha: 1).cgColor,
                UIColor(red: 0.04, green: 0.03, blue: 0.08, alpha: 1).cgColor
            ]
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors as CFArray,
                locations: [0, 0.48, 1]
            )
            if let gradient {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }

            UIColor.white.withAlphaComponent(0.13).setFill()
            context.cgContext.fillEllipse(
                in: CGRect(x: 380, y: 90, width: 250, height: 250)
            )
            context.cgContext.fillEllipse(
                in: CGRect(x: 90, y: 360, width: 360, height: 360)
            )
        }
    }

    func fetchCurrentPlayback() async throws -> MobilePlaybackResponse {
        MobilePlaybackResponse(
            code: 0,
            result: [
                MobilePlaybackSession(
                    server: "emby",
                    sessionID: "preview",
                    user: "Charm",
                    device: "Living Room",
                    client: "Emby",
                    title: "The Electric State",
                    subtitle: "18:23 / 01:42:00",
                    state: "playing",
                    progress: 18.0,
                    imagePath: nil
                )
            ]
        )
    }
}
#endif
