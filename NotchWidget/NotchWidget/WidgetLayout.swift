import SwiftUI

// MARK: - Widget catalogue

/// Every widget that can live in the expanded panel (and in the widget basket).
enum WidgetKind: String, Codable, CaseIterable, Identifiable {
    case today, pomodoro, upNext, brainDump, snip, workingOn
    case clock, battery, cpu, memory, network, volume, nowPlaying, microphone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today:      return "Today"
        case .pomodoro:   return "Pomodoro"
        case .upNext:     return "Heads Up"
        case .brainDump:  return "Brain Dump"
        case .snip:       return "Screen Snip"
        case .workingOn:  return "Working On"
        case .clock:      return "Clock"
        case .battery:    return "Battery"
        case .cpu:        return "CPU"
        case .memory:     return "Memory"
        case .network:    return "Network"
        case .volume:     return "Volume"
        case .nowPlaying: return "Now Playing"
        case .microphone: return "Microphone"
        }
    }

    var icon: NIcon {
        switch self {
        case .today:      return .calendar
        case .pomodoro:   return .timer
        case .upNext:     return .bell
        case .brainDump:  return .tray
        case .snip:       return .viewfinder
        case .workingOn:  return .scope
        case .clock:      return .clock
        case .battery:    return .battery
        case .cpu:        return .cpu
        case .memory:     return .memory
        case .network:    return .network
        case .volume:     return .speaker
        case .nowPlaying: return .music
        case .microphone: return .mic
        }
    }

    var color: Color {
        switch self {
        case .today:      return NT.red
        case .pomodoro:   return NT.orange
        case .upNext:     return NT.blue
        case .brainDump:  return NT.teal
        case .snip:       return NT.purple
        case .workingOn:  return NT.teal
        case .clock:      return NT.label
        case .battery:    return NT.green
        case .cpu:        return NT.indigo
        case .memory:     return NT.purple
        case .network:    return NT.blue
        case .volume:     return NT.pink
        case .nowPlaying: return NT.pink
        case .microphone: return NT.orange
        }
    }

    /// Sizes the widget's layout supports, smallest first.
    var sizes: [WidgetSize] {
        switch self {
        case .today:      return [.wide, .full]
        case .pomodoro:   return [.wide, .tall, .large]
        case .upNext:     return [.small, .wide, .tall, .large]
        case .brainDump:  return [.small, .wide, .tall, .large]
        case .snip:       return [.wide, .large, .full]
        case .workingOn:  return [.small, .wide, .tall, .large]
        case .nowPlaying: return [.wide, .large]
        case .clock, .battery, .cpu, .memory, .network, .volume, .microphone:
            return [.small, .wide]
        }
    }

    var defaultSize: WidgetSize { sizes.first ?? .small }
}

/// Grid footprint presets offered in edit mode (auto-grow can make a widget larger than these).
enum WidgetSize: String, Codable, CaseIterable {
    case small, wide, tall, large, full

    var cols: Int {
        switch self {
        case .small, .tall: return 1
        case .wide, .large: return 2
        case .full:         return WidgetLayout.columns
        }
    }

    var rows: Int {
        switch self {
        case .small, .wide, .full: return 1
        case .tall, .large:        return 2
        }
    }

    var label: String {
        switch self {
        case .small: return "Small"
        case .wide:  return "Wide"
        case .tall:  return "Tall"
        case .large: return "Large"
        case .full:  return "Full width"
        }
    }

    var area: Int { cols * rows }
}

struct PlacedWidget: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: WidgetKind
    var size: WidgetSize
}

/// Where a widget ended up on the grid, in cells.
struct WidgetFrame: Identifiable, Equatable {
    let widget: PlacedWidget
    var col: Int, row: Int, cols: Int, rows: Int
    var id: UUID { widget.id }
}

/// The span a widget is currently drawn at, so it can adapt its layout.
struct WidgetSpan: Equatable {
    var cols: Int
    var rows: Int
}

extension EnvironmentValues {
    @Entry var widgetSpan = WidgetSpan(cols: 2, rows: 1)
}

// MARK: - Layout engine

enum WidgetLayout {
    static let columns = 4
    static let rows = 3

    /// Matches the pre-edit-mode panel: Today on top, Pomodoro · Up Next · Brain Dump, then Snip · Working On.
    static let defaults: [PlacedWidget] = [
        PlacedWidget(kind: .today, size: .full),
        PlacedWidget(kind: .pomodoro, size: .wide),
        PlacedWidget(kind: .upNext, size: .small),
        PlacedWidget(kind: .brainDump, size: .small),
        PlacedWidget(kind: .snip, size: .wide),
        PlacedWidget(kind: .workingOn, size: .wide),
    ]

    /// Places widgets in order at the first free spot (reading order). Returns what didn't fit.
    static func pack(_ widgets: [PlacedWidget]) -> (frames: [WidgetFrame], overflow: [PlacedWidget]) {
        var used = Array(repeating: Array(repeating: false, count: columns), count: rows)
        var frames: [WidgetFrame] = []
        var overflow: [PlacedWidget] = []

        for w in widgets {
            let c = min(w.size.cols, columns), r = min(w.size.rows, rows)
            var placed = false
            search: for row in 0...(rows - r) {
                for col in 0...(columns - c) where isFree(used, col, row, c, r) {
                    mark(&used, col, row, c, r)
                    frames.append(WidgetFrame(widget: w, col: col, row: row, cols: c, rows: r))
                    placed = true
                    break search
                }
            }
            if !placed { overflow.append(w) }
        }
        return (frames, overflow)
    }

    static func fits(_ widgets: [PlacedWidget]) -> Bool {
        pack(widgets).overflow.isEmpty
    }

    /// Packs the widgets, then grows them into any empty cells so the panel is always filled.
    static func arrange(_ widgets: [PlacedWidget]) -> [WidgetFrame] {
        var frames = pack(widgets).frames
        guard !frames.isEmpty else { return [] }
        var used = Array(repeating: Array(repeating: false, count: columns), count: rows)
        for f in frames { mark(&used, f.col, f.row, f.cols, f.rows) }

        // One step per widget per pass (right, down, left, up) keeps the growth fair.
        var changed = true
        while changed {
            changed = false
            for i in frames.indices {
                var f = frames[i]
                if f.col + f.cols < columns, isFree(used, f.col + f.cols, f.row, 1, f.rows) {
                    mark(&used, f.col + f.cols, f.row, 1, f.rows); f.cols += 1; changed = true
                } else if f.row + f.rows < rows, isFree(used, f.col, f.row + f.rows, f.cols, 1) {
                    mark(&used, f.col, f.row + f.rows, f.cols, 1); f.rows += 1; changed = true
                } else if f.col > 0, isFree(used, f.col - 1, f.row, 1, f.rows) {
                    mark(&used, f.col - 1, f.row, 1, f.rows); f.col -= 1; f.cols += 1; changed = true
                } else if f.row > 0, isFree(used, f.col, f.row - 1, f.cols, 1) {
                    mark(&used, f.col, f.row - 1, f.cols, 1); f.row -= 1; f.rows += 1; changed = true
                }
                frames[i] = f
            }
        }
        return frames
    }

    /// The size to add `kind` at: its first supported size that still fits, or nil if there's no room.
    static func sizeToAdd(_ kind: WidgetKind, to widgets: [PlacedWidget]) -> WidgetSize? {
        kind.sizes.first { fits(widgets + [PlacedWidget(kind: kind, size: $0)]) }
    }

    private static func isFree(_ used: [[Bool]], _ col: Int, _ row: Int, _ c: Int, _ r: Int) -> Bool {
        guard col >= 0, row >= 0, col + c <= columns, row + r <= rows else { return false }
        for y in row..<(row + r) {
            for x in col..<(col + c) where used[y][x] { return false }
        }
        return true
    }

    private static func mark(_ used: inout [[Bool]], _ col: Int, _ row: Int, _ c: Int, _ r: Int) {
        for y in row..<(row + r) {
            for x in col..<(col + c) { used[y][x] = true }
        }
    }
}
