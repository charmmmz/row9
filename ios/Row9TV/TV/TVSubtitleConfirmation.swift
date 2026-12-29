import SwiftUI

struct TVSubtitleConfirmation: View {
    let store: SubtitleStore
    let title: String
    let file: String
    let candidate: SubtitleCandidate
    let option: SubtitleOption
    let focus: FocusState<String?>.Binding
    let back: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 42) {
            HStack(spacing: 23) {
                TVSubtitleHeader(title: "确认字幕", back: back)
            }
            HStack(alignment: .top, spacing: 74) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        metadata
                        filenames.focusSection()
                        HStack(spacing: 18) {
                            saveButton
                            if option.can_sync == true {
                                Button(store.autoSync ? "自动校准 · 开" : "自动校准 · 关",
                                       systemImage: store.autoSync ? "checkmark.circle.fill" : "circle") {
                                    store.autoSync.toggle()
                                }
                                .buttonStyle(TVButton(selected: store.autoSync, zoom: false))
                                .disabled(store.busy != nil)
                                .focused(focus, equals: "autoSync")
                                .accessibilityIdentifier("subtitle.autoSync")
                            }
                        }
                        // In some layouts the narrow file menu sits entirely outside
                        // the button's vertical projection, so tvOS proposes no move.
                        .onMoveCommand { direction in
                            if direction == .up, canEnterFiles { focus.wrappedValue = "files" }
                        }
                        if option.can_sync == true && store.autoSync {
                            Text("需要调整时另存校时版，保留原字幕。")
                                .font(.system(size: 26)).foregroundStyle(Cinema.quiet)
                        }
                    }.padding(.vertical, 6)
                }
                .frame(width: 768).scrollIndicators(.hidden).focusSection()
                TVSubtitleComparison(title: title, episode: store.target.episodeLabel, file: file,
                                     candidate: nil, videoRate: candidate.video_rate?.filmText)
            }
        }
        .tvVerticalMove { direction in
            if direction == .up, canEnterFiles { return { focus.wrappedValue = "files" } }
            if direction == .down, focus.wrappedValue == "files" {
                return { focus.wrappedValue = "save" }
            }
            return nil
        }
    }

    private var canEnterFiles: Bool {
        store.busy == nil && store.options.count > 1
            && (focus.wrappedValue == "save" || focus.wrappedValue == "autoSync")
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 18) {
                let archive = store.options.count > 1
                let format = archive ? (option.file as NSString).pathExtension.uppercased() : candidate.tvFormat
                Text(archive ? "字幕包" : candidate.tvLanguage).font(.system(size: 40, weight: .semibold))
                Text(filmLine(format, candidate.provider))
                    .font(.system(size: 28, weight: .medium)).foregroundStyle(Cinema.quiet)
            }.lineLimit(2).minimumScaleFactor(0.8)
            let mismatch = candidate.rate_mismatch == true
            let verified = candidate.matched && candidate.video_rate?.filmText != nil && candidate.rate.filmText != nil
            let icon = mismatch ? "exclamationmark.triangle.fill" : verified ? "checkmark.circle" : "questionmark.circle"
            Label(filmLine(candidate.tvSubtitleRate, mismatch ? "播放时可能逐渐不同步" : nil), systemImage: icon)
                .font(.system(size: 27, weight: .medium))
                .foregroundStyle(verified && !mismatch ? Cinema.ink : Cinema.accent)
        }
    }

    private var filenames: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Label("源文件", systemImage: "captions.bubble").foregroundStyle(Cinema.quiet)
                Spacer()
                if store.options.count > 1 {
                    Menu("选择文件 · \(store.options.count) 个") {
                        ForEach(store.options) { item in
                            Button {
                                store.select(item.ticket)
                                store.choose(.copy)
                            } label: {
                                if item.id == option.id { Label(item.file, systemImage: "checkmark") }
                                else { Text(item.file) }
                            }
                        }
                    }
                    .disabled(store.busy != nil)
                    .focused(focus, equals: "files")
                    .onMoveCommand { direction in
                        if direction == .down, focus.wrappedValue == "files" { focus.wrappedValue = "save" }
                    }
                    .accessibilityIdentifier("subtitle.files")
                }
            }
            TVSubtitleFilename(name: option.file, video: file)
            Rectangle().fill(.white.opacity(0.17)).frame(height: 1)
            Label("另存为", systemImage: "arrow.down.to.line").foregroundStyle(Cinema.accent)
            TVSubtitleFilename(name: option.copy, video: file, emphasized: true)
            if option.replace != nil {
                Label("保留同名字幕", systemImage: "doc.on.doc")
                    .font(.system(size: 25, weight: .medium)).foregroundStyle(Cinema.accent)
            }
        }
        .font(.system(size: 27, weight: .medium))
        .padding(.vertical, 27).padding(.horizontal, 30)
        .background(.black.opacity(0.57), in: .rect(cornerRadius: 24))
    }

    private var saveButton: some View {
        Button(action: save) {
            if store.busy == .save {
                Label {
                    Text("正在保存字幕…")
                } icon: {
                    CinemaIndicator(tint: focus.wrappedValue == "save" ? Cinema.paper : Cinema.accent)
                }
            } else {
                Label("另存字幕", systemImage: "arrow.down.to.line")
            }
        }
        .buttonStyle(TVButton(zoom: false)).focused(focus, equals: "save")
        .accessibilityIdentifier("subtitle.save")
    }
}
