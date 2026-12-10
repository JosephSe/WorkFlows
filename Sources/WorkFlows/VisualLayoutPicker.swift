import SwiftUI

/// Visual popover picker displaying miniature `LayoutPreview` thumbnails instead of a plain text dropdown.
struct VisualLayoutPicker: View {
    @Binding var selection: String
    var appNameHint: String = ""
    var placeholder: String = "Choose Layout…"

    @EnvironmentObject private var windowStore: WindowStore
    @State private var isPresented = false

    private var selectedLayout: Layout? {
        guard !selection.isEmpty else { return nil }
        return windowStore.layout(id: selection)
    }

    private var labelText: String {
        if let layout = selectedLayout {
            return layout.name
        }
        return selection.isEmpty ? placeholder : "Missing layout"
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                if let layout = selectedLayout {
                    LayoutPreview(layout: layout)
                        .frame(width: 24, height: 15)
                } else {
                    Image(systemName: "rectangle.dashed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 15)
                }
                Text(labelText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            popoverContent
        }
    }

    private var popoverContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    sectionGrid(title: "Built-in", layouts: BuiltInLayouts.all)
                    if !windowStore.settings.customLayouts.isEmpty {
                        sectionGrid(title: "Custom", layouts: windowStore.settings.customLayouts)
                    }
                }
                .padding(12)
            }

            Divider()

            HStack {
                Button {
                    if let layout = WorkspaceSnapshot.captureLayoutFromWindow(
                        appName: appNameHint,
                        windowStore: windowStore
                    ) {
                        selection = layout.id
                        isPresented = false
                    }
                } label: {
                    Label("Capture Current Window's Frame", systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(10)
        }
        .frame(width: 340, height: 320)
    }

    private func sectionGrid(title: String, layouts: [Layout]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(layouts) { layout in
                    let isSelected = selection == layout.id
                    Button {
                        selection = layout.id
                        isPresented = false
                    } label: {
                        VStack(spacing: 4) {
                            LayoutPreview(layout: layout)
                                .frame(height: 38)
                            Text(layout.name)
                                .font(.caption2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .foregroundStyle(.primary)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
