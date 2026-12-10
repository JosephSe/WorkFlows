import AppKit
import ApplicationServices

/// Bounded LIFO stack for reverting recent window moves.
struct UndoStack<Entry> {
    private var entries: [Entry] = []
    let limit: Int

    init(limit: Int = 20) {
        self.limit = max(limit, 1)
    }

    var isEmpty: Bool { entries.isEmpty }
    var count: Int { entries.count }

    mutating func push(_ entry: Entry) {
        entries.append(entry)
        if entries.count > limit {
            entries.removeFirst(entries.count - limit)
        }
    }

    mutating func pop() -> Entry? {
        entries.popLast()
    }

    mutating func clear() {
        entries.removeAll()
    }
}

/// Moves and resizes other apps' windows through the Accessibility API.
///
/// Accessibility coordinates have their origin at the top-left of the primary display and grow
/// downward; AppKit's (NSScreen, NSEvent) start at the bottom-left. `axRect` converts between them.
@MainActor
enum WindowEngine {
    // MARK: Permission and target tracking

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    nonisolated static let notTrustedMessage = "Accessibility access is needed: System Settings → Privacy & Security → Accessibility → WorkFlows"

    /// The app whose window shortcuts, the menu and the remote act on: the last app that was frontmost
    /// other than WorkFlows itself (the menu bar and the editor would otherwise always win).
    private(set) static var lastTargetPID: pid_t?
    private static var tracking = false

    private struct UndoEntry {
        let window: AXUIElement
        let pid: pid_t?
        let frame: CGRect
    }

    private static var undoStack = UndoStack<UndoEntry>()

    static func startTracking() {
        guard !tracking else { return }
        tracking = true
        remember(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { remember(app) }
        }
    }

    private static func remember(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != getpid(), app.activationPolicy == .regular else { return }
        lastTargetPID = app.processIdentifier
    }

    // MARK: Accessibility helpers

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func isElement(_ value: CFTypeRef) -> Bool {
        CFGetTypeID(value) == AXUIElementGetTypeID()
    }

    private static func flag(_ element: AXUIElement, _ name: String) -> Bool {
        (attribute(element, name) as? Bool) ?? false
    }

    /// The app's focused window, falling back to its main window, then its first visible one.
    static func window(forPID pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let value = attribute(app, name), isElement(value) { return (value as! AXUIElement) }
        }
        return windows(forPID: pid).first
    }

    /// Every standard, non-minimised window of the app.
    static func windows(forPID pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let list = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
        return list.filter { !flag($0, kAXMinimizedAttribute) && subrole($0) == kAXStandardWindowSubrole }
    }

    static func subrole(_ window: AXUIElement) -> String? {
        attribute(window, kAXSubroleAttribute) as? String
    }

    /// The window under the mouse position (accessibility coordinates), if any.
    static func window(atAXPoint point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.25)
        if (attribute(hit, kAXRoleAttribute) as? String) == kAXWindowRole { return hit }
        if let value = attribute(hit, kAXWindowAttribute), isElement(value) { return (value as! AXUIElement) }
        return nil
    }

    static func pid(of window: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(window, &pid) == .success ? pid : nil
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let p = attribute(window, kAXPositionAttribute), let s = attribute(window, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    private static func setPosition(_ window: AXUIElement, _ point: CGPoint) {
        var p = point
        if let value = AXValueCreate(.cgPoint, &p) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
    }

    private static func setSize(_ window: AXUIElement, _ size: CGSize) {
        var s = size
        if let value = AXValueCreate(.cgSize, &s) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
        }
    }

    /// Size, position, size: a window moving between displays can clamp its size to the old display
    /// on the first pass.
    private static func setFrame(_ window: AXUIElement, _ rect: CGRect) {
        AXUIElementSetMessagingTimeout(window, 1.0)
        setSize(window, rect.size)
        setPosition(window, rect.origin)
        setSize(window, rect.size)
    }

    // MARK: Screens

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Converts a rectangle from AppKit coordinates (bottom-left origin) to accessibility coordinates.
    static func axRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Converts a rectangle from accessibility coordinates (top-left origin) to AppKit coordinates.
    static func appKitRect(_ rect: CGRect, primaryHeight: CGFloat? = nil) -> CGRect {
        let h = primaryHeight ?? Self.primaryHeight
        return CGRect(x: rect.minX, y: h - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The screen's usable area (below the menu bar, clear of the Dock) in accessibility coordinates.
    static func visibleArea(of screen: NSScreen) -> CGRect { axRect(screen.visibleFrame) }

    static func screen(containing axFrame: CGRect) -> NSScreen? {
        let center = CGPoint(x: axFrame.midX, y: primaryHeight - axFrame.midY)
        if let hit = NSScreen.screens.first(where: { $0.frame.contains(center) }) { return hit }
        let nearest = NSScreen.screens.min { distance(center, $0.frame) < distance(center, $1.frame) }
        return nearest ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func screen(atMouse point: NSPoint = NSEvent.mouseLocation) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        hypot(p.x - r.midX, p.y - r.midY)
    }

    /// 1-based display number as shown in the editor; 0 means "the display the window is on".
    static func screen(display: Int, fallback: NSScreen?) -> NSScreen? {
        guard display > 0, display <= NSScreen.screens.count else { return fallback }
        return NSScreen.screens[display - 1]
    }

    // MARK: Placing windows

    /// Shrinks `rect` by `gutter` on edges that touch the edge of `area`, and by half of it on edges
    /// shared with a neighbouring window, so adjacent windows end up `gutter` apart.
    static func inset(_ rect: CGRect, in area: CGRect, gutter: Double) -> CGRect {
        guard gutter > 0 else { return rect }
        let g = CGFloat(gutter)
        func amount(_ gap: CGFloat) -> CGFloat { abs(gap) < 1 ? g : g / 2 }
        let left = amount(rect.minX - area.minX)
        let top = amount(rect.minY - area.minY)
        let right = amount(area.maxX - rect.maxX)
        let bottom = amount(area.maxY - rect.maxY)
        return CGRect(x: rect.minX + left, y: rect.minY + top,
                      width: max(rect.width - left - right, 50), height: max(rect.height - top - bottom, 50))
    }

    /// Places `window` with `layout`. Returns an error message, or nil on success.
    @discardableResult
    static func apply(_ layout: Layout, to window: AXUIElement, gutter: Double, display: Int = 0,
                      recordUndo: Bool = true, previousFrame: CGRect? = nil) -> String? {
        guard isTrusted else { return notTrustedMessage }
        if let problem = problem(with: window) { return problem }
        guard let current = frame(of: window) else { return "couldn't read the window's position" }

        guard let screen = screen(display: display, fallback: screen(containing: current)) else {
            return "no display available"
        }
        let area = visibleArea(of: screen)
        let target = inset(layout.resolve(in: area), in: area, gutter: gutter)
        if recordUndo {
            undoStack.push(UndoEntry(window: window, pid: pid(of: window), frame: previousFrame ?? current))
        }
        setFrame(window, target)
        return nil
    }

    /// Moves `window` to an edge, corner or the centre of its display without changing its size.
    @discardableResult
    static func move(_ position: QuickPosition, window: AXUIElement, gutter: Double,
                     recordUndo: Bool = true) -> String? {
        guard isTrusted else { return notTrustedMessage }
        if let problem = problem(with: window) { return problem }
        guard let current = frame(of: window) else { return "couldn't read the window's position" }

        guard let screen = screen(containing: current) else { return "no display available" }
        let area = visibleArea(of: screen)
        let g = CGFloat(gutter)
        let left = area.minX + g
        let right = area.maxX - current.width - g
        let top = area.minY + g
        let bottom = area.maxY - current.height - g
        let centerX = area.midX - current.width / 2
        let centerY = area.midY - current.height / 2

        var origin = current.origin
        switch position {
        case .left: origin.x = left
        case .right: origin.x = right
        case .top: origin.y = top
        case .bottom: origin.y = bottom
        case .topLeft: origin = CGPoint(x: left, y: top)
        case .topRight: origin = CGPoint(x: right, y: top)
        case .bottomLeft: origin = CGPoint(x: left, y: bottom)
        case .bottomRight: origin = CGPoint(x: right, y: bottom)
        case .center: origin = CGPoint(x: centerX, y: centerY)
        }
        origin.x = max(origin.x, area.minX)
        origin.y = max(origin.y, area.minY)
        if recordUndo {
            undoStack.push(UndoEntry(window: window, pid: pid(of: window), frame: current))
        }
        setPosition(window, origin)
        return nil
    }

    /// Reverts the most recent recorded window move or layout.
    static func undoLastMove() -> String? {
        guard isTrusted else { return notTrustedMessage }
        while let entry = undoStack.pop() {
            guard frame(of: entry.window) != nil, problem(with: entry.window) == nil else { continue }
            setFrame(entry.window, entry.frame)
            if let pid = entry.pid { raise(entry.window, pid: pid) }
            return nil
        }
        return "nothing to undo"
    }

    private static func problem(with window: AXUIElement) -> String? {
        if flag(window, "AXFullScreen") { return "the window is full screen" }
        if flag(window, kAXMinimizedAttribute) { return "the window is minimised" }
        return nil
    }

    // MARK: Targets

    /// The window that menu, shortcut and remote actions apply to.
    static func targetWindow() -> (pid: pid_t, window: AXUIElement)? {
        guard let pid = lastTargetPID, NSRunningApplication(processIdentifier: pid) != nil,
              let window = window(forPID: pid) else { return nil }
        return (pid, window)
    }

    static func runningApp(named name: String) -> NSRunningApplication? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy != .prohibited
                && ($0.localizedName?.caseInsensitiveCompare(wanted) == .orderedSame
                    || $0.bundleIdentifier?.caseInsensitiveCompare(wanted) == .orderedSame)
        }
    }

    /// Waits for the named app to be running with a window, e.g. right after an Open App step.
    static func waitForWindow(appNamed name: String, timeout: TimeInterval) async -> (app: NSRunningApplication, window: AXUIElement)? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let app = runningApp(named: name), let window = window(forPID: app.processIdentifier) {
                return (app, window)
            }
            try? await Task.sleep(for: .milliseconds(500))
        } while Date() < deadline && !Task.isCancelled
        return nil
    }

    /// Waits for a specific process ID to expose a window.
    static func waitForWindow(pid: pid_t, timeout: TimeInterval) async -> AXUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let window = window(forPID: pid) { return window }
            if NSRunningApplication(processIdentifier: pid)?.isTerminated ?? true { return nil }
            try? await Task.sleep(for: .milliseconds(500))
        } while Date() < deadline && !Task.isCancelled
        return nil
    }

    static func raise(_ window: AXUIElement, pid: pid_t) {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }
}
