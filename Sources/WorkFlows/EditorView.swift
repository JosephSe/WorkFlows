import SwiftUI
import AppKit
import UniformTypeIdentifiers

private let workflowSymbols = [
    "briefcase.fill", "bolt.fill", "gamecontroller.fill", "music.note", "moon.fill",
    "sun.max.fill", "house.fill", "laptopcomputer", "book.fill", "figure.run", "film.fill", "cup.and.saucer.fill",
]

struct EditorView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var windowStore: WindowStore
    @State private var selection: Workflow.ID?
    @State private var showTemplates = false
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Workflows")
                        .font(.headline)
                    Spacer()
                    Button {
                        Task { await WorkspaceSnapshot.snapshotToWorkflow(store: store, windowStore: windowStore) }
                    } label: {
                        Image(systemName: "camera.viewfinder")
                    }
                    .buttonStyle(.borderless)
                    .help("Snapshot Current Workspace")

                    Menu {
                        Button("New Blank Workflow") { add() }
                        Button("From Template…") { showTemplates = true }
                        Divider()
                        Button("Snapshot Current Workspace") {
                            Task { await WorkspaceSnapshot.snapshotToWorkflow(store: store, windowStore: windowStore) }
                        }
                        Divider()
                        Button("Import Workflows…") {
                            if let importedID = WorkflowBundle.presentImportPanel(store: store, windowStore: windowStore) {
                                selection = importedID
                            }
                        }
                        Button("Export All Workflows…") {
                            WorkflowBundle.presentExportPanel(
                                workflows: store.workflows,
                                windowStore: windowStore,
                                defaultFileName: "WorkFlows-Backup",
                                includeAllCustomLayouts: true,
                                includeAutoRules: true
                            )
                        }
                        .disabled(store.workflows.isEmpty)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("New Workflow")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if !hasSeenOnboarding {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Quick Start", systemImage: "sparkles")
                            .font(.caption.bold())
                        Text("Start with a ready-made template or check permissions.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Button("Browse Templates") {
                                hasSeenOnboarding = true
                                showTemplates = true
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                            Button("Dismiss") {
                                hasSeenOnboarding = true
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.mini)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08))
                    Divider()
                }

                List(selection: $selection) {
                    ForEach(store.workflows) { workflow in
                        HStack {
                            Label(workflow.name, systemImage: workflow.symbol)
                            Spacer()
                            if workflow.triggers.contains(where: \.isEnabled) {
                                Image(systemName: "clock.badge.checkmark")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(workflow.id)
                        .contextMenu {
                            Button("Duplicate") { duplicate(workflow) }
                            Button("Export…") {
                                WorkflowBundle.presentExportPanel(
                                    workflows: [workflow],
                                    windowStore: windowStore,
                                    defaultFileName: workflow.name
                                )
                            }
                            Button("Delete", role: .destructive) { delete(workflow) }
                        }
                    }
                    .onMove { store.workflows.move(fromOffsets: $0, toOffset: $1) }
                }
            }
            .frame(minWidth: 200, idealWidth: 230, maxWidth: 280)

            Group {
                if let id = selection, store.workflows.contains(where: { $0.id == id }) {
                    WorkflowDetail(workflow: binding(for: id))
                        .id(id)
                } else {
                    ContentUnavailableView {
                        Label("Select a workflow", systemImage: "bolt.circle")
                    } description: {
                        Text("Pick a workflow on the left or create one from a template.")
                    } actions: {
                        Button("Browse Templates") { showTemplates = true }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showTemplates) {
            TemplateGallerySheet { id in
                selection = id
                hasSeenOnboarding = true
            }
        }
        .onAppear {
            if let pending = store.pendingSelection {
                selection = pending
                store.pendingSelection = nil
            } else {
                selection = selection ?? store.workflows.first?.id
            }
        }
        .onChange(of: store.pendingSelection) { _, pending in
            if let pending {
                selection = pending
                store.pendingSelection = nil
            }
        }
    }

    // Look the workflow up by id on every access so a deleted row can never leave a dangling index.
    private func binding(for id: Workflow.ID) -> Binding<Workflow> {
        Binding(
            get: { store.workflows.first { $0.id == id } ?? Workflow(name: "") },
            set: { newValue in
                if let index = store.workflows.firstIndex(where: { $0.id == id }) {
                    store.workflows[index] = newValue
                }
            }
        )
    }

    private func add() {
        let workflow = Workflow(name: "New Workflow")
        store.workflows.append(workflow)
        selection = workflow.id
    }

    private func duplicate(_ workflow: Workflow) {
        var copy = workflow
        copy.id = UUID()
        copy.name += " Copy"
        copy.steps = copy.steps.map { var s = $0; s.id = UUID(); return s }
        store.workflows.append(copy)
        selection = copy.id
    }

    private func delete(_ workflow: Workflow) {
        windowStore.settings.hotkeys.removeValue(forKey: ActionID.workflow(workflow.id))
        store.workflows.removeAll { $0.id == workflow.id }
        if selection == workflow.id { selection = store.workflows.first?.id }
    }
}

struct WorkflowDetail: View {
    @Binding var workflow: Workflow
    @EnvironmentObject private var runner: Runner
    @EnvironmentObject private var windowStore: WindowStore
    @State private var showTriggers = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            triggersSection
            Divider()

            List {
                ForEach($workflow.steps) { $step in
                    StepRow(
                        step: $step,
                        onDuplicate: { duplicateStep(step) },
                        onDelete: { workflow.steps.removeAll { $0.id == step.id } }
                    )
                }
                .onMove { workflow.steps.move(fromOffsets: $0, toOffset: $1) }
            }

            HStack {
                Menu {
                    ForEach(StepKind.allCases) { kind in
                        Button {
                            workflow.steps.append(.new(kind))
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Label("Add Step", systemImage: "plus")
                }
                .fixedSize()
                Spacer()
                Text(workflow.runInParallel
                     ? "Independent steps run concurrently; Wait steps act as barriers."
                     : "Steps run top to bottom. Drag to reorder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(8)

            Divider()
            LogView()
        }
    }

    private var triggersSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showTriggers.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showTriggers ? "chevron.down" : "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        Label("Triggers", systemImage: "clock.badge.checkmark")
                            .font(.subheadline.weight(.medium))
                    }
                }
                .buttonStyle(.plain)

                let enabledTriggers = workflow.triggers.filter(\.isEnabled)
                if !enabledTriggers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(enabledTriggers) { trigger in
                                Text(trigger.summary)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                } else {
                    Text("None")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Menu {
                    ForEach(TriggerKind.allCases) { kind in
                        Button {
                            workflow.triggers.append(WorkflowTrigger(kind: kind))
                            showTriggers = true
                        } label: {
                            Label(kind.title, systemImage: kind.symbol)
                        }
                    }
                } label: {
                    Label("Add Trigger", systemImage: "plus")
                        .font(.caption)
                }
                .fixedSize()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.secondary.opacity(0.04))

            if showTriggers {
                if workflow.triggers.isEmpty {
                    Text("No triggers configured. Add one to run automatically on display changes, Wi-Fi networks, Bluetooth devices, or a schedule.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                } else {
                    VStack(spacing: 6) {
                        ForEach($workflow.triggers) { $trigger in
                            TriggerRow(trigger: $trigger) {
                                workflow.triggers.removeAll { $0.id == trigger.id }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(workflowSymbols, id: \.self) { symbol in
                    Button { workflow.symbol = symbol } label: { Image(systemName: symbol) }
                }
            } label: {
                Image(systemName: workflow.symbol).font(.title2)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            TextField("Workflow name", text: $workflow.name)
                .textFieldStyle(.plain)
                .font(.title2.bold())

            Toggle("Parallel", isOn: $workflow.runInParallel)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("Run independent steps concurrently (Wait steps act as barriers)")

            ShortcutRecorder(hotkey: Binding(
                get: { windowStore.settings.hotkeys[ActionID.workflow(workflow.id)] },
                set: { windowStore.settings.hotkeys[ActionID.workflow(workflow.id)] = $0 }
            ))
            .frame(width: 118, height: 24)
            .help("Global keyboard shortcut to run this workflow from anywhere")

            if runner.isRunning {
                if runner.runningWorkflowID == workflow.id {
                    ProgressView().controlSize(.small)
                }
                Button("Cancel") { runner.cancel() }
            }
            Button {
                runner.run(workflow)
            } label: {
                Label(runner.isRunning ? "Running…" : "Run", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(runner.isRunning || runner.testingStepID != nil)
        }
        .padding()
    }

    private func duplicateStep(_ step: Step) {
        var copy = step
        copy.id = UUID()
        if let index = workflow.steps.firstIndex(where: { $0.id == step.id }) {
            workflow.steps.insert(copy, at: index + 1)
        } else {
            workflow.steps.append(copy)
        }
    }
}

struct StepRow: View {
    @EnvironmentObject private var windowStore: WindowStore
    @EnvironmentObject private var runner: Runner
    @Binding var step: Step
    var onDuplicate: () -> Void
    var onDelete: () -> Void
    @State private var screens: [NSScreen] = NSScreen.screens

    private var status: StepStatus? { runner.stepStatuses[step.id] }

    private var displayBinding: Binding<Int> {
        Binding(
            get: { Int(step.amount) },
            set: { step.amount = Double($0) }
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Enabled", isOn: $step.isEnabled)
                .labelsHidden()
            if let status {
                statusBadge(status)
                    .frame(width: 18, height: 18)
            }
            Image(systemName: step.kind.symbol)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                Text(step.kind.title).font(.headline)
                editor
                if case .failed(let reason) = status {
                    Text(reason).font(.caption).foregroundStyle(.red)
                }
                if let hint = step.kind.hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Button {
                    runner.runSingleStep(step)
                } label: {
                    Image(systemName: "play.circle")
                }
                .buttonStyle(.borderless)
                .disabled(runner.isRunning || runner.testingStepID != nil)
                .help("Test this step")

                Button(action: onDuplicate) {
                    Image(systemName: "plus.square.on.square")
                }
                .buttonStyle(.borderless)
                .help("Duplicate step")

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete step")
            }
        }
        .padding(.vertical, 4)
        .opacity(step.isEnabled ? 1 : 0.5)
        .listRowBackground(status == .running ? Color.accentColor.opacity(0.08) : Color.clear)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    @ViewBuilder
    private func statusBadge(_ status: StepStatus) -> some View {
        switch status {
        case .running:
            ProgressView().controlSize(.small)
        case .ok:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let reason):
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .help(reason)
        }
    }

    @ViewBuilder
    private var editor: some View {
        switch step.kind {
        case .openApp:
            HStack {
                TextField("App name, e.g. Slack", text: $step.primary)
                Button("Choose…") {
                    if let name = chooseAppName() { step.primary = name }
                }
            }

        case .openAndArrangeApp:
            HStack {
                TextField("App name, e.g. Slack", text: $step.primary)
                Button("Choose…") {
                    if let name = chooseAppName() { step.primary = name }
                }
                ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) { step.primary = $0.value }
            }
            HStack {
                VisualLayoutPicker(selection: $step.secondary, appNameHint: step.primary)
                    .frame(maxWidth: 260)
                VisualDisplayPicker(selectedDisplay: displayBinding, screens: screens)
                    .frame(maxWidth: 260, alignment: .leading)
            }

        case .quitApp:
            HStack {
                TextField("App name, e.g. Slack", text: $step.primary)
                ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) { step.primary = $0.value }
            }

        case .disconnectVPN:
            EmptyView()

        case .openURL:
            TextField("https://outlook.office.com/mail", text: $step.primary)
            Picker("Browser", selection: $step.secondary) {
                Text("System default").tag("")
                ForEach(Browser.options(including: step.secondary), id: \.self) { Text($0).tag($0) }
            }
            .frame(maxWidth: 320)

        case .bluetoothConnect:
            HStack {
                TextField("Device address, e.g. aa-bb-cc-dd-ee-ff", text: $step.primary)
                ChoiceMenu(title: "Paired devices", loader: Discovery.pairedBluetoothDevices) { choice in
                    step.primary = choice.value
                    step.secondary = choice.label
                }
            }
            if !step.secondary.isEmpty {
                Text("Device: \(step.secondary)").font(.caption)
            }

        case .audioOutput:
            HStack {
                TextField("Output device name, e.g. JBL Flip 5", text: $step.primary)
                ChoiceMenu(title: "Outputs", loader: Discovery.audioOutputs) { step.primary = $0.value }
            }

        case .setVolume:
            HStack {
                Slider(value: $step.amount, in: 0...100, step: 1)
                    .frame(maxWidth: 260)
                Text("\(Int(step.amount))%").monospacedDigit()
            }

        case .runShortcut:
            HStack {
                TextField("Shortcut name", text: $step.primary)
                ChoiceMenu(title: "Shortcuts", loader: Discovery.shortcuts) { step.primary = $0.value }
            }

        case .runShell:
            TextField("Command", text: $step.primary, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(.body, design: .monospaced))

        case .wait:
            Stepper("\(Int(step.amount)) seconds", value: $step.amount, in: 0...300, step: 1)

        case .arrangeWindow:
            HStack {
                TextField("App name, e.g. Slack", text: $step.primary)
                ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) { step.primary = $0.value }
            }
            HStack {
                VisualLayoutPicker(selection: $step.secondary, appNameHint: step.primary)
                    .frame(maxWidth: 260)
                VisualDisplayPicker(selectedDisplay: displayBinding, screens: screens)
                    .frame(maxWidth: 260, alignment: .leading)
            }

        case .moveWindow:
            HStack {
                TextField("App name, e.g. Slack", text: $step.primary)
                ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) { step.primary = $0.value }
            }
            Picker("Move to", selection: $step.secondary) {
                if QuickPosition(rawValue: step.secondary) == nil { Text("Choose…").tag(step.secondary) }
                ForEach(QuickPosition.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .frame(maxWidth: 260)

        case .captureWindow:
            HStack {
                TextField("App name (blank = last window you used)", text: $step.primary)
                ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) { step.primary = $0.value }
            }
            Picker("Save to", selection: $step.secondary) {
                Text("Desktop").tag("desktop")
                Text("Clipboard").tag("clipboard")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)

        case .applyAutoLayout:
            EmptyView()
        }
    }
}

/// A menu whose items are fetched asynchronously when it appears (e.g. paired Bluetooth devices).
struct ChoiceMenu: View {
    let title: String
    let loader: () async -> [Choice]
    let onPick: (Choice) -> Void

    @State private var choices: [Choice] = []
    @State private var loaded = false

    var body: some View {
        Menu(title) {
            if choices.isEmpty {
                Text(loaded ? "Nothing found" : "Loading…")
            }
            ForEach(choices) { choice in
                Button(choice.label) { onPick(choice) }
            }
            Divider()
            Button("Refresh") { Task { await reload() } }
        }
        .fixedSize()
        .task { await reload() }
    }

    private func reload() async {
        choices = await loader()
        loaded = true
    }
}

struct LogView: View {
    @EnvironmentObject private var runner: Runner

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 3) {
                if runner.log.isEmpty {
                    Text("Run a workflow to see results here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(runner.log) { line in
                    HStack(spacing: 6) {
                        Image(systemName: icon(for: line.level))
                            .foregroundStyle(color(for: line.level))
                        Text(line.text)
                    }
                }
            }
            .font(.caption.monospaced())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .frame(height: 130)
        .background(Color.secondary.opacity(0.1))
    }

    private func icon(for level: LogLine.Level) -> String {
        switch level {
        case .info: "info.circle"
        case .ok: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    private func color(for level: LogLine.Level) -> Color {
        switch level {
        case .info: .secondary
        case .ok: .green
        case .failed: .red
        }
    }
}

private func chooseAppName() -> String? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return url.deletingPathExtension().lastPathComponent
}

private struct TriggerRow: View {
    @Binding var trigger: WorkflowTrigger
    var onDelete: () -> Void

    private static let weekdayLabels: [(day: Int, label: String)] = [
        (1, "S"), (2, "M"), (3, "T"), (4, "W"), (5, "T"), (6, "F"), (7, "S"),
    ]

    var body: some View {
        HStack(spacing: 10) {
            Toggle("Enabled", isOn: $trigger.isEnabled)
                .labelsHidden()
            Image(systemName: trigger.kind.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            switch trigger.kind {
            case .displayCount:
                Picker("Displays", selection: $trigger.displayCount) {
                    Text("1 display (Laptop)").tag(1)
                    Text("2+ displays").tag(2)
                    Text("3+ displays").tag(3)
                }
                .frame(maxWidth: 220)

            case .wifiSSID:
                TextField("Network name (SSID)", text: $trigger.ssid)
                    .frame(maxWidth: 220)
                Button("Use Current") {
                    if let ssid = TriggerManager.currentWiFiSSID(), !ssid.isEmpty {
                        trigger.ssid = ssid
                    }
                }
                .controlSize(.small)

            case .bluetoothDevice:
                TextField("Device name or address", text: $trigger.bluetoothDevice)
                    .frame(maxWidth: 220)
                ChoiceMenu(title: "Paired devices", loader: Discovery.pairedBluetoothDevices) { choice in
                    trigger.bluetoothDevice = choice.label.isEmpty ? choice.value : choice.label
                }

            case .schedule:
                DatePicker("Time", selection: scheduleDateBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                HStack(spacing: 3) {
                    ForEach(Self.weekdayLabels, id: \.day) { item in
                        let selected = trigger.weekdays.contains(item.day)
                        Button {
                            toggleWeekday(item.day)
                        } label: {
                            Text(item.label)
                                .font(.caption2.bold())
                                .frame(width: 20, height: 20)
                                .background(selected ? Color.accentColor : Color.secondary.opacity(0.15), in: Circle())
                                .foregroundStyle(selected ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                    if trigger.weekdays.isEmpty {
                        Text("Daily")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    }
                }
            }

            Spacer()

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove trigger")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .opacity(trigger.isEnabled ? 1 : 0.55)
    }

    private var scheduleDateBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: trigger.hour, minute: trigger.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                trigger.hour = c.hour ?? 9
                trigger.minute = c.minute ?? 0
            }
        )
    }

    private func toggleWeekday(_ day: Int) {
        if let idx = trigger.weekdays.firstIndex(of: day) {
            trigger.weekdays.remove(at: idx)
        } else {
            trigger.weekdays.append(day)
            trigger.weekdays.sort()
        }
    }
}
