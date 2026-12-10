import AppKit
import SwiftUI

/// Rich popover UI shown when clicking the WorkFlows menu bar icon.
struct MenuBarPopoverView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var runner: Runner
    @EnvironmentObject private var windows: WindowManager
    @EnvironmentObject private var windowStore: WindowStore
    @ObservedObject var loginItem: LoginItem

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerSection

            Divider()

            workflowsSection

            Divider()

            quickLayoutsSection

            Divider()

            quickTogglesAndFooter
        }
        .padding(12)
        .frame(width: 320)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            Label("WorkFlows", systemImage: "bolt.circle.fill")
                .font(.headline)

            if !WindowEngine.isTrusted {
                Button {
                    WindowEngine.requestTrust()
                    openMainWindow(section: .general)
                } label: {
                    Label("Accessibility", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("Accessibility permission needed to move windows")
            }

            Spacer()

            Button {
                dismiss()
                DispatchQueue.main.async {
                    windows.toggleCommandPalette()
                }
            } label: {
                Image(systemName: "command")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Open Command Palette (⌥Space)")

            Button {
                Task {
                    if await WorkspaceSnapshot.snapshotToWorkflow(store: store, windowStore: windowStore) != nil {
                        openMainWindow(section: .workflows)
                    }
                }
            } label: {
                Image(systemName: "camera.viewfinder")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Snapshot Current Workspace into a Workflow")
        }
    }

    // MARK: - Workflows

    private var workflowsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("WORKFLOWS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let summary = runner.lastSummary, !runner.isRunning {
                    Text(summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if runner.isRunning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Running “\(runner.runningName ?? "")”…")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        runner.cancel()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12)))
            }

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(store.workflows) { workflow in
                        let enabledCount = workflow.steps.filter(\.isEnabled).count
                        Button {
                            runner.run(workflow)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: workflow.symbol)
                                    .frame(width: 16)
                                    .foregroundStyle(Color.accentColor)
                                Text(workflow.name)
                                    .lineLimit(1)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(enabledCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                                Image(systemName: "play.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                        }
                        .buttonStyle(.plain)
                        .disabled(runner.isRunning)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
    }

    // MARK: - Quick Layouts

    private var quickLayoutsSection: some View {
        let layouts = Array(windowStore.panelLayouts(for: windowStore.settings.viewMode).prefix(8))

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("QUICK LAYOUTS")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let status = windows.status {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(layouts) { layout in
                    Button {
                        windows.perform(ActionID.layout(layout.id))
                    } label: {
                        VStack(spacing: 3) {
                            LayoutPreview(layout: layout)
                                .frame(height: 26)
                            Text(layout.name)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.primary)
                        }
                        .padding(5)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    }
                    .buttonStyle(.plain)
                    .help(layout.name)
                }
            }

            HStack(spacing: 6) {
                Button("Quick Grid") {
                    dismiss()
                    windows.perform(ActionID.quickLayout)
                }
                .controlSize(.small)

                Button("Undo") {
                    windows.perform(ActionID.undoMove)
                }
                .controlSize(.small)

                Menu("Capture") {
                    Button("Save to Desktop") { windows.perform(ActionID.captureDesktop) }
                    Button("Copy to Clipboard") { windows.perform(ActionID.captureClipboard) }
                }
                .controlSize(.small)

                Button("Auto") {
                    windows.perform(ActionID.autoLayout)
                }
                .controlSize(.small)
                .help("Apply Auto Layout Now")
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Toggles & Footer

    private var quickTogglesAndFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Drag Snap", isOn: $windowStore.settings.dragEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Toggle("Auto Layout", isOn: $windowStore.settings.autoLayoutEnabled)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                Spacer()

                Button {
                    openMainWindow(section: .remote)
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(windowStore.settings.remoteEnabled ? Color.green : Color.secondary.opacity(0.5))
                            .frame(width: 6, height: 6)
                        Text("Remote")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Open Remote Control settings")
            }

            if let error = loginItem.errorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Toggle("Login", isOn: Binding(
                    get: { loginItem.isEnabled },
                    set: { loginItem.set($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
                .help("Launch WorkFlows at Login")

                Spacer()

                Button("Open App…") {
                    openMainWindow(section: store.selectedSection)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func openMainWindow(section: AppSection) {
        store.selectedSection = section
        dismiss()
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
