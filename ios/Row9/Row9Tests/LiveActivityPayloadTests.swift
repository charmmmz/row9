import XCTest
import UIKit
@testable import Row9

final class LiveActivityPayloadTests: XCTestCase {
    func testDownloadTaskMapsToClampedActivityContentState() {
        let lowProgressTask = DownloadTask(id: "low", title: "Low", progress: -10)
        let highProgressTask = DownloadTask(
            id: "high",
            name: "Raw.File.Name.2026.2160p.WEB-DL.mkv",
            title: "High",
            speedText: "done",
            state: "Downloading",
            progress: 145,
            resolutionText: "2160p",
            sourceText: "WEB-DL",
            effectText: "HDR",
            videoCodec: "HEVC",
            audioCodec: "Atmos TrueHD 7.1"
        )

        let lowState = DownloadActivityAttributes.ContentState(task: lowProgressTask)
        let highState = DownloadActivityAttributes.ContentState(
            task: highProgressTask,
            posterURL: URL(string: "https://image.example/poster.jpg"),
            posterImageData: Data(repeating: 0xab, count: 800)
        )
        let attributes = DownloadActivityAttributes(
            downloadID: "high",
            posterURLString: "https://image.example/poster.jpg"
        )

        XCTAssertEqual(lowState.progress, 0)
        XCTAssertEqual(highState.progress, 100)
        XCTAssertEqual(highState.title, "High")
        XCTAssertEqual(highState.speedText, "done")
        XCTAssertEqual(highState.mediaInfoText, "2160p · WEB-DL · HDR · Atmos TrueHD 7.1")
        XCTAssertEqual(highState.posterURLString, "https://image.example/poster.jpg")
        XCTAssertEqual(highState.posterImageData?.count, 800)
        XCTAssertEqual(attributes.posterURLString, "https://image.example/poster.jpg")
    }

    func testDownloadActivityAttributesKeepPosterPayloadSmall() throws {
        let attributes = DownloadActivityAttributes(
            downloadID: "high",
            posterURLString: "https://image.example/poster.jpg",
            posterFallbackImageData: Data(repeating: 0xab, count: LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount)
        )

        let encoded = try JSONEncoder().encode(attributes)

        XCTAssertEqual(LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount, 2_500)
        XCTAssertLessThan(encoded.count, 3_700)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("posterImageData"))
        XCTAssertEqual(attributes.posterFallbackImageData?.count, LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount)
    }

    func testPosterImageProcessorCreatesHigherResolutionAttributeFallbackWithinPayloadBudget() throws {
        let originalImage = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
            UIColor.systemYellow.setFill()
            context.fill(CGRect(x: 120, y: 160, width: 240, height: 420))
            UIColor.black.setFill()
            context.fill(CGRect(x: 260, y: 80, width: 220, height: 680))
        }
        let originalData = try XCTUnwrap(originalImage.pngData())

        let fallbackData = try XCTUnwrap(
            LiveActivityPosterImageProcessor.fallbackJPEGData(from: originalData)
        )
        let fallbackImage = try XCTUnwrap(UIImage(data: fallbackData))
        let attributes = DownloadActivityAttributes(
            downloadID: "high",
            posterURLString: "https://image.example/poster.jpg",
            posterFallbackImageData: fallbackData
        )
        let encodedAttributes = try JSONEncoder().encode(attributes)

        XCTAssertLessThanOrEqual(fallbackData.count, LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount)
        XCTAssertGreaterThan(max(fallbackImage.size.width, fallbackImage.size.height), 112)
        XCTAssertLessThanOrEqual(max(fallbackImage.size.width, fallbackImage.size.height), 216)
        XCTAssertLessThan(encodedAttributes.count, 3_700)
    }

    func testPosterAttributeRefreshRecreatesOldActivityWhenDurablePosterBecomesAvailable() {
        let posterURL = URL(string: "https://image.example/poster.jpg")
        let fallbackData = Data(repeating: 0xab, count: 40)

        XCTAssertTrue(
            LiveActivityPosterAttributeRefreshPolicy.shouldRecreateActivity(
                existingPosterURL: posterURL,
                existingFallbackData: nil,
                requestedPosterURL: posterURL,
                requestedFallbackData: fallbackData
            )
        )
        XCTAssertTrue(
            LiveActivityPosterAttributeRefreshPolicy.shouldRecreateActivity(
                existingPosterURL: nil,
                existingFallbackData: fallbackData,
                requestedPosterURL: posterURL,
                requestedFallbackData: fallbackData
            )
        )
        XCTAssertFalse(
            LiveActivityPosterAttributeRefreshPolicy.shouldRecreateActivity(
                existingPosterURL: posterURL,
                existingFallbackData: fallbackData,
                requestedPosterURL: posterURL,
                requestedFallbackData: fallbackData
            )
        )
        XCTAssertFalse(
            LiveActivityPosterAttributeRefreshPolicy.shouldRecreateActivity(
                existingPosterURL: nil,
                existingFallbackData: nil,
                requestedPosterURL: nil,
                requestedFallbackData: nil
            )
        )
    }

    func testLegacyContentStateKeepsPosterPayloadBounded() throws {
        let state = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Downloading",
            progress: 50,
            mediaInfoText: "2008 · 1080p · BDRip · X265 10bit",
            posterURLString: "https://image.example/poster.jpg",
            posterImageData: Data(repeating: 0xab, count: 2_400)
        )

        let encoded = try JSONEncoder().encode(state)

        XCTAssertLessThan(encoded.count, 4_096)
    }

    func testContentStateOnlyDisplaysNASStyleMediaInfoWhenItHasTechnicalDetails() {
        let fullState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Downloading",
            progress: 50,
            mediaInfoText: "2008 · 1080p · BDRip · X265 10bit"
        )
        let yearOnlyState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Downloading",
            progress: 50,
            mediaInfoText: "2008"
        )

        XCTAssertEqual(fullState.displayMediaInfoText, "2008 · 1080p · BDRip")
        XCTAssertEqual(yearOnlyState.displayMediaInfoText, "")
    }

    func testContentStateOmitsVideoCodecFromDisplayedMediaInfo() {
        let state = DownloadActivityAttributes.ContentState(
            title: "Obsession (2026)",
            speedText: "↓1.26MB/s ↑0B/s 4小时",
            state: "Downloading",
            progress: 14,
            mediaInfoText: "2026 · 2160p · WEB-DL · HDR10 DV · H265 · Atmos"
        )
        let alternateCodecState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Downloading",
            progress: 50,
            mediaInfoText: "2008 · 1080p · BDRip · HEVC 10bit · EAC3 5.1"
        )

        XCTAssertEqual(state.displayMediaInfoText, "2026 · 2160p · WEB-DL · HDR10 DV · Atmos")
        XCTAssertEqual(alternateCodecState.displayMediaInfoText, "2008 · 1080p · BDRip · EAC3 5.1")
    }

    func testContentStateDropsDuplicateTitleYearWhenMediaInfoAlreadyShowsYear() {
        let state = DownloadActivityAttributes.ContentState(
            title: "Obsession (2026)",
            speedText: "↓1.26MB/s ↑0B/s 4小时",
            state: "Downloading",
            progress: 14,
            mediaInfoText: "2026 · 2160p · WEB-DL · HDR10 DV · H265 · Atmos"
        )
        let unmatchedYearState = DownloadActivityAttributes.ContentState(
            title: "Obsession (2026)",
            speedText: "↓1.26MB/s ↑0B/s 4小时",
            state: "Downloading",
            progress: 14,
            mediaInfoText: "2025 · 2160p · WEB-DL"
        )

        XCTAssertEqual(state.displayTitle, "Obsession")
        XCTAssertEqual(unmatchedYearState.displayTitle, "Obsession (2026)")
    }

    func testContentStateCompactsDownloadSpeedAndETAForActivitySurfaces() {
        let state = DownloadActivityAttributes.ContentState(
            title: "Obsession (2026)",
            speedText: "↓479.54KB/s ↑97.86KB/s 18小时",
            state: "Downloading",
            progress: 4,
            mediaInfoText: "2026 · 2160p · WEB-DL · HDR10 DV · H265 · Atmos"
        )

        XCTAssertEqual(state.displayTransferStatusText, "479.54KB/s · 18小时")
    }

    func testContentStateUsesReadableTransferStatusWhenSpeedIsNotUseful() {
        let stalledState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Downloading",
            progress: 50
        )
        let pausedState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "↓0B/s ↑0B/s 100天",
            state: "Paused",
            progress: 50
        )
        let failedState = DownloadActivityAttributes.ContentState(
            title: "The Bank Job (2008)",
            speedText: "",
            state: "Error",
            progress: 50
        )

        XCTAssertEqual(stalledState.displayTransferStatusText, "等待速度")
        XCTAssertEqual(pausedState.displayTransferStatusText, "已暂停")
        XCTAssertEqual(failedState.displayTransferStatusText, "下载异常")
    }

    func testDownloadTaskWithoutRecognizedTitleDoesNotExposeRawFileNameInActivity() {
        let task = DownloadTask(
            id: "raw",
            name: "Raw.File.Name.2026.2160p.WEB-DL.mkv",
            title: nil,
            state: "Downloading",
            progress: 24
        )

        let state = DownloadActivityAttributes.ContentState(task: task)

        XCTAssertEqual(state.title, "Row 9 下载")
        XCTAssertFalse(state.title.contains("Raw.File.Name"))
    }

    func testPosterImageProcessorCreatesSmallRenderableJPEG() throws {
        let originalImage = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900)).image { context in
            UIColor.systemRed.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
        }
        let originalData = try XCTUnwrap(originalImage.pngData())

        let thumbnailData = try XCTUnwrap(
            LiveActivityPosterImageProcessor.fallbackJPEGData(from: originalData)
        )
        let thumbnailImage = try XCTUnwrap(UIImage(data: thumbnailData))

        XCTAssertLessThanOrEqual(max(thumbnailImage.size.width, thumbnailImage.size.height), 216)
        XCTAssertLessThanOrEqual(thumbnailData.count, LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount)
        XCTAssertLessThan(thumbnailData.count, originalData.count)
    }

    func testPosterImageProcessorCapsDetailedPosterPayload() throws {
        let originalImage = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900)).image { context in
            for row in 0..<45 {
                for column in 0..<30 {
                    UIColor(
                        hue: CGFloat((row * 19 + column * 11) % 255) / 255,
                        saturation: 0.72,
                        brightness: CGFloat(120 + ((row * 7 + column * 13) % 120)) / 255,
                        alpha: 1
                    ).setFill()
                    context.fill(CGRect(x: CGFloat(column * 20), y: CGFloat(row * 20), width: 20, height: 20))
                }
            }
        }
        let originalData = try XCTUnwrap(originalImage.pngData())

        let thumbnailData = try XCTUnwrap(
            LiveActivityPosterImageProcessor.fallbackJPEGData(from: originalData)
        )

        XCTAssertLessThanOrEqual(thumbnailData.count, LiveActivityPosterImageProcessor.maxAttributeFallbackByteCount)
        XCTAssertNotNil(UIImage(data: thumbnailData))
    }
}
