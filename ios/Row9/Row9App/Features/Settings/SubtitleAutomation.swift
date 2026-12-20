import SwiftUI

struct SubtitleAutomationStatus: Decodable {
    let available: Bool
    let enabled: Bool
    let pending: Int
    let batch: Batch?

    enum Scope: String, CaseIterable, Decodable {
        case all, movies, episodes

        var title: String {
            switch self {
            case .all: "全部片库"
            case .movies: "仅电影"
            case .episodes: "仅剧集"
            }
        }

        var startRequest: [String: any Sendable] {
            ["action": "start", "scope": rawValue, "confirmed": true]
        }
    }

    struct Batch: Decodable {
        let state: String
        let scope: Scope
        let total, scanned, candidates, synced, aligned, review, skipped, failed, unavailable: Int

        var active: Bool { ["scanning", "running", "stopping"].contains(state) }
        var completed: Int { synced + aligned + review + skipped + failed }
        var stage: String {
            switch state {
            case "scanning": "正在扫描片库"
            case "running": "正在校准字幕"
            case "stopping": "正在停止"
            case "stopped": "已停止"
            case "done": "已完成"
            default: "任务中断，请核对媒体服务器后重试"
            }
        }
    }
}

struct SubtitleAutomation: View {
    let api: NastoolAPIClient
    @State private var status: SubtitleAutomationStatus?
    @State private var scope = SubtitleAutomationStatus.Scope.all
    @State private var confirming = false
    @State private var saving = false
    @State private var error: String?
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let status {
                Toggle("入库后自动校准", isOn: Binding(
                    get: { status.enabled },
                    set: { value in Task { await update(["enabled": value]) } }
                ))
                .disabled(saving || error != nil)
                .accessibilityIdentifier("settings.subtitleAuto")
                note("适用于所有账号。整理入库或收到新增通知后，检查中文 SRT、ASS、SSA 外挂。")
                if !status.available {
                    note("请检查 Jellyfin 或 Emby 的连接配置，以及 LAPSE 是否可用。")
                } else if status.pending > 0 {
                    note("待核对的入库记录 · \(status.pending)")
                }
                Divider()
                Text("已有字幕批量校准").font(.headline)
                if let batch = status.batch, error == nil {
                    progress(batch)
                }
                if status.batch?.active == true {
                    Button("停止批量校准", role: .destructive) {
                        Task { await update(["action": "stop"]) }
                    }.disabled(saving || status.batch?.state == "stopping")
                    note("停止后会处理完当前字幕。")
                } else {
                    Picker("校准范围", selection: $scope) {
                        ForEach(SubtitleAutomationStatus.Scope.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }.pickerStyle(.menu)
                    Button("开始校准") { confirming = true }
                        .disabled(!status.available || saving || error != nil)
                        .confirmationDialog("批量校准 · \(scope.title)", isPresented: $confirming, titleVisibility: .visible) {
                            Button("确认批量校准") { Task { await update(scope.startRequest) } }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("服务器将逐条检查已有外挂。可能需要较长时间，离开页面后仍会继续。")
                        }
                    note("仅调整时间轴。保留原件，结果可靠时另存「校时版」。")
                }
            }
            if let error {
                Text(error).font(.subheadline).foregroundStyle(Cinema.accent)
                Button("刷新状态") { Task { await update() } }
            } else if saving || status == nil {
                CinemaLoading(saving ? "正在提交" : "正在读取校准状态")
            }
        }
        .tint(Cinema.accent)
        .task {
            await update()
            while !Task.isCancelled {
                let active = status?.batch?.active == true
                do { try await Task.sleep(for: .seconds(active ? 3 : 12)) } catch { return }
                if !saving && error == nil { await update() }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Cinema.quiet)
    }

    private func progress(_ batch: SubtitleAutomationStatus.Batch) -> some View {
        let scanning = batch.state == "scanning"
        let count = scanning ? batch.scanned : batch.completed
        let total = scanning ? batch.total : batch.candidates
        return VStack(alignment: .leading, spacing: 8) {
            Text(batch.scope.title + " · " + batch.stage).font(.subheadline.weight(.medium))
            if total > 0 {
                if batch.active { ProgressView(value: Double(count), total: Double(total)) }
                note("\(count) / \(total) " + (scanning ? "个条目" : "份字幕"))
            }
            if scanning {
                note("已找到 \(batch.candidates) 份中文字幕")
            } else if batch.candidates > 0 {
                note("已另存 \(batch.synced) · 已对齐 \(batch.aligned) · 待核对 \(batch.review) · 已跳过 \(batch.skipped) · 失败 \(batch.failed)")
            } else if batch.state == "done" {
                note("未找到可校准的中文外挂。")
            }
            if batch.unavailable > 0 {
                note("\(batch.unavailable) 个条目无法定位本地视频，请检查目录映射。")
            }
        }.monospacedDigit()
    }

    private func update(_ body: [String: any Sendable]? = nil) async {
        guard !saving else { return }
        revision += 1
        let current = revision
        saving = body != nil
        defer { if current == revision { saving = false } }
        do {
            let next: SubtitleAutomationStatus = try await api.companion("library/subtitle-automation", body: body)
            guard current == revision, !Task.isCancelled else { return }
            status = next
            error = nil
        } catch {
            if current == revision && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
