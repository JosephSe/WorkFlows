import Foundation

enum StepKind: String, Codable, CaseIterable, Identifiable {
    case openApp, openAndArrangeApp, quitApp, disconnectVPN, openURL, bluetoothConnect, audioOutput, setVolume, runShortcut, runShell, wait
    case arrangeWindow, moveWindow, captureWindow, applyAutoLayout

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openApp: "Open App"
        case .openAndArrangeApp: "Open & Place App"
        case .quitApp: "Quit App"
        case .disconnectVPN: "Disconnect Tunnelblick VPN"
        case .openURL: "Open URL"
        case .bluetoothConnect: "Connect Bluetooth Device"
        case .audioOutput: "Set Audio Output"
        case .setVolume: "Set Volume"
        case .runShortcut: "Run Shortcut"
        case .runShell: "Run Shell Command"
        case .wait: "Wait"
        case .arrangeWindow: "Arrange Window"
        case .moveWindow: "Move Window"
        case .captureWindow: "Capture Window"
        case .applyAutoLayout: "Apply Auto Layout"
        }
    }

    var symbol: String {
        switch self {
        case .openApp: "app.badge"
        case .openAndArrangeApp: "app.badge.checkmark"
        case .quitApp: "xmark.app"
        case .disconnectVPN: "lock.open"
        case .openURL: "globe"
        case .bluetoothConnect: "headphones"
        case .audioOutput: "speaker.wave.2"
        case .setVolume: "slider.horizontal.3"
        case .runShortcut: "wand.and.stars"
        case .runShell: "terminal"
        case .wait: "hourglass"
        case .arrangeWindow: "rectangle.split.2x1"
        case .moveWindow: "arrow.up.left.and.arrow.down.right"
        case .captureWindow: "camera.viewfinder"
        case .applyAutoLayout: "rectangle.3.group"
        }
    }

    var hint: String? {
        switch self {
        case .openAndArrangeApp: "Opens the app (if not running), waits for its window, and places it with the chosen layout. Needs Accessibility access."
        case .quitApp: "Asks the app to quit, like ⌘Q. Apps with unsaved changes may still prompt and stay open. Not running counts as done."
        case .disconnectVPN: "Disconnects every active Tunnelblick connection. Does nothing if Tunnelblick isn't running. macOS asks once to let WorkFlows control Tunnelblick."
        case .bluetoothConnect: "Needs blueutil: brew install blueutil"
        case .audioOutput: "Needs switchaudio-osx: brew install switchaudio-osx. Retries for ~18s while the speaker connects."
        case .runShortcut: "For Focus / Do Not Disturb, make a Shortcut with the “Set Focus” action and pick it here."
        case .arrangeWindow: "Waits up to 20s for the app's window, then places it with a layout. Put it after the Open App step. Needs Accessibility access."
        case .moveWindow: "Moves the app's window to an edge, corner or the centre without resizing it. Needs Accessibility access."
        case .captureWindow: "Saves a picture of the app's window to the Desktop or the clipboard. Leave the app blank for the window you were last using. Needs Screen Recording access."
        case .applyAutoLayout: "Applies every Auto Layout rule to the windows that are open right now."
        default: nil
        }
    }
}

/// One action in a workflow. The three generic fields are interpreted per `kind`:
///   openApp           primary = app name
///   openAndArrangeApp primary = app name, secondary = layout id, amount = display (0 = the window's own display)
///   quitApp           primary = app name
///   openURL           primary = URL, secondary = browser app name ("" = system default)
///   bluetoothConnect  primary = device address, secondary = display name
///   audioOutput       primary = output device name
///   setVolume         amount  = 0...100
///   runShortcut       primary = shortcut name
///   runShell          primary = command (run with zsh -lc)
///   wait              amount  = seconds
///   arrangeWindow     primary = app name, secondary = layout id, amount = display (0 = the window's own display)
///   moveWindow        primary = app name, secondary = QuickPosition raw value
///   captureWindow     primary = app name ("" = last used window), secondary = "desktop" or "clipboard"
///   applyAutoLayout   (no fields)
struct Step: Identifiable, Codable, Hashable {
    var id = UUID()
    var kind: StepKind
    var isEnabled = true
    var primary = ""
    var secondary = ""
    var amount = 0.0

    static func new(_ kind: StepKind) -> Step {
        switch kind {
        case .wait: Step(kind: kind, amount: 5)
        case .setVolume: Step(kind: kind, amount: 30)
        case .openAndArrangeApp, .arrangeWindow: Step(kind: kind, secondary: BuiltInLayouts.prefix + "left-half")
        case .moveWindow: Step(kind: kind, secondary: QuickPosition.center.rawValue)
        case .captureWindow: Step(kind: kind, secondary: CaptureDestination.desktop.rawValue)
        default: Step(kind: kind)
        }
    }

    private func layoutName(in layouts: [Layout]) -> String {
        layouts.first { $0.id == secondary }?.name ?? (secondary.hasPrefix(BuiltInLayouts.prefix) ? secondary : "custom layout")
    }

    var summary: String { summary(layouts: BuiltInLayouts.all) }

    func summary(layouts: [Layout]) -> String {
        switch kind {
        case .openApp: "Open \(primary)"
        case .openAndArrangeApp: "Open & place \(primary) → \(layoutName(in: layouts))"
        case .quitApp: "Quit \(primary)"
        case .disconnectVPN: "Disconnect Tunnelblick VPN"
        case .openURL: secondary.isEmpty ? "Open \(primary)" : "Open \(primary) in \(secondary)"
        case .bluetoothConnect: "Connect \(secondary.isEmpty ? primary : secondary)"
        case .audioOutput: "Audio output → \(primary)"
        case .setVolume: "Volume \(Int(amount))%"
        case .runShortcut: "Shortcut “\(primary)”"
        case .runShell: "Shell: \(primary.prefix(40))"
        case .wait: "Wait \(Int(amount))s"
        case .arrangeWindow: "Arrange \(primary) → \(layoutName(in: layouts))"
        case .moveWindow: "Move \(primary) → \(QuickPosition(rawValue: secondary)?.title ?? secondary)"
        case .captureWindow: "Capture \(primary.isEmpty ? "last used window" : primary) → \(secondary == "clipboard" ? "clipboard" : "Desktop")"
        case .applyAutoLayout: "Apply Auto Layout"
        }
    }
}

enum TriggerKind: String, Codable, CaseIterable, Identifiable {
    case displayCount, wifiSSID, bluetoothDevice, schedule

    var id: String { rawValue }

    var title: String {
        switch self {
        case .displayCount: "Display Change"
        case .wifiSSID: "Wi-Fi Network"
        case .bluetoothDevice: "Bluetooth Device"
        case .schedule: "Daily Schedule"
        }
    }

    var symbol: String {
        switch self {
        case .displayCount: "display.2"
        case .wifiSSID: "wifi"
        case .bluetoothDevice: "headphones"
        case .schedule: "clock"
        }
    }
}

struct WorkflowTrigger: Identifiable, Codable, Hashable {
    var id = UUID()
    var kind: TriggerKind
    var isEnabled = true
    var displayCount: Int = 2
    var ssid: String = ""
    var bluetoothDevice: String = ""
    var hour: Int = 9
    var minute: Int = 0
    /// Calendar weekday numbers (1 = Sunday ... 7 = Saturday); empty means every day.
    var weekdays: [Int] = [2, 3, 4, 5, 6]

    var summary: String {
        switch kind {
        case .displayCount:
            return displayCount <= 1 ? "1 display (Laptop)" : "\(displayCount)+ displays connected"
        case .wifiSSID:
            let trimmed = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Wi-Fi: (unset)" : "Wi-Fi “\(trimmed)”"
        case .bluetoothDevice:
            let trimmed = bluetoothDevice.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Bluetooth: (unset)" : "Bluetooth “\(trimmed)”"
        case .schedule:
            return String(format: "%02d:%02d", hour, minute)
        }
    }

    func matchesSchedule(date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return false }
        let components = calendar.dateComponents([.hour, .minute, .weekday], from: date)
        guard components.hour == hour, components.minute == minute else { return false }
        if weekdays.isEmpty { return true }
        guard let weekday = components.weekday else { return false }
        return weekdays.contains(weekday)
    }

    func matchesDisplayCount(_ count: Int, previousCount: Int?) -> Bool {
        guard isEnabled, let previousCount, previousCount != count else { return false }
        let matchesCurrent = displayCount <= 1 ? count == 1 : count >= displayCount
        let matchedPrevious = displayCount <= 1 ? previousCount == 1 : previousCount >= displayCount
        return matchesCurrent && !matchedPrevious
    }

    func matchesWiFi(_ currentSSID: String?, previousSSID: String?) -> Bool {
        guard isEnabled else { return false }
        let target = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return false }
        let current = currentSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let previous = previousSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return current.caseInsensitiveCompare(target) == .orderedSame
            && previous.caseInsensitiveCompare(target) != .orderedSame
    }

    func matchesBluetooth(connected: Set<String>, previousConnected: Set<String>) -> Bool {
        guard isEnabled else { return false }
        let target = bluetoothDevice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return false }
        let currentSet = Set(connected.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let previousSet = Set(previousConnected.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return currentSet.subtracting(previousSet).contains(target)
    }
}

struct Workflow: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var symbol = "bolt.fill"
    var steps: [Step] = []
    var runInParallel: Bool = false
    var triggers: [WorkflowTrigger] = []

    init(
        id: UUID = UUID(),
        name: String,
        symbol: String = "bolt.fill",
        steps: [Step] = [],
        runInParallel: Bool = false,
        triggers: [WorkflowTrigger] = []
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.steps = steps
        self.runInParallel = runInParallel
        self.triggers = triggers
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, steps, runInParallel, triggers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol) ?? "bolt.fill"
        steps = try c.decodeIfPresent([Step].self, forKey: .steps) ?? []
        runInParallel = try c.decodeIfPresent(Bool.self, forKey: .runInParallel) ?? false
        triggers = try c.decodeIfPresent([WorkflowTrigger].self, forKey: .triggers) ?? []
    }

    static let stopWork = Workflow(name: "Stop Work", symbol: "moon.fill", steps: [
        Step(kind: .quitApp, primary: "Microsoft Teams"),
        Step(kind: .quitApp, primary: "Slack"),
        Step(kind: .disconnectVPN),
        Step(kind: .quitApp, isEnabled: false, primary: "Microsoft Outlook"),
        Step(kind: .runShortcut, isEnabled: false, primary: "Personal Focus"),
    ])

    /// Seeded on first launch. Steps that need machine-specific values start disabled.
    static let defaults: [Workflow] = [
        Workflow(name: "Start Work", symbol: "briefcase.fill", steps: [
            Step(kind: .openURL, primary: "https://outlook.office.com/mail", secondary: "Microsoft Edge"),
            Step(kind: .openApp, primary: "Microsoft Teams"),
            Step(kind: .openApp, primary: "Slack"),
            Step(kind: .arrangeWindow, isEnabled: false, primary: "Microsoft Teams", secondary: BuiltInLayouts.prefix + "left-half"),
            Step(kind: .arrangeWindow, isEnabled: false, primary: "Slack", secondary: BuiltInLayouts.prefix + "right-half"),
            Step(kind: .bluetoothConnect, isEnabled: false),
            Step(kind: .audioOutput, isEnabled: false),
            Step(kind: .setVolume, amount: 30),
            Step(kind: .runShortcut, isEnabled: false, primary: "Work Focus"),
        ]),
        Workflow(name: "Start Timepass", symbol: "gamecontroller.fill", steps: [
            Step(kind: .openURL, primary: "https://www.youtube.com"),
            Step(kind: .bluetoothConnect, isEnabled: false),
            Step(kind: .audioOutput, isEnabled: false),
            Step(kind: .setVolume, amount: 50),
        ]),
        stopWork,
    ]
}

struct Choice: Identifiable, Hashable {
    var label: String
    var value: String
    var id: String { value }
}
