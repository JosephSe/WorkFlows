import AppKit
import SwiftUI

/// Screen geometry metadata used to draw a proportional physical monitor map.
struct DisplayRect: Identifiable, Equatable {
    let index: Int
    let name: String
    let frame: CGRect
    let isPrimary: Bool

    var id: Int { index }

    var resolutionLabel: String {
        "\(Int(frame.width))×\(Int(frame.height))"
    }

    static func fromScreens(_ screens: [NSScreen]) -> [DisplayRect] {
        screens.enumerated().map { offset, screen in
            DisplayRect(
                index: offset + 1,
                name: screen.localizedName,
                frame: screen.frame,
                isPrimary: offset == 0
            )
        }
    }

    /// Maps AppKit bottom-left screen frames into a SwiftUI top-left canvas, preserving aspect ratio and physical arrangement.
    static func normalizedRects(
        for displays: [DisplayRect],
        in canvasSize: CGSize,
        padding: CGFloat = 12
    ) -> [(display: DisplayRect, rect: CGRect)] {
        guard !displays.isEmpty, canvasSize.width > 0, canvasSize.height > 0 else { return [] }

        var union = displays[0].frame
        for display in displays.dropFirst() {
            union = union.union(display.frame)
        }
        guard union.width > 0, union.height > 0 else { return [] }

        let usableWidth = max(canvasSize.width - padding * 2, 1)
        let usableHeight = max(canvasSize.height - padding * 2, 1)
        let scale = min(usableWidth / union.width, usableHeight / union.height)

        let scaledWidth = union.width * scale
        let scaledHeight = union.height * scale
        let originX = (canvasSize.width - scaledWidth) / 2
        let originY = (canvasSize.height - scaledHeight) / 2

        return displays.map { display in
            let w = max(display.frame.width * scale, 16)
            let h = max(display.frame.height * scale, 12)
            let x = originX + (display.frame.minX - union.minX) * scale
            let y = originY + (union.maxY - display.frame.maxY) * scale
            return (display, CGRect(x: x, y: y, width: w, height: h))
        }
    }
}

/// Popover-backed display selector showing physical monitors positioned proportionally.
struct VisualDisplayPicker: View {
    @Binding var selectedDisplay: Int
    let screens: [NSScreen]
    @State private var showPopover = false

    private var displays: [DisplayRect] {
        DisplayRect.fromScreens(screens)
    }

    private var buttonLabel: String {
        if selectedDisplay == 0 {
            return "Window's own display"
        }
        if let match = displays.first(where: { $0.index == selectedDisplay }) {
            return "Display \(match.index): \(match.name)"
        }
        return "Display \(selectedDisplay) (disconnected)"
    }

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: selectedDisplay == 0 ? "macwindow" : "display")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(buttonLabel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Target Display")
                        .font(.headline)
                    Spacer()
                    Button {
                        selectedDisplay = 0
                        showPopover = false
                    } label: {
                        HStack(spacing: 4) {
                            if selectedDisplay == 0 {
                                Image(systemName: "checkmark")
                                    .font(.caption2.bold())
                            }
                            Text("Window's own display")
                                .font(.caption)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            selectedDisplay == 0 ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }

                DisplayMapCanvas(
                    displays: displays,
                    selectedDisplay: selectedDisplay,
                    ruleCounts: [:],
                    appHints: [:],
                    onSelect: { index in
                        selectedDisplay = index
                        showPopover = false
                    }
                )
                .frame(width: 280, height: 150)
            }
            .padding(12)
        }
    }
}

/// Interactive multi-monitor banner shown in Auto Layout to visualize and filter rules per display.
struct DisplayMapBanner: View {
    let screens: [NSScreen]
    let rules: [AutoRule]
    @Binding var filterDisplay: Int?

    private var displays: [DisplayRect] {
        DisplayRect.fromScreens(screens)
    }

    private var ruleCounts: [Int: Int] {
        Dictionary(grouping: rules.filter(\.isEnabled), by: \.display).mapValues(\.count)
    }

    private var appHints: [Int: [String]] {
        Dictionary(grouping: rules.filter(\.isEnabled), by: \.display).mapValues { group in
            group.map(\.appName).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Connected Displays", systemImage: "display.2")
                    .font(.subheadline.weight(.medium))

                let ownDisplayCount = ruleCounts[0, default: 0]
                if ownDisplayCount > 0 {
                    Button {
                        filterDisplay = filterDisplay == 0 ? nil : 0
                    } label: {
                        Text("Own display (\(ownDisplayCount))")
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                filterDisplay == 0 ? Color.accentColor : Color.secondary.opacity(0.14),
                                in: Capsule()
                            )
                            .foregroundStyle(filterDisplay == 0 ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if filterDisplay != nil {
                    Button("Show All") {
                        filterDisplay = nil
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                } else {
                    Text("Click a display to filter rules")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            DisplayMapCanvas(
                displays: displays,
                selectedDisplay: filterDisplay,
                ruleCounts: ruleCounts,
                appHints: appHints,
                onSelect: { index in
                    filterDisplay = filterDisplay == index ? nil : index
                }
            )
            .frame(height: 120)
        }
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DisplayMapCanvas: View {
    let displays: [DisplayRect]
    let selectedDisplay: Int?
    let ruleCounts: [Int: Int]
    let appHints: [Int: [String]]
    let onSelect: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let items = DisplayRect.normalizedRects(for: displays, in: geo.size)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(0.04))

                if items.isEmpty {
                    Text("No displays detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(items, id: \.display.id) { item in
                        let display = item.display
                        let rect = item.rect.insetBy(dx: 3, dy: 3)
                        let isSelected = selectedDisplay == display.index
                        let count = ruleCounts[display.index, default: 0]
                        let apps = appHints[display.index] ?? []

                        Button {
                            onSelect(display.index)
                        } label: {
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14))
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        isSelected ? Color.accentColor : Color.primary.opacity(0.28),
                                        lineWidth: isSelected ? 2 : 1
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text("\(display.index)")
                                            .font(.caption2.bold())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(isSelected ? Color.accentColor : Color.primary.opacity(0.18), in: Capsule())
                                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                                        if display.isPrimary {
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 8))
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        if count > 0 {
                                            Text("\(count) rule\(count == 1 ? "" : "s")")
                                                .font(.system(size: 9, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                        }
                                    }

                                    Text(display.name)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)

                                    Text(display.resolutionLabel)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)

                                    if !apps.isEmpty {
                                        Text(apps.prefix(2).joined(separator: ", "))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(6)
                            }
                            .frame(width: max(rect.width, 28), height: max(rect.height, 24))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: rect.minX, y: rect.minY)
                    }
                }
            }
        }
    }
}
