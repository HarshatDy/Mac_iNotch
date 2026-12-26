import AppKit
import Carbon.HIToolbox
import CoreAudio
import IOKit.ps

// MARK: - Models

/// A short-lived message the collapsed notch drops down to show (song change, charger, headphones).
enum LiveActivity: Equatable {
    case music(title: String, artist: String, bundleID: String)
    case charging(percent: Int)
    case audioDevice(name: String, headphones: Bool)

    var duration: Double {
        switch self {
        case .music:       return 5
        case .charging:    return 3.5
        case .audioDevice: return 3.5
        }
    }
}

/// What's playing, as Music / Spotify announce it (kept current without polling), for the short bar.
struct MiniTrack: Equatable {
    var title: String
    var artist: String
    var bundleID: String
    var playing: Bool
}

/// When the song banner shows.
enum BannerMode: String, Codable, CaseIterable {
    /// For a few seconds when the song changes.
    case onChange
    /// Pinned at the top the whole time music plays.
    case always
}

/// Global shortcut that opens Quick Capture.
enum HotKeyChoice: String, Codable, CaseIterable {
    case ctrlOptN, ctrlOptB, shiftCmdSpace, optSpace, off

    var label: String {
        switch self {
        case .ctrlOptN:      return "⌃⌥N"
        case .ctrlOptB:      return "⌃⌥B"
        case .shiftCmdSpace: return "⇧⌘Space"
        case .optSpace:      return "⌥Space"
        case .off:           return "Off"
        }
    }

    /// Carbon key code and modifier mask.
    var carbon: (key: UInt32, mods: UInt32)? {
        switch self {
        case .ctrlOptN:      return (UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey))
        case .ctrlOptB:      return (UInt32(kVK_ANSI_B), UInt32(controlKey | optionKey))
        case .shiftCmdSpace: return (UInt32(kVK_Space), UInt32(shiftKey | cmdKey))
        case .optSpace:      return (UInt32(kVK_Space), UInt32(optionKey))
        case .off:           return nil
        }
    }
}

/// Live notch, Quick Capture and end-of-day review preferences.
struct NotchPrefs: Codable, Equatable {
    var liveMusic = true
    var liveCharging = true
    var liveAudio = true
    /// The song banner pulses to the music's real beats (needs Screen & System Audio Recording).
    var liveBeat = true
    /// Album cover and song title in the resting short bar while music plays.
    var barMusic = true
    /// Song banner: when it shows, and whether it glows and thumps.
    var bannerMode = BannerMode.onChange
    var bannerGlow = true
    var bannerThump = true
    var hotKey = HotKeyChoice.ctrlOptN
    var reviewEnabled = true
    var reviewHour = 18
    var reviewMinute = 0

    init() {}

    // Settings saved by an older build decode with defaults for anything new.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotchPrefs.Defaults()
        liveMusic = try c.decodeIfPresent(Bool.self, forKey: .liveMusic) ?? d.liveMusic
        liveCharging = try c.decodeIfPresent(Bool.self, forKey: .liveCharging) ?? d.liveCharging
        liveAudio = try c.decodeIfPresent(Bool.self, forKey: .liveAudio) ?? d.liveAudio
        liveBeat = try c.decodeIfPresent(Bool.self, forKey: .liveBeat) ?? d.liveBeat
        barMusic = try c.decodeIfPresent(Bool.self, forKey: .barMusic) ?? d.barMusic
        bannerMode = (try? c.decodeIfPresent(BannerMode.self, forKey: .bannerMode)) ?? .onChange
        bannerGlow = try c.decodeIfPresent(Bool.self, forKey: .bannerGlow) ?? true
        bannerThump = try c.decodeIfPresent(Bool.self, forKey: .bannerThump) ?? true
        hotKey = (try? c.decodeIfPresent(HotKeyChoice.self, forKey: .hotKey)) ?? d.hotKey
        reviewEnabled = try c.decodeIfPresent(Bool.self, forKey: .reviewEnabled) ?? d.reviewEnabled
        reviewHour = try c.decodeIfPresent(Int.self, forKey: .reviewHour) ?? d.reviewHour
        reviewMinute = try c.decodeIfPresent(Int.self, forKey: .reviewMinute) ?? d.reviewMinute
    }

    private struct Defaults {
        let liveMusic = true, liveCharging = true, liveAudio = true, liveBeat = true, barMusic = true
        let hotKey = HotKeyChoice.ctrlOptN
        let reviewEnabled = true, reviewHour = 18, reviewMinute = 0
    }

    func reviewTime(on day: Date) -> Date {
        Calendar.current.date(bySettingHour: reviewHour, minute: reviewMinute, second: 0, of: day) ?? day
    }
}

/// Something finished today, for the end-of-day review.
struct DoneEntry: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case reminder, thought, task }

    var id = UUID()
    var title: String
    var kind: Kind
    var t: Date
    /// Working On tasks: planned and actual minutes.
    var planned: Int?
    var actual: Int?
}

struct DayLog: Codable, Equatable {
    var day: String
    var done: [DoneEntry] = []
    /// Set once the review has been shown today, so it doesn't pop up again.
    var reviewed = false
    /// "Done for today" was pressed (closing with Esc leaves it pending). Optional so older logs decode.
    var reviewDone: Bool?
}

// MARK: - Live events (song changes, charger, audio output)

/// Watches for the moments the collapsed notch reacts to. Nothing is polled: Music and Spotify post
/// distributed notifications on track changes, and the power source and default audio output have
/// change callbacks.
@MainActor
final class LiveEvents {
    static let shared = LiveEvents()

    private weak var state: NotchState?
    private var lastTrack: String?
    private var onAC: Bool?
    private var outputDevice: AudioDeviceID?
    private var powerSource: CFRunLoopSource?

    func start(state: NotchState) {
        self.state = state
        let dnc = DistributedNotificationCenter.default()
        // Stop beat listening while locked (see NotchState.screenLocked). Public notifications, always on.
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.screenLocked = true }
        }
        dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state?.screenLocked = false }
        }
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                let bundle = name.hasPrefix("com.spotify") ? "com.spotify.client" : "com.apple.Music"
                MainActor.assumeIsolated { self?.trackChanged(info, bundleID: bundle) }
            }
        }

        // A player quitting doesn't always announce "Stopped".
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                if let id, self?.state?.music?.bundleID == id { self?.state?.music = nil }
            }
        }
        // Music that was already playing at launch: ask the player once.
        SystemMonitor.shared.refreshNowPlayingSoon()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.state?.music == nil, let np = SystemMonitor.shared.nowPlaying else { return }
            self.state?.music = MiniTrack(title: np.title, artist: np.artist, bundleID: np.bundleID, playing: np.playing)
            self.lastTrack = "\(np.bundleID)|\(np.title)|\(np.artist)"
        }

        onAC = Self.isOnAC()
        let source = IOPSNotificationCreateRunLoopSource({ _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { LiveEvents.shared.powerChanged() } }
        }, nil)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }

        outputDevice = Self.defaultOutput()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in
            MainActor.assumeIsolated { LiveEvents.shared.outputChanged() }
        }
    }

    private func trackChanged(_ info: [AnyHashable: Any], bundleID: String) {
        let playerState = info["Player State"] as? String ?? ""
        if playerState == "Stopped" {
            if state?.music?.bundleID == bundleID { state?.music = nil }
            return
        }
        guard let title = info["Name"] as? String, !title.isEmpty else { return }
        let artist = info["Artist"] as? String ?? ""
        let playing = playerState == "Playing"
        // Another player pausing shouldn't hide the one that's still playing.
        if playing || state?.music?.bundleID == bundleID || state?.music == nil {
            state?.music = MiniTrack(title: title, artist: artist, bundleID: bundleID, playing: playing)
        }
        guard playing else { return }
        let key = "\(bundleID)|\(info["Track ID"] as? String ?? title)|\(artist)"
        guard key != lastTrack else { return }   // resume after pause isn't a new song
        lastTrack = key
        SystemMonitor.shared.refreshNowPlayingSoon()   // loads the cover for the activity
        guard state?.prefs.liveMusic == true else { return }
        state?.showActivity(.music(title: title, artist: artist, bundleID: bundleID))
    }

    private func powerChanged() {
        let now = Self.isOnAC()
        defer { onAC = now }
        guard now, onAC == false, state?.prefs.liveCharging == true,
              let percent = Self.batteryPercent() else { return }
        state?.showActivity(.charging(percent: percent))
    }

    private func outputChanged() {
        guard let dev = Self.defaultOutput(), dev != outputDevice else { return }
        outputDevice = dev
        guard state?.prefs.liveAudio == true else { return }
        let transport = Self.transportType(dev)
        let wireless = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeAirPlay]
        guard wireless.contains(transport) else { return }
        let name = Self.deviceName(dev) ?? "Headphones"
        let headphones = transport != kAudioDeviceTransportTypeAirPlay
            && !name.localizedCaseInsensitiveContains("speaker") && !name.localizedCaseInsensitiveContains("homepod")
        state?.showActivity(.audioDevice(name: name, headphones: headphones))
    }

    // MARK: Helpers

    private static func powerInfo() -> [String: Any]? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        return list.lazy
            .compactMap { IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType }
    }

    private static func isOnAC() -> Bool {
        (powerInfo()?[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
    }

    private static func batteryPercent() -> Int? {
        guard let info = powerInfo(), let cur = info[kIOPSCurrentCapacityKey] as? Int,
              let max = info[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
        return Int((Double(cur) / Double(max) * 100).rounded())
    }

    private static func defaultOutput() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return st == noErr && id != 0 ? id : nil
    }

    private static func transportType(_ dev: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v : 0
    }

    private static func deviceName(_ dev: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

// MARK: - Global shortcut (Carbon hot key: works in every app, needs no Accessibility permission)

@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    var action: (() -> Void)?
    private var escapeAction: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var escapeRef: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// While set, Esc anywhere runs `action` (used to close the review). nil releases Esc.
    func setEscape(_ action: (() -> Void)?) {
        if let escapeRef { UnregisterEventHotKey(escapeRef) }
        escapeRef = nil
        escapeAction = action
        guard action != nil else { return }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4E_54_43_48), id: 2)
        RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &escapeRef)
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if which == 2 { GlobalHotKey.shared.escapeAction?() } else { GlobalHotKey.shared.action?() }
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// Registers `choice`; returns false if macOS refused it (e.g. another app already owns it).
    @discardableResult
    func register(_ choice: HotKeyChoice) -> Bool {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        guard let combo = choice.carbon else { return true }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4E_54_43_48), id: 1)   // "NTCH"
        return RegisterEventHotKey(combo.key, combo.mods, id, GetApplicationEventTarget(), 0, &ref) == noErr
    }
}
