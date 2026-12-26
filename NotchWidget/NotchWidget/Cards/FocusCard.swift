import SwiftUI

/// Pomodoro: 4 focus cycles with short breaks and a long break after the fourth (lengths set in the
/// title's menu or in Settings), plus today's focus total.
/// Large: ring beside the controls. Wide (one row): a smaller ring, no alert picker unless there's
/// room. Tall (one column): everything stacked.
struct FocusCard: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span

    var body: some View {
        Card {
            let s = state.pomoSettings
            CardTitle(icon: .timer, color: NT.orange) {
                Text("Pomodoro")
            } right: {
                PomoMenu()
            }
            .help("\(s.focus) min focus + \(s.short) min break per cycle; a \(s.long) min long break after cycle 4")

            if span.cols == 1 {
                VStack(spacing: 10) {
                    ring(size: 104, stroke: 7, font: 23)
                    cycle(centered: true)
                    buttons
                    if span.rows > 1 { alertPicker }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if span.rows == 1 {
                HStack(spacing: 14) {
                    ring(size: 88, stroke: 6, font: 19)
                    VStack(alignment: .leading, spacing: 10) {
                        cycle(centered: false)
                        buttons
                    }
                    .frame(maxWidth: .infinity)
                    if span.cols > 2 { alertPicker.frame(maxWidth: 170) }
                }
                .frame(maxHeight: .infinity)
            } else {
                HStack(spacing: 14) {
                    ring(size: 112, stroke: 7, font: 25)
                    VStack(alignment: .leading, spacing: 10) {
                        cycle(centered: false)
                        buttons
                        alertPicker
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func ring(size: CGFloat, stroke: CGFloat, font: CGFloat) -> some View {
        let pomo = state.pomo
        return Ring(size: size, stroke: stroke, progress: pomo.progress, color: pomo.color) {
            VStack(spacing: 1) {
                Text(Fmt.mmss(pomo.remaining))
                    .font(NT.rounded(font))
                    .monospacedDigit()
                    .tracking(-0.5)
                    .foregroundStyle(NT.label)
                Text(pomo.isFocus ? "Focus" : pomo.phase == .long ? "Long Break" : "Break")
                    .font(NT.font(11, .medium))
                    .foregroundStyle(pomo.isFocus ? NT.secondary : NT.green)
            }
        }
    }

    private func cycle(centered: Bool) -> some View {
        let pomo = state.pomo
        return VStack(alignment: centered ? .center : .leading, spacing: 5) {
            HStack(spacing: 5) {
                ForEach(0..<4, id: \.self) { i in
                    let done = i < pomo.done
                    let current = i == pomo.cycle - 1 && !done
                    Circle()
                        .fill(done ? NT.orange : .clear)
                        .overlay(Circle().strokeBorder(done || current ? NT.orange : NT.track, lineWidth: 1.5))
                        .frame(width: 9, height: 9)
                }
            }
            Text("Cycle \(pomo.cycle) of 4 · \(pomo.total / 60) min \(pomo.isFocus ? "focus" : "break")")
                .font(NT.font(11))
                .foregroundStyle(NT.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(todayText)
                .font(NT.font(11))
                .foregroundStyle(NT.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    /// "Today: 1h 20m focused · 3 sessions"
    private var todayText: String {
        let m = state.focusMinutesToday
        let time = m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
        let n = state.focusSessionsToday
        return "Today: \(time) focused · \(n) session\(n == 1 ? "" : "s")"
    }

    private var buttons: some View {
        let pomo = state.pomo
        return HStack(spacing: 6) {
            if pomo.running {
                Btn(variant: .glass, icon: .pause, title: "Pause", stretch: true) { state.pause() }
            } else {
                Btn(variant: .prom, icon: .play, title: pomo.idle ? "Start" : "Resume", stretch: true) { state.start() }
            }
            Btn(variant: .glass, icon: .reset) { state.reset() }
                .disabled(pomo.idle)
                .help("Reset")
        }
    }

    private var alertPicker: some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 4) {
            Text("Break alert")
                .font(NT.font(10.5))
                .foregroundStyle(NT.tertiary)
            Segmented(options: [
                SegOption(value: AlertType.sound, label: "Sound", icon: .speaker),
                SegOption(value: AlertType.haptic, label: "Watch", icon: .watch, help: "Haptic on Apple Watch"),
            ], value: $state.alertType)
        }
    }
}

/// Quick lengths and the Do Not Disturb switch; custom lengths are in Settings.
private struct PomoMenu: View {
    @Environment(NotchState.self) private var state

    private let presets: [(String, Int, Int, Int)] = [
        ("25 / 5 min (classic)", 25, 5, 15),
        ("50 / 10 min", 50, 10, 20),
        ("15 / 3 min", 15, 3, 10),
        ("90 / 15 min (deep work)", 90, 15, 30),
    ]

    var body: some View {
        let s = state.pomoSettings
        Menu {
            Section("Focus / break") {
                ForEach(presets, id: \.0) { title, focus, short, long in
                    Button {
                        state.pomoSettings.focus = focus
                        state.pomoSettings.short = short
                        state.pomoSettings.long = long
                    } label: {
                        if s.focus == focus && s.short == short && s.long == long {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
            Divider()
            Button {
                state.pomoSettings.dnd.toggle()
            } label: {
                if s.dnd { Label("Do Not Disturb while focusing", systemImage: "checkmark") }
                else { Text("Do Not Disturb while focusing") }
            }
            Button("Custom lengths…") { state.showSettings = true }
        } label: {
            HStack(spacing: 3) {
                if s.dnd { Image(systemName: "moon.fill").font(.system(size: 9)) }
                Text("\(s.focus)/\(s.short)")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .font(NT.font(11, .medium))
            .foregroundStyle(NT.tertiary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(state.pomo.running)
        .help(state.pomo.running ? "Pause to change lengths" : "Lengths and Do Not Disturb")
    }
}
