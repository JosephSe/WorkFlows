import SwiftUI

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case succeeded = "Succeeded"
    case failed = "Failed"
    var id: String { rawValue }
}

/// Chronological audit trail of workflow runs with per-step timing and errors.
struct RunHistoryView: View {
    @EnvironmentObject private var history: RunHistoryStore
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var runner: Runner
    @State private var filter: HistoryFilter = .all

    private var filteredRecords: [WorkflowRunRecord] {
        switch filter {
        case .all:
            return history.records
        case .succeeded:
            return history.records.filter { $0.status == .succeeded }
        case .failed:
            return history.records.filter { $0.status == .failed }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Run History", systemImage: "clock.arrow.circlepath")
                    .font(.headline)

                Picker("Filter", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                Spacer()

                Text("\(filteredRecords.count) run\(filteredRecords.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()

                Button("Clear History") {
                    history.clear()
                }
                .disabled(history.records.isEmpty)
            }
            .padding()

            Divider()

            if filteredRecords.isEmpty {
                ContentUnavailableView {
                    Label(history.records.isEmpty ? "No Runs Yet" : "No Matching Runs", systemImage: "clock")
                } description: {
                    Text(history.records.isEmpty
                         ? "Workflow executions from the app, triggers, Spotlight, or remote will appear here."
                         : "Try switching the filter back to All.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredRecords) { record in
                    RunRecordRow(record: record)
                }
            }
        }
    }
}

private struct RunRecordRow: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var runner: Runner
    let record: WorkflowRunRecord
    @State private var expanded = false

    private var matchingWorkflow: Workflow? {
        store.workflows.first { $0.id == record.workflowID }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if record.stepRecords.isEmpty {
                    Text("No step details recorded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(record.stepRecords) { step in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Image(systemName: step.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(step.succeeded ? .green : .red)
                                    .font(.caption)
                                Text(step.summary)
                                    .font(.caption)
                                Spacer()
                                Text(formatDuration(step.durationSeconds))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if let errorMessage = step.errorMessage, !errorMessage.isEmpty {
                                Text(errorMessage)
                                    .font(.caption2)
                                    .foregroundStyle(.red)
                                    .padding(.leading, 20)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: record.status.symbol)
                    .foregroundStyle(statusColor(record.status))

                Image(systemName: record.workflowSymbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(record.workflowName)
                            .font(.headline)
                        Label(record.source.label, systemImage: record.source.symbol)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                    }
                    HStack(spacing: 8) {
                        Text(record.startedAt, style: .date)
                        Text(record.startedAt, style: .time)
                        Text("•")
                        Text(formatDuration(record.durationSeconds))
                            .monospacedDigit()
                        Text("•")
                        Text("\(record.passedCount)/\(record.stepRecords.count) steps")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if let workflow = matchingWorkflow {
                    Button {
                        runner.run(workflow, source: .manual)
                    } label: {
                        Label("Run Again", systemImage: "play.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(runner.isRunning || runner.testingStepID != nil)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func statusColor(_ status: RunStatus) -> Color {
        switch status {
        case .succeeded: .green
        case .failed: .red
        case .cancelled: .orange
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        if seconds < 1 {
            return "\(Int((seconds * 1000).rounded())) ms"
        }
        return String(format: "%.1fs", seconds)
    }
}
