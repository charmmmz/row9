import SwiftUI

struct PlaybackBadge: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    var body: some View {
        HStack(spacing: 2) {
            bar(rest: 0.55, duration: 0.88)
            bar(rest: 1, duration: 0.68, reversed: true)
            bar(rest: 0.7, duration: 0.78)
        }
        .foregroundStyle(Cinema.paper)
        .frame(width: 18, height: 18)
        .background(Cinema.accent, in: Circle())
        .padding(2)
        .background(Cinema.paper, in: Circle())
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @ViewBuilder private func bar(rest: CGFloat, duration: Double, reversed: Bool = false) -> some View {
        let line = Capsule().frame(width: 2, height: 10)
        if playing && !reduceMotion && phase == .active {
            PhaseAnimator([false, true]) { high in
                line.scaleEffect(x: 1, y: high != reversed ? 1 : 0.35)
            } animation: { _ in
                .easeInOut(duration: duration)
            }
        } else {
            line.scaleEffect(x: 1, y: rest)
        }
    }
}

struct PlaybackMenu: View {
    let sessions: [MobilePlaybackSession]
    let api: NastoolAPIClient

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("正在播放").font(.subheadline.bold())
                Spacer()
                Text("\(sessions.count) 台设备").font(.caption).foregroundStyle(Cinema.quiet)
            }
            ForEach(sessions) { session in
                HStack(spacing: 12) {
                    HomeAuthenticatedRemoteImage(path: session.imagePath, baseURL: api.baseURL, api: api)
                        .frame(width: 36, height: 54)
                        .clipShape(.rect(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(session.title.isEmpty ? "正在播放" : session.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(session.isPaused ? "已暂停" : PlaybackDisplay.format(seconds: session.positionSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(Cinema.quiet)
                                .layoutPriority(1)
                        }
                        Text(PlaybackDisplay.detailText(for: session))
                            .font(.caption)
                            .foregroundStyle(Cinema.quiet)
                            .lineLimit(1)
                        if session.durationSeconds > 0 {
                            ProgressView(value: PlaybackDisplay.progressValue(for: session))
                                .tint(Cinema.accent)
                                .accessibilityValue(PlaybackDisplay.timeText(for: session))
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 12)
    }
}

enum PlaybackDisplay {
    static func progressValue(for session: MobilePlaybackSession) -> Double {
        min(1, max(0, session.progress / 100))
    }

    static func detailText(for session: MobilePlaybackSession) -> String {
        [session.subtitle ?? "", session.device, session.client]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    static func timeText(for session: MobilePlaybackSession) -> String {
        "\(format(seconds: session.positionSeconds)) / \(format(seconds: session.durationSeconds))"
    }

    static func format(seconds: Int) -> String {
        let safeSeconds = max(0, seconds)
        let hours = safeSeconds / 3600
        let minutes = (safeSeconds % 3600) / 60
        let remainingSeconds = safeSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        }
        return String(format: "%d:%02d", minutes, remainingSeconds)
    }
}
