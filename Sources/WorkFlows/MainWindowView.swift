import SwiftUI

private enum LayoutsSubTab: String, CaseIterable, Identifiable {
    case layouts = "Layouts"
    case groups = "Groups"
    var id: String { rawValue }
}

/// Unified main window combining Workflows and all Window Manager configuration sections.
struct MainWindowView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var windowStore: WindowStore
    @State private var layoutsSubTab: LayoutsSubTab = .layouts
    @State private var accessibilityGranted = WindowEngine.isTrusted

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $store.selectedSection) { section in
                HStack {
                    Label(section.title, systemImage: section.symbol)
                    Spacer()
                    if section == .general && !accessibilityGranted {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("Accessibility permission required")
                    }
                }
                .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 230)
        } detail: {
            detailView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            accessibilityGranted = WindowEngine.isTrusted
            while !Task.isCancelled && !accessibilityGranted {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { break }
                accessibilityGranted = WindowEngine.isTrusted
            }
        }
    }

    @ViewBuilder
    private var detailView: some View {
        switch store.selectedSection {
        case .workflows:
            EditorView()
        case .history:
            RunHistoryView()
        case .layouts:
            VStack(spacing: 0) {
                HStack {
                    Picker("", selection: $layoutsSubTab) {
                        ForEach(LayoutsSubTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                .padding(.vertical, 10)
                Divider()
                switch layoutsSubTab {
                case .layouts:
                    LayoutsTab()
                case .groups:
                    GroupsTab()
                }
            }
        case .autoLayout:
            AutoLayoutTab()
        case .shortcuts:
            ShortcutsTab()
        case .remote:
            RemoteTab()
        case .general:
            GeneralTab()
        }
    }
}
