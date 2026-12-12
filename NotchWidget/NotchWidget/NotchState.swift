import SwiftUI
import AppKit

// MARK: - Model

enum PomoPhase: String {
    case focus, short, long

    var length: Int {
        switch self {
        case .focus: return 25 * 60
        case .short: return 5 * 60
        case .long:  return 15 * 60
        }
    }
}

struct Pomodoro {
    var phase: PomoPhase = .focus
    var cycle = 1            // 1…4
    var done = 0             // focus sessions finished in the current set of four
    var running = false
    var endsAt = Date.distantPast
    var remaining = PomoPhase.focus.length
    var total = PomoPhase.focus.length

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

    init(title: String, due: Date?, alarm: Bool = true) {
        self.title = title
        self.due = due
        self.alarm = alarm
    }

    // Reminders saved before `alarm` existed decode with it on.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        due = try c.decodeIfPresent(Date.self, forKey: .due)
        alarm = try c.decodeIfPresent(Bool.self, forKey: .alarm) ?? true
        ekID = try c.decodeIfPresent(String.self, forKey: .ekID)
    }
}

struct InboxItem: Codable, Identifiable {
    var id = UUID()
    var text: String
    var t: Date
    /// Identifier of the matching item in the Brain Dump's Reminders list (nil until synced).
    var ekID: String?
}

struct Snip: Codable, Identifiable {
    var id = UUID()
    var rect: CGRect      // top-left origin, in screen points
    var screen: CGSize    // screen size at capture time
    var t: Date
}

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
enum NotchDisplay { case compact, open, settings, alarm }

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
    var snips: [Snip]            { didSet { Store.save(Store.snips, snips) } }
    var tasks: [WorkTask]        { didSet { Store.save(Store.tasks, tasks) } }
    var activeTask: ActiveTask?  { didSet { Store.save(Store.active, activeTask); syncWorkTimer() } }
    var alertType: AlertType     { didSet { Store.save(Store.alert, alertType) } }
    var variant: RestingVariant  { didSet { Store.save(Store.variant, variant) } }
    /// Widgets in the expanded panel, in layout order (see WidgetLayout).
    var widgets: [PlacedWidget]  { didSet { Store.save(Store.widgets, widgets) } }

    // Transient
    var pomo = Pomodoro() { didSet { syncPomodoroTimer() } }
    var alarm: Alarm?
    /// Alarms that fired while another one was showing.
    private var alarmQueue: [Alarm] = []
    /// Reminder alarms ring for due times in (lastReminderCheck, now]; starts at launch so missed ones stay quiet.
    @ObservationIgnored private var lastReminderCheck = Date()
    var snipMode: SnipMode = .area
    var capturing = false
    var showSettings = false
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

    private init() {
        let now = Date()
        reminders = Store.load(Store.reminders, default: Self.seedReminders(now))
        inbox = Store.load(Store.inbox, default: [
            InboxItem(text: "Try Figma variables for spacing tokens", t: now.addingTimeInterval(-42 * 60)),
            InboxItem(text: "Ask Priya about trip dates", t: now.addingTimeInterval(-3 * 3600)),
        ])
        snips = Store.load(Store.snips, default: [
            Snip(rect: CGRect(x: 180, y: 140, width: 520, height: 320), screen: CGSize(width: 1440, height: 900), t: now.addingTimeInterval(-6 * 60)),
            Snip(rect: CGRect(x: 0, y: 0, width: 1440, height: 900), screen: CGSize(width: 1440, height: 900), t: now.addingTimeInterval(-55 * 60)),
        ])
        tasks = Store.load(Store.tasks, default: [
            WorkTask(title: "Write project brief", min: 45),
            WorkTask(title: "Review PRs", min: 20),
            WorkTask(title: "Reply to emails", min: 15),
        ])
        activeTask = Store.load(Store.active, default: nil)
        alertType = Store.load(Store.alert, default: .sound)
        variant = Store.load(Store.variant, default: .short)
        widgets = Store.load(Store.widgets, default: WidgetLayout.defaults)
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
        if isOpen { return showSettings ? .settings : .open }
        return .compact
    }

    /// A physical notch taller than the design's 32pt pushes the panel content down by the difference.
    private var extraTop: CGFloat { max(0, hwHeight - 32) }

    var width: CGFloat {
        switch display {
        case .open, .settings: return min(800, screenSize.width - 32)
        case .alarm:           return 640
        case .compact:         return variant == .short ? hwWidth + 150 : hwWidth
        }
    }

    var height: CGFloat {
        switch display {
        case .open:     return 506 + extraTop + (editingWidgets ? Self.basketHeight : 0)
        case .settings: return 400 + extraTop
        case .alarm:    return 150 + extraTop
        case .compact:  return hwHeight
        }
    }

    var radius: CGFloat {
        display == .compact ? (variant == .progress ? 12 : 16) : 32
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
        if finished.isFocus { pomo.done = finished.cycle }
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
        let total = phase.length
        pomo = Pomodoro(phase: phase, cycle: cycle, done: done, running: true,
                        endsAt: Date().addingTimeInterval(TimeInterval(total)),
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
            ReminderSync.shared.complete(reminders.first { $0.id == id }?.ekID)
            reminders.removeAll { $0.id == id }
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
            pomo = Pomodoro(phase: .focus, cycle: c % 4 + 1, done: c == 4 ? 0 : pomo.done)
        }
        dismissAlarm()
    }

    static let snoozeMinutes = 10

    private func snoozeReminder(_ id: UUID) {
        guard let i = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[i].due = Date().addingTimeInterval(Double(Self.snoozeMinutes * 60))
        reminders[i].alarm = true
        reminders[i].ekID = ReminderSync.shared.saveReminder(reminders[i])
    }

    // MARK: - Reminders / Inbox

    func addReminder(title: String, due: Date?) {
        var r = Reminder(title: title, due: due)
        r.ekID = ReminderSync.shared.saveReminder(r)
        reminders.append(r)
    }

    func addInbox(_ text: String) {
        var item = InboxItem(text: text, t: Date())
        item.ekID = ReminderSync.shared.saveInbox(item)
        inbox.insert(item, at: 0)
    }

    func completeInbox(_ id: UUID) {
        ReminderSync.shared.complete(inbox.first { $0.id == id }?.ekID)
        inbox.removeAll { $0.id == id }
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
            completeInbox(item.id)
        }
    }

    // MARK: - Apple Reminders sync

    /// Replaces the local lists with what's in Apple Reminders, keeping local IDs stable for the UI.
    func applyRemote(upNext: [SyncedItem], brainDump: [SyncedItem]) {
        let reminderIDs = Dictionary(reminders.compactMap { r in r.ekID.map { ($0, r.id) } }, uniquingKeysWith: { a, _ in a })
        reminders = upNext.map { item in
            var r = Reminder(title: item.title, due: item.due, alarm: item.hasAlarm)
            r.id = reminderIDs[item.ekID] ?? UUID()
            r.ekID = item.ekID
            return r
        }

        let inboxIDs = Dictionary(inbox.compactMap { i in i.ekID.map { ($0, i.id) } }, uniquingKeysWith: { a, _ in a })
        let times = Dictionary(inbox.compactMap { i in i.ekID.map { ($0, i.t) } }, uniquingKeysWith: { a, _ in a })
        inbox = brainDump
            .map { item in
                InboxItem(id: inboxIDs[item.ekID] ?? UUID(), text: item.title,
                          t: times[item.ekID] ?? item.created ?? Date(), ekID: item.ekID)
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

    private func syncPomodoroTimer() {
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

    func finishCapture(_ rect: CGRect, screen: CGSize) {
        capturing = false
        snips = Array(([Snip(rect: rect, screen: screen, t: Date())] + snips).prefix(4))
    }

    func deleteSnip(_ id: UUID) {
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
        activeTask = nil
        TaskNotifier.cancel()
    }

    // MARK: - Prototype controls (menu bar, DEBUG builds)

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
        if editingWidgets { showSettings = false }
    }

    func addWidget(_ kind: WidgetKind) {
        guard !widgets.contains(where: { $0.kind == kind }),
              let size = WidgetLayout.sizeToAdd(kind, to: widgets) else { return }
        widgets.append(PlacedWidget(kind: kind, size: size))
    }

    func removeWidget(_ id: UUID) {
        widgets.removeAll { $0.id == id }
    }

    func canResize(_ id: UUID, to size: WidgetSize) -> Bool {
        WidgetLayout.fits(widgets.map { $0.id == id ? PlacedWidget(id: $0.id, kind: $0.kind, size: size) : $0 })
    }

    func resizeWidget(_ id: UUID, to size: WidgetSize) {
        guard canResize(id, to: size), let i = widgets.firstIndex(where: { $0.id == id }) else { return }
        widgets[i].size = size
    }

    /// Moves a widget to `target`'s position in the order; ignored if the result wouldn't fit.
    func moveWidget(_ id: UUID, to target: UUID) {
        guard id != target,
              let from = widgets.firstIndex(where: { $0.id == id }),
              let to = widgets.firstIndex(where: { $0.id == target }) else { return }
        var next = widgets
        let item = next.remove(at: from)
        next.insert(item, at: to)
        if WidgetLayout.fits(next) { widgets = next }
    }

    func resetWidgets() {
        widgets = WidgetLayout.defaults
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
        if !hover && !inputFocused { showSettings = false }
    }
}
