import SwiftUI
import UniformTypeIdentifiers

// MARK: - Grid of widgets filling the expanded panel

/// Cell geometry of the grid.
struct GridMetrics {
    let cw: CGFloat, rh: CGFloat, gap: CGFloat

    init(_ size: CGSize, gap: CGFloat) {
        self.gap = gap
        cw = (size.width - gap * CGFloat(WidgetLayout.columns - 1)) / CGFloat(WidgetLayout.columns)
        rh = (size.height - gap * CGFloat(WidgetLayout.rows - 1)) / CGFloat(WidgetLayout.rows)
    }

    func rect(_ col: Int, _ row: Int, _ cols: Int, _ rows: Int) -> CGRect {
        CGRect(x: CGFloat(col) * (cw + gap), y: CGFloat(row) * (rh + gap),
               width: cw * CGFloat(cols) + gap * CGFloat(cols - 1),
               height: rh * CGFloat(rows) + gap * CGFloat(rows - 1))
    }

    func rect(_ f: WidgetFrame) -> CGRect { rect(f.col, f.row, f.cols, f.rows) }

    /// The top-left cell nearest to a point, keeping a `cols`×`rows` widget on the grid.
    func cell(near p: CGPoint, cols: Int, rows: Int) -> Cell {
        let c = Int((p.x / (cw + gap)).rounded()), r = Int((p.y / (rh + gap)).rounded())
        return Cell(col: min(max(c, 0), WidgetLayout.columns - cols), row: min(max(r, 0), WidgetLayout.rows - rows))
    }

    /// How many cells a width and height span (fractional).
    func span(width: CGFloat, height: CGFloat) -> (cols: Double, rows: Double) {
        (Double((width + gap) / (cw + gap)), Double((height + gap) / (rh + gap)))
    }
}

struct WidgetGrid: View {
    @Environment(NotchState.self) private var state
    static let gap: CGFloat = 12
    static let space = "widgetGrid"
    /// Springy settle used for moves, resizes and adds (close to the iOS home screen feel).
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.76)

    /// A widget being dragged to a new spot.
    private struct Moving {
        var id: UUID
        var offset: CGSize
        var target: Cell
        var valid: Bool
        /// The layout if dropped here (others moved out of the way), shown live.
        var preview: [PlacedWidget]?
    }

    /// A widget whose corner is being pulled.
    private struct Resizing {
        var id: UUID
        var pull: CGSize
        var size: WidgetSize
        var preview: [PlacedWidget]?
    }

    @State private var moving: Moving?
    @State private var resizing: Resizing?

    var body: some View {
        let base = WidgetLayout.place(state.widgets).frames
        let frames = (moving?.preview ?? resizing?.preview).map { WidgetLayout.place($0).frames } ?? base
        let busy = moving != nil || resizing != nil
        let free = busy ? [] : WidgetLayout.freeCells(base)

        GeometryReader { g in
            let m = GridMetrics(g.size, gap: Self.gap)

            ZStack(alignment: .topLeading) {
                ForEach(free, id: \.self) { cell in
                    let r = m.rect(cell.col, cell.row, 1, 1)
                    AddSpot(cell: cell)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }

                // Where the dragged widget will land.
                if let moving, let w = base.first(where: { $0.id == moving.id }) {
                    let r = m.rect(moving.target.col, moving.target.row, w.cols, w.rows)
                    RoundedRectangle(cornerRadius: 18)
                        .fill((moving.valid ? Color.white : NT.red).opacity(0.07))
                        .overlay(RoundedRectangle(cornerRadius: 18)
                            .strokeBorder((moving.valid ? Color.white : NT.red).opacity(0.45),
                                          style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .animation(Self.spring, value: moving.target)
                }

                ForEach(frames) { f in
                    let home = base.first { $0.id == f.id } ?? f
                    let isMoving = moving?.id == f.id
                    let isResizing = resizing?.id == f.id
                    let r = rect(for: f, home: home, m: m, isMoving: isMoving, isResizing: isResizing)

                    WidgetCell(frame: f, lifted: isMoving, resizing: isResizing,
                               onMove: { drag(home, $0, m) },
                               onMoveEnd: { endDrag() },
                               onResize: { pull(home, $0, m) },
                               onResizeEnd: { endPull() })
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                        .zIndex(isMoving || isResizing ? 10 : 0)
                        // The dragged widget tracks the pointer exactly; everything else springs.
                        .transaction { if isMoving { $0.animation = nil } }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .coordinateSpace(.named(Self.space))
            .animation(Self.spring, value: frames)
            .animation(.easeOut(duration: 0.2), value: free)
        }
    }

    private func rect(for f: WidgetFrame, home: WidgetFrame, m: GridMetrics, isMoving: Bool, isResizing: Bool) -> CGRect {
        if isMoving, let moving {
            return m.rect(home).offsetBy(dx: moving.offset.width, dy: moving.offset.height)
        }
        var r = m.rect(f)
        if isResizing, let resizing {
            // A little rubber-band give toward the pointer on top of the snapped size.
            let raw = m.rect(home)
            r.size.width += (raw.width + resizing.pull.width - r.width) * 0.12
            r.size.height += (raw.height + resizing.pull.height - r.height) * 0.12
            r.size.width = max(r.size.width, m.cw * 0.8)
            r.size.height = max(r.size.height, m.rh * 0.8)
        }
        return r
    }

    // MARK: Move

    private func drag(_ home: WidgetFrame, _ t: CGSize, _ m: GridMetrics) {
        let hr = m.rect(home)
        let target = m.cell(near: CGPoint(x: hr.minX + t.width, y: hr.minY + t.height), cols: home.cols, rows: home.rows)
        let homeCell = Cell(col: home.col, row: home.row)
        var mv = moving ?? Moving(id: home.id, offset: .zero, target: homeCell, valid: true, preview: nil)
        mv.offset = t
        if moving == nil || target != mv.target {
            mv.target = target
            if target == homeCell {
                mv.valid = true
                mv.preview = nil
            } else {
                mv.preview = WidgetLayout.apply(state.widgets, home.id, at: target, size: home.widget.size)
                mv.valid = mv.preview != nil
            }
        }
        moving = mv
    }

    private func endDrag() {
        guard let mv = moving else { return }
        withAnimation(Self.spring) {
            if mv.valid, mv.preview != nil { state.moveWidget(mv.id, to: mv.target) }
            moving = nil
        }
    }

    // MARK: Resize

    /// Snaps to the widget's supported size closest to where the corner is, among those that fit.
    private func pull(_ home: WidgetFrame, _ t: CGSize, _ m: GridMetrics) {
        let hr = m.rect(home)
        let want = m.span(width: hr.width + t.width, height: hr.height + t.height)
        let at = Cell(col: home.col, row: home.row)
        var best: (size: WidgetSize, layout: [PlacedWidget]?, d: Double)?
        for size in home.widget.kind.sizes {
            let layout: [PlacedWidget]?
            if size == home.widget.size { layout = nil } else {
                guard let next = WidgetLayout.apply(state.widgets, home.id, at: at, size: size) else { continue }
                layout = next
            }
            let d = abs(Double(size.cols) - want.cols) + abs(Double(size.rows) - want.rows)
            if best == nil || d < best!.d - 0.05 { best = (size, layout, d) }
        }
        guard let best else { return }
        resizing = Resizing(id: home.id, pull: t, size: best.size, preview: best.layout)
    }

    private func endPull() {
        guard let rs = resizing else { return }
        withAnimation(Self.spring) {
            if rs.preview != nil { state.resizeWidget(rs.id, to: rs.size) }
            resizing = nil
        }
    }
}

// MARK: - One widget, with edit-mode controls

private struct WidgetCell: View {
    @Environment(NotchState.self) private var state
    let frame: WidgetFrame
    let lifted: Bool
    let resizing: Bool
    var onMove: (CGSize) -> Void
    var onMoveEnd: () -> Void
    var onResize: (CGSize) -> Void
    var onResizeEnd: () -> Void

    var body: some View {
        let editing = state.editingWidgets
        WidgetContent(widget: frame.widget)
            .environment(\.widgetSpan, WidgetSpan(cols: frame.cols, rows: frame.rows))
            .allowsHitTesting(!editing)
            .overlay {
                if editing {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(Color.white.opacity(lifted || resizing ? 0.5 : 0.22), lineWidth: 1)
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                }
            }
            .overlay(alignment: .topTrailing) {
                if resizing {
                    Text("\(frame.widget.size.label) · \(frame.cols)×\(frame.rows)")
                        .font(NT.font(10.5, .semibold))
                        .foregroundStyle(NT.label)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Color.black.opacity(0.7)))
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if editing && !lifted {
                    Button { withAnimation(WidgetGrid.spring) { state.removeWidget(frame.widget.id) } } label: {
                        Icon(name: .minus, size: 11, stroke: 2.6)
                    }
                    .buttonStyle(MiniButtonStyle(size: 20, background: NT.red, hoverBackground: Color(hex: 0xFF6961)))
                    .help("Remove \(frame.widget.launcher?.name ?? frame.widget.kind.title)")
                    .offset(x: -6, y: -6)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if editing && !lifted && frame.widget.kind.sizes.count > 1 {
                    ResizeHandle()
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(WidgetGrid.space))
                            .onChanged { onResize($0.translation) }
                            .onEnded { _ in onResizeEnd() })
                        .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            .scaleEffect(lifted ? 1.04 : 1)
            .shadow(color: .black.opacity(lifted || resizing ? 0.55 : 0), radius: lifted ? 22 : 12, y: lifted ? 10 : 4)
            .animation(.spring(response: 0.28, dampingFraction: 0.7), value: lifted)
            .modifier(Jiggle(active: editing && !lifted && !resizing, seed: frame.widget.id.hashValue))
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named(WidgetGrid.space))
                        .onChanged { onMove($0.translation) }
                        .onEnded { _ in onMoveEnd() },
                     including: editing ? .all : .subviews)
            .contextMenu {
                if editing { SizeItems(widget: frame.widget) }
            }
    }
}

/// Sizes as menu items (right-click in edit mode), with ones that won't fit disabled.
private struct SizeItems: View {
    @Environment(NotchState.self) private var state
    let widget: PlacedWidget

    var body: some View {
        ForEach(widget.kind.sizes, id: \.self) { size in
            Button {
                withAnimation(WidgetGrid.spring) { state.resizeWidget(widget.id, to: size) }
            } label: {
                if size == widget.size {
                    Label("\(size.label)  (\(size.cols)×\(size.rows))", systemImage: "checkmark")
                } else {
                    Text("\(size.label)  (\(size.cols)×\(size.rows))")
                }
            }
            .disabled(size != widget.size && !state.canResize(widget.id, to: size))
        }
    }
}

/// The curved corner grip at the bottom-right of a widget, like iOS widget resizing.
private struct ResizeHandle: View {
    @State private var hover = false

    var body: some View {
        CornerArc()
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
private struct CornerArc: Shape {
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

/// Gentle wobble while editing, like the iOS home screen.
private struct Jiggle: ViewModifier {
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


// MARK: - Empty spot: add a widget, app, file/folder or Shortcut

private struct AddSpot: View {
    @Environment(NotchState.self) private var state
    let cell: Cell
    @State private var hover = false
    private let shortcuts = ShortcutsCatalog.shared

    var body: some View {
        let frames = WidgetLayout.place(state.widgets).frames
        let kinds = WidgetKind.basket
            .filter { k in !state.widgets.contains { $0.kind == k } }
            .compactMap { k in WidgetLayout.fit(k, covering: cell, in: frames).map { (kind: k, size: $0.size) } }
        let editing = state.editingWidgets

        Menu {
            if !kinds.isEmpty {
                Section("Widgets") {
                    ForEach(kinds, id: \.kind) { item in
                        Button {
                            withAnimation(WidgetGrid.spring) { state.addWidget(item.kind, at: cell) }
                        } label: {
                            Label("\(item.kind.title)  ·  \(item.size.label)", systemImage: item.kind.icon.symbol)
                        }
                    }
                }
            }
            Section("Shortcuts") {
                Button { pick(apps: true) } label: { Label("App…", systemImage: "app.badge") }
                Button { pick(apps: false) } label: { Label("File or Folder…", systemImage: "folder") }
                Menu {
                    if shortcuts.names.isEmpty {
                        Text(shortcuts.loaded ? "No Shortcuts found" : "Loading…")
                    }
                    ForEach(shortcuts.names, id: \.self) { name in
                        Button(name) {
                            withAnimation(WidgetGrid.spring) {
                                state.addLauncher(Launcher(kind: .shortcut, name: name), at: cell)
                            }
                        }
                    }
                } label: {
                    Label("Run a Shortcut", systemImage: "square.stack.3d.up")
                }
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.white.opacity(hover ? 0.06 : 0.02))
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Color.white.opacity(hover ? 0.3 : editing ? 0.18 : 0.09),
                                  style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                Icon(name: .plus, size: 15, color: Color.white.opacity(hover ? 0.95 : editing ? 0.6 : 0.35), stroke: 2.4)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(hover ? 0.16 : 0.07)))
                    .scaleEffect(hover ? 1.1 : 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 18))
            .animation(.spring(response: 0.25, dampingFraction: 0.75), value: hover)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hover = $0 }
        .onAppear { shortcuts.loadIfNeeded() }
        .help("Add a widget, app, file or Shortcut here")
    }

    /// Opens a file chooser after the menu has closed.
    private func pick(apps: Bool) {
        let cell = cell
        DispatchQueue.main.async {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = false
            panel.canChooseFiles = true
            panel.canChooseDirectories = !apps
            panel.prompt = "Add"
            if apps {
                panel.allowedContentTypes = [.application]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                panel.message = "Choose an app to open from the notch"
            } else {
                panel.message = "Choose a file or folder to open from the notch"
            }
            NSApp.activate()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            withAnimation(WidgetGrid.spring) {
                NotchState.shared.addLauncher(Launcher(kind: apps ? .app : .file, name: name, path: url.path), at: cell)
            }
        }
    }
}

/// Names from the Shortcuts app (`shortcuts list`), read once in the background.
@MainActor @Observable
final class ShortcutsCatalog {
    static let shared = ShortcutsCatalog()
    private(set) var names: [String] = []
    private(set) var loaded = false
    private var loading = false

    func loadIfNeeded() {
        guard !loaded, !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["list"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            var list: [String] = []
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                list = String(decoding: data, as: UTF8.self)
                    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            }
            let found = list
            await MainActor.run {
                let catalog = ShortcutsCatalog.shared
                catalog.names = found
                catalog.loaded = true
                catalog.loading = false
            }
        }
    }
}

// MARK: - Shortcut tile (app, file/folder, Shortcut)

struct LauncherWidget: View {
    let launcher: Launcher?
    @Environment(\.widgetSpan) private var span
    @State private var hover = false
    @State private var failed = false

    var body: some View {
        Button(action: open) {
            Group {
                if span.cols > 1 {
                    HStack(spacing: 14) {
                        icon(46)
                        VStack(alignment: .leading, spacing: 3) {
                            title
                            Text(detail)
                                .font(NT.font(11))
                                .foregroundStyle(failed ? NT.red : NT.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 9) {
                        icon(span.rows > 1 ? 64 : 44)
                        title.multilineTextAlignment(.center)
                    }
                    .padding(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(hover ? 0.09 : 0.055)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 18))
            .scaleEffect(hover ? 1.015 : 1)
            .animation(.easeOut(duration: 0.15), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(launcher.map { "Open \($0.name)" } ?? "")
    }

    private var title: some View {
        Text(launcher?.name ?? "Shortcut")
            .font(NT.font(12.5, .semibold))
            .foregroundStyle(NT.label)
            .lineLimit(2)
    }

    private var detail: String {
        guard let launcher else { return "" }
        if failed { return "Couldn’t open" }
        switch launcher.kind {
        case .app:      return "App"
        case .shortcut: return "Run Shortcut"
        case .file:     return (launcher.path as NSString?)?.abbreviatingWithTildeInPath ?? "File"
        }
    }

    @ViewBuilder
    private func icon(_ side: CGFloat) -> some View {
        if let path = launcher?.path, launcher?.kind != .shortcut {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .interpolation(.high)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
        } else {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: side * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: side * 0.24)
                    .fill(LinearGradient(colors: [Color(hex: 0xFF5E8E), Color(hex: 0x6C5CE7)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
                .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
        }
    }

    private func open() {
        guard let launcher else { return }
        switch launcher.kind {
        case .app, .file:
            guard let path = launcher.path, FileManager.default.fileExists(atPath: path) else { failed = true; return }
            failed = false
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        case .shortcut:
            failed = false
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            p.arguments = ["run", launcher.name]
            do { try p.run() } catch { failed = true }
        }
    }
}

// MARK: - Widget registry

struct WidgetContent: View {
    let widget: PlacedWidget

    var body: some View {
        switch widget.kind {
        case .today:      DayStripCard()
        case .pomodoro:   FocusCard()
        case .upNext:     RemindersCard()
        case .brainDump:  InboxCard()
        case .snip:       SnipsCard()
        case .workingOn:  WorkCard()
        case .clock:      ClockWidget()
        case .battery:    BatteryWidget()
        case .keyboardLight: KeyboardLightWidget()
        case .display:    DisplayBrightnessWidget()
        case .calendar:   MonthCalendarWidget()
        case .storage:    StorageWidget()
        case .network:    NetworkWidget()
        case .volume:     VolumeWidget()
        case .nowPlaying: NowPlayingWidget()
        case .microphone: MicrophoneWidget()
        case .launcher:   LauncherWidget(launcher: widget.launcher)
        }
    }
}

// MARK: - Basket (edit mode)

struct WidgetBasket: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        let available = WidgetKind.basket.filter { k in !state.widgets.contains { $0.kind == k } }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(name: .grid, size: 13, color: NT.blue, stroke: 2)
                Text("Widget Basket")
                    .font(NT.font(12, .semibold))
                    .foregroundStyle(NT.secondary)
                Text("Click to add · drag to move · pull the corner to resize · + in empty spots")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Btn(variant: .glass, small: true, title: "Reset") { state.resetWidgets() }
                    .help("Restore the default layout")
                Btn(variant: .prom, small: true, title: "Done") { state.toggleEditing() }
            }

            if available.isEmpty {
                Text("Every widget is on the panel.")
                    .font(NT.font(12))
                    .foregroundStyle(NT.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(RoundedRectangle(cornerRadius: 14).strokeBorder(NT.fill, style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(available) { BasketTile(kind: $0) }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
    }
}

private struct BasketTile: View {
    @Environment(NotchState.self) private var state
    let kind: WidgetKind
    @State private var hovering = false

    var body: some View {
        let size = WidgetLayout.fit(kind, covering: nil, in: WidgetLayout.place(state.widgets).frames)?.size
        Button { withAnimation(WidgetGrid.spring) { state.addWidget(kind) } } label: {
            HStack(spacing: 9) {
                Icon(name: kind.icon, size: 16, color: kind.color, stroke: 2)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 9).fill(kind.color.opacity(0.16)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title)
                        .font(NT.font(12, .semibold))
                        .foregroundStyle(NT.label)
                    Text(size == nil ? "No room — shrink or remove one"
                                     : kind.sizes.map(\.label).joined(separator: " · "))
                        .font(NT.font(10.5))
                        .foregroundStyle(size == nil ? NT.yellow : NT.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Icon(name: .plus, size: 12, stroke: 2.4)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(size == nil ? NT.fill : NT.blue))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .frame(width: 214, height: 56)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(hovering && size != nil ? 0.09 : 0.055)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(size == nil)
        .opacity(size == nil ? 0.55 : 1)
        .help(size.map { "Add \(kind.title) (\($0.label))" } ?? "No room — make a widget smaller or remove one")
        .onHover { hovering = $0 }
    }
}
