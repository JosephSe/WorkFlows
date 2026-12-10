import SwiftUI

/// Receives `workflows://run/<id>` (sent by the Spotlight launcher apps), including on a cold launch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let store = Store()
    @MainActor static let history = RunHistoryStore()
    @MainActor static let runner = Runner(history: history)
    @MainActor static let windows = WindowManager()
    @MainActor static let triggers = TriggerManager()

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
        Self.triggers.start()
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
            Self.runner.run(next, source: .spotlight) { [weak self] in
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
    @StateObject private var history = AppDelegate.history
    @StateObject private var runner = AppDelegate.runner
    @StateObject private var windows = AppDelegate.windows
    @StateObject private var windowStore = AppDelegate.windows.store
    @StateObject private var loginItem = LoginItem()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(loginItem: loginItem)
                .environmentObject(store)
                .environmentObject(history)
                .environmentObject(runner)
                .environmentObject(windows)
                .environmentObject(windowStore)
        } label: {
            Image(systemName: runner.isRunning ? "hourglass.circle.fill" : "bolt.circle.fill")
        }
        .menuBarExtraStyle(.window)

        Window("WorkFlows", id: "main") {
            MainWindowView()
                .environmentObject(store)
                .environmentObject(history)
                .environmentObject(runner)
                .environmentObject(windowStore)
                .environmentObject(windows)
                .frame(minWidth: 940, minHeight: 600)
        }
        .defaultSize(width: 1040, height: 680)
    }
}
