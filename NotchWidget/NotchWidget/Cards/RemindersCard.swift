import SwiftUI

/// "Up Next": the next reminder, two more after it, and a natural-language quick-add field.
/// Repeats are typed too: "Stand up every day 11am", "Gym every monday 7pm", "Pay rent monthly".
struct RemindersCard: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span
    @State private var text = ""
    @State private var saved = false

    private var parsed: ParsedReminder? {
        text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : ReminderParser.parse(text, now: state.now)
    }

    var body: some View {
        let now = state.now
        let upcoming = state.upcomingReminders
        let parsedDue = parsed?.due
        let parsedRepeat = parsed?.repeatRule

        Card {
            CardTitle(icon: .bell, color: NT.blue) {
                Text("Heads Up")
            } right: {
                if saved {
                    HStack(spacing: 3) {
                        Icon(name: .check, size: 11, stroke: 2.4)
                        Text("Saved")
                    }
                    .fontWeight(.medium)
                    .foregroundStyle(NT.green)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
                }
            }

            // Whole queue scrolls, so every upcoming reminder is reachable at any widget size.
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    if let next = upcoming.first, let due = next.due {
                        NextReminder(reminder: next, due: due)
                    } else {
                        Text("Nothing coming up")
                            .font(NT.font(13))
                            .foregroundStyle(NT.tertiary)
                    }
                    if upcoming.count > 1 {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(upcoming.dropFirst()) { r in
                                LaterReminderRow(reminder: r)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: .infinity, alignment: .top)

            ZStack(alignment: .trailing) {
                // Narrow (one-column) Up Next gets a compact chip so the text still has room.
                let narrow = span.cols == 1
                NTextField(id: "reminder", placeholder: "Drink water 5pm", text: $text,
                           trailingInset: parsedDue == nil ? 10 : narrow ? 84 : (parsedRepeat == nil ? 132 : 170), onSubmit: submit)
                if let parsedDue {
                    HStack(spacing: 4) {
                        Icon(name: parsedRepeat == nil ? .calendar : .repeatIcon, size: 11, stroke: 2)
                        if let parsedRepeat, !narrow {
                            Text("\(parsedRepeat.label(parsedDue)) · \(Fmt.time(parsedDue))")
                        } else {
                            Text(narrow ? Fmt.shortDue(parsedDue, now) : Fmt.due(parsedDue, now))
                        }
                    }
                    .font(NT.font(11, .medium))
                    .foregroundStyle(Color(hex: 0x6CB6FF))
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule().fill(NT.blue.opacity(0.22)))
                    .padding(.trailing, 5)
                    .allowsHitTesting(false)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
            }
        }
    }

    private func submit() {
        guard let p = parsed, !p.title.isEmpty else { return }
        state.addReminder(title: p.title, due: p.due, repeatRule: p.repeatRule)
        text = ""
        saved = true
        Task {
            try? await Task.sleep(for: .milliseconds(1600))
            saved = false
        }
    }
}

// MARK: - Rows (hover reveals alarm toggle + delete)

private struct ReminderRowButtons: View {
    @Environment(NotchState.self) private var state
    let reminder: Reminder
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: 2) {
            Button { state.toggleReminderAlarm(reminder.id) } label: {
                Icon(name: reminder.alarm ? .bell : .bellSlash, size: size * 0.5, stroke: 2.2)
            }
            .buttonStyle(MiniButtonStyle(size: size))
            .help(reminder.alarm ? "Turn off alarm" : "Turn on alarm")
            Button { state.deleteReminder(reminder.id) } label: { Icon(name: .xmark, size: size * 0.5, stroke: 2.2) }
                .buttonStyle(MiniButtonStyle(size: size))
                .help("Delete reminder")
        }
    }
}

/// Small bell after the due time: filled when an alarm is set, slashed when it's off.
private struct AlarmBadge: View {
    let on: Bool

    var body: some View {
        Image(systemName: on ? "bell.fill" : "bell.slash")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(on ? NT.secondary : NT.tertiary)
            .help(on ? "Alarm set" : "Alarm off")
    }
}

/// Circular-arrows glyph on recurring reminders; hover for the schedule.
private struct RepeatBadge: View {
    let rule: RepeatRule
    let due: Date

    var body: some View {
        Image(systemName: "repeat")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(NT.secondary)
            .help("Repeats: \(rule.label(due))")
    }
}

private struct NextReminder: View {
    @Environment(NotchState.self) private var state
    let reminder: Reminder
    let due: Date
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Marquee(text: reminder.title)
                .font(NT.font(15, .semibold))
                .tracking(-0.22)
                .foregroundStyle(NT.label)
                .padding(.trailing, hovering ? 50 : 0)   // keep the title clear of the buttons while they show
            HStack(spacing: 5) {
                Text("\(Text(Fmt.countdown(due, state.now)).fontWeight(.medium).foregroundStyle(NT.orange)) · \(Fmt.time(due))")
                    .font(NT.font(12))
                    .foregroundStyle(NT.secondary)
                    .lineLimit(1)
                AlarmBadge(on: reminder.alarm)
                if let rule = reminder.repeatRule { RepeatBadge(rule: rule, due: due) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            ReminderRowButtons(reminder: reminder)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct LaterReminderRow: View {
    @Environment(NotchState.self) private var state
    let reminder: Reminder
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Marquee(text: reminder.title)
                .foregroundStyle(NT.label)
            if let due = reminder.due {
                HStack(spacing: 4) {
                    Text(Fmt.due(due, state.now))
                        .foregroundStyle(NT.tertiary)
                    AlarmBadge(on: reminder.alarm)
                    if let rule = reminder.repeatRule { RepeatBadge(rule: rule, due: due) }
                }
                .opacity(hovering ? 0 : 1)
            }
        }
        .font(NT.font(12))
        .lineLimit(1)
        .frame(height: 18)
        .contentShape(Rectangle())
        .overlay(alignment: .trailing) {
            ReminderRowButtons(reminder: reminder, size: 18)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
