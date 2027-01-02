import SwiftUI

struct VersionPanel: View {
    let store: VersionStore
    let panel: VersionSheet
    @Environment(\.dismiss) private var dismiss
    @State private var profile = PlaybackProfile()

    var body: some View {
        NavigationStack {
            Form {
                if panel == .device {
                    if store.preferencesReady {
                        device
                    } else if let error = store.preferenceError {
                        Button(error) { Task { await store.updatePreferences() } }.disabled(store.saving)
                    } else {
                        CinemaLoading("正在读取偏好")
                    }
                } else if panel == .names, let option = store.current {
                    let versions = store.page == .compare ? store.selected : [option]
                    ForEach(versions) { x in
                        path(filmLine(x.group, x.specs[.size]), x.name)
                    }
                    path("库内文件", store.file?.file)
                } else if let plan = store.plan, let review = plan.preview {
                    settings(plan, review)
                }
            }
            .scrollContentBackground(.hidden).background(Cinema.paper)
            .navigationTitle(panel.rawValue).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(store.saving)
                }
            }
        }.tint(Cinema.accent)
            .onChange(of: store.preferencesReady, initial: true) { _, ready in
                if ready { profile = store.preferences.profile ?? PlaybackProfile() }
            }
    }

    @ViewBuilder private var device: some View {
        Section {
            Picker("播放设备", selection: $profile.device) {
                ForEach(["Apple TV", "其他设备"], id: \.self) { Text($0).tag($0) }
            }
            Picker("播放器", selection: $profile.player) {
                ForEach(["Infuse", "Native Player", "其他播放器"], id: \.self) { Text($0).tag($0) }
            }
        }
        Section("设备支持的格式") {
            Toggle("4K 杜比视界", isOn: $profile.dv)
            Toggle("Dolby TrueHD", isOn: $profile.truehd)
            Toggle("DTS:X", isOn: $profile.dtsx)
        }
        if let error = store.preferenceError { Text(error).foregroundStyle(Cinema.accent) }
        Button("保存偏好") {
            Task {
                await store.updatePreferences(profile: profile)
                if store.preferenceError == nil { dismiss() }
            }
        }.disabled(store.saving)
    }

    @ViewBuilder private func path(_ label: String, _ value: String?) -> some View {
        if let value = value?.filmText {
            Section(label) { Text(value).font(.footnote.monospaced()).textSelection(.enabled) }
        }
    }

    @ViewBuilder private func settings(_ plan: DownloadPlan, _ preview: DownloadPreview) -> some View {
        switch panel {
        case .client:
            ForEach(preview.profiles ?? []) { client in
                option(plan, "setting", client.id, client.label, nil, client.id == preview.setting)
            }
        case .disk:
            ForEach(preview.disks ?? []) { disk in
                let name = filmLine(disk.label, disk.free.map { "可用 " + diskSpace($0) })
                let remaining = disk.free.map { $0 - preview.size }
                let detail = remaining.map { $0 >= 0 ? "下载后剩余 " + diskSpace($0) : "还差 " + diskSpace(-$0) }
                option(plan, "disk", disk.id, name, detail ?? "剩余空间未知", disk.id == preview.disk,
                       disk: disk, insufficient: remaining.map { $0 < 0 } == true)
            }
        case .method:
            if preview.canOrganize == true {
                option(plan, "method", "link", "硬链接到片库", "保留做种文件，同一文件系统内入库", preview.method == "link")
            }
            option(plan, "method", "save", "仅下载", "保留下载文件，不自动整理", preview.method == "save")
        case .paths:
            path("下载目录", preview.download)
            if preview.linksEpisodes {
                path("片库目录", preview.libraryRoot)
                Text("下载完成后按实际集号和片库命名规则生成文件名。").font(.footnote)
            } else if preview.method == "link" {
                path("保留的库内文件", store.file?.displayPath)
                path("硬链接目标", preview.destination)
                Text("沿用正片扩展名。无法确认唯一正片时，保留下载文件并转到动态待处理。").font(.footnote)
            }
        default: EmptyView()
        }
    }

    private func option(
        _ plan: DownloadPlan, _ field: String, _ value: String, _ text: String, _ note: String?, _ active: Bool,
        disk: DownloadPreview.Disk? = nil, insufficient: Bool = false
    ) -> some View {
        Button {
            dismiss()
            guard !active else { return }
            Task { await plan.review(changing: field, to: value) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(text).foregroundStyle(Cinema.ink)
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(insufficient ? Cinema.failure : Cinema.quiet)
                    }
                    if let disk { DownloadDiskUsage(disk: disk) }
                }
                Spacer()
                if active { Image(systemName: "checkmark") }
            }.frame(minHeight: 44)
        }.accessibilityAddTraits(active ? .isSelected : [])
    }
}
