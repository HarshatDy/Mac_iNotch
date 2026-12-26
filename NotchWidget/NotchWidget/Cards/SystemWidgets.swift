import SwiftUI
import AppKit

// System widgets available from the widget basket. Each subscribes to the SystemMonitor feeds it
// shows only while it's on screen.

extension View {
    func feeds(_ feeds: SystemMonitor.Feed...) -> some View {
        onAppear { feeds.forEach { SystemMonitor.shared.acquire($0) } }
            .onDisappear { feeds.forEach { SystemMonitor.shared.release($0) } }
    }
}

enum SysFmt {
    static func bytes(_ b: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .memory)
    }

    static func rate(_ bps: Double) -> String {
        bps < 1000 ? "\(Int(bps)) B/s" : ByteCountFormatter.string(fromByteCount: Int64(bps), countStyle: .decimal) + "/s"
    }

    static func minutes(_ m: Int) -> String {
        m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// Big number with a smaller unit after it, e.g. "78 %".
private struct BigValue: View {
    let value: String
    var unit: String = ""
    var size: CGFloat = 32
    var color: Color = NT.label

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(value).font(NT.rounded(size)).foregroundStyle(color)
            if !unit.isEmpty {
                Text(unit).font(NT.rounded(size * 0.45, .medium)).foregroundStyle(NT.secondary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

struct Meter: View {
    let value: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(NT.track)
                Capsule().fill(color)
                    .frame(width: max(height, g.size.width * max(0, min(1, value))))
                    .animation(.easeOut(duration: 0.4), value: value)
            }
        }
        .frame(height: height)
    }
}

// MARK: - Clock

struct ClockWidget: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span

    var body: some View {
        let now = state.now
        Card(spacing: 4) {
            CardTitle(icon: .clock, color: NT.secondary) {
                Text("Clock")
            } right: {
                Text(TimeZone.current.abbreviation() ?? "").fontWeight(.regular).foregroundStyle(NT.tertiary)
            }
            Spacer(minLength: 0)
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(NT.rounded(span.cols > 1 || span.rows > 1 ? 46 : 34))
                .monospacedDigit()
                .foregroundStyle(NT.label)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                .font(NT.font(12))
                .foregroundStyle(NT.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - Battery

struct BatteryWidget: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        let b = monitor.battery
        let color = b.map(Self.color) ?? NT.tertiary
        Card(spacing: 8) {
            CardTitle(icon: .battery, color: color) {
                Text("Battery")
            } right: {
                if b?.charging == true { Icon(name: .bolt, size: 12, color: NT.green, stroke: 2) }
            }
            Spacer(minLength: 0)
            if let b {
                BigValue(value: "\(b.percent)", unit: "%", size: 34)
                Meter(value: Double(b.percent) / 100, color: color)
                Text(Self.status(b))
                    .font(NT.font(11))
                    .foregroundStyle(NT.secondary)
                    .lineLimit(1)
            } else {
                Text("No battery")
                    .font(NT.font(15, .semibold))
                    .foregroundStyle(NT.label)
                Text("This Mac runs on mains power.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
        .feeds(.battery)
    }

    private static func color(_ b: SystemMonitor.Battery) -> Color {
        if b.charging || b.onAC { return NT.green }
        return b.percent <= 10 ? NT.red : b.percent <= 20 ? NT.yellow : NT.green
    }

    private static func status(_ b: SystemMonitor.Battery) -> String {
        if b.charging { return b.minutesToFull.map { "Charging · \(SysFmt.minutes($0)) to full" } ?? "Charging" }
        if b.onAC { return b.percent >= 99 ? "Fully charged" : "On power adapter" }
        return b.minutesToEmpty.map { "\(SysFmt.minutes($0)) left" } ?? "On battery"
    }
}

// MARK: - Network

struct NetworkWidget: View {
    @Environment(\.widgetSpan) private var span
    private let monitor = SystemMonitor.shared

    var body: some View {
        Card(spacing: 8) {
            CardTitle(icon: .network, color: NT.blue) {
                Text("Network")
            } right: {
                HStack(spacing: 4) {
                    Circle().fill(monitor.online ? NT.green : NT.red).frame(width: 6, height: 6)
                    Text(monitor.interface).fontWeight(.regular).foregroundStyle(NT.secondary)
                }
            }
            Spacer(minLength: 0)
            let layout = span.cols > 1 ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            layout {
                rateRow(.arrowDown, "Down", monitor.downRate, NT.blue)
                rateRow(.arrowUp, "Up", monitor.upRate, NT.green)
            }
        }
        .feeds(.network)
    }

    private func rateRow(_ icon: NIcon, _ label: String, _ value: Double, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Icon(name: icon, size: 13, color: color, stroke: 2.2)
            VStack(alignment: .leading, spacing: 0) {
                Text(SysFmt.rate(value))
                    .font(NT.rounded(span.cols > 1 ? 18 : 15))
                    .monospacedDigit()
                    .foregroundStyle(NT.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(label).font(NT.font(10.5)).foregroundStyle(NT.tertiary)
            }
        }
    }
}

// MARK: - Volume

struct VolumeWidget: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        Card(spacing: 8) {
            CardTitle(icon: monitor.muted ? .speakerSlash : .speaker, color: NT.pink) {
                Text("Volume")
            } right: {
                Text(monitor.outputName).fontWeight(.regular).foregroundStyle(NT.tertiary).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            if let volume = monitor.volume {
                HStack(alignment: .firstTextBaseline) {
                    BigValue(value: monitor.muted ? "Muted" : "\(Int((volume * 100).rounded()))",
                             unit: monitor.muted ? "" : "%", size: monitor.muted ? 24 : 30,
                             color: monitor.muted ? NT.secondary : NT.label)
                    Spacer(minLength: 0)
                    Button { monitor.toggleMute() } label: {
                        Icon(name: monitor.muted ? .speakerSlash : .speaker, size: 13, stroke: 2)
                    }
                    .buttonStyle(MiniButtonStyle(size: 26))
                    .help(monitor.muted ? "Unmute" : "Mute")
                }
                VolumeSlider(value: monitor.muted ? 0 : Double(volume)) { monitor.setVolume(Float($0)) }
            } else {
                Text("This output’s volume is set on the device.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
        .feeds(.volume)
    }
}

struct VolumeSlider: View {
    let value: Double
    var tint: Color = NT.pink
    let onChange: (Double) -> Void
    @State private var dragging: Double?

    var body: some View {
        GeometryReader { g in
            let v = dragging ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(NT.track).frame(height: 6)
                Capsule().fill(tint).frame(width: max(6, g.size.width * v), height: 6)
                Circle().fill(Color.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: (g.size.width - 14) * v)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let x = max(0, min(1, drag.location.x / max(1, g.size.width)))
                dragging = x
                onChange(x)
            }.onEnded { _ in dragging = nil })
        }
        .frame(height: 16)
    }
}

// MARK: - Now Playing

/// Album art, song, progress and controls. Large size also lists what's up next on Spotify; the list
/// button opens the full Up Next / Playlists panel.
struct NowPlayingWidget: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span
    private let monitor = SystemMonitor.shared
    private let spotify = SpotifyService.shared

    var body: some View {
        Card(spacing: 8) {
            CardTitle(icon: .music, color: NT.pink) {
                Text("Now Playing")
            } right: {
                HStack(spacing: 6) {
                    if let np = monitor.nowPlaying { Text(np.app).fontWeight(.regular).foregroundStyle(NT.tertiary) }
                    Button { state.showMusic = true } label: { Icon(name: .list, size: 11, stroke: 2.2) }
                        .buttonStyle(MiniButtonStyle(size: 20))
                        .help("Up next and playlists")
                }
            }
            if let np = monitor.nowPlaying {
                let elapsed = min(np.duration, np.position + (np.playing ? state.now.timeIntervalSince(np.fetchedAt) : 0))
                let artSize: CGFloat = span.rows > 1 ? 72 : 44
                HStack(spacing: 12) {
                    AlbumArt(image: monitor.artwork, bundleID: np.bundleID, size: artSize)
                    VStack(alignment: .leading, spacing: 2) {
                        Marquee(text: np.title)
                            .font(NT.font(span.rows > 1 ? 16 : 14, .semibold))
                            .foregroundStyle(NT.label)
                        Text(np.artist)
                            .font(NT.font(12))
                            .foregroundStyle(NT.secondary)
                            .lineLimit(1)
                    }
                }
                if span.rows > 1 && np.bundleID == "com.spotify.client" && spotify.connected {
                    UpNextPreview(tracks: Array(spotify.queue.prefix(3)))
                        .task(id: np.trackKey) { await spotify.refreshQueue(force: true) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text(SysFmt.clock(elapsed)).font(NT.font(10.5)).monospacedDigit().foregroundStyle(NT.tertiary)
                    Meter(value: np.duration > 0 ? elapsed / np.duration : 0, color: NT.pink, height: 4)
                    Text(SysFmt.clock(np.duration)).font(NT.font(10.5)).monospacedDigit().foregroundStyle(NT.tertiary)
                    HStack(spacing: 4) {
                        Button { monitor.mediaCommand("previous track") } label: { Icon(name: .backward, size: 11, stroke: 2) }
                        Button { monitor.mediaCommand("playpause") } label: { Icon(name: np.playing ? .pause : .play, size: 12, stroke: 2) }
                            .buttonStyle(MiniButtonStyle(size: 28, background: Color.white.opacity(0.18), hoverBackground: Color.white.opacity(0.28)))
                        Button { monitor.mediaCommand("next track") } label: { Icon(name: .forward, size: 11, stroke: 2) }
                    }
                    .buttonStyle(MiniButtonStyle(size: 24))
                }
            } else {
                Spacer(minLength: 0)
                Text("Nothing playing")
                    .font(NT.font(14, .semibold))
                    .foregroundStyle(NT.label)
                Text("Play something in Music or Spotify.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
                Spacer(minLength: 0)
            }
        }
        .feeds(.nowPlaying)
    }
}

/// The song's cover, or the player's app icon until it loads.
struct AlbumArt: View {
    let image: NSImage?
    let bundleID: String
    let size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.12))
                    .overlay(RoundedRectangle(cornerRadius: size * 0.12).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().aspectRatio(contentMode: .fit)
            } else {
                Icon(name: .music, size: size * 0.4, color: NT.pink)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.25), value: image)
    }
}

/// The next few Spotify songs, in the large Now Playing widget.
private struct UpNextPreview: View {
    let tracks: [SpotifyTrack]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Up next")
                .font(NT.font(10.5, .medium))
                .foregroundStyle(NT.tertiary)
            ForEach(tracks) { t in
                Button { Task { await SpotifyService.shared.jump(to: t) } } label: {
                    HStack(spacing: 6) {
                        CoverThumb(url: t.imageURL, size: 18)
                        Text(t.name).foregroundStyle(NT.label).lineLimit(1)
                        Text(t.artist).foregroundStyle(NT.tertiary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(NT.font(11))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Play now")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small cover image loaded from Spotify.
struct CoverThumb: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
            Color.white.opacity(0.08)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.12)))
    }
}

// MARK: - Microphone

struct MicrophoneWidget: View {
    @Environment(\.widgetSpan) private var span
    private let monitor = SystemMonitor.shared

    var body: some View {
        let muted = monitor.micMuted
        Card(spacing: 8) {
            CardTitle(icon: muted ? .micSlash : .mic, color: NT.orange) {
                Text("Microphone")
            } right: {
                if monitor.micInUse {
                    HStack(spacing: 4) {
                        Circle().fill(NT.orange).frame(width: 6, height: 6).pulsing(1.6)
                        Text("Live").foregroundStyle(NT.orange)
                    }
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Icon(name: muted ? .micSlash : .mic, size: 20, color: muted ? NT.red : (monitor.micInUse ? NT.orange : NT.secondary), stroke: 2)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(muted ? "Muted" : monitor.micInUse ? "In use" : "Not in use")
                        .font(NT.font(14, .semibold))
                        .foregroundStyle(NT.label)
                    Text(monitor.micName)
                        .font(NT.font(11))
                        .foregroundStyle(NT.tertiary)
                        .lineLimit(1)
                }
                if span.cols > 1 {
                    Spacer(minLength: 0)
                    Btn(variant: muted ? .prom : .glass, small: true, title: muted ? "Unmute" : "Mute") { monitor.toggleMicMute() }
                }
            }
            if span.cols == 1 {
                Btn(variant: muted ? .prom : .glass, small: true, title: muted ? "Unmute" : "Mute", stretch: true) { monitor.toggleMicMute() }
            }
        }
        .feeds(.microphone)
    }
}

// MARK: - Keyboard backlight

struct KeyboardLightWidget: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        Card(spacing: 8) {
            CardTitle(icon: .keyboardLight, color: NT.yellow) {
                Text("Keyboard Light")
            } right: {
                if monitor.keyboardLight != nil {
                    Button { monitor.toggleKeyboardAuto() } label: {
                        Text("Auto")
                            .font(NT.font(10.5, .semibold))
                            .foregroundStyle(monitor.keyboardAuto ? Color.black : NT.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Capsule().fill(monitor.keyboardAuto ? NT.yellow : Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .help(monitor.keyboardAuto ? "Adjusting in low light (click to turn off)" : "Adjust in low light")
                }
            }
            Spacer(minLength: 0)
            if let level = monitor.keyboardLight {
                BrightnessRow(value: level, tint: NT.yellow, lowIcon: "light.min", highIcon: "light.max") {
                    monitor.setKeyboardLight(Float($0))
                }
            } else {
                Text("This Mac’s keyboard light can’t be controlled.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
        .feeds(.brightness)
    }
}

// MARK: - Display brightness

struct DisplayBrightnessWidget: View {
    private let monitor = SystemMonitor.shared

    var body: some View {
        Card(spacing: 8) {
            CardTitle(icon: .sun, color: NT.orange) { Text("Display") }
            Spacer(minLength: 0)
            if let level = monitor.displayBrightness {
                BrightnessRow(value: level, tint: NT.orange, lowIcon: "sun.min", highIcon: "sun.max.fill") {
                    monitor.setDisplayBrightness(Float($0))
                }
            } else {
                Text("Only the built-in display can be dimmed here.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
        .feeds(.brightness)
    }
}

/// Percentage plus a slider between dim and bright icons.
private struct BrightnessRow: View {
    let value: Float
    let tint: Color
    let lowIcon: String
    let highIcon: String
    let onChange: (Double) -> Void

    var body: some View {
        BigValue(value: "\(Int((value * 100).rounded()))", unit: "%", size: 30)
        HStack(spacing: 8) {
            Image(systemName: lowIcon).font(.system(size: 10, weight: .semibold)).foregroundStyle(NT.tertiary)
            VolumeSlider(value: Double(value), tint: tint, onChange: onChange)
            Image(systemName: highIcon).font(.system(size: 12, weight: .semibold)).foregroundStyle(NT.secondary)
        }
    }
}

// MARK: - Calendar (month)

struct MonthCalendarWidget: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span
    private let calendar = CalendarService.shared

    var body: some View {
        let now = state.now
        Card(spacing: 6) {
            if span.cols > 1 && span.rows == 1 {
                HStack(alignment: .top, spacing: 16) {
                    MonthGrid(now: now, compact: true)
                        .frame(maxWidth: .infinity)
                    agenda(now)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                MonthGrid(now: now, compact: span.rows == 1)
                if span.rows > 1 { agenda(now) }
            }
        }
        .onTapGesture { calendar.openCalendarApp() }
        .help("Open Calendar")
    }

    @ViewBuilder
    private func agenda(_ now: Date) -> some View {
        let upcoming = calendar.events.filter { $0.end > now }.prefix(3)
        VStack(alignment: .leading, spacing: 6) {
            Text(now.formatted(.dateTime.weekday(.wide).day()))
                .font(NT.font(12, .semibold))
                .foregroundStyle(NT.red)
            if upcoming.isEmpty {
                Text(calendar.access == .granted ? "No more events today" : "Allow Calendar in Today to see events")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
            ForEach(Array(upcoming)) { e in
                HStack(spacing: 7) {
                    Capsule().fill(e.color).frame(width: 3, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title).font(NT.font(11.5, .medium)).foregroundStyle(NT.label).lineLimit(1)
                        Text(e.start.formatted(date: .omitted, time: .shortened))
                            .font(NT.font(10.5)).foregroundStyle(NT.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The current month, Monday or Sunday first as the system calendar says, today circled in red.
private struct MonthGrid: View {
    let now: Date
    let compact: Bool

    var body: some View {
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: now)!
        let days = cal.range(of: .day, in: .month, for: now)!.count
        let lead = (cal.component(.weekday, from: month.start) - cal.firstWeekday + 7) % 7
        let today = cal.component(.day, from: now)
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        let cells: [Int?] = Array(repeating: nil, count: lead) + (1...days).map { $0 }
        let fs: CGFloat = compact ? 9.5 : 11.5

        VStack(alignment: .leading, spacing: compact ? 3 : 5) {
            Text(now.formatted(.dateTime.month(.wide)).uppercased())
                .font(NT.font(compact ? 10.5 : 12, .bold))
                .foregroundStyle(NT.red)
            Grid(horizontalSpacing: 0, verticalSpacing: compact ? 1 : 3) {
                GridRow {
                    ForEach(Array(ordered.enumerated()), id: \.offset) { _, d in
                        Text(d).font(NT.font(fs - 1, .semibold)).foregroundStyle(NT.tertiary).frame(maxWidth: .infinity)
                    }
                }
                ForEach(0..<((cells.count + 6) / 7), id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { i in
                            let idx = week * 7 + i
                            let day = idx < cells.count ? cells[idx] : nil
                            Text(day.map(String.init) ?? "")
                                .font(NT.font(fs, day == today ? .bold : .medium))
                                .monospacedDigit()
                                .foregroundStyle(day == today ? Color.white : NT.label)
                                .frame(width: fs * 1.8, height: fs * 1.8)
                                .background(Circle().fill(day == today ? NT.red : .clear))
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Storage

struct StorageWidget: View {
    private let monitor = SystemMonitor.shared
    @Environment(\.widgetSpan) private var span

    var body: some View {
        let used = max(0, monitor.diskTotal - monitor.diskFree)
        let share = monitor.diskTotal > 0 ? used / monitor.diskTotal : 0
        let color = share > 0.9 ? NT.red : share > 0.8 ? NT.yellow : NT.indigo
        Card(spacing: 8) {
            CardTitle(icon: .disk, color: NT.indigo) {
                Text("Storage")
            } right: {
                if span.cols > 1 {
                    Text("Macintosh HD").fontWeight(.regular).foregroundStyle(NT.tertiary)
                }
            }
            Spacer(minLength: 0)
            BigValue(value: SysFmt.bytes(monitor.diskFree), unit: "free", size: 26, color: NT.label)
            Meter(value: share, color: color)
            Text("\(SysFmt.bytes(used)) of \(SysFmt.bytes(monitor.diskTotal)) used")
                .font(NT.font(11))
                .foregroundStyle(NT.secondary)
                .lineLimit(1)
        }
        .feeds(.storage)
    }
}
