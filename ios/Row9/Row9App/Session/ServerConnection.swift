import SwiftUI

enum ServerConnectionIssue: Equatable {
    case offline, timeout, interrupted, unreachable, secureConnection, unavailable

    init?(_ error: Error) {
        switch error {
        case let url as URLError:
            switch url.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: self = .offline
            case .timedOut: self = .timeout
            case .networkConnectionLost: self = .interrupted
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: self = .unreachable
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: self = .secureConnection
            default: return nil
            }
        case NastoolAPIError.httpStatus(408), NastoolAPIError.httpStatus(504): self = .timeout
        case NastoolAPIError.httpStatus(502), NastoolAPIError.httpStatus(503): self = .unavailable
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .offline: "网络未连接"
        case .timeout: "连接超时"
        case .interrupted: "连接已中断"
        case .unreachable: "无法连接服务器"
        case .secureConnection: "无法建立安全连接"
        case .unavailable: "服务暂时不可用"
        }
    }

    var hint: String {
        switch self {
        case .offline: "请检查 Wi-Fi 或蜂窝网络。"
        case .timeout: "服务器响应较慢，请稍后重试。"
        case .interrupted: "请在网络恢复后重新连接。"
        case .unreachable: "请检查网络，并确认服务器正在运行。"
        case .secureConnection: "请检查服务器地址和 HTTPS 证书。"
        case .unavailable: "请稍后重试，或检查服务器状态。"
        }
    }

    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .timeout: "clock"
        case .secureConnection: "lock.trianglebadge.exclamationmark"
        default: "network.slash"
        }
    }
}

extension Error {
    var listMessage: String {
        guard let issue = ServerConnectionIssue(self), issue != .secureConnection else { return displayMessage }
        return issue.title
    }

    var isRequestCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }

    var displayMessage: String {
        if let issue = ServerConnectionIssue(self) { return "\(issue.title)。\(issue.hint)" }
        switch self as any Error {
        case NastoolAPIError.invalidBaseURL: return "服务器地址无效，请检查后重试。"
        case NastoolAPIError.invalidResponse, is DecodingError: return "无法读取服务器返回的内容，请检查服务器地址。"
        case NastoolAPIError.httpStatus(401): return "未通过身份验证，请检查账号和密码。"
        case NastoolAPIError.httpStatus(403): return "当前账号没有访问权限。"
        case NastoolAPIError.httpStatus(404): return "找不到服务，请检查服务器地址。"
        case NastoolAPIError.httpStatus: return "服务器暂时无法完成请求，请稍后重试。"
        default: return localizedDescription
        }
    }
}

#if os(iOS)
struct ServerUnavailableView: View {
    let issue: ServerConnectionIssue
    @Environment(CompanionSession.self) private var companion
    @Environment(SessionStore.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var switchFailed = false

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    ConnectionTicket(symbol: issue.symbol)
                        .frame(maxWidth: space.size.height < 420 ? 158 : 244)
                        .padding(.bottom, 30)
                    Text(issue.title)
                        .font(Cinema.heading(28))
                        .accessibilityAddTraits(.isHeader)
                    Text(issue.hint)
                        .font(.subheadline)
                        .foregroundStyle(Cinema.quiet)
                        .padding(.top, 10)
                    if let url = session.credentials?.serverURL {
                        Label(ServerAddress.label(url), systemImage: "server.rack")
                            .font(.footnote.monospaced())
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(Cinema.quiet)
                            .padding(.top, 14)
                    }
                    Button {
                        Task {
                            guard !companion.isConnecting else { return }
                            await companion.connect()
                        }
                    } label: {
                        Group {
                            if companion.isConnecting {
                                CinemaLoading("正在连接服务器", iconOnly: true, tint: Cinema.paper)
                            } else {
                                Label("重新连接", systemImage: "arrow.clockwise")
                            }
                        }
                        .font(.headline)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 230, minHeight: 50)
                        .foregroundStyle(Cinema.paper)
                        .background(Cinema.ink, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(companion.isConnecting)
                    .padding(.top, 30)
                    Button {
                        do { try session.disconnect() }
                        catch { switchFailed = true }
                    } label: {
                        Text("切换服务器").font(.subheadline.weight(.medium))
                            .foregroundStyle(Cinema.accent).frame(minHeight: 44)
                    }
                    .padding(.top, 6)
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(Cinema.ink)
                .frame(maxWidth: typeSize.isAccessibilitySize ? 540 : 390)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Cinema.paper)
        }
        .alert("无法切换服务器", isPresented: $switchFailed) {
            Button("好", role: .cancel) {}
        } message: { Text("未能更新钥匙串，请解锁设备后重试。") }
    }
}

private struct ConnectionTicket: View {
    let symbol: String

    var body: some View {
        Color.clear.aspectRatio(2.16, contentMode: .fit)
            .overlay {
                GeometryReader { area in
                    let fold = area.size.width * 0.76
                    HStack(spacing: 0) {
                        Image("Row9Horizon").resizable().scaledToFill()
                            .frame(width: fold, height: area.size.height)
                            .clipped()
                        Image(systemName: symbol)
                            .font(.system(size: area.size.width * 0.10, weight: .medium))
                            .foregroundStyle(Cinema.accent)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Cinema.surface)
                    }
                    .modifier(PerforatedPaper(vertical: true, fold: fold, radius: area.size.width * 0.035))
                }
            }
            .accessibilityHidden(true)
    }
}

struct ServerNotice: View {
    let message: String
    var retry: (@MainActor () async -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(Cinema.accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Cinema.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                Button { Task { await retry() } } label: {
                    Text("重试").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, retry == nil ? 12 : 4)
        .background(Cinema.wash, in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
