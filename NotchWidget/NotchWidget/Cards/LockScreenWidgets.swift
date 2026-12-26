import SwiftUI

// MARK: - Layout engine

/// One placed widget, in screen points (top-left origin).
struct LockFrame: Identifiable, Equatable {
    let kind: LockWidget
    var rect: CGRect
    var id: LockWidget { kind }
}

/// Where lock-screen widgets go. Widgets use the notch's size presets (Small 1×1 … Full width 4×1) on a
/// fixed cell, and can sit anywhere on screen except the system clock area and the protected password
/// area. A widget whose spot is taken, off screen or in a kept-out area moves to the nearest free spot.
enum LockLayout {
    static let cell: CGFloat = 168
    static let gap: CGFloat = 12
    static let margin: CGFloat = 24
    private static let step: CGFloat = 12

    static func pixels(_ s: WidgetSize) -> CGSize {
        CGSize(width: cell * CGFloat(s.cols) + gap * CGFloat(s.cols - 1),
               height: cell * CGFloat(s.rows) + gap * CGFloat(s.rows - 1))
    }

    /// Where macOS shows your picture, the password field and the Touch ID hint. Never covered.
    static func protected(_ screen: CGSize) -> CGRect {
        let w = min(460, screen.width * 0.34)
        let top = screen.height * 0.68
        return CGRect(x: (screen.width - w) / 2, y: top, width: w, height: screen.height - top)
    }

    /// Where macOS draws its own date and big clock, plus the notch above them. Never covered, so
    /// widgets don't sit on top of the system clock.
    static func clockArea(_ screen: CGSize) -> CGRect {
        let w = min(720, screen.width * 0.48)
        return CGRect(x: (screen.width - w) / 2, y: 0, width: w, height: screen.height * 0.34)
    }

    /// Every area widgets keep out of.
    static func keepOut(_ screen: CGSize) -> [CGRect] { [clockArea(screen), protected(screen)] }

    static func bounds(_ screen: CGSize) -> CGRect {
        CGRect(origin: .zero, size: screen).insetBy(dx: margin, dy: margin)
    }

    static func isValid(_ r: CGRect, screen: CGSize, others: [CGRect]) -> Bool {
        bounds(screen).contains(r)
            && !keepOut(screen).contains { $0.insetBy(dx: -gap, dy: -gap).intersects(r) }
            && !others.contains { $0.insetBy(dx: -gap / 2, dy: -gap / 2).intersects(r) }
    }

    /// The valid top-left corner closest to `origin`, searching outward ring by ring.
    static func nearestFree(_ size: CGSize, near origin: CGPoint, screen: CGSize, others: [CGRect]) -> CGPoint? {
        let b = bounds(screen)
        let start = CGPoint(x: min(max(origin.x, b.minX), max(b.minX, b.maxX - size.width)),
                            y: min(max(origin.y, b.minY), max(b.minY, b.maxY - size.height)))
        let maxRing = Int(max(screen.width, screen.height) / step) + 1
        for ring in 0...maxRing {
            var best: CGPoint?
            var bestDist = CGFloat.infinity
            let d = CGFloat(ring) * step
            for i in -ring...ring {
                let t = CGFloat(i) * step
                for p in [CGPoint(x: start.x + t, y: start.y - d), CGPoint(x: start.x + t, y: start.y + d),
                          CGPoint(x: start.x - d, y: start.y + t), CGPoint(x: start.x + d, y: start.y + t)] {
                    guard isValid(CGRect(origin: p, size: size), screen: screen, others: others) else { continue }
                    let dist = hypot(p.x - origin.x, p.y - origin.y)
                    if dist < bestDist { bestDist = dist; best = p }
                }
            }
            if let best { return best }
        }
        return nil
    }

    /// Every shown widget's frame on a screen of `screen` size. Earlier widgets keep their spot; a later
    /// one that would overlap moves to the nearest free spot. Widgets with no room at all are left out.
    static func frames(_ p: LockPrefs, screen: CGSize) -> [LockFrame] {
        let targets = preset(p.placement, p, screen: screen)
        var placed: [LockFrame] = []
        for kind in p.widgets {
            let size = pixels(p.size(kind))
            let origin = p.position(kind).map { CGPoint(x: $0.x * screen.width, y: $0.y * screen.height) }
                ?? targets[kind] ?? CGPoint(x: margin, y: margin)
            var rect = CGRect(origin: origin, size: size)
            let others = placed.map(\.rect)
            if !isValid(rect, screen: screen, others: others) {
                guard let free = nearestFree(size, near: origin, screen: screen, others: others) else { continue }
                rect.origin = free
            }
            placed.append(LockFrame(kind: kind, rect: rect))
        }
        return placed
    }

    /// Fixes every widget where it is now, so later size changes or new widgets don't move the others.
    static func pinned(_ p: LockPrefs, screen: CGSize) -> LockPrefs {
        var p = p
        for f in frames(p, screen: screen) {
            p.positions[f.kind.rawValue] = CGPoint(x: f.rect.minX / screen.width, y: f.rect.minY / screen.height)
        }
        return p
    }

    /// Starting spots for an arrangement (before collisions are sorted out).
    static func preset(_ placement: LockPlacement, _ p: LockPrefs, screen: CGSize) -> [LockWidget: CGPoint] {
        var out: [LockWidget: CGPoint] = [:]
        let m = margin + 16
        switch placement {
        case .aroundClock:
            // Either side of the system clock, level with it. Our own clock (if shown) goes just
            // below the system one.
            let area = clockArea(screen)
            var left = area.minX - gap, right = area.maxX + gap
            if p.widgets.contains(.clock) {
                let s = pixels(p.size(.clock))
                out[.clock] = CGPoint(x: (screen.width - s.width) / 2, y: area.maxY + 2 * gap)
            }
            for (i, kind) in p.widgets.filter({ $0 != .clock }).enumerated() {
                let s = pixels(p.size(kind))
                let top = max(margin, area.midY - s.height / 2)
                if i % 2 == 0 { left -= s.width; out[kind] = CGPoint(x: left, y: top); left -= 2 * gap }
                else { out[kind] = CGPoint(x: right, y: top); right += s.width + 2 * gap }
            }
        case .bottomRow:
            var left = m, right = screen.width - m
            for (i, kind) in p.widgets.enumerated() {
                let s = pixels(p.size(kind))
                let y = screen.height - m - s.height
                if i % 2 == 0 { out[kind] = CGPoint(x: left, y: y); left += s.width + 2 * gap }
                else { right -= s.width; out[kind] = CGPoint(x: right, y: y); right -= 2 * gap }
            }
        case .leftColumn:
            var y = m
            for kind in p.widgets {
                out[kind] = CGPoint(x: m, y: y)
                y += pixels(p.size(kind)).height + 2 * gap
            }
        }
        return out
    }
}

extension LockPlacement {
    var label: String {
        switch self {
        case .aroundClock: return "Around the clock"
        case .bottomRow:   return "Bottom row"
        case .leftColumn:  return "Left column"
        }
    }
}

// MARK: - Overlay

/// Everything drawn over the lock screen, for a screen of `size`. The same view runs live (over the real
/// lock screen), in the full-screen editor, and scaled down in Settings.
struct LockOverlayView: View {
    enum Mode: Equatable {
        /// Over the real lock screen. With `separateButtons`, the media buttons are drawn by a small
        /// clickable window instead (the overlay itself never takes clicks).
        case live(separateButtons: Bool)
        /// Full-screen editor.
        case preview
        /// Scaled down in Settings: no animation, empty widgets shown so the layout is visible.
        case thumbnail

        var isLive: Bool { if case .live = self { return true } else { return false } }
    }

    let size: CGSize
    let mode: Mode
    @Environment(NotchState.self) private var state

    var body: some View {
        let p = state.lockPrefs
        ZStack(alignment: .topLeading) {
            ForEach(LockLayout.frames(p, screen: size)) { f in
                LockWidgetView(kind: f.kind, span: p.size(f.kind), rect: f.rect.size, mode: mode)
                    .offset(x: f.rect.minX, y: f.rect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background { feedHolders(p.widgets) }
        .allowsHitTesting(mode != .thumbnail)
    }

    /// Keeps SystemMonitor polling only the feeds the chosen widgets show, and only while this is on screen.
    @ViewBuilder
    private func feedHolders(_ items: [LockWidget]) -> some View {
        ZStack {
            if items.contains(.nowPlaying) { Color.clear.frame(width: 1, height: 1).feeds(.nowPlaying) }
            if items.contains(.battery) { Color.clear.frame(width: 1, height: 1).feeds(.battery) }
        }
    }
}

/// One widget drawn at exactly its size.
struct LockWidgetView: View {
    let kind: LockWidget
    let span: WidgetSize
    let rect: CGSize
    let mode: LockOverlayView.Mode

    var body: some View {
        Group {
            switch kind {
            case .nowPlaying: LockNowPlaying(mode: mode, span: span, size: rect)
            case .clock:      LockClock(span: span, size: rect)
            case .upNext:     LockUpNext(mode: mode, span: span, size: rect)
            case .timers:     LockTimers(mode: mode, span: span, size: rect)
            case .today:      LockToday(span: span, size: rect)
            case .battery:    LockBattery(mode: mode, span: span, size: rect)
            case .brainDump:  LockBrainDump(mode: mode, span: span, size: rect)
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
    }
}

// MARK: - Card

/// A widget card, exactly `size` big, in the chosen style (Settings → Lock Screen → Widget style).
private struct LockCard<Content: View>: View {
    let size: CGSize
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    @Environment(NotchState.self) private var state

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let card = VStack(alignment: .leading, spacing: spacing) { content }
            .padding(16)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        switch state.lockPrefs.cardStyle {
        case .glass:
            // macOS Liquid Glass. A faint dark tint keeps white text readable on bright wallpapers.
            card
                .glassEffect(.regular.tint(Color.black.opacity(0.18)), in: shape)
                .overlay(shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.03)], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.6))
        case .solid:
            // Opaque, like the notch panel's cards on black.
            card
                .background(shape.fill(Color(hex: 0x1C1C1E)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        }
    }
}

private struct LockNote: View {
    let text: String
    var body: some View {
        Text(text).font(NT.font(12.5)).foregroundStyle(NT.tertiary)
    }
}

/// Big number that shrinks to fit.
private func bigText(_ s: String, _ size: CGFloat, _ weight: Font.Weight = .semibold) -> some View {
    Text(s).font(NT.rounded(size, weight)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.4)
}

// MARK: - Now Playing

private struct LockNowPlaying: View {
    let mode: LockOverlayView.Mode
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state
    @Environment(LockOverlayLayout.self) private var layout
    private let monitor = SystemMonitor.shared

    var body: some View {
        if let np = monitor.nowPlaying {
            card(np)
        } else if !mode.isLive {
            LockCard(size: size) {
                CardTitle(icon: .music, color: NT.pink) { Text("Now Playing") }
                LockNote(text: "Nothing playing")
            }
        }
    }

    private func card(_ np: SystemMonitor.NowPlaying) -> some View {
        let tint = monitor.artworkTint ?? NT.pink
        let elapsed = min(np.duration, np.position + (np.playing ? state.now.timeIntervalSince(np.fetchedAt) : 0))
        let fraction = np.duration > 0 ? max(0, min(1, elapsed / np.duration)) : 0

        return LockCard(size: size, spacing: 4) {
            switch span {
            case .small:
                art(np, 76, tint)
                Spacer(minLength: 0)
                titles(np, 13, 11)
                bar(fraction, height: 3)
            case .wide:
                HStack(spacing: 14) {
                    art(np, 120, tint)
                    VStack(alignment: .leading, spacing: 3) {
                        titles(np, 16, 12.5)
                        bar(fraction, height: 4).padding(.top, 4)
                        times(elapsed, np.duration)
                        buttons
                    }
                }
            case .tall:
                art(np, 136, tint)
                Spacer(minLength: 0)
                titles(np, 15, 12)
                bar(fraction, height: 4).padding(.top, 2)
                times(elapsed, np.duration)
                buttons
            case .large:
                art(np, 176, tint)
                Spacer(minLength: 0)
                appLabel(np)
                titles(np, 20, 14.5)
                bar(fraction, height: 5).padding(.top, 4)
                times(elapsed, np.duration)
                buttons
            case .full:
                HStack(spacing: 18) {
                    art(np, 136, tint)
                    VStack(alignment: .leading, spacing: 3) {
                        appLabel(np)
                        titles(np, 21, 15)
                        bar(fraction, height: 5).padding(.top, 6)
                        times(elapsed, np.duration)
                    }
                    buttons
                }
            }
        }
        .background {
            if state.prefs.bannerGlow {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(tint.opacity(0.28))
                    .blur(radius: 26)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Cover that glows and thumps per the Song banner settings. While locked it's the steady pulse:
    /// beat listening is off then (see NotchState.screenLocked).
    private func art(_ np: SystemMonitor.NowPlaying, _ side: CGFloat, _ tint: Color) -> some View {
        let animate = mode != .thumbnail && np.playing && state.prefs.bannerThump
        let glow = state.prefs.bannerGlow
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: !animate)) { ctx in
            let pulse = animate
                ? MusicPulse.now(true, t: ctx.date.timeIntervalSinceReferenceDate, prefs: state.prefs)
                : MusicPulse(kick: 0, energy: 0.4, bands: nil)
            AlbumArt(image: monitor.artwork, bundleID: np.bundleID, size: side)
                .shadow(color: tint.opacity(glow ? 0.4 + 0.45 * pulse.kick : 0), radius: 12 + 14 * pulse.kick)
                .scaleEffect(1 + 0.05 * pulse.kick)
        }
        .frame(width: side, height: side)
    }

    private func appLabel(_ np: SystemMonitor.NowPlaying) -> some View {
        Text(np.app.uppercased()).font(NT.font(10.5, .semibold)).tracking(0.6).foregroundStyle(NT.tertiary)
    }

    @ViewBuilder
    private func titles(_ np: SystemMonitor.NowPlaying, _ t: CGFloat, _ a: CGFloat) -> some View {
        Text(np.title).font(NT.font(t, .semibold)).tracking(-0.3).foregroundStyle(NT.label).lineLimit(1)
        Text(np.artist).font(NT.font(a)).foregroundStyle(NT.secondary).lineLimit(1)
    }

    private func bar(_ fraction: Double, height: CGFloat) -> some View {
        Capsule().fill(NT.track)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Capsule().fill(Color.white.opacity(0.85)).frame(width: g.size.width * fraction)
                }
            }
    }

    private func times(_ elapsed: Double, _ duration: Double) -> some View {
        HStack {
            Text(SysFmt.clock(elapsed))
            Spacer()
            Text("-" + SysFmt.clock(max(0, duration - elapsed)))
        }
        .font(NT.font(10.5, .medium)).monospacedDigit()
        .foregroundStyle(NT.tertiary)
    }

    /// Display-only unless "Allow media buttons" is on. Live, the overlay leaves a gap here and the
    /// controller puts a small clickable window exactly over it.
    @ViewBuilder
    private var buttons: some View {
        if state.lockPrefs.mediaButtons {
            if case .live(separateButtons: true) = mode {
                Color.clear
                    .frame(width: LockMediaButtons.size.width, height: LockMediaButtons.size.height)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { layout.buttonsFrame = $0 }
                    .onDisappear { layout.buttonsFrame = nil }
            } else {
                LockMediaButtons()
            }
        }
    }
}

/// Previous / play-pause / next. On the lock screen these live in their own small window, the only part
/// of the overlay that takes clicks (and never keyboard focus). Same size everywhere, so the clickable
/// window always matches.
struct LockMediaButtons: View {
    static let size = CGSize(width: 136, height: 36)
    private let monitor = SystemMonitor.shared

    var body: some View {
        let playing = monitor.nowPlaying?.playing == true
        HStack(spacing: 10) {
            Button { monitor.mediaCommand("previous track") } label: { Icon(name: .backward, size: 14, stroke: 2) }
                .buttonStyle(MiniButtonStyle(size: 32))
            Button { monitor.mediaCommand("playpause") } label: { Icon(name: playing ? .pause : .play, size: 16, stroke: 2) }
                .buttonStyle(MiniButtonStyle(size: 36, background: Color.white.opacity(0.18), hoverBackground: Color.white.opacity(0.28)))
            Button { monitor.mediaCommand("next track") } label: { Icon(name: .forward, size: 14, stroke: 2) }
                .buttonStyle(MiniButtonStyle(size: 32))
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
    }
}

// MARK: - Clock (floats without a card, like the system clock)

private struct LockClock: View {
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state

    var body: some View {
        let now = state.now
        let time = now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
        let longDate = now.formatted(.dateTime.weekday(.wide).day().month(.wide))
        let shortDate = now.formatted(.dateTime.weekday(.abbreviated).day())
        Group {
            switch span {
            case .small:
                VStack(spacing: 0) {
                    date(shortDate, 14)
                    clockText(time, 58)
                }
            case .wide:
                VStack(spacing: 0) {
                    date(longDate, 17)
                    clockText(time, 104)
                }
            case .tall:
                VStack(spacing: -14) {
                    date(shortDate, 16).padding(.bottom, 14)
                    clockText(now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted))), 120)
                    clockText(now.formatted(.dateTime.minute(.twoDigits)), 120)
                }
            case .large:
                VStack(spacing: 0) {
                    date(longDate, 22)
                    clockText(time, 150)
                }
            case .full:
                HStack(alignment: .lastTextBaseline, spacing: 22) {
                    clockText(time, 140)
                    date(longDate, 24)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.35), radius: 14, y: 4)
    }

    private func date(_ s: String, _ size: CGFloat) -> some View {
        Text(s).font(NT.font(size, .semibold)).foregroundStyle(NT.secondary).lineLimit(1).minimumScaleFactor(0.6)
    }

    private func clockText(_ s: String, _ size: CGFloat) -> some View {
        bigText(s, size).tracking(-2)
            .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.78)], startPoint: .top, endPoint: .bottom))
    }
}

// MARK: - Up next

private struct LockUpNext: View {
    let mode: LockOverlayView.Mode
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state
    private let calendar = CalendarService.shared

    private struct Item: Identifiable {
        let id: String
        let icon: NIcon
        let color: Color
        let title: String
        let subtitle: String
        let date: Date
    }

    private var items: [Item] {
        let now = state.now
        let details = state.lockPrefs.showDetails
        let events = calendar.events.filter { $0.end > now }.map { e in
            Item(id: e.id, icon: .calendar, color: e.color, title: details ? e.title : "Event",
                 subtitle: e.start <= now ? "Now · until \(Fmt.time(e.end))" : "\(Fmt.time(e.start)) · \(Fmt.countdown(e.start, now))",
                 date: e.start)
        }
        let reminders = state.upcomingReminders.compactMap { r in
            r.due.map { due in
                Item(id: r.id.uuidString, icon: .bell, color: NT.orange, title: details ? r.title : "Reminder",
                     subtitle: "\(Fmt.shortDue(due, now)) · \(Fmt.countdown(due, now))", date: due)
            }
        }
        return (events + reminders).sorted { $0.date < $1.date }
    }

    var body: some View {
        let limit: Int = {
            switch span {
            case .small:        return 1
            case .wide:         return 2
            case .full:         return 4
            case .tall, .large: return 5
            }
        }()
        let shown = Array(items.prefix(limit))
        if !shown.isEmpty || !mode.isLive {
            LockCard(size: size, spacing: 10) {
                CardTitle(icon: .calendar, color: NT.blue) { Text("Up next") }
                if shown.isEmpty {
                    LockNote(text: "Nothing coming up")
                } else if span == .small, let i = shown.first {
                    Icon(name: i.icon, size: 16, color: i.color, stroke: 2)
                    Text(i.title).font(NT.font(15, .semibold)).foregroundStyle(NT.label).lineLimit(2)
                    Text(i.subtitle).font(NT.font(11)).foregroundStyle(NT.secondary).lineLimit(2)
                } else if span == .full {
                    HStack(alignment: .top, spacing: 18) {
                        VStack(alignment: .leading, spacing: 10) { ForEach(shown.prefix(2)) { row($0) } }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 10) { ForEach(shown.dropFirst(2)) { row($0) } }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    ForEach(shown) { row($0, big: span == .large) }
                }
            }
        }
    }

    private func row(_ i: Item, big: Bool = false) -> some View {
        let dot: CGFloat = big ? 34 : 28
        return HStack(spacing: 10) {
            Icon(name: i.icon, size: dot * 0.5, color: i.color, stroke: 2)
                .frame(width: dot, height: dot)
                .background(Circle().fill(i.color.opacity(0.18)))
            VStack(alignment: .leading, spacing: 1) {
                Text(i.title).font(NT.font(big ? 16 : 14, .semibold)).foregroundStyle(NT.label).lineLimit(1)
                Text(i.subtitle).font(NT.font(big ? 12.5 : 11.5)).foregroundStyle(NT.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: - Timers

private struct LockTimers: View {
    let mode: LockOverlayView.Mode
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state

    private struct Info: Identifiable {
        let id: String
        let progress: Double
        let color: Color
        let value: String
        let label: String
        let sub: String
    }

    private var timers: [Info] {
        var out: [Info] = []
        let pomo = state.pomo
        if pomo.active {
            out.append(Info(id: "pomo", progress: pomo.progress, color: pomo.color, value: Fmt.mmss(pomo.remaining),
                            label: pomo.isFocus ? "Focus" : "Break", sub: pomo.running ? "\(pomo.cycle) of 4" : "Paused"))
        }
        if let task = state.activeTask {
            out.append(Info(id: "work", progress: state.workProgress, color: state.workColor,
                            value: Fmt.mmss(state.workRemaining),
                            label: state.lockPrefs.showDetails ? task.title : "Working On",
                            sub: state.taskOverdue ? "Time’s up" : "\(task.min) min"))
        }
        return out
    }

    var body: some View {
        let list = timers
        if !list.isEmpty || !mode.isLive {
            LockCard(size: size, spacing: 10) {
                CardTitle(icon: .timer, color: NT.orange) { Text("Timers") }
                if list.isEmpty {
                    LockNote(text: "No timer running")
                } else {
                    switch span {
                    case .small:
                        ring(list[0], 80, sub: false).frame(maxWidth: .infinity)
                    case .wide:
                        HStack(spacing: 22) { ForEach(list) { ring($0, 78, sub: false) } }.frame(maxWidth: .infinity)
                    case .tall:
                        VStack(spacing: 16) { ForEach(list) { ring($0, 96, sub: true) } }.frame(maxWidth: .infinity)
                    case .large:
                        HStack(spacing: 26) { ForEach(list) { ring($0, list.count == 1 ? 170 : 128, sub: true) } }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .full:
                        HStack(spacing: 30) {
                            ForEach(list) { t in
                                HStack(spacing: 14) {
                                    ringOnly(t, 92)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.label).font(NT.font(15, .semibold)).foregroundStyle(NT.label).lineLimit(1)
                                        Text(t.sub).font(NT.font(12)).foregroundStyle(NT.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func ringOnly(_ t: Info, _ side: CGFloat) -> some View {
        Ring(size: side, stroke: max(5, side * 0.08), progress: t.progress, color: t.color) {
            bigText(t.value, side * 0.22).foregroundStyle(NT.label).padding(.horizontal, side * 0.12)
        }
    }

    private func ring(_ t: Info, _ side: CGFloat, sub: Bool) -> some View {
        VStack(spacing: 6) {
            ringOnly(t, side)
            Text(t.label).font(NT.font(side > 120 ? 15 : 12, .semibold)).foregroundStyle(NT.label).lineLimit(1)
            if sub { Text(t.sub).font(NT.font(11)).foregroundStyle(NT.secondary) }
        }
        .frame(maxWidth: max(side, 110))
    }
}

// MARK: - Today

private struct LockToday: View {
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state

    var body: some View {
        let focus = SysFmt.minutes(state.focusMinutesToday)
        let sessions = state.focusSessionsToday
        let done = state.dayLog.done
        LockCard(size: size, spacing: 10) {
            CardTitle(icon: .check, color: NT.green) { Text("Today") }
            switch span {
            case .small:
                Spacer(minLength: 0)
                bigText(focus, 36).foregroundStyle(NT.label)
                Text("focus · \(sessions) sessions · \(done.count) done")
                    .font(NT.font(11)).foregroundStyle(NT.secondary).lineLimit(2)
            case .wide, .full:
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    stat(focus, "focus", span == .full ? 40 : 28)
                    stat("\(sessions)", "sessions", span == .full ? 40 : 28)
                    stat("\(done.count)", "finished", span == .full ? 40 : 28)
                }
            case .tall:
                VStack(alignment: .leading, spacing: 14) {
                    stat(focus, "focus", 32)
                    stat("\(sessions)", "sessions", 32)
                    stat("\(done.count)", "finished", 32)
                }
            case .large:
                HStack(spacing: 0) {
                    stat(focus, "focus", 32)
                    stat("\(sessions)", "sessions", 32)
                    stat("\(done.count)", "finished", 32)
                }
                Divider().overlay(Color.white.opacity(0.1))
                if done.isEmpty {
                    LockNote(text: "Nothing finished yet")
                } else if state.lockPrefs.showDetails {
                    ForEach(done.suffix(5).reversed()) { d in
                        HStack(spacing: 8) {
                            Icon(name: .check, size: 11, color: NT.green, stroke: 2.2)
                            Text(d.title).font(NT.font(13)).foregroundStyle(NT.label).lineLimit(1)
                        }
                    }
                } else {
                    Text("\(done.count) thing\(done.count == 1 ? "" : "s") finished")
                        .font(NT.font(14, .medium)).foregroundStyle(NT.label)
                }
            }
        }
    }

    private func stat(_ value: String, _ label: String, _ size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            bigText(value, size).foregroundStyle(NT.label)
            Text(label).font(NT.font(11.5)).foregroundStyle(NT.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Battery

private struct LockBattery: View {
    let mode: LockOverlayView.Mode
    let span: WidgetSize
    let size: CGSize
    private let monitor = SystemMonitor.shared

    var body: some View {
        if let b = monitor.battery {
            let color = b.charging || b.onAC ? NT.green : (b.percent <= 20 ? NT.red : NT.label)
            LockCard(size: size, spacing: 10) {
                CardTitle(icon: .battery, color: b.charging ? NT.green : NT.secondary) { Text("Battery") }
                switch span {
                case .small:
                    ring(b, color, 84).frame(maxWidth: .infinity)
                case .tall:
                    Spacer(minLength: 0)
                    ring(b, color, 128).frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                    sub(b)
                case .large:
                    ring(b, color, 200).frame(maxWidth: .infinity, maxHeight: .infinity)
                    sub(b)
                case .wide, .full:
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        bigText("\(b.percent)%", span == .full ? 44 : 34).foregroundStyle(NT.label)
                        if b.charging { bolt(18) }
                    }
                    bar(b, color)
                    sub(b)
                }
            }
        } else if !mode.isLive {
            LockCard(size: size) {
                CardTitle(icon: .battery, color: NT.secondary) { Text("Battery") }
                LockNote(text: "No battery")
            }
        }
    }

    private func ring(_ b: SystemMonitor.Battery, _ color: Color, _ side: CGFloat) -> some View {
        Ring(size: side, stroke: max(6, side * 0.08), progress: Double(b.percent) / 100, color: color) {
            HStack(spacing: 2) {
                bigText("\(b.percent)%", side * 0.24).foregroundStyle(NT.label)
                if b.charging { bolt(side * 0.13) }
            }
            .padding(.horizontal, side * 0.14)
        }
    }

    private func bolt(_ size: CGFloat) -> some View {
        Image(systemName: "bolt.fill").font(.system(size: size, weight: .semibold)).foregroundStyle(NT.yellow)
    }

    private func bar(_ b: SystemMonitor.Battery, _ color: Color) -> some View {
        Capsule().fill(NT.track).frame(height: 7)
            .overlay(alignment: .leading) {
                GeometryReader { g in
                    Capsule().fill(color).frame(width: g.size.width * Double(b.percent) / 100)
                }
            }
    }

    private func sub(_ b: SystemMonitor.Battery) -> some View {
        let text: String = {
            if b.charging { return b.minutesToFull.map { "\(SysFmt.minutes($0)) to full" } ?? "Charging" }
            if b.onAC { return "On power" }
            return b.minutesToEmpty.map { "\(SysFmt.minutes($0)) left" } ?? "On battery"
        }()
        return Text(text).font(NT.font(12)).foregroundStyle(NT.secondary)
    }
}

// MARK: - Brain Dump

private struct LockBrainDump: View {
    let mode: LockOverlayView.Mode
    let span: WidgetSize
    let size: CGSize
    @Environment(NotchState.self) private var state

    var body: some View {
        let items = state.inbox
        let limit: Int = {
            switch span {
            case .small:        return 0
            case .wide:         return 2
            case .full:         return 4
            case .tall, .large: return 7
            }
        }()
        if !items.isEmpty || !mode.isLive {
            LockCard(size: size, spacing: 8) {
                CardTitle(icon: .tray, color: NT.purple) { Text("Brain Dump") } right: {
                    if span != .small {
                        Text("\(items.count)").font(NT.rounded(13)).monospacedDigit().foregroundStyle(NT.label)
                    }
                }
                if items.isEmpty {
                    LockNote(text: "Nothing waiting")
                } else if span == .small || !state.lockPrefs.showDetails {
                    Spacer(minLength: 0)
                    bigText("\(items.count)", span == .small ? 46 : 40).foregroundStyle(NT.label)
                    Text("thought\(items.count == 1 ? "" : "s") waiting").font(NT.font(12)).foregroundStyle(NT.secondary)
                } else if span == .full {
                    HStack(alignment: .top, spacing: 18) {
                        list(Array(items.prefix(2)))
                        list(Array(items.dropFirst(2).prefix(2)))
                    }
                } else {
                    list(Array(items.prefix(limit)))
                    if items.count > limit { LockNote(text: "and \(items.count - limit) more") }
                }
            }
        }
    }

    private func list(_ items: [InboxItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 8) {
                    Circle().fill(NT.purple.opacity(0.8)).frame(width: 5, height: 5)
                    Text(item.text).font(NT.font(13)).foregroundStyle(NT.label).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Full-screen editor

/// A mock lock screen (blurred wallpaper, system clock, password field) with the widgets on top.
/// Works like the notch's widget editing: widgets jiggle, drag to move (a dashed ghost shows where it
/// lands), pull the corner grip to resize (snaps to the nearest size, others make way), same spring.
struct LockEditor: View {
    let size: CGSize
    let wallpaper: NSImage?
    let close: () -> Void
    @Environment(NotchState.self) private var state

    /// A widget being dragged: where it is under the pointer and where it would land.
    private struct Moving {
        var kind: LockWidget
        var offset: CGSize
        var landing: CGPoint?
    }

    /// A widget whose corner is being pulled, with the layout it would give.
    private struct Resizing {
        var kind: LockWidget
        var pull: CGSize
        var span: WidgetSize
        var preview: LockPrefs
    }

    @State private var moving: Moving?
    @State private var resizing: Resizing?
    @State private var hovered: LockWidget?

    private static let space = "lockEditor"
    /// Same settle as the notch grid (WidgetGrid.spring).
    private static let spring = Animation.spring(response: 0.38, dampingFraction: 0.76)

    var body: some View {
        let keep = LockLayout.protected(size)
        let base = LockLayout.frames(state.lockPrefs, screen: size)
        let frames = resizing.map { LockLayout.frames($0.preview, screen: size) } ?? base
        ZStack(alignment: .topLeading) {
            backdrop(keep)

            // Where the dragged widget will land.
            if let moving, let home = base.first(where: { $0.kind == moving.kind }) {
                let valid = moving.landing != nil
                let r = CGRect(origin: moving.landing ?? home.rect.origin.applying(.init(translationX: moving.offset.width, y: moving.offset.height)),
                               size: home.rect.size)
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill((valid ? Color.white : NT.red).opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder((valid ? Color.white : NT.red).opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                    .frame(width: r.width, height: r.height)
                    .offset(x: r.minX, y: r.minY)
                    .animation(Self.spring, value: r)
            }

            ForEach(frames) { f in
                let home = base.first { $0.kind == f.kind } ?? f
                cell(f, home: home)
            }

            toolbar
                .frame(maxWidth: .infinity, alignment: .topTrailing)
                .padding(20)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: Self.space)
        .animation(Self.spring, value: frames)
        .background { Color.clear.frame(width: 1, height: 1).feeds(.nowPlaying, .battery) }
    }

    private func cell(_ f: LockFrame, home: LockFrame) -> some View {
        let lifted = moving?.kind == f.kind
        let isResizing = resizing?.kind == f.kind
        let r = rect(for: f, home: home, lifted: lifted, resizing: isResizing)
        let span = isResizing ? (resizing?.span ?? state.lockPrefs.size(f.kind)) : state.lockPrefs.size(f.kind)
        return LockWidgetView(kind: f.kind, span: span, rect: r.size, mode: .preview)
            .allowsHitTesting(false)
            .overlay {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(Color.white.opacity(lifted || isResizing ? 0.5 : 0.22),
                                  style: StrokeStyle(lineWidth: 1, dash: f.kind == .clock ? [6, 5] : []))
                    .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .overlay(alignment: .topTrailing) {
                if isResizing {
                    Text("\(span.label) · \(span.cols)×\(span.rows)")
                        .font(NT.font(10.5, .semibold))
                        .foregroundStyle(NT.label)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                if hovered == f.kind && moving == nil && resizing == nil {
                    chips(f.kind)
                        .offset(y: f.rect.minY > 60 ? -40 : 8)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if !lifted {
                    LockResizeHandle()
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                            .onChanged { pull(home, $0.translation) }
                            .onEnded { _ in endPull() })
                        .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .scaleEffect(lifted ? 1.04 : 1)
            .shadow(color: .black.opacity(lifted || isResizing ? 0.55 : 0), radius: lifted ? 22 : 12, y: lifted ? 10 : 4)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: lifted)
            .modifier(LockJiggle(active: !lifted && !isResizing, seed: f.kind.rawValue.hashValue))
            .frame(width: r.width, height: r.height)
            .offset(x: r.minX, y: r.minY)
            .zIndex(lifted || isResizing ? 10 : 0)
            // The dragged widget tracks the pointer exactly; everything else springs.
            .transaction { if lifted { $0.animation = nil } }
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.15)) {
                    if inside { hovered = f.kind } else if hovered == f.kind { hovered = nil }
                }
            }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                .onChanged { drag(home, $0.translation, others: frameRects(except: f.kind)) }
                .onEnded { _ in endDrag() })
    }

    private func frameRects(except kind: LockWidget) -> [CGRect] {
        LockLayout.frames(state.lockPrefs, screen: size).filter { $0.kind != kind }.map(\.rect)
    }

    private func rect(for f: LockFrame, home: LockFrame, lifted: Bool, resizing isResizing: Bool) -> CGRect {
        if lifted, let moving {
            return home.rect.offsetBy(dx: moving.offset.width, dy: moving.offset.height)
        }
        var r = f.rect
        if isResizing, let resizing {
            // A little rubber-band give toward the pointer on top of the snapped size (as in the notch).
            r.size.width += (home.rect.width + resizing.pull.width - r.width) * 0.12
            r.size.height += (home.rect.height + resizing.pull.height - r.height) * 0.12
            r.size.width = max(r.size.width, LockLayout.cell * 0.8)
            r.size.height = max(r.size.height, LockLayout.cell * 0.8)
        }
        return r
    }

    // MARK: Move

    private func drag(_ home: LockFrame, _ t: CGSize, others: [CGRect]) {
        let origin = CGPoint(x: home.rect.minX + t.width, y: home.rect.minY + t.height)
        let landing = LockLayout.isValid(CGRect(origin: origin, size: home.rect.size), screen: size, others: others)
            ? origin : LockLayout.nearestFree(home.rect.size, near: origin, screen: size, others: others)
        hovered = nil
        moving = Moving(kind: home.kind, offset: t, landing: landing)
    }

    private func endDrag() {
        guard let mv = moving else { return }
        withAnimation(Self.spring) {
            if let spot = mv.landing {
                var p = LockLayout.pinned(state.lockPrefs, screen: size)
                p.positions[mv.kind.rawValue] = CGPoint(x: spot.x / size.width, y: spot.y / size.height)
                // The dropped widget wins its spot; the others make way around it.
                p.widgets.removeAll { $0 == mv.kind }
                p.widgets.insert(mv.kind, at: 0)
                state.lockPrefs = LockLayout.pinned(p, screen: size)
            }
            moving = nil
        }
    }

    // MARK: Resize

    /// Snaps to the size closest to where the corner is, among those that fit from the widget's top-left
    /// corner (on screen and clear of the protected area). Other widgets move out of the way.
    private func pull(_ home: LockFrame, _ t: CGSize) {
        let unit = LockLayout.cell + LockLayout.gap
        let wantCols = Double((home.rect.width + t.width + LockLayout.gap) / unit)
        let wantRows = Double((home.rect.height + t.height + LockLayout.gap) / unit)
        var best: (span: WidgetSize, d: Double)?
        for span in WidgetSize.allCases {
            let r = CGRect(origin: home.rect.origin, size: LockLayout.pixels(span))
            guard LockLayout.isValid(r, screen: size, others: []) else { continue }
            let d = abs(Double(span.cols) - wantCols) + abs(Double(span.rows) - wantRows)
            if best == nil || d < best!.d - 0.05 { best = (span, d) }
        }
        let span = best?.span ?? state.lockPrefs.size(home.kind)
        hovered = nil
        if resizing?.span == span, resizing?.kind == home.kind {
            resizing?.pull = t
        } else {
            resizing = Resizing(kind: home.kind, pull: t, span: span, preview: layout(resizing: home.kind, to: span))
        }
    }

    private func endPull() {
        guard let rs = resizing else { return }
        withAnimation(Self.spring) {
            state.lockPrefs = LockLayout.pinned(rs.preview, screen: size)
            resizing = nil
        }
    }

    /// The layout with `kind` at `span`, keeping its corner; the others make way.
    private func layout(resizing kind: LockWidget, to span: WidgetSize) -> LockPrefs {
        var p = LockLayout.pinned(state.lockPrefs, screen: size)
        p.setSize(kind, span)
        p.widgets.removeAll { $0 == kind }
        p.widgets.insert(kind, at: 0)
        return p
    }

    /// From the hover chips: same result and spring as pulling the corner.
    private func resize(_ kind: LockWidget, to span: WidgetSize) {
        withAnimation(Self.spring) { state.lockPrefs = LockLayout.pinned(layout(resizing: kind, to: span), screen: size) }
    }

    private func hide(_ kind: LockWidget) {
        withAnimation(Self.spring) {
            state.lockPrefs.widgets.removeAll { $0 == kind }
            hovered = nil
        }
    }

    private func arrange(_ placement: LockPlacement) {
        var p = state.lockPrefs
        p.placement = placement
        p.positions = [:]
        withAnimation(Self.spring) { state.lockPrefs = LockLayout.pinned(p, screen: size) }
    }

    // MARK: Pieces

    /// Size presets (same as the notch widgets) and hide, shown above a hovered widget.
    private func chips(_ kind: LockWidget) -> some View {
        HStack(spacing: 2) {
            ForEach(WidgetSize.allCases, id: \.self) { s in
                let on = state.lockPrefs.size(kind) == s
                Button { resize(kind, to: s) } label: {
                    SizeGlyph(size: s)
                        .foregroundStyle(on ? Color.black : NT.label)
                        .frame(width: 30, height: 26)
                        .background(Capsule().fill(on ? Color.white : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(s.label) (\(s.cols)×\(s.rows))")
            }
            Divider().frame(height: 16).overlay(Color.white.opacity(0.2)).padding(.horizontal, 2)
            Button { hide(kind) } label: {
                Icon(name: .xmark, size: 11, stroke: 2.2).foregroundStyle(NT.label)
                    .frame(width: 26, height: 26).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Hide \(kind.title)")
        }
        .padding(3)
        .background(Capsule().fill(Color.black.opacity(0.7)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .fixedSize()
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Drag to move · pull the corner to resize · hover for sizes")
                .font(NT.font(12, .medium)).foregroundStyle(NT.secondary)
                .padding(.trailing, 4)
            ForEach(LockPlacement.allCases, id: \.self) { placement in
                Btn(small: true, title: placement.label) { arrange(placement) }
            }
            Segmented(options: LockCardStyle.allCases.map { SegOption(value: $0, label: $0.label) },
                      value: Binding(get: { state.lockPrefs.cardStyle },
                                     set: { new in withAnimation(.easeInOut(duration: 0.3)) { state.lockPrefs.cardStyle = new } }))
                .frame(width: 170)
            Btn(variant: .prom, small: true, title: "Done", action: close)
        }
        .padding(.horizontal, 10).frame(height: 40)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
    }

    private func backdrop(_ keep: CGRect) -> some View {
        let clock = LockLayout.clockArea(size)
        return ZStack {
            if let wallpaper {
                Image(nsImage: wallpaper).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height).clipped()
                    .blur(radius: 28)
            } else {
                LinearGradient(colors: [Color(hex: 0x1C2340), Color(hex: 0x0B0D16)], startPoint: .top, endPoint: .bottom)
            }
            Color.black.opacity(0.22)

            // Stand-ins for what macOS draws itself: the notch, the date and the big clock (lower and
            // larger on macOS 26), and the login box.
            UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12)
                .fill(Color.black)
                .frame(width: 200, height: 32)
                .position(x: size.width / 2, y: 16)

            VStack(spacing: -4) {
                Text(state.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.system(size: max(18, size.height * 0.024), weight: .semibold))
                Text(state.now.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                    .font(.system(size: size.height * 0.15, weight: .bold, design: .rounded))
            }
            .foregroundStyle(.white.opacity(0.4))
            .position(x: size.width / 2, y: clock.minY + clock.height * 0.56)

            VStack(spacing: 10) {
                Circle().fill(.white.opacity(0.25)).frame(width: 64, height: 64)
                    .overlay(Image(systemName: "person.fill").font(.system(size: 28)).foregroundStyle(.white.opacity(0.7)))
                Text(NSFullUserName()).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                Capsule().fill(.white.opacity(0.18)).frame(width: 200, height: 30)
                    .overlay(Text("Enter Password").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)))
                Text("Touch ID or Enter Password").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            }
            .position(x: size.width / 2, y: keep.midY - LockLayout.margin / 2)

            LockKeepOutBox(rect: CGRect(x: clock.minX, y: clock.minY + LockLayout.margin,
                                        width: clock.width, height: clock.height - LockLayout.margin),
                           label: "Protected: notch & system clock", labelAtBottom: true)
            LockKeepOutBox(rect: CGRect(x: keep.minX, y: keep.minY, width: keep.width, height: keep.height - LockLayout.margin),
                           label: "Protected: password & Touch ID", labelAtBottom: false)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

/// A dashed box marking an area widgets can't use, in screen points.
private struct LockKeepOutBox: View {
    let rect: CGRect
    var label: String? = nil
    var labelAtBottom = false
    var lineWidth: CGFloat = 1.2

    var body: some View {
        RoundedRectangle(cornerRadius: 20)
            .strokeBorder(style: StrokeStyle(lineWidth: lineWidth, dash: [6 * lineWidth, 6 * lineWidth]))
            .foregroundStyle(.white.opacity(0.3))
            .background(RoundedRectangle(cornerRadius: 20).fill(Color.white.opacity(0.03)))
            .overlay(alignment: labelAtBottom ? .bottom : .top) {
                if let label {
                    Text(label).font(NT.font(11, .medium)).foregroundStyle(.white.opacity(0.45)).padding(8)
                }
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}

/// The curved corner grip at the bottom-right of a widget (same look and feel as the notch grid's).
private struct LockResizeHandle: View {
    @State private var hover = false

    var body: some View {
        LockCornerArc()
            .stroke(Color.white, style: StrokeStyle(lineWidth: hover ? 5 : 4, lineCap: .round))
            .frame(width: 26, height: 26)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .padding(4)
            .contentShape(Rectangle())
            .scaleEffect(hover ? 1.12 : 1, anchor: .bottomTrailing)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hover)
            .onHover { inside in
                hover = inside
                if inside { NSCursor.frameResize(position: .bottomRight, directions: .all).push() } else { NSCursor.pop() }
            }
            .help("Drag to resize")
    }
}

/// A quarter-round corner stroke (bottom-right).
private struct LockCornerArc: Shape {
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) * 0.62
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - r), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return p
    }
}

/// Gentle wobble while editing, like the notch grid and the iOS home screen.
private struct LockJiggle: ViewModifier {
    let active: Bool
    let seed: Int
    @State private var phase = false

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(active ? (phase ? 0.35 : -0.35) : 0))
            .onChange(of: active, initial: true) { _, on in
                guard on else { phase = false; return }
                let delay = Double(abs(seed) % 7) * 0.03
                withAnimation(.easeInOut(duration: 0.16).repeatForever(autoreverses: true).delay(delay)) { phase = true }
            }
    }
}

/// A tiny drawing of a size preset's shape (1×1, 2×1, 1×2, 2×2, 4×1).
private struct SizeGlyph: View {
    let size: WidgetSize
    var body: some View {
        let u: CGFloat = 5
        RoundedRectangle(cornerRadius: 1.5)
            .frame(width: u * CGFloat(size.cols) + CGFloat(size.cols - 1),
                   height: u * CGFloat(size.rows) + CGFloat(size.rows - 1))
    }
}

// MARK: - Settings → Lock Screen

struct LockScreenSection: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        @Bindable var state = state
        let p = state.lockPrefs
        SettingsGroup {
            SectionHeader(title: "Lock Screen",
                          detail: "Widgets over the lock screen while your Mac is locked. Off by default: it uses private macOS window-server calls that a macOS update could break (see the README). It never takes typing, clicks on the password field or Touch ID.")
            HStack(spacing: 12) {
                SwitchRow(title: "Show widgets on the lock screen", isOn: $state.lockPrefs.enabled)
                Spacer(minLength: 0)
                Btn(variant: .prom, small: true, icon: .grid, title: "Edit layout") {
                    LockScreenController.shared.showPreview()
                }
            }
            if let reason = LockScreenSpace.unavailableReason {
                Text("Not available on this Mac: \(reason). Nothing will be shown.")
                    .font(NT.font(11)).foregroundStyle(NT.red)
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(spacing: 2) {
                        ForEach(LockWidget.allCases) { kind in widgetRow(kind, p) }
                    }
                    caption("Sizes match the notch widgets. Open Edit layout to drag widgets anywhere on the lock screen except the system clock and password areas, or start from an arrangement:")
                    HStack(spacing: 6) {
                        ForEach(LockPlacement.allCases, id: \.self) { placement in
                            Btn(small: true, title: placement.label) { arrange(placement) }
                        }
                    }

                    Divider().overlay(Color.white.opacity(0.08))
                    HStack(spacing: 12) {
                        Text("Widget style").font(NT.font(12.5, .medium)).foregroundStyle(NT.label)
                        Segmented(options: LockCardStyle.allCases.map { SegOption(value: $0, label: $0.label) },
                                  value: $state.lockPrefs.cardStyle)
                            .frame(width: 200)
                    }
                    caption("Liquid Glass lets the lock screen show through, like macOS's own widgets. Solid is an opaque dark card that reads the same on any wallpaper. The clock floats without a card in both.")
                    SwitchRow(title: "Show details on lock screen", isOn: $state.lockPrefs.showDetails)
                    caption("Event, reminder, task and Brain Dump titles. Off shows only that something is there, like notification previews.")
                    SwitchRow(title: "Allow media buttons on lock screen", isOn: $state.lockPrefs.mediaButtons)
                    caption("Off: Now Playing is display-only. On: only previous / play-pause / next take clicks, in a small window of their own that never takes typing. Glow and thump follow the Song banner settings above.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    LockThumbnail()
                    caption("Live preview (double-click to edit). The dashed areas are kept free for the system clock and the password field.")
                        .frame(width: LockThumbnail.width, alignment: .leading)
                }
            }
        }
    }

    private func widgetRow(_ kind: LockWidget, _ p: LockPrefs) -> some View {
        let on = p.widgets.contains(kind)
        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { on },
                set: { value in
                    var next = LockLayout.pinned(state.lockPrefs, screen: Self.screen)
                    if value { if !next.widgets.contains(kind) { next.widgets.append(kind) } }
                    else { next.widgets.removeAll { $0 == kind } }
                    state.lockPrefs = LockLayout.pinned(next, screen: Self.screen)
                }))
                .toggleStyle(.switch).labelsHidden().controlSize(.mini)
            Icon(name: kind.icon, size: 13, color: on ? NT.label : NT.tertiary, stroke: 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(kind.title).font(NT.font(12.5, .medium)).foregroundStyle(on ? NT.label : NT.secondary)
                Text(kind.detail).font(NT.font(10.5)).foregroundStyle(NT.tertiary)
            }
            Spacer(minLength: 0)
            if on {
                Segmented(options: WidgetSize.allCases.map {
                              SegOption(value: $0, label: Self.shortLabel($0), help: "\($0.label) (\($0.cols)×\($0.rows))")
                          },
                          value: Binding(get: { state.lockPrefs.size(kind) },
                                         set: { new in
                                             var next = LockLayout.pinned(state.lockPrefs, screen: Self.screen)
                                             next.setSize(kind, new)
                                             withAnimation(.spring(response: 0.38, dampingFraction: 0.76)) {
                                                 state.lockPrefs = LockLayout.pinned(next, screen: Self.screen)
                                             }
                                         }))
                    .frame(width: 190)
            }
        }
        .frame(height: 30)
    }

    private static func shortLabel(_ s: WidgetSize) -> String {
        switch s {
        case .small: return "S"
        case .wide:  return "W"
        case .tall:  return "T"
        case .large: return "L"
        case .full:  return "Full"
        }
    }

    private func arrange(_ placement: LockPlacement) {
        var p = state.lockPrefs
        p.placement = placement
        p.positions = [:]
        state.lockPrefs = LockLayout.pinned(p, screen: Self.screen)
    }

    /// The lock screen's display (where the widgets are shown).
    static var screen: CGSize {
        (NSScreen.screens.first?.frame.size).flatMap { $0.width > 0 ? $0 : nil } ?? CGSize(width: 1440, height: 900)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(NT.font(11)).foregroundStyle(NT.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The overlay at the lock screen display's size, scaled down onto a mock lock screen.
private struct LockThumbnail: View {
    static let width: CGFloat = 300
    @Environment(NotchState.self) private var state

    var body: some View {
        let screen = LockScreenSection.screen
        let scale = Self.width / screen.width
        let keep = LockLayout.protected(screen)
        ZStack(alignment: .topLeading) {
            ZStack {
                if let wallpaper = state.wallpaper {
                    Image(nsImage: wallpaper).resizable().aspectRatio(contentMode: .fill).blur(radius: 18)
                } else {
                    LinearGradient(colors: [Color(hex: 0x1C2340), Color(hex: 0x0B0D16)], startPoint: .top, endPoint: .bottom)
                }
                Color.black.opacity(0.25)
                let clock = LockLayout.clockArea(screen)
                LockKeepOutBox(rect: CGRect(x: clock.minX, y: clock.minY + LockLayout.margin,
                                            width: clock.width, height: clock.height - LockLayout.margin), lineWidth: 2.5)
                LockKeepOutBox(rect: CGRect(x: keep.minX, y: keep.minY, width: keep.width, height: keep.height - LockLayout.margin),
                               lineWidth: 2.5)
                LockOverlayView(size: screen, mode: .thumbnail)
            }
            .frame(width: screen.width, height: screen.height)
            .clipped()
            .scaleEffect(scale, anchor: .topLeading)
        }
        .frame(width: screen.width * scale, height: screen.height * scale, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        .environment(LockScreenController.shared.layout)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { LockScreenController.shared.showPreview() }
        .help("Double-click to edit the layout")
    }
}
