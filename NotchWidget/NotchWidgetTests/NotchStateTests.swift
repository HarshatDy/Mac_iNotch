import XCTest
@testable import Notcheee

/// Timers, alarms, reminders and saving, on a real NotchState with a clean, test-only data store.
@MainActor
final class NotchStateTests: XCTestCase {
    private var state: NotchState!

    override func setUp() async throws {
        // These tests erase saved data, so refuse to run as the real app.
        let id = Bundle.main.bundleIdentifier ?? ""
        guard id == "com.harshat.NotchWidget.testing" else { fatalError("Refusing to run tests as \(id)") }
        UserDefaults.standard.removePersistentDomain(forName: id)
        state = makeState()
    }

    override func tearDown() async throws { state = nil }

    private func makeState() -> NotchState {
        let s = NotchState()
        s.prefs.reviewEnabled = false   // otherwise the review opens when tests run after 6 PM
        return s
    }

    /// Lets the app's own 0.25 s clock run until `condition` holds.
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<50 where !condition() { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(condition(), "timed out: \(what)")
    }

    private func finishTimer() async throws {
        state.pomo.endsAt = Date()
        try await wait("timer ends") { state.alarm != nil }
    }

    func testFirstLaunchState() {
        XCTAssertEqual(state.display, .compact)
        XCTAssertEqual(state.widgets.count, WidgetLayout.defaults.count)
        XCTAssertEqual(state.pomo.remaining, 25 * 60)
        XCTAssertNil(state.alarm)
    }

    func testPauseResumeReset() {
        state.start()
        XCTAssertTrue(state.pomo.running)
        state.pomo.endsAt = Date().addingTimeInterval(600)
        state.pause()
        XCTAssertFalse(state.pomo.running)
        XCTAssertEqual(state.pomo.remaining, 600, accuracy: 1)
        state.reset()
        XCTAssertTrue(state.pomo.idle)
    }

    func testFullPomodoroSet() async throws {
        state.start()
        for cycle in 1...4 {
            try await finishTimer()
            XCTAssertEqual(state.alarm, .focusDone(cycle: cycle))
            XCTAssertEqual(state.display, .alarm)
            state.alarmPrimary()
            XCTAssertEqual(state.pomo.phase, cycle == 4 ? .long : .short)
            try await finishTimer()
            XCTAssertEqual(state.alarm, .breakDone(nextCycle: cycle % 4 + 1))
            state.alarmPrimary()
            XCTAssertEqual(state.pomo.phase, .focus)
            XCTAssertEqual(state.pomo.cycle, cycle % 4 + 1)
        }
        XCTAssertEqual(state.pomo.done, 0)
        XCTAssertEqual(state.focusSessionsToday, 4)
    }

    func testReminderRingsSnoozesAndCompletes() async throws {
        state.reminders = []
        state.addReminder(title: "Ring", due: Date().addingTimeInterval(0.3))
        let id = state.reminders[0].id
        try await wait("alarm rings") { state.alarm == .reminder(id: id, title: "Ring") }

        state.alarmSecondary()
        XCTAssertNil(state.alarm)
        XCTAssertEqual(try XCTUnwrap(state.reminders[0].due).timeIntervalSinceNow, 600, accuracy: 5)

        state.reminders[0].due = Date().addingTimeInterval(0.3)
        try await wait("alarm rings again") { state.alarm != nil }
        state.alarmPrimary()
        XCTAssertTrue(state.reminders.isEmpty)
        XCTAssertEqual(state.dayLog.done.map(\.title), ["Ring"])
    }

    func testSimultaneousRemindersQueue() async throws {
        let due = Date().addingTimeInterval(0.3)
        state.reminders = [Reminder(title: "A", due: due), Reminder(title: "B", due: due)]
        try await wait("first alarm") { state.alarm != nil }
        state.alarmPrimary()
        XCTAssertNotNil(state.alarm)
        state.alarmPrimary()
        XCTAssertNil(state.alarm)
        XCTAssertTrue(state.reminders.isEmpty)
    }

    func testRepeatingReminderMovesOnInsteadOfDisappearing() async throws {
        state.reminders = [Reminder(title: "Daily", due: Date().addingTimeInterval(0.3), repeatRule: .daily)]
        try await wait("alarm rings") { state.alarm != nil }
        state.alarmPrimary()
        XCTAssertEqual(state.reminders.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(state.reminders[0].due), Date())
    }

    func testThoughtBecomesReminder() throws {
        state.reminders = []
        state.inbox = []
        state.addInbox("Call mom tomorrow 6pm")
        state.remind(state.inbox[0])
        XCTAssertTrue(state.inbox.isEmpty)
        XCTAssertEqual(state.reminders.map(\.title), ["Call mom"])
        XCTAssertNotNil(state.reminders[0].due)
    }

    func testTaskRunsOverdueAndIsLogged() async throws {
        state.startTask(WorkTask(title: "Brief", min: 1), since: Date().addingTimeInterval(-120))
        try await wait("task overdue") { state.taskOverdue }
        state.finishTask()
        XCTAssertNil(state.activeTask)
        XCTAssertEqual(state.dayLog.done.last?.actual, 2)
    }

    func testEverythingSurvivesRelaunch() {
        state.reminders = [Reminder(title: "Keep me", due: Date().addingTimeInterval(9999), repeatRule: .weekly)]
        state.inbox = [InboxItem(text: "Thought", t: Date())]
        state.pomoSettings.focus = 50
        state.removeWidget(state.widgets[1].id)
        let widgets = state.widgets

        let relaunched = makeState()
        XCTAssertEqual(relaunched.reminders.map(\.title), ["Keep me"])
        XCTAssertEqual(relaunched.reminders[0].repeatRule, .weekly)
        XCTAssertEqual(relaunched.inbox.map(\.text), ["Thought"])
        XCTAssertEqual(relaunched.pomo.total, 50 * 60)
        XCTAssertEqual(relaunched.widgets, widgets)
    }

    func testCorruptSavedDataDoesNotCrashLaunch() {
        for key in ["nw2_reminders", "nw2_inbox", "nw2_widgets", "nw2_prefs", "nw2_lock_screen", "nw2_pomo_settings"] {
            UserDefaults.standard.set(Data("garbage".utf8), forKey: key)
        }
        XCTAssertEqual(makeState().widgets.count, WidgetLayout.defaults.count)
    }
}
