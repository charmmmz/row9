#if DEBUG
import SwiftUI

#Preview {
    NavigationStack {
        DownloadsView(api: PreviewDownloadsAPI(), imageBaseURL: URL(string: "https://nas.example.com"))
    }
}

private struct PreviewDownloadsAPI: DownloadsAPI, DownloadMediaMatchAPI {
    func fetchDownloading() async throws -> NastoolResultResponse<[DownloadTask]> {
        NastoolResultResponse(
            code: 0,
            success: true,
            message: nil,
            msg: nil,
            total: 1,
            result: [
                DownloadTask(
                    id: "preview",
                    name: "Preview",
                    title: "Example Movie",
                    speedText: "down 1.2MB/s up 30KB/s 10m",
                    state: "Downloading",
                    progress: 42,
                    imagePath: "/poster.jpg",
                    tmdbID: "278",
                    mediaType: "MOV",
                    year: "1994"
                )
            ]
        )
    }

    func fetchDownloadHistory(page: Int) async throws -> DownloadHistoryResponse {
        DownloadHistoryResponse(
            code: 0,
            items: [
                CompletedDownloadTask(
                    id: "278",
                    title: "The Shawshank Redemption",
                    mediaType: "MOV",
                    year: "1994",
                    imagePath: "/poster.jpg",
                    date: "2026-06-29 16:40:00",
                    site: "Example",
                    torrent: "Example.Movie.1994.1080p",
                    tmdbID: "278"
                )
            ]
        )
    }

    func startDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func stopDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func removeDownload(id: String) async throws -> NastoolCommandResponse {
        NastoolCommandResponse(code: 0, retcode: nil, success: true, message: nil, msg: nil, retmsg: nil)
    }

    func fetchMediaCandidates(keyword: String, source: String?) async throws -> NastoolResultResponse<[MediaCandidate]> {
        NastoolResultResponse(code: 0, success: true, message: nil, msg: nil, total: 0, result: [])
    }
}
#endif
