import SwiftUI
import UserNotificationsUI

final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private var host: UIHostingController<NoticeBanner>?

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        // The system hides its own title and body while this view is on screen.
        let notice = ActivityNotice.parse(content.userInfo) ?? ActivityNotice(
            task: 0, revision: 0, scope: "", title: content.title, subtitle: content.subtitle,
            status: "Row 9", body: content.body, art: nil,
            formats: .init(resolution: nil, effect: nil, sound: nil, carrier: nil, enhanced: nil))
        let image = content.attachments.first.flatMap { attachment -> UIImage? in
            let url = attachment.url
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return UIImage(data: data)
        }
        let banner = NoticeBanner(notice: notice, artwork: image)
        if let host {
            host.rootView = banner
        } else {
            let child = UIHostingController(rootView: banner)
            addChild(child)
            child.view.frame = view.bounds
            child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(child.view)
            child.didMove(toParent: self)
            host = child
        }
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
        guard width > 0 else { return }
        let height = max(134, min(210, width / 2.6))
        if preferredContentSize.height != height {
            preferredContentSize = CGSize(width: width, height: height)
        }
    }
}
