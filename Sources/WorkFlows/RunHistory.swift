import Foundation

enum RunTriggerSource: String, Codable, Equatable, CaseIterable {
    case manual
    case trigger
    case remote
    case spotlight
    case hotkey
    case palette

    var label: String {
        switch self {
        case .manual: "Manual"
        case .trigger: "Trigger"
        case .remote: "Remote"
        case .spotlight: "Spotlight"
        case .hotkey: "Hotkey"
        case .palette: "Command Palette"
        }
    }

    var symbol: String {
        switch self {
        case .manual: "hand.tap"
        case .trigger: "clock.badge.checkmark"
        case .remote: "iphone.gen3"
        case .spotlight: "magnifyingglass"
        case .hotkey: "keyboard"
        case .palette: "command"
        }
    }
}

enum RunStatus: String, Codable, Equatable {
    case succeeded
    case failed
    case cancelled

    var label: String {
        switch self {
        case .succeeded: "Succeeded"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }

    var symbol: String {
        switch self {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle.fill"
        }
    }
}

struct RunStepRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var summary: String
    var succeeded: Bool
    var errorMessage: String?
    var durationSeconds: Double
}

struct WorkflowRunRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var workflowID: UUID
    var workflowName: String
    var workflowSymbol: String
    var startedAt: Date
    var finishedAt: Date
    var status: RunStatus
    var source: RunTriggerSource
    var stepRecords: [RunStepRecord]

    var durationSeconds: Double {
        max(0, finishedAt.timeIntervalSince(startedAt))
    }

    var passedCount: Int {
        stepRecords.filter(\.succeeded).count
    }

    var failedCount: Int {
        stepRecords.filter { !$0.succeeded }.count
    }
}

/// Persists recent workflow executions at ~/Library/Application Support/WorkFlows/history.json.
@MainActor
final class RunHistoryStore: ObservableObject {
    @Published private(set) var records: [WorkflowRunRecord] = []

    static let maxRecords = 100

    nonisolated static var defaultFileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WorkFlows", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    private let fileURL: URL?

    init(fileURL: URL? = RunHistoryStore.defaultFileURL) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([WorkflowRunRecord].self, from: data) {
                records = Array(decoded.prefix(Self.maxRecords))
            }
        }
    }

    func append(_ record: WorkflowRunRecord) {
        records.insert(record, at: 0)
        if records.count > Self.maxRecords {
            records.removeLast(records.count - Self.maxRecords)
        }
        save()
    }

    func clear() {
        records.removeAll()
        save()
    }

    func records(for workflowID: Workflow.ID) -> [WorkflowRunRecord] {
        records.filter { $0.workflowID == workflowID }
    }

    private func save() {
        guard let fileURL else { return }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
