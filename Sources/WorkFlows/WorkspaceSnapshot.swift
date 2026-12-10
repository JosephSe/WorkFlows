import AppKit
import ApplicationServices

struct CapturedWindow: Equatable {
    let appName: String
    let frame: CGRect
    let visibleArea: CGRect
    let display: Int
}

/// Captures the user's open windows (and optionally current audio output) and turns them into
/// either a repeatable Workflow or Auto Layout rules, reusing matching built-in/custom layouts.
enum WorkspaceSnapshot {
    /// Returns the first layout whose resolved frame matches `frame` within `tolerance` (fraction of screen area).
    static func matchLayout(
        for frame: CGRect,
        in area: CGRect,
        layouts: [Layout],
        tolerance: CGFloat = 0.05
    ) -> Layout? {
        guard area.width > 0, area.height > 0 else { return nil }
        var bestLayout: Layout?
        var bestDelta = CGFloat.greatestFiniteMagnitude

        for layout in layouts {
            let target = layout.resolve(in: area)
            let delta = max(
                abs(target.minX - frame.minX) / area.width,
                abs(target.minY - frame.minY) / area.height,
                abs(target.width - frame.width) / area.width,
                abs(target.height - frame.height) / area.height
            )
            if delta <= tolerance && delta < bestDelta {
                bestDelta = delta
                bestLayout = layout
            }
        }
        return bestLayout
    }

    /// Creates a custom percentage-based layout matching `frame` inside `area`.
    static func makeCustomLayout(for frame: CGRect, in area: CGRect, appName: String) -> Layout {
        guard area.width > 0, area.height > 0 else {
            return Layout(id: UUID().uuidString, name: "\(appName) Layout", kind: .advanced)
        }
        let clamp = { (v: Double, low: Double, high: Double) in min(max(v, low), high) }
        let xPct = clamp(Double((frame.minX - area.minX) / area.width * 100).rounded(), 0, 100)
        let yPct = clamp(Double((frame.minY - area.minY) / area.height * 100).rounded(), 0, 100)
        let wPct = clamp(Double(frame.width / area.width * 100).rounded(), 5, 100)
        let hPct = clamp(Double(frame.height / area.height * 100).rounded(), 5, 100)

        return Layout(
            id: UUID().uuidString,
            name: "\(appName) (\(Int(wPct))×\(Int(hPct))%)",
            kind: .advanced,
            x: .percent(xPct),
            y: .percent(yPct),
            width: .percent(wPct),
            height: .percent(hPct)
        )
    }

    static func resolveLayout(
        for window: CapturedWindow,
        existing: [Layout],
        created: inout [Layout]
    ) -> Layout {
        if let matched = matchLayout(for: window.frame, in: window.visibleArea, layouts: existing + created) {
            return matched
        }
        let custom = makeCustomLayout(for: window.frame, in: window.visibleArea, appName: window.appName)
        created.append(custom)
        return custom
    }

    static func buildWorkflow(
        from windows: [CapturedWindow],
        existingLayouts: [Layout],
        audioOutput: String? = nil,
        name: String
    ) -> (workflow: Workflow, newLayouts: [Layout]) {
        let sorted = windows.sorted { lhs, rhs in
            if lhs.display != rhs.display { return lhs.display < rhs.display }
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
        }

        var created: [Layout] = []
        var steps: [Step] = []

        for window in sorted {
            let layout = resolveLayout(for: window, existing: existingLayouts, created: &created)
            steps.append(Step(kind: .openApp, primary: window.appName))
            steps.append(Step(
                kind: .arrangeWindow,
                primary: window.appName,
                secondary: layout.id,
                amount: Double(window.display)
            ))
        }

        if let audioOutput, !audioOutput.isEmpty {
            steps.append(Step(kind: .audioOutput, primary: audioOutput))
        }

        return (Workflow(name: name, symbol: "laptopcomputer", steps: steps), created)
    }

    static func buildAutoRules(
        from windows: [CapturedWindow],
        existingRules: [AutoRule],
        existingLayouts: [Layout]
    ) -> (rules: [AutoRule], newLayouts: [Layout]) {
        var rules = existingRules
        var created: [Layout] = []

        for window in windows {
            let layout = resolveLayout(for: window, existing: existingLayouts, created: &created)
            if let index = rules.firstIndex(where: {
                $0.appName.caseInsensitiveCompare(window.appName) == .orderedSame
            }) {
                rules[index].layoutID = layout.id
                rules[index].display = window.display
                rules[index].isEnabled = true
            } else {
                rules.append(AutoRule(appName: window.appName, layoutID: layout.id, display: window.display))
            }
        }

        return (rules, created)
    }

    @MainActor
    static func captureOpenWindows() -> [CapturedWindow] {
        let screens = NSScreen.screens
        var seenApps = Set<String>()
        var captured: [CapturedWindow] = []

        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  let name = app.localizedName,
                  !name.isEmpty,
                  seenApps.insert(name.lowercased()).inserted,
                  let window = WindowEngine.windows(forPID: app.processIdentifier).first,
                  let frame = WindowEngine.frame(of: window),
                  let screen = WindowEngine.screen(containing: frame) else {
                continue
            }

            let area = WindowEngine.visibleArea(of: screen)
            let display: Int
            if screens.count > 1, let idx = screens.firstIndex(of: screen) {
                display = idx + 1
            } else {
                display = 0
            }
            captured.append(CapturedWindow(appName: name, frame: frame, visibleArea: area, display: display))
        }
        return captured
    }

    @MainActor
    @discardableResult
    static func snapshotToWorkflow(store: Store, windowStore: WindowStore) async -> Workflow? {
        let windows = captureOpenWindows()
        guard !windows.isEmpty else {
            HUDToast.shared.show(
                "No open windows captured",
                subtitle: AXIsProcessTrusted() ? "Open at least one app window first" : "Grant Accessibility access in System Settings",
                style: .error,
                duration: 3.2
            )
            return nil
        }

        let audio = await Discovery.currentAudioOutput()
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let name = "Workspace \(formatter.string(from: Date()))"

        let result = buildWorkflow(
            from: windows,
            existingLayouts: windowStore.allLayouts,
            audioOutput: audio,
            name: name
        )
        if !result.newLayouts.isEmpty {
            windowStore.settings.customLayouts.append(contentsOf: result.newLayouts)
        }
        store.workflows.append(result.workflow)
        store.pendingSelection = result.workflow.id

        HUDToast.shared.show(
            "Captured \(windows.count) window\(windows.count == 1 ? "" : "s")",
            subtitle: "Saved to “\(result.workflow.name)”",
            style: .success
        )
        return result.workflow
    }

    @MainActor
    @discardableResult
    static func snapshotToAutoRules(windowStore: WindowStore) -> Int {
        let windows = captureOpenWindows()
        guard !windows.isEmpty else {
            HUDToast.shared.show(
                "No open windows captured",
                subtitle: AXIsProcessTrusted() ? "Open at least one app window first" : "Grant Accessibility access in System Settings",
                style: .error,
                duration: 3.2
            )
            return 0
        }

        let result = buildAutoRules(
            from: windows,
            existingRules: windowStore.settings.autoRules,
            existingLayouts: windowStore.allLayouts
        )
        if !result.newLayouts.isEmpty {
            windowStore.settings.customLayouts.append(contentsOf: result.newLayouts)
        }
        windowStore.settings.autoRules = result.rules

        HUDToast.shared.show(
            "Captured \(windows.count) window\(windows.count == 1 ? "" : "s")",
            subtitle: "Updated Auto Layout rules",
            style: .success
        )
        return windows.count
    }

    @MainActor
    @discardableResult
    static func captureLayoutFromWindow(appName: String, windowStore: WindowStore) -> Layout? {
        guard WindowEngine.isTrusted else {
            WindowEngine.requestTrust()
            HUDToast.shared.show(
                "Accessibility access required",
                subtitle: "Enable WorkFlows in System Settings → Accessibility",
                style: .error,
                duration: 3.2
            )
            return nil
        }

        let windows = captureOpenWindows()
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let match: CapturedWindow? = if trimmed.isEmpty {
            windows.first
        } else {
            windows.first { $0.appName.caseInsensitiveCompare(trimmed) == .orderedSame }
        }

        guard let window = match else {
            HUDToast.shared.show(
                "No matching window found",
                subtitle: trimmed.isEmpty ? "Open a window first" : "Open “\(trimmed)” first",
                style: .error
            )
            return nil
        }

        var created: [Layout] = []
        let layout = resolveLayout(for: window, existing: windowStore.allLayouts, created: &created)
        if !created.isEmpty {
            windowStore.settings.customLayouts.append(contentsOf: created)
        }
        HUDToast.shared.show("Selected layout “\(layout.name)”", style: .success)
        return layout
    }
}
