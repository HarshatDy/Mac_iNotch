import AppKit
import SwiftUI
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Drives the Screen Snip flow: the area-selection overlay, the capture itself (ScreenCaptureKit),
/// and the flash. Each snip is saved as a PNG in ~/Pictures/Notcheee Snips and copied to the clipboard.
@MainActor
final class SnipCaptureController {
    private let state: NotchState
    private var overlay: NSPanel?
    private var flash: NSWindow?
    private var keyMonitor: Any?

    init(state: NotchState) {
        self.state = state
    }

    func begin(_ mode: SnipMode, on screen: NSScreen) {
        state.snipError = nil
        // Asks for Screen Recording the first time; macOS shows its own prompt.
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            state.snipError = .permission
            return
        }
        Task {
            switch mode {
            case .area:
                try? await Task.sleep(for: .milliseconds(150))
                state.capturing = true
                showOverlay(on: screen)
            case .window:
                state.capturing = true
                try? await Task.sleep(for: .milliseconds(250))
                await complete(on: screen) { try await SnipGrabber.frontWindow() }
            case .screen:
                state.capturing = true
                try? await Task.sleep(for: .milliseconds(250))
                await complete(on: screen) { try await SnipGrabber.display(screen, rect: nil) }
            }
        }
    }

    /// Grabs the pixels, saves and copies them, then flashes the screen.
    private func complete(on screen: NSScreen, _ grab: () async throws -> CGImage) async {
        do {
            let image = try await grab()
            let url = try SnipStore.save(image)
            SnipStore.copy(url)
            state.finishCapture(file: url, size: CGSize(width: image.width, height: image.height))
            showFlash(on: screen)
        } catch {
            state.capturing = false
            state.snipError = (error as? SnipGrabber.Failure) == .noWindow ? .noWindow : .failed
        }
    }

    private func showOverlay(on screen: NSScreen) {
        let panel = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: SnipOverlayView(
            onDone: { [weak self] rect in self?.finish(rect, on: screen) },
            onCancel: { [weak self] in self?.cancel() }
        ))
        panel.makeKeyAndOrderFront(nil)
        overlay = panel

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }   // Esc
            MainActor.assumeIsolated { self?.cancel() }
            return nil
        }
    }

    private func closeOverlay() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        overlay?.orderOut(nil)
        overlay = nil
        NSCursor.arrow.set()
    }

    private func cancel() {
        closeOverlay()
        state.capturing = false
    }

    private func finish(_ rect: CGRect, on screen: NSScreen) {
        closeOverlay()
        Task {
            // Let the overlay leave the screen before grabbing it.
            try? await Task.sleep(for: .milliseconds(120))
            await complete(on: screen) { try await SnipGrabber.display(screen, rect: rect) }
        }
    }

    /// `nwFlash`: a white full-screen flash fading from 0.85 to 0 over 0.35s.
    private func showFlash(on screen: NSScreen) {
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = .white
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.alphaValue = 0.85
        w.orderFrontRegardless()
        flash = w
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.35
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            w.animator().alphaValue = 0
        } completionHandler: {
            w.orderOut(nil)
        }
    }
}

// MARK: - Capture (ScreenCaptureKit)

enum SnipGrabber {
    enum Failure: Error { case noDisplay, noWindow }

    /// The screen, or `rect` of it (points, top-left origin within the screen), without Notcheee's own windows.
    static func display(_ screen: NSScreen, rect: CGRect?) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first else {
            throw Failure.noDisplay
        }
        let ours = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ours, exceptingWindows: [])
        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        let area = rect ?? CGRect(origin: .zero, size: screen.frame.size)
        if rect != nil { config.sourceRect = area }
        config.width = Int(area.width * scale)
        config.height = Int(area.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// The front window of the app you're using (the notch panel never takes focus, so that's the app behind it).
    static func frontWindow() async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let me = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // CGWindowList is ordered front to back, which SCShareableContent doesn't promise.
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let normal = list.filter { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) != me }
        let pick = normal.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == frontPID } ?? normal.first
        guard let windowID = pick?[kCGWindowNumber as String] as? CGWindowID,
              let window = content.windows.first(where: { $0.windowID == windowID }) else { throw Failure.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

// MARK: - Files and clipboard

enum SnipStore {
    static var folder: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notcheee Snips", isDirectory: true)
    }

    static func save(_ image: CGImage) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        var url = folder.appendingPathComponent("Snip \(f.string(from: Date())).png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("Snip \(f.string(from: Date())) (\(n)).png")
            n += 1
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    /// Puts the image on the clipboard as PNG (and TIFF for apps that only take that).
    @discardableResult
    static func copy(_ url: URL) -> Bool {
        guard let png = try? Data(contentsOf: url) else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSImage(data: png)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.writeObjects([item])
    }

    private static let thumbs = NSCache<NSURL, NSImage>()

    /// A small, cached copy for the Recent row.
    static func thumbnail(_ url: URL) -> NSImage? {
        if let hit = thumbs.object(forKey: url as NSURL) { return hit }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 320,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbs.setObject(img, forKey: url as NSURL)
        return img
    }
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Drag-to-select overlay

private struct SnipOverlayView: View {
    let onDone: (CGRect) -> Void
    let onCancel: () -> Void

    @State private var start: CGPoint?
    @State private var end: CGPoint?

    private var selection: CGRect? {
        guard let a = start, let b = end else { return nil }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if let r = selection {
                    Path { p in
                        p.addRect(CGRect(origin: .zero, size: g.size))
                        p.addRect(r)
                    }
                    .fill(Color.black.opacity(0.32), style: FillStyle(eoFill: true))

                    Rectangle()
                        .stroke(Color.white.opacity(0.85), lineWidth: 1)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)

                    Text("\(Int(r.width)) × \(Int(r.height))")
                        .font(NT.font(11, .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1.5, y: 1)
                        .fixedSize()
                        .frame(width: max(r.width, 1), alignment: .trailing)
                        .offset(x: r.minX, y: r.maxY + 6)
                } else {
                    Color.black.opacity(0.22)
                }

                if start == nil {
                    Text("Drag to select an area · Esc to cancel")
                        .font(NT.font(12, .medium))
                        .foregroundStyle(NT.label)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color(red: 30 / 255, green: 30 / 255, blue: 34 / 255).opacity(0.7)))
                        .background(VisualEffectView(material: .hudWindow).clipShape(Capsule()))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 64)
                        .allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if start == nil { start = v.startLocation }
                    end = v.location
                }
                .onEnded { _ in
                    if let r = selection, r.width > 12, r.height > 12 {
                        onDone(r)
                    } else {
                        start = nil
                        end = nil
                    }
                }
        )
        .onContinuousHover { phase in
            if case .active = phase { NSCursor.crosshair.set() }
        }
    }
}
