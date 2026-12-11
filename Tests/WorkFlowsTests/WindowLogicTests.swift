import Testing
import Foundation
import CoreGraphics
@testable import WorkFlows

@Suite struct LayoutMathTests {
    let area = CGRect(x: 100, y: 50, width: 1200, height: 800)

    @Test func halvesSplitTheAreaExactly() {
        let left = BuiltInLayouts.all.first { $0.id == "builtin.left-half" }!.resolve(in: area)
        let right = BuiltInLayouts.all.first { $0.id == "builtin.right-half" }!.resolve(in: area)
        #expect(left == CGRect(x: 100, y: 50, width: 600, height: 800))
        #expect(right == CGRect(x: 700, y: 50, width: 600, height: 800))
    }

    @Test func gridSpanCoversMultipleCells() {
        let twoThirds = BuiltInLayouts.all.first { $0.id == "builtin.right-two-thirds" }!.resolve(in: area)
        #expect(twoThirds == CGRect(x: 500, y: 50, width: 800, height: 800))
    }

    @Test func advancedMixesPercentAndPoints() {
        var layout = Layout(name: "t", kind: .advanced)
        layout.x = .percent(50); layout.y = .percent(0)
        layout.width = Dimension(value: 400, unit: .points); layout.height = .percent(50)
        #expect(layout.resolve(in: area) == CGRect(x: 700, y: 50, width: 400, height: 400))
    }

    @Test func advancedIsKeptOnScreen() {
        var layout = Layout(name: "t", kind: .advanced)
        layout.x = .percent(95); layout.y = .percent(95)
        layout.width = .percent(50); layout.height = .percent(50)
        let r = layout.resolve(in: area)
        #expect(r.maxX <= area.maxX && r.maxY <= area.maxY && r.minX >= area.minX && r.minY >= area.minY)
    }

    @Test func everyBuiltInFitsInsideTheArea() {
        for layout in BuiltInLayouts.all {
            let r = layout.resolve(in: area)
            #expect(area.contains(r), "\(layout.name)")
            #expect(r.width > 0 && r.height > 0)
        }
    }

    @Test @MainActor func gutterIsFullOnScreenEdgesAndHalfBetweenWindows() {
        let left = BuiltInLayouts.all.first { $0.id == "builtin.left-half" }!.resolve(in: area)
        let right = BuiltInLayouts.all.first { $0.id == "builtin.right-half" }!.resolve(in: area)
        let l = WindowEngine.inset(left, in: area, gutter: 10)
        let r = WindowEngine.inset(right, in: area, gutter: 10)
        #expect(l.minX - area.minX == 10)          // screen edge
        #expect(r.minX - l.maxX == 10)             // between the two windows
        #expect(area.maxX - r.maxX == 10)
        #expect(WindowEngine.inset(left, in: area, gutter: 0) == left)
    }

    @Test func previewIsNormalised() {
        let p = BuiltInLayouts.all.first { $0.id == "builtin.bottom-right" }!.preview
        #expect(p == CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
    }

    @Test @MainActor func appKitRectFlipsAroundPrimaryHeight() {
        let primaryHeight: CGFloat = 900
        let area = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let topHalfAX = BuiltInLayouts.all.first { $0.id == "builtin.top-half" }!.resolve(in: area)
        let bottomHalfAX = BuiltInLayouts.all.first { $0.id == "builtin.bottom-half" }!.resolve(in: area)
        let topAppKit = WindowEngine.appKitRect(topHalfAX, primaryHeight: primaryHeight)
        let bottomAppKit = WindowEngine.appKitRect(bottomHalfAX, primaryHeight: primaryHeight)

        #expect(topAppKit.minY > bottomAppKit.minY)
        #expect(topAppKit.size == topHalfAX.size)
        #expect(topAppKit.minX == topHalfAX.minX)
        #expect(CGRect(x: topAppKit.minX, y: primaryHeight - topAppKit.maxY,
                       width: topAppKit.width, height: topAppKit.height) == topHalfAX)
    }

    @Test func undoStackIsLIFOAndBounded() {
        var stack = UndoStack<Int>(limit: 3)
        #expect(stack.isEmpty)
        #expect(stack.pop() == nil)

        stack.push(1)
        stack.push(2)
        stack.push(3)
        stack.push(4)
        #expect(stack.count == 3)
        #expect(stack.pop() == 4)
        #expect(stack.pop() == 3)
        #expect(stack.pop() == 2)
        #expect(stack.pop() == nil)
    }
}

@Suite struct SettingsTests {
    @Test func oldOrPartialFilesStillLoad() throws {
        let decoded = try JSONDecoder().decode(WindowSettings.self, from: Data(#"{"gutter": 12}"#.utf8))
        #expect(decoded.gutter == 12)
        #expect(decoded.dragEnabled)
        #expect(decoded.showGhostPreview)
        #expect(decoded.groups.count == 2)
    }

    @Test func roundTrips() throws {
        var s = WindowSettings()
        s.showGhostPreview = false
        s.hotkeys[ActionID.quickLayout] = Hotkey(keyCode: 12, modifiers: 4096)
        s.autoRules = [AutoRule(appName: "Slack")]
        s.customLayouts = [Layout(name: "Mine")]
        let back = try JSONDecoder().decode(WindowSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func tokensAreLongAndDifferent() {
        #expect(WindowSettings.makeToken().count == 32)
        #expect(WindowSettings.makeToken() != WindowSettings.makeToken())
    }

    @Test func builtInGroupsPointAtRealLayouts() {
        let ids = Set(BuiltInLayouts.all.map(\.id))
        for group in LayoutGroup.defaults() {
            for id in group.layoutIDs { #expect(ids.contains(id), "\(group.name): \(id)") }
        }
    }
}

@Suite struct StepTests {
    @Test func oldWorkflowFilesDecodeAndNewStepsRoundTrip() throws {
        let old = #"[{"id":"00000000-0000-0000-0000-000000000001","name":"A","symbol":"bolt.fill","steps":[{"id":"00000000-0000-0000-0000-000000000002","kind":"openApp","isEnabled":true,"primary":"Slack","secondary":"","amount":0}]}]"#
        let flows = try JSONDecoder().decode([Workflow].self, from: Data(old.utf8))
        #expect(flows[0].steps[0].kind == .openApp)

        let step = Step.new(.arrangeWindow)
        let back = try JSONDecoder().decode(Step.self, from: JSONEncoder().encode(step))
        #expect(back.kind == .arrangeWindow && back.secondary == "builtin.left-half")
    }

    @Test func newStepsHaveSummariesAndTitles() {
        for kind in [StepKind.arrangeWindow, .moveWindow, .captureWindow, .applyAutoLayout] {
            #expect(!kind.title.isEmpty && !Step.new(kind).summary.isEmpty)
        }
        #expect(Step(kind: .arrangeWindow, primary: "Slack", secondary: "builtin.right-half").summary == "Arrange Slack → Right Half")
    }

    @Test func unconfiguredWindowStepsFailCleanlyInsteadOfCrashing() async {
        let outcome = await StepExecutor.execute(Step(kind: .moveWindow))
        if case .failed = outcome {} else { Issue.record("expected a failure") }
    }

    @Test func keyNamesDisplayModifiersInMacOrder() {
        #expect(KeyNames.display(Hotkey(keyCode: 123, modifiers: 4096 | 2048)) == "⌃⌥←")
    }
}

@Suite struct HighPriorityFixTests {
    @Test func shellRunCancelsPromptly() async {
        let start = Date()
        let task = Task {
            await Shell.run("/bin/sleep", ["30"], timeout: 30)
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        _ = await task.value
        #expect(Date().timeIntervalSince(start) < 3.0)
    }

    @MainActor
    @Test func jsStringLiteralEscapesUnsafeCharacters() {
        let raw = "tok\"\\'\n\r</script>"
        let escaped = RemoteServer.jsStringLiteral(raw)
        #expect(escaped.hasPrefix("\"") && escaped.hasSuffix("\""))
        #expect(!escaped.contains("</script>"))
        #expect(escaped.contains("\\u003c"))
        #expect(!escaped.contains("\n") && !escaped.contains("\r"))
    }
}

@Suite struct MediumPriorityFixTests {
    @MainActor
    @Test func windowCaptureSanitizesNamesAndAvoidsCollisions() throws {
        #expect(WindowCapture.sanitizedFileComponent("Foo/Bar:Baz\\Qux\n") == "Foo-Bar-Baz-Qux")
        #expect(WindowCapture.sanitizedFileComponent("..hidden") == "hidden")
        #expect(WindowCapture.sanitizedFileComponent(nil) == "Capture")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkFlowsCaptureTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let first = WindowCapture.captureURL(appName: "A/B:C", date: now, directory: tempDir)
        #expect(first.lastPathComponent.hasPrefix("Window A-B-C "))
        #expect(first.pathExtension == "png")

        try Data("x".utf8).write(to: first)
        let second = WindowCapture.captureURL(appName: "A/B:C", date: now, directory: tempDir)
        #expect(second.lastPathComponent.hasSuffix(" (2).png"))
    }

    @Test func stepSummaryResolvesCustomLayoutName() {
        let custom = Layout(id: "custom.focus", name: "Focus Stack", kind: .advanced)
        let step = Step(kind: .arrangeWindow, primary: "Xcode", secondary: custom.id)
        #expect(step.summary(layouts: BuiltInLayouts.all + [custom]) == "Arrange Xcode → Focus Stack")
        #expect(step.summary == "Arrange Xcode → custom layout")
    }
}

@Suite struct LowPriorityCoverageTests {
    @Test func launchersResolveByIDAndCaseInsensitiveName() {
        let work = Workflow(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, name: "Start Work", steps: [])
        let focus = Workflow(id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!, name: "Deep Focus", steps: [])
        let all = [work, focus]

        #expect(Launchers.workflow(for: URL(string: "workflows://run/11111111-1111-1111-1111-111111111111")!, in: all)?.id == work.id)
        #expect(Launchers.workflow(for: URL(string: "workflows://run/deep%20focus")!, in: all)?.id == focus.id)
        #expect(Launchers.workflow(for: URL(string: "https://run/Start%20Work")!, in: all) == nil)
        #expect(Launchers.workflow(for: URL(string: "workflows://open/Start%20Work")!, in: all) == nil)
        #expect(Launchers.workflow(for: URL(string: "workflows://run/missing")!, in: all) == nil)
    }

    @Test func remoteServerParsesRequestsAndChecksAuth() {
        let token = "secret123"
        #expect(RemoteServer.parseRequest("GARBAGE", token: token) == .badRequest)
        #expect(RemoteServer.parseRequest("GET /?t=wrong HTTP/1.1\r\n", token: token) == .forbidden)
        #expect(RemoteServer.parseRequest("GET / HTTP/1.1\r\n", token: token) == .forbidden)
        #expect(RemoteServer.parseRequest("GET /?t=secret123 HTTP/1.1\r\n", token: token) == .page)
        #expect(RemoteServer.parseRequest("GET /api/state?t=secret123 HTTP/1.1\r\n", token: token) == .state)
        #expect(RemoteServer.parseRequest("POST /api/do/layout%3Aleft-half?t=secret123 HTTP/1.1\r\n", token: token) == .action("layout:left-half"))
        #expect(RemoteServer.parseRequest("GET /unknown?t=secret123 HTTP/1.1\r\n", token: token) == .notFound)
    }

    @Test func discoveryParsesBluetoothAndAudioOutputs() {
        let btJSON = #"[{"address":"aa-bb-cc","name":"AirPods"},{"address":"11-22-33"}]"#
        let parsedJSON = Discovery.parseBluetoothJSON(btJSON)
        #expect(parsedJSON == [
            Choice(label: "AirPods", value: "aa-bb-cc"),
            Choice(label: "11-22-33", value: "11-22-33")
        ])

        let btPlain = """
        address: aa-bb-cc, not connected, paired, name: "JBL Flip 5", recent access date: -
        address: 44-55-66, connected, paired
        """
        let parsedPlain = Discovery.parseBluetoothPlain(btPlain)
        #expect(parsedPlain == [
            Choice(label: "JBL Flip 5", value: "aa-bb-cc"),
            Choice(label: "44-55-66", value: "44-55-66")
        ])

        let audio = """
          MacBook Pro Speakers (output)
        Studio Display (system)
           
        External Headphones
        """
        let parsedAudio = Discovery.parseAudioOutputs(audio)
        #expect(parsedAudio == [
            Choice(label: "MacBook Pro Speakers", value: "MacBook Pro Speakers"),
            Choice(label: "Studio Display", value: "Studio Display"),
            Choice(label: "External Headphones", value: "External Headphones")
        ])
    }

    @MainActor
    @Test func runnerExecutesEnabledStepsAndContinuesAfterFailure() async {
        final class Recorder: @unchecked Sendable {
            var executed: [String] = []
            var notified: [String] = []
        }
        let recorder = Recorder()
        let runner = Runner(
            executeStep: { step in
                recorder.executed.append(step.primary)
                return step.primary == "fail-me" ? .failed("boom") : .ok
            },
            notifyUser: { text in
                recorder.notified.append(text)
            }
        )

        let workflow = Workflow(name: "Morning", steps: [
            Step(kind: .openApp, isEnabled: false, primary: "Skipped"),
            Step(kind: .openApp, isEnabled: true, primary: "fail-me"),
            Step(kind: .openApp, isEnabled: true, primary: "StillRuns")
        ])

        await withCheckedContinuation { continuation in
            runner.run(workflow) {
                continuation.resume()
            }
        }

        #expect(recorder.executed == ["fail-me", "StillRuns"])
        #expect(runner.isRunning == false)
        #expect(runner.lastSummary == "“Morning” finished with 1 failed step")
        #expect(recorder.notified == ["“Morning” finished with 1 failed step"])
    }

    @MainActor
    @Test func runnerStopsRemainingStepsWhenCancelled() async {
        final class State: @unchecked Sendable {
            var executed: [String] = []
            var cancelHandler: (@Sendable () -> Void)?
        }
        let state = State()
        let runner = Runner(
            executeStep: { step in
                state.executed.append(step.primary)
                if step.primary == "First" {
                    state.cancelHandler?()
                }
                return .ok
            },
            notifyUser: { _ in }
        )
        state.cancelHandler = {
            Task { @MainActor in runner.cancel() }
        }

        let workflow = Workflow(name: "CancelMe", steps: [
            Step(kind: .openApp, isEnabled: true, primary: "First"),
            Step(kind: .openApp, isEnabled: true, primary: "Second")
        ])

        await withCheckedContinuation { continuation in
            runner.run(workflow) {
                continuation.resume()
            }
        }

        #expect(state.executed == ["First"])
        #expect(runner.isRunning == false)
        #expect(runner.lastSummary == "“CancelMe” cancelled")
    }
}

@Suite("Workspace Snapshot")
struct WorkspaceSnapshotTests {
    private let area = CGRect(x: 0, y: 25, width: 1440, height: 875)

    @Test func matchesBuiltInLayoutWithinTolerance() {
        // Left Half with slight ~8pt gutter offset should still match builtin.left-half.
        let slightlyInsetLeftHalf = CGRect(x: 8, y: 33, width: 708, height: 859)
        let matched = WorkspaceSnapshot.matchLayout(
            for: slightlyInsetLeftHalf,
            in: area,
            layouts: BuiltInLayouts.all
        )
        #expect(matched?.id == BuiltInLayouts.prefix + "left-half")
    }

    @Test func synthesizesCustomLayoutWhenNoMatch() {
        let customArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let unusual = CGRect(x: 200, y: 150, width: 600, height: 400)
        let layout = WorkspaceSnapshot.makeCustomLayout(for: unusual, in: customArea, appName: "Notes")
        #expect(layout.kind == .advanced)
        #expect(layout.x == .percent(20))
        #expect(layout.y == .percent(15))
        #expect(layout.width == .percent(60))
        #expect(layout.height == .percent(40))
    }

    @Test func buildWorkflowOrdersWindowsAndReusesLayouts() {
        let unitArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let rightWin = CapturedWindow(
            appName: "Slack",
            frame: CGRect(x: 500, y: 0, width: 500, height: 1000),
            visibleArea: unitArea,
            display: 1
        )
        let customWinA = CapturedWindow(
            appName: "Notes",
            frame: CGRect(x: 100, y: 100, width: 450, height: 500),
            visibleArea: unitArea,
            display: 1
        )
        let customWinB = CapturedWindow(
            appName: "Terminal",
            frame: CGRect(x: 100, y: 100, width: 450, height: 500),
            visibleArea: unitArea,
            display: 2
        )

        let built = WorkspaceSnapshot.buildWorkflow(
            from: [rightWin, customWinB, customWinA],
            existingLayouts: BuiltInLayouts.all,
            audioOutput: "Studio Display Speakers",
            name: "Desk Setup"
        )

        #expect(built.newLayouts.count == 1)
        #expect(built.workflow.steps.map(\.kind) == [
            .openAndArrangeApp,
            .openAndArrangeApp,
            .openAndArrangeApp,
            .audioOutput,
        ])
        #expect(built.workflow.steps[0].primary == "Notes")
        #expect(built.workflow.steps[1].primary == "Slack")
        #expect(built.workflow.steps[1].secondary == BuiltInLayouts.prefix + "right-half")
        #expect(built.workflow.steps[2].primary == "Terminal")
        #expect(built.workflow.steps[2].secondary == built.newLayouts[0].id)
        #expect(built.workflow.steps[2].amount == 2)
        #expect(built.workflow.steps[3].primary == "Studio Display Speakers")
    }

    @Test func buildAutoRulesUpdatesExistingAndAppendsNew() {
        let unitArea = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let existingRule = AutoRule(
            appName: "slack",
            layoutID: BuiltInLayouts.prefix + "maximize",
            display: 0,
            isEnabled: false
        )
        let slackWin = CapturedWindow(
            appName: "Slack",
            frame: CGRect(x: 500, y: 0, width: 500, height: 1000),
            visibleArea: unitArea,
            display: 2
        )
        let safariWin = CapturedWindow(
            appName: "Safari",
            frame: CGRect(x: 0, y: 0, width: 500, height: 1000),
            visibleArea: unitArea,
            display: 1
        )

        let built = WorkspaceSnapshot.buildAutoRules(
            from: [slackWin, safariWin],
            existingRules: [existingRule],
            existingLayouts: BuiltInLayouts.all
        )

        #expect(built.newLayouts.isEmpty)
        #expect(built.rules.count == 2)
        #expect(built.rules[0].id == existingRule.id)
        #expect(built.rules[0].layoutID == BuiltInLayouts.prefix + "right-half")
        #expect(built.rules[0].display == 2)
        #expect(built.rules[0].isEnabled == true)
        #expect(built.rules[1].appName == "Safari")
        #expect(built.rules[1].layoutID == BuiltInLayouts.prefix + "left-half")
    }
}

@Suite("Runner Step Status")
struct RunnerStepStatusTests {
    @MainActor
    @Test func runTracksPerStepStatusesAndFailures() async {
        let runner = Runner(
            executeStep: { step in
                step.primary == "Bad" ? .failed("boom") : .ok
            },
            notifyUser: { _ in }
        )
        let s1 = Step(kind: .openApp, primary: "Good")
        let s2 = Step(kind: .openApp, primary: "Bad")
        let workflow = Workflow(name: "StatusCheck", steps: [s1, s2])

        await withCheckedContinuation { continuation in
            runner.run(workflow) {
                continuation.resume()
            }
        }

        #expect(runner.stepStatuses[s1.id] == .ok)
        #expect(runner.stepStatuses[s2.id] == .failed("boom"))
        #expect(runner.runningWorkflowID == nil)
    }

    @MainActor
    @Test func runSingleStepUpdatesOnlyTargetStep() async {
        let runner = Runner(
            executeStep: { _ in .ok },
            notifyUser: { _ in }
        )
        let target = Step(kind: .openApp, primary: "Safari")
        let other = Step(kind: .openApp, primary: "Notes")

        await withCheckedContinuation { continuation in
            runner.runSingleStep(target) {
                continuation.resume()
            }
        }

        #expect(runner.stepStatuses[target.id] == .ok)
        #expect(runner.stepStatuses[other.id] == nil)
        #expect(runner.testingStepID == nil)
        #expect(runner.isRunning == false)
    }
}

@Suite("Workflow Templates")
struct WorkflowTemplatesTests {
    @Test func catalogHasThreeUniqueTemplates() {
        #expect(WorkflowTemplates.all.count == 3)
        let ids = Set(WorkflowTemplates.all.map(\.id))
        #expect(ids.count == 3)
    }

    @Test func materializeEnablesOrDisablesDetectedDevices() {
        let deepWork = WorkflowTemplates.all[0]

        let configured = WorkflowTemplates.materialize(
            deepWork,
            audioOutput: "AirPods Pro",
            bluetoothDevice: Choice(label: "AirPods Pro", value: "aa-bb-cc-dd-ee-ff")
        )
        let audioOn = configured.steps.first { $0.kind == .audioOutput }
        let btOn = configured.steps.first { $0.kind == .bluetoothConnect }
        #expect(audioOn?.isEnabled == true)
        #expect(audioOn?.primary == "AirPods Pro")
        #expect(btOn?.isEnabled == true)
        #expect(btOn?.primary == "aa-bb-cc-dd-ee-ff")

        let unconfigured = WorkflowTemplates.materialize(deepWork, audioOutput: nil, bluetoothDevice: nil)
        let audioOff = unconfigured.steps.first { $0.kind == .audioOutput }
        let btOff = unconfigured.steps.first { $0.kind == .bluetoothConnect }
        #expect(audioOff?.isEnabled == false)
        #expect(btOff?.isEnabled == false)
    }
}

@Suite("App Sections")
struct AppSectionTests {
    @Test func sectionsHaveExpectedEntriesWithTitlesAndSymbols() {
        #expect(AppSection.allCases.count == 7)
        #expect(AppSection.allCases.contains(.history))
        for section in AppSection.allCases {
            #expect(!section.title.isEmpty)
            #expect(!section.symbol.isEmpty)
        }
    }
}

@Suite("Open & Place and Parallel Execution")
struct OpenAndPlaceAndParallelTests {
    @Test func workflowDecodesBackwardCompatibly() throws {
        let legacyJSON = #"{"name":"Legacy","steps":[{"id":"00000000-0000-0000-0000-000000000002","kind":"openApp","isEnabled":true,"primary":"Safari","secondary":"","amount":0}]}"#
        let decoded = try JSONDecoder().decode(Workflow.self, from: Data(legacyJSON.utf8))
        #expect(decoded.name == "Legacy")
        #expect(decoded.symbol == "bolt.fill")
        #expect(decoded.steps.count == 1)
        #expect(decoded.runInParallel == false)
        #expect(decoded.triggers.isEmpty)

        let combined = Step.new(.openAndArrangeApp)
        #expect(combined.secondary == BuiltInLayouts.prefix + "left-half")
        #expect(Step(kind: .openAndArrangeApp, primary: "Xcode", secondary: "builtin.right-half").summary == "Open & place Xcode → Right Half")
    }

    @MainActor
    @Test func executionBatchesSplitOnWaitBarriersWhenParallel() {
        let a = Step(kind: .openAndArrangeApp, primary: "Slack")
        let b = Step(kind: .openAndArrangeApp, primary: "Notes")
        let wait = Step(kind: .wait, amount: 2)
        let c = Step(kind: .setVolume, amount: 40)

        let seq = Runner.executionBatches(for: [a, b, wait, c], parallel: false)
        #expect(seq.map(\.count) == [1, 1, 1, 1])

        let par = Runner.executionBatches(for: [a, b, wait, c], parallel: true)
        #expect(par.count == 3)
        #expect(par[0].map(\.id) == [a.id, b.id])
        #expect(par[1].map(\.id) == [wait.id])
        #expect(par[2].map(\.id) == [c.id])
    }

    @MainActor
    @Test func runnerExecutesParallelBatchesAndReportsFailures() async {
        let runner = Runner(
            executeStep: { step in
                step.primary == "Fail" ? .failed("err") : .ok
            },
            notifyUser: { _ in }
        )
        let s1 = Step(kind: .openAndArrangeApp, primary: "Safari")
        let s2 = Step(kind: .openAndArrangeApp, primary: "Fail")
        let s3 = Step(kind: .wait, amount: 0)
        let s4 = Step(kind: .openApp, primary: "Notes")
        let wf = Workflow(name: "ParallelFlow", steps: [s1, s2, s3, s4], runInParallel: true)

        await withCheckedContinuation { continuation in
            runner.run(wf) { continuation.resume() }
        }

        #expect(runner.stepStatuses[s1.id] == .ok)
        #expect(runner.stepStatuses[s2.id] == .failed("err"))
        #expect(runner.stepStatuses[s3.id] == .ok)
        #expect(runner.stepStatuses[s4.id] == .ok)
        #expect(runner.lastSummary == "“ParallelFlow” finished with 1 failed step")
    }
}

@Suite("Trigger Matching")
struct TriggerMatchingTests {
    @Test func displayCountMatchesOnlyOnTransitionIntoTarget() {
        let dual = WorkflowTrigger(kind: .displayCount, displayCount: 2)
        #expect(dual.matchesDisplayCount(2, previousCount: 1) == true)
        #expect(dual.matchesDisplayCount(2, previousCount: 2) == false)
        #expect(dual.matchesDisplayCount(3, previousCount: 2) == false)

        let single = WorkflowTrigger(kind: .displayCount, displayCount: 1)
        #expect(single.matchesDisplayCount(1, previousCount: 2) == true)
        #expect(single.matchesDisplayCount(2, previousCount: 1) == false)
    }

    @Test func wifiMatchesCaseInsensitivelyOnTransition() {
        let trigger = WorkflowTrigger(kind: .wifiSSID, ssid: "Office-5G")
        #expect(trigger.matchesWiFi("office-5g", previousSSID: "Home") == true)
        #expect(trigger.matchesWiFi("Office-5G", previousSSID: "office-5g") == false)
        #expect(trigger.matchesWiFi("Other", previousSSID: "Home") == false)
        #expect(trigger.matchesWiFi(nil, previousSSID: "Office-5G") == false)
    }

    @Test func bluetoothMatchesNewlyConnectedDeviceByNameOrAddress() {
        let byName = WorkflowTrigger(kind: .bluetoothDevice, bluetoothDevice: "AirPods Pro")
        #expect(byName.matchesBluetooth(connected: ["airpods pro", "aa-bb"], previousConnected: []) == true)
        #expect(byName.matchesBluetooth(connected: ["AirPods Pro"], previousConnected: ["airpods pro"]) == false)

        let byAddr = WorkflowTrigger(kind: .bluetoothDevice, bluetoothDevice: "AA-BB-CC")
        #expect(byAddr.matchesBluetooth(connected: ["aa-bb-cc"], previousConnected: ["11-22"]) == true)
    }

    @Test func scheduleMatchesTimeAndWeekdayOrEveryDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-12-10 is Thursday (weekday 5)
        let thursday0930 = Date(timeIntervalSince1970: 1796895000) // 2026-12-10 09:30:00 UTC
        let friday0930 = thursday0930.addingTimeInterval(86400)   // weekday 6

        let thursdayOnly = WorkflowTrigger(kind: .schedule, hour: 9, minute: 30, weekdays: [5])
        #expect(thursdayOnly.matchesSchedule(date: thursday0930, calendar: calendar) == true)
        #expect(thursdayOnly.matchesSchedule(date: friday0930, calendar: calendar) == false)

        let daily = WorkflowTrigger(kind: .schedule, hour: 9, minute: 30, weekdays: [])
        #expect(daily.matchesSchedule(date: thursday0930, calendar: calendar) == true)
        #expect(daily.matchesSchedule(date: friday0930, calendar: calendar) == true)
    }
}

@Suite("Quick Grid Selection")
struct QuickGridSelectionTests {
    @Test func moveAndResizeRespectGridBounds() {
        var sel = QuickGridSelection(startCol: 0, startRow: 0, endCol: 1, endRow: 1)
        sel.move(dx: 10, dy: 10, cols: 4, rows: 3)
        #expect(sel.col == 2 && sel.row == 1)
        #expect(sel.colSpan == 2 && sel.rowSpan == 2)

        sel.resize(dx: -1, dy: 0, cols: 4, rows: 3)
        let cells = sel.toGridCells(cols: 4, rows: 3)
        #expect(cells == GridCells(cols: 4, rows: 3, col: 2, row: 1, colSpan: 1, rowSpan: 2))
    }

    @Test func readoutCalculatesPercentAndPixels() {
        let sel = QuickGridSelection(startCol: 0, startRow: 0, endCol: 3, endRow: 5)
        let info = sel.readout(cols: 8, rows: 6, screenSize: CGSize(width: 1440, height: 900))
        #expect(info.percentText == "50% × 100%")
        #expect(info.pixelText == "720 × 900 px")
    }
}

@Suite("Remote Server Routes")
struct RemoteServerTests {
    @Test func parsesManifestAndVolumeActionsWithValidToken() {
        let token = "tok123"
        #expect(RemoteServer.parseRequest("GET /manifest.json?t=tok123 HTTP/1.1\r\n", token: token) == .manifest)
        #expect(RemoteServer.parseRequest("GET /manifest.json HTTP/1.1\r\n", token: token) == .forbidden)
        #expect(RemoteServer.parseRequest("POST /api/do/volume%3A65?t=tok123 HTTP/1.1\r\n", token: token) == .action("volume:65"))
    }
}

@Suite("Workflow Bundles")
struct WorkflowBundleTests {
    @Test func exportCollectsOnlyReferencedCustomLayoutsAndRoundTrips() throws {
        let usedLayout = Layout(id: "custom-used", name: "Used", kind: .basic, grid: GridCells(cols: 2, rows: 1, col: 0, row: 0, colSpan: 1, rowSpan: 1))
        let unusedLayout = Layout(id: "custom-unused", name: "Unused", kind: .basic, grid: GridCells(cols: 2, rows: 1, col: 1, row: 0, colSpan: 1, rowSpan: 1))
        let workflow = Workflow(
            name: "Coding",
            steps: [
                Step(kind: .openAndArrangeApp, primary: "Xcode", secondary: "custom-used"),
                Step(kind: .arrangeWindow, primary: "Notes", secondary: BuiltInLayouts.prefix + "right-half"),
            ]
        )

        let bundle = WorkflowBundle.exportBundle(
            workflows: [workflow],
            allCustomLayouts: [usedLayout, unusedLayout]
        )
        #expect(bundle.customLayouts.map(\.id) == ["custom-used"])

        let data = try bundle.encodeData()
        let decoded = try WorkflowBundle.decode(from: data)
        #expect(decoded.version == WorkflowBundle.currentVersion)
        #expect(decoded.workflows.map(\.name) == ["Coding"])
        #expect(decoded.customLayouts == [usedLayout])
    }

    @Test func mergeDisambiguatesNamesAndDeduplicatesLayoutsAndRules() {
        let existingLayout = Layout(id: "custom-1", name: "Split", kind: .basic)
        let newLayout = Layout(id: "custom-2", name: "Focus", kind: .basic)
        let originalWorkflow = Workflow(name: "Morning", steps: [Step(kind: .openApp, primary: "Mail")])
        let existingRule = AutoRule(appName: "Slack", layoutID: "custom-1", display: 1)

        var workflows = [originalWorkflow]
        var layouts = [existingLayout]
        var rules = [existingRule]

        let incoming = WorkflowBundle(
            workflows: [
                Workflow(name: "Morning", steps: [Step(kind: .openApp, primary: "Safari")]),
                Workflow(name: "Morning", steps: [Step(kind: .openApp, primary: "Xcode")]),
            ],
            customLayouts: [existingLayout, newLayout],
            autoRules: [
                AutoRule(appName: "slack", layoutID: "custom-1", display: 1),
                AutoRule(appName: "Xcode", layoutID: "custom-2", display: 2),
            ]
        )

        let result = WorkflowBundle.merge(incoming, into: &workflows, customLayouts: &layouts, autoRules: &rules)
        #expect(result.workflowsAdded == 2)
        #expect(result.layoutsAdded == 1)
        #expect(result.autoRulesAdded == 1)
        #expect(workflows.map(\.name) == ["Morning", "Morning (Imported)", "Morning (Imported 2)"])
        #expect(workflows[1].id != incoming.workflows[0].id)
        #expect(layouts.map(\.id) == ["custom-1", "custom-2"])
        #expect(rules.count == 2)
    }
}

@Suite("Display Map")
struct DisplayMapTests {
    @Test func normalizedRectsHandlesSideBySideAndStackedDisplaysWithYInversion() {
        let primary = DisplayRect(index: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), isPrimary: true)
        let externalAbove = DisplayRect(index: 2, name: "Studio Display", frame: CGRect(x: 0, y: 982, width: 2560, height: 1440), isPrimary: false)

        let mapped = DisplayRect.normalizedRects(for: [primary, externalAbove], in: CGSize(width: 280, height: 150))
        #expect(mapped.count == 2)
        // AppKit places externalAbove at higher y; SwiftUI top-left canvas must invert Y so externalAbove is at smaller minY.
        let rPrimary = mapped[0].rect
        let rExternal = mapped[1].rect
        #expect(rExternal.minY < rPrimary.minY)
        #expect(rExternal.width > rPrimary.width)
    }
}

@Suite("Run History")
struct RunHistoryTests {
    @Test @MainActor func storePersistsCapsAndClears() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("workflows-history-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("history.json")

        let store = RunHistoryStore(fileURL: fileURL)
        for idx in 0..<(RunHistoryStore.maxRecords + 5) {
            store.append(WorkflowRunRecord(
                workflowID: UUID(),
                workflowName: "WF \(idx)",
                workflowSymbol: "bolt.fill",
                startedAt: Date(),
                finishedAt: Date(),
                status: .succeeded,
                source: .manual,
                stepRecords: []
            ))
        }
        #expect(store.records.count == RunHistoryStore.maxRecords)
        #expect(store.records.first?.workflowName == "WF \(RunHistoryStore.maxRecords + 4)")

        let reloaded = RunHistoryStore(fileURL: fileURL)
        #expect(reloaded.records.count == RunHistoryStore.maxRecords)

        store.clear()
        #expect(store.records.isEmpty)
        #expect(RunHistoryStore(fileURL: fileURL).records.isEmpty)
    }

    @Test @MainActor func runnerRecordsSequentialAndParallelHistory() async {
        let history = RunHistoryStore(fileURL: nil)
        let runner = Runner(
            executeStep: { step in
                step.primary == "fail" ? .failed("boom") : .ok
            },
            notifyUser: { _ in },
            history: history
        )

        let workflow = Workflow(
            name: "Deploy",
            steps: [
                Step(kind: .runShell, primary: "echo 1"),
                Step(kind: .runShell, primary: "fail"),
            ],
            runInParallel: true
        )

        await withCheckedContinuation { continuation in
            runner.run(workflow, source: .trigger) {
                continuation.resume()
            }
        }

        #expect(history.records.count == 1)
        let record = history.records[0]
        #expect(record.workflowName == "Deploy")
        #expect(record.source == .trigger)
        #expect(record.status == .failed)
        #expect(record.stepRecords.count == 2)
        #expect(record.passedCount == 1)
        #expect(record.failedCount == 1)
    }
}

@Suite("Command Palette")
struct CommandPaletteTests {
    @Test func matcherRanksExactPrefixWordSubstringKeywordAndFuzzy() {
        let exact = CommandPaletteMatcher.score(query: "work", title: "Work")!
        let prefix = CommandPaletteMatcher.score(query: "work", title: "WorkFlows")!
        let word = CommandPaletteMatcher.score(query: "work", title: "Start Work")!
        let substring = CommandPaletteMatcher.score(query: "work", title: "Myworkspace")!
        let keyword = CommandPaletteMatcher.score(query: "terminal", title: "Focus Setup", subtitle: "Open apps", keywords: ["terminal", "code"])!
        let fuzzy = CommandPaletteMatcher.score(query: "swk", title: "Start Work")!
        let noMatch = CommandPaletteMatcher.score(query: "zzz", title: "Start Work")

        #expect(exact > prefix)
        #expect(prefix > word)
        #expect(word > substring)
        #expect(substring > keyword)
        #expect(keyword > fuzzy)
        #expect(noMatch == nil)
    }

    @Test func matcherFiltersAndPreservesOrderForEmptyQuery() {
        let candidates = [
            (title: "Start Timepass", subtitle: "Fun", keywords: ["youtube"]),
            (title: "Start Work", subtitle: "Office", keywords: ["teams", "slack"]),
            (title: "Work", subtitle: "Exact", keywords: []),
            (title: "Capture Screen", subtitle: "Snapshot", keywords: ["workspace"]),
        ]

        let emptyResult = CommandPaletteMatcher.filter(candidates, query: "   ", title: \.title, subtitle: \.subtitle, keywords: \.keywords)
        #expect(emptyResult.map(\.title) == candidates.map(\.title))

        let filtered = CommandPaletteMatcher.filter(candidates, query: "work", title: \.title, subtitle: \.subtitle, keywords: \.keywords)
        #expect(filtered.map(\.title) == ["Work", "Start Work", "Capture Screen"])
    }

    @Test func actionIDsAndDefaultPaletteHotkeyBehaveProperly() throws {
        let wfID = UUID()
        #expect(ActionID.commandPalette == "palette")
        #expect(ActionID.workflow(wfID) == "workflow:\(wfID.uuidString)")

        let fresh = WindowSettings()
        #expect(fresh.hotkeys[ActionID.commandPalette] == .defaultCommandPalette)
        #expect(fresh.paletteHotkeyInitialized)

        // Legacy settings JSON without paletteHotkeyInitialized seeds ⌥Space once.
        let legacyData = Data("{}".utf8)
        let legacy = try JSONDecoder().decode(WindowSettings.self, from: legacyData)
        #expect(legacy.hotkeys[ActionID.commandPalette] == .defaultCommandPalette)
        #expect(legacy.paletteHotkeyInitialized)

        // Explicitly cleared hotkey remains cleared on subsequent decodes.
        var cleared = WindowSettings()
        cleared.hotkeys.removeValue(forKey: ActionID.commandPalette)
        let encoded = try JSONEncoder().encode(cleared)
        let redecoded = try JSONDecoder().decode(WindowSettings.self, from: encoded)
        #expect(redecoded.hotkeys[ActionID.commandPalette] == nil)
        #expect(redecoded.paletteHotkeyInitialized)
    }

    @Test func hotkeyAndPaletteTriggerSourcesHaveLabelsAndSymbols() {
        #expect(RunTriggerSource.hotkey.label == "Hotkey")
        #expect(RunTriggerSource.hotkey.symbol == "keyboard")
        #expect(RunTriggerSource.palette.label == "Command Palette")
        #expect(RunTriggerSource.palette.symbol == "command")
    }
}

@Suite("Launcher Icons")
struct LauncherIconTests {
    @Test func syncBundlesAppIconAndUpdatesOutdatedIcons() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("workflows-launcher-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let launchersDir = root.appendingPathComponent("Launchers", isDirectory: true)
        let sourceIcon = root.appendingPathComponent("AppIcon.icns")
        let iconV1 = Data("icns-v1-payload".utf8)
        try iconV1.write(to: sourceIcon)

        let workflow = Workflow(name: "Panithudangu")
        Launchers.sync([workflow], directory: launchersDir, iconURL: sourceIcon)

        let appURL = launchersDir.appendingPathComponent("Panithudangu.app", isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let destIconURL = appURL.appendingPathComponent("Contents/Resources/AppIcon.icns")

        let dict = try #require(NSDictionary(contentsOf: plistURL))
        #expect((dict["CFBundleIconFile"] as? String) == "AppIcon")
        #expect(FileManager.default.fileExists(atPath: destIconURL.path))
        #expect(try Data(contentsOf: destIconURL) == iconV1)

        // Updating the source icon replaces the existing launcher's cached icon automatically.
        let iconV2 = Data("icns-v2-updated-payload".utf8)
        try iconV2.write(to: sourceIcon)
        Launchers.sync([workflow], directory: launchersDir, iconURL: sourceIcon)

        #expect(try Data(contentsOf: destIconURL) == iconV2)
    }
}
