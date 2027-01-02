import XCTest
@testable import Row9

final class ScaffoldTests: XCTestCase {
    func testAppTabContainsExpectedPrimaryTabs() {
        XCTAssertEqual(AppTab.allCases.map(\.title), ["发现", "日历", "片库", "动态", "搜索"])
    }

    func testSearchHistoryRowsUseSwipeIconActionsWithoutTopSearchButton() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let leadingActions = try XCTUnwrap(source.slice(from: ".swipeActions(edge: .leading", to: ".swipeActions(edge: .trailing"))
        let trailingActions = try XCTUnwrap(source.slice(from: ".swipeActions(edge: .trailing", to: "if empty {"))

        XCTAssertFalse(source.contains("ToolbarItem(placement: .topBarTrailing)"))
        XCTAssertFalse(source.contains(".accessibilityLabel(\"Search\")"))
        XCTAssertTrue(leadingActions.contains("Image(systemName: \"arrow.clockwise\")"))
        XCTAssertTrue(leadingActions.contains(".accessibilityLabel(\"Search Again\")"))
        XCTAssertTrue(trailingActions.contains("Image(systemName: \"trash\")"))
        XCTAssertTrue(trailingActions.contains(".accessibilityLabel(\"Delete History\")"))
    }

    func testSearchViewDoesNotShowQueryHistoryWording() throws {
        let source = try appSource("Features/Search/SearchView.swift")

        XCTAssertFalse(source.contains("\"Query History\""))
    }

    func testSearchListsTasksAndKeepsRefreshAvailableWithoutSuccessBanners() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let list = try XCTUnwrap(source.slice(from: "List {", to: ".scrollContentBackground"))

        XCTAssertTrue(list.contains("CinemaLoading("))
        XCTAssertTrue(list.contains("store.errorMessage"))
        XCTAssertTrue(list.contains("store.needsHistoryRefresh"))
        XCTAssertTrue(list.contains("刷新搜索记录"))
        XCTAssertTrue(list.contains("await store.loadHistory()"))
        XCTAssertTrue(list.contains("Button { review = VersionStore(session: reviewSession, entry: entry) }"))
        XCTAssertFalse(source.contains("statusToast"))
        XCTAssertFalse(source.contains("SearchStatusBanner"))
    }

    func testSearchViewSupportsPullToRefreshHistory() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let refreshable = try XCTUnwrap(source.slice(from: ".refreshable {", to: ".task {"))

        XCTAssertTrue(refreshable.contains("await store.loadHistory()"))
        XCTAssertFalse(refreshable.contains("await store.submitSearch()"))
        XCTAssertFalse(refreshable.contains("await store.searchResources"))
    }

    func testSearchResultsOpenCardSheetInsteadOfInlineDisclosure() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let resultCard = try XCTUnwrap(source.slice(from: "private struct SearchResourceResultCard", to: "struct SearchTorrentGroupExpansionState"))

        XCTAssertTrue(source.contains("@State private var presentedResult: SearchMediaResult?"))
        XCTAssertTrue(source.contains(".sheet(item: $presentedResult)"))
        XCTAssertTrue(resultCard.contains("SearchResourceResultSummary"))
        XCTAssertTrue(resultCard.contains("SearchResourceResultDetailView"))
        XCTAssertFalse(resultCard.contains("DisclosureGroup"))
    }

    func testResultCardDoesNotShowExplicitCloseButton() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let resultCard = try XCTUnwrap(source.slice(from: "private struct SearchResourceResultCard", to: "struct SearchTorrentGroupExpansionState"))

        XCTAssertFalse(resultCard.contains("xmark.circle.fill"))
        XCTAssertFalse(resultCard.contains(".accessibilityLabel(\"Close\")"))
    }

    func testHistoryRowsOpenFirstResultCardDirectly() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let historyRowAction = try XCTUnwrap(source.slice(from: "ForEach(store.histories)", to: ".swipeActions(edge: .leading"))

        XCTAssertTrue(historyRowAction.contains("await store.openHistoryResultCard(history)"))
        XCTAssertTrue(historyRowAction.contains("presentedResult = result"))
        XCTAssertFalse(historyRowAction.contains("await store.openHistory(history)"))
    }

    func testDownloadsViewShowsRecentCompletedSection() throws {
        let source = try appSource("Features/Downloads/DownloadsView.swift")

        XCTAssertTrue(source.contains("\"最近完成\""))
        XCTAssertTrue(source.contains("CompletedDownloadTaskRow"))
        XCTAssertTrue(source.contains("store.completedTasks"))
    }

    func testWidgetExtensionAllowsLocalNetworkingForLiveActivityPosterProxy() throws {
        let info = try widgetInfoPlist()
        let ats = try XCTUnwrap(info["NSAppTransportSecurity"] as? [String: Any])

        XCTAssertEqual(ats["NSAllowsLocalNetworking"] as? Bool, true)
    }

    func testLiveActivityUsesTicketAndSystemIslandPresentations() throws {
        let source = try widgetSource("Row9Widgets.swift")
        XCTAssertTrue(source.contains("TransferTicket(display: context.ticket)"))
        XCTAssertTrue(source.contains("ExpandedTicket(display: context.ticket"))
        XCTAssertTrue(source.contains("CompactProgress(display: context.ticket)"))
        XCTAssertTrue(source.contains("MiniProgress(display: context.ticket)"))
        XCTAssertTrue(source.contains("widgetURL(context.destination)"))
        XCTAssertFalse(source.contains("AsyncImage("))
    }

    func testTrackLiveActivityStartsWithNASShapedContentState() throws {
        let source = try appSource("LiveActivity/LiveActivityController.swift")
        let startOrUpdate = try XCTUnwrap(source.slice(from: "func startOrUpdate", to: "private func existingActivity"))

        XCTAssertTrue(startOrUpdate.contains("posterImageData: nil"))
        XCTAssertTrue(startOrUpdate.contains("posterFallbackImageData: fallbackData"))
    }

    func testSearchRowsShowDownloadedCornerBadge() throws {
        let source = try appSource("Features/Search/SearchView.swift")
        let candidatesSection = try XCTUnwrap(source.slice(from: "ForEach(store.candidates)", to: "if !store.histories.isEmpty"))
        let candidateRow = try XCTUnwrap(source.slice(from: "private struct MediaCandidateRow", to: "private struct SearchResourceResultSummary"))
        let historiesSection = try XCTUnwrap(source.slice(from: "ForEach(store.histories)", to: ".swipeActions(edge: .leading"))
        let resultSheet = try XCTUnwrap(source.slice(from: ".sheet(item: $presentedResult)", to: ".presentationDetents"))

        XCTAssertTrue(source.contains("DownloadedCornerBadge"))
        XCTAssertTrue(candidatesSection.contains("isDownloaded: store.isDownloaded(candidate)"))
        XCTAssertTrue(candidateRow.contains("DownloadedCornerBadge"))
        XCTAssertTrue(historiesSection.contains("isDownloaded: store.isDownloaded(history)"))
        XCTAssertTrue(resultSheet.contains("isDownloaded: store.isDownloaded(result)"))
    }

    private func appSource(_ relativePath: String) throws -> String {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let appSourceURL = testDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Row9App")
            .appendingPathComponent(relativePath)
        return try String(contentsOf: appSourceURL, encoding: .utf8)
    }

    private func widgetSource(_ relativePath: String) throws -> String {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let widgetSourceURL = testDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Row9Widgets")
            .appendingPathComponent(relativePath)
        return try String(contentsOf: widgetSourceURL, encoding: .utf8)
    }

    private func widgetInfoPlist() throws -> [String: Any] {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let infoURL = testDirectory
            .deletingLastPathComponent()
            .appendingPathComponent("Row9Widgets")
            .appendingPathComponent("Info.plist")
        let data = try Data(contentsOf: infoURL)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
}

private extension String {
    func slice(from start: String, to end: String) -> String? {
        guard let startRange = range(of: start),
              let endRange = range(of: end, range: startRange.upperBound..<endIndex) else {
            return nil
        }
        return String(self[startRange.lowerBound..<endRange.lowerBound])
    }
}
