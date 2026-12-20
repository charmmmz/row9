import SwiftUI
import Testing
@testable import Row9

struct TicketTests {
    let ticket = DownloadTicket(taskID: 17, scope: "home", identity: "fingerprint", client: "Qbittorrent",
                                title: "人生切割术", subtitle: "S02E01", resolution: "4K", range: "DV", audio: "Dolby Atmos")

    @Test(arguments: [
        ("Stoped", "已暂停"), ("Importing", "等待入库"), ("Review", "待处理"),
        ("Queued", "排队中"), ("Saved", "下载完成"), ("Ready", "可观看"), ("Failed", "下载异常")
    ])
    func stageHidesObsoleteEstimates(_ input: (String, String)) {
        let state = DownloadActivityAttributes.ContentState(title: "test", speedText: "↓2MB/s 1分钟",
                                                           state: input.0, progress: 62)
        let display = DownloadPresentation(attributes: .init(downloadID: "file", ticket: ticket), state: state)
        #expect(display.status == input.1)
        #expect(display.speed.isEmpty)
        #expect(display.canControl == ["Stoped","Queued"].contains(input.0))
    }

    @Test(arguments: [("↓24.8MB/s ↑120KB/s 12分钟", "24.8MB/s", "还需约 12分钟"),
                      ("24.8 MB/s · 剩余 12 分钟", "24.8 MB/s", "还需约 12 分钟"),
                      ("↓0KB/s ↑1KB/s 100天", "", "等待速度")])
    func updateKeepsTheTicket(_ fixture: (String, String, String)) {
        let state = DownloadActivityAttributes.ContentState(title: "Row 9 下载", speedText: fixture.0,
                                                           state: "Downloading", progress: 99.98)
        let base = DownloadActivityAttributes(downloadID: "file", ticket: ticket)
        let display = DownloadPresentation(attributes: base, state: state)
        #expect(display.title == ticket.title)
        #expect(display.subtitle == "S02E01")
        #expect(display.canControl)
        #expect(display.percentage == "99%")
        #expect(display.formats.marks == [.uhd, .vision, .atmos])
        #expect(display.speed == fixture.1)
        #expect(display.status == fixture.2)
        let stale = DownloadPresentation(attributes: base, state: state, stale: true)
        #expect(stale.status == "等待更新")
        #expect(!stale.canControl)
        #expect(stale.speed.isEmpty)
    }

    @Test func noticeRestrictsRemoteArtwork() throws {
        let payload: [String: Any] = ["task": 13, "revision": 81, "scope": "home", "status": "可观看",
                                     "title": "星际穿越", "subtitle": "2014", "body": "可以观看了",
                                     "formats": ["resolution": "4K", "effect": "hdr"]]
        func parse(_ art: String) throws -> ActivityNotice {
            try #require(ActivityNotice.parse(["row9": payload.merging(["art": art]) { _, b in b }]))
        }
        let valid = try parse("abcdefghij.jpg")
        #expect(valid.artworkURL?.absoluteString == "https://image.tmdb.org/t/p/w780/abcdefghij.jpg")
        for bad in ["../image.png", "poster.jpg?secret=1", "http://localhost/image.png"] {
            let candidate = try parse(bad)
            #expect(candidate.artworkURL == nil)
        }
        #expect(ActivityNotice.parse(["row9": ["task": 13]]) == nil)
    }

    @Test func routingScopeDependsOnAccountDeviceAndServer() throws {
        let home = try #require(URL(string: "https://home.example.com"))
        let api = NastoolAPIClient(baseURL: home, accountName: "a")
        let first = try #require(api.notificationScope(deviceID: "a1"))
        #expect(first.count == 64)
        #expect(first != api.notificationScope(deviceID: "a2"))
        #expect(first != NastoolAPIClient(baseURL: home, accountName: "b").notificationScope(deviceID: "a1"))
        #expect(first != NastoolAPIClient(baseURL: home.appendingPathComponent("b"), accountName: "a").notificationScope(deviceID: "a1"))
    }

    @Test @MainActor func queueTicketKeepsIdentityEvenWithoutControl() throws {
        let job = try JSONDecoder().decode(QueueTransfer.self, from: Data("""
        {"id":"abc","identity":"current","trackingID":"7","client":"Transmission","activity":19,
         "title":"星际穿越 (2014)","year":2014,"progress":42,"state":"Downloading",
         "specs":{"basis":"release","res":"2160p","audio":"TrueHD / DD+"}}
        """.utf8))
        let api = NastoolAPIClient(baseURL: try #require(URL(string: "https://home.example.com")), accountName: "a")
        let viewOnly = job.ticket(api: api, readOnly: true)
        #expect(!viewOnly.canControl)
        #expect(viewOnly.matches(scope: viewOnly.scope, client: "Transmission", identity: "current"))
        #expect(!viewOnly.matches(scope: viewOnly.scope, client: "Transmission", identity: "reused"))
        #expect(!viewOnly.matches(scope: viewOnly.scope, client: "Qbittorrent", identity: "current"))
        #expect(!viewOnly.matches(scope: "other", client: "Transmission", identity: "current"))
        #expect(job.ticket(api: api, readOnly: false).canControl)
        #expect(viewOnly.audio == nil)
        let attributes = DownloadActivityAttributes(downloadID: job.trackingID, ticket: viewOnly)
        let display = DownloadPresentation(attributes: attributes, state: .init(task: job.liveTask))
        #expect(display.title == "星际穿越")
        #expect(display.subtitle == "2014")
        #expect(!display.canControl)
        #expect(!display.formats.hasSound)
    }

    @Test @MainActor func compactLayoutsFitAndHaveArtworkFallbacks() throws {
        let state = DownloadActivityAttributes.ContentState(title: "Row 9 下载", speedText: "↓24MB/s 12分钟",
                                                           state: "Downloading", progress: 68)
        let display = DownloadPresentation(attributes: .init(downloadID: "file", ticket: ticket), state: state)
        for width in [CGFloat(288), 330, 360, 420] {
            for scheme in [ColorScheme.light, .dark] {
                let view = TransferTicket(display: display).frame(width: width)
                    .environment(\.colorScheme, scheme).dynamicTypeSize(.accessibility3)
                let image = try #require(ImageRenderer(content: view).uiImage)
                #expect(image.size.width == width)
                #expect(image.size.height <= 160)
            }
            let island = ExpandedTicket(display: display, activityID: "preview").frame(width: width)
            let graphic = try #require(ImageRenderer(content: island).uiImage)
            #expect(graphic.size.height <= 112)
        }
    }
}
