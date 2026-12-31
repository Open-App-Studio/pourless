import ActivityKit
import AppIntents
import Foundation
import notify

// Compiled into both the app and the widget extension.
//
// The widget extension only draws the Live Activity. Every word it shows is
// localized by the app and passed in here, so the extension needs no strings of
// its own. The buttons run `LiveActivityIntent`s, which iOS performs in the
// app's process: the journal never leaves the app's own container.

/// A running count of drinks for one day, on the Lock Screen and in the Dynamic Island.
struct TallyAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var total: Int
        /// "3 drinks"
        var totalText: String
        /// "🍺 2 · 🍷 1", or the level name when drink types are off.
        var detail: String
        /// Fill colour of the day's level, and the text colour that reads on it.
        var tint: UInt32
        var onTint: UInt32
        /// What the +1 button adds: a `DrinkType` raw value, or `TallyButton.any`.
        var quickDrink: String
    }

    /// The day the drinks are counted on, "yyyy-MM-dd". A night out that runs
    /// past midnight still counts on the evening it started.
    var day: String
    /// "Thursday, 10 December"
    var title: String
    /// Accessibility labels, keyed by `TallyButton.labelKey`.
    var labels: [String: String]
    /// The reminder this tally pops up with (day and time); empty for one started straight away.
    var slot: String = ""

    /// How long before the reminder a scheduled tally starts. iOS takes one to two seconds to
    /// draw it, while the notification shows at once: this way they arrive almost together.
    static let headStart: TimeInterval = 1.5

    /// When this tally is due to pop up; nil for one started straight away.
    var popUpStart: Date? {
        slot.split(separator: " ").last.flatMap { TimeInterval($0) }
            .map { Date(timeIntervalSince1970: $0 - Self.headStart) }
    }
}

enum TallyButton {
    /// A drink with no type, for people who only count the total.
    static let any = "any"
    static let removeKey = "remove"
}

/// When the extension first drew the latest pop-up. The time is kept with a Darwin notification
/// name: it stays on the iPhone, and the app can still read it if iOS launches it after the drawing.
enum TallyDrawing {
    private static let token: Int32 = {
        var token: Int32 = 0
        notify_register_check("io.github.dudo50.pourless.tally-drawing", &token)
        return token
    }()

    static var time: Date? {
        var milliseconds: UInt64 = 0
        notify_get_state(token, &milliseconds)
        return milliseconds == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    /// Called by the extension each time it draws a tally.
    static func record(_ tally: TallyAttributes) {
        guard let start = tally.popUpStart, (time ?? .distantPast) < start else { return }
        notify_set_state(token, UInt64(Date().timeIntervalSince1970 * 1000))
    }
}

/// Adds or removes one drink from the tally.
struct ChangeTallyIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Change live tally"
    static let isDiscoverable = false

    @Parameter(title: "Tally day") var day: String
    @Parameter(title: "Tally drink") var drink: String
    @Parameter(title: "Tally change") var change: Int

    init() {}

    init(day: String, drink: String, change: Int) {
        self.day = day
        self.drink = drink
        self.change = change
    }

    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await LiveTally.shared.apply(day: day, drink: drink, change: change)
        #endif
        return .result()
    }
}
