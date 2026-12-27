import SwiftUI
import CoreImage.CIFilterBuiltins

struct TVLogin: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.scenePhase) private var phase
    @State private var manual = false

    var body: some View {
        if manual {
            TVManualLogin()
                .onExitCommand {
                    guard !session.isLoading else { return }
                    session.errorMessage = nil
                    manual = false
                }
        } else if phase == .active {
            TVPairLogin { manual = true }
        }
    }
}

private struct TVPairLogin: View {
    private enum Step {
        case preparing
        case scan(TVPairCode, CGImage)
        case confirm(TVPairInvitation, TVLoginOffer)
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
        HStack(spacing: 106) {
            VStack(alignment: .leading, spacing: 0) {
                TVBrand(width: 296)
                    .padding(.bottom, 70)
                if case let .confirm(_, offer) = step {
                    review(offer)
                } else {
                    instructions
                }
            }
            .frame(width: 834, alignment: .leading)
            ticket
                .frame(width: 536, height: 672)
                .background(Cinema.ink, in: RoundedRectangle(cornerRadius: 32))
                .foregroundStyle(Cinema.paper)
                .compositingGroup()
                .shadow(color: .black.opacity(0.35), radius: 32, y: 18)
        }
        .foregroundStyle(Cinema.ink)
        .buttonStyle(TVButton())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            GeometryReader { proxy in
                Image("Row9Horizon").resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                    .clipped()
                    .overlay(LinearGradient(colors: [Cinema.paper.opacity(0.96), Cinema.paper.opacity(0.78),
                                                      Cinema.paper.opacity(0.32)], startPoint: .topLeading, endPoint: .bottom))
            }.ignoresSafeArea()
        }
        .onAppear { focus = .manual }
        .task(id: generation) { await listen(generation) }
        .task(id: redeeming) {
            guard redeeming, case let .confirm(invitation, offer) = step else { return }
            await session.login(offer: offer, invitation: invitation)
            if !Task.isCancelled, !session.isAuthenticated {
                fail(session.errorMessage ?? TVPairError.invalid.localizedDescription)
            }
        }
    }

    private var instructions: some View {
        Group {
            Text("用手机登录").font(Cinema.heading(74))
            Text("将手机和电视连到同一局域网，打开手机上的 Row 9。\n点「设置」右上角的扫码图标。")
                .font(.system(size: 34)).lineSpacing(12).padding(.top, 28)
            if case let .failed(message) = step {
                Text(message).font(.system(size: 29)).foregroundStyle(Cinema.accent)
                    .padding(.top, 24).accessibilityIdentifier("login.error")
            }
            HStack(spacing: 24) {
                Button("手动登录", systemImage: "keyboard") { manual() }
                    .focused($focus, equals: .manual).accessibilityIdentifier("login.manual")
                Button("刷新二维码", systemImage: "arrow.clockwise", action: refresh)
                    .focused($focus, equals: .refresh).accessibilityIdentifier("login.refresh")
            }.padding(.top, 56)
        }
    }

    private func review(_ offer: TVLoginOffer) -> some View {
        Group {
            Text("确认登录").font(Cinema.heading(68))
            Text(offer.username).font(.system(size: 45, weight: .semibold))
                .lineLimit(2).padding(.top, 30)
            Text(offer.server.absoluteString).font(.system(size: 30)).lineLimit(3).minimumScaleFactor(0.78)
                .padding(.vertical, 8)
            if offer.server.scheme == "http" {
                Text("连接未加密，请仅在可信局域网使用。").foregroundStyle(Cinema.accent)
            }
            Text(offer.remember ? "将在这台 Apple TV 上保持登录。" : "本次登录不会保存登录凭证。")
                .foregroundStyle(Cinema.quiet).font(.system(size: 30))
            HStack(spacing: 24) {
                Button { redeeming = true } label: {
                    if redeeming { CinemaLoading("正在登录") }
                    else { Label("确认登录", systemImage: "checkmark") }
                }
                .focused($focus, equals: .approve).accessibilityIdentifier("login.approve")
                Button("取消") { refresh() }
                    .focused($focus, equals: .cancel).accessibilityIdentifier("login.cancel")
            }
            .disabled(redeeming).padding(.top, 42)
        }
        .onExitCommand { if !redeeming { refresh() } }
    }

    @ViewBuilder private var ticket: some View {
        VStack(spacing: 0) {
            switch step {
            case .preparing:
                CinemaLoading("正在准备二维码", tint: Cinema.paper)
            case let .scan(code, image):
                Image(decorative: image, scale: 1)
                    .interpolation(.none).resizable().frame(width: 396, height: 396)
                    .padding(40).background(.white, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityElement().accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Row 9 登录二维码，有效期两分钟")
                    .accessibilityIdentifier("login.qr")
                stub(code)
            case let .confirm(invitation, _):
                VStack(spacing: 30) {
                    HStack(spacing: 24) {
                        Image(systemName: "iphone")
                        Image(systemName: "arrow.right").font(.system(size: 42))
                        Image(systemName: "tv")
                    }.font(.system(size: 82, weight: .light)).accessibilityHidden(true)
                    Text("收到登录请求").font(Cinema.heading(44))
                    Text("请核对账号、服务器和下方数字")
                        .font(.system(size: 26))
                }.frame(height: 476)
                stub(invitation.code)
            case .failed:
                Image(systemName: "qrcode.viewfinder").font(.system(size: 100))
                Text("请刷新后重试").font(Cinema.heading(40)).padding(.top, 36)
            }
        }
    }

    private func stub(_ code: TVPairCode) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.clear).frame(height: 1)
                .overlay {
                    Line().stroke(Cinema.paper.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [9, 8]))
                }
                .padding(.vertical, 30)
            HStack(spacing: 35) {
                Text("核对码").font(.system(size: 30))
                Text(code.confirmation).font(.system(size: 58, weight: .bold, design: .monospaced))
                    .tracking(6).accessibilityLabel(code.confirmation.map(String.init).joined(separator: " "))
            }
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { line in
                line.move(to: CGPoint(x: 0, y: rect.midY))
                line.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }

    private func refresh() {
        session.errorMessage = nil
        step = .preparing
        redeeming = false
        generation += 1
        focus = .manual
    }

    private func fail(_ message: String) {
        step = .failed(message)
        redeeming = false
        focus = .refresh
    }

    private func listen(_ attempt: Int) async {
        let invitation = TVPairInvitation()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(invitation.code.text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let qr = CIContext().createCGImage(output, from: output.extent) else {
            fail("二维码生成失败。")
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
                fail(TVPairError.expired.localizedDescription)
            }
        } catch {
            guard generation == attempt, !Task.isCancelled else { return }
            fail((error as? TVPairError ?? .connection).localizedDescription)
        }
    }
}
