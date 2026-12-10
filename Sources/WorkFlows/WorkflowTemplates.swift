import AppKit
import SwiftUI

struct WorkflowTemplate: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let symbol: String
    let stepSummary: [String]
}

/// Starter workflow templates and first-run onboarding gallery with permission checks and device detection.
enum WorkflowTemplates {
    static let all: [WorkflowTemplate] = [
        WorkflowTemplate(
            id: "deep-work",
            name: "Deep Work",
            subtitle: "Side-by-side browser & notes with quiet audio",
            symbol: "laptopcomputer",
            stepSummary: ["Open Safari (Left)", "Open Notes (Right)", "Bluetooth (optional)", "Audio Output (optional)", "Volume 35%"]
        ),
        WorkflowTemplate(
            id: "focus-gaming",
            name: "Focus / Gaming",
            subtitle: "Quit chat apps, connect audio, and tidy windows",
            symbol: "gamecontroller.fill",
            stepSummary: ["Quit Slack & Teams", "Bluetooth (optional)", "Audio Output (optional)", "Volume 60%", "Apply Auto Layout"]
        ),
        WorkflowTemplate(
            id: "meeting-mode",
            name: "Meeting Mode",
            subtitle: "Calendar & Notes split with call volume ready",
            symbol: "video.fill",
            stepSummary: ["Open Calendar (Left)", "Open Notes (Right)", "Audio Output (optional)", "Volume 70%", "Wait 1s"]
        ),
    ]

    static func materialize(
        _ template: WorkflowTemplate,
        audioOutput: String? = nil,
        bluetoothDevice: Choice? = nil
    ) -> Workflow {
        let leftHalf = BuiltInLayouts.prefix + "left-half"
        let rightHalf = BuiltInLayouts.prefix + "right-half"
        let trimmedAudio = audioOutput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasAudio = !trimmedAudio.isEmpty
        let hasBluetooth = bluetoothDevice.map { !$0.value.isEmpty } ?? false

        func bluetoothStep() -> Step {
            Step(
                kind: .bluetoothConnect,
                isEnabled: hasBluetooth,
                primary: bluetoothDevice?.value ?? "",
                secondary: bluetoothDevice?.label ?? "Paired speaker / headphones"
            )
        }

        func audioStep() -> Step {
            Step(
                kind: .audioOutput,
                isEnabled: hasAudio,
                primary: hasAudio ? trimmedAudio : "Built-in Output"
            )
        }

        let steps: [Step]
        switch template.id {
        case "deep-work":
            steps = [
                Step(kind: .openApp, primary: "Safari"),
                Step(kind: .arrangeWindow, primary: "Safari", secondary: leftHalf),
                Step(kind: .openApp, primary: "Notes"),
                Step(kind: .arrangeWindow, primary: "Notes", secondary: rightHalf),
                bluetoothStep(),
                audioStep(),
                Step(kind: .setVolume, amount: 35),
            ]
        case "focus-gaming":
            steps = [
                Step(kind: .quitApp, primary: "Slack"),
                Step(kind: .quitApp, primary: "Microsoft Teams"),
                bluetoothStep(),
                audioStep(),
                Step(kind: .setVolume, amount: 60),
                Step(kind: .applyAutoLayout),
            ]
        case "meeting-mode":
            steps = [
                Step(kind: .openApp, primary: "Calendar"),
                Step(kind: .arrangeWindow, primary: "Calendar", secondary: leftHalf),
                Step(kind: .openApp, primary: "Notes"),
                Step(kind: .arrangeWindow, primary: "Notes", secondary: rightHalf),
                audioStep(),
                Step(kind: .setVolume, amount: 70),
                Step(kind: .wait, amount: 1),
            ]
        default:
            steps = []
        }

        return Workflow(name: template.name, symbol: template.symbol, steps: steps)
    }
}

struct TemplateGallerySheet: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    var onSelect: (Workflow.ID) -> Void

    @State private var accessibilityGranted = WindowEngine.isTrusted
    @State private var screenRecordingGranted = WindowCapture.isAllowed
    @State private var detectedAudio: String?
    @State private var detectedBluetooth: Choice?
    @State private var useDetectedDevices = true
    @State private var isDetecting = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Workflow Templates")
                        .font(.title2.bold())
                    Text("Start with a pre-built workflow tailored to your Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
            }

            permissionsStrip
            devicesBar

            HStack(alignment: .top, spacing: 12) {
                ForEach(WorkflowTemplates.all) { template in
                    templateCard(template)
                }
            }
        }
        .padding(18)
        .frame(width: 700)
        .task {
            accessibilityGranted = WindowEngine.isTrusted
            screenRecordingGranted = WindowCapture.isAllowed
            async let audioTask = Discovery.currentAudioOutput()
            async let btTask = Discovery.pairedBluetoothDevices()
            detectedAudio = await audioTask
            detectedBluetooth = await btTask.first
            isDetecting = false
        }
    }

    private var permissionsStrip: some View {
        HStack(spacing: 12) {
            permissionBadge(
                title: "Accessibility",
                granted: accessibilityGranted,
                ask: {
                    WindowEngine.requestTrust()
                    accessibilityGranted = WindowEngine.isTrusted
                },
                pane: "Privacy_Accessibility"
            )
            permissionBadge(
                title: "Screen Recording",
                granted: screenRecordingGranted,
                ask: {
                    WindowCapture.requestAccess()
                    screenRecordingGranted = WindowCapture.isAllowed
                },
                pane: "Privacy_ScreenCapture"
            )
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func permissionBadge(title: String, granted: Bool, ask: @escaping () -> Void, pane: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.caption.weight(.medium))
            if !granted {
                Button("Allow", action: ask)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.mini)
            }
        }
    }

    private var devicesBar: some View {
        HStack(spacing: 10) {
            Toggle("Use detected audio & Bluetooth", isOn: $useDetectedDevices)
                .toggleStyle(.checkbox)
            Spacer()
            if isDetecting {
                ProgressView().controlSize(.small)
                Text("Scanning devices…").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    if let detectedAudio {
                        Label(detectedAudio, systemImage: "speaker.wave.2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let detectedBluetooth {
                        Label(detectedBluetooth.label, systemImage: "headphones")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if detectedAudio == nil && detectedBluetooth == nil {
                        Text("Optional device steps will be added disabled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func templateCard(_ template: WorkflowTemplate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: template.symbol)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                Text(template.name)
                    .font(.headline)
            }

            Text(template.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(template.stepSummary, id: \.self) { chip in
                    Text(chip)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }

            Spacer(minLength: 4)

            Button {
                let workflow = WorkflowTemplates.materialize(
                    template,
                    audioOutput: useDetectedDevices ? detectedAudio : nil,
                    bluetoothDevice: useDetectedDevices ? detectedBluetooth : nil
                )
                store.workflows.append(workflow)
                onSelect(workflow.id)
                HUDToast.shared.show("Created “\(workflow.name)”", style: .success)
                dismiss()
            } label: {
                Text("Use Template")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
    }
}
