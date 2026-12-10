import SwiftUI
import AppKit

/// The Window Manager window: every setting for layouts, snapping, shortcuts, Auto Layout and Remote.
struct WindowManagerView: View {
    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("General", systemImage: "gearshape") }
            LayoutsTab().tabItem { Label("Layouts", systemImage: "rectangle.split.2x2") }
            GroupsTab().tabItem { Label("Groups", systemImage: "square.stack.3d.up") }
            ShortcutsTab().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            AutoLayoutTab().tabItem { Label("Auto Layout", systemImage: "rectangle.3.group") }
            RemoteTab().tabItem { Label("Remote", systemImage: "iphone.gen3") }
        }
        .padding()
        .frame(minWidth: 780, minHeight: 540)
    }
}

// MARK: - General

struct GeneralTab: View {
    @EnvironmentObject private var store: WindowStore
    @EnvironmentObject private var appStore: Store
    @State private var accessibility = WindowEngine.isTrusted
    @State private var screenRecording = WindowCapture.isAllowed

    var body: some View {
        Form {
            Section("Permissions") {
                permissionRow("Accessibility", granted: accessibility,
                              why: "Needed to move and resize other apps' windows.",
                              request: { WindowEngine.requestTrust() },
                              pane: "Privacy_Accessibility")
                permissionRow("Screen Recording", granted: screenRecording,
                              why: "Only needed for Window Capture.",
                              request: { WindowCapture.requestAccess() },
                              pane: "Privacy_ScreenCapture")
            }

            Section("Drag & Drop") {
                Toggle("Show the layout panel when I drag a window", isOn: $store.settings.dragEnabled)
                Picker("Show the panel", selection: $store.settings.activation) {
                    ForEach(ActivationMethod.allCases) { Text($0.title).tag($0) }
                }
                Picker("View mode", selection: $store.settings.viewMode) {
                    ForEach(ViewMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                Text(store.settings.viewMode.detail).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Panel size")
                    Slider(value: $store.settings.panelScale, in: 0.6...1.8)
                        .frame(maxWidth: 240)
                }
                Toggle("Show live translucent preview while hovering", isOn: $store.settings.showGhostPreview)
                    .disabled(store.settings.viewMode == .zones)
                Toggle("Show Save and Copy tiles for Window Capture", isOn: $store.settings.captureTiles)
                    .disabled(store.settings.viewMode == .zones)
            }

            Section("Spacing") {
                HStack {
                    Text("Gap around windows")
                    Slider(value: $store.settings.gutter, in: 0...48, step: 2)
                        .frame(maxWidth: 240)
                    Text("\(Int(store.settings.gutter)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
                }
                Text("Screen edges get the full gap; the edge between two snapped windows gets half from each.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Grids") {
                Stepper("Quick Layout columns: \(store.settings.quickCols)", value: $store.settings.quickCols, in: 2...16)
                Stepper("Quick Layout rows: \(store.settings.quickRows)", value: $store.settings.quickRows, in: 2...12)
                Stepper("New Basic layouts: \(store.settings.basicCols) columns", value: $store.settings.basicCols, in: 2...24)
                Stepper("New Basic layouts: \(store.settings.basicRows) rows", value: $store.settings.basicRows, in: 2...16)
            }

            Section("Backup & Sharing") {
                HStack(spacing: 10) {
                    Button {
                        WorkflowBundle.presentExportPanel(
                            workflows: appStore.workflows,
                            windowStore: store,
                            defaultFileName: "WorkFlows-Backup",
                            includeAllCustomLayouts: true,
                            includeAutoRules: true
                        )
                    } label: {
                        Label("Export All Workflows & Layouts…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(appStore.workflows.isEmpty && store.settings.customLayouts.isEmpty)

                    Button {
                        if let importedID = WorkflowBundle.presentImportPanel(store: appStore, windowStore: store) {
                            appStore.pendingSelection = importedID
                        }
                    } label: {
                        Label("Import .workflows Bundle…", systemImage: "square.and.arrow.down")
                    }
                }
                Text("Exported .workflows bundles include referenced custom layouts and Auto Layout rules so you can back up or share setups across Macs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            accessibility = WindowEngine.isTrusted
            screenRecording = WindowCapture.isAllowed
            while !Task.isCancelled && !(accessibility && screenRecording) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                accessibility = WindowEngine.isTrusted
                screenRecording = WindowCapture.isAllowed
            }
        }
    }

    private func permissionRow(_ name: String, granted: Bool, why: String, request: @escaping () -> Void, pane: String) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading) {
                Text(name)
                Text(granted ? "Allowed" : why).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Ask…", action: request)
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}

// MARK: - Layouts

/// A miniature screen with the layout's area highlighted.
struct LayoutPreview: View {
    let layout: Layout

    var body: some View {
        GeometryReader { geo in
            let r = layout.preview
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1))
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.accentColor.opacity(0.7))
                    .frame(width: max(r.width * geo.size.width - 4, 2), height: max(r.height * geo.size.height - 4, 2))
                    .offset(x: r.minX * geo.size.width + 2, y: r.minY * geo.size.height + 2)
                RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.3))
            }
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
    }
}

struct LayoutsTab: View {
    @EnvironmentObject private var store: WindowStore
    @State private var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    Section("Built-in") {
                        ForEach(BuiltInLayouts.all) { row($0) }
                    }
                    Section("Custom") {
                        ForEach(store.settings.customLayouts) { row($0) }
                    }
                }
                HStack {
                    Menu {
                        Button("Basic layout (grid cells)") { add(.basic) }
                        Button("Advanced layout (size & position)") { add(.advanced) }
                    } label: {
                        Label("New", systemImage: "plus")
                    }
                    .fixedSize()
                    Button("Duplicate") { duplicate() }.disabled(current == nil)
                    Spacer()
                    Button(role: .destructive) { delete() } label: { Image(systemName: "trash") }
                        .disabled(current == nil || current?.isBuiltIn == true)
                }
                .padding(8)
            }
            .frame(width: 250)

            Divider()

            if let layout = current {
                if layout.isBuiltIn {
                    builtInDetail(layout)
                } else if store.settings.customLayouts.contains(where: { $0.id == layout.id }) {
                    LayoutEditor(layout: layoutBinding(for: layout))
                        .id(layout.id)
                }
            } else {
                ContentUnavailableView("Select a layout", systemImage: "rectangle.split.2x2")
            }
        }
    }

    private var current: Layout? {
        selection.flatMap { store.layout(id: $0) }
    }

    private func layoutBinding(for initial: Layout) -> Binding<Layout> {
        Binding(
            get: { store.settings.customLayouts.first { $0.id == initial.id } ?? initial },
            set: { updated in
                if let i = store.settings.customLayouts.firstIndex(where: { $0.id == initial.id }) {
                    store.settings.customLayouts[i] = updated
                }
            }
        )
    }

    private func row(_ layout: Layout) -> some View {
        HStack {
            LayoutPreview(layout: layout).frame(width: 40)
            Text(layout.name)
        }
        .tag(layout.id)
    }

    private func builtInDetail(_ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layout.name).font(.title2.bold())
            LayoutPreview(layout: layout).frame(maxWidth: 320)
            Text("Built-in layouts can't be edited. Duplicate it to make your own version.")
                .foregroundStyle(.secondary)
            Button("Duplicate") { duplicate() }
            Spacer()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func add(_ kind: Layout.Kind) {
        var layout = Layout(name: kind == .basic ? "New Layout" : "New Advanced Layout", kind: kind)
        let cols = store.settings.basicCols
        let rows = store.settings.basicRows
        layout.grid = GridCells(cols: cols, rows: rows, col: 0, row: 0, colSpan: max(cols / 2, 1), rowSpan: rows)
        if kind == .advanced {
            layout.x = .percent(10); layout.y = .percent(10)
            layout.width = .percent(60); layout.height = .percent(80)
        }
        store.addLayout(layout)
        selection = layout.id
    }

    private func duplicate() {
        guard var copy = current else { return }
        copy.id = UUID().uuidString
        copy.name += " Copy"
        store.addLayout(copy)
        selection = copy.id
    }

    private func delete() {
        guard let layout = current, !layout.isBuiltIn else { return }
        selection = nil
        store.deleteLayout(id: layout.id)
    }
}

private struct LayoutEditor: View {
    @Binding var layout: Layout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TextField("Layout name", text: $layout.name)
                    .textFieldStyle(.plain)
                    .font(.title2.bold())

                Picker("Type", selection: $layout.kind) {
                    ForEach(Layout.Kind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                if layout.kind == .basic {
                    basicEditor
                } else {
                    advancedEditor
                }

                Text("Preview").font(.headline)
                LayoutPreview(layout: layout).frame(maxWidth: 320)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var basicEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Stepper("Columns: \(layout.grid.cols)", value: Binding(get: { layout.grid.cols }, set: { resize(cols: $0, rows: layout.grid.rows) }), in: 1...24)
                Stepper("Rows: \(layout.grid.rows)", value: Binding(get: { layout.grid.rows }, set: { resize(cols: layout.grid.cols, rows: $0) }), in: 1...16)
            }
            Text("Click and drag across the grid to choose the cells this layout fills.")
                .font(.caption).foregroundStyle(.secondary)
            GridPicker(grid: $layout.grid).frame(maxWidth: 420)
        }
    }

    private var advancedEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            DimensionField(title: "Left", dimension: $layout.x)
            DimensionField(title: "Top", dimension: $layout.y)
            DimensionField(title: "Width", dimension: $layout.width)
            DimensionField(title: "Height", dimension: $layout.height)
            Text("Percentages are of the display's usable area; points are fixed sizes. The window is kept on screen.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Changing the grid size keeps the chosen block inside the new grid.
    private func resize(cols: Int, rows: Int) {
        var g = layout.grid
        g.cols = cols
        g.rows = rows
        g.col = min(g.col, cols - 1)
        g.row = min(g.row, rows - 1)
        g.colSpan = min(g.colSpan, cols - g.col)
        g.rowSpan = min(g.rowSpan, rows - g.row)
        layout.grid = g
    }
}

private struct DimensionField: View {
    let title: String
    @Binding var dimension: Dimension

    var body: some View {
        HStack {
            Text(title).frame(width: 56, alignment: .leading)
            TextField("", value: $dimension.value, format: .number)
                .frame(width: 80)
                .multilineTextAlignment(.trailing)
            Picker("", selection: $dimension.unit) {
                ForEach(DimensionUnit.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 100)
        }
    }
}

private struct GridPicker: View {
    @Binding var grid: GridCells

    var body: some View {
        GeometryReader { geo in
            let cellWidth = geo.size.width / CGFloat(grid.cols)
            let cellHeight = geo.size.height / CGFloat(grid.rows)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.primary.opacity(0.06))
                Rectangle()
                    .fill(Color.accentColor.opacity(0.55))
                    .frame(width: cellWidth * CGFloat(grid.colSpan), height: cellHeight * CGFloat(grid.rowSpan))
                    .offset(x: cellWidth * CGFloat(grid.col), y: cellHeight * CGFloat(grid.row))
                Path { path in
                    for c in 0...grid.cols {
                        path.move(to: CGPoint(x: CGFloat(c) * cellWidth, y: 0))
                        path.addLine(to: CGPoint(x: CGFloat(c) * cellWidth, y: geo.size.height))
                    }
                    for r in 0...grid.rows {
                        path.move(to: CGPoint(x: 0, y: CGFloat(r) * cellHeight))
                        path.addLine(to: CGPoint(x: geo.size.width, y: CGFloat(r) * cellHeight))
                    }
                }
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    let a = cell(value.startLocation, cellWidth, cellHeight)
                    let b = cell(value.location, cellWidth, cellHeight)
                    grid.col = min(a.0, b.0)
                    grid.row = min(a.1, b.1)
                    grid.colSpan = abs(a.0 - b.0) + 1
                    grid.rowSpan = abs(a.1 - b.1) + 1
                }
            )
        }
        .aspectRatio(16.0 / 10.0, contentMode: .fit)
        .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.4)))
    }

    private func cell(_ point: CGPoint, _ width: CGFloat, _ height: CGFloat) -> (Int, Int) {
        (min(max(Int(point.x / width), 0), grid.cols - 1), min(max(Int(point.y / height), 0), grid.rows - 1))
    }
}

// MARK: - Groups

struct GroupsTab: View {
    @EnvironmentObject private var store: WindowStore
    @State private var selection: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(store.settings.groups) { Label($0.name, systemImage: "square.stack.3d.up").tag($0.id) }
                }
                HStack {
                    Button { addGroup() } label: { Label("New Group", systemImage: "plus") }
                    Spacer()
                    Button(role: .destructive) { deleteGroup() } label: { Image(systemName: "trash") }
                        .disabled(selection == nil || store.settings.groups.count <= 1)
                }
                .padding(8)
            }
            .frame(width: 220)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let group = store.settings.groups.first(where: { $0.id == selection }) {
                        groupEditor(group)
                            .id(group.id)
                    } else {
                        Text("Select a group to edit which layouts it holds.").foregroundStyle(.secondary)
                    }
                    Divider()
                    viewModeAssignments
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { selection = selection ?? store.settings.groups.first?.id }
    }

    private func groupNameBinding(for group: LayoutGroup) -> Binding<String> {
        Binding(
            get: { store.settings.groups.first { $0.id == group.id }?.name ?? group.name },
            set: { updated in
                if let i = store.settings.groups.firstIndex(where: { $0.id == group.id }) {
                    store.settings.groups[i].name = updated
                }
            }
        )
    }

    private func groupEditor(_ group: LayoutGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Group name", text: groupNameBinding(for: group))
                .textFieldStyle(.plain)
                .font(.title2.bold())

            List {
                ForEach(group.layoutIDs, id: \.self) { id in
                    HStack {
                        if let layout = store.layout(id: id) {
                            LayoutPreview(layout: layout).frame(width: 40)
                            Text(layout.name)
                        } else {
                            Text("Missing layout").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            if let i = store.settings.groups.firstIndex(where: { $0.id == group.id }) {
                                store.settings.groups[i].layoutIDs.removeAll { $0 == id }
                            }
                        } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                    }
                }
                .onMove { offsets, destination in
                    if let i = store.settings.groups.firstIndex(where: { $0.id == group.id }) {
                        store.settings.groups[i].layoutIDs.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
            }
            .frame(minHeight: 220)

            Menu {
                ForEach(store.allLayouts.filter { !group.layoutIDs.contains($0.id) }) { layout in
                    Button(layout.name) {
                        if let i = store.settings.groups.firstIndex(where: { $0.id == group.id }) {
                            store.settings.groups[i].layoutIDs.append(layout.id)
                        }
                    }
                }
            } label: {
                Label("Add Layout", systemImage: "plus")
            }
            .fixedSize()
            Text("Drag rows to change the order they appear in the panel.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var viewModeAssignments: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Group used by each view mode").font(.headline)
            ForEach(ViewMode.allCases) { mode in
                Picker(mode.title, selection: Binding(
                    get: { store.group(for: mode)?.id ?? "" },
                    set: { store.settings.groupForMode[mode.rawValue] = $0 }
                )) {
                    ForEach(store.settings.groups) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 360)
            }
        }
    }

    private func addGroup() {
        let group = LayoutGroup(name: "New Group", layoutIDs: [])
        store.settings.groups.append(group)
        selection = group.id
    }

    private func deleteGroup() {
        guard let id = selection, store.settings.groups.count > 1 else { return }
        store.settings.groups.removeAll { $0.id == id }
        store.settings.groupForMode = store.settings.groupForMode.filter { $0.value != id }
        selection = store.settings.groups.first?.id
    }
}

// MARK: - Shortcuts

struct ShortcutsTab: View {
    @EnvironmentObject private var store: WindowStore
    @EnvironmentObject private var appStore: Store

    var body: some View {
        Form {
            Section("Actions") {
                row("Command Palette", ActionID.commandPalette)
                row("Quick Layout (drag across a grid)", ActionID.quickLayout)
                row("Undo last window move", ActionID.undoMove)
                row("Switch layout-panel view mode", ActionID.cycleViewMode)
                row("Apply Auto Layout now", ActionID.autoLayout)
                row("Capture window → Desktop", ActionID.captureDesktop)
                row("Capture window → Clipboard", ActionID.captureClipboard)
            }
            Section("Workflows") {
                if appStore.workflows.isEmpty {
                    Text("No workflows yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appStore.workflows) { workflow in
                        row(workflow.name, ActionID.workflow(workflow.id))
                    }
                }
            }
            Section("Quick Positions (move without resizing)") {
                ForEach(QuickPosition.allCases) { row($0.title, ActionID.position($0)) }
            }
            Section("Layouts") {
                ForEach(store.allLayouts) { row($0.name, ActionID.layout($0.id)) }
            }
            Text("Shortcuts work in any app and act on the window you were last using. Every shortcut needs a modifier key (⌃ ⌥ ⇧ ⌘); press Delete while recording to clear one.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private func row(_ title: String, _ id: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            ShortcutRecorder(hotkey: Binding(
                get: { store.settings.hotkeys[id] },
                set: { store.settings.hotkeys[id] = $0 }
            ))
            .frame(width: 130, height: 24)
        }
    }
}

// MARK: - Auto Layout

struct AutoLayoutTab: View {
    @EnvironmentObject private var store: WindowStore
    @State private var screens: [NSScreen] = NSScreen.screens
    @State private var filterDisplay: Int?

    private var visibleRules: [AutoRule] {
        guard let filterDisplay else { return store.settings.autoRules }
        return store.settings.autoRules.filter { $0.display == filterDisplay }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Place windows automatically when an app launches or opens a window", isOn: $store.settings.autoLayoutEnabled)
            Text("Tell WorkFlows where each app's windows belong. Rules only act when a window appears, so they never fight you after that.")
                .font(.caption).foregroundStyle(.secondary)

            DisplayMapBanner(
                screens: screens,
                rules: store.settings.autoRules,
                filterDisplay: $filterDisplay
            )

            List {
                ForEach(visibleRules) { rule in
                    let ruleBinding = binding(for: rule.id, fallback: rule)
                    HStack {
                        Toggle("", isOn: ruleBinding.isEnabled).labelsHidden()
                        TextField("App name", text: ruleBinding.appName).frame(width: 150)
                        ChoiceMenu(title: "Running apps", loader: Discovery.runningApps) {
                            ruleBinding.appName.wrappedValue = $0.value
                        }
                        VisualLayoutPicker(selection: ruleBinding.layoutID, appNameHint: rule.appName)
                            .frame(width: 175, alignment: .leading)
                        VisualDisplayPicker(selectedDisplay: ruleBinding.display, screens: screens)
                            .frame(width: 205, alignment: .leading)
                        Spacer()
                        Button(role: .destructive) {
                            store.settings.autoRules.removeAll { $0.id == rule.id }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
            }

            HStack {
                Button {
                    store.settings.autoRules.append(AutoRule(display: filterDisplay ?? 0))
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                Button {
                    _ = WorkspaceSnapshot.snapshotToAutoRules(windowStore: store)
                } label: {
                    Label("Capture Open Windows", systemImage: "camera.viewfinder")
                }
                .help("Create or update rules from your currently open windows")
                Button("Apply Now") { AppDelegate.windows.perform(ActionID.autoLayout) }
                Spacer()
            }
        }
        .padding()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    private func binding(for id: AutoRule.ID, fallback: AutoRule) -> Binding<AutoRule> {
        Binding(
            get: { store.settings.autoRules.first { $0.id == id } ?? fallback },
            set: { updated in
                if let index = store.settings.autoRules.firstIndex(where: { $0.id == id }) {
                    store.settings.autoRules[index] = updated
                }
            }
        )
    }
}

// MARK: - Remote

struct RemoteTab: View {
    @EnvironmentObject private var store: WindowStore
    @State private var copied = false
    @State private var qrImage: NSImage?

    private var address: String {
        RemoteServer.address(port: store.settings.remotePort, token: store.settings.remoteToken)
    }

    var body: some View {
        Form {
            Section {
                Toggle("Enable Remote Control", isOn: $store.settings.remoteEnabled)
                Text("Serves a page on your local network. Open the address below on an iPhone, iPad or any browser to apply layouts to the Mac's active window, move or capture it, and run workflows.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if store.settings.remoteEnabled {
                Section("Address") {
                    HStack {
                        Text(address).textSelection(.enabled).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button(copied ? "Copied" : "Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(address, forType: .string)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                    }
                    if let qr = qrImage {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 160, height: 160)
                    }
                    HStack {
                        Stepper("Port: \(store.settings.remotePort)", value: $store.settings.remotePort, in: 1024...65535)
                        Spacer()
                        Button("New Secret Address") { store.settings.remoteToken = WindowSettings.makeToken() }
                    }
                }
                Section {
                    Text("The secret in the address is the only protection, and the connection isn't encrypted. Use it on a network you trust, and turn this off when you don't need it. Making a new secret address locks out old links.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task(id: address) {
            qrImage = RemoteServer.qrCode(for: address)
        }
    }
}
