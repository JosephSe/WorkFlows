import AppKit
import SwiftUI

enum PaletteCategory: String, CaseIterable {
    case workflow
    case action
    case layout
    case position

    var title: String {
        switch self {
        case .workflow: "Workflow"
        case .action: "Action"
        case .layout: "Layout"
        case .position: "Move"
        }
    }

    var tint: Color {
        switch self {
        case .workflow: .accentColor
        case .action: .orange
        case .layout: .teal
        case .position: .purple
        }
    }
}

struct PaletteItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let category: PaletteCategory
    let keywords: [String]
    let hotkey: Hotkey?
    let action: @MainActor () -> Void
}

/// Pure fuzzy/prefix/substring matcher for Command Palette entries.
enum CommandPaletteMatcher {
    static func score(query: String, title: String, subtitle: String = "", keywords: [String] = []) -> Int? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 1 }

        let q = trimmed.lowercased()
        let titleLower = title.lowercased()

        if titleLower == q { return 1000 }
        if titleLower.hasPrefix(q) { return 800 }
        if hasWordPrefix(q, in: titleLower) { return 650 }
        if titleLower.contains(q) { return 500 }

        let subtitleLower = subtitle.lowercased()
        if subtitleLower.contains(q) || keywords.contains(where: { $0.lowercased().contains(q) }) {
            return 350
        }

        if let gapPenalty = subsequencePenalty(query: q, in: titleLower) {
            return max(50, 200 - min(150, gapPenalty))
        }
        return nil
    }

    static func filter<T>(
        _ items: [T],
        query: String,
        title: (T) -> String,
        subtitle: (T) -> String = { _ in "" },
        keywords: (T) -> [String] = { _ in [] }
    ) -> [T] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return items }

        let scored: [(index: Int, score: Int, item: T)] = items.enumerated().compactMap { index, item in
            guard let s = score(query: trimmed, title: title(item), subtitle: subtitle(item), keywords: keywords(item)) else {
                return nil
            }
            return (index, s, item)
        }

        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }.map(\.item)
    }

    private static func hasWordPrefix(_ query: String, in text: String) -> Bool {
        let words = text.split { !$0.isLetter && !$0.isNumber }
        return words.contains { $0.hasPrefix(query) }
    }

    /// Returns total character gaps between matched subsequence characters, or `nil` if not a subsequence.
    private static func subsequencePenalty(query: String, in text: String) -> Int? {
        let qChars = Array(query)
        let tChars = Array(text)
        guard !qChars.isEmpty else { return 0 }

        var qIndex = 0
        var firstMatch: Int?
        var lastMatch = 0

        for (tIndex, ch) in tChars.enumerated() where qIndex < qChars.count {
            if ch == qChars[qIndex] {
                if firstMatch == nil { firstMatch = tIndex }
                lastMatch = tIndex
                qIndex += 1
            }
        }

        guard qIndex == qChars.count, let first = firstMatch else { return nil }
        return max(0, (lastMatch - first + 1) - qChars.count)
    }
}

@MainActor
final class CommandPaletteModel: ObservableObject {
    @Published var query = "" {
        didSet { selectedIndex = 0 }
    }
    @Published var selectedIndex = 0
    @Published var items: [PaletteItem] = []
    @Published var activationToken = UUID()

    var filteredItems: [PaletteItem] {
        CommandPaletteMatcher.filter(
            items,
            query: query,
            title: \.title,
            subtitle: \.subtitle,
            keywords: \.keywords
        )
    }

    func moveSelection(delta: Int) {
        let matches = filteredItems
        guard !matches.isEmpty else {
            selectedIndex = 0
            return
        }
        let count = matches.count
        selectedIndex = ((selectedIndex + delta) % count + count) % count
    }

    func executeSelected() {
        let matches = filteredItems
        guard !matches.isEmpty else { return }
        let safeIndex = min(max(selectedIndex, 0), matches.count - 1)
        matches[safeIndex].action()
    }
}

private final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Spotlight-style floating launcher (`⌥Space`) for workflows, window layouts, and quick actions.
@MainActor
final class CommandPaletteController {
    private weak var manager: WindowManager?
    private weak var store: WindowStore?
    private let model = CommandPaletteModel()
    private var panel: PalettePanel?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var previousApp: NSRunningApplication?

    private static let panelWidth: CGFloat = 560
    private static let panelHeight: CGFloat = 410

    init(manager: WindowManager, store: WindowStore) {
        self.manager = manager
        self.store = store
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func toggle() {
        if isVisible {
            dismiss()
        } else {
            show()
        }
    }

    func show() {
        let currentFrontmost = NSWorkspace.shared.frontmostApplication
        if currentFrontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = currentFrontmost
        } else {
            previousApp = nil
        }

        model.items = buildItems()
        model.query = ""
        model.selectedIndex = 0
        model.activationToken = UUID()

        let panel = ensurePanel()
        position(panel)
        installMonitors(for: panel)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func dismiss(restoreFocus: Bool = true) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
            resignObserver = nil
        }
        panel?.orderOut(nil)
        if restoreFocus, let previousApp {
            previousApp.activate()
        }
        previousApp = nil
    }

    private func ensurePanel() -> PalettePanel {
        if let panel { return panel }
        let p = PalettePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.contentView = NSHostingView(rootView: CommandPaletteView(model: model, onClose: { [weak self] in
            self?.dismiss()
        }))
        self.panel = p
        return p
    }

    private func position(_ panel: PalettePanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = visible.midX - Self.panelWidth / 2
        let topOffset = visible.height * 0.22
        let y = max(visible.minY + 20, visible.maxY - topOffset - Self.panelHeight)
        panel.setFrame(NSRect(x: round(x), y: round(y), width: Self.panelWidth, height: Self.panelHeight), display: true)
    }

    private func installMonitors(for panel: PalettePanel) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak panel] event in
            guard let self, let panel, panel.isKeyWindow else { return event }
            switch event.keyCode {
            case 126: // Up arrow
                MainActor.assumeIsolated { self.model.moveSelection(delta: -1) }
                return nil
            case 125: // Down arrow
                MainActor.assumeIsolated { self.model.moveSelection(delta: 1) }
                return nil
            case 36, 76: // Return / Keypad Enter
                MainActor.assumeIsolated { self.model.executeSelected() }
                return nil
            case 53: // Escape
                MainActor.assumeIsolated { self.dismiss() }
                return nil
            default:
                return event
            }
        }

        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                self.dismiss(restoreFocus: false)
            }
        }
    }

    private func buildItems() -> [PaletteItem] {
        var result: [PaletteItem] = []
        let hotkeys = store?.settings.hotkeys ?? [:]

        // 1. Workflows
        for workflow in AppDelegate.store.workflows {
            let enabledSteps = workflow.steps.filter(\.isEnabled)
            let count = enabledSteps.count
            let stepText = "\(count) step\(count == 1 ? "" : "s")"
            let subtitle = workflow.runInParallel ? "\(stepText) · Parallel" : stepText
            result.append(PaletteItem(
                id: ActionID.workflow(workflow.id),
                title: workflow.name,
                subtitle: subtitle,
                symbol: workflow.symbol,
                category: .workflow,
                keywords: ["workflow", "run"] + enabledSteps.map(\.summary),
                hotkey: hotkeys[ActionID.workflow(workflow.id)],
                action: { [weak self] in
                    self?.dismiss()
                    if AppDelegate.runner.isRunning {
                        HUDToast.shared.show("A workflow is already running", style: .error, duration: 1.8)
                    } else {
                        AppDelegate.runner.run(workflow, source: .palette)
                    }
                }
            ))
        }

        // 2. Quick Actions
        if let store {
            result.append(PaletteItem(
                id: "snapshot",
                title: "Snapshot Current Workspace",
                subtitle: "Save open windows as a reusable workflow",
                symbol: "camera.viewfinder",
                category: .action,
                keywords: ["snapshot", "capture", "workspace", "save"],
                hotkey: nil,
                action: { [weak self, weak store] in
                    self?.dismiss()
                    guard let store else { return }
                    Task { await WorkspaceSnapshot.snapshotToWorkflow(store: AppDelegate.store, windowStore: store) }
                }
            ))
        }

        let quickActions: [(id: String, title: String, subtitle: String, symbol: String, keywords: [String])] = [
            (ActionID.undoMove, "Undo Last Window Move", "Restore previous window frame", "arrow.uturn.backward", ["undo", "revert", "window"]),
            (ActionID.quickLayout, "Quick Layout Grid", "Drag across a grid at cursor", "rectangle.split.3x3", ["grid", "quick layout", "snap"]),
            (ActionID.autoLayout, "Apply Auto Layout", "Place open windows using Auto Layout rules", "rectangle.3.group", ["auto", "rules", "layout"]),
            (ActionID.captureDesktop, "Capture Window → Desktop", "Save screenshot of last active window", "camera", ["screenshot", "desktop", "capture"]),
            (ActionID.captureClipboard, "Capture Window → Clipboard", "Copy screenshot of last active window", "doc.on.clipboard", ["screenshot", "clipboard", "copy"]),
            (ActionID.cycleViewMode, "Switch Layout Panel View Mode", "Cycle Strip / Grid / Zones drag panel", "rectangle.grid.1x2", ["panel", "drag", "mode", "view"]),
        ]

        for entry in quickActions {
            result.append(PaletteItem(
                id: entry.id,
                title: entry.title,
                subtitle: entry.subtitle,
                symbol: entry.symbol,
                category: .action,
                keywords: entry.keywords,
                hotkey: hotkeys[entry.id],
                action: { [weak self] in
                    self?.dismiss()
                    self?.manager?.perform(entry.id)
                }
            ))
        }

        // 3. Layouts
        for layout in store?.allLayouts ?? BuiltInLayouts.all {
            let actionID = ActionID.layout(layout.id)
            let isBuiltIn = layout.id.hasPrefix(BuiltInLayouts.prefix)
            result.append(PaletteItem(
                id: actionID,
                title: layout.name,
                subtitle: isBuiltIn ? "Built-in Window Layout" : "Custom Window Layout",
                symbol: "rectangle.split.2x1",
                category: .layout,
                keywords: ["layout", "window", "tile", "snap"],
                hotkey: hotkeys[actionID],
                action: { [weak self] in
                    self?.dismiss()
                    self?.manager?.perform(actionID)
                }
            ))
        }

        // 4. Quick Positions
        for position in QuickPosition.allCases {
            let actionID = ActionID.position(position)
            result.append(PaletteItem(
                id: actionID,
                title: position.title,
                subtitle: "Move active window without resizing",
                symbol: "arrow.up.left.and.arrow.down.right",
                category: .position,
                keywords: ["move", "position", "edge", "corner"],
                hotkey: hotkeys[actionID],
                action: { [weak self] in
                    self?.dismiss()
                    self?.manager?.perform(actionID)
                }
            ))
        }

        return result
    }
}

struct CommandPaletteView: View {
    @ObservedObject var model: CommandPaletteModel
    let onClose: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        let matches = model.filteredItems

        VStack(spacing: 0) {
            searchBar
            Divider()

            if matches.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No matching workflows, layouts, or actions")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, item in
                                PaletteRow(item: item, isSelected: index == model.selectedIndex)
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        model.selectedIndex = index
                                        item.action()
                                    }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: model.selectedIndex) { _, newIndex in
                        guard matches.indices.contains(newIndex) else { return }
                        withAnimation(.easeOut(duration: 0.08)) {
                            proxy.scrollTo(matches[newIndex].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            footer(count: matches.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .onAppear {
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: model.activationToken) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "command")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Search workflows, layouts, actions…", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($searchFocused)

            if !model.query.isEmpty {
                Button {
                    model.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Text("ESC")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                .onTapGesture { onClose() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func footer(count: Int) -> some View {
        HStack(spacing: 14) {
            Label("Navigate", systemImage: "arrow.up.arrow.down")
            Label("Run", systemImage: "return")
            Label("Close", systemImage: "escape")
            Spacer()
            Text("\(count) result\(count == 1 ? "" : "s")")
                .monospacedDigit()
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSelected ? .white : item.category.tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.caption2)
                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }

            Spacer()

            Text(item.category.title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(isSelected ? .white : item.category.tint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (isSelected ? Color.white.opacity(0.22) : item.category.tint.opacity(0.14)),
                    in: Capsule()
                )

            if let hotkey = item.hotkey {
                Text(KeyNames.display(hotkey))
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        (isSelected ? Color.white.opacity(0.22) : Color.secondary.opacity(0.14)),
                        in: RoundedRectangle(cornerRadius: 4)
                    )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        )
    }
}
