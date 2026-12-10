import AppKit

/// Watches for the user dragging a window in any app and shows the layout panel while they do.
///
/// A window drag is recognised by what happens, not where the click landed: the mouse went down on a
/// window, and since then that window has moved without changing size. Dropping on a layout places
/// the window there.
@MainActor
final class SnapController {
    private let store: WindowStore
    private let panel = SnapPanelController()
    private var monitor: Any?

    private var window: AXUIElement?
    private var windowPID: pid_t?
    private var startFrame = CGRect.zero
    private var startMouse = CGPoint.zero
    private var dragging = false
    private var lastCheck = Date.distantPast

    var onError: ((String) -> Void)?

    init(store: WindowStore) { self.store = store }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged]) { [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.handle(type) }
        }
    }

    private var axMouse: CGPoint {
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: WindowEngine.primaryHeight - m.y)
    }

    private func handle(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown: mouseDown()
        case .leftMouseDragged, .flagsChanged: mouseDragged()
        case .leftMouseUp: mouseUp()
        default: break
        }
    }

    private func mouseDown() {
        reset()
        guard store.settings.dragEnabled, WindowEngine.isTrusted else { return }
        let point = axMouse
        guard let hit = WindowEngine.window(atAXPoint: point),
              let pid = WindowEngine.pid(of: hit), pid != getpid(),
              let frame = WindowEngine.frame(of: hit),
              WindowEngine.subrole(hit) == kAXStandardWindowSubrole else { return }
        window = hit
        windowPID = pid
        startFrame = frame
        startMouse = point
    }

    private func mouseDragged() {
        guard let window else { return }
        let settings = store.settings
        let mouse = NSEvent.mouseLocation

        if !dragging {
            // Only look at the window every so often; each look is a round trip to the other app.
            guard Date().timeIntervalSince(lastCheck) > 0.05 else { return }
            lastCheck = Date()
            let point = axMouse
            guard hypot(point.x - startMouse.x, point.y - startMouse.y) > 8,
                  let frame = WindowEngine.frame(of: window) else { return }
            let moved = hypot(frame.minX - startFrame.minX, frame.minY - startFrame.minY) > 6
            let resized = abs(frame.width - startFrame.width) > 3 || abs(frame.height - startFrame.height) > 3
            if resized { self.window = nil; return }
            guard moved else { return }
            dragging = true
        }

        guard settings.activation.isActive(NSEvent.modifierFlags) else {
            panel.hide()
            return
        }

        guard let screen = WindowEngine.screen(atMouse: mouse) else {
            panel.hide()
            return
        }
        if !panel.isShown || panel.screen != screen {
            panel.hide()
            panel.show(on: screen, mouse: mouse, store: store)
        }
        panel.updateHover(mouse: mouse)
    }

    private func mouseUp() {
        let originFrame = startFrame
        defer { reset() }
        guard dragging, panel.isShown else { return }
        let chosen = panel.hovered
        panel.hide()
        guard let chosen, let window, let pid = windowPID else { return }

        // The drag's own final move is still in flight; place the window after it lands.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            MainActor.assumeIsolated { self?.perform(chosen.action, window: window, pid: pid, previousFrame: originFrame) }
        }
    }

    private func perform(_ action: PanelAction, window: AXUIElement, pid: pid_t, previousFrame: CGRect) {
        switch action {
        case .layout(let id):
            guard let layout = store.layout(id: id) else { return }
            if let error = WindowEngine.apply(layout, to: window, gutter: store.settings.gutter, previousFrame: previousFrame) { onError?(error) }
        case .capture(let destination):
            Task {
                if let error = await WindowCapture.capture(window: window, pid: pid, to: destination) { onError?(error) }
            }
        }
    }

    private func reset() {
        panel.hide()
        window = nil
        windowPID = nil
        dragging = false
    }
}
