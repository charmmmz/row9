import SwiftUI

extension SubtitleListing {
    // Match the filename returned by save. A duplicate can be renamed after preview.
    func tvRows(addedFile: String?) -> (tracks: [Entry], addedID: Int?) {
        guard let addedFile, let index = tracks.firstIndex(where: {
            $0.track.external && $0.track.file == addedFile && $0.synced_copy != true
        }) else { return (tracks, nil) }
        var rows = tracks
        let added = rows.remove(at: index)
        rows.insert(added, at: 0)
        return (rows, added.id)
    }
}

extension SubtitleCandidate {
    var tvMatchText: String {
        let video = video_rate?.filmText
        let subtitle = rate.filmText
        if rate_mismatch == true {
            guard let video, let subtitle else {
                return filmLine(matchLabel, video.map { "视频 " + $0 }, subtitle.map { "字幕 " + $0 })
            }
            let value = video.hasSuffix(" fps") ? String(video.dropLast(4)) : video
            return filmLine(matchLabel, "视频 \(value) / 字幕 \(subtitle)")
        }
        if video == nil || subtitle == nil {
            return filmLine(matched ? matchLabel : nil, "帧率待核对", subtitle.map { "字幕 " + $0 })
        }
        return filmLine(matchLabel, subtitle)
    }
}

struct TVSubtitles: View {
    let title: String
    let file: String
    let backdrop: String?
    @State private var store: SubtitleStore
    @Environment(TVNavigation.self) private var nav
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: String?
    @State private var candidateID: String?
    @State private var retainedFile: String?
    @State private var lookup: Task<Void, Never>?

    init(session: CompanionSession, target: SubtitleTarget, title: String, file: String,
         backdrop: String?, onListing: @escaping TVRoute.SubtitleUpdate) {
        self.title = title
        self.file = file
        self.backdrop = backdrop
        _store = State(initialValue: SubtitleStore(session: session, target: target, onListing: onListing))
    }

    var body: some View {
        ZStack {
            switch store.page {
            case .library:
                TVSubtitleLibrary(store: store, title: title, file: file, addedFile: store.addedFile ?? retainedFile,
                                  focus: $focused, back: back, search: search)
            case .results:
                TVSubtitleSearch(store: store, title: title, file: file, focus: $focused,
                                 back: back, search: search, preview: preview)
            case .review:
                if let candidate = store.candidate, let option = store.selected {
                    TVSubtitleConfirmation(store: store, title: title, file: file, candidate: candidate,
                                           option: option, focus: $focused, back: back, save: save)
                }
            }
        }
        .padding(.horizontal, 24).padding(.top, 21).padding(.bottom, 28)
        .background {
            ZStack {
                Color(white: 0.04)
                if let backdrop {
                    TVPageBackdrop(source: CoverSource(path: backdrop))
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                     .init(color: .black, location: 0.12)],
                                             startPoint: .top, endPoint: .bottom))
                        .offset(y: 60)
                    LinearGradient(stops: [.init(color: .black.opacity(0.67), location: 0),
                                           .init(color: .black.opacity(0.1), location: 0.22)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }.ignoresSafeArea()
        }
        .onExitCommand(perform: back)
        .onDisappear { lookup?.cancel() }
        .task {
            if store.listing == nil { await store.refresh() }
            guard !Task.isCancelled, store.page == .library else { return }
            focused = store.canSearch ? "search" : "refresh"
        }
        .task(id: phase == .active && store.followingSync) {
            while phase == .active && store.followingSync {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await store.refresh(quiet: true)
            }
        }
    }

    private func back() {
        if store.page == .library { dismiss(); return }
        if let lookup {
            lookup.cancel()
            return
        }
        guard store.busy == nil else { return }
        store.back()
        focused = store.page == .library ? "search" : candidateID
    }

    private func search() {
        guard lookup == nil, store.busy == nil else { return }
        lookup = Task {
            defer { lookup = nil }
            await store.search()
            if Task.isCancelled {
                store.back()
                focused = "search"
            } else if !store.visibleResults.contains(where: { $0.id == focused }) {
                // A retry keeps the old list usable while fetching new results.
                focused = store.error == nil ? store.visibleResults.first?.id ?? "retry" : "retry"
            }
        }
    }

    private func preview(_ candidate: SubtitleCandidate) {
        guard lookup == nil, store.busy == nil else { return }
        candidateID = candidate.id
        lookup = Task {
            defer { lookup = nil }
            await store.preview(candidate)
            if store.page == .review {
                store.choose(.copy)
                focused = "save"
            } else if focused == nil || focused == candidate.id {
                focused = candidate.id
            }
        }
    }

    private func save() {
        guard store.choice == .copy, store.busy == nil else { return }
        Task {
            await store.save()
            // A transport failure can follow a successful write. Never mark a guessed filename.
            nav.libraryRevision += 1
            retainedFile = store.addedFile
            focused = store.listing?.tvRows(addedFile: retainedFile).addedID == nil ? "refresh" : "added"
        }
    }
}

struct TVSubtitleTitle: View {
    let title: String
    let episode: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let episode {
                Text(episode).font(.system(size: 29, weight: .medium)).foregroundStyle(Cinema.accent)
            }
            Text(title).font(Cinema.heading(68)).lineLimit(2).minimumScaleFactor(0.7)
        }.shadow(color: .black.opacity(0.65), radius: 8)
    }
}

struct TVSubtitleHeader: View {
    let title: String
    var count: Int? = nil
    let back: () -> Void

    var body: some View {
        Button("返回", systemImage: "chevron.left", action: back)
            .labelStyle(.iconOnly).buttonStyle(TVButton(zoom: false))
            .accessibilityIdentifier("subtitle.back")
        Text(title).font(Cinema.heading(49)).accessibilityAddTraits(.isHeader)
        if let count { Text("\(count) 条").font(.system(size: 28, weight: .medium)).foregroundStyle(Cinema.quiet) }
        Spacer(minLength: 16)
    }
}

struct TVSubtitleFilename: View {
    let name: String
    let video: String
    var emphasized = false

    var body: some View {
        let stem = (video as NSString).deletingPathExtension
        let suffix = name.hasPrefix(stem + ".") && name != video
        let weight: Font.Weight = emphasized ? .semibold : .regular
        ViewThatFits(in: .horizontal) {
            Text(name).font(.system(size: 28, weight: weight)).fixedSize()
            Text(name).font(.system(size: 25, weight: weight)).fixedSize()
            // On a narrow line, keep the language, provider and copy number together.
            let text = suffix ? stem + "\n" + name.dropFirst(stem.count)
                : name.replacingOccurrences(of: ".", with: ".\u{200B}").replacingOccurrences(of: "-", with: "-\u{2060}")
            Text(text).font(.system(size: 25, weight: weight)).lineSpacing(5).fixedSize()
            Text(text).font(.system(size: 28, weight: weight))
                .lineSpacing(5).lineLimit(5).minimumScaleFactor(0.82).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(name)
    }
}
