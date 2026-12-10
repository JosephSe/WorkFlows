import Foundation
import ServiceManagement

enum AppSection: String, CaseIterable, Identifiable {
    case workflows, history, layouts, autoLayout, shortcuts, remote, general
    var id: String { rawValue }

    var title: String {
        switch self {
        case .workflows: "Workflows"
        case .history: "Run History"
        case .layouts: "Layouts & Groups"
        case .autoLayout: "Auto Layout"
        case .shortcuts: "Shortcuts"
        case .remote: "Remote"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .workflows: "bolt.circle"
        case .history: "clock.arrow.circlepath"
        case .layouts: "rectangle.split.2x2"
        case .autoLayout: "rectangle.3.group"
        case .shortcuts: "keyboard"
        case .remote: "iphone.gen3"
        case .general: "gearshape"
        }
    }
}

/// Workflows persisted as JSON at ~/Library/Application Support/WorkFlows/workflows.json
@MainActor
final class Store: ObservableObject {
    @Published var workflows: [Workflow] {
        didSet { scheduleSave() }
    }
    @Published var pendingSelection: Workflow.ID?
    @Published var selectedSection: AppSection = .workflows

    private let fileURL: URL
    private var saveTask: Task<Void, Never>?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WorkFlows", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("workflows.json")
        fileURL = url

        if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder().decode([Workflow].self, from: data) {
                workflows = decoded
            } else {
                // Unreadable file: keep a copy before the defaults overwrite it.
                try? data.write(to: url.appendingPathExtension("bak"))
                workflows = Workflow.defaults
            }
        } else {
            workflows = Workflow.defaults
        }

        // "Stop Work" shipped after the first release: add it once to existing installs, never again,
        // so deleting it sticks.
        let flag = "seededStopWork"
        if !UserDefaults.standard.bool(forKey: flag) {
            UserDefaults.standard.set(true, forKey: flag)
            if !workflows.contains(where: { $0.name == Workflow.stopWork.name }) {
                workflows.append(Workflow.stopWork)
            }
        }
    }

    private var syncedNames: [String]?
    private static let launcherQueue = DispatchQueue(label: "workflows.launchers")

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.flushSave()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(workflows) {
            try? data.write(to: fileURL, options: .atomic)
        }
        syncLaunchers()
    }

    /// Clears references to a deleted custom layout from workflow arrangeWindow steps.
    func clearDeletedLayout(id: String) {
        var updated = workflows
        var changed = false
        for wi in updated.indices {
            for si in updated[wi].steps.indices
            where (updated[wi].steps[si].kind == .arrangeWindow || updated[wi].steps[si].kind == .openAndArrangeApp)
                && updated[wi].steps[si].secondary == id {
                updated[wi].steps[si].secondary = ""
                changed = true
            }
        }
        if changed { workflows = updated }
    }

    /// Keeps the Spotlight launcher apps in step with the workflow list (only when ids/names change).
    func syncLaunchers() {
        let names = workflows.map { "\($0.id)\($0.name)" }
        guard names != syncedNames else { return }
        syncedNames = names
        let snapshot = workflows
        Self.launcherQueue.async { Launchers.sync(snapshot) }
    }
}

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled = SMAppService.mainApp.status == .enabled
    @Published private(set) var errorMessage: String?

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        isEnabled = SMAppService.mainApp.status == .enabled
    }
}
