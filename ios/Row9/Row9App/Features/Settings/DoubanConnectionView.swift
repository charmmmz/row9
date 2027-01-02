import SwiftUI

struct DoubanConnectionState: Decodable, Sendable {
    let state: String
    let connection, attempt, screen: String?
}

struct DoubanConnectionView: View {
    let api: NastoolAPIClient
    var settings = false
    var changed: (String?) -> Void = { _ in }
    @State private var value: DoubanConnectionState?
    @State private var failure: String?
    @State private var showing = false
    @State private var disconnecting = false
    @State private var busy = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let failure {
                ServerNotice(message: failure) { await status() }
            } else if let value {
                if value.connection != nil {
                    if settings {
                        HStack {
                            Label("已连接", systemImage: "checkmark.circle")
                            Spacer()
                            Button(busy ? "正在断开…" : "断开连接") { disconnecting = true }
                                .disabled(busy).frame(minHeight: 44)
                        }
                    }
                } else if value.state == "disabled" {
                    Text("服务端未启用豆瓣扫码连接").foregroundStyle(Cinema.quiet)
                } else {
                    Button("连接豆瓣", systemImage: "qrcode") { showing = true }
                        .frame(minHeight: 44).accessibilityIdentifier("douban.connect")
                }
            } else {
                CinemaLoading("正在检查豆瓣连接")
            }
        }
        .font(.subheadline)
        .tint(Cinema.accent)
        .task { await status() }
        .onChange(of: scenePhase) {
            if scenePhase == .active && !showing && !busy { Task { await status() } }
        }
        .confirmationDialog("清除服务器上的豆瓣登录状态？票根和已同步的评分会保留。",
                            isPresented: $disconnecting, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) {
                if let connection = value?.connection { Task { await status(disconnect: connection) } }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showing) {
            DoubanLoginSheet(api: api) { result in
                value = result
                changed(result.connection)
                showing = false
            }
            .presentationDetents([.large])
        }
    }

    private func status(disconnect: String? = nil) async {
        guard !busy else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let result: DoubanConnectionState = try await api.companion("activity/watched/douban",
                body: disconnect.map { ["action": "disconnect", "connection": $0] })
            guard !Task.isCancelled else { return }
            value = result
            changed(result.connection)
        } catch {
            guard !Task.isCancelled else { return }
            changed(nil)
            failure = error.displayMessage
        }
    }
}

private struct DoubanLoginSheet: View {
    let api: NastoolAPIClient
    let connected: (DoubanConnectionState) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var state = "starting"
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var revision = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if let failure {
                    ServerNotice(message: failure) { revision += 1 }
                } else if state == "scan", let image, phase == .active {
                    Text("请用豆瓣 App 扫码，确认登录你的 Row 9 服务器。请勿转发此页面。")
                        .font(.subheadline).foregroundStyle(Cinema.quiet)
                    Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                        .clipShape(.rect(cornerRadius: 16)).privacySensitive()
                        .accessibilityLabel("豆瓣官方扫码登录页")
                    Text("accounts.douban.com · 只连接当前观看账号").font(.caption).foregroundStyle(Cinema.quiet)
                } else {
                    CinemaLoading(state == "confirm" ? "请在手机上确认登录" :
                        state == "checking" ? "正在验证登录状态" : "正在打开豆瓣登录页")
                }
            }
            .padding(20).frame(maxWidth: 620)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Cinema.paper)
            .navigationTitle("连接豆瓣").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .task(id: revision) { await login() }
        }
    }

    private func login() async {
        let endpoint = "activity/watched/douban"
        var attempt: String?
        state = "starting"
        failure = nil
        image = nil
        defer {
            if let attempt {
                Task {
                    let _: DoubanConnectionState? = try? await api.companion(endpoint,
                        body: ["action": "cancel", "attempt": attempt])
                }
            }
        }
        do {
            while !Task.isCancelled {
                let body = attempt.map { ["action": "poll", "attempt": $0] } ?? ["action": "start"]
                let result: DoubanConnectionState = try await api.companion(endpoint, body: body)
                attempt = result.attempt ?? attempt
                try Task.checkCancellation()
                state = result.state
                if result.connection != nil {
                    attempt = nil
                    connected(result)
                    return
                }
                guard attempt != nil, ["scan", "starting", "checking", "confirm"].contains(result.state)
                else { failure = "扫码已结束，请重试"; return }
                if result.state == "scan", image == nil {
                    guard let encoded = result.screen, let data = Data(base64Encoded: encoded),
                          let screenshot = UIImage(data: data) else { failure = "二维码加载失败"; return }
                    image = screenshot
                }
                try await Task.sleep(for: .seconds(2))
            }
        } catch {
            if !Task.isCancelled { failure = error.displayMessage }
        }
    }
}

struct PersonalDoubanLibrary: Decodable, Sendable {
    struct Card: Decodable, Sendable, Identifiable {
        let id, title, image, date: String
    }
    let version: Int
    let account: String?
    let wishes, ratings, more: Bool
    let updated: TimeInterval?
    let items: [Card]

    func settings(connection: String, wishes: Bool? = nil, ratings: Bool? = nil) -> [String: any Sendable] {
        ["action": "settings", "connection": connection, "version": version,
         "wishes": wishes ?? self.wishes, "ratings": ratings ?? self.ratings]
    }
}

struct PersonalDoubanView: View {
    let session: CompanionSession
    @State private var connection: String?
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DoubanConnectionView(api: session.api, settings: true) { value in
                if connection != nil && value == nil { session.changed() }
                connection = value
            }
            .id(revision)
            if let connection {
                DoubanShelfView(session: session, link: connection) {
                    self.connection = nil
                    revision += 1
                }.id(connection)
            }
        }
    }
}

private struct DoubanShelfView: View {
    let session: CompanionSession
    let link: String
    let reload: () -> Void
    private let endpoint = "activity/watched/douban/library"
    private enum Operation: Equatable {
        case load, settings, refresh, more, open(String)
    }
    @State private var library: PersonalDoubanLibrary?
    @State private var busy: Operation?
    @State private var failure: String?
    @State private var failed: String?
    @State private var film: CompanionFilm?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let library {
                if let account = library.account {
                    Text(account).font(.subheadline).foregroundStyle(Cinema.quiet)
                }
                Toggle("同步想看", isOn: Binding(
                    get: { library.wishes },
                    set: { enabled in Task { await update(.settings, wishes: enabled) } }
                )).accessibilityIdentifier("douban.wishes")
                Text("仅自己可见，不会自动订阅或下载。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
                Toggle("读取我的评分", isOn: Binding(
                    get: { library.ratings },
                    set: { enabled in Task { await update(.settings, ratings: enabled) } }
                )).accessibilityIdentifier("douban.ratings")
                Text("打开最新票根时读取豆瓣评分，保留手动评分和短评。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }
            if busy == .load || busy == .settings {
                CinemaLoading(busy == .settings ? "正在保存设置" : "正在读取同步设置")
            } else if let failure, failed == nil {
                ServerNotice(message: failure) { reload() }
            }
            if let library, library.wishes {
                Divider()
                HStack {
                    Text("我的想看").font(.headline)
                    if let time = library.updated {
                        Text(Date(timeIntervalSince1970: time), format: .dateTime.month().day()
                            .hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "zh_CN")))
                            .font(.caption).foregroundStyle(Cinema.quiet)
                    }
                    Spacer()
                    Button(busy == .refresh ? "刷新中…" : "刷新", systemImage: "arrow.clockwise") {
                        Task { await update(.refresh) }
                    }.font(.subheadline).frame(minHeight: 44)
                }
                ForEach(library.items) { card in
                    wishRow(card)
                }
                if library.more {
                    Button(busy == .more ? "载入中…" : "载入更多") { Task { await update(.more) } }
                        .frame(minHeight: 44)
                } else if library.items.isEmpty && busy == nil && failure == nil {
                    Text("暂时没有想看的影片").font(.subheadline).foregroundStyle(Cinema.quiet)
                }
            }
        }
        .tint(Cinema.accent)
        .disabled(busy != nil)
        .task { if library == nil { await update(.load) } }
        .sheet(item: $film) { MovieSheet(session: session, film: $0) }
    }

    @ViewBuilder private func wishRow(_ card: PersonalDoubanLibrary.Card) -> some View {
        Button {
            Task { await update(.open(card.id)) }
        } label: {
            HStack(spacing: 12) {
                HomeAuthenticatedRemoteImage(path: card.image.filmText, baseURL: session.api.baseURL, api: session.api)
                    .frame(width: 46, height: 68).clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 5) {
                    Text(card.title).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(Cinema.ink)
                    if !card.date.isEmpty { Text("\(card.date) 想看").font(.caption).foregroundStyle(Cinema.quiet) }
                }
                Spacer(minLength: 0)
                if busy == .open(card.id) {
                    Text("正在打开…").font(.caption)
                } else {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Cinema.quiet)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("douban.wish.\(card.id)")
        if let failure, failed == card.id, let url = URL(string: "https://movie.douban.com/subject/\(card.id)/") {
            HStack {
                Text(failure).foregroundStyle(Cinema.quiet)
                Link("豆瓣", destination: url)
            }.font(.footnote)
        }
    }

    private func update(_ operation: Operation, wishes: Bool? = nil, ratings: Bool? = nil) async {
        guard busy == nil else { return }
        busy = operation
        failure = nil
        failed = nil
        defer { busy = nil }
        do {
            let body: [String: any Sendable]?
            switch operation {
            case .open(let id):
                let result: CompanionFilm = try await session.api.companion(endpoint + "/" + id)
                if !Task.isCancelled { film = result }
                return
            case .load:
                body = nil
            case .settings:
                guard let library else { return }
                body = library.settings(connection: link, wishes: wishes, ratings: ratings)
            case .refresh, .more:
                guard let library else { return }
                body = ["action": operation == .more ? "more" : "refresh", "version": library.version, "connection": link]
            }
            let value: PersonalDoubanLibrary = try await session.api.companion(endpoint, body: body)
            guard !Task.isCancelled else { return }
            library = value
            if operation == .settings { session.changed() }
            if value.wishes && (wishes == true || (operation == .load &&
                Date().timeIntervalSince1970 - (value.updated ?? 0) >= 6 * 3600)) {
                busy = nil
                await update(.refresh)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if case .open(let id) = operation { failed = id }
            failure = error.displayMessage
        }
    }
}
