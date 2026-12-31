import ActivityKit
import Foundation
import Observation
import UIKit

/// Starts, schedules, updates and ends the Live Activity that counts drinks
/// from the Lock Screen and the Dynamic Island. Nothing is sent to a server:
/// there is no push token, and every update comes from this app on this iPhone.
///
/// There is no switch for it in the app: it is on wherever iOS allows Live
/// Activities, and elsewhere the daily reminder is a plain notification.
///
/// From iOS 26 the tally is scheduled to pop up with each daily reminder and is
/// not there the rest of the day. Earlier versions can't schedule one, so there
/// it starts when the app is opened. Either way it stays on the Lock Screen and
/// in the Dynamic Island until it is swiped away or iOS ends it.
@Observable
final class LiveTally {
    static let shared = LiveTally()

    private(set) var isRunning = false

    /// Live Activities last at most 8 hours; a tally older than that is stale.
    private let lifetime: TimeInterval = 8 * 60 * 60
    /// Reminders ahead that get a scheduled tally, so it still pops up on days the app isn't opened.
    private let scheduledAhead = 3
    /// How long iOS keeps the pop-up open in the Dynamic Island. It counts from the moment the
    /// tally starts, not from when it is drawn, and an app can't choose a longer time.
    private let popUpLength: TimeInterval = 6
    /// A tally drawn later than this after its start gets the full pop-up time again.
    private let slowDrawing: TimeInterval = 2
    /// How long after the start the app waits for the tally to be drawn.
    private let longestDrawing: TimeInterval = 15
    /// About how long iOS takes to launch the app when a tally starts.
    private let launchTime: TimeInterval = 1.5
    /// How long after a tap iOS may take to hand it to the app.
    private let tapDelay: TimeInterval = 4
    /// Runs the work one job at a time, so overlapping refreshes can't schedule a tally twice.
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// What each tally was last told to show, by activity id.
    @ObservationIgnored private var sent: [String: TallyAttributes.ContentState] = [:]
    /// When the pop-up of a tally closes, by activity id.
    @ObservationIgnored private var openUntil: [String: Date] = [:]
    /// Tallies whose start the app is waiting for, by activity id.
    @ObservationIgnored private var followed: Set<String> = []

    /// When the app last started a tally itself (before iOS 26), in seconds since 1970; 0 if never.
    private var startedAt: TimeInterval {
        get { UserDefaults.standard.double(forKey: "liveTallyStartedAt") }
        set { UserDefaults.standard.set(newValue, forKey: "liveTallyStartedAt") }
    }

    /// The day whose tally was swiped away, so opening the app again that day
    /// doesn't bring it back. Only needed before iOS 26, where the app starts it.
    private var dismissedDay: String? {
        get { UserDefaults.standard.string(forKey: "liveTallyDismissedDay") }
        set { UserDefaults.standard.set(newValue, forKey: "liveTallyDismissedDay") }
    }

    /// False where Live Activities aren't supported or are turned off for Pourless in iOS Settings.
    private var isAllowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// True from iOS 26, where the tally pops up with the reminder. Scheduling
    /// needs the iOS 26 SDK (Xcode 26), so an older Xcode builds the Lock Screen
    /// behaviour for every version instead.
    private static var popsUpWithReminder: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Called when the app comes to the front. Before iOS 26, keeps a tally for
    /// today running unless it was swiped away (iOS ends each one after 8 hours, and
    /// at midnight the day moves on). From iOS 26 `sync()` does the scheduling.
    func resume() {
        guard !Self.popsUpWithReminder, AppSettings.shared.hasOnboarded else { return }
        enqueue { [self] in
            let today = DayKey.today
            guard isAllowed, dismissedDay != today.string else { return }
            let running = Activity<TallyAttributes>.activities.contains {
                $0.activityState == .active && $0.attributes.day == today.string
            }
            guard !running else { return }
            // Gone before iOS would have ended it: it was swiped off the Lock Screen.
            let started = Date(timeIntervalSince1970: startedAt)
            if DayKey(started) == today, Date() < started.addingTimeInterval(lifetime) {
                dismissedDay = today.string
                return
            }
            start(day: today)
        }
    }

    /// Brings every tally, scheduled ones included, in line with the journal and settings.
    func sync() {
        enqueue { [self] in
            await update()
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) { await schedulePopUps() }
            #endif
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            let previous = queue
            queue = Task { @MainActor in
                await previous?.value
                await work()
            }
        }
    }

    #if compiler(>=6.2)
    /// Keeps a tally scheduled for each of the next few reminders, and drops
    /// scheduled ones whose reminder moved or went away.
    @available(iOS 26.0, *)
    @MainActor
    private func schedulePopUps() async {
        var wanted: [String: (day: DayKey, date: Date)] = [:]
        if isAllowed {
            // A day whose tally already popped up doesn't get a second one if the reminder time moves.
            let shown = Set(Activity<TallyAttributes>.activities
                .filter { $0.activityState == .active || $0.activityState == .stale }
                .map(\.attributes.day))
            for slot in ReminderScheduler.shared.upcomingSlots(limit: scheduledAhead) where !shown.contains(slot.day.string) {
                wanted["\(slot.day.string) \(Int(slot.date.timeIntervalSince1970))"] = slot
            }
        }
        for activity in Activity<TallyAttributes>.activities where activity.activityState == .pending {
            if wanted.removeValue(forKey: activity.attributes.slot) == nil {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        for (key, slot) in wanted.sorted(by: { $0.value.date < $1.value.date }) {
            let content = ActivityContent(state: Self.state(for: slot.day), staleDate: slot.date.addingTimeInterval(lifetime))
            do {
                _ = try Activity.request(
                    attributes: Self.attributes(day: slot.day, slot: key),
                    content: content,
                    pushType: nil,
                    style: .standard,
                    alertConfiguration: Self.popUpAlert,
                    start: max(slot.date.addingTimeInterval(-TallyAttributes.headStart), Date().addingTimeInterval(1))
                )
            } catch {
                break // iOS limits how many can wait; the rest get scheduled on a later refresh.
            }
        }
        followPopUps()
        refreshRunning()
    }
    #endif

    /// Shown with the pop-up. It is silent: the reminder notification that
    /// arrives at the same moment already plays a sound.
    private static var popUpAlert: AlertConfiguration {
        AlertConfiguration(
            title: "Live tally",
            body: "Add drinks here without opening the app.",
            sound: .named("silence.caf")
        )
    }

    /// Starts a tally for `day` now and then ends any other. Does nothing if iOS refuses.
    @MainActor
    private func start(day: DayKey) {
        guard isAllowed else { return }
        let content = ActivityContent(state: Self.state(for: day), staleDate: Date().addingTimeInterval(lifetime))
        let previous = Activity<TallyAttributes>.activities
        do {
            _ = try Activity.request(attributes: Self.attributes(day: day), content: content, pushType: nil)
        } catch {
            return
        }
        startedAt = Date().timeIntervalSince1970
        Task {
            for activity in previous {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            refreshRunning()
        }
        isRunning = true
    }

    /// Called from the Live Activity buttons.
    @MainActor
    func apply(day raw: String, drink: String, change: Int) async {
        guard let day = DayKey(string: raw) else { return }
        let store = LogStore.shared
        var entry = store.entry(day) ?? DayEntry()
        if change > 0 {
            if let type = DrinkType(rawValue: drink) {
                entry[type] += change
            } else {
                entry.setTotal(entry.total + change)
            }
        } else if change < 0 {
            // Undo the quick tally drink first, so "+1 beer, −1" leaves the day as it was.
            let quick = AppSettings.shared.trackDrinkTypes ? AppSettings.shared.quickAddType : .other
            if entry[quick] > 0 {
                entry[quick] += change
            } else {
                entry.setTotal(entry.total + change)
            }
        }
        store.set(entry, for: day)
        await update(tapped: raw)
    }

    /// Whether a tap that arrives now should keep the pop-up open: it is about to close, or closed
    /// after the tap was made. Not before that, because the island folds and unfolds each time.
    /// False for a tally opened by hand, which stays open by itself.
    private func needsMoreTime(_ activity: Activity<TallyAttributes>) -> Bool {
        guard activity.activityState == .active else { return false }
        guard let closes = openUntil[activity.id] ?? activity.attributes.popUpStart?.addingTimeInterval(popUpLength) else { return false }
        return (-tapDelay ..< popUpLength / 2).contains(closes.timeIntervalSinceNow)
    }

    /// Follows the scheduled tallies, so the pop-up gets its full time even if drawing takes long.
    ///
    /// iOS counts that time from the start, and drawing the first tally of the day can take most of
    /// it. It also wakes the app, or launches it, as a scheduled tally starts. The app then stays
    /// awake until the extension draws, and asks for the pop-up again if that took long. Once the
    /// pop-up is on screen the app leaves it alone, because the island would fold and unfold.
    @MainActor
    func followPopUps() {
        for activity in Activity<TallyAttributes>.activities where !followed.contains(activity.id) {
            guard let planned = activity.attributes.popUpStart else { continue }
            followed.insert(activity.id)
            // In the background the app gets little processor time, and every tenth of a second counts here.
            Task(priority: .userInitiated) { @MainActor in
                // iOS can start a tally a few seconds late. One that is active by now is why the app was launched.
                var start = max(planned, Date().addingTimeInterval(-launchTime))
                if activity.activityState != .active {
                    // One whose reminder moved or went away ends without ever becoming active.
                    for await state in activity.activityStateUpdates where [.active, .ended, .dismissed].contains(state) { break }
                    start = Date()
                }
                await waitForDrawing(of: activity, planned: planned, start: start)
            }
        }
    }

    @MainActor
    private func waitForDrawing(of activity: Activity<TallyAttributes>, planned: Date, start: Date) async {
        guard activity.activityState == .active, Date() < planned.addingTimeInterval(longestDrawing) else { return }
        var drawn = TallyDrawing.time ?? .distantPast
        let isOnScreen = drawn >= planned
        openUntil[activity.id] = (isOnScreen ? drawn : start).addingTimeInterval(popUpLength)
        guard !isOnScreen else { return }
        var awake = UIBackgroundTaskIdentifier.invalid
        awake = UIApplication.shared.beginBackgroundTask(withName: "Live tally") {
            UIApplication.shared.endBackgroundTask(awake)
            awake = .invalid
        }
        defer { UIApplication.shared.endBackgroundTask(awake) }
        while drawn < planned {
            guard Date() < planned.addingTimeInterval(longestDrawing) else { return }
            try? await Task.sleep(for: .milliseconds(50))
            drawn = TallyDrawing.time ?? .distantPast
        }
        guard drawn > start.addingTimeInterval(slowDrawing), activity.activityState == .active,
              UIApplication.shared.applicationState == .background else { return }
        openUntil[activity.id] = Date().addingTimeInterval(popUpLength)
        await activity.update(activity.content, alertConfiguration: Self.popUpAlert)
    }

    /// `tapped` is the day whose − or + was just pressed, if that is why the tallies change.
    @MainActor
    private func update(tapped: String? = nil) async {
        let now = Date()
        for activity in Activity<TallyAttributes>.activities {
            guard let day = DayKey(string: activity.attributes.day),
                  now.timeIntervalSince(day.date()) < 36 * 60 * 60 else {
                // A tally from an earlier day that the system has not removed yet.
                await activity.end(nil, dismissalPolicy: .immediate)
                continue
            }
            // Every update makes iOS draw the tally again, so taps pile up if tallies that
            // didn't change (the ones waiting for the coming days) are updated as well.
            let state = Self.state(for: day)
            guard state != (sent[activity.id] ?? activity.content.state) else { continue }
            sent[activity.id] = state
            let content = ActivityContent(state: state, staleDate: activity.content.staleDate)
            if activity.attributes.day == tapped, needsMoreTime(activity) {
                // Alerting again gives the pop-up its full time; otherwise it closes between two taps.
                openUntil[activity.id] = Date().addingTimeInterval(popUpLength)
                await activity.update(content, alertConfiguration: Self.popUpAlert)
            } else {
                await activity.update(content)
            }
        }
        refreshRunning()
    }

    @MainActor
    private func refreshRunning() {
        isRunning = Activity<TallyAttributes>.activities.contains { $0.activityState == .active }
    }

    @MainActor
    private static func state(for day: DayKey) -> TallyAttributes.ContentState {
        let settings = AppSettings.shared
        let entry = LogStore.shared.entry(day)
        let total = entry?.total ?? 0
        let level = settings.scale.level(total)
        let detail: String
        if entry == nil {
            detail = String(localized: "Not logged yet")
        } else if settings.trackDrinkTypes, let entry, total > 0 {
            detail = entry.breakdown
        } else {
            detail = String(localized: level.name)
        }
        // A day not logged yet gets a neutral badge, so it doesn't read as a dry day.
        let unlogged: UInt32 = 0x4A5A52
        return TallyAttributes.ContentState(
            total: total,
            totalText: String(localized: "\(total) drinks"),
            detail: detail,
            tint: entry == nil ? unlogged : settings.palette.hex(level),
            onTint: entry == nil ? 0xFFFFFF : settings.palette.onFillHex(level),
            quickDrink: settings.trackDrinkTypes ? settings.quickAddType.rawValue : TallyButton.any
        )
    }

    @MainActor
    private static func attributes(day: DayKey, slot: String = "") -> TallyAttributes {
        TallyAttributes(day: day.string, title: Fmt.longDay(day), labels: labels(), slot: slot)
    }

    @MainActor
    private static func labels() -> [String: String] {
        var labels: [String: String] = [
            TallyButton.any: String(localized: "Add a drink"),
            TallyButton.removeKey: String(localized: "Remove one"),
        ]
        for type in DrinkType.allCases {
            labels[type.rawValue] = String(localized: "Add one: \(String(localized: type.name))")
        }
        return labels
    }
}
