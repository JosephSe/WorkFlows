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
}

@Suite struct SettingsTests {
    @Test func oldOrPartialFilesStillLoad() throws {
        let decoded = try JSONDecoder().decode(WindowSettings.self, from: Data(#"{"gutter": 12}"#.utf8))
        #expect(decoded.gutter == 12)
        #expect(decoded.dragEnabled)
        #expect(decoded.groups.count == 2)
    }

    @Test func roundTrips() throws {
        var s = WindowSettings()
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
