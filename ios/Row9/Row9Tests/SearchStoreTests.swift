import XCTest
@testable import Row9

@MainActor
final class SearchStoreTests: XCTestCase {
    func testRecentTermsBelongToOneServerAndUserAndOnlySaveCommittedKeywords() throws {
        let suite = "Row9.GlobalSearch." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func store(_ name: String, _ host: String) throws -> GlobalSearchStore {
            let client = NastoolAPIClient(baseURL: try XCTUnwrap(URL(string: "https://" + host)))
            return GlobalSearchStore(session: CompanionSession(api: client), username: name, defaults: defaults)
        }
        let search = try store("one", "a.example.com")
        search.text = "Inters"
        XCTAssertTrue(search.recent.isEmpty)
        for word in [" Interstellar ", "星际穿越", "interstellar", "  "] {
            search.text = word
            search.remember()
        }
        search.reset()
        XCTAssertEqual(search.recent, ["interstellar", "星际穿越"])
        XCTAssertTrue(try store("two", "a.example.com").recent.isEmpty)
        XCTAssertTrue(try store("one", "b.example.com").recent.isEmpty)
        search.removeRecent("星际穿越")
        XCTAssertEqual(try store("one", "a.example.com").recent, ["interstellar"])
        search.clearRecent()
        XCTAssertTrue(try store("one", "a.example.com").recent.isEmpty)
    }

    func testSearchResultsResponseDecodesApiActionWrappedResult() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "message": "",
          "data": {
            "total": 1,
            "result": {
              "Arrival": {
                "key": "101",
                "title": "Arrival",
                "year": "2016",
                "type": "Movie",
                "poster": "/poster.jpg",
                "overview": "A movie.",
                "exist": false
              }
            }
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchResultsResponse.self, from: data)

        XCTAssertEqual(response.total, 1)
        XCTAssertEqual(response.result["Arrival"]?.id, "101")
    }

    func testSearchResultsResponseKeepsTorrentSeasonAndQualityGroups() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "total": 2,
            "result": {
              "Arrival": {
                "key": "101",
                "title": "Arrival",
                "year": "2016",
                "type": "Movie",
                "poster": "/poster.jpg",
                "exist": false,
                "torrent_order": [
                  [
                    "MOV",
                    [
                      [
                        "webdl_1080p",
                        {
                        "group_info": {
                          "restype": "WEB-DL",
                          "respix": "1080p"
                        },
                        "group_total": 2,
                        "group_torrents": [
                          [
                            "unique-1",
                            {
                            "torrent_list": [
                              {
                                "id": "torrent-1",
                                "site": "PTSite",
                                "torrent_name": "Arrival.2016.1080p.WEB-DL.H265",
                                "size": "8 GB",
                                "respix": "1080p",
                                "restype": "WEB-DL",
                                "video_encode": "H.265",
                                "seeders": 24,
                                "downloadvalue": 0.0,
                                "uploadvalue": 1.0
                              }
                            ]
                            }
                          ],
                          [
                            "unique-2",
                            {
                            "torrent_list": [
                              {
                                "id": "torrent-2",
                                "site": "OtherPT",
                                "torrent_name": "Arrival.2016.1080p.WEB-DL.H264",
                                "size": "9 GB",
                                "respix": "1080p",
                                "restype": "WEB-DL",
                                "video_encode": "H.264",
                                "seeders": 12,
                                "downloadvalue": 1.0,
                                "uploadvalue": 2.0
                              }
                            ]
                            }
                          ]
                        ]
                        }
                      ]
                    ]
                  ]
                ]
              }
            }
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchResultsResponse.self, from: data)
        let result = try XCTUnwrap(response.result["Arrival"])

        XCTAssertEqual(result.torrents.map(\.id), ["torrent-1", "torrent-2"])
        XCTAssertEqual(result.torrentSections.count, 1)
        XCTAssertEqual(result.torrentSections.first?.seasonKey, "MOV")
        XCTAssertEqual(result.torrentSections.first?.groups.first?.groupKey, "webdl_1080p")
        XCTAssertEqual(result.torrentSections.first?.groups.first?.restype, "WEB-DL")
        XCTAssertEqual(result.torrentSections.first?.groups.first?.respix, "1080p")
        XCTAssertEqual(result.torrentSections.first?.groups.first?.total, 2)
        XCTAssertEqual(result.torrentSections.first?.groups.first?.torrents.map(\.id), ["torrent-1", "torrent-2"])
    }

    func testSearchResultsResponseKeepsServerOrderingForMediaGroupsAndTorrents() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "data": {
            "total": 3,
            "result": {},
            "result_order": [
              [
                "Zeta",
                {
                  "key": "zeta",
                  "title": "Zeta",
                  "year": "2024",
                  "type": "Movie",
                  "poster": "/zeta.jpg",
                  "exist": false,
                  "torrent_order": [
                    [
                      "MOV",
                      [
                        [
                          "webdl_1080p",
                          {
                            "group_info": {
                              "restype": "WEB-DL",
                              "respix": "1080p"
                            },
                            "group_total": 2,
                            "group_torrents": [
                              [
                                "zz-first",
                                {
                                  "torrent_list": [
                                    {
                                      "id": "torrent-first",
                                      "site": "PTSite",
                                      "torrent_name": "Zeta.First",
                                      "size": "8 GB"
                                    }
                                  ]
                                }
                              ],
                              [
                                "aa-second",
                                {
                                  "torrent_list": [
                                    {
                                      "id": "torrent-second",
                                      "site": "OtherPT",
                                      "torrent_name": "Zeta.Second",
                                      "size": "9 GB"
                                    }
                                  ]
                                }
                              ]
                            ]
                          }
                        ],
                        [
                          "bluray_2160p",
                          {
                            "group_info": {
                              "restype": "BluRay",
                              "respix": "2160p"
                            },
                            "group_total": 1,
                            "group_torrents": [
                              [
                                "only",
                                {
                                  "torrent_list": [
                                    {
                                      "id": "torrent-third",
                                      "site": "PTSite",
                                      "torrent_name": "Zeta.Third",
                                      "size": "20 GB"
                                    }
                                  ]
                                }
                              ]
                            ]
                          }
                        ]
                      ]
                    ]
                  ]
                }
              ],
              [
                "Alpha",
                {
                  "key": "alpha",
                  "title": "Alpha",
                  "year": "2024",
                  "type": "Movie",
                  "poster": "/alpha.jpg",
                  "exist": false,
                  "torrent_order": []
                }
              ]
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchResultsResponse.self, from: data)
        let result = try XCTUnwrap(response.orderedResults.first)

        XCTAssertEqual(response.orderedResults.map(\.title), ["Zeta", "Alpha"])
        XCTAssertEqual(result.torrentSections.first?.groups.map(\.groupKey), ["webdl_1080p", "bluray_2160p"])
        XCTAssertEqual(result.torrentSections.first?.groups.first?.torrents.map(\.id), ["torrent-first", "torrent-second"])
    }

    func testSearchTorrentGroupExpansionStateStartsCollapsedAndUsesSeasonQualifiedKeys() {
        let firstGroupID = SearchTorrentGroupExpansionState.groupID(seasonKey: "S01", groupKey: "webdl_1080p")
        let secondGroupID = SearchTorrentGroupExpansionState.groupID(seasonKey: "S02", groupKey: "webdl_1080p")

        var state = SearchTorrentGroupExpansionState()
        state.seedInitialGroupExpansionState(for: "arrival")

        XCTAssertNotEqual(firstGroupID, secondGroupID)
        XCTAssertFalse(state.isExpanded(firstGroupID))
        XCTAssertFalse(state.isExpanded(secondGroupID))

        state.toggle(firstGroupID)

        XCTAssertTrue(state.isExpanded(firstGroupID))
        XCTAssertFalse(state.isExpanded(secondGroupID))
    }

    func testSearchHistoryResponseDecodesApiActionWrappedResult() throws {
        let data = Data("""
        {
          "code": 0,
          "success": true,
          "message": "",
          "data": {
            "total": 1,
            "result": [
              {
                "search_id": "search-123",
                "title": "Arrival (2016)",
                "media_count": 1,
                "torrent_count": 12,
                "site_count": 2,
                "search_time": "2026-06-09 20:10:00",
                "latest_id": 99,
                "poster": "/arrival.jpg",
                "media_keys": [
                  {
                    "title": "Arrival",
                    "year": "2016",
                    "type": "MOV",
                    "tmdbid": "101"
                  }
                ]
              }
            ]
          }
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchHistoryResponse.self, from: data)

        XCTAssertEqual(response.total, 1)
        XCTAssertEqual(response.result.first?.id, "search-123")
        XCTAssertEqual(response.result.first?.title, "Arrival (2016)")
        XCTAssertEqual(response.result.first?.searchTime, "2026-06-09 20:10:00")
        XCTAssertEqual(response.result.first?.torrentCount, 12)
        XCTAssertEqual(response.result.first?.mediaIdentities.first?.tmdbID, "101")
        XCTAssertEqual(response.result.first?.mediaIdentities.first?.mediaType, "MOV")
    }

    func testSearchHistoryResponseDecodesNoResultStatus() throws {
        let data = Data("""
        {
          "code": 0,
          "total": 1,
          "result": [
            {
              "search_id": "search-empty",
              "title": "Missing (2026)",
              "media_count": 0,
              "torrent_count": 0,
              "site_count": 0,
              "has_results": false,
              "result_status": "no_result"
            }
          ]
        }
        """.utf8)

        let response = try JSONDecoder().decode(SearchHistoryResponse.self, from: data)

        XCTAssertEqual(response.result.first?.searchID, "search-empty")
        XCTAssertEqual(response.result.first?.hasResults, false)
    }

    func testLoadHistoryListsSearchHistory() async throws {
        let api = SearchAPISpy()
        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [
            SearchHistoryItem(
                searchID: "search-123",
                title: "Arrival (2016)",
                mediaCount: 1,
                torrentCount: 12,
                siteCount: 2,
                latestID: 99,
                posterPath: "/arrival.jpg"
            )
        ])
        let store = SearchStore(api: api)

        await store.loadHistory()

        XCTAssertEqual(api.fetchHistoryCallCount, 1)
        XCTAssertEqual(store.histories.map(\.searchID), ["search-123"])
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
    }

    func testLoadHistoryDoesNotEnterSearchLoadingStateWhileRefreshingExistingList() async throws {
        let api = SearchAPISpy()
        api.shouldSuspendHistoryFetch = true
        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [
            SearchHistoryItem(
                searchID: "search-123",
                title: "Arrival (2016)",
                mediaCount: 1,
                torrentCount: 12,
                siteCount: 2,
                latestID: 99,
                posterPath: "/arrival.jpg"
            )
        ])
        let store = SearchStore(api: api)

        let task = Task {
            await store.loadHistory()
        }
        await api.waitUntilHistoryFetchSuspended()

        XCTAssertFalse(store.isSearching)
        XCTAssertTrue(store.isLoadingHistory)

        api.resumeHistoryFetch()
        await task.value
        XCTAssertFalse(store.isLoadingHistory)
    }

    func testLoadHistoryMarksDownloadedHistoriesAndResults() async throws {
        let api = SearchAPISpy()
        let history = SearchHistoryItem(
            searchID: "search-123",
            title: "Arrival (2016)",
            mediaCount: 1,
            torrentCount: 12,
            siteCount: 2,
            latestID: 99,
            posterPath: "/arrival.jpg",
            mediaIdentities: [
                SearchMediaIdentity(title: "Arrival", year: "2016", mediaType: "MOV", tmdbID: "101")
            ]
        )
        let result = try makeSearchResult(id: "101", title: "Arrival")
        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [history])
        api.downloadHistory = DownloadHistoryResponse(code: 0, items: [
            CompletedDownloadTask(id: "101", title: "Arrival", mediaType: "MOV", year: "2016", tmdbID: "101")
        ])
        let store = SearchStore(api: api)

        await store.loadHistory()

        XCTAssertEqual(api.downloadHistoryPages, [1])
        XCTAssertTrue(store.isDownloaded(history))
        XCTAssertTrue(store.isDownloaded(result))
    }

    func testSubmitSearchLoadsMediaCandidatesBeforeResourceSearch() async throws {
        let api = SearchAPISpy()
        api.candidates = [
            MediaCandidate(
                id: "101",
                title: "Arrival",
                year: "2016",
                mediaType: "电影",
                vote: "7.6",
                posterPath: "https://image.tmdb.org/t/p/w500/poster.jpg",
                tmdbID: "101",
                overview: "A movie.",
                link: "https://www.themoviedb.org/movie/101"
            )
        ]
        let store = SearchStore(api: api)

        await store.submitSearch(keyword: "Arrival")

        XCTAssertEqual(api.mediaCandidateKeywords, ["Arrival"])
        XCTAssertEqual(api.searchedRequests.count, 0)
        XCTAssertEqual(store.candidates.map(\.title), ["Arrival"])
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
    }

    func testSubmitSearchMarksDownloadedMediaCandidates() async throws {
        let api = SearchAPISpy()
        let candidate = MediaCandidate(
            id: "157336",
            title: "Interstellar",
            year: "2014",
            mediaType: "电影",
            vote: "8.5",
            posterPath: "/interstellar.jpg",
            tmdbID: nil,
            overview: "A movie.",
            link: "https://www.themoviedb.org/movie/157336"
        )
        api.candidates = [candidate]
        api.downloadHistory = DownloadHistoryResponse(code: 0, items: [
            CompletedDownloadTask(id: "157336", title: "Interstellar", mediaType: "MOV", year: "2014", tmdbID: "157336")
        ])
        let store = SearchStore(api: api)

        await store.submitSearch(keyword: "星际穿越")

        XCTAssertEqual(api.mediaCandidateKeywords, ["星际穿越"])
        XCTAssertEqual(api.downloadHistoryPages, [1])
        XCTAssertTrue(store.isDownloaded(candidate))
    }

    func testSelectingMediaCandidateSubmitsSearchTaskWithTMDBIdentity() async throws {
        let api = SearchAPISpy()
        let result = try makeSearchResult(id: "101", title: "Arrival")
        api.results = SearchResultsResponse(code: 0, total: 1, result: ["Arrival": result])
        let searches = ResourceSearches()
        let store = SearchStore(api: api, resourceSearches: searches)
        let candidate = MediaCandidate(
            id: "101",
            title: "Arrival",
            year: "2016",
            mediaType: "电影",
            vote: "7.6",
            posterPath: "/poster.jpg",
            tmdbID: "101",
            overview: "A movie.",
            link: "https://www.themoviedb.org/movie/101"
        )

        await store.searchResources(for: candidate)

        XCTAssertEqual(store.submitted.map(\.searchID), ["search-123"])
        let reopened = SearchStore(api: api, resourceSearches: searches)
        XCTAssertEqual(reopened.submitted.first?.title, "Arrival")
        XCTAssertEqual(api.searchedRequests, [
            SearchAPISpy.SearchRequest(keyword: "Arrival", quickMode: false, tmdbID: "101", mediaType: "电影")
        ])
        XCTAssertEqual(api.fetchedSearchResultIDs, [])
        XCTAssertEqual(store.candidates, [])
        XCTAssertFalse(store.needsHistoryRefresh)
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
    }

    func testRepeatedSearchReplacesSavedRowUntilComplete() async throws {
        let api = SearchAPISpy()
        let history = SearchHistoryItem(searchID: "again", title: "Arrival", mediaCount: 1,
                                        torrentCount: 2, siteCount: 1, latestID: 9)
        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [history])
        let searches = ResourceSearches()
        let store = SearchStore(api: api, resourceSearches: searches)
        await store.loadHistory()
        await store.searchAgain(from: history)
        XCTAssertTrue(store.histories.isEmpty)
        XCTAssertEqual(store.submitted.map(\.searchID), ["again"])
        XCTAssertTrue(api.fetchedSearchResultIDs.isEmpty)
        searches.finish(try XCTUnwrap(store.submitted.first))
        XCTAssertTrue(store.submitted.isEmpty)
        XCTAssertEqual(store.histories, [history])
    }

    func testOpeningHistoryResultCardLoadsFirstResultWithoutShowingResultList() async throws {
        let api = SearchAPISpy()
        api.results = try makeSearchResultsResponseWithTitles(["Zeta", "Alpha"])
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-card",
            title: "Card Search",
            mediaCount: 2,
            torrentCount: 10,
            siteCount: 2,
            latestID: 99,
            posterPath: nil
        )

        let loadedResult = await store.openHistoryResultCard(history)
        let result = try XCTUnwrap(loadedResult)
        await store.download(result)

        XCTAssertEqual(api.fetchedSearchResultIDs, ["search-card"])
        XCTAssertEqual(result.title, "Zeta")
        XCTAssertEqual(api.downloadedRequests, [
            SearchAPISpy.DownloadRequest(id: "zeta", searchID: "search-card")
        ])
    }

    func testOpeningNoResultHistoryDoesNotFetchResourceResults() async throws {
        let api = SearchAPISpy()
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-empty",
            title: "Missing (2026)",
            mediaCount: 0,
            torrentCount: 0,
            siteCount: 0,
            hasResults: false
        )

        let result = await store.openHistoryResultCard(history)

        XCTAssertNil(result)
        XCTAssertEqual(api.fetchedSearchResultIDs, [])
    }

    func testDeletingHistoryCallsAPIAndRemovesLocalItem() async throws {
        let api = SearchAPISpy()
        let first = SearchHistoryItem(
            searchID: "search-1",
            title: "Arrival (2016)",
            mediaCount: 1,
            torrentCount: 12,
            siteCount: 2,
            latestID: 99,
            posterPath: "/arrival.jpg"
        )
        let second = SearchHistoryItem(
            searchID: "search-2",
            title: "Dune (2021)",
            mediaCount: 1,
            torrentCount: 8,
            siteCount: 1,
            latestID: 55,
            posterPath: "/dune.jpg"
        )
        api.histories = SearchHistoryResponse(code: 0, total: 2, result: [first, second])
        let store = SearchStore(api: api)

        await store.loadHistory()
        await store.deleteHistory(first)

        XCTAssertEqual(api.deletedSearchHistoryIDs, ["search-1"])
        XCTAssertEqual(store.histories.map(\.searchID), ["search-2"])
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
    }

    func testDeletingHistoryClearsTheActiveDownloadScope() async throws {
        let api = SearchAPISpy()
        api.results = try makeSearchResultsResponseWithTitles(["Arrival"])
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Arrival (2016)",
            mediaCount: 1,
            torrentCount: 12,
            siteCount: 2,
            latestID: 99,
            posterPath: "/arrival.jpg"
        )
        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [history])
        let store = SearchStore(api: api)

        await store.loadHistory()
        let opened = await store.openHistoryResultCard(history)
        XCTAssertEqual(opened?.title, "Arrival")
        XCTAssertEqual(store.activeSearchID, history.searchID)
        await store.deleteHistory(history)
        XCTAssertNil(store.activeSearchID)

        XCTAssertEqual(api.deletedSearchHistoryIDs, ["search-1"])
        XCTAssertEqual(store.histories, [])
    }

    func testSearchAgainFromHistorySubmitsAsyncKeywordAndReturnsToHistoryList() async throws {
        let api = SearchAPISpy()
        api.results = try makeSearchResultsResponseWithTitles(["Arrival"])
        let store = SearchStore(api: api)
        store.query = "manual query"
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Arrival (2016)",
            mediaCount: 1,
            torrentCount: 12,
            siteCount: 2,
            latestID: 99,
            posterPath: "/arrival.jpg"
        )

        _ = await store.openHistoryResultCard(history)
        await store.searchAgain(from: history)

        XCTAssertEqual(api.searchedRequests, [
            SearchAPISpy.SearchRequest(keyword: "Arrival (2016)", quickMode: true, tmdbID: nil, mediaType: nil, searchID: "search-1")
        ])
        XCTAssertTrue(store.needsHistoryRefresh)
        XCTAssertEqual(store.query, "manual query")
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.errorMessage)
    }

    func testSearchAgainFromHistoryPreservesSearchMetaIdentity() async throws {
        let api = SearchAPISpy()
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Obsession (2026)",
            mediaCount: 1,
            torrentCount: 61,
            siteCount: 4,
            latestID: 99,
            posterPath: "/obsession.jpg",
            searchMeta: SearchHistorySearchMeta(
                searchWord: "Obsession (2026)",
                unident: false,
                tmdbID: "12345",
                mediaType: "MOV"
            )
        )

        await store.searchAgain(from: history)

        XCTAssertEqual(api.searchedRequests, [
            SearchAPISpy.SearchRequest(keyword: "Obsession (2026)", quickMode: false, tmdbID: "12345", mediaType: "MOV", searchID: "search-1")
        ])
    }

    func testSearchAgainFromHistoryFallsBackToMediaIdentity() async throws {
        let api = SearchAPISpy()
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Obsession (2026)",
            mediaCount: 1,
            torrentCount: 61,
            siteCount: 4,
            latestID: 99,
            posterPath: "/obsession.jpg",
            mediaIdentities: [
                SearchMediaIdentity(title: "Obsession", year: "2026", mediaType: "电影", tmdbID: "12345")
            ]
        )

        await store.searchAgain(from: history)

        XCTAssertEqual(api.searchedRequests, [
            SearchAPISpy.SearchRequest(keyword: "Obsession (2026)", quickMode: false, tmdbID: "12345", mediaType: "电影", searchID: "search-1")
        ])
    }

    func testSearchAgainFromTypedYearHistoryAttemptsServerIdentification() async throws {
        let api = SearchAPISpy()
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Obsession (2026)",
            mediaCount: 1,
            torrentCount: 61,
            siteCount: 4,
            latestID: 99,
            posterPath: "/obsession.jpg",
            searchMeta: SearchHistorySearchMeta(
                searchWord: "Obsession (2026)",
                unident: true,
                tmdbID: nil,
                mediaType: "MOV"
            )
        )

        await store.searchAgain(from: history)

        XCTAssertEqual(api.searchedRequests, [
            SearchAPISpy.SearchRequest(keyword: "Obsession (2026)", quickMode: false, tmdbID: nil, mediaType: "MOV", searchID: "search-1")
        ])
    }

    func testLegacySearchOffersHistoryRefreshUntilTaskAppears() async throws {
        let api = SearchAPISpy()
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-1",
            title: "Arrival (2016)",
            mediaCount: 1,
            torrentCount: 12,
            siteCount: 2,
            latestID: 99,
            posterPath: "/arrival.jpg"
        )

        await store.searchAgain(from: history)
        XCTAssertTrue(store.needsHistoryRefresh)

        api.error = URLError(.notConnectedToInternet)
        await store.loadHistory()
        XCTAssertNotNil(store.errorMessage)
        XCTAssertTrue(store.needsHistoryRefresh)

        api.error = nil
        await store.loadHistory()
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.needsHistoryRefresh)

        api.histories = SearchHistoryResponse(code: 0, total: 1, result: [history])
        await store.loadHistory()

        XCTAssertFalse(store.needsHistoryRefresh)
    }

    func testDownloadSelectedResultCallsAPI() async throws {
        let api = SearchAPISpy()
        let result = try makeSearchResult(id: "202", title: "Dune")
        let store = SearchStore(api: api)
        let history = SearchHistoryItem(
            searchID: "search-456",
            title: "Dune (2021)",
            mediaCount: 1,
            torrentCount: 8,
            siteCount: 1,
            latestID: 55,
            posterPath: "/dune.jpg"
        )

        api.results = SearchResultsResponse(code: 0, total: 1, result: ["Dune": result])
        let opened = await store.openHistoryResultCard(history)
        await store.download(try XCTUnwrap(opened))

        XCTAssertEqual(api.downloadedRequests, [
            SearchAPISpy.DownloadRequest(id: "202", searchID: "search-456")
        ])
    }

    func testDownloadHTTP500WithoutSuccessfulCommandBodySurfacesError() async throws {
        let api = SearchAPISpy()
        api.downloadError = NastoolAPIError.httpStatus(500)
        let result = try makeSearchResult(id: "202", title: "Dune")
        let store = SearchStore(api: api)

        await store.download(result)

        XCTAssertEqual(api.downloadedRequests, [
            SearchAPISpy.DownloadRequest(id: "202", searchID: nil)
        ])
        XCTAssertEqual(store.errorMessage, "Server returned HTTP 500.")
        XCTAssertFalse(store.needsHistoryRefresh)
    }
}

private final class SearchAPISpy: SearchAPI, @unchecked Sendable {
    struct SearchRequest: Equatable {
        let keyword: String
        let quickMode: Bool
        let tmdbID: String?
        let mediaType: String?
        var searchID: String? = nil
    }

    struct DownloadRequest: Equatable {
        let id: String
        let searchID: String?
    }

    var mediaCandidateKeywords: [String] = []
    var searchedRequests: [SearchRequest] = []
    var fetchHistoryCallCount = 0
    var fetchedSearchResultIDs: [String?] = []
    var deletedSearchHistoryIDs: [String] = []
    var downloadedRequests: [DownloadRequest] = []
    var candidates: [MediaCandidate] = []
    var histories = SearchHistoryResponse(code: 0, total: 0, result: [])
    var results = SearchResultsResponse(code: 0, total: 0, result: [:])
    var downloadHistory = DownloadHistoryResponse(code: 0, items: [])
    var downloadHistoryPages: [Int] = []
    var error: Error?
    var downloadError: Error?
    var shouldSuspendHistoryFetch = false
    private var suspendedHistoryFetchContinuation: CheckedContinuation<SearchHistoryResponse, Error>?

    func fetchMediaCandidates(keyword: String, source: String?) async throws -> NastoolResultResponse<[MediaCandidate]> {
        if let error {
            throw error
        }
        mediaCandidateKeywords.append(keyword)
        return NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: candidates.count, result: candidates)
    }

    func fetchSearchHistory() async throws -> SearchHistoryResponse {
        if let error {
            throw error
        }
        fetchHistoryCallCount += 1
        if shouldSuspendHistoryFetch {
            return try await withCheckedThrowingContinuation { continuation in
                suspendedHistoryFetchContinuation = continuation
            }
        }
        return histories
    }

    func waitUntilHistoryFetchSuspended() async {
        while suspendedHistoryFetchContinuation == nil {
            await Task.yield()
        }
    }

    func resumeHistoryFetch() {
        shouldSuspendHistoryFetch = false
        suspendedHistoryFetchContinuation?.resume(returning: histories)
        suspendedHistoryFetchContinuation = nil
    }

    func fetchDownloadHistory(page: Int) async throws -> DownloadHistoryResponse {
        downloadHistoryPages.append(page)
        return downloadHistory
    }

    func searchKeyword(
        _ keyword: String,
        quickMode: Bool,
        tmdbID: String?,
        mediaType: String?,
        searchID: String?
    ) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        searchedRequests.append(
            SearchRequest(keyword: keyword, quickMode: quickMode, tmdbID: tmdbID, mediaType: mediaType, searchID: searchID)
        )
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil, searchID: searchID ?? "search-123")
    }

    func fetchSearchResults(searchID: String?) async throws -> SearchResultsResponse {
        if let error {
            throw error
        }
        fetchedSearchResultIDs.append(searchID)
        return results
    }

    func deleteSearchHistory(searchID: String) async throws -> NastoolCommandResponse {
        if let error {
            throw error
        }
        deletedSearchHistoryIDs.append(searchID)
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil, searchID: nil)
    }

    func downloadSearchResult(id: String, searchID: String?, directory: String?, setting: String?) async throws -> NastoolCommandResponse {
        downloadedRequests.append(DownloadRequest(id: id, searchID: searchID))
        if let downloadError {
            throw downloadError
        }
        return NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil, searchID: nil)
    }
}

private func makeSearchResult(id: String, title: String) throws -> SearchMediaResult {
    let data = Data("""
    {
      "key": "\(id)",
      "title": "\(title)",
      "year": "2024",
      "type": "Movie",
      "poster": "/poster.jpg",
      "overview": "A movie.",
      "exist": false
    }
    """.utf8)
    return try JSONDecoder().decode(SearchMediaResult.self, from: data)
}

private func makeSearchResultsResponseWithTitles(_ titles: [String]) throws -> SearchResultsResponse {
    let entries = titles.map { title in
        """
              [
                "\(title)",
                {
                "key": "\(title.lowercased())",
                "title": "\(title)",
                "year": "2024",
                "type": "Movie",
                "poster": "/poster.jpg",
                "exist": false,
                "torrent_order": []
                }
              ]
        """
    }.joined(separator: ",\n")
    let data = Data("""
    {
      "code": 0,
      "success": true,
      "data": {
        "total": \(titles.count),
        "result": {},
        "result_order": [
    \(entries)
        ]
      }
    }
    """.utf8)
    return try JSONDecoder().decode(SearchResultsResponse.self, from: data)
}
