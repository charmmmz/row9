import XCTest
@testable import Row9

final class NastoolModelDecodingTests: XCTestCase {
    func testLoginResponseDecodesTokenApiKeyAndUser() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "token": "jwt-token",
            "apikey": "api-key",
            "userinfo": {
              "userid": 7,
              "username": "admin",
              "userpris": ["admin", "search"]
            }
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(LoginResponse.self, from: data)

        XCTAssertEqual(response.code, 0)
        XCTAssertTrue(response.success)
        XCTAssertEqual(response.data.token, "jwt-token")
        XCTAssertEqual(response.data.apiKey, "api-key")
        XCTAssertEqual(response.data.user.username, "admin")
        XCTAssertEqual(response.data.user.permissions, ["admin", "search"])
    }

    func testDownloadTaskDecodesFlexibleStringAndNumericFields() throws {
        let data = Data("""
        {
          "id": 42,
          "name": "Raw Torrent Name",
          "title": "Identified Movie",
          "speed": "↓1.2MB/s ↑30KB/s 10m",
          "state": "Downloading",
          "progress": "41.5",
          "image": "/poster.jpg",
          "respix": "2160p",
          "restype": "WEB-DL",
          "effect": "HDR",
          "video_codec": "HEVC",
          "audio_codec": "Atmos TrueHD 7.1"
        }
        """.utf8)

        let task = try JSONDecoder().decode(DownloadTask.self, from: data)

        XCTAssertEqual(task.id, "42")
        XCTAssertEqual(task.displayTitle, "Identified Movie")
        XCTAssertEqual(task.speedText, "↓1.2MB/s ↑30KB/s 10m")
        XCTAssertEqual(task.progress, 41.5)
        XCTAssertEqual(task.liveActivityMediaInfoText, "2160p · WEB-DL · HDR · Atmos TrueHD 7.1")
        XCTAssertTrue(task.isDownloading)
    }

    func testDownloadTaskDecodesOptionalMediaIdentity() throws {
        let data = Data("""
        {
          "id": "hash",
          "name": "Raw Torrent",
          "title": "Movie Title",
          "tmdbid": 278,
          "type": "MOV",
          "year": 1994,
          "speed": "1 MB/s",
          "state": "Downloading",
          "progress": 42,
          "image": "/poster.jpg"
        }
        """.utf8)

        let task = try JSONDecoder().decode(DownloadTask.self, from: data)

        XCTAssertEqual(task.tmdbID, "278")
        XCTAssertEqual(task.mediaType, "MOV")
        XCTAssertEqual(task.year, "1994")
        XCTAssertEqual(task.mediaDetailItem?.tmdbID, "278")
        XCTAssertEqual(task.mediaDetailItem?.mediaType, "MOV")
        XCTAssertEqual(task.mediaDetailItem?.title, "Movie Title")
    }

    func testHomeImageResolverProxiesTMDBImagesThroughNAS() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://nas.example.com"))
        let posterURL = "https://image.tmdb.org/t/p/w500/bfXjFTytfFTdo9WeO7lYqzkHG7g.jpg"

        let resolvedURL = try XCTUnwrap(HomeImageURLResolver.resolvedURL(path: posterURL, baseURL: baseURL))
        let components = try XCTUnwrap(URLComponents(url: resolvedURL, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "nas.example.com")
        XCTAssertEqual(components.path, "/tmdb/image")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "url" })?.value, posterURL)
    }

    func testHomeImageResolverKeepsNonTMDBAbsoluteURLs() throws {
        let baseURL = try XCTUnwrap(URL(string: "https://nas.example.com"))
        let posterURL = "https://image.example.com/poster.jpg"

        let resolvedURL = HomeImageURLResolver.resolvedURL(path: posterURL, baseURL: baseURL)

        XCTAssertEqual(resolvedURL?.absoluteString, posterURL)
    }

    func testHomeImageResolverPreservesMediaServerQuery() throws {
        let baseURL = try XCTUnwrap(
            URL(string: "https://nas.example.com/nastool")
        )
        let imagePath =
            "/mediaserver/image?item_id=movie-1&image_type=Primary"

        let resolvedURL = try XCTUnwrap(
            HomeImageURLResolver.resolvedURL(
                path: imagePath,
                baseURL: baseURL
            )
        )

        XCTAssertEqual(
            resolvedURL.absoluteString,
            "https://nas.example.com/mediaserver/image?" +
                "item_id=movie-1&image_type=Primary"
        )
        XCTAssertFalse(resolvedURL.path.contains("%3F"))
    }

    func testDownloadingResponseDecodesApiActionWrappedResult() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "message": "",
          "data": {
            "result": [
              {
                "id": "torrent-hash",
                "name": "Raw Torrent",
                "title": "Identified Movie",
                "speed": "↓2MB/s ↑10KB/s 5m",
                "state": "Downloading",
                "progress": 64.2,
                "image": ""
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(NastoolResultResponse<[DownloadTask]>.self, from: data)

        XCTAssertEqual(response.result.map(\.id), ["torrent-hash"])
        XCTAssertEqual(response.result.first?.displayTitle, "Identified Movie")
    }

    func testDownloadSnapshotEventDecodesWebSocketPayload() throws {
        let data = Data("""
        {
          "type": "downloads.snapshot",
          "data": {
            "code": 0,
            "result": [
              {
                "id": "abc",
                "title": "Movie",
                "speed": "↓1MB/s",
                "state": "Downloading",
                "progress": 42
              }
            ]
          }
        }
        """.utf8)

        let event = try JSONDecoder().decode(DownloadSnapshotEvent.self, from: data)

        XCTAssertEqual(event.type, "downloads.snapshot")
        XCTAssertEqual(event.data.result.first?.id, "abc")
        XCTAssertEqual(event.data.result.first?.progress, 42)
    }

    func testDownloadHistoryResponseDecodesItemsPayload() throws {
        let data = Data("""
        {
          "code": 0,
          "Items": [
            {
              "id": 278,
              "orgid": 278,
              "tmdbid": 278,
              "title": "The Shawshank Redemption",
              "type": "MOV",
              "media_type": "电影",
              "year": "1994",
              "vote": "8.7",
              "image": "/poster.jpg",
              "overview": "Example.Movie.1994.1080p",
              "date": "2026-06-29 16:40:00",
              "site": "Example"
            }
          ]
        }
        """.utf8)

        let response = try JSONDecoder().decode(DownloadHistoryResponse.self, from: data)

        XCTAssertEqual(response.code, 0)
        XCTAssertEqual(response.items.first?.id, "278")
        XCTAssertEqual(response.items.first?.displayTitle, "The Shawshank Redemption")
        XCTAssertEqual(response.items.first?.mediaDetailItem?.tmdbID, "278")
        XCTAssertEqual(response.items.first?.mediaDetailItem?.posterPath, "/poster.jpg")
    }

    func testMediaCandidateResponseDecodesApiActionWrappedTMDBResults() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "message": "",
          "data": {
            "result": [
              {
                "id": 101,
                "title": "Arrival",
                "year": "2016",
                "type": "电影",
                "media_type": "电影",
                "vote": 7.6,
                "image": "https://image.tmdb.org/t/p/w500/poster.jpg",
                "tmdb_id": 101,
                "overview": "A linguist works with aliens.",
                "link": "https://www.themoviedb.org/movie/101"
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(NastoolResultResponse<[MediaCandidate]>.self, from: data)

        XCTAssertEqual(response.result.first?.id, "101")
        XCTAssertEqual(response.result.first?.tmdbID, "101")
        XCTAssertEqual(response.result.first?.posterPath, "https://image.tmdb.org/t/p/w500/poster.jpg")
    }

    func testSearchHistoryResponseDecodesSearchMetaIdentity() throws {
        let data = Data("""
        {
          "code": 0,
          "total": 1,
          "result": [
            {
              "search_id": "search-1",
              "title": "Obsession (2026)",
              "media_count": 1,
              "torrent_count": 61,
              "site_count": 4,
              "latest_id": 123,
              "poster": "/obsession.jpg",
              "search_meta": {
                "search_word": "Obsession (2026)",
                "unident": false,
                "tmdbid": 12345,
                "media_type": "MOV"
              },
              "media_keys": [
                {
                  "title": "Obsession",
                  "year": "2026",
                  "media_type": "MOV",
                  "tmdbid": "12345"
                }
              ]
            }
          ]
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchHistoryResponse.self, from: data)
        let history = try XCTUnwrap(response.result.first)

        XCTAssertEqual(history.searchMeta?.searchWord, "Obsession (2026)")
        XCTAssertEqual(history.searchMeta?.unident, false)
        XCTAssertEqual(history.searchMeta?.tmdbID, "12345")
        XCTAssertEqual(history.searchMeta?.mediaType, "MOV")
        XCTAssertEqual(history.mediaIdentities.first?.tmdbID, "12345")
    }

    func testHomeFeedResponseDecodesApiActionWrappedPosterItems() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "group": "popular",
            "filter": "streaming",
            "region": "CN",
            "page": 1,
            "has_more": true,
            "items": [
              {
                "id": 101,
                "tmdbid": 101,
                "title": "Arrival",
                "type": "MOV",
                "media_type": "电影",
                "year": "2016",
                "vote": 7.6,
                "ratings": [
                  {
                    "source": "tmdb",
                    "label": "TMDB",
                    "value": 7.6,
                    "max": 10,
                    "display": "7.6",
                    "url": "https://www.themoviedb.org/movie/101"
                  },
                  {
                    "source": "rotten_tomatoes",
                    "label": "RT",
                    "value": 86,
                    "max": 100,
                    "display": "86%"
                  }
                ],
                "image": "https://image.tmdb.org/t/p/w500/poster.jpg",
                "backdrop": "https://image.tmdb.org/t/p/w500/backdrop.jpg",
                "overview": "A movie.",
                "fav": true,
                "rssid": "rss-1"
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeFeedResponse.self, from: data)

        XCTAssertEqual(response.data.group, .popular)
        XCTAssertEqual(response.data.filter, .streaming)
        XCTAssertEqual(response.data.region, "CN")
        XCTAssertTrue(response.data.hasMore)
        XCTAssertEqual(response.data.items.first?.id, "101")
        XCTAssertEqual(response.data.items.first?.tmdbID, "101")
        XCTAssertEqual(response.data.items.first?.voteText, "7.6")
        XCTAssertEqual(response.data.items.first?.ratings.map(\.source), ["tmdb", "rotten_tomatoes"])
        XCTAssertEqual(response.data.items.first?.ratings.first?.displayText, "7.6")
        XCTAssertEqual(response.data.items.first?.ratings.first?.url?.absoluteString, "https://www.themoviedb.org/movie/101")
        XCTAssertEqual(response.data.items.first?.ratings.last?.displayText, "86%")
        XCTAssertTrue(response.data.items.first?.isFavorite == true)
    }

    func testHomeFeedResponseDecodesNastoolFavoriteFlagString() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "group": "trending",
            "filter": "today",
            "region": "",
            "page": 1,
            "has_more": true,
            "items": [
              {
                "id": 101,
                "tmdbid": 101,
                "title": "Arrival",
                "type": "MOV",
                "media_type": "电影",
                "year": "2016",
                "vote": 7.6,
                "image": "https://image.tmdb.org/t/p/w500/poster.jpg",
                "overview": "A movie.",
                "fav": "0",
                "rssid": ""
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeFeedResponse.self, from: data)

        XCTAssertFalse(response.data.items[0].isFavorite)
    }

    func testHomeFeedResponseTreatsEmptyRSSIDAsNotSubscribed() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "group": "trending",
            "filter": "today",
            "region": "",
            "page": 1,
            "has_more": true,
            "items": [
              {
                "id": 101,
                "tmdbid": 101,
                "title": "Arrival",
                "type": "MOV",
                "media_type": "电影",
                "year": "2016",
                "vote": 7.6,
                "image": "https://image.tmdb.org/t/p/w500/poster.jpg",
                "overview": "A movie.",
                "fav": "0",
                "rssid": ""
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeFeedResponse.self, from: data)

        XCTAssertNil(response.data.items[0].rssID)
    }

    func testHomeMediaDetailResponseDecodesRatingsAndFirstBackdrop() throws {
        let data = Data("""
        {
          "code": 0,
          "data": {
            "tmdbid": 278,
            "title": "The Shawshank Redemption",
            "year": 1994,
            "vote": 8.7,
            "image": "https://image.tmdb.org/t/p/w500/poster.jpg",
            "background": [
              "https://image.tmdb.org/t/p/original/backdrop-one.jpg",
              "https://image.tmdb.org/t/p/original/backdrop-two.jpg"
            ],
            "overview": "Hope is a good thing.",
            "fav": "0",
            "rssid": "",
            "ratings": [
              {
                "source": "tmdb",
                "label": "TMDB",
                "value": 8.7,
                "max": 10,
                "display": "8.7",
                "url": "https://www.themoviedb.org/movie/278"
              },
              {
                "source": "imdb",
                "label": "IMDb",
                "value": 9.3,
                "max": 10,
                "display": "9.3",
                "url": "https://www.imdb.com/title/tt0111161/"
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeMediaDetailResponse.self, from: data)

        XCTAssertEqual(response.data?.tmdbID, "278")
        XCTAssertEqual(response.data?.voteText, "8.7")
        XCTAssertEqual(response.data?.posterPath, "https://image.tmdb.org/t/p/w500/poster.jpg")
        XCTAssertEqual(response.data?.backdropPath, "https://image.tmdb.org/t/p/original/backdrop-one.jpg")
        XCTAssertEqual(response.data?.ratings.map(\.source), ["tmdb", "imdb"])
        XCTAssertEqual(response.data?.ratings.last?.url?.absoluteString, "https://www.imdb.com/title/tt0111161/")
        XCTAssertFalse(response.data?.isFavorite == true)
        XCTAssertNil(response.data?.rssID)
    }

    func testHomeMediaDetailDecodesRichWebFields() throws {
        let data = Data("""
        {
          "tmdbid": 278,
          "title": "The Shawshank Redemption",
          "year": 1994,
          "runtime": "2h 22m",
          "genres": ["Drama", "Crime"],
          "fact": {"状态": "Released", "原始语言": "English"},
          "crews": [{"导演": "Frank Darabont"}],
          "actors": [
            {"id": 1, "name": "Tim Robbins", "role": "Andy", "image": "/actor.jpg"}
          ],
          "link": "https://www.themoviedb.org/movie/278",
          "douban_link": "https://movie.douban.com/subject/1292052/"
        }
        """.utf8)

        let detail = try JSONDecoder().decode(HomeMediaDetail.self, from: data)

        XCTAssertEqual(detail.runtime, "2h 22m")
        XCTAssertEqual(detail.genres, ["Drama", "Crime"])
        XCTAssertEqual(detail.facts.map(\.title), ["状态", "原始语言"])
        XCTAssertEqual(detail.crews.first?.title, "导演")
        XCTAssertEqual(detail.crews.first?.name, "Frank Darabont")
        XCTAssertEqual(detail.actors.first?.name, "Tim Robbins")
        XCTAssertEqual(detail.actors.first?.role, "Andy")
        XCTAssertEqual(detail.actors.first?.imagePath, "/actor.jpg")
        XCTAssertEqual(detail.link?.absoluteString, "https://www.themoviedb.org/movie/278")
        XCTAssertEqual(detail.doubanLink?.absoluteString, "https://movie.douban.com/subject/1292052/")
    }

    func testHomeMediaDetailResponseDecodesExternalRatingPayload() throws {
        let data = Data("""
        {
          "code": 0,
          "data": {
            "tmdbid": 9509,
            "title": "Man on Fire",
            "year": "2004",
            "vote": 7.5,
            "background": ["https://image.tmdb.org/t/p/original/backdrop.jpg"],
            "ratings": [
              {"source": "tmdb", "label": "TMDB", "value": 7.5, "max": 10, "display": "7.5", "url": "https://www.themoviedb.org/movie/9509"},
              {"source": "rotten_tomatoes", "label": "RT", "value": 39, "max": 100, "display": "39%", "url": "https://www.rottentomatoes.com/m/man_on_fire"},
              {"source": "rotten_popcorn", "label": "Popcorn", "value": 89, "max": 100, "display": "89%", "url": "https://www.rottentomatoes.com/m/man_on_fire"},
              {"source": "imdb", "label": "IMDb", "value": 7.7, "max": 10, "display": "7.7", "url": "https://www.imdb.com/title/tt0328107/"},
              {"source": "metacritic", "label": "MC", "value": 47, "max": 100, "display": "47%", "url": "https://www.metacritic.com/movie/man-on-fire"},
              {"source": "metacritic_user", "label": "MC User", "value": 7.6, "max": 10, "display": "7.6"},
              {"source": "letterboxd", "label": "Letterboxd", "value": 3.6, "max": 5, "display": "3.6", "url": "https://letterboxd.com/film/man-on-fire/"},
              {"source": "rogerebert", "label": "Ebert", "value": 2, "max": 4, "display": "2", "url": "https://www.rogerebert.com/reviews/man-on-fire-2004"},
              {"source": "mdblist", "label": "MDB", "value": 64, "max": 100, "display": "64%"}
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeMediaDetailResponse.self, from: data)

        XCTAssertEqual(response.data?.ratings.map(\.source), [
            "tmdb",
            "rotten_tomatoes",
            "rotten_popcorn",
            "imdb",
            "metacritic",
            "metacritic_user",
            "letterboxd",
            "rogerebert",
            "mdblist"
        ])
        XCTAssertEqual(response.data?.ratings.first?.url?.absoluteString, "https://www.themoviedb.org/movie/9509")
        XCTAssertEqual(response.data?.ratings.last?.displayText, "64%")
    }

    func testHomeMediaDetailResponseDecodesNestedAPIActionPayload() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "message": "",
          "data": {
            "data": {
              "tmdbid": 1538,
              "title": "Collateral",
              "year": "2004",
              "vote": 7.2,
              "ratings": [
                {"source": "tmdb", "label": "TMDB", "value": 7.2, "max": 10, "display": "7.2", "url": "https://www.themoviedb.org/movie/1538"},
                {"source": "rotten_tomatoes", "label": "RT", "value": 86, "max": 100, "display": "86%", "url": "https://www.rottentomatoes.com/m/collateral"},
                {"source": "imdb", "label": "IMDb", "value": 7.5, "max": 10, "display": "7.5", "url": "https://www.imdb.com/title/tt0369339/"}
              ]
            }
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(HomeMediaDetailResponse.self, from: data)

        XCTAssertEqual(response.data?.tmdbID, "1538")
        XCTAssertEqual(response.data?.title, "Collateral")
        XCTAssertEqual(response.data?.ratings.map(\.source), ["tmdb", "rotten_tomatoes", "imdb"])
        XCTAssertEqual(response.data?.ratings[1].displayText, "86%")
    }

    func testSearchMediaResultDecodesNestedTorrentGroups() throws {
        let data = Data("""
        {
          "key": "media-key",
          "title": "Arrival",
          "year": "2016",
          "type": "电影",
          "poster": "https://image.tmdb.org/t/p/w500/poster.jpg",
          "overview": "A movie.",
          "exist": false,
          "torrent_dict": [
            [
              "MOV",
              {
                "webdl_1080p": {
                  "group_info": {
                    "respix": "1080p",
                    "restype": "WEB-DL"
                  },
                  "group_total": 1,
                  "group_torrents": {
                    "unique": {
                      "unique_info": {
                        "size": "12 GB"
                      },
                      "torrent_list": [
                        {
                          "id": 301,
                          "site": "PTSite",
                          "torrent_name": "Arrival.2016.1080p.WEB-DL",
                          "description": "WEB-DL / 1080p",
                          "pageurl": "https://pt.example.com/t/301",
                          "size": "12 GB",
                          "respix": "1080p",
                          "restype": "WEB-DL",
                          "seeders": 42,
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
        """.utf8)

        let result = try JSONDecoder().decode(SearchMediaResult.self, from: data)

        XCTAssertEqual(result.posterPath, "https://image.tmdb.org/t/p/w500/poster.jpg")
        XCTAssertEqual(result.torrents.map(\.id), ["301"])
        XCTAssertEqual(result.torrents.first?.torrentName, "Arrival.2016.1080p.WEB-DL")
        XCTAssertEqual(result.torrents.first?.downloadValue, 0)
    }
}
