import AppKit
import Carbon.HIToolbox

// MARK: - Layouts

enum DimensionUnit: String, Codable, CaseIterable, Identifiable {
    case percent, points
    var id: String { rawValue }
    var label: String { self == .percent ? "%" : "pt" }
}

/// A length that is either a percentage of the screen's usable area or a fixed number of points.
struct Dimension: Codable, Hashable {
    var value: Double
    var unit: DimensionUnit = .percent

    static func percent(_ value: Double) -> Dimension { Dimension(value: value, unit: .percent) }

    func resolve(total: CGFloat) -> CGFloat {
        unit == .percent ? total * CGFloat(value) / 100 : CGFloat(value)
    }
}

/// A rectangular block of cells in a `cols` x `rows` grid. Used by Basic layouts.
struct GridCells: Codable, Hashable {
    var cols: Int
    var rows: Int
    var col: Int
    var row: Int
    var colSpan: Int
    var rowSpan: Int

    func resolve(in area: CGRect) -> CGRect {
        let cellWidth = area.width / CGFloat(max(cols, 1))
        let cellHeight = area.height / CGFloat(max(rows, 1))
        return CGRect(x: area.minX + cellWidth * CGFloat(col),
                      y: area.minY + cellHeight * CGFloat(row),
                      width: cellWidth * CGFloat(colSpan),
                      height: cellHeight * CGFloat(rowSpan))
    }
}

/// Where a window goes. `basic` layouts are cells of a grid; `advanced` layouts give each of x, y,
/// width and height as a percentage or a fixed number of points.
struct Layout: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case basic, advanced
        var id: String { rawValue }
        var title: String { self == .basic ? "Basic (grid)" : "Advanced (size & position)" }
    }

    var id = UUID().uuidString
    var name: String
    var kind: Kind = .basic
    var grid = GridCells(cols: 6, rows: 4, col: 0, row: 0, colSpan: 6, rowSpan: 4)
    var x = Dimension.percent(0)
    var y = Dimension.percent(0)
    var width = Dimension.percent(100)
    var height = Dimension.percent(100)

    var isBuiltIn: Bool { id.hasPrefix(BuiltInLayouts.prefix) }

    /// The rectangle this layout occupies inside `area` (all in the same coordinate space).
    func resolve(in area: CGRect) -> CGRect {
        switch kind {
        case .basic:
            return grid.resolve(in: area)
        case .advanced:
            let w = min(max(width.resolve(total: area.width), 100), area.width)
            let h = min(max(height.resolve(total: area.height), 60), area.height)
            let px = min(max(area.minX + x.resolve(total: area.width), area.minX), area.maxX - w)
            let py = min(max(area.minY + y.resolve(total: area.height), area.minY), area.maxY - h)
            return CGRect(x: px, y: py, width: w, height: h)
        }
    }

    /// Normalised (0...1) rectangle for thumbnails. Point sizes are judged against a 1440x900 screen.
    var preview: CGRect {
        let reference = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let r = resolve(in: reference)
        return CGRect(x: r.minX / reference.width, y: r.minY / reference.height,
                      width: r.width / reference.width, height: r.height / reference.height)
    }
}

enum BuiltInLayouts {
    static let prefix = "builtin."

    private static func cells(_ slug: String, _ name: String, _ cols: Int, _ rows: Int,
                              _ col: Int, _ row: Int, _ colSpan: Int, _ rowSpan: Int) -> Layout {
        Layout(id: prefix + slug, name: name,
               grid: GridCells(cols: cols, rows: rows, col: col, row: row, colSpan: colSpan, rowSpan: rowSpan))
    }

    static let all: [Layout] = [
        cells("maximize", "Maximize", 1, 1, 0, 0, 1, 1),
        cells("left-half", "Left Half", 2, 1, 0, 0, 1, 1),
        cells("right-half", "Right Half", 2, 1, 1, 0, 1, 1),
        cells("top-half", "Top Half", 1, 2, 0, 0, 1, 1),
        cells("bottom-half", "Bottom Half", 1, 2, 0, 1, 1, 1),
        cells("top-left", "Top Left", 2, 2, 0, 0, 1, 1),
        cells("top-right", "Top Right", 2, 2, 1, 0, 1, 1),
        cells("bottom-left", "Bottom Left", 2, 2, 0, 1, 1, 1),
        cells("bottom-right", "Bottom Right", 2, 2, 1, 1, 1, 1),
        cells("left-third", "Left Third", 3, 1, 0, 0, 1, 1),
        cells("center-third", "Center Third", 3, 1, 1, 0, 1, 1),
        cells("right-third", "Right Third", 3, 1, 2, 0, 1, 1),
        cells("left-two-thirds", "Left Two Thirds", 3, 1, 0, 0, 2, 1),
        cells("right-two-thirds", "Right Two Thirds", 3, 1, 1, 0, 2, 1),
        Layout(id: prefix + "center", name: "Center", kind: .advanced,
               x: .percent(15), y: .percent(15), width: .percent(70), height: .percent(70)),
    ]
}

// MARK: - Groups, view modes, activation

/// A named set of layouts. Each view mode shows the layouts of one group.
struct LayoutGroup: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var name: String
    var layoutIDs: [String]

    static let standardID = "group.standard"
    static let thirdsID = "group.thirds"

    static func defaults() -> [LayoutGroup] {
        let p = BuiltInLayouts.prefix
        return [
            LayoutGroup(id: standardID, name: "Standard", layoutIDs: [
                "maximize", "left-half", "right-half", "top-half", "bottom-half",
                "top-left", "top-right", "bottom-left", "bottom-right", "center",
            ].map { p + $0 }),
            LayoutGroup(id: thirdsID, name: "Thirds", layoutIDs: [
                "left-third", "center-third", "right-third", "left-two-thirds", "right-two-thirds", "maximize",
            ].map { p + $0 }),
        ]
    }
}

/// How the layout panel is presented while a window is being dragged.
enum ViewMode: String, Codable, CaseIterable, Identifiable {
    case strip, dock, side, popup, zones
    var id: String { rawValue }

    var title: String {
        switch self {
        case .strip: "Top Strip"
        case .dock: "Bottom Dock"
        case .side: "Side Bar"
        case .popup: "Pop-up"
        case .zones: "Zones"
        }
    }

    var detail: String {
        switch self {
        case .strip: "A row of layouts centred at the top of the screen."
        case .dock: "A row of layouts centred at the bottom of the screen."
        case .side: "A column of layouts at the left edge."
        case .popup: "A panel that appears around the cursor."
        case .zones: "The layouts drawn as regions over the whole screen: drop on the region you want."
        }
    }

    var symbol: String {
        switch self {
        case .strip: "rectangle.topthird.inset.filled"
        case .dock: "rectangle.bottomthird.inset.filled"
        case .side: "sidebar.left"
        case .popup: "rectangle.center.inset.filled"
        case .zones: "square.grid.2x2"
        }
    }
}

/// What has to be happening during a window drag for the layout panel to show.
enum ActivationMethod: String, Codable, CaseIterable, Identifiable {
    case always, option, shift, control, command
    var id: String { rawValue }

    var title: String {
        switch self {
        case .always: "As soon as I drag a window"
        case .option: "While holding ⌥ Option"
        case .shift: "While holding ⇧ Shift"
        case .control: "While holding ⌃ Control"
        case .command: "While holding ⌘ Command"
        }
    }

    func isActive(_ flags: NSEvent.ModifierFlags) -> Bool {
        switch self {
        case .always: true
        case .option: flags.contains(.option)
        case .shift: flags.contains(.shift)
        case .control: flags.contains(.control)
        case .command: flags.contains(.command)
        }
    }
}

// MARK: - Quick positions

/// Moves a window to an edge, corner or the centre without resizing it.
enum QuickPosition: String, Codable, CaseIterable, Identifiable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight, center
    var id: String { rawValue }

    var title: String {
        switch self {
        case .left: "Left Edge"
        case .right: "Right Edge"
        case .top: "Top Edge"
        case .bottom: "Bottom Edge"
        case .topLeft: "Top Left Corner"
        case .topRight: "Top Right Corner"
        case .bottomLeft: "Bottom Left Corner"
        case .bottomRight: "Bottom Right Corner"
        case .center: "Center"
        }
    }
}

// MARK: - Shortcuts, rules, settings

struct Hotkey: Codable, Hashable {
    var keyCode: UInt32
    /// Carbon modifier mask (cmdKey, shiftKey, optionKey, controlKey).
    var modifiers: UInt32

    /// Default shortcut for the Global Command Palette: ⌥Space.
    static let defaultCommandPalette = Hotkey(keyCode: 49, modifiers: UInt32(optionKey))
}

/// "When this app opens a window, place it with this layout."
struct AutoRule: Identifiable, Codable, Hashable {
    var id = UUID()
    var appName = ""
    var layoutID = BuiltInLayouts.prefix + "maximize"
    /// 0 = whichever display the window opens on, 1... = that display.
    var display = 0
    var isEnabled = true
}

enum ActionID {
    static let commandPalette = "palette"
    static func workflow(_ id: UUID) -> String { "workflow:\(id.uuidString)" }
    static func layout(_ id: String) -> String { "layout:\(id)" }
    static func position(_ p: QuickPosition) -> String { "pos:\(p.rawValue)" }
    static let quickLayout = "quicklayout"
    static let cycleViewMode = "cycleview"
    static let captureDesktop = "capture:desktop"
    static let captureClipboard = "capture:clipboard"
    static let autoLayout = "autolayout"
    static let undoMove = "undo"
}

struct WindowSettings: Codable, Equatable {
    var dragEnabled = true
    var activation = ActivationMethod.always
    var viewMode = ViewMode.strip
    var groupForMode: [String: String] = [ViewMode.zones.rawValue: LayoutGroup.thirdsID]
    /// Space around windows, in points. Screen edges get the full amount, edges between windows half.
    var gutter = 0.0
    var panelScale = 1.0
    var quickCols = 8
    var quickRows = 6
    var basicCols = 6
    var basicRows = 4
    var showGhostPreview = true
    var captureTiles = true
    var customLayouts: [Layout] = []
    var groups = LayoutGroup.defaults()
    var hotkeys: [String: Hotkey] = [ActionID.commandPalette: .defaultCommandPalette]
    var paletteHotkeyInitialized = true
    var autoLayoutEnabled = true
    var autoRules: [AutoRule] = []
    var remoteEnabled = false
    var remotePort = 8765
    var remoteToken = WindowSettings.makeToken()

    static func makeToken() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    init() {}

    // Every key is optional so settings files from older builds keep loading as fields are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dragEnabled = try c.decodeIfPresent(Bool.self, forKey: .dragEnabled) ?? dragEnabled
        activation = try c.decodeIfPresent(ActivationMethod.self, forKey: .activation) ?? activation
        viewMode = try c.decodeIfPresent(ViewMode.self, forKey: .viewMode) ?? viewMode
        groupForMode = try c.decodeIfPresent([String: String].self, forKey: .groupForMode) ?? groupForMode
        gutter = try c.decodeIfPresent(Double.self, forKey: .gutter) ?? gutter
        panelScale = try c.decodeIfPresent(Double.self, forKey: .panelScale) ?? panelScale
        quickCols = try c.decodeIfPresent(Int.self, forKey: .quickCols) ?? quickCols
        quickRows = try c.decodeIfPresent(Int.self, forKey: .quickRows) ?? quickRows
        basicCols = try c.decodeIfPresent(Int.self, forKey: .basicCols) ?? basicCols
        basicRows = try c.decodeIfPresent(Int.self, forKey: .basicRows) ?? basicRows
        showGhostPreview = try c.decodeIfPresent(Bool.self, forKey: .showGhostPreview) ?? showGhostPreview
        captureTiles = try c.decodeIfPresent(Bool.self, forKey: .captureTiles) ?? captureTiles
        customLayouts = try c.decodeIfPresent([Layout].self, forKey: .customLayouts) ?? customLayouts
        groups = try c.decodeIfPresent([LayoutGroup].self, forKey: .groups) ?? groups
        hotkeys = try c.decodeIfPresent([String: Hotkey].self, forKey: .hotkeys) ?? [:]
        let decodedPaletteInit = try c.decodeIfPresent(Bool.self, forKey: .paletteHotkeyInitialized) ?? false
        if !decodedPaletteInit {
            hotkeys[ActionID.commandPalette] = hotkeys[ActionID.commandPalette] ?? .defaultCommandPalette
            paletteHotkeyInitialized = true
        } else {
            paletteHotkeyInitialized = true
        }
        autoLayoutEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoLayoutEnabled) ?? autoLayoutEnabled
        autoRules = try c.decodeIfPresent([AutoRule].self, forKey: .autoRules) ?? autoRules
        remoteEnabled = try c.decodeIfPresent(Bool.self, forKey: .remoteEnabled) ?? remoteEnabled
        remotePort = try c.decodeIfPresent(Int.self, forKey: .remotePort) ?? remotePort
        remoteToken = try c.decodeIfPresent(String.self, forKey: .remoteToken) ?? remoteToken
    }
}
