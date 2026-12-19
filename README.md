# Notcheee

A focus and productivity panel that lives in the MacBook notch. At rest it shows your next
reminder and running timers beside the notch; hover over it and it expands into a panel
with your day, a Pomodoro timer, reminders, an inbox, screen snips and the task you're
working on.

Built with SwiftUI + AppKit. Everything is stored locally on your Mac; the only outside data
source is Apple Calendar (read-only).

---

## Features

| Area | What it does |
|---|---|
| **Resting notch** | Two styles, chosen in Settings: **Short bar** (next reminder on the left, timer minutes + ring on the right) or **Progress outline** (the running timer traces the notch edge). |
| **Today** | Timeline from 7 AM to 11 PM with today's events from **Apple Calendar**, reminder dots and a now-line. Click the card to open Calendar. |
| **Focus** | Pomodoro: 4 focus cycles with short breaks and a long break (25 / 5 / 15 min by default; presets in the card's menu, any length in Settings). Start / Pause / Resume / Reset, a Sound or Watch alert, and today's focus time and session count. Optionally turns on **Do Not Disturb** during focus (see *Using it*). A full-width alarm drops down when a session ends. |
| **Heads Up** | Reminders typed in plain language, e.g. `Drink water 5pm`, `Pay fees in 40 min`, `Submit report on friday at 10:30am`. Repeats too: `Stand up every day 11am`, `Gym every monday 7pm`, `Standup weekdays 9:30am`, `Pay rent monthly` (↻ marks them; **Done** moves one to its next time). The alarm's **▾** snoozes for 5 min – 3 h, this evening or tomorrow morning. Hover a reminder to delete it. |
| **Inbox** | Quick capture for stray thoughts. Hover a row to turn it into a reminder or mark it done. With Reminders sync on, the title is a drop-down of your Apple Reminders lists: pick one to show its reminders here, and marking one done completes it in Reminders. |
| **Screen Snip** | Capture an area (drag to select), the front window or the whole screen. Each snip is saved as a PNG in `~/Pictures/Notcheee Snips` and copied to the clipboard. Click a thumbnail to copy it again, drag it into another app, or right-click to open, show in Finder or trash it. |
| **Working On** | Add tasks with a planned time (5–120 min). Click a task to start it; you get a macOS notification when the time runs out. While a task and a Pomodoro run together, the notch shows both timers as two layers — Pomodoro in orange/green, work in teal (yellow once time's up). |
| **System widgets** | Optional, from the widget basket: **Clock**, **Battery**, **CPU** (with a usage graph), **Memory**, **Network** (live up/down speed), **Volume** (slider + mute), **Now Playing** (Music or Spotify, with album art and controls; the list button opens **Up Next** and **Playlists** for Spotify, where you can click any song to play it) and **Microphone** (in-use indicator + mute). |
| **Live notch** | While collapsed, the notch drops down for a few seconds when the song changes (cover, title, artist), the charger is plugged in (battery %), or AirPods / Bluetooth / AirPlay audio connects. Each can be turned off in Settings. |
| **Quick Capture** | Press **⌃⌥N** (changeable in Settings) in any app: a field drops out of the notch. Return saves it to Brain Dump, or to Heads Up when it has a time (`Call mom 6pm`). Tab or the chip switches where it goes; Esc closes. |
| **End-of-day review** | At 6 PM (changeable, or *Review My Day* in the menu bar) the notch shows what you finished today, focus time, Working On tasks (actual vs planned minutes) and what's still open: missed reminders and Brain Dump thoughts, each with **Tomorrow** and **Done**, plus **Move all to tomorrow**. |
| **Editable layout** | The expanded panel is a 4 × 3 grid. Add and remove widgets from the **widget basket**, drag to rearrange, and pick a size — Small 1×1, Wide 2×1, Tall 1×2, Large 2×2 or Full width 4×1. Empty space is always filled by stretching neighbouring widgets. |
| **Settings** | Right-click the notch, or click the gear in the expanded panel. |

Works on Macs without a notch too — it draws its own notch at the top centre of the screen.

---

## Requirements

- **macOS 26** or later (the deployment target is macOS 26.0)
- **Xcode 26** or later, to build
- No Apple Developer account is needed to build and run it on your own Mac

---

## Project layout

```
design_handoff_notch_widget/
├── NotchWidget/
│   ├── NotchWidget.xcodeproj        Xcode project (scheme: NotchWidget, product: Notcheee.app)
│   └── NotchWidget/
│       ├── NotchWidgetApp.swift     App entry point
│       ├── AppDelegate.swift        Launch, menu bar item, notification delegate
│       ├── NotchWindowController.swift  Transparent panel over the notch, hover + click handling
│       ├── NotchState.swift         All app state: timers, reminders, inbox, tasks, persistence
│       ├── NotchContainerView.swift Glass shell, resting bar, header, progress outline, grid
│       ├── Theme.swift              Design tokens + shared controls (buttons, rings, cards…)
│       ├── Formatting.swift         Natural-language reminder parser + date formatting
│       ├── CalendarService.swift    Apple Calendar (EventKit) access
│       ├── Alerts.swift             Break chime / haptics, "Working On" notifications
│       ├── SnipCapture.swift        Snip selection overlay and flash
│       ├── Cards/                   One file per panel card (DayStrip, Focus, Reminders, Inbox,
│       │                            Snips, Work, Alarm, Settings)
│       ├── Info.plist
│       └── NotchWidget.entitlements
├── scripts/install.sh               Build + install into /Applications in one step
├── mac-os-widgets/                  Design handoff (V2) the app is built from
└── docs/design-handoff-v1.md        Earlier (V1) design handoff, kept for reference
```

---

## Quick install (build + install in one step)

From the repository root:

```bash
scripts/install.sh
```

This builds a Release copy, quits Notcheee if it's running, replaces (or adds)
`/Applications/Notcheee.app`, and launches it. Run it again any time to update to your latest code.

| Option | Effect |
|---|---|
| `--debug` | Build the Debug configuration (adds the menu bar *Prototype controls*) |
| `--no-launch` | Install without opening the app |

If `/Applications` isn't writable for your account, run it with `sudo`.

The manual steps below do the same thing by hand.

---

## Build

### Option A — Xcode

1. Open `NotchWidget/NotchWidget.xcodeproj`.
2. Select the **NotchWidget** scheme and **My Mac** as the destination.
3. *(Optional)* To build a release copy: **Product → Scheme → Edit Scheme… → Run → Build Configuration → Release**.
4. Press **⌘B** to build, or **⌘R** to build and run.
5. Find the app with **Product → Show Build Folder in Finder**, then open `Products/Release/Notcheee.app`
   (or `Products/Debug/` for a debug build).

### Option B — Terminal

From the repository root:

```bash
xcodebuild -project NotchWidget/NotchWidget.xcodeproj \
           -scheme NotchWidget \
           -configuration Release \
           -derivedDataPath build \
           build
```

The app is written to:

```
build/Build/Products/Release/Notcheee.app
```

> **Debug vs Release:** Debug builds add *Prototype controls* to the menu bar icon —
> "End current timer in 3s", "Start last task, ending in 6s", "Finish working-on task" —
> so you can test alarms and notifications without waiting. Release builds only have **Quit**.

---

## Install

1. Quit any running copy: click the timer icon in the menu bar → **Quit Notcheee**.
2. Copy the app into Applications:

   ```bash
   ditto build/Build/Products/Release/Notcheee.app /Applications/Notcheee.app
   ```

   (or drag `Notcheee.app` into `/Applications` in Finder).
3. Launch it:

   ```bash
   open /Applications/Notcheee.app
   ```

4. Allow the permission prompts:
   - **Calendar** — appears on first launch; needed for the Today timeline.
   - **Notifications** — appears the first time you start a *Working On* task.

   You can change either later in **System Settings → Privacy & Security → Calendars** and
   **System Settings → Notifications → Notcheee**.

Notcheee has no Dock icon or window. It lives in the notch, with a timer icon in the
menu bar for quitting.

### Start at login

**System Settings → General → Login Items & Extensions → Open at Login → +** → choose
`/Applications/Notcheee.app`.

### Update to a newer build

Run `scripts/install.sh` again — or quit Notcheee, rebuild, and repeat the `ditto` command.
Your data and permissions carry over.

---

## Using it

| Action | How |
|---|---|
| Expand the panel | Hover over the notch |
| Open Settings | Right-click the notch, or click the gear in the expanded panel |
| Add a reminder | Type in **Heads Up** and press Return; the chip on the right shows the parsed time |
| Delete a reminder | Hover it in **Heads Up** → ✕ (the list scrolls) |
| Start a task timer | **Working On** → **+** to add a task, then click its chip; **Done** to finish |
| Open Calendar | Click the **Today** card |
| Edit widgets | Click the grid button next to the gear. Then: **−** removes a widget, **⤢** picks its size, drag a widget onto another to swap places, click a tile in the **Widget Basket** to add it. **Done** (or the grid button) to finish, **Reset** for the default layout |
| Do Not Disturb during focus | In the **Shortcuts** app make two shortcuts, each with one **Set Focus** action: **Notcheee Focus On** (Do Not Disturb → On) and **Notcheee Focus Off** (Turn Off). Then turn it on in the Pomodoro card's menu or in Settings |
| Spotify up next and playlists | Click **Sign in with Spotify** (Now Playing's list button, or Settings → Spotify) and approve in your browser |
| Quit | Menu bar timer icon → **Quit Notcheee** |

The panel stays open while you're typing in a field or editing widgets, even if the pointer leaves it.

The first time a **Now Playing** widget is shown, macOS asks to let Notcheee control Music or Spotify —
it only talks to apps that are already running.

---

## Running it on another Mac

The app is signed with a free **Apple Development** certificate (a personal team from an Apple ID;
no paid Developer Program). That keeps its identity the same across rebuilds, so macOS remembers the
permissions you granted (Reminders, Calendar, Screen & System Audio Recording, Music / Spotify control).
An ad-hoc signed build would lose them on every rebuild. It runs on the Mac that built it without warnings.

**Building it yourself on another Apple ID:** in Xcode, select the **NotchWidget** target →
**Signing & Capabilities** and pick your own team (or **Sign to Run Locally**, at the cost of re-granting
permissions after each rebuild). The simplest way to use it on another Mac is to clone this repository
and build it there.

If you copy the built `Notcheee.app` to another Mac instead, macOS will block the first launch
because it comes from an unidentified developer. To open it anyway:

- **Finder:** try to open it once, then go to **System Settings → Privacy & Security** and
  click **Open Anyway** next to the Notcheee message; or
- **Terminal:** remove the quarantine flag, then open it:

  ```bash
  xattr -dr com.apple.quarantine /Applications/Notcheee.app
  open /Applications/Notcheee.app
  ```

---

## Uninstall

```bash
# 1. Quit the app
osascript -e 'quit app "Notcheee"'

# 2. Remove it
rm -rf /Applications/Notcheee.app

# 3. (Optional) Delete saved reminders, inbox, tasks and settings
defaults delete com.harshat.NotchWidget

# 4. (Optional) Reset the Calendar permission
tccutil reset Calendar com.harshat.NotchWidget
```

---

## Troubleshooting

| Problem | Fix |
|---|---|
| Today card says *Connect Apple Calendar* | Click it and allow access. |
| Today card says *Allow Calendar access in Settings* | Access was denied earlier. Click the link, turn on **Notcheee** under Calendars, then relaunch the app. |
| No notification when a task's time is up | Check **System Settings → Notifications → Notcheee** is allowed. |
| Nothing appears at the top of the screen | Make sure it's running (`pgrep -x Notcheee`); relaunch with `open /Applications/Notcheee.app`. |
| *Allow Notcheee under Screen & System Audio Recording* in Screen Snip | Turn on **Notcheee** in **System Settings → Privacy & Security → Screen & System Audio Recording**. Because the app is ad-hoc signed, macOS may ask again after you rebuild it. |
| Spotify: *Spotify only allows this with a Premium account* | Spotify only lets Premium accounts use playlist and queue control in apps like Notcheee. Album art and controls still work. |
| Spotify: *Open Spotify and play something first* | Spotify needs an active player; start any song in the Spotify app, then try again. |
| Build fails with a signing error | Your Mac doesn't have this project's Apple Development certificate. In Xcode, select the **NotchWidget** target → **Signing & Capabilities** and choose your own team, or **Sign to Run Locally**. |
| Song banner pulses steadily instead of with the music | Notcheee needs **Screen & System Audio Recording**: Settings → Live notch → **Allow**, turn on Notcheee in System Settings, then reopen Notcheee. If several *Notcheee* entries are listed (left over from older builds), remove them with **−** and allow the current one. |

---

## Spotify sign-in (one-time, for whoever builds the app)

Users just click **Sign in with Spotify**. For that to work, the build needs Notcheee's Spotify
app ID, set once by the developer:

1. At [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard), create an app
   (name: Notcheee). Tick **Web API** and add the Redirect URI `http://127.0.0.1:43821/callback`.
2. Copy its **Client ID** into the `SPOTIFY_CLIENT_ID` build setting (Xcode: NotchWidget target →
   Build Settings → User-Defined), or pass it when building:
   `xcodebuild … SPOTIFY_CLIENT_ID=<id> build`.

The Client ID isn't a secret (sign-in uses PKCE, no client secret), so it can live in the repo.
While the Spotify app is in **Development mode**, only Spotify accounts you add under
**User Management** in the dashboard can sign in, and Spotify requires Premium. Opening it to
everyone needs Spotify's **Extended Quota** approval.

Without an ID the app still builds; it just doesn't offer Spotify sign-in.

---

## Notes

- Data (reminders, inbox, tasks, snip history, settings) is stored in the app's user defaults,
  domain `com.harshat.NotchWidget`. Nothing is sent anywhere except Spotify's own API, and only
  if you connect Spotify.
- The Xcode project, scheme and source folder are still named `NotchWidget`; only the built
  app is called **Notcheee**. The bundle identifier `com.harshat.NotchWidget` is kept so
  existing permissions and data carry over.
- Snips are saved in `~/Pictures/Notcheee Snips`. Spotify sign-in tokens are kept in
  `~/Library/Application Support/Notcheee/spotify-token.json` (readable only by you); **Disconnect**
  in Settings deletes them. Spotify's Web API is only called after you connect it.
- The *Watch* break alert taps the Force Touch trackpad; macOS has no public API for
  Apple Watch haptics.
