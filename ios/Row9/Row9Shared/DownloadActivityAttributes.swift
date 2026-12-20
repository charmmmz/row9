@preconcurrency import ActivityKit
import Foundation

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let title: String
        let speedText: String
        let state: String
        let progress: Double
        let mediaInfoText: String
        let posterURLString: String?
        let posterImageData: Data?
        let updatedAt: Date

        enum CodingKeys: String, CodingKey {
            case title
            case speedText
            case state
            case progress
            case mediaInfoText
            case posterURLString
            case posterImageData
            case updatedAt
        }

        init(
            title: String,
            speedText: String,
            state: String,
            progress: Double,
            mediaInfoText: String = "",
            posterURLString: String? = nil,
            posterImageData: Data? = nil,
            updatedAt: Date = .now
        ) {
            self.title = title
            self.speedText = speedText
            self.state = state
            self.progress = min(max(progress, 0), 100)
            self.mediaInfoText = mediaInfoText
            self.posterURLString = posterURLString
            self.posterImageData = posterImageData
            self.updatedAt = updatedAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decode(String.self, forKey: .title)
            speedText = try container.decode(String.self, forKey: .speedText)
            state = try container.decode(String.self, forKey: .state)
            let decodedProgress = try container.decode(Double.self, forKey: .progress)
            progress = min(max(decodedProgress, 0), 100)
            mediaInfoText = try container.decodeIfPresent(String.self, forKey: .mediaInfoText) ?? ""
            posterURLString = try container.decodeIfPresent(String.self, forKey: .posterURLString)
            posterImageData = try container.decodeIfPresent(Data.self, forKey: .posterImageData)
            updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
        }

        var posterURL: URL? {
            Self.validPosterURL(from: posterURLString)
        }

        var displayTitle: String {
            Self.displayTitle(from: title, mediaInfoText: mediaInfoText)
        }

        var displayMediaInfoText: String {
            let text = mediaInfoText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return ""
            }
            let parts = text
                .components(separatedBy: "·")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !Self.isVideoCodecMediaInfoPart($0) }
            if parts.count == 1, Self.isYearText(parts[0]) {
                return ""
            }
            return parts.joined(separator: " · ")
        }

        var displayTransferStatusText: String {
            if let statusText = Self.attentionTransferStatusText(for: state) {
                return statusText
            }

            let text = speedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                return state.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            return Self.compactTransferStatusText(from: text) ?? text
        }
    }

    let downloadID: String
    let posterURLString: String?
    let posterFallbackImageData: Data?
    let posterKey: UUID?
    let ticket: DownloadTicket?

    init(
        downloadID: String,
        posterURLString: String? = nil,
        posterFallbackImageData: Data? = nil,
        posterKey: UUID? = nil,
        ticket: DownloadTicket? = nil
    ) {
        self.downloadID = downloadID
        self.posterURLString = posterURLString
        self.posterFallbackImageData = posterFallbackImageData
        self.posterKey = posterKey
        self.ticket = ticket
    }

    var posterURL: URL? {
        ContentState.validPosterURL(from: posterURLString)
    }
}

private extension DownloadActivityAttributes.ContentState {
    static func validPosterURL(from value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme != nil else {
            return nil
        }
        return url
    }

    static func isYearText(_ value: String) -> Bool {
        value.count == 4 && Int(value) != nil
    }

    static func isVideoCodecMediaInfoPart(_ value: String) -> Bool {
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")

        return normalized == "avc"
            || normalized.hasPrefix("h264")
            || normalized.hasPrefix("x264")
            || normalized.hasPrefix("h265")
            || normalized.hasPrefix("x265")
            || normalized.hasPrefix("hevc")
    }

    static func displayTitle(from title: String, mediaInfoText: String) -> String {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let year = trailingParenthesizedYear(in: text),
              mediaInfoTextHasVisibleYear(year, mediaInfoText: mediaInfoText) else {
            return text
        }

        let suffix = "(\(year))"
        guard text.hasSuffix(suffix) else {
            return text
        }

        let suffixStart = text.index(text.endIndex, offsetBy: -suffix.count)
        let trimmedTitle = text[..<suffixStart].trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedTitle.isEmpty ? text : trimmedTitle
    }

    static func trailingParenthesizedYear(in value: String) -> String? {
        guard value.hasSuffix(")") else {
            return nil
        }
        let closingParen = value.index(before: value.endIndex)
        guard let openingParen = value[..<closingParen].lastIndex(of: "(") else {
            return nil
        }

        let yearStart = value.index(after: openingParen)
        let year = String(value[yearStart..<closingParen])
        return isYearText(year) ? year : nil
    }

    static func mediaInfoTextHasVisibleYear(_ year: String, mediaInfoText: String) -> Bool {
        let parts = mediaInfoText
            .components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count > 1 else {
            return false
        }
        return parts.contains(year)
    }

    static func attentionTransferStatusText(for state: String) -> String? {
        let normalized = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            return nil
        }

        if normalized.contains("pause")
            || normalized.contains("stop")
            || normalized.contains("暂停")
            || normalized.contains("停止") {
            return "已暂停"
        }

        if normalized.contains("error")
            || normalized.contains("fail")
            || normalized.contains("异常")
            || normalized.contains("错误") {
            return "下载异常"
        }

        if normalized.contains("waiting")
            || normalized.contains("stalled")
            || normalized.contains("queued")
            || normalized.contains("等待") {
            return "等待速度"
        }

        return nil
    }

    static func compactTransferStatusText(from value: String) -> String? {
        let parts = value
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard let downloadPart = parts.first(where: { $0.hasPrefix("↓") }) else {
            return nil
        }

        let downloadRate = String(downloadPart.dropFirst())
        guard !isZeroRate(downloadRate) else {
            return "等待速度"
        }

        let eta = parts
            .filter { !$0.hasPrefix("↓") && !$0.hasPrefix("↑") }
            .joined()
        guard !eta.isEmpty else {
            return downloadRate
        }
        return "\(downloadRate) · \(eta)"
    }

    static func isZeroRate(_ value: String) -> Bool {
        let number = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix { $0.isNumber || $0 == "." }
        guard let numericValue = Double(number) else {
            return false
        }
        return numericValue == 0
    }
}
