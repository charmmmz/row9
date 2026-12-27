import SwiftUI

@MainActor
@Observable
final class TVLoginFlow: Identifiable {
    enum Stage: Equatable {
        case scanning, invalid, expired, review(TVPairCode), sent
    }

    private let session: SessionStore
    private let workspace: UUID
    let username: String
    let server: URL
    let canRemember: Bool
    var remember = false
    private(set) var stage = Stage.scanning
    private(set) var error: String?
    private(set) var isSending = false

    init?(session: SessionStore) {
        guard let credentials = session.credentials else { return nil }
        self.session = session
        workspace = session.workspaceID
        username = credentials.username
        server = credentials.serverURL
        canRemember = credentials.renewal != nil
    }

    var isCurrent: Bool {
        workspace == session.workspaceID && username == session.credentials?.username
            && server == session.credentials?.serverURL
    }

    func scan(_ text: String) {
        guard isCurrent, stage == .scanning else { return }
        guard let code = TVPairCode(scanned: text) else {
            stage = .invalid
            return
        }
        stage = code.isExpired ? .expired : .review(code)
    }

    func rescan() {
        guard !isSending, stage != .sent else { return }
        remember = false
        error = nil
        stage = .scanning
    }

    func expire(_ code: TVPairCode) {
        if !isSending, stage == .review(code), code.isExpired { stage = .expired }
    }

    func confirm() async {
        await confirm(send: session.sendTVLogin)
    }

    func confirm(send: (TVPairCode, Bool) async throws -> Void) async {
        guard isCurrent, !isSending, !Task.isCancelled, case .review(let code) = stage else { return }
        guard !code.isExpired else {
            stage = .expired
            return
        }
        error = nil
        isSending = true
        defer { isSending = false }
        do {
            try await send(code, remember && canRemember && session.credentials?.renewal != nil)
            guard isCurrent, !Task.isCancelled else { return }
            stage = .sent
        } catch {
            guard isCurrent, !Task.isCancelled else { return }
            if code.isExpired || (error as? TVPairError) == .expired {
                stage = .expired
            } else {
                self.error = error.localizedDescription
            }
        }
    }
}

struct TVLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var flow: TVLoginFlow
    @State private var sending: Task<Void, Never>?
    @State private var contentHeight: CGFloat = 490
    @ScaledMetric(relativeTo: .largeTitle) private var codeSize: CGFloat = 46

    var body: some View {
        if #available(iOS 18, *) {
            card.presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            card
        }
    }

    private var card: some View {
        ScrollView {
            VStack(spacing: 0) {
                switch flow.stage {
                case .scanning:
                    TVLoginCamera(onScan: flow.scan)
                case .invalid, .expired:
                    let expired = flow.stage == .expired
                    message(expired ? "二维码已过期" : "无法识别登录二维码",
                            icon: expired ? "clock" : "qrcode.viewfinder",
                            detail: expired ? "请在 Apple TV 上刷新二维码" : "请扫描 Apple TV 上的 Row 9 登录二维码")
                    primaryButton("重新扫码", action: flow.rescan)
                case .review(let code):
                    review(code).disabled(flow.isSending)
                case .sent:
                    message("请在 Apple TV 上确认登录", icon: "appletv")
                    primaryButton("完成") { dismiss() }
                }
            }
            .frame(maxWidth: 410)
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 20)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                if height > 0 { contentHeight = height }
            }
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealHeight: contentHeight)
        .foregroundStyle(Cinema.ink)
        .tint(Cinema.accent)
        .presentationDetents([.height(contentHeight)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(34)
        .presentationBackground(Cinema.paper)
        .onChange(of: flow.isCurrent, initial: true) { if !flow.isCurrent { dismiss() } }
        .onDisappear { sending?.cancel() }
    }

    private func message(_ title: String, icon: String, detail: String? = nil) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Cinema.accent)
                .accessibilityHidden(true)
                .padding(.bottom, 10)
            Text(title).font(Cinema.heading(24)).accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(Cinema.quiet)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 22).padding(.bottom, 32)
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if flow.isSending {
                    CinemaLoading("正在发送登录请求", iconOnly: true, tint: Cinema.paper)
                } else {
                    Text(title).font(.headline)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func ticket(_ code: TVPairCode) -> some View {
        let digits = code.confirmation
        return VStack(spacing: 6) {
            Text("请核对身边电视上的六位数字").font(.subheadline).foregroundStyle(Cinema.quiet)
            Text(verbatim: "\(digits.prefix(3)) \(digits.suffix(3))")
                .font(.system(size: codeSize, weight: .semibold).monospacedDigit()).tracking(3)
                .lineLimit(1).minimumScaleFactor(0.3)
                .accessibilityLabel(digits.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("tvLogin.code")
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            HStack {
                Circle().frame(width: 14).offset(x: -7)
                Spacer()
                Circle().frame(width: 14).offset(x: 7)
            }
            .foregroundStyle(Cinema.paper)
            .accessibilityHidden(true)
        }
        .task(id: code) {
            try? await Task.sleep(for: .seconds(max(0, code.expiresAt.timeIntervalSinceNow)))
            if !Task.isCancelled { flow.expire(code) }
        }
    }

    private func accountField(_ title: LocalizedStringKey, value: String) -> some View {
        let label = Text(title).foregroundStyle(Cinema.quiet)
        return ViewThatFits(in: .horizontal) {
            HStack {
                label
                Spacer(minLength: 12)
                Text(verbatim: value).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func review(_ code: TVPairCode) -> some View {
        VStack(spacing: 18) {
            Text("登录 Apple TV").font(Cinema.heading(24)).accessibilityAddTraits(.isHeader)
            ticket(code)
            VStack(alignment: .leading, spacing: 14) {
                Divider()
                accountField("账号", value: flow.username)
                accountField("服务器", value: flow.server.absoluteString)
                if flow.canRemember {
                    Toggle("在 Apple TV 上保持登录", isOn: $flow.remember)
                } else {
                    Text("当前账号仅支持在电视上临时登录。")
                        .font(.footnote).foregroundStyle(Cinema.quiet)
                }
            }
            if let message = flow.error {
                Text(message).foregroundStyle(Cinema.accent)
            }
            VStack(spacing: 4) {
                primaryButton(flow.error == nil ? "确认授权" : "重试授权") {
                    guard sending == nil else { return }
                    sending = Task {
                        defer { sending = nil }
                        await flow.confirm()
                    }
                }
                Button(action: flow.rescan) {
                    Text("重新扫码").foregroundStyle(Cinema.accent)
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        }
    }
}
