import ActivityKit
import SwiftUI
import WidgetKit

/// The recording on the Lock Screen and in the Dynamic Island: time, distance, pace.
struct RecordingLiveActivityWidget: Widget {
    private static let wine = Color(red: 0x8B / 255, green: 0x2B / 255, blue: 0x49 / 255)
    private static let ink = Color(red: 0xEC / 255, green: 0xE6 / 255, blue: 0xDA / 255)
    private static let muted = Color(red: 0xC3 / 255, green: 0xBA / 255, blue: 0xB4 / 255)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            HStack(alignment: .center, spacing: 14) {
                floatingMark(context.state, size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.state.timeOnly == true ? (context.state.pausedSeconds == nil ? "NAGISEN" : String(localized: "Paused")) : context.attributes.kindName.uppercased())
                        .font(.caption2.weight(.semibold)).foregroundStyle(Self.muted)
                    time(context.state).font(.system(size: 32, design: .serif)).monospacedDigit()
                }
                Spacer()
                if context.state.timeOnly != true {
                    stat(context.state.kilometres.formatted(.number.precision(.fractionLength(2))), "km")
                    stat(context.state.pace, context.state.pausedSeconds == nil ? "" : String(localized: "paused"))
                }
            }
            .foregroundStyle(Self.ink)
            .padding(18)
            .activityBackgroundTint(Color(red: 0.11, green: 0.106, blue: 0.117))
            .activitySystemActionForegroundColor(Self.ink)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    time(context.state).font(.system(size: 24, design: .serif)).monospacedDigit().foregroundStyle(Self.ink)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.timeOnly != true {
                        Text("\(context.state.kilometres.formatted(.number.precision(.fractionLength(2)))) km")
                            .font(.system(size: 24, design: .serif)).monospacedDigit().foregroundStyle(Self.ink)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.pausedSeconds == nil ? (context.state.timeOnly == true ? "" : context.state.pace) : String(localized: "Paused"))
                        .font(.caption).foregroundStyle(Self.muted)
                }
            } compactLeading: {
                floatingMark(context.state, size: 22)
            } compactTrailing: {
                if context.state.timeOnly == true {
                    time(context.state).monospacedDigit().frame(maxWidth: 58)
                } else {
                    Text(context.state.kilometres.formatted(.number.precision(.fractionLength(1))))
                        .monospacedDigit().foregroundStyle(Self.ink)
                }
            } minimal: {
                floatingMark(context.state, size: 20)
            }
        }
    }

    /// The NAGISEN sun drifting up and down with every tick, glowing a little brighter at the top.
    private func floatingMark(_ state: RecordingAttributes.ContentState, size: CGFloat) -> some View {
        RecordingMark(size: size, frame: state.frame, ink: Self.ink, accent: Self.wine)
    }

    private struct RecordingMark: View {
        @Environment(\.accessibilityReduceMotion) private var still
        let size: CGFloat
        let frame: Int
        let ink: Color
        let accent: Color

        var body: some View {
            let up = frame % 2 == 0
            NagisenMark(breath: still || up ? 1 : 0.2, ink: ink, accent: accent)
                .frame(width: size, height: size)
                .offset(y: still ? 0 : up ? -size * 0.22 : size * 0.22)
                .animation(still ? nil : .easeInOut(duration: 2.2), value: frame)
        }
    }

    @ViewBuilder
    private func time(_ state: RecordingAttributes.ContentState) -> some View {
        if let paused = state.pausedSeconds {
            let total = Int(paused)
            Text(total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
                 : String(format: "%d:%02d", total / 60, total % 60))
        } else {
            Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false)
        }
    }

    private func stat(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(value).contentTransition(.numericText()).font(.system(size: 22, design: .serif)).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(Self.muted)
        }
    }
}
