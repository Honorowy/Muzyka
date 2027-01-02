import ActivityKit
import SwiftUI
import WidgetKit

private struct MuzykaEntry: TimelineEntry {
    let date: Date
}

private struct MuzykaProvider: TimelineProvider {
    func placeholder(in context: Context) -> MuzykaEntry {
        MuzykaEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (MuzykaEntry) -> Void) {
        completion(MuzykaEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MuzykaEntry>) -> Void) {
        let entry = MuzykaEntry(date: Date())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(60 * 60))))
    }
}

private struct MuzykaWidgetView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color(red: 0.98, green: 0.176, blue: 0.282))
                Text("Muzyka")
                    .font(.headline)
            }
            Spacer(minLength: 0)
            Text("Twoja muzyka zawsze pod ręką")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Otwórz odtwarzacz")
                .font(.caption.weight(.semibold))
        }
        .padding()
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct MuzykaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MuzykaWidget", provider: MuzykaProvider()) { _ in
            MuzykaWidgetView()
        }
        .configurationDisplayName("Muzyka")
        .description("Szybki dostęp do odtwarzacza.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct PlaybackActivityView: View {
    let context: ActivityViewContext<PlaybackActivityAttributes>

    private var elapsed: Double {
        guard context.state.isPlaying else { return context.state.elapsedSeconds }
        return min(context.state.duration > 0 ? context.state.duration : .greatestFiniteMagnitude,
                   context.state.elapsedSeconds + Date().timeIntervalSince(context.state.updatedAt) * context.state.playbackRate)
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(red: 0.98, green: 0.176, blue: 0.282).gradient)
                .frame(width: 42, height: 42)
                .overlay(Image(systemName: "music.note").font(.title3).foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 3) {
                Text(context.attributes.title)
                    .font(.headline)
                    .lineLimit(1)
                Text(context.attributes.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(timeText(elapsed))
                    ProgressView(value: context.state.duration > 0 ? min(elapsed / context.state.duration, 1) : 0)
                        .tint(Color(red: 0.98, green: 0.176, blue: 0.282))
                    Text(timeText(context.state.duration))
                }
                .font(.caption2.monospacedDigit())
            }
            Spacer(minLength: 4)
            Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                .font(.title3)
                .foregroundStyle(Color(red: 0.98, green: 0.176, blue: 0.282))
        }
        .padding(.vertical, 4)
    }

    private func timeText(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let seconds = Int(value)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

struct MuzykaLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackActivityAttributes.self) { context in
            PlaybackActivityView(context: context)
                .activityBackgroundTint(Color(.secondarySystemBackground))
                .activitySystemActionForegroundColor(Color.primary)
                .widgetURL(URL(string: "muzyka://"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "music.note")
                        .foregroundStyle(Color(red: 0.98, green: 0.176, blue: 0.282))
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.title).lineLimit(1).font(.caption.weight(.semibold))
                        Text(context.attributes.artist).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(timeText(context.state.elapsedSeconds))
                        ProgressView(value: context.state.duration > 0 ? min(context.state.elapsedSeconds / context.state.duration, 1) : 0)
                            .tint(Color(red: 0.98, green: 0.176, blue: 0.282))
                        Text(timeText(context.state.duration))
                    }
                    .font(.caption2.monospacedDigit())
                }
            } compactLeading: {
                Image(systemName: "music.note")
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
            } minimal: {
                Image(systemName: "music.note")
            }
            .widgetURL(URL(string: "muzyka://"))
            .keylineTint(Color(red: 0.98, green: 0.176, blue: 0.282))
        }
    }

    private func timeText(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let seconds = Int(value)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

@main
struct MuzykaWidgets: WidgetBundle {
    var body: some Widget {
        MuzykaWidget()
        MuzykaLiveActivityWidget()
    }
}
