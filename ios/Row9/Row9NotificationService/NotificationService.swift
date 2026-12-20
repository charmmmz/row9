import Foundation
import UserNotifications
import os

private final class ArtworkDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

final class NotificationService: UNNotificationServiceExtension {
    private typealias Completion = (UNNotificationContent) -> Void

    // The system's non-Sendable completion and content are taken together by exactly
    // one caller. Expiration and the URL session can race, never call out under the lock.
    private struct Pending {
        let original: UNNotificationContent
        let handler: Completion
        let session: URLSession
        func finish(_ attachment: UNNotificationAttachment?) {
            session.invalidateAndCancel()
            if let attachment, let copy = original.mutableCopy() as? UNMutableNotificationContent {
                copy.attachments = [attachment]
                handler(copy)
            } else {
                handler(original)
            }
        }
    }

    private let delivery = OSAllocatedUnfairLock<Pending?>(uncheckedState: nil)

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let url = ActivityNotice.parse(request.content.userInfo)?.artworkURL else {
            contentHandler(request.content)
            return
        }
        let session = URLSession(configuration: .ephemeral, delegate: ArtworkDelegate(), delegateQueue: nil)
        let pending = Pending(original: request.content, handler: contentHandler, session: session)
        delivery.withLockUnchecked { $0 = pending }
        session.downloadTask(with: URLRequest(url: url, timeoutInterval: 6)) { [delivery] file, response, _ in
            let attachment = Self.makeAttachment(file, response)
            delivery.withLockUnchecked { value in
                defer { value = nil }
                return value
            }?.finish(attachment)
        }.resume()
    }

    private static func makeAttachment(_ file: URL?, _ response: URLResponse?) -> UNNotificationAttachment? {
        guard let file, let response = response as? HTTPURLResponse, response.statusCode == 200,
              ["image/jpeg", "image/png"].contains(response.mimeType),
              let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 5_000_000 else { return nil }
        let destination = file.appendingPathExtension(response.mimeType == "image/png" ? "png" : "jpg")
        do {
            try FileManager.default.moveItem(at: file, to: destination)
            return try UNNotificationAttachment(identifier: "row9-still", url: destination, options: [
                UNNotificationAttachmentOptionsThumbnailHiddenKey: false
            ])
        } catch { return nil }
    }

    override func serviceExtensionTimeWillExpire() {
        delivery.withLockUnchecked { value in
            defer { value = nil }
            return value
        }?.finish(nil)
    }
}
