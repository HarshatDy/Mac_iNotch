import SwiftUI

/// Full-panel music view (list button on Now Playing): the current song on the left; Spotify's
/// up-next queue and your playlists on the right. Click a song to play it.
struct MusicPanel: View {
    @Environment(NotchState.self) private var state
    private let monitor = SystemMonitor.shared
    private let spotify = SpotifyService.shared

    enum Tab: Hashable { case upNext, playlists }
    @State private var tab: Tab = .upNext
    @State private var openPlaylist: SpotifyPlaylist?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            NowPlayingColumn()
                .frame(width: 220)
                .frame(maxHeight: .infinity, alignment: .top)

            VStack(alignment: .leading, spacing: 10) {
                if !spotify.connected {
                    ConnectPrompt()
                } else {
                    Segmented(options: [
                        SegOption(value: Tab.upNext, label: "Up Next"),
                        SegOption(value: Tab.playlists, label: "Playlists"),
                    ], value: $tab)
                    .frame(width: 220)

                    if let problem = spotify.problem {
                        Text(problem)
                            .font(NT.font(11))
                            .foregroundStyle(NT.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    switch tab {
                    case .upNext:
                        UpNextList()
                    case .playlists:
                        if let openPlaylist {
                            PlaylistDetail(playlist: openPlaylist) { self.openPlaylist = nil }
                        } else {
                            PlaylistList { openPlaylist = $0 }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        }
        .feeds(.nowPlaying)
        .task(id: monitor.nowPlaying?.trackKey) { await spotify.refreshQueue(force: true) }
    }
}

// MARK: - Left column

private struct NowPlayingColumn: View {
    @Environment(NotchState.self) private var state
    private let monitor = SystemMonitor.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button { state.showMusic = false } label: { Icon(name: .chevronLeft, size: 12, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle())
                    .help("Back")
                Text("Music")
                    .font(NT.font(13, .semibold))
                    .foregroundStyle(NT.label)
            }

            if let np = monitor.nowPlaying {
                let elapsed = min(np.duration, np.position + (np.playing ? state.now.timeIntervalSince(np.fetchedAt) : 0))
                AlbumArt(image: monitor.artwork, bundleID: np.bundleID, size: 220)
                VStack(alignment: .leading, spacing: 2) {
                    Marquee(text: np.title)
                        .font(NT.font(15, .semibold))
                        .foregroundStyle(NT.label)
                    Text(np.artist)
                        .font(NT.font(12))
                        .foregroundStyle(NT.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(SysFmt.clock(elapsed)).font(NT.font(10.5)).monospacedDigit().foregroundStyle(NT.tertiary)
                    Meter(value: np.duration > 0 ? elapsed / np.duration : 0, color: NT.pink, height: 4)
                    Text(SysFmt.clock(np.duration)).font(NT.font(10.5)).monospacedDigit().foregroundStyle(NT.tertiary)
                }
                HStack(spacing: 10) {
                    Button { monitor.mediaCommand("previous track") } label: { Icon(name: .backward, size: 13, stroke: 2) }
                        .buttonStyle(MiniButtonStyle(size: 30))
                    Button { monitor.mediaCommand("playpause") } label: { Icon(name: np.playing ? .pause : .play, size: 15, stroke: 2) }
                        .buttonStyle(MiniButtonStyle(size: 38, background: Color.white.opacity(0.18), hoverBackground: Color.white.opacity(0.28)))
                    Button { monitor.mediaCommand("next track") } label: { Icon(name: .forward, size: 13, stroke: 2) }
                        .buttonStyle(MiniButtonStyle(size: 30))
                }
                .frame(maxWidth: .infinity)
            } else {
                RoundedRectangle(cornerRadius: 26)
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 220, height: 220)
                    .overlay(Icon(name: .music, size: 40, color: NT.tertiary))
                Text("Nothing playing")
                    .font(NT.font(14, .semibold))
                    .foregroundStyle(NT.label)
                Text("Pick a playlist to start.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
    }
}

// MARK: - Not connected

private struct ConnectPrompt: View {
    private let spotify = SpotifyService.shared

    var body: some View {
        VStack(spacing: 10) {
            Spacer(minLength: 0)
            Icon(name: .music, size: 28, color: NT.green)
            Text("Your Spotify, in the notch")
                .font(NT.font(15, .semibold))
                .foregroundStyle(NT.label)
            Text("See what’s up next, browse your playlists and pick a song.\nPlay, pause and skip work without signing in.")
                .font(NT.font(11.5))
                .foregroundStyle(NT.secondary)
                .multilineTextAlignment(.center)
            if let problem = spotify.problem {
                Text(problem).font(NT.font(11)).foregroundStyle(NT.orange)
            }
            if spotify.isAvailable {
                SpotifySignInButton()
            } else {
                Text("Spotify sign-in isn’t set up in this build.")
                    .font(NT.font(11)).foregroundStyle(NT.tertiary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Up next

private struct UpNextList: View {
    private let spotify = SpotifyService.shared

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let current = spotify.current {
                    SectionLabel("Now playing")
                    TrackRow(track: current, highlighted: true) {}
                }
                SectionLabel("Next")
                if spotify.queue.isEmpty {
                    Text(spotify.loadingQueue ? "Loading…" : "Nothing queued. Play a playlist to fill this up.")
                        .font(NT.font(12))
                        .foregroundStyle(NT.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                ForEach(spotify.queue) { t in
                    TrackRow(track: t) { Task { await spotify.jump(to: t) } }
                }
            }
        }
        .scrollIndicators(.automatic)
        .padding(.horizontal, -6)
        .task { await spotify.refreshQueue(force: true) }
    }
}

// MARK: - Playlists

private struct PlaylistList: View {
    private let spotify = SpotifyService.shared
    let onOpen: (SpotifyPlaylist) -> Void

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                if spotify.playlists.isEmpty {
                    Text(spotify.loadingPlaylists ? "Loading…" : "No playlists.")
                        .font(NT.font(12))
                        .foregroundStyle(NT.tertiary)
                        .padding(.horizontal, 6)
                }
                ForEach(spotify.playlists) { p in
                    PlaylistRow(playlist: p, onOpen: { onOpen(p) })
                }
            }
        }
        .scrollIndicators(.automatic)
        .padding(.horizontal, -6)
        .task { if spotify.playlists.isEmpty { await spotify.loadPlaylists() } }
    }
}

private struct PlaylistRow: View {
    let playlist: SpotifyPlaylist
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            CoverThumb(url: playlist.imageURL, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(playlist.name)
                    .font(NT.font(12.5, .medium))
                    .foregroundStyle(NT.label)
                    .lineLimit(1)
                Text([playlist.count > 0 ? "\(playlist.count) songs" : nil, playlist.owner.isEmpty ? nil : playlist.owner]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button { Task { await SpotifyService.shared.play(playlist: playlist) } } label: { Icon(name: .play, size: 11, stroke: 2) }
                .buttonStyle(MiniButtonStyle(size: 26, background: NT.green.opacity(0.85), hoverBackground: NT.green))
                .help("Play")
                .opacity(hovering ? 1 : 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .onHover { hovering = $0 }
        .help("Show songs")
    }
}

private struct PlaylistDetail: View {
    private let spotify = SpotifyService.shared
    let playlist: SpotifyPlaylist
    let onBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) { Icon(name: .chevronLeft, size: 11, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 22))
                    .help("All playlists")
                CoverThumb(url: playlist.imageURL, size: 28)
                Text(playlist.name)
                    .font(NT.font(13, .semibold))
                    .foregroundStyle(NT.label)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Btn(variant: .prom, small: true, icon: .play, title: "Play") {
                    Task { await spotify.play(playlist: playlist) }
                }
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let tracks = spotify.playlistTracks[playlist.id]
                    if tracks == nil {
                        Text("Loading…").font(NT.font(12)).foregroundStyle(NT.tertiary).padding(.horizontal, 6)
                    } else if tracks?.isEmpty == true {
                        Text("This playlist is empty.").font(NT.font(12)).foregroundStyle(NT.tertiary).padding(.horizontal, 6)
                    }
                    ForEach(tracks ?? []) { t in
                        TrackRow(track: t, highlighted: t.uri == spotify.current?.uri) {
                            Task { await spotify.play(playlist: playlist, from: t) }
                        }
                    }
                }
            }
            .scrollIndicators(.automatic)
            .padding(.horizontal, -6)
        }
        .task(id: playlist.id) {
            if spotify.playlistTracks[playlist.id] == nil { await spotify.loadTracks(of: playlist) }
        }
    }
}

// MARK: - Rows

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(NT.font(10.5, .medium))
            .foregroundStyle(NT.tertiary)
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }
}

private struct TrackRow: View {
    let track: SpotifyTrack
    var highlighted = false
    let onPlay: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                CoverThumb(url: track.imageURL, size: 30)
                if hovering && !highlighted {
                    RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.45)).frame(width: 30, height: 30)
                    Icon(name: .play, size: 11, color: .white, stroke: 2)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(track.name)
                    .font(NT.font(12.5, .medium))
                    .foregroundStyle(highlighted ? NT.green : NT.label)
                    .lineLimit(1)
                Text(track.artist)
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(SysFmt.clock(track.duration))
                .font(NT.font(11))
                .monospacedDigit()
                .foregroundStyle(NT.tertiary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { if !highlighted { onPlay() } }
        .onHover { hovering = $0 }
        .help(highlighted ? "Playing" : "Play now")
    }
}

/// Spotify-green "Sign in with Spotify" button; opens Spotify's sign-in page in the browser.
struct SpotifySignInButton: View {
    private let spotify = SpotifyService.shared
    @State private var hovering = false

    var body: some View {
        Button { spotify.connect() } label: {
            HStack(spacing: 6) {
                Image(systemName: "music.note")
                    .font(.system(size: 11, weight: .bold))
                Text(spotify.connecting ? "Waiting for Spotify…" : "Sign in with Spotify")
                    .font(NT.font(12.5, .semibold))
            }
            .foregroundStyle(Color.black)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(Capsule().fill(Color(hex: hovering ? 0x3BE477 : 0x1ED760)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .disabled(spotify.connecting)
        .opacity(spotify.connecting ? 0.7 : 1)
        .fixedSize()
        .help("Opens Spotify’s sign-in page in your browser")
    }
}
