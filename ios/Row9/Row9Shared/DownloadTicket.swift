import Foundation
import ImageIO
import UIKit

/// Immutable fields survive a sparse APNs update. Never put a login token or a local path here.
struct DownloadTicket: Codable, Hashable, Sendable {
    let taskID: Int?
    let scope: String?
    let identity, client: String?
    let title, subtitle: String
    let resolution, range, audio: String?

    var readOnly: Bool? = nil

    var canControl: Bool { readOnly != true && identity != nil && client != nil && scope != nil }

    func matches(scope: String?, client: String?, identity: String?) -> Bool {
        self.scope == scope && self.client == client && self.identity == identity
    }
}

enum TicketArtwork {
    private static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.charm.row9")?
            .appendingPathComponent("Library/Caches/Tickets", isDirectory: true)
    }

    static func image(_ key: UUID?) -> UIImage? {
        guard let key, let directory else { return nil }
        return UIImage(contentsOfFile: directory.appendingPathComponent(key.uuidString).path)
    }

    static func write(_ data: Data) -> UUID? {
        guard let directory, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 270]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.89) else { return nil }
        let fs = FileManager.default
        let key = UUID()
        do {
            try fs.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try fs.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
            for file in files where UUID(uuidString: file.lastPathComponent) != nil {
                if let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
                   date.timeIntervalSinceNow < -12 * 3600 { try? fs.removeItem(at: file) }
            }
            try jpeg.write(to: directory.appendingPathComponent(key.uuidString),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return key
        } catch { return nil }
    }
}

struct DownloadPresentation {
    let title, subtitle: String
    let formats: FilmFormats
    let progress: Double
    let status, speed: String
    let paused, canControl: Bool
    let attributes: DownloadActivityAttributes
    var percentage: String { "\(min(progress < 100 ? 99 : 100, Int(progress.rounded())))%" }

    init(attributes: DownloadActivityAttributes, state: DownloadActivityAttributes.ContentState, stale: Bool = false) {
        self.attributes = attributes
        let ticket = attributes.ticket
        let parts = state.mediaInfoText.components(separatedBy: " · ")
        let year = parts.first { $0.count == 4 && Int($0) != nil && !$0.hasSuffix("p") }
        subtitle = ticket?.subtitle.filmText ?? year ?? ""
        let name = ticket?.title.filmText ?? state.displayTitle
        let suffix = "(\(subtitle))"
        if subtitle.count == 4, Int(subtitle) != nil, name.hasSuffix(suffix) {
            title = name.dropLast(suffix.count).trimmingCharacters(in: .whitespacesAndNewlines).filmText ?? name
        } else {
            title = name
        }
        let pixels = parts.first { $0.wholeMatch(of: /(?i:4k|uhd|fhd|hd|sd|[0-9]{3,4}p)/) != nil }
        let range = parts.first { $0.wholeMatch(of: /(?i:HDR10\+?|HDR|DV|SDR|Dolby Vision)/) != nil }
        let audio = parts.first { $0.wholeMatch(of: /(?i:(?:DTS|DD|TrueHD|Dolby|Atmos|FLAC|AAC).*)/) != nil }
        let track = ticket?.audio ?? audio
        formats = .release(resolution: ticket?.resolution ?? pixels, range: ticket?.range ?? range,
                           audio: track?.contains("/") == true ? nil : track)
        progress = state.progress.isFinite ? min(max(state.progress, 0),100) : 0
        let code = state.state.lowercased()
        paused = ["paused", "stoped", "stopped", "暂停", "已暂停"].contains(code)
        canControl = !stale && ticket?.canControl == true && progress < 100 &&
            (paused || ["downloading", "running", "queued"].contains(code))
        let phase: String? = switch code {
        case "saved","finished","complete","completed","seeding","handled": "下载完成"
        case "importing","sorted": "等待入库"
        case "ready": "可观看"
        case "review": "待处理"
        case "failed","error": "下载异常"
        case "removed": "已停止跟踪"
        case "queued","waiting": "排队中"
        case "checking": "正在校验"
        case "metadata": "获取文件信息"
        case "stalled": "等待速度"
        default: nil
        }
        if stale || paused || phase != nil {
            status = stale ? "等待更新" : phase ?? "已暂停"
            speed = ""
        } else {
            let fields = state.displayTransferStatusText.components(separatedBy: " · ")
            let rate = fields.first(where: { $0.contains("/s") }) ?? ""
            let eta = fields.last?.replacingOccurrences(of: "剩余 ", with: "") ?? ""
            if state.displayTransferStatusText == "等待速度" || rate.hasPrefix("0 B/") {
                status = "等待速度"
                speed = ""
            } else {
                let timed = fields.count > 1 && !eta.hasPrefix("100天") && !eta.contains("/s")
                    && eta.rangeOfCharacter(from: .decimalDigits) != nil
                status = timed ? (eta.hasPrefix("不足") ? eta : "还需约 " + eta) : "下载中"
                speed = rate
            }
        }
    }
}
