import UIKit
import XCTest
@testable import Row9

private actor ImageStub: AuthenticatedImageAPI {
    let data: Data
    private(set) var hits = 0
    init(data: Data) { self.data = data }

    func fetchAuthenticatedImage(from url: URL) async throws -> Data {
        hits += 1
        try await Task.sleep(for: .milliseconds(35))
        return data
    }
}

@MainActor
final class CoverTransitionTests: XCTestCase {
    private let base = URL(string: "https://covers.example")!
    private func request(_ name: String, pixels: Int = 1920, framed: Bool = true) -> CoverRequest {
        CoverRequest(source: CoverSource(path: "https://image.tmdb.org/t/p/w500/\(name).jpg"),
                     pixels: pixels, framed: framed)
    }

    func testPreloadSkipsCurrentDuplicatesAndMissingStills() {
        let a = CoverSource(path: "a"), b = CoverSource(path: "b"), c = CoverSource(path: "c")
        let rows = [a, CoverSource(path: nil), b, b, c, CoverSource(path: "d")]
        XCTAssertEqual(CoverArtwork.neighbours(rows, excluding: a), [b, c])
        XCTAssertTrue(CoverArtwork.neighbours([a, a], excluding: a).isEmpty)
    }

    func testJoiningPreloadAndKeepingAccountsSizesAndFramingSeparate() async throws {
        let pixels = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36)).pngData { _ in }
        let stub = ImageStub(data: pixels)
        let cache = CoverArtwork()
        let asset = try XCTUnwrap(request("scene").assets(baseURL: base).first)
        async let preload = cache.load(asset, api: stub, preload: true)
        async let visible = cache.load(asset, api: stub)
        let (first, second) = await (preload, visible)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertTrue(cache.cached(asset) === first)
        let hits = await stub.hits
        XCTAssertEqual(hits, 1)
        XCTAssertNil(CoverArtwork().cached(asset))
        XCTAssertNil(cache.cached(try XCTUnwrap(request("scene", pixels: 1280).assets(baseURL: base).first)))
        XCTAssertNil(cache.cached(try XCTUnwrap(request("scene", framed: false).assets(baseURL: base).first)))
    }

    func testSameEpisodeArtKeepsPixelsAndChangesMetadataWithoutWaiting() async throws {
        let session = makeSession()
        let stage = CoverStage<String>()
        let first = request("fast")
        await stage.present("Episode 1", request: first, session: session)
        let same = stage.frame("Episode 2", source: first.source)
        XCTAssertNotNil(same.still)
        XCTAssertTrue(same.still === stage.shown?.still)
        XCTAssertEqual(same.value, "Episode 2")
        XCTAssertEqual(same.still?.region?.minX, 0.1)
        let low = try XCTUnwrap(first.assets(baseURL: base).last)
        XCTAssertNil(session.covers.cached(low))
    }

    func testSlowUpgradeDoesNotPublishOverANewerSelection() async throws {
        let session = makeSession()
        let stage = CoverStage<String>()
        let a = request("fast"), b = request("slow"), c = request("last")
        await stage.present("A", request: a, session: session)
        let slow = Task { await stage.present("B", request: b, session: session) }
        try await Task.sleep(for: .milliseconds(55))
        XCTAssertEqual(stage.frame("B", source: b.source).value, "A")
        await stage.present("C", request: c, session: session)
        await slow.value
        XCTAssertEqual(stage.shown?.value, "C")
        XCTAssertEqual(stage.shown?.source, c.source)
        XCTAssertNotNil(stage.shown?.still)
    }

    func testPreviewOnlyOnDelayOrFailureAndSameFrameUpgrades() async throws {
        let session = makeSession()
        let stage = CoverStage<String>()
        let slow = request("slow")
        let loading = Task { await stage.present("Slow", request: slow, session: session) }
        let limit = ContinuousClock.now + .seconds(2)
        while stage.shown == nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        let variants = slow.assets(baseURL: base)
        let preview = try XCTUnwrap(session.covers.cached(variants[1]))
        XCTAssertTrue(stage.shown?.still === preview)
        await loading.value
        XCTAssertTrue(stage.shown?.still === session.covers.cached(variants[0]))
        XCTAssertFalse(stage.shown?.still === preview)
        await stage.present("Missing", request: request("missing"), session: session)
        XCTAssertEqual(stage.shown?.value, "Missing")
        XCTAssertNil(stage.shown?.still)
    }

    private func makeSession() -> CompanionSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CoverProtocol.self]
        return CompanionSession(api: NastoolAPIClient(baseURL: base, session: URLSession(configuration: config)))
    }
}

private final class CoverProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var responseTask: Task<Void, Never>?

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.absoluteString.removingPercentEncoding ?? ""
        responseTask = Task { @MainActor in
            if path.contains("/original/slow.jpg") {
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            }
            let data = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36)).pngData { _ in }
            let status = path.contains("missing") ? 404 : 200
            let headers = ["Content-Type": "image/png", "X-Row9-Frame": "[0.1,0,0.9,1]"]
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { responseTask?.cancel() }
}
