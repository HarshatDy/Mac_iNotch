import SwiftUI

// MARK: - Grid of widgets filling the expanded panel

struct WidgetGrid: View {
    @Environment(NotchState.self) private var state
    static let gap: CGFloat = 12

    var body: some View {
        let frames = WidgetLayout.arrange(state.widgets)
        GeometryReader { g in
            let gap = Self.gap
            let cw = (g.size.width - gap * CGFloat(WidgetLayout.columns - 1)) / CGFloat(WidgetLayout.columns)
            let rh = (g.size.height - gap * CGFloat(WidgetLayout.rows - 1)) / CGFloat(WidgetLayout.rows)

            ZStack(alignment: .topLeading) {
                if frames.isEmpty {
                    EmptyGrid()
                        .frame(width: g.size.width, height: g.size.height)
                }
                ForEach(frames) { f in
                    WidgetCell(frame: f)
                        .frame(width: cw * CGFloat(f.cols) + gap * CGFloat(f.cols - 1),
                               height: rh * CGFloat(f.rows) + gap * CGFloat(f.rows - 1))
                        .offset(x: CGFloat(f.col) * (cw + gap), y: CGFloat(f.row) * (rh + gap))
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(NT.ease(0.35), value: frames)
        }
    }
}

private struct EmptyGrid: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        VStack(spacing: 10) {
            Icon(name: .grid, size: 26, color: NT.tertiary, stroke: 1.8)
            Text("No widgets")
                .font(NT.font(13, .semibold))
                .foregroundStyle(NT.secondary)
            if !state.editingWidgets {
                Btn(variant: .prom, small: true, title: "Add Widgets") { state.toggleEditing() }
            } else {
                Text("Add some from the basket below.")
                    .font(NT.font(11))
                    .foregroundStyle(NT.tertiary)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(NT.fill, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .padding(-40)
        )
    }
}

// MARK: - One widget, with edit-mode controls

private struct WidgetCell: View {
    @Environment(NotchState.self) private var state
    let frame: WidgetFrame
    @State private var dropTargeted = false

    var body: some View {
        let editing = state.editingWidgets
        WidgetContent(kind: frame.widget.kind)
            .environment(\.widgetSpan, WidgetSpan(cols: frame.cols, rows: frame.rows))
            .allowsHitTesting(!editing)
            .opacity(editing ? 0.8 : 1)
            .overlay {
                if editing {
                    RoundedRectangle(cornerRadius: 18)
                        .strokeBorder(dropTargeted ? NT.blue : Color.white.opacity(0.28),
                                      style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1, dash: dropTargeted ? [] : [5, 4]))
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                }
            }
            .overlay(alignment: .topLeading) {
                if editing {
                    Button { state.removeWidget(frame.widget.id) } label: { Icon(name: .minus, size: 11, stroke: 2.6) }
                        .buttonStyle(MiniButtonStyle(size: 20, background: NT.red, hoverBackground: Color(hex: 0xFF6961)))
                        .help("Remove \(frame.widget.kind.title)")
                        .offset(x: -6, y: -6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if editing {
                    SizeMenu(widget: frame.widget)
                        .padding(8)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .overlay(alignment: .center) {
                if editing {
                    VStack(spacing: 3) {
                        Icon(name: frame.widget.kind.icon, size: 18, color: frame.widget.kind.color, stroke: 2)
                        Text(frame.widget.kind.title)
                            .font(NT.font(12, .semibold))
                            .foregroundStyle(NT.label)
                        Text(sizeLabel)
                            .font(NT.font(10.5))
                            .foregroundStyle(NT.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.55)))
                    .allowsHitTesting(false)
                }
            }
            .modifier(Jiggle(active: editing, seed: frame.widget.id.hashValue))
            .modifier(EditDrag(enabled: editing, widget: frame.widget))
            .dropDestination(for: String.self) { items, _ in
                guard editing, let raw = items.first, let id = UUID(uuidString: raw) else { return false }
                state.moveWidget(id, to: frame.widget.id)
                return true
            } isTargeted: { dropTargeted = editing && $0 }
    }

    private var sizeLabel: String {
        let preset = frame.widget.size.label
        let grown = frame.cols != frame.widget.size.cols || frame.rows != frame.widget.size.rows
        return grown ? "\(preset) · stretched to fill" : preset
    }
}

/// Resize menu: the widget's supported sizes, with ones that won't fit disabled.
private struct SizeMenu: View {
    @Environment(NotchState.self) private var state
    let widget: PlacedWidget

    var body: some View {
        Menu {
            ForEach(widget.kind.sizes, id: \.self) { size in
                Button {
                    state.resizeWidget(widget.id, to: size)
                } label: {
                    if size == widget.size {
                        Label("\(size.label)  (\(size.cols)×\(size.rows))", systemImage: "checkmark")
                    } else {
                        Text("\(size.label)  (\(size.cols)×\(size.rows))")
                    }
                }
                .disabled(size != widget.size && !state.canResize(widget.id, to: size))
            }
        } label: {
            Icon(name: .resize, size: 11, stroke: 2.2)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(0.22)))
                .foregroundStyle(Color.white.opacity(0.9))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Resize")
    }
}

/// Widgets can only be picked up while editing, so normal drags (e.g. the volume slider) still work.
private struct EditDrag: ViewModifier {
    let enabled: Bool
    let widget: PlacedWidget

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(widget.id.uuidString) {
                Label(widget.kind.title, systemImage: widget.kind.icon.symbol)
                    .font(NT.font(12, .semibold))
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
            }
        } else {
            content
        }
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

// MARK: - Widget registry

struct WidgetContent: View {
    let kind: WidgetKind

    var body: some View {
        switch kind {
        case .today:      DayStripCard()
        case .pomodoro:   FocusCard()
        case .upNext:     RemindersCard()
        case .brainDump:  InboxCard()
        case .snip:       SnipsCard()
        case .workingOn:  WorkCard()
        case .clock:      ClockWidget()
        case .battery:    BatteryWidget()
        case .cpu:        CPUWidget()
        case .memory:     MemoryWidget()
        case .network:    NetworkWidget()
        case .volume:     VolumeWidget()
        case .nowPlaying: NowPlayingWidget()
        case .microphone: MicrophoneWidget()
        }
    }
}

// MARK: - Basket (edit mode)

struct WidgetBasket: View {
    @Environment(NotchState.self) private var state

    var body: some View {
        let available = WidgetKind.allCases.filter { k in !state.widgets.contains { $0.kind == k } }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Icon(name: .grid, size: 13, color: NT.blue, stroke: 2)
                Text("Widget Basket")
                    .font(NT.font(12, .semibold))
                    .foregroundStyle(NT.secondary)
                Text("Click to add · drag widgets to rearrange · ⤢ to resize")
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
        let size = WidgetLayout.sizeToAdd(kind, to: state.widgets)
        Button { state.addWidget(kind) } label: {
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
