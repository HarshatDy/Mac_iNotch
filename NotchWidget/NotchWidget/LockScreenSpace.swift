import AppKit
import os

// ┌───────────────────────────────────────────────────────────────────────────────────────────────┐
// │ PRIVATE API — the only file in Notcheee that touches SkyLight (the window server's private    │
// │ framework). Used only for the lock-screen widgets, only when Settings → Lock Screen is on.    │
// └───────────────────────────────────────────────────────────────────────────────────────────────┘
//
// Why: macOS draws the lock screen in its own window-server "space" above every normal window, so no
// window level can reach it. The window server lets a process make its own space and give it a fixed
// ("absolute") level. Level 400 is the one the system uses for Notification Center at the lock screen,
// so a space at 400 shows over the lock screen. The same approach is used by Lakr233/SkyLightWindow
// (MIT) and the notch apps built on it (Atoll, NotchMac).
//
// Calls (resolved at run time with dlopen/dlsym — nothing links against SkyLight):
//   SLSMainConnectionID()                                        → this app's window-server connection
//   SLSSpaceCreate(cid, 1, NULL)                                 → a new private space (64-bit id)
//   SLSSpaceSetAbsoluteLevel(cid, space, 400)                    → put it above the lock screen
//   SLSShowSpaces(cid, [space]) / SLSHideSpaces(cid, [space])    → show / hide it
//   SLSSpaceAddWindowsAndRemoveFromSpaces(cid, space, [wid], 7)  → move our windows into it
//   SLSSpaceDestroy(cid, space)                                  → remove it again
//
// Safety rules:
// • Every symbol is checked; if any is missing, nothing is called and `failure` says why.
// • The space exists only while the screen is locked: it's hidden and destroyed on unlock, so it can
//   never sit over the desktop, an admin prompt or anything else.
// • Windows put here are never key/main and never activate the app (see LockOverlayPanel).
// • What we can't detect: a symbol that still exists but takes different arguments in a future macOS.
//   That's why the feature is off by default.
//
// Argument types: space ids are 64-bit in the window server (CGSSpaceID), so they're passed as UInt64.
// Return values of the show/hide/add calls aren't documented (some headers declare them void), so
// they're logged rather than trusted; only a zero connection or zero space id counts as a failure.

@MainActor
final class LockScreenSpace {
    static let log = Logger(subsystem: "com.harshat.NotchWidget", category: "lockscreen")

    /// The level macOS uses for Notification Center at the lock screen (above ScreenLock = 300).
    private static let lockScreenLevel: Int32 = 400

    private typealias MainConnectionID = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, UnsafeRawPointer?) -> UInt64
    private typealias SpaceSetAbsoluteLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowHideSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias SpaceDestroy = @convention(c) (Int32, UInt64) -> Int32

    private struct Symbols {
        let mainConnectionID: MainConnectionID
        let spaceCreate: SpaceCreate
        let setLevel: SpaceSetAbsoluteLevel
        let show: ShowHideSpaces
        let hide: ShowHideSpaces
        let addWindows: AddWindows
        let destroy: SpaceDestroy
    }

    /// Resolved once; nil (with `loadError`) when SkyLight or any symbol is missing.
    private static let loaded: (symbols: Symbols?, error: String?) = load()

    /// Why the lock-screen overlay can't be used on this Mac, or nil if every call it needs exists.
    static var unavailableReason: String? { loaded.error }

    private var space: UInt64 = 0
    private var connection: Int32 = 0

    var isShown: Bool { space != 0 }

    // MARK: Loading

    private static func load() -> (Symbols?, String?) {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"
        guard let handle = dlopen(path, RTLD_NOW) else {
            let reason = "SkyLight framework not found"
            log.error("Lock screen widgets unavailable: \(reason, privacy: .public)")
            return (nil, reason)
        }
        var missing: [String] = []
        func sym<T>(_ name: String, as: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { missing.append(name); return nil }
            return unsafeBitCast(p, to: T.self)
        }
        let main = sym("SLSMainConnectionID", as: MainConnectionID.self)
        let create = sym("SLSSpaceCreate", as: SpaceCreate.self)
        let level = sym("SLSSpaceSetAbsoluteLevel", as: SpaceSetAbsoluteLevel.self)
        let show = sym("SLSShowSpaces", as: ShowHideSpaces.self)
        let hide = sym("SLSHideSpaces", as: ShowHideSpaces.self)
        let add = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", as: AddWindows.self)
        let destroy = sym("SLSSpaceDestroy", as: SpaceDestroy.self)
        guard let main, let create, let level, let show, let hide, let add, let destroy else {
            let reason = "This macOS is missing \(missing.joined(separator: ", "))"
            log.error("Lock screen widgets unavailable: \(reason, privacy: .public)")
            return (nil, reason)
        }
        return (Symbols(mainConnectionID: main, spaceCreate: create, setLevel: level, show: show, hide: hide,
                        addWindows: add, destroy: destroy), nil)
    }

    // MARK: Show / hide

    /// Creates the space above the lock screen and moves `windows` into it. Returns false (having
    /// called nothing, or having undone what it did) if anything is unavailable or fails.
    func present(_ windows: [NSWindow]) -> Bool {
        guard let s = Self.loaded.symbols else { return false }
        if space != 0 { dismiss() }

        let cid = s.mainConnectionID()
        guard cid != 0 else {
            Self.log.error("SLSMainConnectionID returned 0; not showing lock screen widgets")
            return false
        }
        let sid = s.spaceCreate(cid, 1, nil)
        guard sid != 0 else {
            Self.log.error("SLSSpaceCreate returned 0; not showing lock screen widgets")
            return false
        }
        connection = cid
        space = sid

        let levelResult = s.setLevel(cid, sid, Self.lockScreenLevel)
        let ids = windows.map(\.windowNumber).filter { $0 > 0 }
        guard ids.count == windows.count else {
            Self.log.error("A lock screen window has no window number; not showing")
            dismiss()
            return false
        }
        let addResult = s.addWindows(cid, sid, ids as CFArray, 7)
        let showResult = s.show(cid, [sid] as CFArray)
        Self.log.notice("Lock screen space \(sid) shown (level \(levelResult), add \(addResult), show \(showResult))")
        return true
    }

    /// Adds another window (the media buttons) to the space that's already showing.
    func add(_ window: NSWindow) {
        guard let s = Self.loaded.symbols, space != 0, window.windowNumber > 0 else { return }
        _ = s.addWindows(connection, space, [window.windowNumber] as CFArray, 7)
    }

    /// Hides and destroys the space. Safe to call when nothing is showing.
    func dismiss() {
        guard let s = Self.loaded.symbols, space != 0 else { return }
        let hide = s.hide(connection, [space] as CFArray)
        let destroy = s.destroy(connection, space)
        Self.log.notice("Lock screen space \(self.space) removed (hide \(hide), destroy \(destroy))")
        space = 0
    }
}
