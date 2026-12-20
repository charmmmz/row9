@preconcurrency import ActivityKit
import SwiftUI
import UIKit
import WidgetKit

struct Row9StatusEntry: TimelineEntry {
    let date: Date
}

struct Row9StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> Row9StatusEntry {
        Row9StatusEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (Row9StatusEntry) -> Void) {
        completion(Row9StatusEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Row9StatusEntry>) -> Void) {
        completion(Timeline(entries: [Row9StatusEntry(date: .now)], policy: .never))
    }
}

struct Row9StatusWidgetView: View {
    let entry: Row9StatusEntry

    var body: some View {
        Text("Row 9")
            .font(.headline)
            .containerBackground(.background, for: .widget)
    }
}

struct Row9StatusWidget: Widget {
    let kind = "Row9StatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Row9StatusProvider()) { entry in
            Row9StatusWidgetView(entry: entry)
        }
        .configurationDisplayName("Row 9")
        .description("Quick Row 9 status.")
    }
}

struct DownloadLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            TransferTicket(display: context.ticket)
                .activityBackgroundTint(.clear)
                .activitySystemActionForegroundColor(Cinema.ink)
                .widgetURL(context.destination)
        } dynamicIsland: { context in
            DynamicIsland {
                // Give the poster and title the entire width below the camera cutout.
                DynamicIslandExpandedRegion(.bottom) {
                    ExpandedTicket(display: context.ticket, activityID: context.activityID)
                }
            } compactLeading: {
                TicketPoster(attributes: context.attributes, width: 23, height: 23)
            } compactTrailing: {
                CompactProgress(display: context.ticket)
            } minimal: {
                MiniProgress(display: context.ticket)
            }
            .widgetURL(context.destination)
            .keylineTint(Cinema.vermilion.opacity(0.45))
        }
    }
}

private extension ActivityViewContext where Attributes == DownloadActivityAttributes {
    var ticket: DownloadPresentation {
        DownloadPresentation(attributes: attributes, state: state, stale: isStale)
    }
    var destination: URL? {
        URL(string: "row9://live/" + activityID)
    }
}

private struct CompactProgress: View {
    let display: DownloadPresentation
    var body: some View {
        ViewThatFits(in: .horizontal) {
            Group {
                if display.paused { Image(systemName: "pause.fill") }
                else if display.progress >= 100 { Image(systemName: "tray.and.arrow.down.fill") }
                else { Text(display.percentage).monospacedDigit() }
            }
            .font(.caption.weight(.semibold)).fixedSize()
            MiniProgress(display: display)
        }
        .foregroundStyle(Cinema.accent)
        .environment(\.colorScheme, .dark)
    }
}

private struct MiniProgress: View {
    let display: DownloadPresentation
    var body: some View {
        ZStack {
            Circle().stroke(Cinema.vermilion.opacity(0.24), lineWidth: 2)
            Circle().trim(from: 0, to: display.progress / 100)
                .stroke(Cinema.vermilion, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: display.paused ? "pause.fill" : "arrow.down")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(Cinema.accent)
        }
        .frame(width: 21, height: 21).padding(2)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display.status + "，" + display.percentage)
    }
}

@main
struct Row9Widgets: WidgetBundle {
    var body: some Widget {
        Row9StatusWidget()
        DownloadLiveActivityWidget()
    }
}
