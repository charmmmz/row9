import SwiftUI

struct TVManualLogin: View {
    let showQR: () -> Void
    @Environment(SessionStore.self) private var session
    @State private var discovery = ServerDiscovery()
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @State private var scan = 0
    @State private var check: NearbyServer?
    @State private var note: String?
    @State private var forgetting: SavedServer?
    @FocusState private var savedFocus: URL?
    @FocusState private var field: Field?
    private enum Field { case address, username, password, remember, login, scan }

    private var url: URL? { ServerAddress.parse(address) }

    var body: some View {
        TVLoginSurface(form: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 26) {
                    CinemaLettering(height: 72)
                    Rectangle().fill(.white.opacity(0.22)).frame(width: 1.5, height: 41).padding(.horizontal, 4)
                    Text("手动登录").font(Cinema.heading(48))
                    Spacer()
                    Button("扫码登录", systemImage: "qrcode.viewfinder", action: showQR)
                        .focused($field, equals: .scan).accessibilityIdentifier("login.switch")
                }
                HStack(alignment: .top, spacing: 145) {
                    servers.frame(width: 705, alignment: .leading)
                    VStack(alignment: .leading, spacing: 31) {
                        Text("账号").font(Cinema.heading(48))
                        formFields
                    }.frame(width: 784, alignment: .leading).focusSection()
                }
                .padding(.top, 104).frame(maxWidth: .infinity, alignment: .center)
                Spacer(minLength: 0)
            }
            .disabled(session.isLoading)
        }
        .onChange(of: address) {
            password = ""
            note = nil
            if check?.local != url { check = nil }
        }
        .onChange(of: username) { password = "" }
        .tvVerticalMove { direction in
            if field == .password && direction == .down { return { field = .remember } }
            if (field == .login || field == .remember) && direction == .up { return { field = .password } }
            return nil
        }
        .task(id: scan) { await discovery.browse() }
        .confirmationDialog("忘记\(forgetting?.name ?? "此服务器")？",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { server in
            Button("确认忘记", role: .destructive) { forget(server) }
            Button("取消", role: .cancel) {}
        } message: { server in
            Text("只移除这台 Apple TV 上的地址、用户名和登录信息。\n\(server.url.absoluteString)")
        }
        .onAppear {
            let hint = session.loginHint
            address = hint?.serverURL.absoluteString ?? session.servers.first?.url.absoluteString ?? ""
            username = hint?.username ?? session.servers.first?.username ?? ""
            remember = hint?.remember ?? true
            if let url, session.servers.contains(where: { $0.url == url }) {
                savedFocus = url
            } else {
                field = .address
            }
        }
    }

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 24) {
            entry("服务器地址", id: .address, icon: "link", value: $address)
            entry("用户名", id: .username, icon: "person", value: $username)
            entry("密码", id: .password, icon: "lock", value: $password)
            HStack(spacing: 20) {
                Button { remember.toggle() } label: {
                    Label(remember ? "保持登录" : "仅本次登录",
                          systemImage: remember ? "checkmark.circle.fill" : "circle")
                }
                .focused($field, equals: .remember)
                .accessibilityIdentifier("login.remember")
                .accessibilityValue(remember ? "已开启" : "已关闭")
                .accessibilityHint("按确定切换是否在这台 Apple TV 上保持登录")
                Spacer()
                Button(action: login) {
                    if session.isLoading {
                        CinemaLoading("正在登录")
                    } else {
                        HStack(spacing: 19) {
                            Text("登录")
                            Image(systemName: "arrow.right").font(.system(size: 26, weight: .semibold))
                        }.frame(minWidth: 118)
                    }
                }
                .background(Cinema.vermilion.opacity(0.22), in: .capsule)
                .focused($field, equals: .login)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          password.isEmpty || address.isEmpty || session.isLoading)
                .accessibilityIdentifier("login")
            }.padding(.top, 13)
            if let error = note ?? session.errorMessage {
                Text(error).font(.system(size: 26)).lineLimit(3).foregroundStyle(Cinema.accent)
            } else if url?.scheme == "http" {
                Text("当前连接未加密，仅在可信局域网中使用。").foregroundStyle(Cinema.accent).font(.system(size: 26))
            }
        }
    }

    private func login() {
        guard let url else { note = "请输入有效的服务器地址。"; return }
        note = nil
        Task {
            guard !session.isLoading else { return }
            await session.login(serverURL: url, username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                password: password, remember: remember)
        }
    }

    private func entry(_ title: String, id: Field, icon: String, value: Binding<String>) -> some View {
        let focused = field == id
        return Group {
            if id == .password {
                SecureField("", text: value).textContentType(.password)
            } else if id == .address {
                TextField("", text: value).keyboardType(.URL).textContentType(.URL)
            } else {
                TextField("", text: value).textContentType(.username)
            }
        }
        .focused($field, equals: id)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id == .password ? "password" : id == .username ? "username" : "address")
        .font(.system(size: 32, weight: .medium))
        .background(.white.opacity(focused ? 0 : 0.105), in: .capsule)
        .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0 : 0.13), lineWidth: 1.5))
        .overlay(alignment: .leading) {
            if value.wrappedValue.isEmpty {
                HStack(spacing: 20) {
                    Image(systemName: icon).font(.system(size: 29, weight: .medium)).frame(width: 39)
                    Text(title).font(.system(size: 31, weight: .medium))
                }
                .foregroundStyle(focused ? Cinema.paper.opacity(0.84) : Cinema.ink.opacity(0.76))
                .padding(.leading, 28).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(height: 80)
    }

    private var servers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !session.servers.isEmpty {
                    HStack {
                        Text("已保存").font(Cinema.heading(43))
                        Spacer()
                        if savedFocus != nil {
                            Text("长按管理").font(.system(size: 24)).foregroundStyle(Cinema.quiet)
                        }
                    }.padding(.bottom, 9)
                    ForEach(Array(session.servers.enumerated()), id: \.element.id) { index, server in
                        serverButton(server.name, url: server.url, user: server.username) {
                            check = nil
                            fill(server.url, user: server.username)
                        }
                        .focused($savedFocus, equals: server.url)
                        .accessibilityIdentifier("login.saved.\(index)")
                        .accessibilityHint("长按管理这台电视上的记录")
                        .contextMenu {
                            Button("忘记此服务器", systemImage: "trash", role: .destructive) { forgetting = server }
                        }
                    }
                }
                Text("附近的服务器").font(Cinema.heading(43))
                    .padding(.top, session.servers.isEmpty ? 0 : 28).padding(.bottom, 9)
                ForEach(discovery.nearby) { server in
                    serverButton(server.name, url: server.local, user: nil) {
                        check = server
                        let known = session.servers.first { $0.url == server.local }
                        fill(server.local, user: known?.username ?? "")
                    }.accessibilityIdentifier("login.nearby." + server.id)
                    if server == check, let preferred = server.preferred {
                        Button("改用 \(ServerAddress.label(preferred))") {
                            Task {
                                let matches = await server.matchesPreferred()
                                guard check == server, url == server.local, !session.isLoading else { return }
                                if matches { fill(preferred, user: username) }
                                else { note = "无法核对服务器地址，请确认后手动输入。" }
                            }
                        }.buttonStyle(TVButton())
                    }
                }
                if discovery.searching {
                    CinemaLoading("正在查找附近的服务器")
                } else {
                    if let problem = discovery.problem {
                        Text(problem).font(.system(size: 26)).foregroundStyle(Cinema.quiet)
                    } else if discovery.nearby.isEmpty {
                        Text("暂未发现附近的 Row 9").font(.system(size: 30)).foregroundStyle(Cinema.quiet)
                    }
                    Button("重新查找", systemImage: "arrow.clockwise") { scan += 1 }
                        .padding(.top, 13).accessibilityIdentifier("login.rescan")
                }
            }.padding(.vertical, 5)
        }.focusSection()
    }

    private func serverButton(_ name: String, url endpoint: URL, user: String?,
                              action: @escaping () -> Void) -> some View {
        let selected = url == endpoint
        return Button(action: action) {
            HStack(spacing: 23) {
                Image(systemName: user == nil ? "network" : "externaldrive")
                    .font(.system(size: 34, weight: .medium)).frame(width: 48)
                VStack(alignment: .leading, spacing: 7) {
                    Text(name).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                    Text(endpoint.absoluteString).font(.system(size: 24)).opacity(0.73)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Cinema.vermilion)
                }
            }.padding(.horizontal, 26).frame(height: 108)
        }
        .buttonStyle(TVDetailLink())
        .background(selected ? Cinema.accent.opacity(0.18) : .white.opacity(0.086), in: .rect(cornerRadius: 15))
        .accessibilityLabel(filmLine(name, user, endpoint.absoluteString))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func forget(_ server: SavedServer) {
        guard !session.isLoading, let index = session.servers.firstIndex(where: { $0.id == server.id }) else { return }
        do {
            try session.removeSavedLogin(server.url, forget: true)
            if url == server.url {
                check = nil
                password = ""
                username = ""
                note = nil
                session.errorMessage = nil
                address = ""
            }
            if session.servers.isEmpty { field = .address }
            else { savedFocus = session.servers[min(index, session.servers.count - 1)].url }
        } catch {
            note = "未能移除这台电视上的记录，请重试。"
        }
    }

    private func fill(_ endpoint: URL, user: String) {
        password = ""
        address = endpoint.absoluteString
        username = user
        note = nil
        session.errorMessage = nil
        field = user.isEmpty ? .username : .password
    }
}
