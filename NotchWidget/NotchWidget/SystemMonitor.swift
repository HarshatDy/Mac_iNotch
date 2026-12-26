import AppKit
import SwiftUI
import CoreAudio
import AudioToolbox
import IOKit.ps
import Network
import Darwin

/// Live system data for the system widgets. Each widget `acquire`s the feeds it shows while it's on
/// screen and `release`s them when it goes away, so nothing is polled while the panel is closed.
@Observable
@MainActor
final class SystemMonitor {
    static let shared = SystemMonitor()

    enum Feed: CaseIterable { case battery, network, volume, microphone, nowPlaying, brightness, storage }

    struct Battery: Equatable {
        var percent: Int
        var charging: Bool
        var onAC: Bool
        var minutesToEmpty: Int?
        var minutesToFull: Int?
    }

    struct NowPlaying: Equatable {
        var app: String
        var bundleID: String
        var title: String
        var artist: String
        var playing: Bool
        var position: Double
        var duration: Double
        var fetchedAt: Date
        /// Spotify gives a link to the cover; Music's is read separately as image data.
        var artworkURL: String?

        var trackKey: String { "\(bundleID)|\(title)|\(artist)" }
    }

    // Brightness (nil when the Mac has no backlit keyboard / built-in display)
    private(set) var keyboardLight: Float?
    private(set) var keyboardAuto = false
    private(set) var displayBrightness: Float?
    // Startup disk
    private(set) var diskFree: Double = 0                       // bytes
    private(set) var diskTotal: Double = 0
    @ObservationIgnored private var diskCheckedAt: Date?
    // Battery (nil on Macs without one)
    private(set) var battery: Battery?
    // Network
    private(set) var online = true
    private(set) var interface = "—"
    private(set) var downRate: Double = 0                       // bytes/s
    private(set) var upRate: Double = 0
    // Output volume
    private(set) var volume: Float?
    private(set) var muted = false
    private(set) var outputName = ""
    // Microphone
    private(set) var micInUse = false
    private(set) var micMuted = false
    private(set) var micName = ""
    // Music / Spotify
    private(set) var nowPlaying: NowPlaying?
    /// Cover of the current song (nil while loading or when there isn't one).
    private(set) var artwork: NSImage? {
        didSet { artworkTint = artwork.flatMap(Self.tint) }
    }
    /// A vivid version of the cover's average colour, for the live notch glow.
    private(set) var artworkTint: Color?
    @ObservationIgnored private var artworkKey: String?

    @ObservationIgnored private var users: [Feed: Int] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var prevBytes: (rx: UInt64, tx: UInt64, at: Date)?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var micVolumeBeforeMute: Float = 1
    @ObservationIgnored private let scriptQueue = DispatchQueue(label: "com.harshat.NotchWidget.nowplaying")

    private init() {}

    // MARK: Brightness and storage

    private func updateBrightness() {
        keyboardLight = BrightnessControl.keyboard()
        keyboardAuto = BrightnessControl.keyboardAuto()
        displayBrightness = BrightnessControl.display()
    }

    func setKeyboardLight(_ value: Float) {
        BrightnessControl.setKeyboard(value)
        keyboardLight = value
    }

    func toggleKeyboardAuto() {
        BrightnessControl.setKeyboardAuto(!keyboardAuto)
        keyboardAuto = BrightnessControl.keyboardAuto()
    }

    func setDisplayBrightness(_ value: Float) {
        BrightnessControl.setDisplay(value)
        displayBrightness = value
    }

    /// Free space changes slowly: checked at most every 30 seconds.
    private func updateStorage() {
        if let at = diskCheckedAt, Date().timeIntervalSince(at) < 30 { return }
        diskCheckedAt = Date()
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return }
        diskTotal = Double(v.volumeTotalCapacity ?? 0)
        diskFree = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
    }

    // MARK: Subscriptions

    func acquire(_ feed: Feed) {
        users[feed, default: 0] += 1
        if feed == .network, pathMonitor == nil { startPathMonitor() }
        if timer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        poll(only: feed)
    }

    func release(_ feed: Feed) {
        users[feed, default: 1] -= 1
        if users.values.allSatisfy({ $0 <= 0 }) {
            timer?.invalidate()
            timer = nil
            prevBytes = nil
        }
    }

    private func active(_ feed: Feed) -> Bool { (users[feed] ?? 0) > 0 }

    private func poll(only feed: Feed? = nil) {
        for f in Feed.allCases where (feed == nil || feed == f) && active(f) {
            switch f {
            case .brightness: updateBrightness()
            case .storage:    updateStorage()
            case .battery:    updateBattery()
            case .network:    updateThroughput()
            case .volume:     updateVolume()
            case .microphone: updateMicrophone()
            case .nowPlaying: refreshNowPlaying()
            }
        }
    }

    // MARK: Battery

    private func updateBattery() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
              let info = list.lazy
                .compactMap({ IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any] })
                .first(where: { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType })
        else {
            battery = nil
            return
        }
        let current = info[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = info[kIOPSMaxCapacityKey] as? Int ?? 100
        let toEmpty = info[kIOPSTimeToEmptyKey] as? Int
        let toFull = info[kIOPSTimeToFullChargeKey] as? Int
        battery = Battery(percent: max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current,
                          charging: info[kIOPSIsChargingKey] as? Bool ?? false,
                          onAC: (info[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                          minutesToEmpty: toEmpty.flatMap { $0 > 0 ? $0 : nil },
                          minutesToFull: toFull.flatMap { $0 > 0 ? $0 : nil })
    }

    // MARK: Network

    private func startPathMonitor() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let name = path.usesInterfaceType(.wifi) ? "Wi-Fi"
                : path.usesInterfaceType(.wiredEthernet) ? "Ethernet"
                : path.usesInterfaceType(.cellular) ? "Cellular"
                : online ? "Connected" : "Offline"
            Task { @MainActor in
                self?.online = online
                self?.interface = name
            }
        }
        m.start(queue: DispatchQueue(label: "com.harshat.NotchWidget.path"))
        pathMonitor = m
    }

    private func updateThroughput() {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
                  let data = ifa.ifa_data, String(cString: ifa.ifa_name).hasPrefix("en") else { continue }
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            rx += UInt64(d.ifi_ibytes)
            tx += UInt64(d.ifi_obytes)
        }
        let now = Date()
        defer { prevBytes = (rx, tx, now) }
        guard let prev = prevBytes else { return }
        let dt = now.timeIntervalSince(prev.at)
        guard dt > 0.2, rx >= prev.rx, tx >= prev.tx else { return }   // 32-bit counters can wrap
        downRate = Double(rx - prev.rx) / dt
        upRate = Double(tx - prev.tx) / dt
    }

    // MARK: Output volume

    private func updateVolume() {
        guard let dev = Audio.defaultDevice(input: false) else {
            volume = nil
            return
        }
        volume = Audio.volume(dev, input: false)
        muted = Audio.mute(dev, input: false) ?? false
        outputName = Audio.name(dev) ?? ""
    }

    func setVolume(_ value: Float) {
        guard let dev = Audio.defaultDevice(input: false) else { return }
        Audio.setVolume(dev, input: false, max(0, min(1, value)))
        if muted, value > 0 { Audio.setMute(dev, input: false, false) }
        updateVolume()
    }

    func toggleMute() {
        guard let dev = Audio.defaultDevice(input: false) else { return }
        Audio.setMute(dev, input: false, !muted)
        updateVolume()
    }

    // MARK: Microphone

    private func updateMicrophone() {
        guard let dev = Audio.defaultDevice(input: true) else {
            micInUse = false
            micName = "No microphone"
            return
        }
        micInUse = Audio.isRunningSomewhere(dev)
        micName = Audio.name(dev) ?? "Microphone"
        if let m = Audio.mute(dev, input: true) {
            micMuted = m
        } else if let v = Audio.volume(dev, input: true) {
            micMuted = v == 0
        }
    }

    /// Mutes the default input using the device's mute switch, or by zeroing its input level.
    func toggleMicMute() {
        guard let dev = Audio.defaultDevice(input: true) else { return }
        let target = !micMuted
        if !Audio.setMute(dev, input: true, target) {
            if target {
                micVolumeBeforeMute = Audio.volume(dev, input: true).flatMap { $0 > 0 ? $0 : nil } ?? 1
                Audio.setVolume(dev, input: true, 0)
            } else {
                Audio.setVolume(dev, input: true, micVolumeBeforeMute)
            }
        }
        updateMicrophone()
    }

    // MARK: Now playing (Music / Spotify via AppleScript)

    private static let players: [(bundleID: String, app: String, durationDivisor: Int, artwork: String)] = [
        ("com.apple.Music", "Music", 1, "\"\""),
        ("com.spotify.client", "Spotify", 1000, "(artwork url of t)"),
    ]

    private func refreshNowPlaying() {
        // Only ask apps that are already running — `tell application` would otherwise launch them.
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let candidates = Self.players.filter { running.contains($0.bundleID) }
        guard !candidates.isEmpty else {
            nowPlaying = nil
            updateArtwork(for: nil)
            return
        }
        scriptQueue.async { [weak self] in
            var best: NowPlaying?
            for p in candidates {
                let source = """
                tell application id "\(p.bundleID)"
                    if player state is stopped then return ""
                    set t to current track
                    return (name of t) & "||" & (artist of t) & "||" & (player position as text) & "||" & (((duration of t) / \(p.durationDivisor)) as text) & "||" & (player state as text) & "||" & \(p.artwork)
                end tell
                """
                guard let raw = Self.runScript(source), !raw.isEmpty else { continue }
                let parts = raw.components(separatedBy: "||")
                guard parts.count >= 5 else { continue }
                let number = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
                let art = parts.count > 5 ? parts[5].trimmingCharacters(in: .whitespaces) : ""
                let info = NowPlaying(app: p.app, bundleID: p.bundleID, title: parts[0], artist: parts[1],
                                      playing: parts[4].contains("playing"),
                                      position: number(parts[2]), duration: number(parts[3]), fetchedAt: Date(),
                                      artworkURL: art.isEmpty ? nil : art)
                if best == nil || (info.playing && best?.playing == false) { best = info }
            }
            Task { @MainActor in
                guard let self else { return }
                self.nowPlaying = best
                self.updateArtwork(for: best)
            }
        }
    }

    /// Re-reads the player shortly after a song was changed from the Up Next / Playlists panel.
    func refreshNowPlayingSoon() {
        refreshNowPlaying()
    }

    /// Loads the cover once per song.
    private func updateArtwork(for np: NowPlaying?) {
        guard let np else {
            artwork = nil
            artworkKey = nil
            return
        }
        guard np.trackKey != artworkKey else { return }
        artworkKey = np.trackKey
        artwork = nil
        let key = np.trackKey
        if let link = np.artworkURL, let url = URL(string: link) {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return }
                if self.artworkKey == key { self.artwork = image }
            }
        } else if np.bundleID == "com.apple.Music" {
            scriptQueue.async { [weak self] in
                var error: NSDictionary?
                let result = NSAppleScript(source: "tell application id \"com.apple.Music\" to get raw data of artwork 1 of current track")?
                    .executeAndReturnError(&error)
                let image = error == nil ? result.flatMap { NSImage(data: $0.data) } : nil
                Task { @MainActor in
                    if self?.artworkKey == key { self?.artwork = image }
                }
            }
        }
    }

    /// Average colour of the image, pushed to a saturated, bright tone so it reads as a glow on black.
    private static func tint(_ image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let avg = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        avg.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        // Near-grey covers get a neutral, cool white glow instead of a muddy one.
        if sat < 0.12 { return Color(hue: 0.6, saturation: 0.08, brightness: 0.95) }
        return Color(hue: Double(h), saturation: Double(max(0.55, min(0.9, sat * 1.4))), brightness: Double(max(0.82, b)))
    }

    func mediaCommand(_ command: String) {
        guard let np = nowPlaying else { return }
        scriptQueue.async { [weak self] in
            _ = Self.runScript("tell application id \"\(np.bundleID)\" to \(command)")
            Task { @MainActor in self?.refreshNowPlaying() }
        }
    }

    /// Runs on `scriptQueue` only (NSAppleScript isn't thread-safe, so it's confined to one queue).
    nonisolated private static func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue : nil
    }
}

// MARK: - CoreAudio helpers

private enum Audio {
    static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return st == noErr && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector, input: Bool) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func volume(_ dev: AudioDeviceID, input: Bool) -> Float? {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var v = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    @discardableResult
    static func setVolume(_ dev: AudioDeviceID, input: Bool, _ value: Float) -> Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        var v = Float32(value)
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    static func mute(_ dev: AudioDeviceID, input: Bool) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v != 0 : nil
    }

    /// Returns false when the device has no settable mute switch.
    @discardableResult
    static func setMute(_ dev: AudioDeviceID, input: Bool, _ on: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute, input: input)
        var settable = DarwinBoolean(false)
        guard AudioObjectHasProperty(dev, &addr),
              AudioObjectIsPropertySettable(dev, &addr, &settable) == noErr, settable.boolValue else { return false }
        var v = UInt32(on ? 1 : 0)
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    static func isRunningSomewhere(_ dev: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    static func name(_ dev: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

// MARK: - Keyboard backlight and display brightness

/// Keyboard backlight (CoreBrightness) and built-in display brightness (DisplayServices). Both are
/// private macOS frameworks with no public alternative; every call checks the API is there first,
/// so a future macOS that changes them just hides the widgets' controls instead of crashing.
@MainActor
enum BrightnessControl {
    private static let keyboardClient: (client: NSObject, id: UInt64)? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = cls.init()
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard client.responds(to: idsSel),
              let ids = client.perform(idsSel)?.takeRetainedValue() as? [NSNumber], !ids.isEmpty else { return nil }
        // Prefer the built-in keyboard.
        let builtInSel = NSSelectorFromString("isKeyboardBuiltIn:")
        if client.responds(to: builtInSel) {
            typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
            let f = unsafeBitCast(client.method(for: builtInSel), to: Fn.self)
            if let id = ids.first(where: { f(client, builtInSel, $0.uint64Value) }) { return (client, id.uint64Value) }
        }
        return (client, ids[0].uint64Value)
    }()

    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    static func keyboard() -> Float? {
        guard let kb = keyboardClient else { return nil }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard kb.client.responds(to: sel) else { return nil }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> Float
        return unsafeBitCast(kb.client.method(for: sel), to: Fn.self)(kb.client, sel, kb.id)
    }

    static func setKeyboard(_ value: Float) {
        guard let kb = keyboardClient else { return }
        let sel = NSSelectorFromString("setBrightness:forKeyboard:")
        guard kb.client.responds(to: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
        _ = unsafeBitCast(kb.client.method(for: sel), to: Fn.self)(kb.client, sel, max(0, min(1, value)), kb.id)
    }

    static func keyboardAuto() -> Bool {
        guard let kb = keyboardClient else { return false }
        let sel = NSSelectorFromString("isAutoBrightnessEnabledForKeyboard:")
        guard kb.client.responds(to: sel) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> Bool
        return unsafeBitCast(kb.client.method(for: sel), to: Fn.self)(kb.client, sel, kb.id)
    }

    static func setKeyboardAuto(_ on: Bool) {
        guard let kb = keyboardClient else { return }
        let sel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
        guard kb.client.responds(to: sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool
        _ = unsafeBitCast(kb.client.method(for: sel), to: Fn.self)(kb.client, sel, on, kb.id)
    }

    /// The built-in display, if one is connected and on.
    private static var builtInDisplay: CGDirectDisplayID? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func display() -> Float? {
        guard let ds = displayServices, let sym = dlsym(ds, "DisplayServicesGetBrightness"), let id = builtInDisplay else { return nil }
        typealias Fn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
        var value: Float = 0
        return unsafeBitCast(sym, to: Fn.self)(id, &value) == 0 ? value : nil
    }

    static func setDisplay(_ value: Float) {
        guard let ds = displayServices, let sym = dlsym(ds, "DisplayServicesSetBrightness"), let id = builtInDisplay else { return }
        typealias Fn = @convention(c) (UInt32, Float) -> Int32
        _ = unsafeBitCast(sym, to: Fn.self)(id, max(0.01, min(1, value)))
    }
}
