import AppKit
import Foundation
import UniformTypeIdentifiers

/// Portable JSON bundle containing workflows, referenced custom layouts, and optional Auto Layout rules.
struct WorkflowBundle: Codable, Equatable {
    static let currentVersion = 1
    static let fileExtension = "workflows"

    var version: Int = WorkflowBundle.currentVersion
    var exportedAt: Date = Date()
    var workflows: [Workflow]
    var customLayouts: [Layout] = []
    var autoRules: [AutoRule] = []

    init(
        version: Int = WorkflowBundle.currentVersion,
        exportedAt: Date = Date(),
        workflows: [Workflow],
        customLayouts: [Layout] = [],
        autoRules: [AutoRule] = []
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.workflows = workflows
        self.customLayouts = customLayouts
        self.autoRules = autoRules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? WorkflowBundle.currentVersion
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        workflows = try c.decodeIfPresent([Workflow].self, forKey: .workflows) ?? []
        customLayouts = try c.decodeIfPresent([Layout].self, forKey: .customLayouts) ?? []
        autoRules = try c.decodeIfPresent([AutoRule].self, forKey: .autoRules) ?? []
    }

    static var contentType: UTType {
        UTType(filenameExtension: fileExtension) ?? .json
    }

    static func exportBundle(
        workflows: [Workflow],
        allCustomLayouts: [Layout],
        includeAllCustomLayouts: Bool = false,
        autoRules: [AutoRule] = []
    ) -> WorkflowBundle {
        let nonBuiltIn = allCustomLayouts.filter { !$0.isBuiltIn }
        let includedLayouts: [Layout]
        if includeAllCustomLayouts {
            includedLayouts = nonBuiltIn
        } else {
            var referencedIDs = Set<String>()
            for workflow in workflows {
                for step in workflow.steps where step.kind == .arrangeWindow || step.kind == .openAndArrangeApp {
                    if !step.secondary.isEmpty {
                        referencedIDs.insert(step.secondary)
                    }
                }
            }
            for rule in autoRules where !rule.layoutID.isEmpty {
                referencedIDs.insert(rule.layoutID)
            }
            includedLayouts = nonBuiltIn.filter { referencedIDs.contains($0.id) }
        }
        return WorkflowBundle(
            workflows: workflows,
            customLayouts: includedLayouts,
            autoRules: autoRules
        )
    }

    func encodeData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func decode(from data: Data) throws -> WorkflowBundle {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let bundle = try? isoDecoder.decode(WorkflowBundle.self, from: data) {
            return bundle
        }
        return try JSONDecoder().decode(WorkflowBundle.self, from: data)
    }

    struct ImportResult: Equatable {
        let workflowsAdded: Int
        let layoutsAdded: Int
        let autoRulesAdded: Int
        let importedWorkflowIDs: [Workflow.ID]

        var summary: String {
            var parts: [String] = []
            if workflowsAdded > 0 {
                parts.append("\(workflowsAdded) workflow\(workflowsAdded == 1 ? "" : "s")")
            }
            if layoutsAdded > 0 {
                parts.append("\(layoutsAdded) layout\(layoutsAdded == 1 ? "" : "s")")
            }
            if autoRulesAdded > 0 {
                parts.append("\(autoRulesAdded) rule\(autoRulesAdded == 1 ? "" : "s")")
            }
            return parts.isEmpty ? "Nothing new imported" : "Imported " + parts.joined(separator: ", ")
        }
    }

    @discardableResult
    static func merge(
        _ bundle: WorkflowBundle,
        into workflows: inout [Workflow],
        customLayouts: inout [Layout],
        autoRules: inout [AutoRule]
    ) -> ImportResult {
        var existingLayoutIDs = Set(customLayouts.map(\.id))
        var layoutsAdded = 0
        for layout in bundle.customLayouts where !layout.isBuiltIn && !existingLayoutIDs.contains(layout.id) {
            customLayouts.append(layout)
            existingLayoutIDs.insert(layout.id)
            layoutsAdded += 1
        }

        var existingNames = Set(workflows.map(\.name))
        var workflowsAdded = 0
        var importedIDs: [Workflow.ID] = []
        for workflow in bundle.workflows {
            var copy = workflow
            copy.id = UUID()
            copy.steps = copy.steps.map { step in
                var s = step
                s.id = UUID()
                return s
            }
            copy.triggers = copy.triggers.map { trigger in
                var t = trigger
                t.id = UUID()
                return t
            }
            copy.name = uniqueName(copy.name, existingNames: existingNames)
            existingNames.insert(copy.name)
            workflows.append(copy)
            importedIDs.append(copy.id)
            workflowsAdded += 1
        }

        var rulesAdded = 0
        for rule in bundle.autoRules {
            let duplicate = autoRules.contains {
                $0.appName.caseInsensitiveCompare(rule.appName) == .orderedSame
                    && $0.layoutID == rule.layoutID
                    && $0.display == rule.display
            }
            if !duplicate {
                var copy = rule
                copy.id = UUID()
                autoRules.append(copy)
                rulesAdded += 1
            }
        }

        return ImportResult(
            workflowsAdded: workflowsAdded,
            layoutsAdded: layoutsAdded,
            autoRulesAdded: rulesAdded,
            importedWorkflowIDs: importedIDs
        )
    }

    private static func uniqueName(_ base: String, existingNames: Set<String>) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateBase = trimmed.isEmpty ? "Imported Workflow" : trimmed
        if !existingNames.contains(candidateBase) {
            return candidateBase
        }
        let firstImported = "\(candidateBase) (Imported)"
        if !existingNames.contains(firstImported) {
            return firstImported
        }
        var n = 2
        while existingNames.contains("\(candidateBase) (Imported \(n))") {
            n += 1
        }
        return "\(candidateBase) (Imported \(n))"
    }

    @MainActor
    static func presentExportPanel(
        workflows: [Workflow],
        windowStore: WindowStore,
        defaultFileName: String,
        includeAllCustomLayouts: Bool = false,
        includeAutoRules: Bool = false
    ) {
        let bundle = exportBundle(
            workflows: workflows,
            allCustomLayouts: windowStore.settings.customLayouts,
            includeAllCustomLayouts: includeAllCustomLayouts,
            autoRules: includeAutoRules ? windowStore.settings.autoRules : []
        )

        let sanitized = defaultFileName
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = sanitized.isEmpty ? "WorkFlows" : sanitized

        let panel = NSSavePanel()
        panel.allowedContentTypes = [contentType]
        panel.nameFieldStringValue = "\(baseName).\(fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let data = try bundle.encodeData()
            try data.write(to: url, options: .atomic)
            HUDToast.shared.show(
                "Exported \(workflows.count) workflow\(workflows.count == 1 ? "" : "s")",
                subtitle: url.lastPathComponent,
                style: .success,
                duration: 2.2
            )
        } catch {
            HUDToast.shared.show("Export failed", subtitle: error.localizedDescription, style: .error, duration: 3.0)
        }
    }

    @MainActor
    @discardableResult
    static func presentImportPanel(store: Store, windowStore: WindowStore) -> Workflow.ID? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [contentType, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        do {
            let data = try Data(contentsOf: url)
            let bundle = try decode(from: data)
            var nextWorkflows = store.workflows
            var nextLayouts = windowStore.settings.customLayouts
            var nextRules = windowStore.settings.autoRules
            let result = merge(bundle, into: &nextWorkflows, customLayouts: &nextLayouts, autoRules: &nextRules)
            store.workflows = nextWorkflows
            windowStore.settings.customLayouts = nextLayouts
            windowStore.settings.autoRules = nextRules
            HUDToast.shared.show(result.summary, subtitle: url.lastPathComponent, style: .success, duration: 2.4)
            return result.importedWorkflowIDs.first
        } catch {
            HUDToast.shared.show("Import failed", subtitle: error.localizedDescription, style: .error, duration: 3.0)
            return nil
        }
    }
}
