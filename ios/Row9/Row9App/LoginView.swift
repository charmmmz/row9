import SwiftUI

struct LoginView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Step: Equatable { case choose, manual, login(URL) }
    private enum Field { case server, account, secret, visibleSecret }
    @State private var step = Step.choose
    @State private var discovery = ServerDiscovery()
    @State private var refresh = UUID()
    @State private var selected: NearbyServer?
    @State private var verifiedPreferred: URL?
    @State private var checking: NearbyServer?
    @State private var fallback: NearbyServer?
    @State private var managing = false
    @State private var removal: SavedServer?
    @State private var forget = false
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @State private var showsPassword = false
    @State private var showsTicket = false
    @State private var validationMessage: String?
    @FocusState private var field: Field?

    private var canSubmit: Bool {
        !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private var nearby: [NearbyServer] {
        discovery.nearby.filter { item in
            !sessionStore.servers.contains { $0.url == item.local || $0.url == item.preferred }
        }
    }

    var body: some View {
        GeometryReader { space in
            let compact = field != nil || space.size.height < 470
            let home = step == .choose
            VStack(spacing: 0) {
                HStack {
                    if !home {
                        Button {
                            if case .login = step, selected == nil, !address.isEmpty {
                                changeStep(.manual)
                            } else {
                                changeStep(.choose)
                            }
                        } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("返回")
                        .disabled(sessionStore.isLoading)
                    }
                    Spacer()
                    LoginAppearanceButton()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .frame(height: 56)
                ScrollView {
                    VStack(spacing: compact ? 14 : 32) {
                        Button {
                            field = nil
                            showsPassword = false
                            showsTicket = true
                        } label: {
                            LoginBrand(expanded: home && !compact, small: compact)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Row 9")
                        .accessibilityIdentifier("Row9.Ticket")
                        .accessibilityHint("查看 99 的电影票")
                        VStack(spacing: compact ? 12 : 18) {
                            switch step {
                            case .choose: chooser
                            case .manual: manual
                            case let .login(url): loginForm(url)
                            }
                            if let message = validationMessage ?? sessionStore.errorMessage {
                                ServerNotice(message: message)
                            }
                        }
                        .disabled(sessionStore.isLoading)
                    }
                    .frame(maxWidth: 394)
                    .padding(.horizontal, 26)
                    .padding(.top, compact ? 4 : 16)
                    .padding(.bottom, compact ? 16 : 60)
                    .frame(maxWidth: .infinity, minHeight: max(0, space.size.height - 56))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: step)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: compact)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .foregroundStyle(Cinema.ink)
        .tint(Cinema.accent)
        .background(Cinema.paper.ignoresSafeArea())
        .sheet(isPresented: $showsTicket) { ProjectionistTicket() }
        .onAppear {
            if let hint = sessionStore.loginHint, step == .choose {
                step = .login(hint.serverURL)
                username = hint.username
                remember = hint.remember
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { showsPassword = false }
        }
        .task(id: step == .choose && scenePhase == .active ? refresh : nil) {
            if step == .choose && scenePhase == .active { await discovery.browse() }
        }
        .task(id: checking) {
            guard let item = checking else { return }
            let matches = await item.matchesPreferred()
            guard !Task.isCancelled, checking == item else { return }
            checking = nil
            if let preferred = item.preferred, matches {
                verifiedPreferred = preferred
                open(preferred, from: item)
            }
            else { fallback = item }
        }
        .alert("未能核对外网地址", isPresented: Binding(
            get: { fallback != nil }, set: { if !$0 { fallback = nil } }
        ), presenting: fallback) { item in
            Button("使用局域网地址") {
                open(item.local, from: item)
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("无法确认 \(item.preferred?.absoluteString ?? "") 指向同一台服务器。只在信任的网络中使用 \(item.local.absoluteString)。")
        }
        .alert(forget ? "忘记这台服务器？" : "清除登录凭证？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { server in
            Button(forget ? "忘记" : "清除", role: .destructive) {
                do { try sessionStore.removeSavedLogin(server.url, forget: forget) }
                catch { validationMessage = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { server in
            Text("\(server.name) · \(ServerAddress.label(server.url))\n下次连接需要重新登录。")
        }
    }

    private var chooser: some View {
        VStack(spacing: 25) {
            if !sessionStore.servers.isEmpty {
                VStack(spacing: 2) {
                    HStack {
                        sectionTitle("已保存的服务器")
                        Spacer()
                        Button(managing ? "完成" : sessionStore.servers.count > 1 ? "全部 \(sessionStore.servers.count)" : "管理") {
                            managing.toggle()
                        }
                            .font(.subheadline.weight(.medium)).foregroundStyle(Cinema.accent)
                            .frame(minHeight: 44)
                    }
                    ForEach(sessionStore.servers.prefix(managing ? sessionStore.servers.count : 1)) { server in
                        HStack(spacing: 4) {
                            Button {
                                if server.remembered {
                                    do { try sessionStore.reconnect(server.url) }
                                    catch { validationMessage = error.localizedDescription }
                                } else { open(server.url) }
                            } label: {
                                serverRow(server.name, detail: "\(server.username) · \(ServerAddress.label(server.url))",
                                          saved: true, remembered: server.remembered)
                            }
                            if managing {
                                Menu {
                                    if server.remembered {
                                        Button("清除登录凭证", systemImage: "key.slash") {
                                            forget = false
                                            removal = server
                                        }
                                    }
                                    Button("忘记这台服务器", systemImage: "trash", role: .destructive) {
                                        forget = true
                                        removal = server
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                                }
                                .accessibilityLabel("管理\(server.name)")
                                .accessibilityIdentifier("Manage.\(server.url.absoluteString)")
                            }
                        }
                    }
                }
            }
            VStack(spacing: 2) {
                HStack {
                    sectionTitle("附近的 Row 9")
                    Spacer()
                    Button { refresh = UUID() } label: {
                        Group {
                            if discovery.searching && !nearby.isEmpty { CinemaIndicator() }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .frame(width: 44, height: 44)
                    }
                    .foregroundStyle(Cinema.quiet).accessibilityLabel("重新搜索")
                    .disabled(discovery.searching)
                }
                if nearby.isEmpty && discovery.searching {
                    CinemaLoading("正在搜索局域网")
                        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                } else if nearby.isEmpty {
                    Label(discovery.problem ??
                        (discovery.nearby.isEmpty ? "未发现服务器。请确认已连接同一网络，并在 Web 端开启局域网发现。" : "附近的服务器均已保存。"),
                          systemImage: "wifi")
                        .font(.subheadline).foregroundStyle(Cinema.quiet)
                        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
                }
                ForEach(nearby) { item in
                    Button {
                        if item.preferred == nil { open(item.local, from: item) }
                        else { checking = item }
                    } label: {
                        serverRow(item.name, detail: item.preferred.map(ServerAddress.label) ?? ServerAddress.label(item.local),
                                  busy: checking == item)
                    }
                }
            }
            Button {
                address = ""
                changeStep(.manual)
            } label: {
                Label("手动输入地址", systemImage: "keyboard")
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .overlay { Capsule().stroke(Cinema.line, lineWidth: 1) }
                    .contentShape(Capsule())
            }
            .padding(.top, 4)
        }
        .buttonStyle(.plain)
        .disabled(checking != nil)
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(Cinema.heading(21)).accessibilityAddTraits(.isHeader)
    }

    private func serverRow(_ name: String, detail: String, saved: Bool = false,
                           remembered: Bool = false, busy: Bool = false) -> some View {
        HStack(spacing: 13) {
            Image(systemName: saved ? "server.rack" : "wifi")
                .font(.title3).foregroundStyle(saved ? Cinema.accent : Cinema.quiet)
                .frame(width: 44, height: 44)
                .background(saved ? Cinema.vermilion.opacity(0.11) : Cinema.wash, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.body.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(Cinema.quiet).lineLimit(2)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if remembered { Image(systemName: "key.fill").font(.caption).foregroundStyle(Cinema.accent).accessibilityLabel("已记住凭证") }
            if busy { CinemaLoading("正在连接服务", iconOnly: true) }
            else { Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Cinema.quiet).accessibilityHidden(true) }
        }
        .frame(minHeight: 70)
        .contentShape(Rectangle())
    }

    private var manual: some View {
        Group {
            Text("手动连接").font(Cinema.heading(26)).accessibilityAddTraits(.isHeader)
            LoginRow(title: "服务器地址", symbol: "server.rack", active: field == .server) {
                TextField("服务器地址", text: $address, prompt: Text(verbatim: "https://nas.example.com:8443"))
                    .accessibilityIdentifier("Server URL")
                    .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                    .focused($field, equals: .server)
                    .submitLabel(.next).onSubmit(submitAddress)
            }
            primaryButton("继续", enabled: !address.isEmpty, action: submitAddress)
            Text("不填协议时默认使用 HTTPS。局域网地址可填写 http:// 加 IP 和端口。")
                .font(.footnote).foregroundStyle(Cinema.quiet).multilineTextAlignment(.center)
        }
    }

    private func loginForm(_ url: URL) -> some View {
        let saved = sessionStore.servers.first { $0.url == url }
        return Group {
            VStack(spacing: 2) {
                Text(selected?.name ?? saved?.name ?? "登录 Row 9")
                    .font(Cinema.heading(26)).accessibilityAddTraits(.isHeader)
                Menu {
                    if let item = selected, let verifiedPreferred, item.preferred == verifiedPreferred {
                        if url != verifiedPreferred {
                            Button("使用外网地址 \(verifiedPreferred.absoluteString)") { open(verifiedPreferred, from: item) }
                        } else {
                            Button("使用局域网地址 \(item.local.absoluteString)") { open(item.local, from: item) }
                        }
                    }
                    Button("编辑服务器地址") {
                        address = url.absoluteString
                        changeStep(.manual)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: url.scheme == "https" ? "lock" : "lock.open")
                        Text(verbatim: url.absoluteString).multilineTextAlignment(.center)
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.subheadline).foregroundStyle(Cinema.quiet)
                    .frame(minHeight: 44)
                }
                if url.scheme == "http" {
                    Text("HTTP 连接未加密，仅在可信网络下登录。")
                        .font(.footnote).foregroundStyle(Cinema.accent)
                        .multilineTextAlignment(.center)
                }
            }
            VStack(spacing: 0) {
                LoginRow(title: username.isEmpty ? nil : "用户名", symbol: "person", active: field == .account) {
                    TextField("用户名", text: $username)
                        .accessibilityIdentifier("Username")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textContentType(.username).focused($field, equals: .account)
                        .submitLabel(.next).onSubmit { field = showsPassword ? .visibleSecret : .secret }
                }
                passwordRow
            }
            Toggle("记住登录凭证", isOn: $remember)
                .font(.subheadline).tint(Cinema.vermilion)
            primaryButton("登录", enabled: canSubmit, action: signIn).accessibilityIdentifier("Sign In")
            if field == nil && sessionStore.errorMessage == nil {
                Text(remember ? "凭证存入本机钥匙串，连接支持的服务器时自动续期。" : "仅记住服务器和用户名，下次需要重新登录。")
                    .foregroundStyle(Cinema.quiet).multilineTextAlignment(.center).font(.footnote)
            }
        }
    }

    private func primaryButton(_ title: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                if sessionStore.isLoading { CinemaLoading("正在登录", iconOnly: true, tint: Cinema.paper) }
                else { Text(title); Image(systemName: "arrow.right").accessibilityHidden(true) }
            }
            .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Cinema.paper).background(Cinema.ink, in: Capsule())
        }
        .buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.6)
    }

    private var passwordRow: some View {
        let editing = field == .secret || field == .visibleSecret
        return LoginRow(title: password.isEmpty ? nil : "密码", symbol: "lock", active: editing) {
            // Keep the secure field mounted so AutoFill doesn't interpret revealing it as submission.
            ZStack {
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .focused($field, equals: .secret)
                    .accessibilityIdentifier("Password")
                    .opacity(showsPassword ? 0 : 1)
                TextField("密码", text: $password)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($field, equals: .visibleSecret)
                    .accessibilityIdentifier("Password")
                    .opacity(showsPassword ? 1 : 0)
            }
            .submitLabel(.go).onSubmit(signIn)
            .padding(.trailing, 44)
        }
        .overlay(alignment: .trailing) {
            Button {
                showsPassword.toggle()
                if editing { field = showsPassword ? .visibleSecret : .secret }
            } label: {
                Image(systemName: showsPassword ? "eye.slash" : "eye")
                    .foregroundStyle(Cinema.quiet)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
        }
    }

    private func changeStep(_ destination: Step) {
        field = nil
        password = ""
        showsPassword = false
        validationMessage = nil
        sessionStore.errorMessage = nil
        selected = nil
        if destination == .choose {
            address = ""
            verifiedPreferred = nil
        }
        step = destination
    }

    private func open(_ url: URL, from item: NearbyServer? = nil) {
        let saved = sessionStore.servers.first { $0.url == url }
        changeStep(.login(url))
        selected = item
        username = saved?.username ?? ""
        remember = saved?.remembered ?? true
    }

    private func submitAddress() {
        guard let url = ServerAddress.parse(address) else {
            validationMessage = "请输入有效的 HTTP 或 HTTPS 地址，不含账号、密码或查询参数。"
            return
        }
        open(url)
    }

    private func signIn() {
        guard case let .login(url) = step, canSubmit, !sessionStore.isLoading else { return }
        field = nil
        validationMessage = nil
        showsPassword = false
        let name = selected?.name ?? sessionStore.servers.first { $0.url == url }?.name
        Task {
            await sessionStore.login(
                serverURL: url,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password, name: name, remember: remember
            )
        }
    }
}

private struct LoginBrand: View {
    let expanded: Bool
    let small: Bool

    var body: some View {
        let height: CGFloat = small ? 33 : 49
        let portrait: CGFloat = expanded ? 114 : height
        ZStack {
            ZStack {
                Circle().fill(Cinema.vermilion).frame(width: 102, height: 102)
                ZStack {
                    Ellipse().stroke(Cinema.accent.opacity(0.72), lineWidth: 1)
                    Circle().fill(Cinema.accent).frame(width: 7, height: 7).offset(x: 91, y: -5)
                    Circle().fill(Cinema.accent).frame(width: 4, height: 4).offset(x: -80, y: 10)
                }
                .frame(width: 190, height: 38)
                .rotationEffect(.degrees(-17))
                Image(systemName: "sparkle").font(.caption).offset(x: -65, y: -36)
                Image(systemName: "sparkle").font(.system(size: 8)).offset(x: 65, y: 34)
            }
            .foregroundStyle(Cinema.accent)
            .scaleEffect(expanded ? 1 : 0.2)
            .opacity(expanded ? 1 : 0)
            .offset(y: expanded ? -28 : 0)
            Image("Row9Portrait").resizable().scaledToFit()
                .frame(width: portrait, height: portrait)
                .offset(x: expanded ? 0 : -height * 1.16, y: expanded ? -25 : 0)
            // Reuse the original lettering while the portrait moves alongside it.
            CinemaLettering(height: height)
                .offset(x: expanded ? 0 : height * 0.52, y: expanded ? 60 : 0)
        }
        .frame(width: 212, height: expanded ? 170 : max(44, height))
        .contentShape(Rectangle())
    }
}

private struct LoginRow<Content: View>: View {
    let title: LocalizedStringKey?
    let symbol: String
    let active: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(active ? Cinema.accent : Cinema.quiet)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Cinema.quiet)
                        .accessibilityHidden(true)
                }
                content
            }
        }
        .frame(minHeight: 60)
        .overlay(alignment: .bottom) {
            Rectangle().fill(active ? Cinema.accent : Cinema.line).frame(height: 1)
        }
    }
}

private struct LoginAppearanceButton: View {
    var body: some View {
        AppearanceButton()
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .tint(Cinema.ink)
    }
}

private struct ProjectionistTicket: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    CinemaWordmark(height: 30)
                    Spacer()
                    Text("ADMIT ONE").font(.caption.monospaced())
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("关闭")
                }
                Divider()
                Image("Row9Horizon")
                    .resizable().scaledToFit()
                    .frame(maxWidth: 352)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text("放映员 99").font(Cinema.heading(24))
                Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(height: 1).foregroundStyle(Cinema.quiet)
                HStack {
                    seatNumber("排号 · ROW")
                    Divider()
                    seatNumber("座位 · SEAT")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("第 9 排，第 9 座")
            }
            .padding(22)
        }
        .foregroundStyle(Cinema.ink)
        .background(Cinema.paper)
        .presentationDetents([.height(505), .large])
    }

    private func seatNumber(_ label: LocalizedStringKey) -> some View {
        VStack(spacing: 4) {
            Text(label).font(.caption.monospaced())
            Text("09").font(.system(.largeTitle, design: .serif, weight: .bold))
                .foregroundStyle(Cinema.accent)
        }
        .frame(maxWidth: .infinity)
    }
}

#Preview {
    LoginView()
        .environment(SessionStore(credentialStore: VolatileCredentialStore()))
}
