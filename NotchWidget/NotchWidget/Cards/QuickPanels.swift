import SwiftUI
import QuartzCore

// MARK: - Live notch: the collapsed notch grows "wings" for a moment
//
// Layout hugs the hardware notch: a cover / icon in the left wing, a beat meter or value in the right
// wing, and a slim strip under the notch for the text. The colour comes from the cover.

/// Fallback pulse when the music can't be heard (Screen & System Audio Recording is off): a steady
/// pop tempo. With the permission, AudioPulse supplies the song's real beats and loudness instead.
enum Beat {
    static let bpm = 116.0

    /// 1 on the beat, decaying quickly to 0 before the next one.
    static func thump(_ t: Double, offset: Double = 0) -> Double {
        let period = 60 / bpm
        let x = (t - offset).truncatingRemainder(dividingBy: period) / period
        return exp(-max(0, x) * 6.5)
    }
}

struct ActivityView: View {
    @Environment(NotchState.self) private var state
    let activity: LiveActivity
    private let monitor = SystemMonitor.shared

    var body: some View {
        let wing = NotchState.activityWing
        let art = min(wing - 14, state.hwHeight + 14)
        let tint = activityTint(activity, monitor)

        let prefs = state.prefs
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isMusic)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let pulse = MusicPulse.now(isMusic, t: t, prefs: prefs)

            ZStack(alignment: .top) {
                // Soft wash of the accent rising from the bottom edge, brighter in loud parts.
                if prefs.bannerGlow {
                    LinearGradient(colors: [tint.opacity(0.0), tint.opacity(0.10 + 0.10 * pulse.energy + 0.10 * pulse.kick)],
                                   startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }

                HStack(spacing: 0) {
                    leading(size: art, tint: tint, thump: pulse.kick)
                        .frame(width: wing, height: art + 14)
                    Spacer(minLength: 0)
                    trailing(tint: tint, pulse: pulse, t: t)
                        .frame(width: wing, height: art + 14)
                }
                .padding(.top, 2)

                text
                    .frame(width: state.hwWidth + 8, height: NotchState.activityStrip)
                    .padding(.top, state.hwHeight)
            }
        }
    }

    private var isMusic: Bool {
        if case .music = activity { return true }
        return false
    }

    // MARK: Wings

    @ViewBuilder
    private func leading(size: CGFloat, tint: Color, thump: Double) -> some View {
        switch activity {
        case .music(let title, _, let bundleID):
            // Show the cover once the player reports this song (avoids flashing the previous one).
            AlbumArt(image: monitor.nowPlaying?.title == title ? monitor.artwork : nil, bundleID: bundleID, size: size)
                .shadow(color: tint.opacity(state.prefs.bannerGlow ? 0.35 + 0.45 * thump : 0.25), radius: 6 + 10 * thump)
                .scaleEffect(1 + 0.07 * thump)
        case .charging:
            badge("bolt.fill", tint: tint, size: size)
        case .audioDevice(_, let headphones):
            badge(headphones ? "airpodspro" : "hifispeaker.fill", tint: tint, size: size)
        }
    }

    private func badge(_ symbol: String, tint: Color, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size * 0.82, height: size * 0.82)
            .background(Circle().fill(tint.opacity(0.18)))
            .overlay(Circle().strokeBorder(tint.opacity(0.35), lineWidth: 0.5))
    }

    @ViewBuilder
    private func trailing(tint: Color, pulse: MusicPulse, t: Double) -> some View {
        switch activity {
        case .music:
            BeatBars(tint: tint, pulse: pulse, t: t)
        case .charging(let percent):
            Text("\(percent)%")
                .font(NT.rounded(15))
                .monospacedDigit()
                .foregroundStyle(tint)
        case .audioDevice:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 17))
                .foregroundStyle(tint)
        }
    }

    // MARK: Strip under the notch

    private var text: some View {
        VStack(spacing: 1) {
            ViewThatFits(in: .horizontal) {
                Text(title).fixedSize()
                Marquee(text: title)
            }
            .font(NT.font(12.5, .semibold))
            .tracking(-0.2)
            .foregroundStyle(NT.label)
            Text(subtitle)
                .font(NT.font(10.5))
                .foregroundStyle(NT.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 4)
    }

    private var title: String {
        switch activity {
        case .music(let title, _, _):   return title
        case .charging(let percent):    return percent >= 100 ? "Fully charged" : "Charging"
        case .audioDevice(let name, _): return name
        }
    }

    private var subtitle: String {
        switch activity {
        case .music(_, let artist, let bundleID):
            return artist.isEmpty ? (bundleID == "com.spotify.client" ? "Spotify" : "Music") : artist
        case .charging:
            return "Connected to power"
        case .audioDevice:
            return "Connected"
        }
    }
}

/// The accent colour: the cover's tint for music, green for power, blue for audio devices.
@MainActor
private func activityTint(_ activity: LiveActivity, _ monitor: SystemMonitor) -> Color {
    switch activity {
    case .music:       return monitor.artworkTint ?? NT.pink
    case .charging:    return NT.green
    case .audioDevice: return NT.blue
    }
}

/// What the banner reacts to this frame: the beat's kick (0…1), overall loudness, and four bands.
struct MusicPulse {
    var kick: Double
    var energy: Double
    var bands: [Double]?

    /// Real beats and loudness while audio is being heard; otherwise the steady fallback pulse.
    /// With the thump turned off, everything holds still.
    static func now(_ music: Bool, t: Double, prefs: NotchPrefs) -> MusicPulse {
        guard music, prefs.bannerThump else { return MusicPulse(kick: 0, energy: 0.4, bands: nil) }
        let s = AudioPulse.shared.snapshot
        guard s.active else { return MusicPulse(kick: Beat.thump(t), energy: 0.5, bands: nil) }
        return MusicPulse(kick: s.kick(at: CACurrentMediaTime()), energy: s.level, bands: s.bands)
    }
}

/// Four rounded bars bouncing in their own wave while a song plays (independent of the thump).
private struct BeatBars: View {
    let tint: Color
    let pulse: MusicPulse
    let t: Double

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<4, id: \.self) { i in
                let level = 0.2 + 0.8 * abs(sin(t * (3.1 + Double(i) * 0.9) + Double(i)))
                Capsule()
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 3.5, height: 6 + 16 * level)
            }
        }
        .frame(height: 24)
    }
}

/// Glow behind the banner in the accent colour; breathes with the beat while music plays.
struct ActivityGlow: View {
    @Environment(NotchState.self) private var state
    let activity: LiveActivity
    let radius: CGFloat
    private let monitor = SystemMonitor.shared

    var body: some View {
        let tint = activityTint(activity, monitor)
        let music: Bool = { if case .music = activity { return true } else { return false } }()
        TimelineView(.animation(paused: !music)) { ctx in
            let pulse = MusicPulse.now(music, t: ctx.date.timeIntervalSinceReferenceDate, prefs: state.prefs)
            let glow = music ? 0.18 + 0.22 * pulse.energy + 0.35 * pulse.kick : 0.45
            NotchShape(radius: radius)
                .fill(tint)
                .padding(.horizontal, 6)
                .opacity(glow)
                .blur(radius: 12 + 12 * pulse.kick)
                .scaleEffect(1 + 0.04 * pulse.kick, anchor: .top)
                .offset(y: 3)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Quick Capture (global shortcut)

/// One field: Return saves to Brain Dump, or to Heads Up when the text has a time
/// ("Call mom 6pm"). Tab or the chip switches where it goes; Esc closes.
struct QuickCaptureView: View {
    @Environment(NotchState.self) private var state
    @State private var text = ""
    /// nil = decide from the text.
    @State private var forced: Target?
    @State private var saved: Target?

    enum Target { case brainDump, headsUp }

    private var parsed: ParsedReminder { ReminderParser.parse(text, now: state.now) }
    private var target: Target { forced ?? (parsed.due != nil ? .headsUp : .brainDump) }

    var body: some View {
        HStack(spacing: 10) {
            Icon(name: target == .headsUp ? .bell : .tray, size: 14,
                 color: target == .headsUp ? NT.blue : NT.teal, stroke: 2)
            ZStack(alignment: .trailing) {
                NTextField(id: "quick-capture", placeholder: "Capture a thought, or “Call mom 6pm”…",
                           text: $text, trailingInset: 190, autoFocus: true, onSubmit: submit)
                    .onKeyPress(.escape) {
                        state.closeQuickCapture()
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        forced = target == .headsUp ? .brainDump : .headsUp
                        return .handled
                    }
                chip.padding(.trailing, 5)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxHeight: .infinity)
    }

    private var chip: some View {
        Button { forced = target == .headsUp ? .brainDump : .headsUp } label: {
            HStack(spacing: 4) {
                if let saved {
                    Icon(name: .check, size: 10, stroke: 2.4)
                    Text(saved == .headsUp ? "Added to Heads Up" : "Added to Brain Dump")
                } else if target == .headsUp {
                    Text("Heads Up")
                    if let due = parsed.due { Text("· \(Fmt.shortDue(due, state.now))").opacity(0.8) }
                } else {
                    Text("Brain Dump")
                }
                if saved == nil { Text("⇥").opacity(0.5) }
            }
            .font(NT.font(11, .medium))
            .foregroundStyle(saved != nil ? NT.green : target == .headsUp ? Color(hex: 0x6CB6FF) : NT.teal)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill((saved != nil ? NT.green : target == .headsUp ? NT.blue : NT.teal).opacity(0.2)))
        }
        .buttonStyle(.plain)
        .help("Where this goes (Tab to switch)")
    }

    private func submit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, saved == nil else { return }
        let where_ = target
        if where_ == .headsUp {
            let p = parsed
            let due = p.due ?? {
                let cal = Calendar.current
                let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()) ?? Date()
                return cal.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
            }()
            state.addReminder(title: p.title.isEmpty ? t : p.title, due: due, repeatRule: p.repeatRule)
        } else {
            state.addInbox(t)
        }
        saved = where_
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            state.closeQuickCapture()
        }
    }
}

// MARK: - End-of-day review

struct ReviewView: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        let log = state.dayLog
        let tasks = log.done.filter { $0.kind == .task }
        let open = state.inbox.count + state.missedReminders.count

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Your day")
                        .font(NT.font(17, .semibold))
                        .foregroundStyle(NT.label)
                    Text(state.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                        .font(NT.font(11.5))
                        .foregroundStyle(NT.secondary)
                }
                Spacer()
                Text("Esc to close for now")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
                if open > 0 {
                    Btn(variant: .glass, small: true, title: "Move all to tomorrow") { moveAll() }
                }
                Btn(variant: .prom, small: true, title: "Done for today") { state.closeReview(done: true) }
            }

            HStack(spacing: 10) {
                StatTile(value: "\(log.done.count)", label: "finished", color: NT.green, icon: "checkmark.circle.fill")
                StatTile(value: focusText, label: "\(state.focusSessionsToday) focus session\(state.focusSessionsToday == 1 ? "" : "s")",
                         color: NT.orange, icon: "timer")
                StatTile(value: tasksText(tasks), label: "tasks: actual vs planned", color: NT.teal, icon: "hourglass")
                StatTile(value: "\(open)", label: "still open", color: open > 0 ? NT.yellow : NT.secondary, icon: "tray")
            }

            HStack(alignment: .top, spacing: 12) {
                ReviewColumn(title: "Finished") {
                    if log.done.isEmpty {
                        EmptyNote("Nothing logged yet. Things you tick off in Heads Up, Brain Dump and Working On show up here.")
                    }
                    ForEach(log.done.reversed()) { e in DoneRow(entry: e) }
                }
                ReviewColumn(title: "Still open") {
                    if open == 0 { EmptyNote("All clear. Nice.") }
                    ForEach(state.missedReminders) { r in
                        OpenRow(title: r.title, detail: r.due.map { "Missed · \(Fmt.time($0))" } ?? "Missed",
                                icon: "bell", color: NT.blue,
                                onTomorrow: { state.moveReminderToTomorrow(r.id) },
                                onDone: { state.completeReminder(r.id) })
                    }
                    ForEach(state.inbox) { item in
                        OpenRow(title: item.text,
                                detail: item.due.map { "\(ReminderSync.shared.brainDumpListTitle) · due \(Fmt.day($0, state.now))" }
                                    ?? ReminderSync.shared.brainDumpListTitle,
                                icon: "tray", color: NT.teal,
                                onTomorrow: { state.moveThoughtToTomorrow(item) },
                                onDone: { state.completeInbox(item.id) })
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var focusText: String {
        let m = state.focusMinutesToday
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    private func tasksText(_ tasks: [DoneEntry]) -> String {
        let planned = tasks.compactMap(\.planned).reduce(0, +)
        let actual = tasks.compactMap(\.actual).reduce(0, +)
        return tasks.isEmpty ? "—" : "\(actual) / \(planned)m"
    }

    /// Pushes everything still open to tomorrow. Brain Dump items just get tomorrow's date in their own
    /// list (no time, no alarm); ones already dated later are left alone.
    private func moveAll() {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        for r in state.missedReminders { state.moveReminderToTomorrow(r.id) }
        for item in state.inbox where (item.due ?? .distantPast) < tomorrow { state.moveThoughtToTomorrow(item) }
    }
}

private struct StatTile: View {
    let value: String
    let label: String
    let color: Color
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
            Text(value)
                .font(NT.rounded(20))
                .monospacedDigit()
                .foregroundStyle(NT.label)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(NT.font(10.5))
                .foregroundStyle(NT.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}

private struct ReviewColumn<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(NT.font(12, .semibold))
                .foregroundStyle(NT.secondary)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) { content }
            }
            .scrollIndicators(.automatic)
            .padding(.horizontal, -6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}

private struct EmptyNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(NT.font(12))
            .foregroundStyle(NT.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
    }
}

private struct DoneRow: View {
    let entry: DoneEntry

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 16)
            Text(entry.title)
                .font(NT.font(12))
                .foregroundStyle(NT.label)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(detail)
                .font(NT.font(11))
                .monospacedDigit()
                .foregroundStyle(overran ? NT.yellow : NT.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
    }

    private var icon: String {
        switch entry.kind {
        case .reminder: return "bell.fill"
        case .thought:  return "tray.fill"
        case .task:     return "hourglass"
        }
    }

    private var color: Color {
        switch entry.kind {
        case .reminder: return NT.blue
        case .thought:  return NT.teal
        case .task:     return NT.green
        }
    }

    private var overran: Bool {
        guard let p = entry.planned, let a = entry.actual else { return false }
        return a > p
    }

    private var detail: String {
        if let p = entry.planned, let a = entry.actual { return "\(a) of \(p) min" }
        return Fmt.time(entry.t)
    }
}

private struct OpenRow: View {
    let title: String
    let detail: String
    let icon: String
    let color: Color
    let onTomorrow: () -> Void
    let onDone: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(NT.font(12)).foregroundStyle(NT.label).lineLimit(1)
                Text(detail).font(NT.font(10.5)).foregroundStyle(NT.tertiary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("Tomorrow", action: onTomorrow)
                .buttonStyle(NButtonStyle(variant: .glass, small: true))
                .help("Move to tomorrow")
            Button(action: onDone) { Icon(name: .check, size: 11, stroke: 2.4) }
                .buttonStyle(MiniButtonStyle(size: 24))
                .help("Done")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.05 : 0)))
        .onHover { hovering = $0 }
    }
}

// MARK: - Review pending indicator (left of the notch after closing the review with Esc)

/// A small icon just left of the notch. On hover its label grows out of the icon toward the left;
/// the label is always laid out (only scaled and faded), so nothing around it shifts.
struct ReviewPendingBadge: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        let hover = state.reviewBadgeHover
        HStack(spacing: 6) {
            Text("Review for today pending")
                .font(NT.font(11.5, .medium))
                .foregroundStyle(NT.label)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(Color(red: 28 / 255, green: 28 / 255, blue: 32 / 255).opacity(0.96)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                .fixedSize()
                .scaleEffect(hover ? 1 : 0.3, anchor: .trailing)
                .opacity(hover ? 1 : 0)
                .blur(radius: hover ? 0 : 3)
                .allowsHitTesting(false)

            Button { state.openReview() } label: {
                Image(systemName: "checklist")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(NT.yellow))
                    .shadow(color: NT.yellow.opacity(hover ? 0.7 : 0.4), radius: hover ? 6 : 3)
                    .scaleEffect(hover ? 1.08 : 1)
            }
            .buttonStyle(.plain)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: hover)
    }
}
