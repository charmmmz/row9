import SwiftUI

struct WishRule: Decodable, Equatable {
    var target, fallback, library: String
    var source, hdr, audio: [String]

    var payload: [String: any Sendable] {
        ["target": target, "fallback": fallback, "library": library, "source": source, "hdr": hdr, "audio": audio]
    }
}

struct WishPreferences: Decodable, Equatable {
    var enabled: Bool
    var film, tv: WishRule

    var payload: [String: any Sendable] {
        ["enabled": enabled, "film": film.payload, "tv": tv.payload]
    }
}

struct WishSettings: Decodable {
    struct Choices: Decodable {
        let source, hdr, audio: [String]
    }
    let preferences: WishPreferences
    let choices: Choices
    let configured: Bool
    let revision, warning, interval, days: String

    func saveRequest(_ draft: WishPreferences) -> [String: any Sendable] {
        ["action": "save", "confirm": true, "revision": revision, "preferences": draft.payload]
    }
}

struct WishSample: Decodable {
    struct Edition: Decodable, Identifiable {
        let title, details, size: String
        let chosen: Bool
        var id: String { title }
    }
    let items: [Edition]
    let title, reason, status: String
}

struct DoubanWishView: View {
    let api: NastoolAPIClient
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var saved: WishSettings?
    @State private var draft: WishPreferences?
    @State private var film = true
    @State private var busy = false
    @State private var failure: String?
    @State private var confirmDismiss = false
    @State private var didSave = false

    private var changed: Bool { draft != saved?.preferences }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let failure {
                        Text(failure).foregroundStyle(Cinema.accent)
                        Button("重新读取") { Task { await load() } }.disabled(busy)
                    }
                    if let saved, let edit = Binding($draft) {
                        Toggle("想看自动追更", isOn: edit.enabled)
                            .font(Cinema.heading(27)).tint(Cinema.accent)
                        summary(saved)
                        ViewThatFits(in: .horizontal) {
                            if !typeSize.isAccessibilitySize {
                                HStack(alignment: .top, spacing: 28) {
                                    fields(edit, saved.choices).frame(minWidth: 340)
                                    sample(edit).frame(minWidth: 285)
                                }
                            }
                            VStack(alignment: .leading, spacing: 24) {
                                fields(edit, saved.choices)
                                sample(edit)
                            }
                        }
                    } else if busy {
                        CinemaLoading("正在读取想看偏好")
                    }
                }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading).disabled(busy)
            }
            .background(Cinema.paper).foregroundStyle(Cinema.ink)
            .navigationTitle("豆瓣").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if changed { confirmDismiss = true } else { dismiss() }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("还原") { draft = saved?.preferences; didSave = false }
                        .disabled(busy || !changed)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(didSave && !changed ? "已保存" : "保存偏好") {
                        Task { await save() }
                    }.disabled(busy || saved == nil || (!changed && saved?.configured == true))
                }
            }
            .confirmationDialog("放弃未保存的想看偏好？", isPresented: $confirmDismiss, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive) { dismiss() }
            }
        }
        .interactiveDismissDisabled(changed || busy).tint(Cinema.accent)
        .task { if saved == nil { await load() } }
    }

    private func summary(_ snapshot: WishSettings) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !snapshot.interval.isEmpty && !snapshot.days.isEmpty {
                let frequency = snapshot.interval == "1" ? "每小时" : "每 \(snapshot.interval) 小时"
                Label("\(frequency)检查近 \(snapshot.days) 天的想看记录", systemImage: "clock")
            }
            Text("仅应用于新增共享追更。开启后会自动搜索并下载，关闭后仅记录。")
            if !snapshot.warning.isEmpty { Text(snapshot.warning).foregroundStyle(Cinema.accent) }
        }.font(.footnote).foregroundStyle(Cinema.quiet)
    }

    private func fields(_ edit: Binding<WishPreferences>, _ choices: WishSettings.Choices) -> some View {
        VStack(spacing: 14) {
            Picker("媒体类型", selection: $film) {
                Text("电影").tag(true)
                Text("剧集").tag(false)
            }.pickerStyle(.segmented)
            WishConditions(rule: film ? edit.film : edit.tv, choices: choices)
        }
    }

    private func sample(_ edit: Binding<WishPreferences>) -> some View {
        WishPreview(api: api, preferences: edit.wrappedValue, film: film)
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let response: WishSettings = try await api.companion("douban-wish")
            try Task.checkCancellation()
            saved = response
            draft = response.preferences
            failure = nil
            didSave = false
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func save() async {
        guard !busy, let draft, let snapshot = saved else { return }
        busy = true
        defer { busy = false }
        do {
            let response: WishSettings = try await api.companion("douban-wish", body: snapshot.saveRequest(draft))
            try Task.checkCancellation()
            saved = response
            self.draft = response.preferences
            failure = nil
            didSave = true
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

private struct WishConditions: View {
    @Binding var rule: WishRule
    let choices: WishSettings.Choices

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            option("目标分辨率", $rule.target, [("2160", "4K"), ("1080", "1080p"), ("0", "不限")])
            if rule.target != "0" {
                option(rule.target == "2160" ? "没有 4K 时" : "没有 1080p 时", $rule.fallback,
                       [("wait", "继续等待"), ("lower", rule.target == "2160" ? "接受 1080p" : "接受 720p")])
            }
            option("已入库作品", $rule.library, [("skip", "跳过"), ("upgrade", "升级到更高分辨率")])
            if rule.library == "upgrade" {
                Text("原画质未知时跳过，剧集优先补缺。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }
            Divider()
            Text("版本偏好").font(Cinema.heading(22))
            Text("可多选，未命中也能下载").font(.footnote).foregroundStyle(Cinema.quiet)
            category("片源", $rule.source, choices.source)
            category("动态范围", $rule.hdr, choices.hdr)
            category("音轨", $rule.audio, choices.audio)
        }.font(.subheadline)
    }

    private func option(_ label: String, _ value: Binding<String>, _ items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
            Picker(label, selection: value) {
                ForEach(items, id: \.0) { pair in Text(pair.1).tag(pair.0) }
            }.pickerStyle(.segmented)
        }
    }

    private func category(_ label: String, _ values: Binding<[String]>, _ options: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { buttons(values, options) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) { buttons(values, options) }
            }
        }
    }

    private func buttons(_ values: Binding<[String]>, _ options: [String]) -> some View {
        ForEach(options, id: \.self) { key in
            let active = values.wrappedValue.contains(key)
            Button {
                if active { values.wrappedValue.removeAll { $0 == key } }
                else { values.wrappedValue.append(key) }
            } label: {
                HStack(spacing: 4) {
                    if active { Image(systemName: "checkmark").font(.caption2.bold()) }
                    Text(key)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(active ? Cinema.accent : Cinema.quiet)
                .padding(.horizontal, 9).padding(.vertical, 8)
                .background(active ? Cinema.accent.opacity(0.12) : Cinema.wash, in: RoundedRectangle(cornerRadius: 9))
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
        }
    }
}

private struct WishPreview: View {
    let api: NastoolAPIClient
    let preferences: WishPreferences
    let film: Bool
    @State private var scene = "all"
    @State private var response: WishSample?
    @State private var failed = false
    @State private var retry = 0

    private struct Query: Equatable {
        let preferences: WishPreferences
        let film: Bool
        let scene: String
        let retry: Int
    }

    var body: some View {
        let query = Query(preferences: preferences, film: film, scene: scene, retry: retry)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("匹配示例").font(Cinema.heading(22))
                Spacer()
                Picker("模拟资源情况", selection: $scene) {
                    Text("全部版本").tag("all")
                    Text("仅有 1080p").tag("hd")
                    Text("已入库 1080p").tag("in")
                }.pickerStyle(.menu).tint(Cinema.quiet)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(film ? "灯塔以南" : "海岸来信").font(Cinema.heading(26))
                Text(film ? "电影 · 2025" : "剧集 · 第 1 季第 1 集").font(.caption)
            }
            .foregroundStyle(.white).padding(16)
            .frame(maxWidth: .infinity, minHeight: 138, alignment: .bottomLeading)
            .background { Image("WishCoast").resizable().scaledToFill() }
            .clipShape(RoundedRectangle(cornerRadius: 14))
            if let response {
                ForEach(response.items) { item in
                    VStack(spacing: 9) {
                        HStack(spacing: 10) {
                            Image(systemName: item.chosen ? "checkmark.circle.fill" : "circle.fill")
                                .font(.system(size: item.chosen ? 17 : 6))
                                .frame(width: 18).foregroundStyle(item.chosen ? Cinema.accent : Cinema.line)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title).font(.subheadline.bold())
                                    .foregroundStyle(item.chosen ? Cinema.accent : Cinema.ink)
                                Text(item.details).font(.caption).foregroundStyle(Cinema.quiet)
                            }
                            Spacer(minLength: 2)
                            Text(item.size).font(.caption).monospacedDigit().foregroundStyle(Cinema.quiet)
                        }.accessibilityElement(children: .combine)
                        Divider()
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(response.title).font(.subheadline.bold())
                    Text(response.reason).font(.footnote).foregroundStyle(Cinema.quiet)
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Cinema.surface, in: RoundedRectangle(cornerRadius: 12))
            } else if failed {
                Button("预览失败，重试") { retry += 1 }
            } else {
                CinemaLoading("正在匹配示例资源")
            }
        }
        .task(id: query) {
            response = nil
            failed = false
            do {
                try await Task.sleep(for: .milliseconds(140))
                let preview: WishSample = try await api.companion("douban-wish", body: [
                    "action": "preview", "kind": query.film ? "film" : "tv",
                    "scene": query.scene, "preferences": query.preferences.payload
                ])
                try Task.checkCancellation()
                response = preview
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
