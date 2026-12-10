import AppKit
import ScreenCaptureKit

enum CaptureDestination: String, Codable {
    case desktop, clipboard

    var title: String { self == .desktop ? "Save to Desktop" : "Copy to Clipboard" }
}

/// Window Capture: takes a picture of one window and saves it to the Desktop or the clipboard.
@MainActor
enum WindowCapture {
    static let notAllowedMessage = "Screen Recording access is needed: System Settings → Privacy & Security → Screen & System Audio Recording → WorkFlows"

    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func requestAccess() {
        _ = CGRequestScreenCaptureAccess()
    }

    /// Returns an error message, or nil on success.
    static func capture(window: AXUIElement, pid: pid_t, to destination: CaptureDestination) async -> String? {
        guard isAllowed else {
            requestAccess()
            return notAllowedMessage
        }
        guard let frame = WindowEngine.frame(of: window) else { return "couldn't read the window's position" }
        guard let windowID = windowID(pid: pid, near: frame) else { return "the window isn't visible on screen" }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let target = content.windows.first(where: { $0.windowID == windowID }) else {
                return "the window isn't available for capture"
            }
            let scale = WindowEngine.screen(containing: frame)?.backingScaleFactor ?? 1.0
            let config = SCStreamConfiguration()
            config.width = Int(target.frame.width * scale)
            config.height = Int(target.frame.height * scale)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: config)
            return deliver(image, scale: scale, from: NSRunningApplication(processIdentifier: pid)?.localizedName, to: destination)
        } catch {
            return error.localizedDescription
        }
    }

    /// The CGWindowList id of the app's window whose bounds are closest to the accessibility frame.
    private static func windowID(pid: pid_t, near frame: CGRect) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        var best: (id: CGWindowID, score: CGFloat)?
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary) else { continue }
            let score = abs(bounds.minX - frame.minX) + abs(bounds.minY - frame.minY)
                + abs(bounds.width - frame.width) + abs(bounds.height - frame.height)
            if best == nil || score < best!.score { best = (id, score) }
        }
        return best?.id
    }

    static func sanitizedFileComponent(_ raw: String?) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var cleaned = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .unicodeScalars.map { invalid.contains($0) ? "-" : String($0) }.joined()
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "Capture" : cleaned
    }

    static func captureURL(appName: String?, date: Date = Date(), directory: URL) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "Window \(sanitizedFileComponent(appName)) \(formatter.string(from: date))"
        var url = directory.appendingPathComponent("\(base).png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base) (\(suffix)).png")
            suffix += 1
        }
        return url
    }

    private static func deliver(_ image: CGImage, scale: CGFloat, from appName: String?, to destination: CaptureDestination) -> String? {
        switch destination {
        case .clipboard:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let effectiveScale = max(scale, 1.0)
            let pointSize = NSSize(width: CGFloat(image.width) / effectiveScale,
                                   height: CGFloat(image.height) / effectiveScale)
            pasteboard.writeObjects([NSImage(cgImage: image, size: pointSize)])
        case .desktop:
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                return "couldn't encode the image"
            }
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
            let url = captureURL(appName: appName, directory: desktop)
            do { try png.write(to: url, options: .withoutOverwriting) } catch { return error.localizedDescription }
        }
        NSSound(named: "Pop")?.play()
        return nil
    }
}
