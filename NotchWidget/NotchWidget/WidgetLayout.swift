import SwiftUI

// MARK: - Widget catalogue

/// Every widget that can live in the expanded panel (and in the widget basket).
enum WidgetKind: String, Codable, CaseIterable, Identifiable {
    case today, pomodoro, upNext, brainDump, snip, workingOn
    case clock, battery, network, volume, nowPlaying, microphone
    case keyboardLight, display, calendar, storage
    /// An app, file/folder or Shortcut, added from a "+" in an empty spot (there can be many).
    case launcher

    var id: String { rawValue }

    /// Widgets offered in the basket: one of each. Launchers come from the "+" spots instead.
    static var basket: [WidgetKind] { allCases.filter { $0 != .launcher } }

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
        case .keyboardLight: return "Keyboard Light"
        case .display:    return "Display"
        case .calendar:   return "Calendar"
        case .storage:    return "Storage"
        case .network:    return "Network"
        case .volume:     return "Volume"
        case .nowPlaying: return "Now Playing"
        case .microphone: return "Microphone"
        case .launcher:   return "Shortcut"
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
        case .keyboardLight: return .keyboardLight
        case .display:    return .sun
        case .calendar:   return .calendar
        case .storage:    return .disk
        case .network:    return .network
        case .volume:     return .speaker
        case .nowPlaying: return .music
        case .microphone: return .mic
        case .launcher:   return .launch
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
        case .keyboardLight: return NT.yellow
        case .display:    return NT.orange
        case .calendar:   return NT.red
        case .storage:    return NT.indigo
        case .network:    return NT.blue
        case .volume:     return NT.pink
        case .nowPlaying: return NT.pink
        case .microphone: return NT.orange
        case .launcher:   return NT.blue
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
        case .clock, .battery, .network, .volume, .microphone, .launcher,
             .keyboardLight, .display, .storage:
            return [.small, .wide]
        case .calendar:   return [.small, .wide, .large]
        }
    }

    var defaultSize: WidgetSize { sizes.first ?? .small }
}

/// Grid footprint presets. A widget is always drawn at exactly its size.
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
    /// Top-left cell. nil (older saves) means "first free spot", fixed in place on load.
    var col: Int?
    var row: Int?
    /// What a `.launcher` opens.
    var launcher: Launcher?
}

/// An app, file or folder, or a Shortcut from the Shortcuts app.
struct Launcher: Codable, Equatable {
    enum Kind: String, Codable { case app, file, shortcut }
    var kind: Kind
    var name: String
    /// File path for apps and files/folders.
    var path: String?
}

/// A grid cell.
struct Cell: Hashable {
    var col: Int, row: Int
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

    /// Places each widget at its own cell when that's free, then any without a spot (or whose spot is
    /// taken) at the first free spot in reading order. Widgets keep their size; nothing is stretched.
    static func place(_ widgets: [PlacedWidget]) -> (frames: [WidgetFrame], overflow: [PlacedWidget]) {
        var used = emptyGrid()
        var frames: [WidgetFrame] = []
        var overflow: [PlacedWidget] = []
        var unplaced: [PlacedWidget] = []

        for w in widgets {
            let c = min(w.size.cols, columns), r = min(w.size.rows, rows)
            if let col = w.col, let row = w.row, isFree(used, col, row, c, r) {
                mark(&used, col, row, c, r)
                frames.append(WidgetFrame(widget: w, col: col, row: row, cols: c, rows: r))
            } else {
                unplaced.append(w)
            }
        }
        for w in unplaced {
            let c = min(w.size.cols, columns), r = min(w.size.rows, rows)
            if let spot = firstFree(used, c, r) {
                mark(&used, spot.col, spot.row, c, r)
                frames.append(WidgetFrame(widget: w, col: spot.col, row: spot.row, cols: c, rows: r))
            } else {
                overflow.append(w)
            }
        }
        return (frames, overflow)
    }

    /// Reads a saved layout, skipping widgets that no longer exist (e.g. the removed CPU and Memory).
    static func decode(_ data: Data?) -> [PlacedWidget]? {
        struct Lossy: Decodable {
            let widget: PlacedWidget?
            init(from decoder: Decoder) throws { widget = try? PlacedWidget(from: decoder) }
        }
        guard let data, let list = try? JSONDecoder().decode([Lossy].self, from: data) else { return nil }
        return list.compactMap(\.widget)
    }

    /// Writes every widget's current spot into it, so the layout stays put from now on.
    static func pinned(_ widgets: [PlacedWidget]) -> [PlacedWidget] {
        let spots = Dictionary(uniqueKeysWithValues: place(widgets).frames.map { ($0.id, Cell(col: $0.col, row: $0.row)) })
        return widgets.map { w in
            var w = w
            w.col = spots[w.id]?.col
            w.row = spots[w.id]?.row
            return w
        }
    }

    /// Cells no widget covers, in reading order.
    static func freeCells(_ frames: [WidgetFrame]) -> [Cell] {
        var used = emptyGrid()
        for f in frames { mark(&used, f.col, f.row, f.cols, f.rows) }
        return (0..<rows).flatMap { r in (0..<columns).compactMap { c in used[r][c] ? nil : Cell(col: c, row: r) } }
    }

    /// Puts widget `id` at `cell` with `size`. Widgets in the way are moved: the first one to where the
    /// dragged widget was (a swap), the rest to the first free spots. nil if it can't all fit.
    static func apply(_ widgets: [PlacedWidget], _ id: UUID, at cell: Cell, size: WidgetSize) -> [PlacedWidget]? {
        guard let i = widgets.firstIndex(where: { $0.id == id }),
              cell.col >= 0, cell.row >= 0,
              cell.col + size.cols <= columns, cell.row + size.rows <= rows else { return nil }
        let frames = place(widgets).frames
        let old = frames.first { $0.id == id }
        var moved = widgets[i]
        moved.col = cell.col; moved.row = cell.row; moved.size = size

        var others: [PlacedWidget] = []
        var displaced: [PlacedWidget] = []
        for f in frames where f.id != id {
            var w = f.widget
            w.col = f.col; w.row = f.row
            let hit = f.col < cell.col + size.cols && cell.col < f.col + f.cols
                   && f.row < cell.row + size.rows && cell.row < f.row + f.rows
            if hit { w.col = nil; w.row = nil; displaced.append(w) } else { others.append(w) }
        }
        if let old, !displaced.isEmpty { displaced[0].col = old.col; displaced[0].row = old.row }

        let result = place([moved] + others + displaced)
        guard result.overflow.isEmpty,
              let placedSelf = result.frames.first(where: { $0.id == id }),
              placedSelf.col == cell.col, placedSelf.row == cell.row else { return nil }
        // Keep the saved order as it was; only the positions change.
        let spots = Dictionary(uniqueKeysWithValues: result.frames.map { ($0.id, $0) })
        return widgets.map { w in
            var w = w.id == id ? moved : w
            w.col = spots[w.id]?.col; w.row = spots[w.id]?.row
            return w
        }
    }

    /// Where a new widget of `size` can go: covering `cell` (preferring it as the top-left corner),
    /// or anywhere free when `cell` is nil. Never moves other widgets.
    static func spot(for size: WidgetSize, covering cell: Cell?, in frames: [WidgetFrame]) -> Cell? {
        var used = emptyGrid()
        for f in frames { mark(&used, f.col, f.row, f.cols, f.rows) }
        guard let cell else { return firstFree(used, size.cols, size.rows) }
        for dr in 0..<size.rows {
            for dc in 0..<size.cols {
                let c = cell.col - dc, r = cell.row - dr
                if isFree(used, c, r, size.cols, size.rows) { return Cell(col: c, row: r) }
            }
        }
        return nil
    }

    /// The smallest supported size of `kind` that fits (covering `cell` if given), and where.
    static func fit(_ kind: WidgetKind, covering cell: Cell?, in frames: [WidgetFrame]) -> (size: WidgetSize, at: Cell)? {
        for size in kind.sizes {
            if let at = spot(for: size, covering: cell, in: frames) { return (size, at) }
        }
        return nil
    }

    private static func emptyGrid() -> [[Bool]] {
        Array(repeating: Array(repeating: false, count: columns), count: rows)
    }

    private static func firstFree(_ used: [[Bool]], _ c: Int, _ r: Int) -> Cell? {
        guard c <= columns, r <= rows else { return nil }
        for row in 0...(rows - r) {
            for col in 0...(columns - c) where isFree(used, col, row, c, r) { return Cell(col: col, row: row) }
        }
        return nil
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
