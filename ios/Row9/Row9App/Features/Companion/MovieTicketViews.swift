import SwiftUI

struct MovieTicketFace: View {
    let session: CompanionSession
    let item: InboxItem
    var expanded = false
    @State private var logo: UIImage?

    var body: some View {
        Color.clear.aspectRatio(expanded ? 1.13 : 2.04, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let w = proxy.size.width, h = proxy.size.height
                    let fold = expanded ? h * 0.74 : w * 0.75
                    let layout = expanded ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        still(width: expanded ? w : fold, height: expanded ? fold : h)
                        stub(width: expanded ? w : w-fold, height: expanded ? h-fold : h)
                    }
                    .modifier(PerforatedPaper(vertical: !expanded, fold: fold, radius: expanded ? 10 : 7))
                }
            }
            .task(id: item.ticket?.logo) {
                guard let url = FilmCatalog.titleLogo(local: item.ticket?.logo, online: nil,
                    baseURL: session.api.baseURL, failed: []) else { return }
                let image = await session.filmLogos.load(url, for: "ticket-\(url.absoluteString)", using: session.api)
                if !Task.isCancelled { logo = image }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.title)，\(item.statusTitle)，\(item.date.formatted())")
            .accessibilityValue(item.unread ? "未读" : "已读")
    }

    private func still(width: CGFloat, height: CGFloat) -> some View {
        let inset = min(width * 0.06, 26)
        return ZStack(alignment: .bottomLeading) {
            HomeAuthenticatedRemoteImage(path: item.backdrop ?? item.image, baseURL: session.api.baseURL,
                                         api: session.api, fallbackPath: item.image, framing: .ticket, isBackdrop: true)
            LinearGradient(colors: [.black.opacity(0.2), .clear, .black.opacity(0.84)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CinemaLettering(height: min(29, max(18, width * 0.068))).environment(\.colorScheme, .dark)
                    if item.unread { Circle().fill(Cinema.vermilion).frame(width: 7, height: 7) }
                    Spacer()
                    if let number = item.ticket?.number, number > 1 {
                        Label("第 \(number) 次", systemImage: "arrow.counterclockwise")
                            .font(.caption2.weight(.medium)).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.52), in: Capsule())
                    }
                }
                Spacer(minLength: 0)
                if let logo {
                    Image(uiImage: logo).resizable().scaledToFit()
                        .frame(maxWidth: width * 0.68, maxHeight: height * 0.30, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.36), radius: 3, y: 1)
                }
                ViewThatFits {
                    HStack(alignment: .firstTextBaseline, spacing: 9) { title.fixedSize(); metadata.fixedSize() }
                    VStack(alignment: .leading, spacing: 3) { title; metadata }
                }
            }
            .padding(inset).foregroundStyle(.white)
        }
        .frame(width: width, height: height).clipped()
    }

    private var title: some View {
        Text(item.title).font(Cinema.heading(expanded ? 25 : 18)).lineLimit(2).minimumScaleFactor(0.74)
    }

    private var metadata: some View {
        Text(filmLine(item.year, item.runtime_minutes.map { "\($0) 分钟" }))
            .font(expanded ? .subheadline : .caption).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func stub(width: CGFloat, height: CGFloat) -> some View {
        let stamp = Label("已看完", systemImage: "checkmark")
            .font(.system(size: min(16, max(10, (expanded ? height : width) * 0.13)), weight: .bold))
            .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6).padding(.vertical, 4)
            .overlay { RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.2) }
            .foregroundStyle(Color(red: 0.72, green: 0.29, blue: 0.13)).rotationEffect(.degrees(-7))
        let parts = Calendar(identifier: .gregorian).dateComponents([.year,.month,.day,.weekday,.hour,.minute], from: item.date)
        let year = String(parts.year ?? 0)
        let md = String(format: "%02d.%02d", parts.month ?? 0, parts.day ?? 0)
        let hm = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        let weekday = ["日","一","二","三","四","五","六"][(parts.weekday ?? 1)-1]
        let date = VStack(alignment: expanded ? .leading : .center, spacing: 3) {
            if !expanded {
                Text(year).font(.system(size: 11, weight: .medium, design: .monospaced)).tracking(2)
            }
            Text(expanded ? "\(year).\(md)" : md)
                .font(.custom("Baskerville-Bold", fixedSize: expanded ? min(26, width * 0.059) : width * 0.30))
            Text("周\(weekday) · \(hm)").font(.system(size: expanded ? 13 : 11, weight: .medium))
        }.lineLimit(1).minimumScaleFactor(0.7)
        let serial = VStack(spacing: 4) {
            PrintedBars(seed: item.id)
                .frame(height: expanded ? min(29, height * 0.28) : min(24,height * 0.10))
            Text("R9 \(md.replacingOccurrences(of: ".", with: "")) \(hm.replacingOccurrences(of: ":", with: ""))")
                .font(.system(size: expanded ? 10 : 9, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(width: width * (expanded ? 0.23 : 0.76))
        return Group {
            if expanded {
                HStack(spacing: 6) { date; Spacer(minLength: 0); stamp; Spacer(minLength: 0); serial }
                    .padding(.horizontal, width * 0.055)
            } else {
                VStack(spacing: 3) { stamp; Spacer(minLength: 0); date; Spacer(minLength: 0); serial }
                    .padding(.vertical, height * 0.1)
            }
        }
        .frame(width: width, height: height)
    }
}

struct TicketRating: View {
    let rating: Int
    var compact = false
    var select: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: compact ? 3 : 0) {
            ForEach(1...5, id: \.self) { level in
                let icon = Image(systemName: rating >= level ? "star.fill" : "star")
                    .font(.system(size: compact ? 16 : 26))
                    .foregroundStyle(rating >= level ? Cinema.vermilion : Cinema.quiet)
                if let select {
                    Button { select(rating == level ? 0 : level) } label: {
                        icon.frame(width: 42, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(level) 星")
                    .accessibilityAddTraits(rating == level ? .isSelected : [])
                    .accessibilityIdentifier("ticket.star.\(level)")
                } else { icon }
            }
        }
    }
}

struct MovieTicketRow: View {
    let session: CompanionSession
    let item: InboxItem
    let select: () -> Void
    @State private var scores = false
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button(action: select) {
                MovieTicketFace(session: session, item: item)
            }
            .buttonStyle(.plain).accessibilityIdentifier("activity.\(item.id)")
            HStack(spacing: 9) {
                Button(action: select) {
                    HStack(spacing: 9) {
                        TicketRating(rating: item.ticket?.stars ?? 0, compact: true)
                        Divider().frame(height: 15)
                        if let note = item.ticket?.note.filmText {
                            Text(note).lineLimit(1)
                        } else {
                            Label("写短评", systemImage: "pencil.line").lineLimit(1).minimumScaleFactor(0.8)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle()).frame(minHeight: 44)
                }
                .buttonStyle(.plain).font(.footnote).foregroundStyle(Cinema.quiet)
                CinemaDisclosureButton(expanded: $scores, title: "平台评分", color: Cinema.quiet)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if loaded || scores {
                WatchedRatings(session: session, id: item.id, heading: false).cinemaReveal(scores)
            }
        }
        .onChange(of: scores) { if scores { loaded = true } }
        .padding(.horizontal, 13).padding(.top, 14)
    }
}


struct MovieTicketEditor: View {
    let session: CompanionSession
    let item: InboxItem
    let original: MovieTicket
    let opened: Bool
    let refresh: () async -> Void
    @State private var saved: MovieTicket
    @State private var stars: Int
    @State private var note: String
    @State private var showScores: Bool
    @State private var loaded = false
    @State private var connection: String?
    @State private var reading = false
    @State private var attempted = false
    @State private var reload = 0
    @State private var sync = false
    @State private var saving: String?
    @State private var status: String?
    @State private var failure: String?
    @FocusState private var writing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(session: CompanionSession, item: InboxItem, ticket: MovieTicket, opened: Bool, refresh: @escaping () async -> Void) {
        self.session = session
        self.item = item
        original = ticket
        self.opened = opened
        self.refresh = refresh
        _saved = State(initialValue: ticket)
        _stars = State(initialValue: ticket.stars)
        _note = State(initialValue: ticket.note)
        _showScores = State(initialValue: ticket.stars > 0)
    }

    private var edited: Bool { note != saved.note || stars != saved.stars }
    private var conflict: Bool { original.version > saved.version }
    private var length: Int { note.unicodeScalars.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let previous = original.previous {
                let days = Int((item.date.timeIntervalSince1970 - previous) / 86400)
                Text(filmLine(days > 0 ? "距上次观看 \(days) 天" : "24 小时内重看",
                              (original.previousStars ?? 0) > 0 ? "上次评分 \(original.previousStars ?? 0) 星" : nil))
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            }
            ViewThatFits {
                HStack { Text("我的评分").fixedSize(); Spacer(minLength: 6); starsRow }
                VStack(alignment: .leading) { Text("我的评分"); starsRow }
            }.font(.headline)
            if original.pullEnabled == true, connection != nil {
                personalRating
            }
            Divider()
            HStack {
                Text("我的短评").font(.headline)
                Spacer()
                Label("仅自己可见", systemImage: "lock").font(.caption).foregroundStyle(Cinema.quiet)
            }
            TextField("", text: $note, axis: .vertical)
                .lineLimit(3...8).focused($writing).font(.body)
                .padding(12).background(Cinema.wash, in: .rect(cornerRadius: 13))
                .accessibilityLabel("我的短评")
                .onChange(of: note) { status = nil }
            if length > 110 {
                Text("\(length) / 140").font(.caption).foregroundStyle(length > 140 ? Cinema.accent : Cinema.quiet)
            }
            DoubanConnectionView(api: session.api) { value in
                if connection != value { sync = false }
                connection = value
            }.id(reload)
            if connection != nil {
                Toggle("同步到豆瓣", isOn: $sync).disabled(stars == 0 || reading)
                    .font(.subheadline).tint(Cinema.accent).accessibilityIdentifier("ticket.sync")
            }
            if sync {
                Text("豆瓣标记看过，评分更新为 \(stars) 星。短评不上传。")
                    .font(.footnote).foregroundStyle(Cinema.quiet)
            } else if let sent = saved.sentStars {
                Text("上次同步到豆瓣 · \(sent) 星").font(.footnote).foregroundStyle(Cinema.quiet)
            }
            if conflict {
                Text("票根已有更新，请先复制要保留的短评，再载入新版本。").font(.footnote).foregroundStyle(Cinema.accent)
            } else if let failure {
                Text(failure).font(.footnote).foregroundStyle(Cinema.accent)
            }
            HStack(spacing: 16) {
                Spacer()
                if edited || conflict {
                    Button(conflict ? "载入新版本" : "取消") { reset(conflict ? original : saved) }
                }
                Button(saving ?? (sync ? "保存并同步" : edited ? "保存" : status ?? "保存")) {
                    Task { await save() }
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .tint(Cinema.ink).foregroundStyle(Cinema.paper)
                .disabled(reading || conflict || (!edited && !sync) || length > 140)
                .accessibilityIdentifier("ticket.save")
            }.font(.subheadline.weight(.medium))
            Divider()
            CinemaDisclosureButton(expanded: $showScores, title: "平台评分", alignment: .leading, color: Cinema.ink)
            if showScores || loaded {
                WatchedRatings(session: session, id: item.id, heading: false).cinemaReveal(showScores)
            }
        }
        .disabled(saving != nil)
        .task(id: opened && original.pullEnabled == true ? connection : nil) {
            if opened, !attempted, connection != nil, original.needsRatingRead(now: Date().timeIntervalSince1970) {
                await readRating()
            }
        }
        .onChange(of: showScores, initial: true) { if showScores { loaded = true } }
        .onChange(of: original) {
            guard !edited, saving == nil, original.version >= saved.version else { return }
            reset(original)
        }
    }

    private var personalRating: some View {
        HStack(spacing: 10) {
            if !reading, let remote = saved.personalStars {
                Text(remote == 0 ? "豆瓣暂无个人评分" :
                    saved.imported == true ? "评分来自豆瓣" : "我在豆瓣评了 \(remote) 星")
                    .foregroundStyle(Cinema.quiet)
                if remote > 0 && remote != stars && !edited {
                    Button("采用 \(remote) 星") {
                        stars = remote
                        sync = false
                        failure = nil
                        status = nil
                    }
                }
            }
            Spacer(minLength: 0)
            Button(reading ? "正在读取豆瓣评分…" : saved.checkedAt == nil ? "读取豆瓣评分" : "从豆瓣更新") {
                Task { await readRating() }
            }
            .disabled(reading || edited || conflict || sync)
            .accessibilityIdentifier("ticket.pull")
        }.font(.footnote).tint(Cinema.accent)
    }

    private func readRating() async {
        guard let link = connection, !reading, !edited, !sync, !conflict, saving == nil else { return }
        let before = saved
        attempted = true
        reading = true
        failure = nil
        status = nil
        defer { reading = false }
        do {
            let result: MovieTicket = try await session.api.companion("activity/watched/\(item.id)/pull",
                body: ["connection": link, "version": before.version])
            guard !Task.isCancelled, link == connection, saved.version <= result.version else { return }
            if stars == before.stars { stars = result.stars }
            saved = result
            sync = false
            await refresh()
            session.changed()
        } catch {
            if !Task.isCancelled { failure = error.displayMessage }
        }
    }

    private var starsRow: some View {
        TicketRating(rating: stars) { selected in
            stars = selected
            sync = false
            failure = nil
            status = nil
            if stars > 0 {
                withAnimation(CinemaDisclosure.motion(reduceMotion: reduced)) { showScores = true }
            }
        }
    }

    private func reset(_ ticket: MovieTicket) {
        saved = ticket
        stars = ticket.stars
        note = ticket.note
        sync = false
        failure = nil
        status = nil
    }

    private func save() async {
        guard saving == nil, !reading, !conflict, length <= 140 else { return }
        let confirmed = sync
        let approved = confirmed ? connection : nil
        let approvedStars = stars
        let path = "activity/watched/\(item.id)/"
        var stored = false
        var syncing = false
        writing = false
        failure = nil
        defer { saving = nil }
        do {
            if edited {
                saving = "保存中…"
                saved = try await session.api.companion(path + "ticket", body: [
                    "version": saved.version, "stars": stars, "note": note])
                stored = true
                note = saved.note
            }
            if let approved {
                guard saved.stars == approvedStars,
                      let body = saved.doubanRating(confirmed: confirmed, connection: approved) else {
                    sync = false
                    failure = "请先确认票根上的评分"
                    await refresh()
                    return
                }
                syncing = true
                saving = "同步中…"
                saved = try await session.api.companion(path + "sync", body: body)
            }
            sync = false
            status = approved == nil ? "已保存" : "已同步到豆瓣"
        } catch {
            if syncing { connection = nil; reload += 1 }
            sync = false
            let reason: String
            if case let NastoolAPIError.serverMessage(message) = error {
                reason = message
            } else {
                reason = syncing ? "未确认同步结果，请先在豆瓣核对评分。" : error.displayMessage
            }
            failure = (stored ? "票根已保存。" : "") + reason
        }
        await refresh()
        session.changed()
    }
}
