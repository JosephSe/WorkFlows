import AppKit
import Combine

/// Owns the window-management features and routes every way of triggering them (menu, shortcuts,
/// drag panel, remote) to the same actions.
@MainActor
final class WindowManager: ObservableObject {
    let store = WindowStore()
    @Published private(set) var status: String?

    private lazy var snap = SnapController(store: store)
    private lazy var quick = QuickLayoutController(store: store)
    private lazy var autoLayout = AutoLayoutController(store: store)
    private lazy var remote = RemoteServer(manager: self)
    private lazy var palette = CommandPaletteController(manager: self, store: store)
    private var subscription: AnyCancellable?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        WindowEngine.startTracking()

        snap.onError = { [weak self] in self?.report($0) }
        quick.onError = { [weak self] in self?.report($0) }
        autoLayout.onError = { [weak self] in self?.report($0) }

        snap.start()
        autoLayout.start()
        HotkeyManager.shared.onAction = { [weak self] in self?.perform($0) }
        apply(store.settings)

        // @Published publishes before the property changes, so debounce and work from the value it hands us.
        subscription = store.$settings
            .dropFirst()
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self] settings in
                MainActor.assumeIsolated { self?.apply(settings) }
            }

        if !WindowEngine.isTrusted { WindowEngine.requestTrust() }
    }

    private func apply(_ settings: WindowSettings) {
        HotkeyManager.shared.register(settings.hotkeys)
        remote.configure(enabled: settings.remoteEnabled, port: settings.remotePort, token: settings.remoteToken)
        autoLayout.refresh()
    }

    // MARK: Actions

    func toggleCommandPalette() {
        palette.toggle()
    }

    /// Runs an action id (see `ActionID`). Failures are reported to the user, not thrown.
    func perform(_ action: String) {
        Task {
            if let error = await run(action) { report(error) }
        }
    }

    /// Like `perform`, but returns the error so the remote can show it on the phone.
    func performRemote(_ action: String) async -> String? {
        if action.hasPrefix("workflow:") {
            let id = String(action.dropFirst("workflow:".count))
            guard let workflow = AppDelegate.store.workflows.first(where: { $0.id.uuidString == id }) else { return "unknown workflow" }
            guard !AppDelegate.runner.isRunning else { return "a workflow is already running" }
            AppDelegate.runner.run(workflow, source: .remote)
            return nil
        }
        if action.hasPrefix("volume:") {
            let raw = String(action.dropFirst("volume:".count))
            guard let parsed = Int(raw) else { return "invalid volume" }
            let level = max(0, min(100, parsed))
            let result = await Shell.run("/usr/bin/osascript", ["-e", "set volume output volume \(level)"])
            return result.ok ? nil : (result.output.isEmpty ? "failed to set volume" : result.output)
        }
        return await run(action)
    }

    private func run(_ action: String) async -> String? {
        let gutter = store.settings.gutter

        switch action {
        case ActionID.commandPalette:
            palette.toggle()
            return nil
        case ActionID.quickLayout:
            quick.begin()
            return nil
        case ActionID.cycleViewMode:
            let modes = ViewMode.allCases
            let next = modes[((modes.firstIndex(of: store.settings.viewMode) ?? 0) + 1) % modes.count]
            store.settings.viewMode = next
            report("Layout panel: \(next.title)")
            return nil
        case ActionID.autoLayout:
            let moved = autoLayout.applyAll()
            report("Auto Layout moved \(moved) window\(moved == 1 ? "" : "s")")
            return nil
        case ActionID.undoMove:
            if let error = WindowEngine.undoLastMove() {
                HUDToast.shared.show(error, style: .error, duration: 1.8)
                return error
            }
            HUDToast.shared.show("Undid window move", style: .info, duration: 1.6)
            return nil
        case ActionID.captureDesktop, ActionID.captureClipboard:
            guard let target = WindowEngine.targetWindow() else { return "no window to capture" }
            return await WindowCapture.capture(window: target.window, pid: target.pid,
                                               to: action == ActionID.captureDesktop ? .desktop : .clipboard)
        default:
            break
        }

        if action.hasPrefix("workflow:") {
            let id = String(action.dropFirst("workflow:".count))
            guard let workflow = AppDelegate.store.workflows.first(where: { $0.id.uuidString == id }) else {
                return "unknown workflow"
            }
            if AppDelegate.runner.isRunning {
                HUDToast.shared.show("A workflow is already running", style: .error, duration: 1.8)
                return "a workflow is already running"
            }
            AppDelegate.runner.run(workflow, source: .hotkey)
            return nil
        }

        guard let target = WindowEngine.targetWindow() else { return "no window to move" }

        if action.hasPrefix("layout:") {
            let id = String(action.dropFirst("layout:".count))
            guard let layout = store.layout(id: id) else { return "unknown layout" }
            return WindowEngine.apply(layout, to: target.window, gutter: gutter)
        }
        if action.hasPrefix("pos:") {
            guard let position = QuickPosition(rawValue: String(action.dropFirst("pos:".count))) else { return "unknown position" }
            return WindowEngine.move(position, window: target.window, gutter: gutter)
        }
        return "unknown action"
    }

    // MARK: Feedback

    /// Shows a short message in the menu and as a notification.
    func report(_ message: String) {
        status = message
        Task {
            _ = await Shell.run("/usr/bin/osascript", [
                "-e", "on run argv",
                "-e", "display notification (item 1 of argv) with title (item 2 of argv)",
                "-e", "end run",
                "--", message, "WorkFlows Windows"
            ])
        }
    }
}

// MARK: - Workflow steps

/// The window steps a workflow can contain. Runs off the main actor and hops over for each window call.
enum WindowSteps {
    static func arrange(_ step: Step) async -> StepOutcome {
        let name = step.primary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !step.secondary.isEmpty else { return .failed("not configured") }
        guard await MainActor.run(body: { WindowEngine.isTrusted }) else { return .failed(WindowEngine.notTrustedMessage) }

        guard let found = await WindowEngine.waitForWindow(appNamed: name, timeout: 20) else {
            return .failed("\(name) has no window yet (is it running?)")
        }
        let display = Int(step.amount)
        let result: String? = await MainActor.run {
            let store = AppDelegate.windows.store
            guard let layout = store.layout(id: step.secondary) else { return "layout not found" }
            return WindowEngine.apply(layout, to: found.window, gutter: store.settings.gutter, display: display)
        }
        if let result { return .failed(result) }

        // Apps often resize their window once more as they finish starting; place it again if so.
        try? await Task.sleep(for: .milliseconds(900))
        _ = await MainActor.run {
            let store = AppDelegate.windows.store
            if let layout = store.layout(id: step.secondary), let w = WindowEngine.window(forPID: found.app.processIdentifier) {
                WindowEngine.apply(layout, to: w, gutter: store.settings.gutter, display: display, recordUndo: false)
            }
        }
        return .ok
    }

    static func move(_ step: Step) async -> StepOutcome {
        let name = step.primary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let position = QuickPosition(rawValue: step.secondary) else { return .failed("not configured") }
        guard let found = await WindowEngine.waitForWindow(appNamed: name, timeout: 20) else {
            return .failed("\(name) has no window yet (is it running?)")
        }
        let result: String? = await MainActor.run {
            WindowEngine.move(position, window: found.window, gutter: AppDelegate.windows.store.settings.gutter)
        }
        return result.map { .failed($0) } ?? .ok
    }

    static func capture(_ step: Step) async -> StepOutcome {
        let name = step.primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination: CaptureDestination = step.secondary == CaptureDestination.clipboard.rawValue ? .clipboard : .desktop
        let result = await captureWindow(of: name, to: destination)
        return result.map { .failed($0) } ?? .ok
    }

    /// An empty `name` means the window the user was last working in.
    private static func captureWindow(of name: String, to destination: CaptureDestination) async -> String? {
        if name.isEmpty {
            guard let target = await MainActor.run(body: { WindowEngine.targetWindow() }) else { return "no window to capture" }
            return await WindowCapture.capture(window: target.window, pid: target.pid, to: destination)
        }
        guard let found = await WindowEngine.waitForWindow(appNamed: name, timeout: 20) else {
            return "\(name) has no window yet (is it running?)"
        }
        return await WindowCapture.capture(window: found.window, pid: found.app.processIdentifier, to: destination)
    }

    static func applyAutoLayout() async -> StepOutcome {
        guard await MainActor.run(body: { WindowEngine.isTrusted }) else { return .failed(WindowEngine.notTrustedMessage) }
        let moved = await MainActor.run { AppDelegate.windows.applyAutoLayout() }
        return moved > 0 ? .ok : .failed("no running app matched an Auto Layout rule")
    }
}

extension WindowManager {
    @discardableResult
    func applyAutoLayout() -> Int { autoLayout.applyAll() }
}
