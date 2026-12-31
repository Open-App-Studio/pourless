import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct PourlessWidgets: WidgetBundle {
    var body: some Widget {
        TallyLiveActivity()
    }
}

/// The live drink tally: a Lock Screen banner on every iPhone, the Dynamic
/// Island on models that have one, and the Smart Stack of a paired Apple Watch
/// (watchOS 11). It has no close button: people swipe it away, like any Live Activity.
struct TallyLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TallyAttributes.self) { context in
            FamilyTally(context: context)
                .activityBackgroundTint(Color(hex: 0x12201A).opacity(0.88))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            Self.island(context)
        }
        .supplementalActivityFamilies([.small])
    }

    /// The app icon on the left and the count on the right, in every size, so
    /// the island grows and shrinks without things trading places.
    static func island(_ context: ActivityViewContext<TallyAttributes>) -> DynamicIsland {
        TallyDrawing.record(context.attributes)
        let state = context.state
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                TallyIcon(size: 40)
                    .padding(.leading, 6)
            }
            DynamicIslandExpandedRegion(.trailing) {
                CountBadge(state: state, size: 40)
                    .padding(.trailing, 6)
            }
            DynamicIslandExpandedRegion(.center) {
                VStack(spacing: 2) {
                    Text(verbatim: context.attributes.title)
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: state.detail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            DynamicIslandExpandedRegion(.bottom) {
                HStack(spacing: 10) {
                    MinusButton(context: context, size: 44, wide: true)
                    PlusButton(context: context, size: 44, wide: true)
                }
                .padding(.top, 6)
            }
        } compactLeading: {
            // As wide as the count, so the island stays centered on the camera.
            CompactSide(camera: .trailing) { TallyIcon(size: 20).frame(width: 22) }
        } compactTrailing: {
            CompactSide(camera: .leading) { CountBadge(state: state, size: 22, fontScale: 0.6) }
        } minimal: {
            // Next to another app's Live Activity there is only room for one: the count says more.
            CountBadge(state: state, size: 24, fontScale: 0.6)
        }
        .keylineTint(Color(hex: state.tint))
    }
}

/// One side of the compact island. iOS cuts off whatever reaches into the rounded end or under the
/// camera, so the content is small enough for the end and keeps a gap to the camera. Where the
/// island is narrow, in landscape and on iPhone Duo, there is only room for the content itself.
private struct CompactSide<Content: View>: View {
    let camera: Edge.Set
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content.padding(camera, 8)
            content
        }
    }
}

/// The Lock Screen layout, or the small one for the Apple Watch Smart Stack.
private struct FamilyTally: View {
    let context: ActivityViewContext<TallyAttributes>
    @Environment(\.activityFamily) private var family

    var body: some View {
        switch family {
        case .small:
            WatchTally(context: context)
        default:
            LockScreenTally(context: context)
        }
    }
}

/// Apple Watch Smart Stack: the count, then −1 and +1.
private struct WatchTally: View {
    let context: ActivityViewContext<TallyAttributes>

    var body: some View {
        HStack(spacing: 8) {
            CountBadge(state: context.state, size: 40)
            Spacer(minLength: 0)
            MinusButton(context: context, size: 40)
            PlusButton(context: context, size: 40)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
    }
}

private struct LockScreenTally: View {
    let context: ActivityViewContext<TallyAttributes>

    var body: some View {
        let state = context.state
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                CountBadge(state: state, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: context.attributes.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(verbatim: state.detail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                MinusButton(context: context, size: 44, wide: true)
                PlusButton(context: context, size: 44, wide: true)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

/// The app icon. The image is 40 points, as large as it is ever drawn here: iOS
/// can refuse to show a Live Activity whose images are bigger than their place.
private struct TallyIcon: View {
    let size: CGFloat

    var body: some View {
        Image("TallyIcon")
            .resizable()
            .frame(width: size, height: size)
            .accessibilityLabel(Text(verbatim: "Pourless"))
    }
}

/// The day's total in the colour of its level, like a day in the app's calendar.
private struct CountBadge: View {
    let state: TallyAttributes.ContentState
    let size: CGFloat
    var fontScale: CGFloat = 0.42

    var body: some View {
        Text(state.total, format: .number)
            .font(.system(size: size * fontScale, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color(hex: state.onTint))
            .contentTransition(.numericText())
            .frame(width: size, height: size)
            .background(Color(hex: state.tint), in: Circle())
            .accessibilityLabel(Text(verbatim: state.totalText))
    }
}

/// −1 and +1 share one look: a quiet round button, so the count is the only colour.
private struct StepButton: View {
    let symbol: String
    let intent: ChangeTallyIntent
    let label: String
    var size: CGFloat = 50
    /// Stretch to fill the row (Lock Screen) instead of staying round.
    var wide = false

    var body: some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: wide ? nil : size, height: size)
                .frame(maxWidth: wide ? .infinity : nil)
                .background(.white.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
    }
}

private struct MinusButton: View {
    let context: ActivityViewContext<TallyAttributes>
    var size: CGFloat = 50
    var wide = false

    var body: some View {
        StepButton(
            symbol: "minus",
            intent: ChangeTallyIntent(day: context.attributes.day, drink: TallyButton.any, change: -1),
            label: context.attributes.labels[TallyButton.removeKey] ?? "−1",
            size: size,
            wide: wide
        )
        .disabled(context.state.total == 0)
        .opacity(context.state.total == 0 ? 0.4 : 1)
    }
}

/// Adds one of the quick tally drink, or one drink when only the total is counted.
private struct PlusButton: View {
    let context: ActivityViewContext<TallyAttributes>
    var size: CGFloat = 50
    var wide = false

    var body: some View {
        let drink = context.state.quickDrink
        StepButton(
            symbol: "plus",
            intent: ChangeTallyIntent(day: context.attributes.day, drink: drink, change: 1),
            label: context.attributes.labels[drink] ?? "+1",
            size: size,
            wide: wide
        )
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
