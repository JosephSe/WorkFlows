import AppKit
import ApplicationServices

/// Auto Layout: remembers where each app's windows belong and puts them there when the app launches
/// or opens a new window.
@MainActor
final class AutoLayoutController {
    private let store: WindowStore
    private var observers: [pid_t: AXObserver] = [:]
    private var started = false

    var onError: ((String) -> Void)?

    fileprivate static weak var current: AutoLayoutController?

    init(store: WindowStore) {
        self.store = store
        Self.current = self
    }

    func start() {
        guard !started else { return }
        started = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { self?.launched(app) } }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { if let app { self?.observers[app.processIdentifier] = nil } }
        }
        refresh()
    }

    /// Call when the rules change: starts watching apps that now have a rule.
    func refresh() {
        guard WindowEngine.isTrusted else { return }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if rule(for: app) != nil { attach(to: app.processIdentifier) }
        }
    }

    private func rule(for app: NSRunningApplication) -> AutoRule? {
        guard store.settings.autoLayoutEnabled else { return nil }
        return store.settings.autoRules.first { rule in
            rule.isEnabled && !rule.appName.isEmpty
                && (app.localizedName?.caseInsensitiveCompare(rule.appName) == .orderedSame
                    || app.bundleIdentifier?.caseInsensitiveCompare(rule.appName) == .orderedSame)
        }
    }

    private func launched(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular, rule(for: app) != nil, WindowEngine.isTrusted else { return }
        attach(to: app.processIdentifier)
        // The app may have created its first window before the observer was attached.
        Task {
            let name = app.localizedName ?? app.bundleIdentifier ?? ""
            guard let found = await WindowEngine.waitForWindow(appNamed: name, timeout: 15) else { return }
            try? await Task.sleep(for: .milliseconds(400))
            place(found.window, of: found.app)
        }
    }

    private func attach(to pid: pid_t) {
        guard observers[pid] == nil else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid, autoLayoutCallback, &created) == .success, let observer = created else { return }
        let app = AXUIElementCreateApplication(pid)
        guard AXObserverAddNotification(observer, app, kAXWindowCreatedNotification as CFString, nil) == .success else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observers[pid] = observer
    }

    fileprivate func windowCreated(_ window: AXUIElement) {
        guard let pid = WindowEngine.pid(of: window), let app = NSRunningApplication(processIdentifier: pid),
              rule(for: app) != nil else { return }
        Task {
            // Give the app a moment to finish setting the window up before moving it.
            try? await Task.sleep(for: .milliseconds(400))
            place(window, of: app)
        }
    }

    private func place(_ window: AXUIElement, of app: NSRunningApplication) {
        guard let rule = rule(for: app), WindowEngine.subrole(window) == kAXStandardWindowSubrole,
              let layout = store.layout(id: rule.layoutID) else { return }
        if let error = WindowEngine.apply(layout, to: window, gutter: store.settings.gutter, display: rule.display) {
            onError?("\(app.localizedName ?? "App"): \(error)")
        }
    }

    /// Applies every enabled rule to the windows its app has open right now. Returns how many windows moved.
    @discardableResult
    func applyAll() -> Int {
        guard WindowEngine.isTrusted else { onError?(WindowEngine.notTrustedMessage); return 0 }
        var moved = 0
        for rule in store.settings.autoRules where rule.isEnabled {
            guard let app = WindowEngine.runningApp(named: rule.appName),
                  let layout = store.layout(id: rule.layoutID) else { continue }
            for window in WindowEngine.windows(forPID: app.processIdentifier) {
                if WindowEngine.apply(layout, to: window, gutter: store.settings.gutter, display: rule.display) == nil { moved += 1 }
            }
        }
        return moved
    }
}

private func autoLayoutCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    DispatchQueue.main.async {
        MainActor.assumeIsolated { AutoLayoutController.current?.windowCreated(element) }
    }
}
