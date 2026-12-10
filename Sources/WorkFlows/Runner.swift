import AppKit

enum StepOutcome {
    case ok
    case failed(String)
}

/// Executes a single step. Deliberately not main-actor isolated so process waits never block the UI.
enum StepExecutor {
    static func execute(_ step: Step) async -> StepOutcome {
        let primary = step.primary.trimmingCharacters(in: .whitespacesAndNewlines)

        switch step.kind {
        case .wait:
            try? await Task.sleep(for: .seconds(step.amount))
            return .ok

        case .openApp:
            guard !primary.isEmpty else { return notConfigured }
            return outcome(await Shell.run("/usr/bin/open", ["-a", primary]))

        case .openAndArrangeApp:
            guard !primary.isEmpty, !step.secondary.isEmpty else { return notConfigured }
            let openRes = await Shell.run("/usr/bin/open", ["-a", primary])
            guard openRes.ok else { return outcome(openRes) }
            return await WindowSteps.arrange(step)

        case .quitApp:
            guard !primary.isEmpty else { return notConfigured }
            return await quitApp(named: primary)

        case .disconnectVPN:
            return await disconnectTunnelblick()

        case .openURL:
            guard !primary.isEmpty else { return notConfigured }
            let url = primary.contains("://") ? primary : "https://\(primary)"
            var args: [String] = []
            if !step.secondary.isEmpty { args += ["-a", step.secondary] }
            args.append(url)
            return outcome(await Shell.run("/usr/bin/open", args))

        case .bluetoothConnect:
            guard !primary.isEmpty else { return notConfigured }
            return await connectBluetooth(primary)

        case .audioOutput:
            guard !primary.isEmpty else { return notConfigured }
            return await switchAudioOutput(to: primary)

        case .setVolume:
            let level = max(0, min(100, Int(step.amount)))
            return outcome(await Shell.run("/usr/bin/osascript", ["-e", "set volume output volume \(level)"]))

        case .runShortcut:
            guard !primary.isEmpty else { return notConfigured }
            return outcome(await Shell.run("/usr/bin/shortcuts", ["run", primary], timeout: 120))

        case .runShell:
            guard !primary.isEmpty else { return notConfigured }
            return outcome(await Shell.run("/bin/zsh", ["-lc", primary], timeout: 120))

        case .arrangeWindow:
            return await WindowSteps.arrange(step)

        case .moveWindow:
            return await WindowSteps.move(step)

        case .captureWindow:
            return await WindowSteps.capture(step)

        case .applyAutoLayout:
            return await WindowSteps.applyAutoLayout()
        }
    }

    private static let notConfigured = StepOutcome.failed("not configured")

    private static func outcome(_ result: ShellResult) -> StepOutcome {
        if result.ok { return .ok }
        let message = result.output.isEmpty ? "exit code \(result.status)" : String(result.output.prefix(200))
        return .failed(message)
    }

    /// Asks every running copy of the app to quit (like ⌘Q) and waits briefly for it to go.
    /// Matches by display name or bundle id. An app that isn't running counts as done.
    private static func quitApp(named name: String) async -> StepOutcome {
        let pids: [pid_t] = await MainActor.run {
            let matches = NSWorkspace.shared.runningApplications.filter {
                $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
                    || $0.bundleIdentifier?.caseInsensitiveCompare(name) == .orderedSame
            }
            for app in matches { app.terminate() }
            return matches.map(\.processIdentifier)
        }
        guard !pids.isEmpty else { return .ok }

        for _ in 0..<20 {
            let allTerminated = await MainActor.run {
                pids.allSatisfy { NSRunningApplication(processIdentifier: $0)?.isTerminated ?? true }
            }
            if allTerminated { return .ok }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return .failed("still running after 10s (it may be asking to save changes)")
    }

    /// Checked first so AppleScript doesn't launch Tunnelblick just to tell it to disconnect.
    private static func disconnectTunnelblick() async -> StepOutcome {
        let running = await MainActor.run {
            NSWorkspace.shared.runningApplications.contains {
                $0.bundleIdentifier == "net.tunnelblick.tunnelblick"
            }
        }
        guard running else { return .ok }
        return outcome(await Shell.run("/usr/bin/osascript", ["-e", "tell application \"Tunnelblick\" to disconnect all"]))
    }

    private static func connectBluetooth(_ address: String) async -> StepOutcome {
        let power = await Shell.tool("blueutil", ["--power"])
        if power.status == 127 { return .failed("blueutil not installed (brew install blueutil)") }
        if power.output == "0" {
            _ = await Shell.tool("blueutil", ["--power", "1"])
            try? await Task.sleep(for: .seconds(2))
        }

        let connect = await Shell.tool("blueutil", ["--connect", address])
        if !connect.ok { return outcome(connect) }

        for _ in 0..<15 {
            let state = await Shell.tool("blueutil", ["--is-connected", address])
            if state.output == "1" { return .ok }
            try? await Task.sleep(for: .seconds(1))
        }
        return .failed("device did not report connected within 15s")
    }

    /// A freshly connected Bluetooth speaker takes a few seconds to appear as an audio device.
    private static func switchAudioOutput(to device: String) async -> StepOutcome {
        var last = ShellResult(status: 1, output: "")
        for _ in 0..<12 {
            last = await Shell.tool("SwitchAudioSource", ["-t", "output", "-s", device])
            if last.ok { return .ok }
            if last.status == 127 { return .failed("SwitchAudioSource not installed (brew install switchaudio-osx)") }
            try? await Task.sleep(for: .seconds(1.5))
        }
        return outcome(last)
    }
}

struct LogLine: Identifiable {
    enum Level { case info, ok, failed }
    let id = UUID()
    let level: Level
    let text: String
}

enum StepStatus: Equatable {
    case running
    case ok
    case failed(String)
}

@MainActor
final class Runner: ObservableObject {
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var runningName: String?
    @Published private(set) var runningWorkflowID: Workflow.ID?
    @Published private(set) var stepStatuses: [Step.ID: StepStatus] = [:]
    @Published private(set) var testingStepID: Step.ID?
    @Published private(set) var lastSummary: String?

    private var task: Task<Void, Never>?
    private let executeStep: (@Sendable (Step) async -> StepOutcome)?
    private let notifyUser: (@Sendable (String) async -> Void)?
    private let onToast: (@MainActor (String, String?, HUDToast.Style, TimeInterval?) -> Void)?
    let history: RunHistoryStore?

    init(
        executeStep: (@Sendable (Step) async -> StepOutcome)? = nil,
        notifyUser: (@Sendable (String) async -> Void)? = nil,
        onToast: (@MainActor (String, String?, HUDToast.Style, TimeInterval?) -> Void)? = nil,
        history: RunHistoryStore? = nil
    ) {
        self.executeStep = executeStep
        self.notifyUser = notifyUser
        self.onToast = onToast
        self.history = history
    }

    var isRunning: Bool { runningName != nil }

    static func executionBatches(for steps: [Step], parallel: Bool) -> [[Step]] {
        guard parallel else { return steps.map { [$0] } }
        var batches: [[Step]] = []
        var current: [Step] = []
        for step in steps {
            if step.kind == .wait {
                if !current.isEmpty {
                    batches.append(current)
                    current = []
                }
                batches.append([step])
            } else {
                current.append(step)
            }
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// `onFinish` runs after the last step and the completion notification, or right away if nothing runs.
    func run(_ workflow: Workflow, source: RunTriggerSource = .manual, onFinish: (() -> Void)? = nil) {
        guard !isRunning, testingStepID == nil else { return }
        let steps = workflow.steps.filter(\.isEnabled)
        guard !steps.isEmpty else {
            log = [LogLine(level: .failed, text: "“\(workflow.name)” has no enabled steps")]
            showToast("“\(workflow.name)” has no enabled steps", subtitle: nil, style: .error, duration: 2.2)
            onFinish?()
            return
        }

        let runStartedAt = Date()
        runningName = workflow.name
        runningWorkflowID = workflow.id
        stepStatuses = [:]
        log = [LogLine(level: .info, text: "Running “\(workflow.name)”")]

        let batches = Self.executionBatches(for: steps, parallel: workflow.runInParallel)
        let executor = executeStep

        task = Task {
            var failures = 0
            var completedCount = 0
            var stepRecords: [RunStepRecord] = []
            let layouts = AppDelegate.windows.store.allLayouts

            for batch in batches {
                if Task.isCancelled { break }
                if batch.count == 1, let step = batch.first {
                    let stepSummary = step.summary(layouts: layouts)
                    stepStatuses[step.id] = .running
                    showToast(
                        "Running “\(workflow.name)” (\(completedCount + 1)/\(steps.count))",
                        subtitle: stepSummary,
                        style: .loading,
                        duration: nil
                    )
                    let stepStartedAt = Date()
                    let outcome = if let executor {
                        await executor(step)
                    } else {
                        await StepExecutor.execute(step)
                    }
                    let stepDuration = Date().timeIntervalSince(stepStartedAt)
                    completedCount += 1
                    switch outcome {
                    case .ok:
                        stepStatuses[step.id] = .ok
                        log.append(LogLine(level: .ok, text: stepSummary))
                        stepRecords.append(RunStepRecord(summary: stepSummary, succeeded: true, errorMessage: nil, durationSeconds: stepDuration))
                    case .failed(let reason):
                        failures += 1
                        stepStatuses[step.id] = .failed(reason)
                        log.append(LogLine(level: .failed, text: "\(stepSummary): \(reason)"))
                        stepRecords.append(RunStepRecord(summary: stepSummary, succeeded: false, errorMessage: reason, durationSeconds: stepDuration))
                    }
                } else {
                    for step in batch {
                        stepStatuses[step.id] = .running
                    }
                    showToast(
                        "Running “\(workflow.name)” (\(batch.count) steps in parallel)",
                        subtitle: nil,
                        style: .loading,
                        duration: nil
                    )
                    let summaries = Dictionary(uniqueKeysWithValues: batch.map { ($0.id, $0.summary(layouts: layouts)) })
                    await withTaskGroup(of: (Step.ID, String, StepOutcome, Double).self) { group in
                        for step in batch {
                            let stepSummary = summaries[step.id] ?? step.summary
                            group.addTask {
                                let stepStartedAt = Date()
                                let outcome = if let executor {
                                    await executor(step)
                                } else {
                                    await StepExecutor.execute(step)
                                }
                                return (step.id, stepSummary, outcome, Date().timeIntervalSince(stepStartedAt))
                            }
                        }
                        for await (stepID, stepSummary, outcome, stepDuration) in group {
                            completedCount += 1
                            switch outcome {
                            case .ok:
                                stepStatuses[stepID] = .ok
                                log.append(LogLine(level: .ok, text: stepSummary))
                                stepRecords.append(RunStepRecord(summary: stepSummary, succeeded: true, errorMessage: nil, durationSeconds: stepDuration))
                            case .failed(let reason):
                                failures += 1
                                stepStatuses[stepID] = .failed(reason)
                                log.append(LogLine(level: .failed, text: "\(stepSummary): \(reason)"))
                                stepRecords.append(RunStepRecord(summary: stepSummary, succeeded: false, errorMessage: reason, durationSeconds: stepDuration))
                            }
                        }
                    }
                }
            }

            let runStatus: RunStatus
            let summary: String
            if Task.isCancelled {
                runStatus = .cancelled
                summary = "“\(workflow.name)” cancelled"
            } else if failures == 0 {
                runStatus = .succeeded
                summary = "“\(workflow.name)” finished"
            } else {
                runStatus = .failed
                summary = "“\(workflow.name)” finished with \(failures) failed step\(failures == 1 ? "" : "s")"
            }
            history?.append(
                WorkflowRunRecord(
                    workflowID: workflow.id,
                    workflowName: workflow.name,
                    workflowSymbol: workflow.symbol,
                    startedAt: runStartedAt,
                    finishedAt: Date(),
                    status: runStatus,
                    source: source,
                    stepRecords: stepRecords
                )
            )
            log.append(LogLine(level: failures == 0 ? .info : .failed, text: summary))
            lastSummary = summary
            runningName = nil
            runningWorkflowID = nil
            task = nil

            let toastStyle: HUDToast.Style = Task.isCancelled ? .info : (failures == 0 ? .success : .error)
            showToast(summary, subtitle: nil, style: toastStyle, duration: failures == 0 ? 2.2 : 3.5)

            if let notifyUser {
                await notifyUser(summary)
            } else {
                await Self.notify(summary)
            }
            if !Task.isCancelled {
                Self.closeVisibleWindows()
            }
            onFinish?()
        }
    }

    func runSingleStep(_ step: Step, onFinish: (() -> Void)? = nil) {
        guard !isRunning, testingStepID == nil else {
            onFinish?()
            return
        }
        testingStepID = step.id
        stepStatuses[step.id] = .running
        let stepSummary = step.summary(layouts: AppDelegate.windows.store.allLayouts)
        log.append(LogLine(level: .info, text: "Testing: \(stepSummary)"))
        showToast("Testing step", subtitle: stepSummary, style: .loading, duration: nil)

        task = Task {
            let outcome = if let executeStep {
                await executeStep(step)
            } else {
                await StepExecutor.execute(step)
            }
            switch outcome {
            case .ok:
                stepStatuses[step.id] = .ok
                log.append(LogLine(level: .ok, text: "\(stepSummary) (test passed)"))
                showToast("Step passed", subtitle: stepSummary, style: .success, duration: 2.0)
            case .failed(let reason):
                stepStatuses[step.id] = .failed(reason)
                log.append(LogLine(level: .failed, text: "\(stepSummary): \(reason)"))
                showToast("Step failed", subtitle: reason, style: .error, duration: 3.2)
            }
            testingStepID = nil
            task = nil
            onFinish?()
        }
    }

    private func showToast(_ title: String, subtitle: String?, style: HUDToast.Style, duration: TimeInterval?) {
        if let onToast {
            onToast(title, subtitle, style, duration)
        } else if notifyUser == nil {
            HUDToast.shared.show(title, subtitle: subtitle, style: style, duration: duration)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private static func closeVisibleWindows() {
        for window in NSApp?.windows ?? []
        where window.isVisible && window.level == .normal && !(window is NSPanel) {
            window.close()
        }
    }

    private static func notify(_ text: String) async {
        _ = await Shell.run("/usr/bin/osascript", [
            "-e", "on run argv",
            "-e", "display notification (item 1 of argv) with title (item 2 of argv)",
            "-e", "end run",
            "--", text, "WorkFlows"
        ])
    }
}
