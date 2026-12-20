#if DEBUG
import SwiftUI

#Preview {
    NavigationStack {
        SearchView(api: PreviewSearchAPI(), imageBaseURL: URL(string: "https://nas.example.com"))
    }
}

private struct PreviewSearchAPI: SearchAPI {
    func fetchMediaCandidates(keyword: String, source: String?) async throws -> NastoolResultResponse<[MediaCandidate]> {
        NastoolResultResponse(
            code: 0,
            success: true,
            message: nil,
            msg: nil,
            total: 1,
            result: [
                MediaCandidate(
                    id: "preview",
                    title: "Example Movie",
                    year: "2024",
                    mediaType: "电影",
                    vote: "7.6",
                    posterPath: "/poster.jpg",
                    tmdbID: "preview",
                    overview: "A TMDB match from NASTOOL.",
                    link: "https://www.themoviedb.org/movie/preview"
                )
            ]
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

    func fetchSearchHistory() async throws -> SearchHistoryResponse {
        SearchHistoryResponse(code: 0, total: 1, result: [
            SearchHistoryItem(
                searchID: "preview-search",
                title: "Example Movie (2024)",
                mediaCount: 1,
                torrentCount: 1,
                siteCount: 1,
                latestID: 1,
                posterPath: "/poster.jpg",
                mediaIdentities: [
                    SearchMediaIdentity(title: "Example Movie", year: "2024", mediaType: "MOV", tmdbID: "preview")
                ]
            )
        ])
    }

    func fetchDownloadHistory(page: Int) async throws -> DownloadHistoryResponse {
        DownloadHistoryResponse(code: 0, items: [
            CompletedDownloadTask(id: "preview", title: "Example Movie", mediaType: "MOV", year: "2024", tmdbID: "preview")
        ])
    }

    func deleteSearchHistory(searchID: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func fetchSearchResults(searchID: String?) async throws -> SearchResultsResponse {
        let data = Data("""
        {
          "code": 0,
          "total": 1,
          "result": {
            "Example Movie": {
              "key": "preview",
              "title": "Example Movie",
              "year": "2024",
              "type": "电影",
              "poster": "/poster.jpg",
              "overview": "A search result from NASTOOL.",
              "exist": false,
              "torrent_dict": [
                [
                  "MOV",
                  {
                    "webdl_1080p": {
                      "group_total": 1,
                      "group_torrents": {
                        "unique": {
                          "torrent_list": [
                            {
                              "id": "torrent-preview",
                              "site": "PTSite",
                              "torrent_name": "Example.Movie.2024.1080p.WEB-DL",
                              "description": "WEB-DL / 1080p",
                              "size": "8 GB",
                              "respix": "1080p",
                              "restype": "WEB-DL",
                              "seeders": 24,
                              "uploadvalue": 1.0,
                              "downloadvalue": 0.0
                            }
                          ]
                        }
                      }
                    }
                  }
                ]
              ]
            }
          }
        }
        """.utf8)
        return try JSONDecoder().decode(SearchResultsResponse.self, from: data)
    }

    func downloadSearchResult(id: String, searchID: String?, directory: String?, setting: String?) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }
}
#endif
