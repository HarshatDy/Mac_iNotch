import AppKit
import SwiftUI

// MARK: - Preferences

enum LockWidget: String, Codable, CaseIterable, Identifiable {
    case nowPlaying, clock, upNext, timers, today, battery, brainDump

    var id: String { rawValue }

    var title: String {
        switch self {
        case .nowPlaying: return "Now Playing"
        case .clock:      return "Clock & date"
        case .upNext:     return "Up next"
        case .timers:     return "Timers"
        case .today:      return "Today"
        case .battery:    return "Battery"
        case .brainDump:  return "Brain Dump"
        }
    }

    var detail: String {
        switch self {
        case .nowPlaying: return "Cover, song, progress"
        case .clock:      return "Big time and date"
        case .upNext:     return "Next event and Heads Up reminder"
        case .timers:     return "Running Pomodoro and Working On"
        case .today:      return "Focus minutes, sessions, finished"
        case .battery:    return "Charge and time left"
        case .brainDump:  return "How many thoughts are waiting"
        }
    }

    /// Size before the user picks one.
    var defaultSize: WidgetSize {
        switch self {
        case .clock, .nowPlaying, .upNext, .today: return .wide
        case .timers, .battery, .brainDump:        return .small
        }
    }

    var icon: NIcon {
        switch self {
        case .nowPlaying: return .music
        case .clock:      return .clock
        case .upNext:     return .calendar
        case .timers:     return .timer
        case .today:      return .check
        case .battery:    return .battery
        case .brainDump:  return .tray
        }
    }
}

/// How the widget cards are drawn.
enum LockCardStyle: String, Codable, CaseIterable {
    /// macOS 26 Liquid Glass: the lock screen shows through, refracted and blurred.
    case glass
    /// An opaque dark card in the notch's colours.
    case solid

    var label: String { self == .glass ? "Liquid Glass" : "Solid" }
}

enum LockPlacement: String, Codable, CaseIterable {
    /// Along the bottom edge, split left and right of the password field.
    case bottomRow
    /// Stacked down the left edge.
    case leftColumn
    /// The big clock in the upper middle with the other widgets on both sides.
    case aroundClock
}

struct LockPrefs: Codable, Equatable {
    /// Feature flag for everything that uses the private SkyLight calls.
    var enabled = false
    /// Shown widgets. Earlier ones get first pick of their spot when two would overlap.
    var widgets: [LockWidget] = [.clock, .nowPlaying, .upNext, .timers]
    /// Starting arrangement for widgets that haven't been placed by hand yet.
    var placement = LockPlacement.aroundClock
    /// Event, reminder, task and thought titles (hidden by default, like notification previews).
    var showDetails = false
    /// Previous / play-pause / next take clicks on the lock screen (only those buttons).
    var mediaButtons = false
    /// Liquid Glass or solid cards, for every widget.
    var cardStyle = LockCardStyle.glass
    /// Size of each widget, by raw value (the notch's presets: Small, Wide, Tall, Large, Full width).
    var spans: [String: WidgetSize] = [:]
    /// Top-left corner of each placed widget, as a fraction of the screen (so it survives screen changes).
    var positions: [String: CGPoint] = [:]

    func size(_ kind: LockWidget) -> WidgetSize { spans[kind.rawValue] ?? kind.defaultSize }
    mutating func setSize(_ kind: LockWidget, _ size: WidgetSize) { spans[kind.rawValue] = size }
    func position(_ kind: LockWidget) -> CGPoint? { positions[kind.rawValue] }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = LockPrefs()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        // Unknown widget names from a newer build are dropped rather than failing the whole decode.
        let raw = try c.decodeIfPresent([String].self, forKey: .widgets)
        widgets = raw.map { $0.compactMap(LockWidget.init(rawValue:)) } ?? d.widgets
        placement = (try? c.decodeIfPresent(LockPlacement.self, forKey: .placement)) ?? d.placement
        showDetails = try c.decodeIfPresent(Bool.self, forKey: .showDetails) ?? d.showDetails
        mediaButtons = try c.decodeIfPresent(Bool.self, forKey: .mediaButtons) ?? d.mediaButtons
        cardStyle = (try? c.decodeIfPresent(LockCardStyle.self, forKey: .cardStyle)) ?? d.cardStyle
        let rawSpans = (try? c.decodeIfPresent([String: String].self, forKey: .spans)) ?? [:]
        spans = rawSpans.compactMapValues(WidgetSize.init(rawValue:))
        positions = (try? c.decodeIfPresent([String: CGPoint].self, forKey: .positions)) ?? [:]
    }
}

// MARK: - Windows

/// Click-through, never-key window that holds the widgets above the lock screen. It can't take keyboard
/// focus, can't become main and doesn't activate the app, so typing always goes to the password field.
final class LockOverlayPanel: NSPanel {
    init(frame: NSRect, clickable: Bool) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = !clickable
        acceptsMouseMovedEvents = false
        becomesKeyOnlyIfNeeded = true
        canBecomeVisibleWithoutLogin = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the media buttons respond to the first click without the window ever becoming key.
private final class FirstClickHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Full-screen layout editor over a mock lock screen (no private calls). Done or Esc closes it.
private final class LockPreviewWindow: NSWindow {
    var onClose: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onClose?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?() } else { super.keyDown(with: event) }
    }
}

// MARK: - Controller

/// Shows the widgets while the screen is locked and removes them on unlock.
///
/// It's shown only when all of these hold: the feature is on, the screen is locked, this user's session
/// is the active one (not fast-user-switched away), the screen saver isn't running, and the display is
/// awake. Anything else tears the windows and the space down, so nothing renders or polls while hidden.
@MainActor
final class LockScreenController {
    static let shared = LockScreenController()

    private weak var state: NotchState?
    private let space = LockScreenSpace()
    private var overlay: LockOverlayPanel?
    private var buttons: LockOverlayPanel?
    private var preview: LockPreviewWindow?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var unlockCheck: Timer?

    private var locked = false
    private var sessionActive = true
    private var screenSaver = false
    private var displayAsleep = false

    /// Shared with the SwiftUI overlay: where the media buttons sit, so a small clickable panel can
    /// cover exactly them.
    let layout = LockOverlayLayout()

    func start(state: NotchState) {
        self.state = state
        sync()
    }

    /// Called when the Lock Screen settings change.
    func prefsChanged() {
        sync()
        if overlay != nil { rebuild() }
    }

    func shutdown() {
        stopObserving()
        dismiss()
    }

    private func sync() {
        guard let state else { return }
        if state.lockPrefs.enabled {
            if observers.isEmpty { startObserving() }
        } else {
            stopObserving()
            dismiss()
        }
    }

    // MARK: Lock state

    private func startObserving() {
        let dnc = DistributedNotificationCenter.default()
        func watch(_ center: NotificationCenter, _ name: String, _ body: @escaping @MainActor (LockScreenController) -> Void) {
            let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            }
            observers.append((center, token))
        }
        watch(dnc, "com.apple.screenIsLocked") { $0.locked = true; $0.evaluate() }
        watch(dnc, "com.apple.screenIsUnlocked") { $0.locked = false; $0.evaluate() }
        watch(dnc, "com.apple.screensaver.didstart") { $0.screenSaver = true; $0.evaluate() }
        watch(dnc, "com.apple.screensaver.didstop") { $0.screenSaver = false; $0.evaluate() }

        let ws = NSWorkspace.shared.notificationCenter
        watch(ws, NSWorkspace.sessionDidResignActiveNotification.rawValue) { $0.sessionActive = false; $0.evaluate() }
        watch(ws, NSWorkspace.sessionDidBecomeActiveNotification.rawValue) {
            $0.sessionActive = true
            $0.locked = Self.sessionLocked() ?? $0.locked
            $0.evaluate()
        }
        watch(ws, NSWorkspace.screensDidSleepNotification.rawValue) { $0.displayAsleep = true; $0.evaluate() }
        watch(ws, NSWorkspace.screensDidWakeNotification.rawValue) { $0.displayAsleep = false; $0.evaluate() }
        watch(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification.rawValue) {
            if $0.overlay != nil { $0.rebuild() }
        }

        // Turned on (or launched) while already locked.
        locked = Self.sessionLocked() ?? false
        evaluate()
    }

    private func stopObserving() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    /// The session's own lock flag (public CoreGraphics call; the key isn't documented). macOS only adds
    /// the key while locked, so a readable dictionary without it means unlocked. nil if unreadable.
    private static func sessionLocked() -> Bool? {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        let value = info["CGSSessionScreenIsLocked"]
        return (value as? Bool) ?? (value as? Int).map { $0 != 0 } ?? false
    }

    private var shouldShow: Bool {
        (state?.lockPrefs.enabled ?? false) && locked && sessionActive && !screenSaver && !displayAsleep
    }

    private func evaluate() {
        if shouldShow { if overlay == nil { present() } } else { dismiss() }
    }

    // MARK: Present / dismiss

    private func present() {
        guard let state, let screen = NSScreen.screens.first else { return }
        if let reason = LockScreenSpace.unavailableReason {
            LockScreenSpace.log.notice("Not showing lock screen widgets: \(reason, privacy: .public)")
            return
        }
        let clickable = state.lockPrefs.mediaButtons && state.lockPrefs.widgets.contains(.nowPlaying)
        layout.buttonsFrame = nil

        let panel = LockOverlayPanel(frame: screen.frame, clickable: false)
        let root = LockOverlayView(size: screen.frame.size, mode: .live(separateButtons: clickable))
            .environment(state)
            .environment(layout)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)

        guard space.present([panel]) else {
            panel.close()
            return
        }
        panel.orderFrontRegardless()
        overlay = panel

        if clickable {
            let strip = LockOverlayPanel(frame: .zero, clickable: true)
            let host = FirstClickHostingView(rootView: LockMediaButtons().environment(state).environment(\.colorScheme, .dark))
            host.sizingOptions = []
            strip.contentView = host
            buttons = strip
            space.add(strip)
            layout.onButtonsFrame = { [weak self] rect in self?.placeButtons(rect) }
            // The overlay may already have reported where the buttons go before this was set up.
            placeButtons(layout.buttonsFrame)
        }

        // Backstop for a missed unlock notification: the overlay must never outlive the lock.
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Self.sessionLocked() == false else { return }
                LockScreenSpace.log.notice("Session reports unlocked; removing lock screen widgets")
                self.locked = false
                self.evaluate()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        unlockCheck = t
    }

    /// Positions the clickable button strip over where the overlay drew the button placeholders.
    private func placeButtons(_ rect: CGRect?) {
        guard let buttons, let overlay else { return }
        guard let rect, rect.width > 0 else {
            buttons.orderOut(nil)
            return
        }
        let f = overlay.frame
        let frame = NSRect(x: f.minX + rect.minX, y: f.maxY - rect.maxY, width: rect.width, height: rect.height)
        buttons.setFrame(frame, display: true)
        buttons.orderFrontRegardless()
    }

    private func dismiss() {
        unlockCheck?.invalidate()
        unlockCheck = nil
        layout.onButtonsFrame = nil
        for w in [buttons, overlay].compactMap({ $0 }) {
            w.orderOut(nil)
            w.contentView = nil      // ends feeds, timers and animations right away
            w.close()
        }
        buttons = nil
        overlay = nil
        space.dismiss()
    }

    private func rebuild() {
        dismiss()
        evaluate()
    }

    // MARK: Preview (no private calls)

    /// Opens the full-screen layout editor over a mock lock screen, as an ordinary window. Done or Esc closes.
    func showPreview() {
        guard let state, preview == nil else { return }
        guard let screen = NSScreen.screens.first else { return }
        let w = LockPreviewWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isReleasedWhenClosed = false
        w.backgroundColor = .black
        w.acceptsMouseMovedEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let wallpaper = NSWorkspace.shared.desktopImageURL(for: screen).flatMap { NSImage(contentsOf: $0) }
        let root = LockEditor(size: screen.frame.size, wallpaper: wallpaper) { [weak self] in self?.closePreview() }
            .environment(state)
            .environment(layout)
            .environment(\.colorScheme, .dark)
        w.contentView = NSHostingView(rootView: root)
        w.setFrame(screen.frame, display: true)
        w.onClose = { [weak self] in self?.closePreview() }
        preview = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }

    func closePreview() {
        guard let w = preview else { return }
        preview = nil
        w.orderOut(nil)
        w.contentView = nil
        w.close()
    }
}

/// Where the overlay drew the media-button placeholders (window coordinates, top-left origin).
@Observable
@MainActor
final class LockOverlayLayout {
    @ObservationIgnored var onButtonsFrame: ((CGRect?) -> Void)?
    @ObservationIgnored var buttonsFrame: CGRect? {
        didSet { if buttonsFrame != oldValue { onButtonsFrame?(buttonsFrame) } }
    }
}
