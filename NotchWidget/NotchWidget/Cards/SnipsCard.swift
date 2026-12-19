import SwiftUI

/// Screen Snip: capture mode, capture button and the most recent snips. Each capture is saved to
/// ~/Pictures/Notcheee Snips and copied to the clipboard; click a thumbnail to copy it again, drag it
/// into another app, or right-click for more.
struct SnipsCard: View {
    @Environment(NotchState.self) private var state
    @Environment(\.widgetSpan) private var span
    @State private var copied: UUID?

    var body: some View {
        @Bindable var state = state

        Card {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    CardTitle(icon: .viewfinder, color: NT.purple) { Text("Screen Snip") }
                    Segmented(options: [
                        SegOption(value: SnipMode.area, icon: .area, help: "Selected area"),
                        SegOption(value: SnipMode.window, icon: .window, help: "Window"),
                        SegOption(value: SnipMode.screen, icon: .display, help: "Entire screen"),
                    ], value: $state.snipMode)
                    Button { state.capture() } label: { Text("Capture") }
                        .buttonStyle(NButtonStyle(variant: .prom, stretch: true))
                    if let error = state.snipError {
                        SnipErrorNote(error: error)
                    }
                }
                .frame(width: 150)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Recent")
                            .font(NT.font(12, .medium))
                            .foregroundStyle(NT.tertiary)
                        Spacer(minLength: 0)
                        Button { NSWorkspace.shared.open(SnipStore.folder) } label: { Icon(name: .folder, size: 11, stroke: 2) }
                            .buttonStyle(MiniButtonStyle(size: 20))
                            .help("Open the Notcheee Snips folder")
                    }
                    .frame(height: 16)
                    // Two thumbnails per row in a 2-column widget, four when wider; a second row when tall.
                    let perRow = span.cols >= 3 ? 4 : 2
                    let rowCount = span.cols < 3 && span.rows > 1 ? 2 : 1
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(0..<rowCount, id: \.self) { row in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(0..<perRow, id: \.self) { col in
                                    let i = row * perRow + col
                                    if col > 0 { Spacer(minLength: 0) }
                                    if i < state.snips.count {
                                        let snip = state.snips[i]
                                        SnipThumb(snip: snip, copied: copied == snip.id, onCopy: { copy(snip.id) })
                                    } else {
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(NT.fill, lineWidth: 1)
                                            .frame(width: SnipThumb.tw, height: SnipThumb.th)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func copy(_ id: UUID) {
        guard let snip = state.snips.first(where: { $0.id == id }), SnipStore.copy(snip.url) else { return }
        copied = id
        Task {
            try? await Task.sleep(for: .milliseconds(1400))
            if copied == id { copied = nil }
        }
    }
}

private struct SnipThumb: View {
    static let tw: CGFloat = 78, th: CGFloat = 56

    @Environment(NotchState.self) private var state
    let snip: Snip
    let copied: Bool
    let onCopy: () -> Void
    @State private var hovering = false

    var body: some View {
        let k = min(Self.tw / max(1, snip.size.width), Self.th / max(1, snip.size.height))

        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image = SnipStore.thumbnail(snip.url) {
                        Image(nsImage: image).resizable().interpolation(.high)
                    } else {
                        Color.white.opacity(0.06)
                    }
                }
                .frame(width: max(8, snip.size.width * k), height: max(8, snip.size.height * k))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                .frame(width: Self.tw, height: Self.th)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                .contentShape(Rectangle())
                .onTapGesture(perform: onCopy)
                .onDrag { NSItemProvider(contentsOf: snip.url) ?? NSItemProvider() }
                .contextMenu {
                    Button("Copy") { onCopy() }
                    Button("Open") { NSWorkspace.shared.open(snip.url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([snip.url]) }
                    Divider()
                    Button("Move to Trash") { state.deleteSnip(snip.id) }
                }
                .help("\(Int(snip.size.width)) × \(Int(snip.size.height)) · click to copy, drag to use")

                Button { state.deleteSnip(snip.id) } label: { Icon(name: .xmark, size: 10, stroke: 2.4) }
                    .buttonStyle(MiniButtonStyle(size: 18,
                                                 background: Color(red: 60 / 255, green: 60 / 255, blue: 66 / 255).opacity(0.95),
                                                 hoverBackground: Color(red: 80 / 255, green: 80 / 255, blue: 86 / 255)))
                    .help("Move to Trash")
                    .offset(x: 6, y: -6)
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
            }
            .scaleEffect(hovering ? 1.03 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)

            Text(copied ? "Copied" : Fmt.ago(snip.t, state.now))
                .font(NT.font(10.5))
                .foregroundStyle(copied ? NT.green : NT.tertiary)
                .lineLimit(1)
        }
        .frame(width: Self.tw)
    }
}

/// Why the last capture didn't happen, with a way to fix it.
private struct SnipErrorNote: View {
    @Environment(NotchState.self) private var state
    let error: SnipError

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message)
                .font(NT.font(10.5))
                .foregroundStyle(NT.orange)
                .fixedSize(horizontal: false, vertical: true)
            if error == .permission {
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.plain)
                .font(NT.font(10.5, .medium))
                .foregroundStyle(NT.blue)
            }
        }
    }

    private var message: String {
        switch error {
        case .permission: return "Allow Notcheee under Screen & System Audio Recording, then try again."
        case .noWindow:   return "No window to capture."
        case .failed:     return "Couldn’t capture the screen."
        }
    }
}
