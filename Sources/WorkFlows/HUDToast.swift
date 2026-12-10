import AppKit
import SwiftUI

/// Sleek non-activating floating pill HUD shown at the top-center of the screen for workflow progress and snapshot feedback.
@MainActor
final class HUDToast {
    static let shared = HUDToast()

    enum Style: Equatable {
        case info
        case success
        case error
        case loading
    }

    @MainActor
    private final class Model: ObservableObject {
        @Published var title = ""
        @Published var subtitle: String?
        @Published var style: Style = .info
    }

    private let model = Model()
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ title: String, subtitle: String? = nil, style: Style = .info, duration: TimeInterval? = 2.2) {
        guard NSApp != nil else { return }
        dismissTask?.cancel()
        dismissTask = nil

        model.title = title
        model.subtitle = subtitle
        model.style = style

        let panel = ensurePanel()
        if let hosting = panel.contentView as? NSHostingView<HUDToastView> {
            hosting.layoutSubtreeIfNeeded()
        }
        position(panel)

        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }

        if let duration {
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                self?.dismiss()
            }
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak panel] in
            Task { @MainActor in
                panel?.orderOut(nil)
            }
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.ignoresMouseEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.contentView = NSHostingView(rootView: HUDToastView(model: model))
        self.panel = p
        return p
    }

    private func position(_ panel: NSPanel) {
        let size = panel.contentView?.fittingSize ?? NSSize(width: 280, height: 48)
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = NSPoint(
            x: round(visible.midX - size.width / 2),
            y: round(visible.maxY - size.height - 24)
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private struct HUDToastView: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: 10) {
                icon
                    .frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let subtitle = model.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
            .fixedSize()
            .padding(4)
        }

        @ViewBuilder
        private var icon: some View {
            switch model.style {
            case .loading:
                ProgressView()
                    .controlSize(.small)
            case .success:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .error:
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(.red)
            case .info:
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(Color.accentColor)
            }
        }
    }
}
