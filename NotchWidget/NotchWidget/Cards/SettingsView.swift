import SwiftUI

/// Settings panel (gear button or right-click): choose what the resting notch shows.
struct SettingsView: View {
    @Environment(NotchState.self) private var state

    private let options: [(RestingVariant, String, String)] = [
        (.short, "Short bar", "Next reminder and focus minutes beside the notch."),
        (.progress, "Progress outline", "Just the notch. The running timer traces its edge."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { state.showSettings = false } label: { Icon(name: .chevronLeft, size: 12, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle())
                    .help("Back")
                Text("Settings")
                    .font(NT.font(13, .semibold))
                    .foregroundStyle(NT.label)
            }

            ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Resting notch")
                        .font(NT.font(13, .semibold))
                        .foregroundStyle(NT.label)
                    Text("What the notch shows when you’re not hovering over it.")
                        .font(NT.font(11))
                        .foregroundStyle(NT.secondary)
                }
                HStack(alignment: .top, spacing: 10) {
                    ForEach(options, id: \.0) { value, title, detail in
                        VariantOption(kind: value, title: title, detail: detail,
                                      isOn: state.variant == value) { state.variant = value }
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))

            ReminderSyncSection()
            LiveNotchSection()
            QuickCaptureSection()
            ReviewSection()
            LockScreenSection()
            PomodoroSection()
            SpotifySection()
            }
            }
            .scrollIndicators(.automatic)
        }
    }
}

/// Rounded group used by each Settings section.
struct SettingsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}

struct SectionHeader: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(NT.font(13, .semibold))
                .foregroundStyle(NT.label)
            Text(detail)
                .font(NT.font(11))
                .foregroundStyle(NT.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Live notch

private struct LiveNotchSection: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        @Bindable var state = state
        SettingsGroup {
            SectionHeader(title: "Live notch",
                          detail: "The resting notch drops down for a few seconds when something happens.")
            HStack(spacing: 18) {
                SwitchRow(title: "Song changes", isOn: $state.prefs.liveMusic)
                SwitchRow(title: "Charger plugged in", isOn: $state.prefs.liveCharging)
                SwitchRow(title: "Headphones connect", isOn: $state.prefs.liveAudio)
            }
            SwitchRow(title: "Show the playing song in the short bar", isOn: $state.prefs.barMusic)
            Divider().overlay(Color.white.opacity(0.08))
            SongBannerOptions()
        }
    }
}

/// Song banner: when it shows, glow, thump, and whether the thump follows the real beat.
private struct SongBannerOptions: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Song banner").font(NT.font(12.5, .medium)).foregroundStyle(NT.label)
                Segmented(options: [
                    SegOption(value: BannerMode.onChange, label: "When the song changes"),
                    SegOption(value: BannerMode.always, label: "Always while playing"),
                ], value: $state.prefs.bannerMode)
                .frame(width: 330)
            }
            HStack(spacing: 18) {
                SwitchRow(title: "Glow", isOn: $state.prefs.bannerGlow)
                SwitchRow(title: "Thump", isOn: $state.prefs.bannerThump)
                SwitchRow(title: "Follow the music’s beat", isOn: $state.prefs.liveBeat)
                    .disabled(!state.prefs.bannerThump)
                    .opacity(state.prefs.bannerThump ? 1 : 0.45)
                Spacer(minLength: 0)
                if state.prefs.bannerThump && state.prefs.liveBeat && !CGPreflightScreenCaptureAccess() {
                    Btn(variant: .prom, small: true, title: "Allow") {
                        if !CGRequestScreenCaptureAccess(),
                           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            Text(state.prefs.bannerMode == .always
                 ? "The banner stays at the top while music plays; hover it to open the panel. Following the beat listens to the audio the whole time it shows (a little more battery)."
                 : "Following the beat listens to what’s playing only while the banner shows. It’s analysed in memory, never recorded or saved, and uses the Screen & System Audio Recording permission (same as Screen Snip).")
                .font(NT.font(11))
                .foregroundStyle(NT.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().controlSize(.mini)
            Text(title).font(NT.font(12)).foregroundStyle(NT.label)
        }
    }
}

// MARK: - Quick Capture

private struct QuickCaptureSection: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        SettingsGroup {
            HStack(alignment: .top, spacing: 12) {
                SectionHeader(title: "Quick Capture",
                              detail: "Press the shortcut in any app, type, and hit Return. Text with a time (“Call mom 6pm”) goes to Heads Up, everything else to Brain Dump. Tab switches, Esc closes.")
                Spacer(minLength: 0)
                Menu {
                    ForEach(HotKeyChoice.allCases, id: \.self) { choice in
                        Button(choice.label) { state.prefs.hotKey = choice }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(state.prefs.hotKey.label).font(NT.font(12.5, .semibold))
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(NT.label)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if state.hotKeyFailed {
                Text("Another app is using \(state.prefs.hotKey.label). Pick a different shortcut.")
                    .font(NT.font(11)).foregroundStyle(NT.orange)
            }
        }
    }
}

// MARK: - End-of-day review

private struct ReviewSection: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        @Bindable var state = state
        SettingsGroup {
            HStack(alignment: .top, spacing: 12) {
                SectionHeader(title: "End-of-day review",
                              detail: "Once a day the notch shows what you finished, your focus time, and what’s still open, so you can push it to tomorrow. Also in the menu bar: Review My Day.")
                Spacer(minLength: 0)
                Btn(variant: .glass, small: true, title: "Review Now") {
                    state.showSettings = false
                    state.openReview()
                }
            }
            HStack(spacing: 10) {
                SwitchRow(title: "Show at", isOn: $state.prefs.reviewEnabled)
                Button { shift(-30) } label: { Icon(name: .minus, size: 10, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 22))
                Text(timeText)
                    .font(NT.font(13, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(NT.label)
                    .frame(minWidth: 70)
                Button { shift(30) } label: { Icon(name: .plus, size: 10, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 22))
            }
            .disabled(!state.prefs.reviewEnabled)
        }
    }

    private var timeText: String { Fmt.time(state.prefs.reviewTime(on: Date())) }

    private func shift(_ minutes: Int) {
        let total = ((state.prefs.reviewHour * 60 + state.prefs.reviewMinute + minutes) % 1440 + 1440) % 1440
        state.prefs.reviewHour = total / 60
        state.prefs.reviewMinute = total % 60
    }
}

// MARK: - Pomodoro

private struct PomodoroSection: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        @Bindable var state = state
        SettingsGroup {
            SectionHeader(title: "Pomodoro",
                          detail: "Lengths apply from the next session (or right away if the timer hasn’t started).")
            HStack(spacing: 10) {
                MinuteStepper(title: "Focus", value: $state.pomoSettings.focus, range: 5...180, step: 5)
                MinuteStepper(title: "Short break", value: $state.pomoSettings.short, range: 1...60, step: 1)
                MinuteStepper(title: "Long break", value: $state.pomoSettings.long, range: 5...90, step: 5)
            }
            Divider().overlay(Color.white.opacity(0.08))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Do Not Disturb while focusing")
                        .font(NT.font(12.5, .medium))
                        .foregroundStyle(NT.label)
                    Text("macOS doesn’t let apps switch Focus directly, so Notcheee runs two shortcuts you make once in the Shortcuts app, each with a single “Set Focus” action: “\(FocusModeShortcuts.onName)” (Do Not Disturb: On) and “\(FocusModeShortcuts.offName)” (Turn Off).")
                        .font(NT.font(11))
                        .foregroundStyle(NT.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let problem = state.focusModeProblem, state.pomoSettings.dnd {
                        Text(problem).font(NT.font(11)).foregroundStyle(NT.orange)
                    }
                    Button("Open Shortcuts") {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                            NSWorkspace.shared.openApplication(at: url, configuration: .init())
                        }
                    }
                    .buttonStyle(.plain)
                    .font(NT.font(11, .medium))
                    .foregroundStyle(NT.blue)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("", isOn: $state.pomoSettings.dnd)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
        .disabled(state.pomo.running)
    }
}

private struct MinuteStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(NT.font(11)).foregroundStyle(NT.tertiary)
            HStack(spacing: 6) {
                Button { value = max(range.lowerBound, value - step) } label: { Icon(name: .minus, size: 10, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 22))
                    .disabled(value <= range.lowerBound)
                Text("\(value) min")
                    .font(NT.font(13, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(NT.label)
                    .frame(minWidth: 52)
                Button { value = min(range.upperBound, value + step) } label: { Icon(name: .plus, size: 10, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 22))
                    .disabled(value >= range.upperBound)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Spotify

private struct SpotifySection: View {
    private let spotify = SpotifyService.shared

    var body: some View {
        SettingsGroup {
            HStack(alignment: .center, spacing: 12) {
                SectionHeader(title: "Spotify",
                              detail: spotify.connected
                                ? "Up next and your playlists are in the Now Playing list button. Click any song to play it."
                                : "Sign in to see what’s up next, browse your playlists and pick songs. Album art and play / pause / skip work without signing in.")
                Spacer(minLength: 0)
                if spotify.connected {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 4) {
                            Circle().fill(NT.green).frame(width: 6, height: 6)
                            Text(spotify.userName.map { "Signed in as \($0)" } ?? "Signed in")
                                .font(NT.font(11, .medium)).foregroundStyle(NT.green)
                        }
                        Btn(variant: .glass, small: true, title: "Sign Out") { spotify.disconnect() }
                    }
                    .fixedSize()
                } else if spotify.isAvailable {
                    SpotifySignInButton()
                }
            }
            if let problem = spotify.problem {
                Text(problem).font(NT.font(11)).foregroundStyle(NT.orange)
            }
        }
    }
}

private struct VariantOption: View {
    let kind: RestingVariant
    let title: String
    let detail: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                NotchPreview(kind: kind)
                HStack(alignment: .top, spacing: 8) {
                    Circle()
                        .fill(isOn ? Color.white : .clear)
                        .overlay(Circle().strokeBorder(isOn ? NT.blue : Color.white.opacity(0.3), lineWidth: isOn ? 4.5 : 1))
                        .frame(width: 14, height: 14)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(NT.font(13, .medium))
                            .foregroundStyle(NT.label)
                        Text(detail)
                            .font(NT.font(11))
                            .foregroundStyle(NT.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(background))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(isOn ? NT.blue : Color.white.opacity(0.1), lineWidth: isOn ? 2 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: isOn)
    }

    private var background: Color {
        if isOn { return NT.blue.opacity(0.08) }
        return Color.white.opacity(hovering ? 0.07 : 0.04)
    }
}

/// Miniature of each resting variant.
private struct NotchPreview: View {
    let kind: RestingVariant
    private let nw: CGFloat = 72, nh: CGFloat = 18

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.28))
            if kind == .short { shortBar } else { outline }
        }
        .frame(height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private var shortBar: some View {
        ZStack {
            NotchShape(radius: 9).fill(Color(red: 58 / 255, green: 58 / 255, blue: 64 / 255).opacity(0.95))
            HStack(spacing: 0) {
                HStack(spacing: 3) {
                    Icon(name: .bell, size: 8, color: NT.orange, stroke: 2.4)
                    Text("40m").foregroundStyle(NT.label)
                }
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    Text("18m").foregroundStyle(NT.orange)
                    Ring(size: 8, stroke: 1.8, progress: 0.3, color: NT.orange)
                }
            }
            .font(NT.rounded(8.5))
            .padding(.horizontal, 7)
            NotchShape(radius: 7).fill(Color.black).frame(width: nw)
        }
        .frame(width: nw + 76, height: nh)
    }

    private var outline: some View {
        let path = Self.outlinePath(nw: nw, nh: nh)
        return ZStack(alignment: .topLeading) {
            NotchShape(radius: 7).fill(Color.black)
                .frame(width: nw, height: nh)
                .offset(x: 4)
            path.stroke(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            path.trim(from: 0, to: 0.62).stroke(NT.orange, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .frame(width: nw + 8, height: nh + 4, alignment: .topLeading)
    }

    private static func outlinePath(nw: CGFloat, nh: CGFloat) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 2, y: 0))
        p.addArc(tangent1End: CGPoint(x: 2, y: nh + 2), tangent2End: CGPoint(x: nw + 6, y: nh + 2), radius: 9)
        p.addArc(tangent1End: CGPoint(x: nw + 6, y: nh + 2), tangent2End: CGPoint(x: nw + 6, y: 0), radius: 9)
        p.addLine(to: CGPoint(x: nw + 6, y: 0))
        return p
    }
}

/// Status of the Apple Reminders bridge that carries alerts to iPhone and Apple Watch.
private struct ReminderSyncSection: View {
    private let sync = ReminderSync.shared

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("iPhone & Apple Watch")
                        .font(NT.font(13, .semibold))
                        .foregroundStyle(NT.label)
                    if sync.isActive {
                        Circle().fill(NT.green).frame(width: 6, height: 6)
                        Text("Syncing").font(NT.font(11, .medium)).foregroundStyle(NT.green)
                    }
                }
                Text(detail)
                    .font(NT.font(11))
                    .foregroundStyle(NT.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            switch sync.access {
            case .notDetermined:
                Btn(variant: .prom, small: true, title: "Turn On") { sync.requestAccess() }
            case .denied:
                Btn(variant: .glass, small: true, title: "Allow in Settings") { sync.openPrivacySettings() }
            case .granted:
                EmptyView()
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
    }

    private var detail: String {
        switch sync.access {
        case .notDetermined:
            return "Sync Heads Up, Brain Dump and timer alerts through Apple Reminders so they reach your iPhone and Watch."
        case .denied:
            return "Notcheee needs access to Reminders to send alerts to your iPhone and Watch."
        case .granted:
            if let error = sync.lastError, !sync.ready { return error }
            return "Via Apple Reminders: “\(ReminderSync.upNextName)”, “\(sync.brainDumpListTitle)” and “\(ReminderSync.timersName)” lists. Tip: turn off Reminders notifications on this Mac to avoid double alerts."
        }
    }
}
