import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private var windowController: NotchWindowController?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if AppEnv.isTesting { return }   // unit tests only need the process: no windows, prompts or hotkeys
        windowController = NotchWindowController(state: NotchState.shared)
        windowController?.showWindow(nil)
        setupStatusItem()
        UNUserNotificationCenter.current().delegate = self
        if CalendarService.shared.access == .notDetermined {
            CalendarService.shared.requestAccess()
        }
        ReminderSync.shared.start(state: NotchState.shared)
        LiveEvents.shared.start(state: NotchState.shared)
        LockScreenController.shared.start(state: NotchState.shared)
        GlobalHotKey.shared.action = { NotchState.shared.openQuickCapture() }
        NotchState.shared.hotKeyFailed = !GlobalHotKey.shared.register(NotchState.shared.prefs.hotKey)
    }

    /// Show the "Working On" time's-up banner even while the app counts as frontmost.
    /// Reminder notifications are only a backup for when the app isn't running; the notch alarm covers them here.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(ReminderNotifier.prefix) ? [] : [.banner, .sound]
    }

    func applicationWillTerminate(_ notification: Notification) {
        if AppEnv.isTesting { return }
        LockScreenController.shared.shutdown()
        NotchState.shared.shutdown()
        windowController?.close()
    }

    // MARK: - Menu bar item (Quit, plus the prototype's test controls in DEBUG builds)

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Notcheee")

        let menu = NSMenu()
        #if DEBUG
        menu.addItem(withTitle: "Prototype controls", action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: "End current timer in 3s", action: #selector(endTimerSoon), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Start last task, ending in 6s", action: #selector(startTaskEndingSoon), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Add reminder due in 5s", action: #selector(reminderDueSoon), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Finish working-on task", action: #selector(finishTask), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show song banner (current song)", action: #selector(songBanner), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show charging banner", action: #selector(chargingBanner), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show headphones banner", action: #selector(audioBanner), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show review pending icon", action: #selector(reviewPending), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Edit lock screen widgets", action: #selector(lockPreview), keyEquivalent: "").target = self
        menu.addItem(.separator())
        #endif
        menu.addItem(withTitle: "Quick Capture", action: #selector(quickCapture), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Review My Day", action: #selector(reviewDay), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Notcheee", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func quickCapture()     { NotchState.shared.openQuickCapture() }
    @objc private func reviewDay()        { NotchState.shared.openReview() }
    @objc private func endTimerSoon()     { NotchState.shared.simulateTimerEnd() }
    @objc private func startTaskEndingSoon() { NotchState.shared.simulateTaskEnding() }
    @objc private func finishTask()          { NotchState.shared.finishTask() }
    @objc private func songBanner() {
        let np = SystemMonitor.shared.nowPlaying
        SystemMonitor.shared.refreshNowPlayingSoon()
        NotchState.shared.showActivity(.music(title: np?.title ?? "Blinding Lights",
                                              artist: np?.artist ?? "The Weeknd",
                                              bundleID: np?.bundleID ?? "com.spotify.client"))
    }
    @objc private func lockPreview()    { LockScreenController.shared.showPreview() }
    @objc private func reviewPending()  { NotchState.shared.simulateReviewPending() }
    @objc private func chargingBanner() { NotchState.shared.showActivity(.charging(percent: 76)) }
    @objc private func audioBanner()    { NotchState.shared.showActivity(.audioDevice(name: "AirPods Pro", headphones: true)) }
    @objc private func reminderDueSoon()     { NotchState.shared.simulateReminderDue() }
}
