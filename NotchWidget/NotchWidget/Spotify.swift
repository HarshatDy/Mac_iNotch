import AppKit
import CryptoKit
import Network

// MARK: - Models

struct SpotifyTrack: Identifiable, Equatable {
    /// Unique per row (the same song can appear twice in a queue).
    let id: String
    let uri: String
    let name: String
    let artist: String
    let imageURL: URL?
    let duration: Double
}

struct SpotifyPlaylist: Identifiable, Equatable {
    let id: String
    let uri: String
    let name: String
    let owner: String
    let imageURL: URL?
    let count: Int
}

/// Spotify's Web API, for what the Spotify app doesn't expose to other apps: the up-next queue, your
/// playlists, and playing a chosen song. Play/pause/skip and album art still come from the Spotify app
/// itself (SystemMonitor), so they work without signing in.
///
/// "Sign in with Spotify": OAuth with PKCE in the user's browser. Notcheee's own Spotify app ID is
/// built in (Info.plist `SpotifyClientID`; it isn't a secret, PKCE needs none), so users only sign in
/// and approve. The browser hands the code back to a one-shot listener on 127.0.0.1, and the tokens
/// are kept in a private file in Application Support.
@Observable
@MainActor
final class SpotifyService {
    static let shared = SpotifyService()

    static let port: UInt16 = 43821
    static let redirectURI = "http://127.0.0.1:\(port)/callback"
    private static let scopes = [
        "user-read-playback-state", "user-modify-playback-state", "user-read-currently-playing",
        "playlist-read-private", "playlist-read-collaborative",
    ].joined(separator: " ")

    /// Notcheee's Spotify app ID, set once by the developer in Info.plist.
    let clientID: String
    /// False when this build has no Spotify app ID, so sign-in can't be offered.
    var isAvailable: Bool { !clientID.isEmpty }
    private(set) var connected = false
    private(set) var connecting = false
    private(set) var userName: String?
    /// Last thing that went wrong, worded for the user (cleared by the next success).
    private(set) var problem: String?

    private(set) var current: SpotifyTrack?
    private(set) var queue: [SpotifyTrack] = []
    /// URI of the playlist / album the current song is playing from.
    private(set) var contextURI: String?
    private(set) var playlists: [SpotifyPlaylist] = []
    private(set) var playlistTracks: [String: [SpotifyTrack]] = [:]
    private(set) var loadingQueue = false
    private(set) var loadingPlaylists = false

    private struct Tokens: Codable {
        var access: String
        var refresh: String
        var expires: Date
    }

    enum Failure: LocalizedError {
        case notConnected, premium, notAllowed, noDevice, http(Int, String)

        var errorDescription: String? {
            switch self {
            case .notConnected: return "Sign in with Spotify first."
            case .premium:      return "Spotify only allows this with a Premium account."
            case .notAllowed:   return "Spotify hasn’t allowed this account for Notcheee yet. It needs to be added to the app’s users on Spotify’s developer dashboard (and have Premium)."
            case .noDevice:     return "Open Spotify and play something first."
            case .http(let code, let message): return message.isEmpty ? "Spotify error \(code)." : message
            }
        }
    }

    @ObservationIgnored private var tokens: Tokens?
    @ObservationIgnored private var refreshTask: Task<Tokens, Error>?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var verifier = ""
    @ObservationIgnored private var authState = ""
    @ObservationIgnored private var lastQueueFetch = Date.distantPast

    private init() {
        clientID = (Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        tokens = Self.loadTokens()
        connected = tokens != nil
        if connected { Task { await loadProfile() } }
    }

    // MARK: - Sign in / out

    /// Opens Spotify's sign-in page in the browser; the app picks the result up automatically.
    func connect() {
        guard isAvailable else {
            problem = "Spotify sign-in isn’t set up in this build."
            return
        }
        let id = clientID
        verifier = Self.randomString(64)
        authState = Self.randomString(16)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL

        do {
            try startListener()
        } catch {
            problem = "Couldn’t start the sign-in (port \(Self.port) is busy). Try again in a moment."
            return
        }
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: id),
            .init(name: "scope", value: Self.scopes),
            .init(name: "redirect_uri", value: Self.redirectURI),
            .init(name: "state", value: authState),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
        ]
        connecting = true
        problem = nil
        NSWorkspace.shared.open(c.url!)

        // Give up on the listener if the browser never comes back.
        Task {
            try? await Task.sleep(for: .seconds(300))
            if self.connecting {
                self.stopListener()
                self.connecting = false
            }
        }
    }

    func disconnect() {
        tokens = nil
        Self.deleteTokens()
        connected = false
        userName = nil
        current = nil
        queue = []
        playlists = []
        playlistTracks = [:]
        problem = nil
    }

    private func startListener() throws {
        stopListener()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                MainActor.assumeIsolated {
                    let ok = self?.handleCallback(request) ?? false
                    let body = ok
                        ? "<h2>You’re signed in to Spotify.</h2><p>You can close this tab and go back to Notcheee.</p><script>setTimeout(()=>window.close(),800)</script>"
                        : "<h2>Spotify sign-in didn’t finish.</h2><p>Go back to Notcheee and try again.</p>"
                    let html = "<!doctype html><meta charset=utf-8><title>Notcheee</title><body style=\"font:15px -apple-system;padding:40px\">\(body)</body>"
                    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
                }
            }
        }
        l.start(queue: .main)
        listener = l
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
    }

    /// Handles "GET /callback?code=…&state=… HTTP/1.1"; returns whether it carried a valid code.
    private func handleCallback(_ request: String) -> Bool {
        guard let line = request.split(separator: "\r\n").first,
              let path = line.split(separator: " ").dropFirst().first,
              path.hasPrefix("/callback"),
              let items = URLComponents(string: String(path))?.queryItems else { return false }
        let value = { (name: String) in items.first { $0.name == name }?.value }
        stopListener()
        guard value("state") == authState, let code = value("code") else {
            connecting = false
            problem = value("error") == "access_denied" ? "Sign-in was cancelled."
                : value("error").map { "Spotify said: \($0)" } ?? "Sign-in was cancelled."
            return false
        }
        Task { await exchange(code) }
        return true
    }

    private func exchange(_ code: String) async {
        defer { connecting = false }
        do {
            tokens = try await tokenRequest([
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": Self.redirectURI,
                "client_id": clientID,
                "code_verifier": verifier,
            ], keepRefresh: nil)
            connected = true
            problem = nil
            await loadProfile()
            await refreshQueue(force: true)
        } catch {
            problem = "Sign-in failed: \(error.localizedDescription)"
        }
        NSApp.activate()
    }

    private func tokenRequest(_ form: [String: String], keepRefresh: String?) async throws -> Tokens {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\($0.value.formEncoded)" }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let access = json["access_token"] as? String else {
            throw Failure.http((response as? HTTPURLResponse)?.statusCode ?? 0,
                               json["error_description"] as? String ?? json["error"] as? String ?? "")
        }
        let t = Tokens(access: access,
                       refresh: json["refresh_token"] as? String ?? keepRefresh ?? "",
                       expires: Date().addingTimeInterval((json["expires_in"] as? Double ?? 3600) - 60))
        Self.saveTokens(t)
        return t
    }

    /// A valid access token, refreshing it (once, shared by concurrent callers) when it has expired.
    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let t = tokens else { throw Failure.notConnected }
        if !forceRefresh && t.expires > Date() { return t.access }
        if let refreshTask { return try await refreshTask.value.access }
        let task = Task { [clientID] in
            try await self.tokenRequest(["grant_type": "refresh_token", "refresh_token": t.refresh, "client_id": clientID],
                                        keepRefresh: t.refresh)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            tokens = fresh
            return fresh.access
        } catch Failure.http(400, _) {
            // The refresh token was revoked (e.g. access removed in Spotify's account page).
            disconnect()
            throw Failure.notConnected
        }
    }

    // MARK: - Web API

    @discardableResult
    private func api(_ method: String, _ path: String, body: [String: Any]? = nil, retry: Bool = true) async throws -> Any? {
        let token = try await accessToken()
        let url = path.hasPrefix("https://") ? URL(string: path)! : URL(string: "https://api.spotify.com/v1" + path)!
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if method != "GET" {
            req.httpBody = Data()
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && retry {
            _ = try await accessToken(forceRefresh: true)
            return try await api(method, path, body: body, retry: false)
        }
        let json = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(status) else {
            // Errors are usually JSON, but some (like an account that isn't allowed) come as plain text.
            let message = ((json as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
                ?? String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if status == 403 && message.localizedCaseInsensitiveContains("premium") { throw Failure.premium }
            if status == 403 && message.localizedCaseInsensitiveContains("not be registered") { throw Failure.notAllowed }
            if status == 404 && path.hasPrefix("/me/player") { throw Failure.noDevice }
            throw Failure.http(status, message)
        }
        return json
    }

    private func report(_ error: Error) {
        problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func loadProfile() async {
        guard let me = try? await api("GET", "/me") as? [String: Any] else { return }
        userName = me["display_name"] as? String ?? me["id"] as? String
    }

    /// Up next: what's playing and the songs queued after it. Skipped if fetched in the last 3 seconds.
    func refreshQueue(force: Bool = false) async {
        guard connected, force || Date().timeIntervalSince(lastQueueFetch) > 3 else { return }
        lastQueueFetch = Date()
        loadingQueue = true
        defer { loadingQueue = false }
        do {
            let q = try await api("GET", "/me/player/queue") as? [String: Any]
            current = (q?["currently_playing"] as? [String: Any]).flatMap { Self.track($0, row: "now") }
            queue = ((q?["queue"] as? [[String: Any]]) ?? []).enumerated().compactMap { Self.track($1, row: "q\($0)") }
            let player = try? await api("GET", "/me/player") as? [String: Any]
            contextURI = (player?["context"] as? [String: Any])?["uri"] as? String
            problem = nil
        } catch {
            report(error)
        }
    }

    func loadPlaylists() async {
        guard connected else { return }
        loadingPlaylists = true
        defer { loadingPlaylists = false }
        do {
            var all: [SpotifyPlaylist] = []
            var next: String? = "/me/playlists?limit=50"
            while let page = next, all.count < 500 {
                let json = try await api("GET", page) as? [String: Any]
                all += ((json?["items"] as? [[String: Any]]) ?? []).compactMap(Self.playlist)
                next = json?["next"] as? String
            }
            playlists = all
            problem = nil
        } catch {
            report(error)
        }
    }

    func loadTracks(of playlist: SpotifyPlaylist) async {
        do {
            var all: [SpotifyTrack] = []
            // Newer API name first ("items"), then the older "tracks" endpoint.
            var next: String?
            do {
                _ = try await api("GET", "/playlists/\(playlist.id)/items?limit=1")
                next = "/playlists/\(playlist.id)/items?limit=100"
            } catch Failure.http(404, _) {
                next = "/playlists/\(playlist.id)/tracks?limit=100"
            }
            while let page = next, all.count < 1000 {
                let json = try await api("GET", page) as? [String: Any]
                let items = (json?["items"] as? [[String: Any]]) ?? []
                for (i, entry) in items.enumerated() {
                    let t = (entry["item"] as? [String: Any]) ?? (entry["track"] as? [String: Any])
                    if let t, let track = Self.track(t, row: "p\(all.count + i)") { all.append(track) }
                }
                next = json?["next"] as? String
            }
            playlistTracks[playlist.id] = all
            problem = nil
        } catch {
            report(error)
        }
    }

    // MARK: - Playback

    /// Plays a playlist from the top, or from `track` within it.
    func play(playlist: SpotifyPlaylist, from track: SpotifyTrack? = nil) async {
        var body: [String: Any] = ["context_uri": playlist.uri]
        if let track { body["offset"] = ["uri": track.uri] }
        await startPlayback(body)
    }

    /// Jumps to a song in the up-next queue: within the current playlist when it's from there,
    /// otherwise by skipping forward to it.
    func jump(to track: SpotifyTrack) async {
        guard let index = queue.firstIndex(of: track) else { return }
        if let context = contextURI, context.contains(":playlist:") || context.contains(":album:") {
            do {
                try await api("PUT", "/me/player/play", body: ["context_uri": context, "offset": ["uri": track.uri]])
                await settle()
                return
            } catch {
                // Not in the context (e.g. queued by hand): skip forward instead.
            }
        }
        do {
            for _ in 0...index { try await api("POST", "/me/player/next") }
            await settle()
        } catch {
            report(error)
        }
    }

    private func startPlayback(_ body: [String: Any]) async {
        do {
            do {
                try await api("PUT", "/me/player/play", body: body)
            } catch Failure.noDevice {
                // Nothing active: wake this Mac's Spotify (or any device) and play there.
                let devices = try await api("GET", "/me/player/devices") as? [String: Any]
                let list = (devices?["devices"] as? [[String: Any]]) ?? []
                let pick = list.first { ($0["type"] as? String) == "Computer" } ?? list.first
                guard let id = pick?["id"] as? String else { throw Failure.noDevice }
                try await api("PUT", "/me/player/play?device_id=\(id)", body: body)
            }
            await settle()
        } catch {
            report(error)
        }
    }

    /// Spotify takes a moment to switch songs; then refresh the queue and the Now Playing widget.
    private func settle() async {
        problem = nil
        try? await Task.sleep(for: .milliseconds(700))
        await refreshQueue(force: true)
        SystemMonitor.shared.refreshNowPlayingSoon()
    }

    // MARK: - JSON

    private static func track(_ t: [String: Any], row: String) -> SpotifyTrack? {
        guard let uri = t["uri"] as? String, let name = t["name"] as? String else { return nil }
        let artists = (t["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ")
        let show = (t["show"] as? [String: Any])?["name"] as? String
        let images = ((t["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? (t["images"] as? [[String: Any]])
        return SpotifyTrack(id: "\(row)-\(uri)", uri: uri, name: name, artist: artists ?? show ?? "",
                            imageURL: smallImage(images), duration: (t["duration_ms"] as? Double ?? 0) / 1000)
    }

    private static func playlist(_ p: [String: Any]) -> SpotifyPlaylist? {
        guard let id = p["id"] as? String, let uri = p["uri"] as? String else { return nil }
        let count = ((p["items"] as? [String: Any]) ?? (p["tracks"] as? [String: Any]))?["total"] as? Int ?? 0
        return SpotifyPlaylist(id: id, uri: uri, name: p["name"] as? String ?? "Untitled",
                               owner: (p["owner"] as? [String: Any])?["display_name"] as? String ?? "",
                               imageURL: smallImage(p["images"] as? [[String: Any]]), count: count)
    }

    /// The smallest image that's still at least 120 px (lists show it at ~40 pt on Retina).
    private static func smallImage(_ images: [[String: Any]]?) -> URL? {
        guard let images, !images.isEmpty else { return nil }
        let sorted = images.sorted { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        let pick = sorted.first { ($0["width"] as? Int ?? 0) >= 120 } ?? sorted.last
        return (pick?["url"] as? String).flatMap(URL.init(string:))
    }

    // MARK: - Token file (Application Support, readable only by you)

    private static var tokenFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notcheee", isDirectory: true)
            .appendingPathComponent("spotify-token.json")
    }

    private static func loadTokens() -> Tokens? {
        guard let data = try? Data(contentsOf: tokenFile) else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    private static func saveTokens(_ t: Tokens) {
        let fm = FileManager.default
        try? fm.createDirectory(at: tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(t) else { return }
        fm.createFile(atPath: tokenFile.path, contents: data, attributes: [.posixPermissions: 0o600])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
    }

    private static func deleteTokens() {
        try? FileManager.default.removeItem(at: tokenFile)
    }

    private static func randomString(_ length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars.randomElement(using: &rng)! })
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private extension String {
    var formEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }
}
