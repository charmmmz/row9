import SwiftUI

struct TVSubtitleLibrary: View {
    let store: SubtitleStore
    let title: String
    let file: String
    let addedFile: String?
    let focus: FocusState<String?>.Binding
    let back: () -> Void
    let search: () -> Void
    @State private var selection: String?

    private struct Row: Identifiable {
        let id: String
        let entry: SubtitleListing.Entry
        let detail: String
        var added: Bool { id == "added" }
    }

    // The server can reorder external tracks when it adds a timed copy.
    // Keep the highlighted file and its action together across those updates.
    private var rows: [Row] {
        guard let listing = store.listing else { return [] }
        let result = listing.tvRows(addedFile: addedFile)
        let prefix = (file as NSString).deletingPathExtension + "."
        let counts = Dictionary(grouping: result.tracks.filter { $0.track.external && $0.synced_copy != true }) {
            [$0.track.name, $0.track.codec ?? ""]
        }
        var occurrences: [String: Int] = [:]
        return result.tracks.map { entry in
            let track = entry.track
            let name = track.file?.filmText
            let identity = name.map { "file:" + $0 } ?? "track:" + track.label
            let index = occurrences[identity, default: 0]
            occurrences[identity] = index + 1
            let id = entry.id == result.addedID ? "added" : "\(index):" + identity
            var description = track.source.map(SubtitleCandidate.providerName)
            if let name, entry.synced_copy != true, (counts[[track.name, track.codec ?? ""]]?.count ?? 0) > 1 {
                description = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
            }
            return Row(id: id, entry: entry, detail: filmLine(track.external ? "外挂" : "内嵌", description))
        }
    }

    var body: some View {
        let tracks = rows
        let current = tracks.first { $0.id == selection } ?? tracks.first { $0.added }
            ?? tracks.first { $0.entry.track.external } ?? tracks.first
        VStack(alignment: .leading, spacing: 42) {
            HStack(spacing: 23) {
                TVSubtitleHeader(title: "管理字幕", count: store.listing?.tracks.count, back: back)
                if store.canSearch {
                    Button("搜索字幕", systemImage: "magnifyingglass", action: search)
                        .focused(focus, equals: "search").accessibilityIdentifier("subtitle.search")
                }
                Button {
                    Task { await store.refresh() }
                } label: {
                    if store.busy == .list {
                        CinemaLoading("正在获取字幕列表", iconOnly: true, tint: focus.wrappedValue == "refresh" ? Cinema.paper : Cinema.accent)
                    } else {
                        Label("刷新列表", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                }
                .focused(focus, equals: "refresh")
                .accessibilityIdentifier("subtitle.refresh")
            }.buttonStyle(TVButton(zoom: false))
            HStack(alignment: .top, spacing: 76) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        status(hasAdded: tracks.first?.added == true)
                        ForEach(tracks) { row in trackRow(row, selected: current?.id == row.id) }
                    }.padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 770).scrollIndicators(.hidden).focusSection()
                VStack(alignment: .leading, spacing: 25) {
                    Spacer()
                    TVSubtitleTitle(title: title, episode: store.target.episodeLabel)
                    metadata(current)
                    if let current, canSync(current) { syncButton(current) }
                }
                .padding(.bottom, 66).focusSection()
            }
        }
        .tvHorizontalMove { direction in
            guard let current else { return nil }
            if direction == .left, focus.wrappedValue == "sync" {
                return { focus.wrappedValue = current.id }
            }
            if direction == .right, focus.wrappedValue == current.id, canSync(current) {
                return { focus.wrappedValue = "sync" }
            }
            return nil
        }
        .tvVerticalMove { direction in
            if direction == .down, let current, focus.wrappedValue == "search" || focus.wrappedValue == "refresh" {
                return { focus.wrappedValue = current.id }
            }
            if direction == .up, let first = tracks.first, focus.wrappedValue == first.id {
                return { focus.wrappedValue = store.canSearch ? "search" : "refresh" }
            }
            return nil
        }
        .onChange(of: focus.wrappedValue, initial: true) { _, key in
            if key == "sync" { selection = current?.id }
            else if tracks.contains(where: { $0.id == key }) { selection = key }
        }
    }

    @ViewBuilder private func status(hasAdded: Bool) -> some View {
        let saveMessage = store.saveIssue?.split(separator: "\n", maxSplits: 1).first.map(String.init)
        if store.busy == nil, let error = store.error ?? saveMessage {
            Text(error).foregroundStyle(Cinema.accent)
        } else if let notice = store.notice, !hasAdded {
            Text(notice).foregroundStyle(Cinema.accent)
        } else if let listing = store.listing {
            if !listing.reason.isEmpty { Text(listing.reason).foregroundStyle(Cinema.quiet) }
            else if listing.tracks.isEmpty, store.busy == nil {
                Text(listing.known ? "当前版本暂无字幕" : "无法确认字幕信息").foregroundStyle(Cinema.quiet)
            }
        }
    }

    private func trackRow(_ row: Row, selected: Bool) -> some View {
        let track = row.entry.track
        let hot = focus.wrappedValue == row.id
        let timed = row.entry.synced_copy == true
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                Image(systemName: timed ? "clock.badge.checkmark" : "captions.bubble")
                    .font(.system(size: 32, weight: .medium)).frame(width: 41)
                Text(track.name == "简中" ? "简体中文" : track.name)
                    .font(.system(size: 32, weight: .semibold)).truncationMode(.middle)
                Text(filmLine(track.codec, track.kind, track.isCommentary ? "评论" : nil))
                    .font(.system(size: 25, weight: .medium)).opacity(0.73)
                Spacer(minLength: 3)
                if row.added {
                    Text("刚添加").font(.system(size: 24, weight: .semibold)).fixedSize()
                        .foregroundStyle(Cinema.paper).padding(.horizontal, 14).frame(height: 37)
                        .background(Cinema.accent, in: Capsule())
                } else if timed {
                    Text("校时版").font(.system(size: 26, weight: .medium))
                        .foregroundStyle(hot ? Cinema.paper : Cinema.accent).fixedSize()
                }
            }.lineLimit(1)
            Text(row.detail).font(.system(size: 25)).opacity(0.73).padding(.leading, 59)
                .lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(hot ? Cinema.paper : Cinema.ink)
        .padding(.horizontal, 26).padding(.vertical, 20)
        .background(hot ? Cinema.ink : Color.black.opacity(0.65), in: .rect(cornerRadius: 22))
        .overlay {
            if selected && !hot {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(focus.wrappedValue == "sync" ? Cinema.accent : Cinema.ink.opacity(0.36), lineWidth: 3)
            }
        }
        .focusable().focused(focus, equals: row.id)
        .tvAlignRow(when: hot)
        .accessibilityIdentifier(row.added ? "subtitle.added" : "subtitle.track.\(row.entry.id)")
    }

    private func sync(_ row: Row) -> SubtitleSync? {
        row.entry.sync ?? (row.added ? store.addedSync : nil)
    }

    private func canSync(_ row: Row) -> Bool {
        store.error == nil && store.canSync(row.entry) && sync(row)?.active != true
    }

    private func metadata(_ row: Row?) -> some View {
        VStack(alignment: .leading, spacing: 19) {
            if let row, row.added {
                Label(row.entry.track.indexed == false ? "已保存，等待媒体库更新" : "已保存", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                TVSubtitleFilename(name: row.entry.track.file ?? file, video: file)
            } else {
                reference(file, icon: "film", label: "视频")
                if let name = row?.entry.track.file?.filmText {
                    reference(name, icon: "captions.bubble", label: "字幕")
                }
            }
            if let row, let sync = sync(row), store.error == nil, store.busy != .sync(row.entry.id) {
                let pending = row.entry.sync == nil && sync.active
                let text = sync.state == "synced" ? filmLine("已生成校时版", sync.adjustmentText) : sync.summary
                Label(pending ? "校准已提交，请刷新查看进度" : text,
                      systemImage: sync.state == "failed" ? "exclamationmark.circle" : sync.active ? "waveform" : "clock.badge.checkmark")
                    .font(.system(size: 27, weight: .medium)).foregroundStyle(Cinema.accent)
            } else if row == nil, store.canSearch, let note = store.listing?.searchNote.filmText {
                Text(note).font(.system(size: 25)).foregroundStyle(Cinema.quiet)
            }
        }
        .padding(30).frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.57), in: .rect(cornerRadius: 24))
    }

    private func reference(_ name: String, icon: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 17) {
            Image(systemName: icon).font(.system(size: 26)).frame(width: 34)
                .foregroundStyle(Cinema.quiet).accessibilityLabel(label)
            TVSubtitleFilename(name: name, video: file)
        }
    }

    private func syncButton(_ row: Row) -> some View {
        Button {
            guard store.busy == nil else { return }
            Task {
                await store.sync(row.entry)
                guard focus.wrappedValue == "sync" || focus.wrappedValue == nil else { return }
                focus.wrappedValue = store.error == nil && rows.contains(where: { $0.id == row.id }) ? row.id : "refresh"
            }
        } label: {
            if store.busy == .sync(row.entry.id) {
                CinemaLoading("正在提交校准", iconOnly: true, tint: focus.wrappedValue == "sync" ? Cinema.paper : Cinema.accent)
            } else {
                Label(sync(row) == nil ? "校准时间轴" : "重新校准", systemImage: "waveform")
            }
        }
        .buttonStyle(TVButton(zoom: false)).focused(focus, equals: "sync")
    }
}
