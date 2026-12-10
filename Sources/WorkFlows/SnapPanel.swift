import SwiftUI
import AppKit
import QuartzCore

enum PanelAction: Equatable {
    case layout(String)
    case capture(CaptureDestination)
}

struct PanelItem: Identifiable {
    let id: String
    /// Panel-local rectangle, origin at the top-left.
    var frame: CGRect
    var title: String
    var symbol: String?
    /// Normalised rectangle highlighted inside a thumbnail.
    var preview: CGRect?
    var action: PanelAction
}

@MainActor
final class PanelModel: ObservableObject {
    @Published var items: [PanelItem] = []
    @Published var hoverID: String?
    @Published var zones = false
    @Published var size = CGSize.zero
    @Published var aspect: CGFloat = 1.6

    var caption: String { items.first { $0.id == hoverID }?.title ?? "Drop the window on a layout" }
}

/// The floating layout panel. It ignores the mouse (the window being dragged owns it), so hovering is
/// worked out by hit-testing the real mouse position against the item frames.
@MainActor
final class SnapPanelController {
    private let panel: NSPanel
    private let ghost = SnapGhostController()
    let model = PanelModel()
    private(set) var isShown = false
    private(set) var screen: NSScreen?
    private var ghostLayouts: [String: Layout] = [:]
    private var ghostGutter: Double = 0
    private var ghostEnabled = false

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        let hosting = NSHostingView(rootView: SnapPanelView(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    var hovered: PanelItem? { model.items.first { $0.id == model.hoverID } }

    func show(on screen: NSScreen, mouse: NSPoint, store: WindowStore) {
        let settings = store.settings
        let layouts = store.panelLayouts(for: settings.viewMode)
        let hasItems = settings.viewMode == .zones ? !layouts.isEmpty : (!layouts.isEmpty || settings.captureTiles)
        guard hasItems else {
            hide()
            return
        }
        self.screen = screen
        model.aspect = screen.frame.width / max(screen.frame.height, 1)
        model.hoverID = nil
        ghostLayouts = Dictionary(uniqueKeysWithValues: layouts.map { ($0.id, $0) })
        ghostGutter = settings.gutter
        ghostEnabled = settings.showGhostPreview && settings.viewMode != .zones
        ghost.hide()

        if settings.viewMode == .zones {
            showZones(on: screen, layouts: layouts, gutter: settings.gutter)
        } else {
            showTiles(on: screen, mouse: mouse, layouts: layouts, settings: settings)
        }
        isShown = true
        panel.orderFrontRegardless()
    }

    func hide() {
        ghost.hide()
        guard isShown else { return }
        isShown = false
        panel.orderOut(nil)
        model.hoverID = nil
    }

    func updateHover(mouse: NSPoint) {
        guard isShown else { return }
        let frame = panel.frame
        let local = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
        let hits = model.items.filter { $0.frame.contains(local) }
        // Zones can overlap (e.g. a half and a quarter): the smallest region under the cursor wins.
        let best = hits.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        if best?.id != model.hoverID {
            model.hoverID = best?.id
            if ghostEnabled, let screen, let best,
               case .layout(let id) = best.action,
               let layout = ghostLayouts[id] {
                let area = WindowEngine.visibleArea(of: screen)
                let axTarget = WindowEngine.inset(layout.resolve(in: area), in: area, gutter: ghostGutter)
                let appKitTarget = WindowEngine.appKitRect(axTarget)
                ghost.show(frame: appKitTarget, title: layout.name)
            } else {
                ghost.hide()
            }
        }
    }

    // MARK: Building the panel

    private func showZones(on screen: NSScreen, layouts: [Layout], gutter: Double) {
        let visible = screen.visibleFrame
        let local = CGRect(origin: .zero, size: visible.size)
        model.zones = true
        model.size = visible.size
        model.items = layouts.map { layout in
            PanelItem(id: layout.id,
                      frame: WindowEngine.inset(layout.resolve(in: local), in: local, gutter: gutter),
                      title: layout.name, symbol: nil, preview: nil, action: .layout(layout.id))
        }
        panel.setFrame(visible, display: true)
    }

    private func showTiles(on screen: NSScreen, mouse: NSPoint, layouts: [Layout], settings: WindowSettings) {
        let pad: CGFloat = 12
        let gap: CGFloat = 8
        let captionHeight: CGFloat = 22
        let tileWidth = 92 * CGFloat(settings.panelScale)
        let tileHeight = tileWidth / model.aspect

        var entries: [(id: String, title: String, symbol: String?, preview: CGRect?, action: PanelAction)] = layouts.map {
            ($0.id, $0.name, nil, $0.preview, .layout($0.id))
        }
        if settings.captureTiles {
            entries.append(("capture.desktop", CaptureDestination.desktop.title, "camera.viewfinder", nil, .capture(.desktop)))
            entries.append(("capture.clipboard", CaptureDestination.clipboard.title, "doc.on.clipboard", nil, .capture(.clipboard)))
        }
        guard !entries.isEmpty else { return }

        let count = entries.count
        let columns: Int
        switch settings.viewMode {
        case .strip, .dock: columns = min(count, 12)
        case .side: columns = count > 9 ? 2 : 1
        case .popup, .zones: columns = min(count, 5)
        }
        let rows = (count + columns - 1) / columns

        model.zones = false
        model.items = entries.enumerated().map { index, entry in
            let column = index % columns
            let row = index / columns
            return PanelItem(
                id: entry.id,
                frame: CGRect(x: pad + CGFloat(column) * (tileWidth + gap), y: pad + CGFloat(row) * (tileHeight + gap),
                              width: tileWidth, height: tileHeight),
                title: entry.title, symbol: entry.symbol, preview: entry.preview, action: entry.action)
        }

        let size = CGSize(width: pad * 2 + CGFloat(columns) * tileWidth + CGFloat(columns - 1) * gap,
                          height: pad * 2 + CGFloat(rows) * tileHeight + CGFloat(rows - 1) * gap + captionHeight)
        model.size = size

        let visible = screen.visibleFrame
        var origin: CGPoint
        switch settings.viewMode {
        case .strip: origin = CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 10)
        case .dock: origin = CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 10)
        case .side: origin = CGPoint(x: visible.minX + 10, y: visible.midY - size.height / 2)
        case .popup, .zones: origin = CGPoint(x: mouse.x - size.width / 2, y: mouse.y - size.height / 2)
        }
        origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }
}

// MARK: - Translucent Ghost Preview

@MainActor
private final class GhostModel: ObservableObject {
    @Published var title = ""
}

private struct GhostPreviewView: View {
    @ObservedObject var model: GhostModel

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.accentColor.opacity(0.18))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 2.5)
            )
            .overlay {
                if !model.title.isEmpty {
                    Text(model.title)
                        .font(.headline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                }
            }
    }
}

/// Shows a non-activating, click-through translucent preview of where a snapped window will land.
@MainActor
final class SnapGhostController {
    private let panel: NSPanel
    private let model = GhostModel()
    private(set) var isShown = false

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        let hosting = NSHostingView(rootView: GhostPreviewView(model: model))
        hosting.sizingOptions = []
        panel.contentView = hosting
    }

    func show(frame: CGRect, title: String) {
        model.title = title
        if isShown {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            isShown = true
            panel.setFrame(frame, display: true)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        panel.orderOut(nil)
    }
}

// MARK: - Views

struct SnapPanelView: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if !model.zones {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.25)))
                    .frame(width: model.size.width, height: model.size.height)
            }
            ForEach(model.items) { item in
                Group {
                    if model.zones {
                        ZoneTile(item: item, hovered: item.id == model.hoverID)
                    } else {
                        ThumbnailTile(item: item, hovered: item.id == model.hoverID)
                    }
                }
                .frame(width: item.frame.width, height: item.frame.height)
                .position(x: item.frame.midX, y: item.frame.midY)
            }
            if !model.zones {
                Text(model.caption)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: model.size.width)
                    .position(x: model.size.width / 2, y: model.size.height - 14)
            }
        }
        .frame(width: model.size.width, height: model.size.height, alignment: .topLeading)
    }
}

struct ThumbnailTile: View {
    let item: PanelItem
    let hovered: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(hovered ? 0.22 : 0.12))
                if let preview = item.preview {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.accentColor.opacity(hovered ? 0.95 : 0.6))
                        .frame(width: max(preview.width * geo.size.width - 3, 2), height: max(preview.height * geo.size.height - 3, 2))
                        .offset(x: preview.minX * geo.size.width + 1.5, y: preview.minY * geo.size.height + 1.5)
                } else if let symbol = item.symbol {
                    Image(systemName: symbol)
                        .font(.title2)
                        .foregroundStyle(hovered ? Color.accentColor : .secondary)
                        .frame(width: geo.size.width, height: geo.size.height)
                }
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(hovered ? Color.accentColor : Color.primary.opacity(0.35), lineWidth: hovered ? 2 : 1)
            }
        }
    }
}

struct ZoneTile: View {
    let item: PanelItem
    let hovered: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(Color.accentColor.opacity(hovered ? 0.5 : 0.14))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(hovered ? 1 : 0.6), lineWidth: hovered ? 3 : 1.5))
            .overlay(
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .shadow(radius: 3)
                    .opacity(hovered ? 1 : 0.7)
            )
    }
}

// MARK: - Quick Layout

struct QuickGridSelection: Equatable {
    var startCol: Int
    var startRow: Int
    var endCol: Int
    var endRow: Int

    var col: Int { min(startCol, endCol) }
    var row: Int { min(startRow, endRow) }
    var colSpan: Int { abs(startCol - endCol) + 1 }
    var rowSpan: Int { abs(startRow - endRow) + 1 }

    mutating func move(dx: Int, dy: Int, cols: Int, rows: Int) {
        let safeCols = max(cols, 1)
        let safeRows = max(rows, 1)
        let maxCol = max(0, safeCols - colSpan)
        let maxRow = max(0, safeRows - rowSpan)
        let nextCol = min(max(col + dx, 0), maxCol)
        let nextRow = min(max(row + dy, 0), maxRow)
        let spanC = colSpan
        let spanR = rowSpan
        startCol = nextCol
        endCol = nextCol + spanC - 1
        startRow = nextRow
        endRow = nextRow + spanR - 1
    }

    mutating func resize(dx: Int, dy: Int, cols: Int, rows: Int) {
        let safeCols = max(cols, 1)
        let safeRows = max(rows, 1)
        endCol = min(max(endCol + dx, 0), safeCols - 1)
        endRow = min(max(endRow + dy, 0), safeRows - 1)
    }

    func toGridCells(cols: Int, rows: Int) -> GridCells {
        GridCells(
            cols: max(cols, 1),
            rows: max(rows, 1),
            col: col,
            row: row,
            colSpan: colSpan,
            rowSpan: rowSpan
        )
    }

    func readout(cols: Int, rows: Int, screenSize: CGSize) -> (percentText: String, pixelText: String) {
        let safeCols = max(cols, 1)
        let safeRows = max(rows, 1)
        let wRatio = Double(colSpan) / Double(safeCols)
        let hRatio = Double(rowSpan) / Double(safeRows)
        let wPct = Int((wRatio * 100).rounded())
        let hPct = Int((hRatio * 100).rounded())
        let wPx = Int((CGFloat(wRatio) * screenSize.width).rounded())
        let hPx = Int((CGFloat(hRatio) * screenSize.height).rounded())
        return ("\(wPct)% × \(hPct)%", "\(wPx) × \(hPx) px")
    }
}

/// A borderless panel that can take key presses (Esc to cancel, Arrows/Return to navigate).
private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class QuickGridView: NSView {
    var cols = 8
    var rows = 6
    var onFinish: ((GridCells?, Bool) -> Void)?

    private var selection: QuickGridSelection?
    private var commandHeld = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func cell(at event: NSEvent) -> (col: Int, row: Int) {
        let p = convert(event.locationInWindow, from: nil)
        let col = Int(p.x / (bounds.width / CGFloat(cols)))
        let row = Int(p.y / (bounds.height / CGFloat(rows)))
        return (min(max(col, 0), cols - 1), min(max(row, 0), rows - 1))
    }

    override func mouseDown(with event: NSEvent) {
        commandHeld = event.modifierFlags.contains(.command)
        let c = cell(at: event)
        selection = QuickGridSelection(startCol: c.col, startRow: c.row, endCol: c.col, endRow: c.row)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        commandHeld = event.modifierFlags.contains(.command)
        let c = cell(at: event)
        if selection == nil {
            selection = QuickGridSelection(startCol: c.col, startRow: c.row, endCol: c.col, endRow: c.row)
        } else {
            selection?.endCol = c.col
            selection?.endRow = c.row
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let selection else { return }
        let save = event.modifierFlags.contains(.command) || commandHeld
        onFinish?(selection.toGridCells(cols: cols, rows: rows), save)
    }

    override func flagsChanged(with event: NSEvent) {
        let isCmd = event.modifierFlags.contains(.command)
        if isCmd != commandHeld {
            commandHeld = isCmd
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        commandHeld = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53: // Esc
            onFinish?(nil, false)
        case 36, 76: // Return / Enter
            if let selection {
                onFinish?(selection.toGridCells(cols: cols, rows: rows), commandHeld)
            }
        case 123, 124, 125, 126: // Left, Right, Down, Up
            let dx = event.keyCode == 123 ? -1 : (event.keyCode == 124 ? 1 : 0)
            let dy = event.keyCode == 126 ? -1 : (event.keyCode == 125 ? 1 : 0)
            if selection == nil {
                selection = QuickGridSelection(startCol: 0, startRow: 0, endCol: 0, endRow: 0)
            } else if event.modifierFlags.contains(.shift) {
                selection?.resize(dx: dx, dy: dy, cols: cols, rows: rows)
            } else {
                selection?.move(dx: dx, dy: dy, cols: cols, rows: rows)
            }
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()

        let cellWidth = bounds.width / CGFloat(cols)
        let cellHeight = bounds.height / CGFloat(rows)

        var selectedRect: NSRect?
        if let selection {
            let rect = NSRect(
                x: CGFloat(selection.col) * cellWidth,
                y: CGFloat(selection.row) * cellHeight,
                width: CGFloat(selection.colSpan) * cellWidth,
                height: CGFloat(selection.rowSpan) * cellHeight
            )
            selectedRect = rect
            NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
            rect.fill()
            NSColor.white.withAlphaComponent(0.8).setStroke()
            let border = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
            border.lineWidth = 2
            border.stroke()
        }

        NSColor.white.withAlphaComponent(0.3).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1
        for c in 0...cols {
            path.move(to: NSPoint(x: CGFloat(c) * cellWidth, y: 0))
            path.line(to: NSPoint(x: CGFloat(c) * cellWidth, y: bounds.height))
        }
        for r in 0...rows {
            path.move(to: NSPoint(x: 0, y: CGFloat(r) * cellHeight))
            path.line(to: NSPoint(x: bounds.width, y: CGFloat(r) * cellHeight))
        }
        path.stroke()

        if let selection, let rect = selectedRect {
            drawReadout(for: selection, inside: rect)
        }

        let text = "Drag or use Arrows (⇧ resize · ⏎ apply · Hold ⌘ to save · Esc cancel)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        let pillRect = NSRect(x: (bounds.width - size.width) / 2 - 14, y: 18, width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: 10, yRadius: 10).fill()
        text.draw(at: NSPoint(x: pillRect.minX + 14, y: pillRect.minY + 6), withAttributes: attributes)
    }

    private func drawReadout(for selection: QuickGridSelection, inside rect: NSRect) {
        let info = selection.readout(cols: cols, rows: rows, screenSize: bounds.size)
        let pctStr = info.percentText as NSString
        let pxStr = info.pixelText as NSString
        let saveStr = "⌘ Release to save as Custom Layout" as NSString

        let pctAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let pxAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ]
        let saveAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.systemYellow,
        ]

        let pctSize = pctStr.size(withAttributes: pctAttr)
        let pxSize = pxStr.size(withAttributes: pxAttr)
        let saveSize = commandHeld ? saveStr.size(withAttributes: saveAttr) : .zero

        let contentWidth = max(pctSize.width, max(pxSize.width, saveSize.width))
        let contentHeight = pctSize.height + 4 + pxSize.height + (commandHeld ? 6 + saveSize.height : 0)
        let padX: CGFloat = 16
        let padY: CGFloat = 10
        let boxW = contentWidth + padX * 2
        let boxH = contentHeight + padY * 2

        let boxX = min(max(rect.midX - boxW / 2, 12), bounds.width - boxW - 12)
        let boxY = min(max(rect.midY - boxH / 2, 60), bounds.height - boxH - 12)
        let boxRect = NSRect(x: boxX, y: boxY, width: boxW, height: boxH)

        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: boxRect, xRadius: 12, yRadius: 12).fill()

        var y = boxRect.minY + padY
        pctStr.draw(at: NSPoint(x: boxRect.midX - pctSize.width / 2, y: y), withAttributes: pctAttr)
        y += pctSize.height + 4
        pxStr.draw(at: NSPoint(x: boxRect.midX - pxSize.width / 2, y: y), withAttributes: pxAttr)
        if commandHeld {
            y += pxSize.height + 6
            saveStr.draw(at: NSPoint(x: boxRect.midX - saveSize.width / 2, y: y), withAttributes: saveAttr)
        }
    }
}

/// Quick Layout: a one-off layout chosen by dragging across a grid, without saving it first.
@MainActor
final class QuickLayoutController {
    private var panel: OverlayPanel?
    private let store: WindowStore
    var onError: ((String) -> Void)?

    init(store: WindowStore) { self.store = store }

    func begin() {
        guard panel == nil else { return }
        guard WindowEngine.isTrusted else { onError?(WindowEngine.notTrustedMessage); return }
        guard let target = WindowEngine.targetWindow() else { onError?("no window to place"); return }
        let current = WindowEngine.frame(of: target.window) ?? .zero
        guard let screen = WindowEngine.screen(containing: current) else { onError?("no display available"); return }

        let settings = store.settings
        let view = QuickGridView()
        view.cols = max(settings.quickCols, 1)
        view.rows = max(settings.quickRows, 1)
        view.onFinish = { [weak self] cells, saveAsCustom in
            MainActor.assumeIsolated { self?.finish(cells, saveAsCustom: saveAsCustom, target: target) }
        }

        let overlay = OverlayPanel(contentRect: screen.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.level = .screenSaver
        overlay.isReleasedWhenClosed = false
        overlay.contentView = view
        overlay.setFrame(screen.visibleFrame, display: true)
        panel = overlay

        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(view)
    }

    private func finish(_ cells: GridCells?, saveAsCustom: Bool, target: (pid: pid_t, window: AXUIElement)) {
        panel?.orderOut(nil)
        panel = nil
        NSRunningApplication(processIdentifier: target.pid)?.activate()
        guard let cells else { return }
        let layout = Layout(name: "Quick Layout", grid: cells)
        if let error = WindowEngine.apply(layout, to: target.window, gutter: store.settings.gutter) {
            onError?(error)
            return
        }
        if saveAsCustom {
            let wPct = Int((Double(cells.colSpan) / Double(max(cells.cols, 1)) * 100).rounded())
            let hPct = Int((Double(cells.rowSpan) / Double(max(cells.rows, 1)) * 100).rounded())
            let saved = Layout(
                id: UUID().uuidString,
                name: "Grid \(cells.colSpan)×\(cells.rowSpan) (\(wPct)×\(hPct)%)",
                grid: cells
            )
            store.settings.customLayouts.append(saved)
            HUDToast.shared.show("Saved custom layout", subtitle: saved.name, style: .success)
        }
    }
}
