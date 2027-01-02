import SwiftUI
import CoreImage.CIFilterBuiltins

struct TVLogin: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var manual = false

    var body: some View {
        if manual {
            TVManualLogin(showQR: showQR)
                .onExitCommand(perform: showQR)
        } else if phase == .active {
            TVPairLogin { manual = true }
        }
    }

    private func showQR() {
        guard !session.isLoading else { return }
        session.errorMessage = nil
        manual = false
    }
}

struct TVLoginSurface<Content: View>: View {
    var form = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: 1664, height: 900)
            .buttonStyle(TVButton(zoom: false))
            .foregroundStyle(Cinema.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                GeometryReader { proxy in
                    ZStack {
                        Color(red: 0.037, green: 0.039, blue: 0.045)
                        Image("Row9Horizon").resizable().scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                            .clipped().opacity(form ? 0.29 : 0.88)
                        LinearGradient(colors: [.black.opacity(0.80), .black.opacity(0.53), .black.opacity(0.06)],
                                       startPoint: .leading, endPoint: .trailing)
                        LinearGradient(colors: [.black.opacity(0.16), .clear, .black.opacity(0.57)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                }.ignoresSafeArea()
            }
    }
}

private struct TVPairLogin: View {
    private enum Step {
        case preparing
        case scan(TVPairCode, CGImage)
        case confirm(TVPairInvitation, TVLoginOffer)
        case expired
        case failed(String)
    }

    let manual: () -> Void
    @Environment(SessionStore.self) private var session
    @State private var step: Step = .preparing
    @State private var generation = 0
    @State private var redeeming = false
    @FocusState private var focus: Action?
    private enum Action { case manual, refresh, approve, cancel }

    var body: some View {
        TVLoginSurface {
            VStack(alignment: .leading, spacing: 0) {
                CinemaLettering(height: 72)
                HStack(spacing: 105) {
                    VStack(alignment: .leading, spacing: 0) {
                        switch step {
                        case .preparing, .scan: instructions
                        case let .confirm(_, offer): review(offer)
                        case .expired: retry("二维码已过期")
                        case .failed(let message): retry("扫码登录失败", message: message)
                        }
                    }
                    .shadow(color: .black.opacity(0.38), radius: 7, y: 2)
                    .frame(width: 785, alignment: .leading)
                    .padding(.bottom, 95)
                    ticket.frame(width: 650).padding(.bottom, 46)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .onAppear { focus = .manual }
        .task(id: generation) { await listen(generation) }
        .task(id: redeeming) {
            guard redeeming, case let .confirm(invitation, offer) = step else { return }
            await session.login(offer: offer, invitation: invitation)
            if !Task.isCancelled, !session.isAuthenticated {
                fail(.failed(session.errorMessage ?? TVPairError.invalid.localizedDescription))
            }
        }
    }

    private var useManual: some View {
        Button("手动登录", systemImage: "keyboard", action: manual)
            .focused($focus, equals: .manual).accessibilityIdentifier("login.manual")
    }

    private var renew: some View {
        Button("刷新二维码", systemImage: "arrow.clockwise", action: refresh)
            .focused($focus, equals: .refresh).accessibilityIdentifier("login.refresh")
    }

    @ViewBuilder private var instructions: some View {
        Text("扫码登录").font(Cinema.heading(89))
        VStack(alignment: .leading, spacing: 15) {
            Text("在手机上打开 Row 9「设置」")
            HStack(spacing: 10) {
                Text("点右上角的")
                Image(systemName: "qrcode.viewfinder").fontWeight(.semibold).foregroundStyle(Cinema.accent)
                Text("扫描右侧二维码")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("点右上角的扫码图标，扫描右侧二维码")
        }.font(.system(size: 37, weight: .medium)).padding(.top, 32)
        Label("手机和电视需连接同一局域网", systemImage: "wifi")
            .font(.system(size: 28)).foregroundStyle(Cinema.ink.opacity(0.76)).padding(.top, 24)
        HStack(spacing: 22) { useManual; renew }.padding(.top, 59)
    }

    @ViewBuilder private func retry(_ title: String, message: String? = nil) -> some View {
        Text(title).font(Cinema.heading(77)).accessibilityIdentifier("login.error")
        if let message { Text(message).font(.system(size: 35, weight: .medium)).padding(.top, 35) }
        HStack(spacing: 20) { renew; useManual }.padding(.top, 64)
    }

    private func review(_ offer: TVLoginOffer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("确认登录").font(Cinema.heading(82))
            Text("请核对手机上的六位数字。").font(.system(size: 35, weight: .medium)).padding(.top, 26)
            VStack(alignment: .leading, spacing: 16) {
                Text(offer.username).font(.system(size: 43, weight: .semibold)).lineLimit(2)
                Text(offer.server.absoluteString).font(.system(size: 32, weight: .medium))
                    .lineLimit(3).minimumScaleFactor(0.76).truncationMode(.middle)
                if offer.server.scheme == "http" {
                    Text("连接未加密，请仅在可信局域网使用。").font(.system(size: 28)).foregroundStyle(Cinema.accent)
                }
                Label(offer.remember ? "保持登录" : "仅本次登录",
                      systemImage: offer.remember ? "checkmark.circle" : "clock")
                    .font(.system(size: 28)).foregroundStyle(Cinema.quiet)
            }.padding(.top, 40)
            HStack(spacing: 22) {
                Button { redeeming = true } label: {
                    if redeeming { CinemaLoading("正在登录") }
                    else { Label("确认登录", systemImage: "checkmark") }
                }
                .focused($focus, equals: .approve).accessibilityIdentifier("login.approve")
                Button("取消", action: refresh)
                    .focused($focus, equals: .cancel).accessibilityIdentifier("login.cancel")
            }
            .disabled(redeeming).padding(.top, 57)
        }
        .onExitCommand { if !redeeming { refresh() } }
    }

    @ViewBuilder private var ticket: some View {
        switch step {
        case .preparing:
            CinemaLoading("正在准备二维码")
        case let .scan(code, image):
            VStack(spacing: 24) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none).resizable().frame(width: 422, height: 422)
                    .padding(37).background(.white, in: .rect(cornerRadius: 30))
                    .compositingGroup()
                    .accessibilityElement().accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Row 9 登录二维码，有效期两分钟")
                    .accessibilityIdentifier("login.qr")
                HStack(spacing: 28) {
                    Text("核对码").font(.system(size: 29, weight: .medium))
                    digits(code, size: 54)
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(ceil(code.expiresAt.timeIntervalSince(context.date))))
                    Text(seconds > 30 ? "2 分钟内有效" : "\(seconds) 秒后过期").monospacedDigit()
                }
                .font(.system(size: 26, weight: .medium)).foregroundStyle(Cinema.ink.opacity(0.82))
                .padding(.top, -14).accessibilityHidden(true)
            }.shadow(color: .black.opacity(0.58), radius: 12, y: 3)
        case let .confirm(invitation, _):
            VStack(spacing: 35) {
                HStack(spacing: 28) {
                    Image(systemName: "iphone")
                    Image(systemName: "arrow.right").font(.system(size: 42))
                    Image(systemName: "tv")
                }.font(.system(size: 69)).accessibilityHidden(true)
                digits(invitation.code, size: 100)
            }
            .frame(width: 610, height: 344)
            .background(.black.opacity(0.38), in: .rect(cornerRadius: 43))
            .background(.ultraThinMaterial, in: .rect(cornerRadius: 43))
            .overlay(RoundedRectangle(cornerRadius: 43).strokeBorder(.white.opacity(0.18), lineWidth: 2))
        case .expired: retryIcon("clock.arrow.circlepath")
        case .failed: retryIcon("qrcode.viewfinder")
        }
    }

    private func retryIcon(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 127, weight: .light)).foregroundStyle(.white.opacity(0.95))
            .frame(width: 344, height: 344).background(.black.opacity(0.35), in: .circle)
            .background(.ultraThinMaterial, in: .circle)
            .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 2))
            .accessibilityHidden(true)
    }

    private func digits(_ code: TVPairCode, size: CGFloat) -> some View {
        let value = code.confirmation
        return Text(verbatim: "\(value.prefix(3)) \(value.suffix(3))")
            .font(.system(size: size, weight: .semibold)).monospacedDigit().tracking(size * 0.064)
            .lineLimit(1).fixedSize()
            .accessibilityLabel(value.map(String.init).joined(separator: " "))
            .accessibilityIdentifier("login.code")
    }

    private func refresh() {
        session.errorMessage = nil
        step = .preparing
        redeeming = false
        generation += 1
        focus = .manual
    }

    private func fail(_ failure: Step) {
        step = failure
        redeeming = false
        focus = .refresh
    }

    private func listen(_ attempt: Int) async {
        #if DEBUG && targetEnvironment(simulator)
        let invitation = TVFixture.invitation(first: attempt == 0)
        #else
        let invitation = TVPairInvitation()
        #endif
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(invitation.code.text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let qr = CIContext().createCGImage(output, from: output.extent) else {
            fail(.failed("二维码生成失败。"))
            return
        }
        do {
            let offer = try await TVPairLink.receive(invitation) {
                guard generation == attempt, case .preparing = step else { return }
                step = .scan(invitation.code, qr)
            }
            guard generation == attempt, !Task.isCancelled else { return }
            step = .confirm(invitation, offer)
            focus = .approve
            try await Task.sleep(for: .seconds(max(0, invitation.code.expiresAt.timeIntervalSinceNow)))
            if generation == attempt, !redeeming, case .confirm = step {
                fail(.expired)
            }
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            let reason = error as? TVPairError ?? .connection
            fail(reason == .expired ? .expired : .failed(reason.localizedDescription))
        }
    }
}
