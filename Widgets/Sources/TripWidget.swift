import ActivityKit
import SwiftUI
import WidgetKit

@main
struct Widgets: WidgetBundle {
    var body: some Widget { TripWidget() }
}

/// What comes next on the trip, outside the app.
struct TripWidget: Widget {
    private static let accent = Color(hex: "B3126B")
    /// The accent on black.
    private static let pink = Color(hex: "FF6FB8")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TripActivity.self) { context in
            TripView(name: context.attributes.name, state: context.state, isStale: context.isStale)
                .foregroundStyle(.white)
                .activityBackgroundTint(Self.accent)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: state.symbol).font(.system(size: 34, weight: .bold)).foregroundStyle(Self.pink).padding(.leading, 4) }
                DynamicIslandExpandedRegion(.trailing) { if let line = state.line { Badge(line: line).padding(.trailing, 4) } }
                DynamicIslandExpandedRegion(.center) { Text(state.main).font(.title2.bold()).monospacedDigit().lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        Text(state.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                        Text([state.note, state.arrive].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            } compactLeading: {
                Image(systemName: state.symbol).fontWeight(.bold).foregroundStyle(Self.pink)
            } compactTrailing: {
                Text(state.main).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: 72)
            } minimal: {
                Image(systemName: state.symbol).fontWeight(.bold).foregroundStyle(Self.pink)
            }
            .keylineTint(Self.pink)
        }
        // The watch's Smart Stack
        .supplementalActivityFamilies([.small])
    }
}

private struct TripView: View {
    let name: String
    let state: TripActivity.ContentState
    /// The app hasn't said anything for a while: the system has stopped it.
    let isStale: Bool
    @Environment(\.activityFamily) private var family

    var body: some View {
        if isStale { stale } else if family == .small { small } else { medium }
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: state.symbol).font(.system(size: 38, weight: .bold)).frame(minWidth: 46).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(state.main).font(.title.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Text(state.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if let line = state.line { Badge(line: line) }
                Text(state.note.isEmpty ? "To " + name : state.note).lineLimit(1)
                Spacer(minLength: 8)
                Text(state.arrive).monospacedDigit().lineLimit(1).layoutPriority(1)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(16)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: state.symbol).font(.system(size: 24, weight: .bold)).frame(minWidth: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(state.main).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    Text(state.title).font(.footnote.weight(.semibold)).lineLimit(state.line == nil ? 2 : 1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                if let line = state.line { Badge(line: line) }
                Text(state.note.isEmpty ? state.arrive : state.note).font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stale: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("To " + name).font(.headline).lineLimit(1)
            Text("Open Wayfinder to go on").font(.subheadline)
        }
        .padding(family == .small ? 10 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The sign of a bus or train line.
private struct Badge: View {
    let line: TripActivity.ContentState.Line

    var body: some View {
        Text(line.sign)
            .font(.footnote.bold())
            .lineLimit(1)
            .foregroundStyle(line.isLight ? .black : .white)
            .padding(.horizontal, 6)
            .frame(minWidth: 28, minHeight: 22)
            .background(Color(hex: line.color), in: .rect(cornerRadius: 6))
            // Some lines have nearly the background's color
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.6), lineWidth: 1))
    }
}

private extension Color {
    /// From six hex digits, or gray when they aren't.
    init(hex: String) {
        let v = UInt32(hex, radix: 16) ?? 0x808080
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}
