import SwiftUI
import AppKit

// MARK: - Model

enum PomoPhase: String {
    case focus, short, long
}

/// User-set Pomodoro lengths (minutes) and whether focus sessions turn on Do Not Disturb.
struct PomoSettings: Codable, Equatable {
    var focus = 25
    var short = 5
    var long = 15
    var dnd = false

    func length(_ phase: PomoPhase) -> Int {
        switch phase {
        case .focus: return focus * 60
        case .short: return short * 60
        case .long:  return long * 60
        }
    }
}

/// Focus time logged today (seconds) and focus sessions completed today.
struct FocusDay: Codable, Equatable {
    var day: String
    var seconds: Double = 0
    var sessions = 0

    static func key(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
}

struct Pomodoro {
    var phase: PomoPhase = .focus
    var cycle = 1            // 1…4
    var done = 0             // focus sessions finished in the current set of four
    var running = false
    var endsAt = Date.distantPast
    var remaining = 25 * 60
    var total = 25 * 60

    var isFocus: Bool  { phase == .focus }
    var active: Bool   { running || remaining != total }
    var idle: Bool     { !running && remaining == total }
    var progress: Double { total > 0 ? 1 - Double(remaining) / Double(total) : 0 }
    var color: Color   { isFocus ? NT.orange : NT.green }
}

enum Alarm: Equatable {
    case focusDone(cycle: Int)
    case breakDone(nextCycle: Int)
    case reminder(id: UUID, title: String)
}

struct Reminder: Codable, Identifiable {
    var id = UUID()
    var title: String
    var due: Date?
    /// Rings (in the notch, plus a system notification as backup) when `due` arrives.
    var alarm = true
    /// Identifier of the matching item in Apple Reminders (nil until synced).
    var ekID: String?
    /// Recurring reminders move to their next occurrence instead of going away.
    var repeatRule: RepeatRule?
    /// The scheduled time of a snoozed occurrence, so the next one keeps the original time of day.
    var anchor: Date?

    init(title: String, due: Date?, alarm: Bool = true, repeatRule: RepeatRule? = nil) {
        self.title = title
        self.due = due
        self.alarm = alarm
        self.repeatRule = repeatRule
    }

    // Reminders saved before `alarm` existed decode with it on.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        due = try c.decodeIfPresent(Date.self, forKey: .due)
        alarm = try c.decodeIfPresent(Bool.self, forKey: .alarm) ?? true
        ekID = try c.decodeIfPresent(String.self, forKey: .ekID)
        repeatRule = try c.decodeIfPresent(RepeatRule.self, forKey: .repeatRule)
        anchor = try c.decodeIfPresent(Date.self, forKey: .anchor)
    }
}

struct InboxItem: Codable, Identifiable {
    var id = UUID()
    var text: String
    var t: Date
    /// A date set in the review ("Tomorrow") or in the Reminders app; day only, no alarm.
    var due: Date?
    /// Identifier of the matching item in the Brain Dump's Reminders list (nil until synced).
    var ekID: String?
}

/// A captured snip: the PNG saved in ~/Pictures/Notcheee Snips.
struct Snip: Codable, Identifiable {
    var id = UUID()
    var file: String      // path of the PNG
    var size: CGSize      // pixels
    var t: Date

    var url: URL { URL(fileURLWithPath: file) }
}

enum SnipError: Equatable { case permission, noWindow, failed }

/// A task the user can pick to work on, with the time they plan to spend on it.
struct WorkTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var min: Int
}

/// The task currently being worked on; `overdue` flips once its planned time runs out.
struct ActiveTask: Codable {
    var title: String
    var min: Int
    var since: Date
    var overdue = false

    var endsAt: Date { since.addingTimeInterval(Double(min * 60)) }
}

enum RestingVariant: String, Codable { case short, progress }
enum AlertType: String, Codable { case sound, haptic }
enum SnipMode: String { case area, window, screen }
enum NotchDisplay { case compact, activity, capture, review, open, settings, music, alarm }

// MARK: - Persistence

private enum Store {
    static let reminders = "nw2_reminders"
    static let inbox     = "nw2_inbox"
    static let snips     = "nw2_snips"
    static let tasks     = "nw2_tasks"
    static let active    = "nw2_active_task"
    static let alert     = "nw2_alert"
    static let variant   = "nw2_variant"
    static let widgets   = "nw2_widgets"
    static let snips2    = "nw2_snips_v2"
    static let pomo      = "nw2_pomo_settings"
    static let focusDay  = "nw2_focus_day"
    static let prefs     = "nw2_prefs"
    static let dayLog    = "nw2_day_log"
    static let lock      = "nw2_lock_screen"

    static func load<T: Decodable>(_ key: String, default fallback: @autoclosure () -> T) -> T {
        guard let data = UserDefaults.standard.data(forKey: key),
              let value = try? JSONDecoder().decode(T.self, from: data)
        else { return fallback() }
        return value
    }

    static func save<T: Encodable>(_ key: String, _ value: T) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - Main state object

@Observable
@MainActor
final class NotchState {
    static let shared = NotchState()

    // Physical notch + screen (kept current by NotchWindowController)
    var hwWidth: CGFloat = 184
    var hwHeight: CGFloat = 32
    var screenSize = CGSize(width: 1440, height: 900)
    var wallpaper: NSImage?

    private(set) var now = Date()

    // Persisted
    var reminders: [Reminder] {
        didSet {
            Store.save(Store.reminders, reminders)
            // Once synced to Apple Reminders, the Reminders app itself alerts when Notcheee isn't running.
            ReminderNotifier.sync(ReminderSync.shared.isActive ? [] : reminders)
        }
    }
    var inbox: [InboxItem]       { didSet { Store.save(Store.inbox, inbox) } }
    var snips: [Snip]            { didSet { Store.save(Store.snips2, snips) } }
    var tasks: [WorkTask]        { didSet { Store.save(Store.tasks, tasks) } }
    var activeTask: ActiveTask?  { didSet { Store.save(Store.active, activeTask); syncWorkTimer() } }
    var alertType: AlertType     { didSet { Store.save(Store.alert, alertType) } }
    var variant: RestingVariant  { didSet { Store.save(Store.variant, variant) } }
    /// Widgets in the expanded panel, in layout order (see WidgetLayout).
    var widgets: [PlacedWidget]  { didSet { Store.save(Store.widgets, widgets) } }
    var pomoSettings: PomoSettings {
        didSet {
            Store.save(Store.pomo, pomoSettings)
            // A timer that hasn't started yet picks up the new length right away.
            if pomo.idle { pomo = freshPomo(pomo.phase, cycle: pomo.cycle, done: pomo.done, running: false) }
            syncFocusMode()
        }
    }
    /// Live notch, Quick Capture shortcut and end-of-day review settings.
    var prefs: NotchPrefs {
        didSet {
            Store.save(Store.prefs, prefs)
            if prefs.hotKey != oldValue.hotKey { hotKeyFailed = !GlobalHotKey.shared.register(prefs.hotKey) }
            syncPulse()
        }
    }
    /// Lock screen widgets (feature flag, widgets, placement).
    var lockPrefs: LockPrefs {
        didSet {
            Store.save(Store.lock, lockPrefs)
            LockScreenController.shared.prefsChanged()
        }
    }
    /// The screen is locked. Beat listening (a screen-capture audio stream) is never run while locked:
    /// macOS would show "Your screen is being observed" on the lock screen.
    var screenLocked = false { didSet { if screenLocked != oldValue { syncPulse() } } }
    /// What got finished today (reminders, Brain Dump thoughts, Working On tasks).
    private(set) var dayLog: DayLog { didSet { Store.save(Store.dayLog, dayLog) } }
    /// The chosen shortcut couldn't be registered (another app has it).
    var hotKeyFailed = false
    /// Today's focus minutes and sessions, for the Pomodoro card.
    private(set) var focusMinutesToday = 0
    private(set) var focusSessionsToday = 0

    // Transient
    var pomo = Pomodoro() { didSet { syncPomodoroTimer() } }
    var alarm: Alarm? { didSet { syncPulse() } }
    /// Alarms that fired while another one was showing.
    private var alarmQueue: [Alarm] = []
    /// Reminder alarms ring for due times in (lastReminderCheck, now]; starts at launch so missed ones stay quiet.
    @ObservationIgnored private var lastReminderCheck = Date()
    var snipMode: SnipMode = .area
    var capturing = false
    var snipError: SnipError?
    var showSettings = false
    /// Spotify up-next and playlists, shown in place of the widgets.
    var showMusic = false
    /// Short drop-down shown by the collapsed notch (song change, charger, headphones).
    private(set) var activity: LiveActivity? { didSet { syncPulse() } }

    /// The banner to show: a passing one (song change, charger, headphones), or the song pinned at the
    /// top while music plays when the banner is set to "Always".
    var currentActivity: LiveActivity? {
        if let activity { return activity }
        guard prefs.bannerMode == .always, prefs.liveMusic, let m = music, m.playing else { return nil }
        return .music(title: m.title, artist: m.artist, bundleID: m.bundleID)
    }

    /// Listen to the music only while a thumping song banner is on screen.
    private func syncPulse() {
        var musicBanner = false
        if display == .activity, case .music = currentActivity { musicBanner = true }
        if musicBanner && !screenLocked && prefs.bannerThump && prefs.liveBeat { AudioPulse.shared.start() } else { AudioPulse.shared.stop() }
    }
    /// The song playing now (from Music / Spotify announcements), for the short bar.
    var music: MiniTrack? {
        didSet {
            if music?.title != oldValue?.title { SystemMonitor.shared.refreshNowPlayingSoon() }
            syncPulse()
        }
    }
    /// Width of the short bar on each side of the notch. With music and no timer, the right side only
    /// holds the small waveform, so it's narrower than the left (cover + title).
    var compactWings: (left: CGFloat, right: CGFloat) {
        guard variant == .short else { return (0, 0) }
        guard barShowsMusic else { return (75, 75) }
        let timer = pomo.active || activeTask != nil
        return (110, timer ? 75 : 40)
    }

    /// Horizontal shift of the shell that keeps the notch centred when the two sides differ.
    var shellOffset: CGFloat {
        display == .compact ? (compactWings.right - compactWings.left) / 2 : 0
    }

    /// The short bar shows the cover and song while music plays.
    var barShowsMusic: Bool { prefs.barMusic && music?.playing == true && variant == .short }
    /// Quick Capture field (global shortcut).
    var quickCapture = false { didSet { syncPulse() } }
    /// End-of-day review panel.
    var showReview = false {
        didSet {
            syncPulse()
            // Esc closes the review from anywhere while it's showing.
            if showReview != oldValue { GlobalHotKey.shared.setEscape(showReview ? { [weak self] in self?.closeReview(done: false) } : nil) }
        }
    }
    /// Pointer is over the pending-review indicator (shows its label).
    var reviewBadgeHover = false
    /// The indicator beside the notch: only while collapsed.
    var showsReviewBadge: Bool { reviewPending && display == .compact }
    /// The review was shown today but closed with Esc rather than "Done for today".
    var reviewPending: Bool { dayLog.reviewed && dayLog.reviewDone != true && !showReview }
    /// Last problem running the Do Not Disturb shortcuts (shown in Settings).
    var focusModeProblem: String?
    /// Edit mode: widgets can be removed, resized and rearranged, and the basket is shown.
    var editingWidgets = false
    private(set) var hover = false { didSet { syncSettings() } }
    private var focusedInputs: Set<String> = []

    // Hooks installed by the window layer
    @ObservationIgnored var captureHandler: ((SnipMode) -> Void)?
    @ObservationIgnored var resignInputFocus: (() -> Void)?

    @ObservationIgnored private var enterTask: Task<Void, Never>?
    @ObservationIgnored private var leaveTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var focusDay: FocusDay
    @ObservationIgnored private var focusModeOn = false
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    // Hooks installed by the window layer for Quick Capture
    @ObservationIgnored var focusPanel: (() -> Void)?

    /// The app uses `shared`; unit tests make their own.
    init() {
        let now = Date()
        reminders = Store.load(Store.reminders, default: Self.seedReminders(now))
        inbox = Store.load(Store.inbox, default: [
            InboxItem(text: "Try Figma variables for spacing tokens", t: now.addingTimeInterval(-42 * 60)),
            InboxItem(text: "Ask Priya about trip dates", t: now.addingTimeInterval(-3 * 3600)),
        ])
        // Snips whose file was moved or deleted in Finder drop out of the list.
        snips = Store.load(Store.snips2, default: [Snip]()).filter { FileManager.default.fileExists(atPath: $0.file) }
        UserDefaults.standard.removeObject(forKey: Store.snips)   // old placeholder snips, no pixels
        tasks = Store.load(Store.tasks, default: [
            WorkTask(title: "Write project brief", min: 45),
            WorkTask(title: "Review PRs", min: 20),
            WorkTask(title: "Reply to emails", min: 15),
        ])
        activeTask = Store.load(Store.active, default: nil)
        alertType = Store.load(Store.alert, default: .sound)
        variant = Store.load(Store.variant, default: .short)
        widgets = WidgetLayout.pinned(WidgetLayout.decode(UserDefaults.standard.data(forKey: Store.widgets)) ?? WidgetLayout.defaults)
        let pomoSettings = Store.load(Store.pomo, default: PomoSettings())
        self.pomoSettings = pomoSettings
        let today = Store.load(Store.focusDay, default: FocusDay(day: FocusDay.key(now)))
        focusDay = today.day == FocusDay.key(now) ? today : FocusDay(day: FocusDay.key(now))
        focusMinutesToday = Int(focusDay.seconds / 60)
        focusSessionsToday = focusDay.sessions
        pomo = Pomodoro(remaining: pomoSettings.focus * 60, total: pomoSettings.focus * 60)
        prefs = Store.load(Store.prefs, default: NotchPrefs())
        lockPrefs = Store.load(Store.lock, default: LockPrefs())
        let log = Store.load(Store.dayLog, default: DayLog(day: FocusDay.key(now)))
        dayLog = log.day == FocusDay.key(now) ? log : DayLog(day: FocusDay.key(now))
        ReminderNotifier.sync(reminders)
        startTicker()
    }

    private static func seedReminders(_ now: Date) -> [Reminder] {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
        let tomorrow6pm = cal.date(bySettingHour: 18, minute: 0, second: 0, of: tomorrow)
        return [
            Reminder(title: "Pay fees", due: now.addingTimeInterval(40 * 60)),
            Reminder(title: "Submit lab report", due: now.addingTimeInterval(3 * 3600 + 15 * 60)),
            Reminder(title: "Call Rahul", due: tomorrow6pm),
        ]
    }

    // MARK: - Derived

    var inputFocused: Bool { !focusedInputs.isEmpty }
    var isOpen: Bool { !capturing && (hover || inputFocused || editingWidgets) }

    var display: NotchDisplay {
        if alarm != nil { return .alarm }
        if quickCapture { return .capture }
        if showReview { return .review }
        if isOpen { return showSettings ? .settings : showMusic ? .music : .open }
        if currentActivity != nil && !capturing { return .activity }
        return .compact
    }

    /// A physical notch taller than the design's 32pt pushes the panel content down by the difference.
    private var extraTop: CGFloat { max(0, hwHeight - 32) }

    var width: CGFloat {
        switch display {
        case .open, .settings, .music, .review: return min(800, screenSize.width - 32)
        case .activity:        return hwWidth + 2 * Self.activityWing
        case .capture:         return max(hwWidth + 200, 560)
        case .alarm:           return 640
        case .compact:         return hwWidth + compactWings.left + compactWings.right
        }
    }

    var height: CGFloat {
        switch display {
        case .open:     return 506 + extraTop + (editingWidgets ? Self.basketHeight : 0)
        case .settings: return 470 + extraTop
        case .music:    return 506 + extraTop
        case .review:   return 470 + extraTop
        case .activity: return hwHeight + Self.activityStrip
        case .capture:  return hwHeight + 66
        case .alarm:    return 150 + extraTop
        case .compact:  return hwHeight
        }
    }

    var radius: CGFloat {
        switch display {
        case .compact:  return variant == .progress ? 12 : 16
        case .activity: return 22
        default:        return 32
        }
    }

    var nextReminder: Reminder? {
        upcomingReminders.first
    }

    var upcomingReminders: [Reminder] {
        reminders
            .compactMap { r in r.due.map { (r, $0) } }
            .filter { $0.1 > now }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    var showProgressOutline: Bool {
        variant == .progress && display == .compact && (pomo.active || workActive)
    }

    var taskOverdue: Bool { activeTask?.overdue == true }
    var workActive: Bool { activeTask != nil }

    /// 0…1 share of the working-on task's planned time that has elapsed.
    var workProgress: Double {
        guard let t = activeTask else { return 0 }
        return max(0, min(1, now.timeIntervalSince(t.since) / Double(t.min * 60)))
    }

    var workRemaining: Int {
        guard let t = activeTask else { return 0 }
        return max(0, Int(ceil(t.endsAt.timeIntervalSince(now))))
    }

    /// Work timer colour: teal while running (distinct from Pomodoro orange/green), yellow once time's up.
    var workColor: Color { taskOverdue ? NT.yellow : NT.teal }

    // MARK: - Clock / engines

    private func startTicker() {
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        let d = Date()
        if Int(d.timeIntervalSince1970) != Int(now.timeIntervalSince1970) { now = d }
        let dt = max(0, min(1, d.timeIntervalSince(lastTick)))
        lastTick = d
        logFocus(dt, at: d)
        checkReview(d)

        // Pomodoro engine
        if pomo.running {
            let rem = max(0, Int(ceil(pomo.endsAt.timeIntervalSince(d))))
            if rem != pomo.remaining { pomo.remaining = rem }
            if rem == 0 { finishPhase() }
        }

        // Working-on task timer (the system notification is scheduled separately in startTask)
        if let task = activeTask, !task.overdue, d >= task.endsAt {
            activeTask?.overdue = true
        }

        // Reminder alarms
        let since = lastReminderCheck
        lastReminderCheck = d
        let due = reminders
            .filter { r in r.alarm && r.due.map { $0 > since && $0 <= d } == true }
            .sorted { $0.due! < $1.due! }
        for r in due {
            present(.reminder(id: r.id, title: r.title))
        }

        // Recurring reminders that came due without ringing (alarm off, or missed while quit) move on.
        for i in reminders.indices where reminders[i].repeatRule != nil {
            guard let due = reminders[i].due, due <= d, !isRinging(reminders[i].id) else { continue }
            advanceRecurring(i)
        }
    }

    private func isRinging(_ id: UUID) -> Bool {
        if case .reminder(id, _) = alarm { return true }
        return alarmQueue.contains { if case .reminder(id, _) = $0 { true } else { false } }
    }

    /// Moves a recurring reminder to its next occurrence after now (from its scheduled, not snoozed, time).
    private func advanceRecurring(_ i: Int) {
        guard let rule = reminders[i].repeatRule, let due = reminders[i].due else { return }
        reminders[i].due = rule.next(after: reminders[i].anchor ?? due, now: Date())
        reminders[i].anchor = nil
        reminders[i].ekID = ReminderSync.shared.saveReminder(reminders[i])
    }

    // MARK: - Live notch

    /// Drops the collapsed notch down for a moment. Ignored while the panel is open or something
    /// more important (alarm, capture, review) is showing.
    func showActivity(_ a: LiveActivity) {
        guard alarm == nil, !quickCapture, !showReview, !isOpen, !capturing else { return }
        // A pinned song banner already shows the new song.
        if case .music = a, prefs.bannerMode == .always { return }
        activity = a
        activityTask?.cancel()
        activityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(a.duration))
            guard !Task.isCancelled else { return }
            self?.activity = nil
        }
    }

    /// Live notch: width of each side "wing" beside the notch, and the strip below it for the title.
    static let activityWing: CGFloat = 62
    /// Room for the pending-review indicator and its hover label.
    static let reviewBadgeSlot: CGFloat = 210
    static let activityStrip: CGFloat = 34

    // MARK: - Quick Capture

    func openQuickCapture() {
        guard alarm == nil, !capturing else { return }
        if quickCapture { closeQuickCapture(); return }   // the shortcut again closes it
        activity = nil
        quickCapture = true
        focusPanel?()
    }

    func closeQuickCapture() {
        guard quickCapture else { return }
        quickCapture = false
        clearInputFocus()
    }

    // MARK: - End-of-day review

    private func checkReview(_ d: Date) {
        rollDayLog(d)
        guard prefs.reviewEnabled, !dayLog.reviewed, !showReview, alarm == nil, !quickCapture,
              d >= prefs.reviewTime(on: d), !isOpen else { return }
        openReview()
    }

    func openReview() {
        activity = nil
        showReview = true
        dayLog.reviewed = true
    }

    /// `done`: "Done for today". Otherwise (Esc) the review stays pending, with the indicator by the notch.
    func closeReview(done: Bool) {
        if done { dayLog.reviewDone = true }
        showReview = false
        collapse()
    }

    private func rollDayLog(_ d: Date) {
        let key = FocusDay.key(d)
        if dayLog.day != key { dayLog = DayLog(day: key) }
    }

    private func logDone(_ title: String, _ kind: DoneEntry.Kind, planned: Int? = nil, actual: Int? = nil) {
        rollDayLog(Date())
        dayLog.done.append(DoneEntry(title: title, kind: kind, t: Date(), planned: planned, actual: actual))
    }

    /// Reminders whose time passed without being done (non-repeating), for the review.
    var missedReminders: [Reminder] {
        reminders.filter { r in r.repeatRule == nil && r.due.map { $0 <= now } == true }
            .sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }
    }

    /// Moves a missed reminder to the same time tomorrow.
    func moveReminderToTomorrow(_ id: UUID) {
        guard let i = reminders.firstIndex(where: { $0.id == id }) else { return }
        let cal = Calendar.current
        let base = reminders[i].due ?? Date()
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) ?? Date()
        let comps = cal.dateComponents([.hour, .minute], from: base)
        reminders[i].due = cal.date(bySettingHour: comps.hour ?? 9, minute: comps.minute ?? 0, second: 0, of: tomorrow)
        reminders[i].ekID = ReminderSync.shared.saveReminder(reminders[i])
    }

    /// Marks a missed reminder done (completed in Apple Reminders too).
    func completeReminder(_ id: UUID) {
        guard let r = reminders.first(where: { $0.id == id }) else { return }
        ReminderSync.shared.complete(r.ekID)
        reminders.removeAll { $0.id == id }
        logDone(r.title, .reminder)
    }

    /// Brain Dump item → dated tomorrow, staying in its own Reminders list (no time, no alarm).
    func moveThoughtToTomorrow(_ item: InboxItem) {
        let cal = Calendar.current
        guard let i = inbox.firstIndex(where: { $0.id == item.id }),
              let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date())) else { return }
        inbox[i].due = tomorrow
        ReminderSync.shared.setDueDay(inbox[i].ekID, tomorrow)
    }

    // MARK: - Focus log

    private func logFocus(_ dt: TimeInterval, at d: Date) {
        let key = FocusDay.key(d)
        if focusDay.day != key {
            focusDay = FocusDay(day: key)
            publishFocus(save: true)
        }
        guard pomo.running && pomo.isFocus else { return }
        let before = Int(focusDay.seconds / 60)
        focusDay.seconds += dt
        if Int(focusDay.seconds / 60) != before { publishFocus(save: true) }
    }

    private func publishFocus(save: Bool) {
        focusMinutesToday = Int(focusDay.seconds / 60)
        focusSessionsToday = focusDay.sessions
        if save { Store.save(Store.focusDay, focusDay) }
    }

    private func present(_ next: Alarm) {
        if alarm == nil {
            alarm = next
            Alerts.start(alertType)   // rings until the last queued alarm is dismissed
        } else {
            alarmQueue.append(next)
        }
    }

    /// Clears the current alarm and shows the next queued one, or collapses the notch.
    private func dismissAlarm() {
        if alarmQueue.isEmpty {
            alarm = nil
            Alerts.stop()
            collapse()
        } else {
            alarm = alarmQueue.removeFirst()
        }
    }

    private func finishPhase() {
        let finished = pomo
        pomo.running = false
        pomo.remaining = 0
        if finished.isFocus {
            pomo.done = finished.cycle
            focusDay.sessions += 1
            publishFocus(save: true)
        }
        present(finished.isFocus
            ? .focusDone(cycle: finished.cycle)
            : .breakDone(nextCycle: finished.cycle % 4 + 1))
    }

    // MARK: - Pomodoro actions

    func start() {
        pomo.running = true
        pomo.endsAt = Date().addingTimeInterval(TimeInterval(pomo.remaining))
    }

    func pause() {
        pomo.remaining = max(0, Int(ceil(pomo.endsAt.timeIntervalSinceNow)))
        pomo.running = false
    }

    func reset() {
        pomo.running = false
        pomo.remaining = pomo.total
    }

    private func begin(_ phase: PomoPhase, cycle: Int, done: Int) {
        pomo = freshPomo(phase, cycle: cycle, done: done, running: true)
    }

    private func freshPomo(_ phase: PomoPhase, cycle: Int, done: Int, running: Bool) -> Pomodoro {
        let total = pomoSettings.length(phase)
        return Pomodoro(phase: phase, cycle: cycle, done: done, running: running,
                        endsAt: running ? Date().addingTimeInterval(TimeInterval(total)) : .distantPast,
                        remaining: total, total: total)
    }

    func alarmPrimary() {
        guard let alarm else { return }
        switch alarm {
        case .focusDone(let cycle):
            begin(cycle == 4 ? .long : .short, cycle: pomo.cycle, done: pomo.done)
        case .breakDone:
            begin(.focus, cycle: pomo.cycle % 4 + 1, done: pomo.cycle == 4 ? 0 : pomo.done)
        case .reminder(let id, _):
            if let r = reminders.first(where: { $0.id == id }) { logDone(r.title, .reminder) }
            if let i = reminders.firstIndex(where: { $0.id == id }), reminders[i].repeatRule != nil {
                advanceRecurring(i)
            } else {
                ReminderSync.shared.complete(reminders.first { $0.id == id }?.ekID)
                reminders.removeAll { $0.id == id }
            }
        }
        dismissAlarm()
    }

    func alarmSecondary() {
        guard let alarm else { return }
        switch alarm {
        case .reminder(let id, _):
            snoozeReminder(id)
        case .focusDone, .breakDone:
            let c = pomo.cycle
            pomo = freshPomo(.focus, cycle: c % 4 + 1, done: c == 4 ? 0 : pomo.done, running: false)
        }
        dismissAlarm()
    }

    static let snoozeMinutes = 10

    /// Snoozes the reminder that's ringing until `date` (Snooze menu on the alarm).
    func snoozeAlarm(until date: Date) {
        guard case .reminder(let id, _) = alarm else { return }
        snoozeReminder(id, until: date)
        dismissAlarm()
    }

    private func snoozeReminder(_ id: UUID, until date: Date? = nil) {
        guard let i = reminders.firstIndex(where: { $0.id == id }) else { return }
        if reminders[i].repeatRule != nil, reminders[i].anchor == nil { reminders[i].anchor = reminders[i].due }
        reminders[i].due = date ?? Date().addingTimeInterval(Double(Self.snoozeMinutes * 60))
        reminders[i].alarm = true
        reminders[i].ekID = ReminderSync.shared.saveReminder(reminders[i])
    }

    // MARK: - Reminders / Inbox

    func addReminder(title: String, due: Date?, repeatRule: RepeatRule? = nil) {
        var r = Reminder(title: title, due: due, repeatRule: repeatRule)
        r.ekID = ReminderSync.shared.saveReminder(r)
        reminders.append(r)
    }

    func addInbox(_ text: String) {
        var item = InboxItem(text: text, t: Date())
        item.ekID = ReminderSync.shared.saveInbox(item)
        inbox.insert(item, at: 0)
    }

    func completeInbox(_ id: UUID, log: Bool = true) {
        guard let item = inbox.first(where: { $0.id == id }) else { return }
        ReminderSync.shared.complete(item.ekID)
        inbox.removeAll { $0.id == id }
        if log { logDone(item.text, .thought) }
    }

    /// Turns an inbox thought into a reminder; falls back to tomorrow 9 AM when no time is mentioned.
    func remind(_ item: InboxItem) {
        let p = ReminderParser.parse(item.text, now: Date())
        let due = p.due ?? {
            let cal = Calendar.current
            let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
            return cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        }()
        let title = p.title.isEmpty ? item.text : p.title
        if let ekID = item.ekID, let moved = ReminderSync.shared.moveToUpNext(ekID, title: title, due: due) {
            // Same Reminders item, moved from the Brain Dump list to Notcheee with a due time.
            var r = Reminder(title: title, due: due)
            r.ekID = moved
            reminders.append(r)
            inbox.removeAll { $0.id == item.id }
        } else {
            addReminder(title: title, due: due)
            completeInbox(item.id, log: false)
        }
    }

    // MARK: - Apple Reminders sync

    /// Replaces the local lists with what's in Apple Reminders, keeping local IDs stable for the UI.
    func applyRemote(upNext: [SyncedItem], brainDump: [SyncedItem]) {
        let reminderIDs = Dictionary(reminders.compactMap { r in r.ekID.map { ($0, r.id) } }, uniquingKeysWith: { a, _ in a })
        let anchors = Dictionary(reminders.compactMap { r in r.ekID.flatMap { id in r.anchor.map { (id, $0) } } },
                                 uniquingKeysWith: { a, _ in a })
        reminders = upNext.map { item in
            var r = Reminder(title: item.title, due: item.due, alarm: item.hasAlarm, repeatRule: item.repeatRule)
            r.id = reminderIDs[item.ekID] ?? UUID()
            r.anchor = item.repeatRule != nil ? anchors[item.ekID] : nil
            r.ekID = item.ekID
            return r
        }

        let inboxIDs = Dictionary(inbox.compactMap { i in i.ekID.map { ($0, i.id) } }, uniquingKeysWith: { a, _ in a })
        let times = Dictionary(inbox.compactMap { i in i.ekID.map { ($0, i.t) } }, uniquingKeysWith: { a, _ in a })
        inbox = brainDump
            .map { item in
                InboxItem(id: inboxIDs[item.ekID] ?? UUID(), text: item.title,
                          t: times[item.ekID] ?? item.created ?? Date(), due: item.due, ekID: item.ekID)
            }
            .sorted { $0.t > $1.t }

        // Drop alarms for reminders that were completed or deleted elsewhere.
        let live = Set(reminders.map(\.id))
        alarmQueue.removeAll { if case .reminder(let id, _) = $0 { !live.contains(id) } else { false } }
        if case .reminder(let id, _) = alarm, !live.contains(id) { dismissAlarm() }
    }

    /// Re-sends both timers (after sync turns on, or on launch).
    func resyncTimers() {
        syncPomodoroTimer()
        syncWorkTimer()
    }

    /// Runs the user's "Notcheee Focus On/Off" shortcuts so Do Not Disturb follows focus sessions.
    private func syncFocusMode() {
        let want = pomoSettings.dnd && pomo.running && pomo.isFocus
        guard want != focusModeOn else { return }
        focusModeOn = want
        FocusModeShortcuts.run(want) { [weak self] problem in self?.focusModeProblem = problem }
    }

    /// Called at quit: turn Do Not Disturb back off if a focus session left it on.
    func shutdown() {
        Store.save(Store.focusDay, focusDay)
        if focusModeOn { FocusModeShortcuts.runBlocking(false) }
    }

    private func syncPomodoroTimer() {
        syncFocusMode()
        ReminderSync.shared.setTimer(.pomodoro, pomo.running
            ? (pomo.isFocus ? "Focus session complete — take a break" : "Break’s over — back to focus", pomo.endsAt)
            : nil)
    }

    private func syncWorkTimer() {
        guard let task = activeTask, !task.overdue else {
            ReminderSync.shared.setTimer(.work, nil)
            return
        }
        ReminderSync.shared.setTimer(.work, ("Time’s up: \(task.title)", task.endsAt))
    }

    // MARK: - Snips

    func capture() {
        hover = false
        clearInputFocus()
        captureHandler?(snipMode)
    }

    func finishCapture(file: URL, size: CGSize) {
        capturing = false
        snips = Array(([Snip(file: file.path, size: size, t: Date())] + snips).prefix(8))
    }

    /// Removes the snip from Recent and moves its file to the Trash.
    func deleteSnip(_ id: UUID) {
        if let snip = snips.first(where: { $0.id == id }) {
            try? FileManager.default.trashItem(at: snip.url, resultingItemURL: nil)
        }
        snips.removeAll { $0.id == id }
    }

    // MARK: - Up Next

    func deleteReminder(_ id: UUID) {
        ReminderSync.shared.remove(reminders.first { $0.id == id }?.ekID)
        reminders.removeAll { $0.id == id }
        alarmQueue.removeAll { if case .reminder(id, _) = $0 { true } else { false } }
        if case .reminder(id, _) = alarm { dismissAlarm() }
    }

    func toggleReminderAlarm(_ id: UUID) {
        guard let i = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[i].alarm.toggle()
        reminders[i].ekID = ReminderSync.shared.saveReminder(reminders[i])
    }

    // MARK: - Working on

    func addTask(_ task: WorkTask) {
        tasks = tasks.filter { $0.title.caseInsensitiveCompare(task.title) != .orderedSame } + [task]
    }

    func removeTask(_ id: UUID) {
        tasks.removeAll { $0.id == id }
    }

    func startTask(_ task: WorkTask, since: Date = Date()) {
        let active = ActiveTask(title: task.title, min: task.min, since: since)
        activeTask = active
        TaskNotifier.schedule(title: active.title, minutes: active.min, at: active.endsAt)
    }

    func finishTask() {
        if let t = activeTask {
            let actual = max(1, Int((Date().timeIntervalSince(t.since) / 60).rounded()))
            logDone(t.title, .task, planned: t.min, actual: actual)
        }
        activeTask = nil
        TaskNotifier.cancel()
    }

    // MARK: - Prototype controls (menu bar, DEBUG builds)

    /// Puts today's review back in the "pending" state so the indicator shows beside the notch.
    func simulateReviewPending() {
        showReview = false
        dayLog.reviewed = true
        dayLog.reviewDone = nil
        collapse()
    }

    func simulateTimerEnd() {
        pomo.running = true
        pomo.endsAt = Date().addingTimeInterval(3)
        pomo.remaining = 3
    }

    func simulateReminderDue() {
        addReminder(title: "Test reminder with a fairly long title to check the marquee", due: Date().addingTimeInterval(5))
    }

    /// Starts the last task with only 6 seconds of its planned time left.
    func simulateTaskEnding() {
        guard let task = tasks.last else { return }
        startTask(task, since: Date().addingTimeInterval(-Double(task.min * 60 - 6)))
    }

    // MARK: - Widgets (edit mode)

    /// Extra panel height for the widget basket shown below the grid while editing.
    static let basketHeight: CGFloat = 116

    func toggleEditing() {
        editingWidgets.toggle()
        if editingWidgets {
            showSettings = false
            showMusic = false
        }
    }

    /// Adds `kind` at its smallest size that fits: covering `cell` (a "+" spot) or anywhere free.
    func addWidget(_ kind: WidgetKind, at cell: Cell? = nil) {
        guard kind != .launcher, !widgets.contains(where: { $0.kind == kind }),
              let fit = WidgetLayout.fit(kind, covering: cell, in: WidgetLayout.place(widgets).frames) else { return }
        widgets.append(PlacedWidget(kind: kind, size: fit.size, col: fit.at.col, row: fit.at.row))
    }

    /// Adds an app, file/folder or Shortcut tile at a "+" spot.
    func addLauncher(_ launcher: Launcher, at cell: Cell) {
        guard let fit = WidgetLayout.fit(.launcher, covering: cell, in: WidgetLayout.place(widgets).frames) else { return }
        widgets.append(PlacedWidget(kind: .launcher, size: fit.size, col: fit.at.col, row: fit.at.row, launcher: launcher))
    }

    /// Removing leaves its spot empty (a "+" appears there); nothing else moves.
    func removeWidget(_ id: UUID) {
        widgets.removeAll { $0.id == id }
    }

    private func spot(of id: UUID) -> Cell? {
        WidgetLayout.place(widgets).frames.first { $0.id == id }.map { Cell(col: $0.col, row: $0.row) }
    }

    func canResize(_ id: UUID, to size: WidgetSize) -> Bool {
        guard let at = spot(of: id) else { return false }
        return WidgetLayout.apply(widgets, id, at: at, size: size) != nil
    }

    func resizeWidget(_ id: UUID, to size: WidgetSize) {
        guard let at = spot(of: id), let next = WidgetLayout.apply(widgets, id, at: at, size: size) else { return }
        widgets = next
    }

    /// Drops a widget at `cell`, moving whatever is in the way; ignored if the result wouldn't fit.
    @discardableResult
    func moveWidget(_ id: UUID, to cell: Cell) -> Bool {
        guard let w = widgets.first(where: { $0.id == id }),
              let next = WidgetLayout.apply(widgets, id, at: cell, size: w.size) else { return false }
        widgets = next
        return true
    }

    func resetWidgets() {
        widgets = WidgetLayout.pinned(WidgetLayout.defaults)
    }

    // MARK: - Hover / focus

    func pointerEntered() {
        leaveTask?.cancel()
        enterTask?.cancel()
        enterTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            self?.hover = true
        }
    }

    func pointerExited() {
        enterTask?.cancel()
        leaveTask?.cancel()
        leaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            self?.hover = false
        }
    }

    /// Right-click on the notch jumps straight to Settings.
    func openSettings() {
        leaveTask?.cancel()
        hover = true
        showSettings = true
    }

    func collapse() {
        enterTask?.cancel()
        editingWidgets = false
        hover = false
        clearInputFocus()
    }

    func setInputFocus(_ id: String, _ focused: Bool) {
        if focused { focusedInputs.insert(id) } else { focusedInputs.remove(id) }
        syncSettings()
    }

    func clearInputFocus() {
        focusedInputs.removeAll()
        resignInputFocus?()
        syncSettings()
    }

    private func syncSettings() {
        if !hover && !inputFocused {
            showSettings = false
            showMusic = false
        }
        if hover || inputFocused { activity = nil }
        syncPulse()
    }
}
