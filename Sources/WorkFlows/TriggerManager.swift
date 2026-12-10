import AppKit
import CoreWLAN

/// Evaluates workflow triggers (display changes, Wi-Fi SSID transitions, Bluetooth connections,
/// and daily schedules) and launches matching workflows with a per-workflow cooldown.
@MainActor
final class TriggerManager: ObservableObject {
    private var lastDisplayCount: Int = NSScreen.screens.count
    private var lastSSID: String?
    private var lastConnectedBluetooth: Set<String> = []
    private var hasSeededBluetooth = false
    private var lastScheduledMinuteKey: [WorkflowTrigger.ID: String] = [:]
    private var lastTriggeredAt: [Workflow.ID: Date] = [:]

    private var screenObserver: NSObjectProtocol?
    private var displayDebounceTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var started = false

    static func currentWiFiSSID() -> String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    func start() {
        guard !started else { return }
        started = true
        lastDisplayCount = NSScreen.screens.count
        lastSSID = Self.currentWiFiSSID()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.scheduleDisplayCheck()
            }
        }

        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.hasEnabledTrigger(of: [.bluetoothDevice]) {
                self.lastConnectedBluetooth = await Self.fetchConnectedBluetooth()
                self.hasSeededBluetooth = true
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                await self.evaluatePeriodicTriggers()
            }
        }
    }

    private func hasEnabledTrigger(of kinds: Set<TriggerKind>) -> Bool {
        AppDelegate.store.workflows.contains { workflow in
            workflow.triggers.contains { $0.isEnabled && kinds.contains($0.kind) }
        }
    }

    private func scheduleDisplayCheck() {
        displayDebounceTask?.cancel()
        displayDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.evaluateDisplayTriggers()
        }
    }

    private func evaluateDisplayTriggers() {
        let count = NSScreen.screens.count
        let previous = lastDisplayCount
        lastDisplayCount = count
        guard count != previous else { return }

        for workflow in AppDelegate.store.workflows {
            for trigger in workflow.triggers where trigger.kind == .displayCount {
                if trigger.matchesDisplayCount(count, previousCount: previous) {
                    if fire(workflow: workflow, trigger: trigger) { return }
                }
            }
        }
    }

    private func evaluatePeriodicTriggers() async {
        let workflows = AppDelegate.store.workflows
        let needsSchedule = workflows.contains { $0.triggers.contains { $0.isEnabled && $0.kind == .schedule } }
        let needsWiFi = workflows.contains { $0.triggers.contains { $0.isEnabled && $0.kind == .wifiSSID } }
        let needsBluetooth = workflows.contains { $0.triggers.contains { $0.isEnabled && $0.kind == .bluetoothDevice } }

        guard needsSchedule || needsWiFi || needsBluetooth else {
            hasSeededBluetooth = false
            lastConnectedBluetooth = []
            return
        }

        if needsSchedule {
            let now = Date()
            let calendar = Calendar.current
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
            let minuteKey = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)-\(parts.hour ?? 0):\(parts.minute ?? 0)"

            for workflow in workflows {
                for trigger in workflow.triggers where trigger.kind == .schedule {
                    guard trigger.matchesSchedule(date: now, calendar: calendar),
                          lastScheduledMinuteKey[trigger.id] != minuteKey else { continue }
                    lastScheduledMinuteKey[trigger.id] = minuteKey
                    if fire(workflow: workflow, trigger: trigger) { return }
                }
            }
        }

        if needsWiFi {
            let currentSSID = Self.currentWiFiSSID()
            let previousSSID = lastSSID
            lastSSID = currentSSID

            for workflow in workflows {
                for trigger in workflow.triggers where trigger.kind == .wifiSSID {
                    if trigger.matchesWiFi(currentSSID, previousSSID: previousSSID) {
                        if fire(workflow: workflow, trigger: trigger) { return }
                    }
                }
            }
        }

        if needsBluetooth {
            let connected = await Self.fetchConnectedBluetooth()
            if !hasSeededBluetooth {
                lastConnectedBluetooth = connected
                hasSeededBluetooth = true
            } else {
                let previousConnected = lastConnectedBluetooth
                lastConnectedBluetooth = connected

                for workflow in workflows {
                    for trigger in workflow.triggers where trigger.kind == .bluetoothDevice {
                        if trigger.matchesBluetooth(connected: connected, previousConnected: previousConnected) {
                            if fire(workflow: workflow, trigger: trigger) { return }
                        }
                    }
                }
            }
        }
    }

    private static func fetchConnectedBluetooth() async -> Set<String> {
        let json = await Shell.tool("blueutil", ["--connected", "--format", "json"])
        let choices: [Choice]
        if json.ok {
            let parsed = Discovery.parseBluetoothJSON(json.output)
            if !parsed.isEmpty || json.output.trimmingCharacters(in: .whitespacesAndNewlines) == "[]" {
                choices = parsed
            } else {
                let plain = await Shell.tool("blueutil", ["--connected"])
                choices = plain.ok ? Discovery.parseBluetoothPlain(plain.output) : []
            }
        } else {
            let plain = await Shell.tool("blueutil", ["--connected"])
            choices = plain.ok ? Discovery.parseBluetoothPlain(plain.output) : []
        }

        var connected = Set<String>()
        for choice in choices {
            connected.insert(choice.value)
            connected.insert(choice.label)
        }
        return connected
    }

    @discardableResult
    private func fire(workflow: Workflow, trigger: WorkflowTrigger) -> Bool {
        if let last = lastTriggeredAt[workflow.id], Date().timeIntervalSince(last) < 30 {
            return false
        }
        guard !AppDelegate.runner.isRunning, AppDelegate.runner.testingStepID == nil else {
            return false
        }
        lastTriggeredAt[workflow.id] = Date()
        HUDToast.shared.show(
            "Trigger: \(trigger.summary)",
            subtitle: "Running “\(workflow.name)”",
            style: .info,
            duration: 2.5
        )
        AppDelegate.runner.run(workflow, source: .trigger)
        return true
    }
}
