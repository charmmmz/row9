import Foundation
import SwiftUI
import Testing

@testable import Row9

struct CompanionTests {
    @Test func doubanSearchKeepsSignedPosterAndTwoDistinctRatingLinks() throws {
        let film = try JSONDecoder().decode(CompanionFilm.self, from: Data("""
        {"key":"MOV:DB:26184352","tmdbid":"DB:26184352","type":"MOV","title":"生为蓝调",
         "image":"https://qnmob3-sign.doubanio.com/view/photo/large/public/p2313912703.jpg?sa_ct=1&sa_cv=a+b%2Fz",
         "rating":{"label":"豆瓣","display":"7.6"}}
        """.utf8))
        let base = try #require(URL(string: "https://row9.example"))
        let url = try #require(HomeImageURLResolver.resolvedURL(path: film.image, baseURL: base))
        #expect(url.path == "/douban/image")
        #expect(!url.absoluteString.contains("+"))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == film.image)
        #expect(film.mediaID == nil && film.catalogID == "DB:26184352")
        let data = try JSONDecoder().decode(FilmCatalog.self, from: Data("""
        {"image":"large","vote":7.6,"imdb_id":"tt2133196","tmdb_rating":{"source":"tmdb","label":"TMDB",
         "display":"6.5","url":"https://www.themoviedb.org/movie/327528"}}
        """.utf8))
        let posters = film.detailPosters(library: nil, online: data.image)
        #expect(posters.main == "large" && posters.fallback == film.image)
        #expect(film.detailPosters(library: "local", online: data.image).main == "local")
        let tmdb = try #require(data.tmdbRating)
        let scores = FilmDetailScores(film: film, home: nil, vote: data.vote, douban: nil, external: [tmdb])
        #expect(scores.primary.map(\.displayText) == ["7.6", "6.5"])
        #expect(scores.primary.compactMap { $0.url?.lastPathComponent } == ["26184352", "327528"])
    }

    @Test func personalDoubanUsesOnlyTheSelectedScopeAndRefreshesOnOpen() throws {
        let json = Data("""
            {"version":2,"account":"demo","wishes":true,"ratings":false,"more":true,
             "items":[{"id":"1296794","title":"The Thing","date":"2027-01-01","image":""}]}
            """.utf8)
        let shelf = try JSONDecoder().decode(PersonalDoubanLibrary.self, from: json)
        #expect(shelf.items.first?.id == "1296794")
        let body = shelf.settings(connection: "demo", ratings: true)
        #expect(Set(body.keys) == ["action", "connection", "version", "wishes", "ratings"])
        #expect(body["wishes"] as? Bool == true)
        #expect(body["ratings"] as? Bool == true)
        let ticket = try JSONDecoder().decode(MovieTicket.self, from: Data("""
            {"version":1,"stars":4,"note":"","pullEnabled":true,"checkedAt":100000,"personalStars":4,"imported":true}
            """.utf8))
        #expect(ticket.personalStars == 4 && ticket.imported == true)
        #expect(!ticket.needsRatingRead(now: 121599))
        #expect(ticket.needsRatingRead(now: 121600))
    }

    @Test func personalTicketNeverSendsNotesOrImplicitRatings() throws {
        let ticket = try JSONDecoder().decode(MovieTicket.self, from: Data("""
            {"stars":4,"version":2,"note":"私密短评","previousStars":3,"number":2}
            """.utf8))
        #expect(ticket.doubanRating(confirmed: false, connection: "demo") == nil)
        #expect(ticket.doubanRating(confirmed: true, connection: nil) == nil)
        let body = try #require(ticket.doubanRating(confirmed: true, connection: "demo"))
        #expect(Set(body.keys) == ["stars", "version", "connection"])
        #expect(body["stars"] as? Int == 4)
        #expect(body["version"] as? Int == 2)
        #expect(ticket.previousStars == 3)
        let cleared = try JSONDecoder().decode(MovieTicket.self, from: Data(#"{"stars":0,"version":3,"note":"保留短评"}"#.utf8))
        #expect(cleared.doubanRating(confirmed: true, connection: "demo") == nil)
    }

    @MainActor
    @Test(arguments: [320, 390, 600] as [CGFloat])
    func watchedTicketKeepsItsShapeWithoutArtwork(width: CGFloat) throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://example.invalid")))
        let row = try JSONDecoder().decode(InboxItem.self, from: Data("""
            {"id":25,"state":"watched","revision":42,"unread":true,"title":"The Thing","year":"1982",
             "ticket":{"stars":5,"version":1,"note":"私密短评","number":2,"previous":1234000},
             "type":"MOV","events":[{"kind":"watched","time":1234567,"detail":"Jellyfin"}]}
            """.utf8))
        #expect(row.ticket?.number == 2)
        let session = CompanionSession(api: api)
        for expanded in [false, true] {
            let ticket = MovieTicketFace(session: session, item: row, expanded: expanded)
            let size = UIHostingController(rootView: ticket).sizeThatFits(in: CGSize(width: width, height: 900))
            #expect(abs(size.width - width) < 1)
            #expect(abs(size.height - width / (expanded ? 1.13 : 2.04)) < 1)
        }
    }

    @Test func watchedMovieUsesLocalFilmAndDetailRatings() throws {
        let row = try JSONDecoder().decode(InboxItem.self, from: Data("""
            {"id":22,"state":"watched","revision":44,"unread":true,"title":"Forrest Gump",
             "media_server":"jellyfin","item_id":"movie-1","year":"1994","runtime_minutes":142,
             "type":"MOV","tmdbid":"13","events":[{"kind":"watched","time":1234567,"detail":"Jellyfin"}]}
            """.utf8))
        #expect(row.statusTitle == "已看完")
        #expect(row.ticket == nil)
        #expect(row.subtitle == "1994 · 142 分钟")
        #expect(row.watchLink == nil && row.action == nil && row.listFormats == nil)
        #expect(RecentFilter.watched.title == row.statusTitle)
        let film = try #require(CompanionFilm(task: row))
        #expect(film.item_id == "movie-1" && film.catalogID == "13" && film.local == true)
        let ratings = try JSONDecoder().decode([HomeMediaRating].self, from: Data("""
            [{"source":"douban","display":"9.5","url":"https://movie.douban.com/subject/1292720/"},
             {"source":"imdb","display":"—","url":"https://www.imdb.com/title/tt0109830/"},
             {"source":"tmdb","display":"8.5","url":"https://www.themoviedb.org/movie/13"},
             {"source":"library","display":"8.9"}]
            """.utf8))
        let badges = HomeDetailRating.linkedBadges(ratings)
        try #require(badges.map(\.source) == ["douban", "imdb", "tmdb"])
        #expect(badges.compactMap { RatingDestination($0)?.webURL } == ratings.compactMap(\.url))
        #expect(badges[1].displayText == "—")
        #expect(RatingDestination(badges[0])?.appURL?.path == "/doubanapp/dispatch/movie/1292720")
    }

    @Test func activityMotionFollowsReducedMotion() {
        let regular = CinemaMotion(reduced: false)
        #expect(regular.press != nil)
        #expect(regular.change != nil)
        #expect(regular.progress != nil)
        let reduced = CinemaMotion(reduced: true)
        #expect(reduced.press == nil)
        #expect(reduced.change == nil)
        #expect(reduced.progress == nil)
        #expect(reduced.digits(51) == .identity)
        #expect(reduced.text == .identity)
    }

    @Test @MainActor func statusTextKeepsContrastOnPaperAndSelectedRows() throws {
        func luminance(_ color: Color, traits: UITraitCollection) throws -> CGFloat {
            let resolved = UIColor(color).resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
            try #require(resolved.getRed(&r, green: &g, blue: &b, alpha: &alpha))
            #expect(alpha == 1)
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection {
                    $0.userInterfaceStyle = style
                    $0.accessibilityContrast = contrast
                }
                for background in [Cinema.paper, Cinema.wash] {
                    let back = try luminance(background, traits: traits)
                    for foreground in [Cinema.quiet, Cinema.failure, Cinema.accent] {
                        let text = try luminance(foreground, traits: traits)
                        let ratio = (max(back, text) + 0.05) / (min(back, text) + 0.05)
                        #expect(ratio >= (contrast == .high ? 7 : 4.5))
                    }
                }
            }
        }
    }

    @Test @MainActor func titleArtworkMakesOnlyOneDecisionPerOpening() {
        let start = ContinuousClock.now
        let image = UIImage()
        var quick = FilmLogoChoice(key: "movie", cached: nil, now: start)
        #expect(!quick.ready)
        quick.finish(image, now: start + .milliseconds(799))
        quick.finish(nil, now: start + .milliseconds(800))
        #expect(quick.ready && quick.image === image)

        var late = FilmLogoChoice(key: "movie", cached: nil, now: start)
        late.finish(image, now: start + .milliseconds(800))
        #expect(late.ready && late.image == nil)
        var missing = FilmLogoChoice(key: "movie", cached: nil, now: start)
        missing.finish(nil, now: start)
        missing.finish(image, now: start + .milliseconds(20))
        #expect(missing.ready && missing.image == nil)

        var cached = FilmLogoChoice(key: "movie", cached: image, now: start)
        #expect(cached.ready && cached.image === image)
        cached.finish(UIImage(), now: start + .milliseconds(100))
        #expect(cached.image === image)
    }

    @Test func titleLogosPreferTheSelectedCopyAndRecoverFromMissingArt() throws {
        let base = try #require(URL(string: "https://example.invalid"))
        let decoder = JSONDecoder()
        let online = try decoder.decode(FilmCatalog.self, from: Data(
            #"{"title":"Online","logo":"/tmdb/logo?kind=TV&id=7&original=en&lang=zh"}"#.utf8))
        let local = try decoder.decode(FilmCatalog.self, from: Data(
            #"{"logo":"/mediaserver/image?item_id=series&image_type=Logo&tag=V1"}"#.utf8))
        let old = try decoder.decode(FilmCatalog.self, from: Data(#"{"title":"Old"}"#.utf8))
        #expect(online.supplementingLibrary(local).logo == local.logo)
        #expect(online.supplementingLibrary(old).logo == online.logo)
        let primary = try #require(FilmCatalog.titleLogo(local: local.logo, online: online.logo,
                                                        baseURL: base, failed: []))
        #expect(primary.absoluteString == base.absoluteString + (local.logo ?? ""))
        let backup = try #require(FilmCatalog.titleLogo(local: local.logo, online: online.logo,
                                                       baseURL: base, failed: [primary]))
        #expect(backup.absoluteString == base.absoluteString + (online.logo ?? ""))
        #expect(FilmCatalog.titleLogo(local: local.logo, online: online.logo, baseURL: base,
                                      failed: [primary, backup]) == nil)
        #expect(FilmCatalog.titleLogo(local: old.logo, online: "https://other.invalid/logo.png",
                                      baseURL: base, failed: []) == nil)
    }

    @Test func jellyfinFillsCatalogByFieldAndKeepsOnlyConfirmedPeople() throws {
        let decoder = JSONDecoder()
        let online = try decoder.decode(FilmCatalog.self, from: Data("""
            {"title":"Online","year":2001,"overview":"External","genres":["Drama"],"runtime_minutes":105,
             "directors":["Jane"],"cast":["Jackie Chan","Guest"],"vote":8.6,"related":[{"key":"MOV:2","title":"Other","type":"MOV"}],
             "people":[{"role":"creator","id":"2","name":"Jane"},
                       {"role":"actor","id":"3","name":"Jackie Chan","image":"portrait","character":"Character"},
                       {"role":"actor","id":"4","name":"Guest","image":"guest"}]}
            """.utf8))
        let holdings = try decoder.decode(FilmHoldings.self, from: Data("""
            {"local":true,"complete":true,"versions":[],"episodes":{},
             "metadata":{"etag":"j1","title":"自定片名","overview":"馆藏简介","year":"2002","cast":["成龙","Guest","新演员"],
             "people":[{"role":"actor","name":"成龙","id":"3","character":"自定角色"},
                       {"role":"actor","name":"Guest","id":"name:Guest"},
                       {"role":"actor","name":"新演员","id":"name:新演员"}]}}
            """.utf8))
        let merged = online.supplementingLibrary(try #require(holdings.metadata))
        #expect(merged.title == "自定片名")
        #expect(merged.year == "2002")
        #expect(merged.overview == "馆藏简介")
        #expect(merged.etag == "j1")
        #expect(merged.runtime_minutes == 105)
        #expect(merged.genres == ["Drama"])
        #expect(merged.people?.map(\.name) == ["Jane", "成龙", "Guest", "新演员"])
        #expect(merged.people?.map(\.personID) == [2, 3, 4, nil])
        #expect(merged.people?[1].image == "portrait")
        #expect(merged.people?[1].character == "自定角色")
        #expect(merged.related?.first?.title == "Other")
        #expect(online.overview == "External")
        let old = try decoder.decode(FilmHoldings.self, from: Data(
            #"{"local":true,"complete":true,"versions":[],"episodes":{}}"#.utf8))
        #expect(old.metadata == nil)
    }

    @Test func fileTabRequiresAStoredVersionInTheSelectedSeasonOrAnIncompleteLookup() throws {
        func holdings(_ fields: String) throws -> FilmHoldings {
            try JSONDecoder().decode(FilmHoldings.self, from: Data(fields.utf8))
        }
        let missing = try holdings(#"{"local":false,"complete":true,"versions":[],"episodes":{}}"#)
        let empty = try holdings(#"{"local":true,"complete":true,"versions":[],"episodes":{"1":[]}}"#)
        let movie = try holdings(#"{"local":true,"complete":true,"versions":[{"file":"A.mkv"}],"episodes":{}}"#)
        let series = try holdings(#"{"local":true,"complete":true,"versions":[],"episodes":{"1":[],"2":[{}]}}"#)
        let partial = try holdings(#"{"local":true,"complete":false,"versions":[],"episodes":{}}"#)
        #expect(!missing.offersFiles(tv: false))
        #expect(!empty.offersFiles(tv: false))
        #expect(!empty.offersFiles(tv: true))
        #expect(movie.offersFiles(tv: false))
        #expect(!movie.offersFiles(tv: true))
        #expect(series.storedEpisodes == [2])
        #expect(empty.label(tv: true, season: 1, total: 2) == "S01 · 1/2")
        #expect(series.offersFiles(tv: true))
        #expect(partial.offersFiles(tv: false))
    }

    @Test @MainActor func taskTabCanStartWithJustASubscriptionOrAnOrigin() throws {
        let store = FilmTaskStore()
        let scope = FilmTaskStore.Scope(key: "TV:42", permissions: ["订阅管理"], activityTools: true)
        let subscription = try JSONDecoder().decode(FilmSubscription.self, from: Data(
            #"{"id":17,"season":"S02","state":"P","resolution":"4k","upgrade":true}"#.utf8))
        #expect(subscription.number == 2)
        #expect(subscription.summary == "订阅已暂停 · 4K · 洗版")
        #expect(!store.offersTasks(in: scope, subscribed: false, fromTask: false, selected: false))
        #expect(store.offersTasks(in: scope, subscribed: true, fromTask: false, selected: false))
        #expect(store.offersTasks(in: scope, subscribed: false, fromTask: true, selected: false))
        #expect(!store.offersTasks(in: nil, subscribed: false, fromTask: true, selected: true))
        #expect(!scope.canReadQueue)
    }

    @Test @MainActor func detailEntryHonorsItsSourceAndAvoidsOpeningTheOriginTask() throws {
        let decoder = JSONDecoder()
        let show = try decoder.decode(CompanionFilm.self, from: Data(
            #"{"key":"TV:42","title":"Show","type":"TV","season":2,"spec_episode":4}"#.utf8))
        let movie = try decoder.decode(CompanionFilm.self, from: Data(
            #"{"key":"MOV:42","title":"Film","type":"MOV"}"#.utf8))
        #expect(FilmSummary.Section.calendar(show) == .episodes)
        #expect(FilmSummary.Section.calendar(movie) == .overview)
        #expect(FilmSummary.Section.download(origin: nil) == .activity)
        #expect(FilmSummary.Section.download(origin: 8) == .overview)
        let guide = FilmEpisodes(season: show.seasonNumber, total: nil, lastAired: nil,
                                 canCheckLibrary: false, holdings: nil, subscription: nil, transfers: [],
                                 requested: show.spec_episode)
        #expect(guide.rows.map(\.id) == [4])
        #expect(guide.picked(4, onlyMissing: true)?.status == "待核对")
    }

    @Test func episodeGapsRequireConfirmedBroadcastAndCompleteInventory() throws {
        let decoder = JSONDecoder()
        let full = try decoder.decode(FilmHoldings.self, from: Data(
            #"{"local":true,"complete":true,"versions":[],"episodes":{"1":[{"file":"A.mkv"}],"2":[]}}"#.utf8))
        let partial = try decoder.decode(FilmHoldings.self, from: Data(
            #"{"local":true,"complete":false,"versions":[],"episodes":{}}"#.utf8))
        let catalog = try decoder.decode(FilmCatalog.self, from: Data(
            #"{"last_aired":{"season":2,"episode":4},"seasons":[{"number":2,"total":6}]}"#.utf8))
        let sub = try decoder.decode(FilmSubscription.self, from: Data(
            #"{"id":9,"season":"S02","total":6,"missing":[1,4,6]}"#.utf8))
        func guide(_ stock: FilmHoldings?, _ aired: FilmCatalog.Aired?, season: Int = 2, access: Bool = true) -> FilmEpisodes {
            FilmEpisodes(season: season, total: catalog.seasons?.first?.total, lastAired: aired,
                         canCheckLibrary: access, holdings: stock, subscription: sub, transfers: [], requested: nil)
        }
        let season = guide(full, catalog.lastAired)
        #expect(season.gaps.map(\.id) == [3, 4])
        #expect(season.picked(1, onlyMissing: false)?.file?.file == "A.mkv")
        #expect(season.picked(1, onlyMissing: true)?.id == 3)
        #expect(season.picked(6, onlyMissing: false)?.status == "待核对")
        #expect(guide(nil, catalog.lastAired).gaps.isEmpty)
        #expect(guide(partial, catalog.lastAired).gaps.isEmpty)
        #expect(guide(full, nil).gaps.isEmpty)
        #expect(guide(full, catalog.lastAired, season: 1).gaps.map(\.id) == [3, 4, 5, 6])
        #expect(guide(full, catalog.lastAired, season: 3).gaps.isEmpty)
        let restricted = guide(full, catalog.lastAired, access: false)
        #expect(restricted.gaps.map(\.id) == [1, 4])
        #expect(restricted.rows.first?.file == nil)
        #expect(guide(nil, nil, access: false).gaps.map(\.id) == [1, 4, 6])
        #expect(guide(nil, nil, season: 1, access: false).gaps.isEmpty)
    }

    @Test func episodeTasksMatchOnlyExplicitSeasonsAndRanges() throws {
        let jobs = try JSONDecoder().decode([QueueTransfer].self, from: Data("""
            [{"id":"pack","episode":"S02E02-E04","state":"Downloading","progress":35},
             {"id":"single","name":"Show.S02.EP07-1080p"},
             {"id":"other","episode":"S01E02","name":"Show.S02E02"},
             {"id":"ambiguous","name":"Show.EP01.1080p"},
             {"id":"invalid","name":"Show.S02E06-E03"}]
            """.utf8))
        let guide = FilmEpisodes(season: 2, total: 6, lastAired: nil, canCheckLibrary: false,
                                 holdings: nil, subscription: nil, transfers: jobs, requested: nil)
        #expect(guide.rows.compactMap { $0.transfer?.id } == ["pack", "pack", "pack", "single"])
        #expect(guide.picked(nil, onlyMissing: false)?.id == 2)
        #expect(guide.picked(3, onlyMissing: false)?.status.contains("35%") == true)
        #expect(guide.picked(7, onlyMissing: false)?.transfer?.id == "single")
        #expect(jobs[1].episodeTarget?.episodes == 7...7)
        #expect(jobs[2].episodeTarget?.season == 1)
        #expect(jobs[3].episodeTarget == nil)
        #expect(jobs[4].episodeTarget == nil)
    }

    @Test func filmHistoryKeepsReadyTasksAndDoesNotMakeHistoryActionable() throws {
        let decoder = JSONDecoder()
        let response = try decoder.decode(InboxPage.self, from: Data("""
            {"items":[{"id":9,"title":"Film","state":"ready","revision":12,"unread":false,
              "events":[{"kind":"ready","time":90}]}],"more":true,"unread":0,"issues":0,"revision":12,
             "history":[{"kind":"indexed","time":80,"detail":"Jellyfin"},
                        {"kind":"sorted","time":70,"detail":"电影.mkv"},{"kind":"submitted","time":20}]}
            """.utf8))
        let older = try decoder.decode(InboxPage.self, from: Data("""
            {"items":[{"id":9,"title":"Film","state":"ready","revision":11,"unread":false,"events":[]},
                      {"id":3,"title":"Film","state":"ready","revision":7,"unread":false,"events":[]}],
             "more":false,"unread":0,"issues":0,"revision":12}
            """.utf8))
        var records = FilmTaskPages()
        records.receive(response, first: true)
        #expect(records.tasks.map(\.statusTitle) == ["已入库"])
        #expect(records.before == 12)
        records.receive(older, first: false)
        #expect(records.tasks.map(\.id) == [9, 3])
        #expect(records.tasks.first?.revision == 12)
        #expect(records.history.map(\.title) == ["已入库", "整理完成", "已提交下载"])
        #expect(records.before == nil)
        records.receive(older, first: true)
        #expect(records.history.isEmpty)
    }

    @Test func handlingMissingDownloadsRequiresServerSupportAndKeepsHistory() throws {
        func task(_ state: String, _ flag: String) throws -> InboxItem {
            try JSONDecoder().decode(InboxItem.self, from: Data("""
                {"id":8,"title":"Hacks","state":"\(state)","revision":7,"unread":false,\(flag)
                 "events":[{"kind":"\(state)","time":9},{"kind":"queued","time":7}]}
                """.utf8))
        }
        let supported = #""canHandleMissing":true,"#
        let missing = try task("missing", supported)
        #expect(missing.action?.code == "handle-missing")
        #expect(missing.action?.name == "标记为已处理")
        #expect(missing.action?.permission == "下载管理")
        #expect(try task("missing", "").action == nil)
        #expect(try task("missing", #""canHandleMissing":false,"#).action == nil)
        let handled = try task("handled", supported)
        #expect(handled.action == nil)
        #expect(handled.statusTitle == "已处理")
        #expect(handled.timeline.map(\.title) == ["已处理", "排队中"])
    }

    @Test func watchableActivityRequiresConfirmationAndKeepsTheOriginalMilestones() throws {
        let decoder = JSONDecoder()
        let row = try decoder.decode(InboxItem.self, from: Data("""
            {"id":8,"title":"Film","state":"ready","revision":7,"unread":true,"watchable":true,
             "watchUrl":"https://video.example/web/index.html#/details?id=film",
             "events":[{"kind":"ready","time":9,"watchable":true},{"kind":"complete","time":8},
                       {"kind":"indexed","time":6},{"kind":"sorted","time":4}]}
            """.utf8))
        #expect(row.statusTitle == "可以观看")
        #expect(row.watchLink?.host == "video.example")
        #expect(row.timeline.map(\.title) == ["可以观看", "下载完成", "已入库", "整理完成"])
        #expect(RecentFilter.watchable.rawValue == "watchable")
        #expect(RecentFilter.watchable.title == "可观看")
        for (state, delivery, title) in [("complete", "save", "下载完成"), ("complete", "link", "正在入库"),
                                         ("sorted", "link", "正在入库"), ("ready", "link", "已入库")] {
            let other = try decoder.decode(InboxItem.self, from: Data("""
                {"id":9,"title":"Film","revision":2,"state":"\(state)","delivery":"\(delivery)",
                 "unread":false,"events":[],"watchUrl":"https://video.example/"}
                """.utf8))
            #expect(other.statusTitle == title)
            #expect(other.watchLink == nil)
            if state == "complete" { #expect(other.action == nil) }
        }
    }

    @Test func activityQueueMatchesLocalizedFilmWithoutMixingSeriesOrLosingLiteralMatches() throws {
        let decoder = JSONDecoder()
        let page = try decoder.decode(InboxPage.self, from: Data("""
            {"items":[],"revision":2,"issues":0,"unread":0,"more":false,
             "queueKeys":["MOV:671"],"partial":false,"fallback":false}
            """.utf8))
        let keys = try #require(page.queueKeys)
        let jobs = try decoder.decode(ActivityQueue.Snapshot.self, from: Data("""
            {"items":[
                {"id":"a","type":"MOV","tmdbid":671,"name":"Harry.Potter.2001.mkv","state":"Downloading"},
                {"id":"b","type":"TV","tmdbid":"671","name":"Series.S02E01.mkv","state":"Downloading"},
                {"id":"c","name":"哈利波特.mkv","state":"Downloading"}
            ]}
            """.utf8))
        #expect(jobs.items.filter { $0.matches("哈利波特", filmKeys: keys) }.map(\.id) == ["a", "c"])
        #expect(jobs.items.filter { $0.matches("s02e01") }.map(\.id) == ["b"])
        #expect(page.searchNotice == nil)
        let old = try decoder.decode(InboxPage.self, from: Data("""
            {"items":[],"revision":2,"issues":0,"unread":0,"more":false}
            """.utf8))
        #expect(old.queueKeys == nil)
        #expect(old.searchNotice == nil)
    }

    @Test func pendingTorrentChoiceIsNotAConfirmedFilmOrDownloadControl() throws {
        let row = try JSONDecoder().decode(InboxItem.self, from: Data("""
            {"id":17,"revision":3,"state":"identify","title":"Dune.mkv","type":"MOV","tmdbid":"",
             "unread":true,"events":[{"kind":"identify","time":1}],
             "torrentChoices":[{"type":"MOV","tmdbid":"2","title":"Dune","year":"2021"}]}
            """.utf8))
        #expect(row.torrentChoices?.first?.id == "MOV:2")
        #expect(row.action == nil)
        #expect(CompanionFilm(task: row) == nil)
        #expect(InboxItem.label(row.state) == "待确认片名")
    }

    @Test func sharedMarkMetricsShipWithEveryFormat() throws {
        let metrics = try #require(FilmMarkMetrics.shared)
        #expect(Set(metrics.formats.keys) == Set(FilmFormat.allCases.map(\.rawValue)))
        #expect(Set(metrics.tracks.keys) == ["aac", "flac", "mp3", "opus", "pcm"])
        #expect(metrics.formats["dtsx"]?.offsetY == -0.14)
        #expect(metrics.formats["dtsx"]?.zoom == 1.19)
        #expect(metrics.list.overrides["dtsx"]?.top == -1.31)
        #expect(metrics.list.capHeight == 0.768)
    }

    @Test func taskCoverUsesCatalogIdentityAndArtwork() throws {
        let row = try JSONDecoder().decode(
            InboxItem.self, from: Data(
                """
                {"id":8,"revision":5,"title":"Example","year":"2024","type":"MOV","tmdbid":42,
                 "backdrop":"/tmdb/image?url=art","state":"ready","events":[],"unread":false}
                """.utf8))
        let film = try #require(CompanionFilm(task: row))
        #expect(film.mediaID == "42")
        #expect(film.art == row.backdrop)
        #expect(film.released == "2024")
        #expect(film.local == nil)
    }

    @Test func taskCoverRequiresIdentificationAndKeepsSeriesSeason() throws {
        func film(_ type: String, _ id: String) throws -> CompanionFilm? {
            let row = try JSONDecoder().decode(
                InboxItem.self, from: Data(
                    """
                    {"id":9,"revision":6,"title":"Example","type":"\(type)","tmdbid":"\(id)",
                     "episode":"S03E01-E03","state":"running","events":[],"unread":false}
                    """.utf8))
            return CompanionFilm(task: row)
        }
        let series = try #require(try film("TV", "123"))
        #expect(series.seasonNumber == 3)
        #expect(series.key == "TV:123")
        #expect(try film("MOV", "DB:42")?.catalogID == "DB:42")
        #expect(try film("unknown", "123") == nil)
        for invalid in ["", "0", "-1", "42/1"] {
            #expect(try film("MOV", invalid) == nil)
        }
    }

    @Test func downloadCapacityHonorsBinaryUnitsAndUnknownSpace() {
        #expect(DownloadChoice.parseBytes("1.5 GiB") == 1_610_612_736)
        #expect(DownloadChoice.parseBytes(" 800 MB ") == 838_860_800)
        #expect(DownloadChoice.parseBytes("unknown") == nil)
        let volume = DownloadLocation(path: "/media", free: 1_073_741_824)
        #expect(!volume.fits(DownloadChoice.parseBytes("1.5 GB")))
        #expect(volume.fits(DownloadChoice.parseBytes("1 GiB")))
        #expect(DownloadLocation(path: "/remote", free: nil).fits(1))
    }

    @Test func shelfSeparatesAnUpgradeFromTheCopyOnDisk() throws {
        let row = try JSONDecoder().decode(
            CompanionFilm.self,
            from: Data(
                """
                {"key":"library:8","type":"MOV","title":"火星救援","year":2015,"tmdbid":286217,
                 "local":true,"resolution":"4K","effect":"SDR","subscriptions":[{"id":11}],
                 "task":{"state":"running","resolution":"4K","effect":"HDR10","progress":62}}
                """.utf8))
        #expect(row.ownedSpec == "4K SDR")
        #expect(row.listFormats?.marks == [.uhd])
        #expect(row.listFormats?.text == "SDR")
        #expect(row.task?.target == "4K HDR10")
        #expect(row.task?.summary == "下载中 · 4K HDR10")
        #expect(row.released == "2015")
        #expect(row.mediaID == "286217")
    }

    @Test func downloadHistoryDoesNotProveOwnership() throws {
        let row = try JSONDecoder().decode(
            CompanionFilm.self,
            from: Data(
                """
                {"key":"MOV:5","title":"A","type":"MOV","resolution":"4K","task":{"state":"complete"}}
                """.utf8))
        #expect(row.local == nil)
        #expect(row.ownedSpec.isEmpty)
        #expect(row.listFormats == nil)
        #expect(row.task?.target == "下载完成")
        #expect(row.task?.summary == "下载完成")
    }

    @Test @MainActor func movieFilesKeepCutAndSourceWithSelectedVersion() throws {
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: Data("""
            {"local":true,"complete":true,"server":"jellyfin","episodes":{},"versions":[
              {"file_key":"first","file":"Film.2160p.mkv","resolution":"4K","source":"原盘封装","inferred":["source"],
               "cut":{"name":"Final Cut","label":"最终剪辑版","matched":"Final.Cut"},
               "original_file":"Film.1979.Final.Cut.2160p.BluRay.mkv","folder":"/Movies/Film"},
              {"file_key":"second","file":"Film.1080p.mkv","resolution":"1080p","source":"蓝光",
               "cut":{"name":"Redux","label":"加长版"}},
              {"file_key":"third","file":"Film.web.mkv"}]}
            """.utf8))
        let first = holdings.versions[0]
        #expect(first.cut?.matched == "Final.Cut")
        #expect(first.movieDescription(multiple: false) == "原盘封装")
        #expect(first.movieDescription(multiple: true) == "4K · 原盘封装")
        #expect(holdings.versions[1].cut?.name == "Redux")
        #expect(holdings.versions[1].original_file == nil)
        #expect(holdings.versions[2].cut == nil)
        let view = VStack {
            FilmEditions(holdings: holdings, selection: .constant(0))
            MovieFileName(file: first, canRead: true, expanded: .constant(true))
        }
        for width in [CGFloat(288), 355, 548, 834] {
            let host = UIHostingController(rootView: view)
            let size = host.sizeThatFits(in: CGSize(width: width, height: 1000))
            #expect(size.width <= width + 1 / host.traitCollection.displayScale)
            #expect(size.height > 3 * 44)
        }
    }

    @Test @MainActor func editionSummariesShowSourceWithoutInferenceLabels() throws {
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: Data("""
            {"local":true,"complete":true,"server":"jellyfin","episodes":{},"versions":[
              {"source":"WEB-DL","codec":"HEVC","size":"23.5 GB","resolution":"4K","effect":"vision",
               "inferred":["source","resolution"],"inference_note":"分辨率、片源",
               "audio_tracks":[
                 {"id":0,"label":"FLAC","language":"eng","codec":"FLAC","channels":1,"is_default":true},
                 {"id":1,"label":"Atmos","language":"eng","codec":"TrueHD","spatial":"Dolby Atmos","channels":8,"is_best":true}]},
              {"source":"未知","codec":"H264","size":"4 GB","inference_note":"片源"},
              {"size":"8 GB"}]}
            """.utf8))
        let first = holdings.versions[0]
        #expect(first.editionSummary == "WEB-DL · HEVC · 23.5 GB")
        #expect(first.movieDescription(multiple: true) == "4K · WEB-DL")
        #expect(first.inferred == ["source", "resolution"])
        #expect(first.formats().audio == .thdatmos)
        #expect(holdings.versions[1].editionSummary == "H264 · 4 GB")
        #expect(holdings.versions[1].movieDescription(multiple: false).isEmpty)
        #expect(holdings.versions[2].editionSummary == "8 GB")
        for (width, scheme) in [(CGFloat(288), ColorScheme.light), (355, .dark), (548, .light), (834, .dark)] {
            let view = FilmEditions(holdings: holdings, open: { _ in }).environment(\.colorScheme, scheme)
            let host = UIHostingController(rootView: view)
            let size = host.sizeThatFits(in: CGSize(width: width, height: 1000))
            #expect(size.width <= width + 1 / host.traitCollection.displayScale)
            #expect(size.height >= 2 * 44)
        }
    }

    @Test func listAndDetailShareBadgesForOneVersion() throws {
        let data = Data(#"{"key":"MOV:1","title":"A","type":"MOV","local":true,"resolution":"4K","effect":"vision","enhanced":true,"sound":"atmos","carrier":"thd","best_audio":"DD+"}"#.utf8)
        let row = try JSONDecoder().decode(CompanionFilm.self, from: data)
        let version = try JSONDecoder().decode(FilmHoldings.Version.self, from: data)
        #expect(row.listFormats?.marks == [.uhd, .vision, .imax, .thdatmos])
        #expect(row.listFormats?.marks == version.marks)
        #expect(row.listFormats?.text == "")
    }

    @MainActor
    @Test(arguments: [320, 390, 420] as [CGFloat])
    func detailCoverKeepsItsSizeAcrossArtworkChanges(width: CGFloat) throws {
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://example.invalid")))
        let logo = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 120)).image { context in
            context.fill(CGRect(x: 0, y: 20, width: 400, height: 80))
        }
        func measure(image: String?, backdrop: String?, sidebar: Bool, titleLogo: UIImage? = nil) -> CGSize {
            let banner = FilmDetailCover(api: api, image: image, backdrop: backdrop,
                                         title: "Arrival", kind: "电影", year: "2016",
                                         genres: "Drama / Science Fiction", runtime: "1 小时 56 分", titleLogo: titleLogo)
            let card = DetailCard(cover: banner, columnWidth: sidebar ? width : nil) { EmptyView() }
            return UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: width, height: 900))
        }

        for sidebar in [false, true] {
            let empty = measure(image: nil, backdrop: nil, sidebar: sidebar)
            #expect(empty.width == width)
            #expect(empty.height >= 220)
            #expect(measure(image: "/poster", backdrop: nil, sidebar: sidebar) == empty)
            #expect(measure(image: "/poster", backdrop: "/scene", sidebar: sidebar) == empty)
            #expect(measure(image: "/poster", backdrop: "/scene", sidebar: sidebar, titleLogo: logo) == empty)
            #expect(measure(image: "/poster", backdrop: nil, sidebar: sidebar, titleLogo: logo) == empty)
        }
    }

    @Test(arguments: [
        "[0.54103,0,0.90769,0.79233]", "[0.15383,0.27506,0.90494,0.79794]",
        "[0.61538,0.26902,0.75,0.53558]", "[0,0,1,1]"
    ], [CGSize(width: 320, height: 310), CGSize(width: 402, height: 310),
        CGSize(width: 440, height: 390), CGSize(width: 660, height: 327)])
    func detailShowsTheFullStillRegardlessOfFocus(header: String, size: CGSize) throws {
        let region = try #require(StillResponse(Data(), header: header).region)
        for ratio: CGFloat in [1.35, 16/9, 1600/899, 2.4] {
            let shot = StillLayout(size: size, ratio: ratio, mode: .detail, region: region)
            let frame = shot.frame
            #expect(frame == StillLayout(size: size, ratio: ratio, mode: .detail, region: nil).frame)
            #expect(abs(frame.width / frame.height - ratio) < 0.001)
            #expect(frame.minX >= 0 && frame.minY == 0)
            #expect(abs(frame.maxX - size.width) < 0.001)
            #expect(frame.maxY <= size.height + 0.001)
            #expect(frame.width == size.width || abs(frame.height - size.height) < 0.001)
            #expect(shot.fade.top == 0 && shot.fade.trailing == 0)
            #expect(shot.fade.bottom == 0.21)
        }
    }

    @Test func phoneKeepsBothSidesOfForrestGump() {
        let size = CGSize(width: 402, height: 310)
        let response = StillResponse(Data(), header: "[0.15383,0.27506,0.90494,0.79794]", facesHeader: "[0,1,1,0]")
        #expect(response.faces == nil)
        let shot = StillLayout(size: size, ratio: 16/9, mode: .detail, region: response.region)
        #expect(shot.frame == CGRect(x: 0, y: 0, width: 402, height: 226.125))
        #expect(shot.fade.leading == 0)
    }

    @Test func detailShadeFollowsThePhotoAndOnlyFadesAnIntersectingDivider() throws {
        // The same two distant faces and drawer dimensions as the Web test.
        let faces = StillResponse(Data(), facesHeader: "[0.26154,0.53326,0.52821,0.79526]").faces
        let drawer = try #require(DetailShade(size: CGSize(width: 660, height: 327), ratio: 16/9, faces: faces))
        #expect(abs(drawer.box.minX - 259.74) < 0.05 && abs(drawer.box.maxX - 356.64) < 0.05)
        #expect(abs(drawer.box.minY - 207.10) < 0.05 && abs(drawer.box.maxY - 233.91) < 0.05)
        #expect(drawer.crossesDivider)
        #expect(drawer.logoOffset(in: CGRect(x: 30, y: 77, width: 298, height: 86), ratio: 7.5) == 0)
        let phone = try #require(DetailShade(size: CGSize(width: 402, height: 310), ratio: 16/9, faces: faces))
        #expect(abs(phone.box.minX - 402 * 243 / 780) < 0.01)
        #expect(!phone.crossesDivider)
        let pad = try #require(DetailShade(size: CGSize(width: 334, height: 314), ratio: 16/9, faces: faces))
        let slot = CGRect(x: 18, y: 75, width: 166, height: 78)
        let offset = pad.logoOffset(in: slot, ratio: 7.5)
        #expect(offset < 0 && offset >= -(slot.height - slot.width / 7.5) / 2)
        #expect(pad.logoOffset(in: slot, ratio: 1.5) == 0)
        #expect(pad.logoOffset(in: slot.offsetBy(dx: 180, dy: 0), ratio: 7.5) == 0)
        #expect(pad.logoOffset(in: slot.offsetBy(dx: 0, dy: 75), ratio: 7.5) == 0)
    }

    @Test func detailShadeRequiresUsableFacesAboveTheActions() {
        let size = CGSize(width: 660, height: 327)
        for header in [nil, "[]", "bogus", "[0.4,0.5,0.45,0.58]", "[0.4,0.76,0.64,1]"] {
            let response = StillResponse(Data(), header: "[0,0,1,1]", facesHeader: header)
            #expect(DetailShade(size: size, ratio: 16/9, faces: response.faces) == nil)
        }
        let faces = CGRect(x: 0, y: 0, width: 1, height: 1)
        #expect(DetailShade(size: .zero, ratio: 16/9, faces: faces) == nil)
        #expect(DetailShade(size: size, ratio: 16/9, faces: faces)?.box ==
                StillLayout(size: size, ratio: 16/9, mode: .detail, region: nil).frame)
    }

    @Test func listKeepsDynamicRangeAndIMAXAlongsideTheAudioTrack() {
        let dolby = FilmFormats(resolution: "2160p", effect: "vision", enhanced: true, sound: "atmos", carrier: "thd")
        #expect(dolby.marks == [.uhd, .vision, .imax, .thdatmos])
        let imax = FilmFormats(resolution: "1080p", effect: "sdr", enhanced: true, sound: "dtsx", carrier: "ma")
        #expect(imax.resolutionMark == .fhd)
        #expect(imax.range == .text("SDR"))
        #expect(imax.marks == [.imax, .dtsx])
        let picture = FilmFormats(resolution: "4K", effect: "sdr", enhanced: false, sound: nil, carrier: nil)
        #expect(picture.hasPicture && !picture.hasSound)
        let sound = FilmFormats(resolution: nil, effect: nil, enhanced: false, sound: "ddp", carrier: nil)
        #expect(!sound.hasPicture && sound.audio == .ddp)
    }

    @MainActor
    @Test(arguments: ["ddp", "thd", "ma"])
    func listWrapsSoundBelowPictureWhenSpaceIsLimited(carrier: String) {
        let formats = FilmFormats(resolution: "4K", effect: "vision", enhanced: false,
                                  sound: carrier == "ma" ? "dtsx" : "atmos", carrier: carrier)
        let host = UIHostingController(rootView: FilmListFormats(formats: formats).dynamicTypeSize(.large))
        let wide = host.sizeThatFits(in: CGSize(width: 600, height: 200))
        // DTS:X is shorter than the Atmos marks. Cross each row's actual wrap threshold.
        let available = wide.width - 8
        let narrow = host.sizeThatFits(in: CGSize(width: available, height: 200))
        #expect(narrow.width <= available)
        #expect(narrow.height > wide.height)
    }

    @Test func oldShelfUsesOneAudioLabelAndKeepsPlainResolution() throws {
        let data = Data("""
            [
              {"key":"a","title":"A","type":"MOV","local":true,"resolution":"1080p","effect":"HDR10+",
               "default_audio":"英语 · DD+ · Dolby Atmos · 5.1","best_audio":"TrueHD"},
              {"key":"b","title":"B","type":"MOV","local":true,"effect":"DV","default_audio":"AAC","best_audio":"TrueHD"},
              {"key":"c","title":"C","type":"MOV","local":true,"best_audio":"DTS-HD MA · DTS:X · 7.1"},
              {"key":"d","title":"D.2160p.Atmos","type":"MOV","local":true,"resolution":"720p","effect":"sdr"}
            ]
            """.utf8)
        let rows = try JSONDecoder().decode([CompanionFilm].self, from: data)
        #expect(rows[0].listFormats?.marks == [.plus, .thd])
        #expect(rows[0].listFormats?.text == "1080p")
        #expect(rows[1].listFormats?.marks == [.vision, .thd])
        #expect(rows[2].listFormats?.marks == [.dtsx])
        #expect(rows[3].listFormats?.marks == [])
        #expect(rows[3].listFormats?.text == "720p · SDR")
    }

    @Test(arguments: [
        (#""sound":"","carrier":"","default_audio":"英语 · FLAC · 1.0","best_audio":"英语 · TrueHD · Dolby Atmos · 7.1""#, FilmFormat.thdatmos),
        (#""sound":"atmos","carrier":"ddp","default_audio":"DD+ · Dolby Atmos","best_audio":"TrueHD · 7.1""#, .thd),
        (#""sound":"dd","carrier":"dd","default_audio":"Dolby Digital","best_audio":"FLAC · 5.1""#, nil),
        (#""default_audio":"英语 · Dolby Digital · 5.1""#, .dd),
        (#""sound":"dd","carrier":"dd","default_audio":"英语 · 评论音轨 · Dolby Digital""#, nil),
    ] as [(String, FilmFormat?)])
    func listAndVersionUseOneMainTrack(_ fields: String, expected: FilmFormat?) throws {
        let data = Data("""
            {"key":"MOV:213","title":"North by Northwest","type":"MOV","local":true,
             "resolution":"4K","effect":"hdr",\(fields)}
            """.utf8)
        let film = try JSONDecoder().decode(CompanionFilm.self, from: data)
        let version = try JSONDecoder().decode(FilmHoldings.Version.self, from: data)
        let row = try #require(film.listFormats)
        #expect(row.resolutionMark == .uhd)
        #expect(row.range == .logo(.hdr))
        #expect(row.audio == expected)
        #expect(row == version.formats(forList: true))
    }

    @Test func episodeBadgesIdentifyTheMatchedFile() throws {
        let data = Data(#"{"key":"TV:1","title":"A","type":"TV","local":true,"season":2,"spec_episode":5,"effect":"hdr","sound":"dtsx","carrier":"ma"}"#.utf8)
        let film = try JSONDecoder().decode(CompanionFilm.self, from: data)
        #expect(film.seasonNumber == 2)
        #expect(film.listFormats?.text == "E05")
        #expect(film.listFormats?.episode == "E05")
        #expect(film.listFormats?.marks == [.hdr, .dtsx])
        let legacy = Data(#"{"local":true,"complete":true,"versions":[],"episodes":{"2":[{"sound":"thd"}],"1":[{"resolution":"4K"},{"effect":"vision"}]}}"#.utf8)
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: legacy)
        #expect(holdings.listFormats(tv: true)?.marks == [.uhd])
        #expect(holdings.listFormats(tv: true)?.text == "E01")
    }

    @Test(arguments: ["1080p", "1080P", "720p", "576p", "480p", "1080i", "1440p"])
    func listQualityKeepsTheSourceResolutionInDetails(_ resolution: String) {
        let formats = FilmFormats(resolution: resolution, effect: "sdr", enhanced: false,
                                  sound: "ddp", carrier: nil)
        let marks: [String: FilmFormat] = ["1080p": .fhd, "1080P": .fhd, "720p": .hd, "576p": .sd, "480p": .sd]
        #expect(formats.resolutionMark == marks[resolution])
        #expect(formats.range == .text("SDR"))
        #expect(formats.audio == .ddp)
        #expect(formats.text == resolution + " · SDR")
    }

    @Test func listSeparatesResolutionAndDynamicRange() {
        let video = FilmFormats(resolution: "1080p", effect: "DV", enhanced: true,
                                sound: "atmos", carrier: "ddp")
        #expect(video.resolutionMark == .fhd)
        #expect(video.range == .logo(.vision))
        #expect(video.audio == .ddpatmos)
        let audio = FilmFormats(resolution: "", effect: "", enhanced: nil, sound: "dtsx", carrier: "ma")
        #expect(!audio.hasPicture)
        #expect(audio.range == nil)
        #expect(audio.audio == .dtsx)
    }

    @Test func fileNameOnlyAudioIsNotAdvertisedInListOrOverview() throws {
        let data = Data(#"{"local":true,"complete":true,"episodes":{},"versions":[{"resolution":"4K","sound":"atmos","carrier":"thd","inferred":["audio"]}]}"#.utf8)
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: data)
        #expect(holdings.listFormats(tv: false)?.marks == [.uhd])
        #expect(holdings.versions.first?.marks == [.uhd])
        #expect(holdings.versions.first?.sound == "atmos")
    }

    @Test(arguments: [8, 9])
    func seasonOnlyCountsConfirmedEpisodes(count: Int) throws {
        let episodes = Dictionary(uniqueKeysWithValues: (1...count).map { (String($0), [String]()) })
        let data = try JSONSerialization.data(
            withJSONObject: [
                "local": true, "complete": true, "versions": [], "episodes": episodes,
            ] as [String: Any])
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: data)
        #expect(holdings.label(tv: true, season: 1, total: 10) == "S01 · \(count)/10")
        #expect(holdings.label(tv: true, season: 1, total: nil) == "S01 · \(count) 集")
        #expect(holdings.label(tv: true, season: 1, total: 5) == "S01 · \(count) 集")
    }

    @Test func partialLibraryDoesNotShowMisleadingCounts() throws {
        let data = Data(#"{"complete":false,"local":true,"versions":[],"episodes":{"1":[]}}"#.utf8)
        let holdings = try JSONDecoder().decode(FilmHoldings.self, from: data)
        #expect(holdings.label(tv: true, season: 1, total: 10).isEmpty)
    }

    @Test func activityFormatsSeparateDeclaredPictureFromConfirmedTracks() throws {
        func item(_ state: String, _ formats: String) throws -> InboxItem {
            try JSONDecoder().decode(InboxItem.self, from: Data("""
            {"id":8,"title":"A","revision":19,"state":"\(state)","unread":true,"resolution":"720p",
             "effect":"HDR10","events":[],"formats":\(formats)}
            """.utf8))
        }
        let reported = #"{"resolution":"4K","effect":"vision","sound":"dtsx","carrier":"ma"}"#
        for state in ["running", "complete", "copying", "sorted"] {
            let job = try item(state, reported)
            #expect(job.listFormats?.marks == [.uhd, .vision])
        }
        let ready = try item("ready", reported)
        #expect(ready.listFormats?.marks == [.uhd, .vision, .dtsx])
        #expect(try item("ready", "{}").listFormats == nil)
        #expect(try item("ready", "null").listFormats == nil)
        #expect(try item("running", "null").listFormats?.resolutionMark == .hd)
    }

    @Test func acknowledgedDownloadsHaveOneStartEvent() throws {
        let data = Data(
            """
            {"id":8,"title":"A","revision":19,"state":"awaiting","unread":true,
             "events":[{"kind":"awaiting","time":2},{"kind":"submitted","time":1},{"kind":"match","time":0}]}
            """.utf8)
        let row = try JSONDecoder().decode(InboxItem.self, from: data)
        #expect(row.timeline.map(\.kind) == ["awaiting", "match"])
        #expect(row.action?.name == "开始下载")
    }

    @Test(arguments: ["running", "paused", "complete", "sorted", "ready", "conflict", "awaiting"])
    func onlyOfferActionsTheServerCanVerify(stage: String) throws {
        let data = Data(
            """
            {"id":8,"title":"A","revision":19,"state":"\(stage)","unread":true,
             "events":[{"kind":"\(stage)","time":1,"detail":""}],"live":{"progress":62,"speed":100}}
            """.utf8)
        let row = try JSONDecoder().decode(InboxItem.self, from: data)
        let actions = [
            "running": "pause", "paused": "resume", "complete": "organize", "sorted": "sync",
            "awaiting": "resume",
        ]
        #expect(row.action?.code == actions[stage])
        #expect(row.progress == 62)
    }
}
