import Foundation

/// Window-manager settings, layouts, groups, shortcuts and Auto Layout rules, persisted as JSON at
/// ~/Library/Application Support/WorkFlows/windows.json (kept apart from workflows.json).
@MainActor
final class WindowStore: ObservableObject {
    @Published var settings: WindowSettings {
        didSet { scheduleSave() }
    }

    var onDeleteLayout: ((String) -> Void)?

    private let fileURL: URL
    private var saveTask: Task<Void, Never>?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WorkFlows", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("windows.json")
        fileURL = url

        if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder().decode(WindowSettings.self, from: data) {
                settings = decoded
            } else {
                try? data.write(to: url.appendingPathExtension("bak"))
                settings = WindowSettings()
            }
        } else {
            settings = WindowSettings()
        }
    }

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
        if let data = try? encoder.encode(settings) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    var allLayouts: [Layout] { BuiltInLayouts.all + settings.customLayouts }

    func layout(id: String) -> Layout? {
        allLayouts.first { $0.id == id }
    }

    func group(for mode: ViewMode) -> LayoutGroup? {
        let wanted = settings.groupForMode[mode.rawValue] ?? LayoutGroup.standardID
        return settings.groups.first { $0.id == wanted } ?? settings.groups.first
    }

    func layouts(in group: LayoutGroup) -> [Layout] {
        group.layoutIDs.compactMap { layout(id: $0) }
    }

    /// The layouts shown by the panel for `mode`.
    func panelLayouts(for mode: ViewMode) -> [Layout] {
        group(for: mode).map { layouts(in: $0) } ?? []
    }

    func addLayout(_ layout: Layout) {
        settings.customLayouts.append(layout)
    }

    func deleteLayout(id: String) {
        settings.customLayouts.removeAll { $0.id == id }
        for index in settings.groups.indices {
            settings.groups[index].layoutIDs.removeAll { $0 == id }
        }
        settings.hotkeys[ActionID.layout(id)] = nil
        settings.autoRules.removeAll { $0.layoutID == id }
        onDeleteLayout?(id)
    }
}
