import SwiftUI

/// Receives `workflows://run/<id>` (sent by the Spotlight launcher apps), including on a cold launch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let store = Store()
    @MainActor static let runner = Runner()
    @MainActor static let windows = WindowManager()

    private var launchedAt = Date()
    private var finishedLaunching = false
    private var pendingURLWorkflows: [Workflow] = []
    private var terminateWhenQueueDrains = false

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        launchedAt = Date()
        finishedLaunching = true
        Self.store.syncLaunchers()
        Self.windows.store.onDeleteLayout = { id in
            Self.store.clearDeletedLayout(id: id)
        }
        Self.windows.start()
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        Self.store.flushSave()
        Self.windows.store.flushSave()
    }

    @MainActor
    private var hasVisibleNormalWindow: Bool {
        NSApp.windows.contains { $0.isVisible && $0.level == .normal && !($0 is NSPanel) }
    }

    /// A workflow URL that arrives while the app is starting up means a Spotlight launcher started it,
    /// so the app has no reason to stay: it quits once the queued workflow(s) finish. If the app was
    /// already running (the user opened it, or it's a login item), it stays.
    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        let coldURLLaunch = !finishedLaunching || (!hasVisibleNormalWindow && Date().timeIntervalSince(launchedAt) < 1.0)
        if coldURLLaunch && !hasVisibleNormalWindow {
            terminateWhenQueueDrains = true
        }
        let matching = urls.compactMap { Launchers.workflow(for: $0, in: Self.store.workflows) }
        pendingURLWorkflows.append(contentsOf: matching)
        drainURLQueue()
    }

    @MainActor
    private func drainURLQueue() {
        guard !Self.runner.isRunning else { return }
        if !pendingURLWorkflows.isEmpty {
            let next = pendingURLWorkflows.removeFirst()
            Self.runner.run(next) { [weak self] in
                self?.drainURLQueue()
            }
        } else if terminateWhenQueueDrains {
            terminateWhenQueueDrains = false
            if !hasVisibleNormalWindow {
                NSApp.terminate(nil)
            }
        }
    }
}

@main
struct WorkFlowsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppDelegate.store
    @StateObject private var runner = AppDelegate.runner
    @StateObject private var windows = AppDelegate.windows
    @StateObject private var windowStore = AppDelegate.windows.store
    @StateObject private var loginItem = LoginItem()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            ForEach(store.workflows) { workflow in
                Button {
                    runner.run(workflow)
                } label: {
                    Label(workflow.name, systemImage: workflow.symbol)
                }
                .disabled(runner.isRunning)
            }

            Divider()

            windowMenu

            Divider()

            if let name = runner.runningName {
                Text("Running “\(name)”…")
                Button("Cancel") { runner.cancel() }
            } else if let summary = runner.lastSummary {
                Text(summary)
            }

            Divider()

            Button("Snapshot Current Workspace") {
                Task {
                    if await WorkspaceSnapshot.snapshotToWorkflow(store: store, windowStore: windowStore) != nil {
                        openWindow(id: "editor")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
            Button("Edit Workflows…") {
                openWindow(id: "editor")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",")

            Toggle("Launch at Login", isOn: Binding(
                get: { loginItem.isEnabled },
                set: { loginItem.set($0) }
            ))
            if let error = loginItem.errorMessage {
                Text(error)
            }

            Divider()

            Button("Quit WorkFlows") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: runner.isRunning ? "hourglass.circle.fill" : "bolt.circle.fill")
        }

        Window("WorkFlows", id: "editor") {
            EditorView()
                .environmentObject(store)
                .environmentObject(runner)
                .environmentObject(windowStore)
                .frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 920, height: 640)

        Window("Window Manager", id: "windows") {
            WindowManagerView()
                .environmentObject(windowStore)
        }
        .defaultSize(width: 860, height: 620)
    }

    @ViewBuilder
    private var windowMenu: some View {
        Menu("Windows") {
            if !WindowEngine.isTrusted {
                Button("Allow Accessibility Access…") { WindowEngine.requestTrust() }
                Divider()
            }

            Menu("Layout Window") {
                ForEach(windowStore.panelLayouts(for: windowStore.settings.viewMode)) { layout in
                    Button(layout.name) { windows.perform(ActionID.layout(layout.id)) }
                }
            }
            Menu("Move Window") {
                ForEach(QuickPosition.allCases) { position in
                    Button(position.title) { windows.perform(ActionID.position(position)) }
                }
            }
            Button("Quick Layout…") { windows.perform(ActionID.quickLayout) }
            Button("Undo Last Move") { windows.perform(ActionID.undoMove) }

            Menu("Capture Window") {
                Button("Save to Desktop") { windows.perform(ActionID.captureDesktop) }
                Button("Copy to Clipboard") { windows.perform(ActionID.captureClipboard) }
            }

            Divider()

            Toggle("Layout Panel When Dragging", isOn: $windowStore.settings.dragEnabled)
            Picker("Panel Style", selection: $windowStore.settings.viewMode) {
                ForEach(ViewMode.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Auto Layout", isOn: $windowStore.settings.autoLayoutEnabled)
            Button("Apply Auto Layout Now") { windows.perform(ActionID.autoLayout) }

            Divider()

            Button("Window Manager…") {
                openWindow(id: "windows")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        if let message = windows.status {
            Text(message)
        }
    }
}
