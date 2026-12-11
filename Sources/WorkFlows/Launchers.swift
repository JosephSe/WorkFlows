import Foundation

/// Spotlight can't run menu bar items, but it launches apps. For every workflow we keep a tiny
/// launcher app (named after the workflow) in ~/Applications/WorkFlows; opening it asks the main
/// app to run that workflow through the `workflows://run/<id>` URL.
enum Launchers {
    static let urlScheme = "workflows"
    static let appBundleID = "local.workflows.app"

    private static let bundlePrefix = "local.workflows.launcher."

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/WorkFlows", isDirectory: true)
    }

    /// Resolves `workflows://run/<id or name>` to a workflow.
    static func workflow(for url: URL, in workflows: [Workflow]) -> Workflow? {
        guard url.scheme == urlScheme, url.host == "run" else { return nil }
        let target = url.lastPathComponent
        return workflows.first { $0.id.uuidString == target }
            ?? workflows.first { $0.name.caseInsensitiveCompare(target) == .orderedSame }
    }

    /// Creates or renames a launcher per workflow and removes the ones whose workflow is gone.
    /// Only touches bundles carrying our identifier prefix.
    static func sync(
        _ workflows: [Workflow],
        directory: URL = Launchers.directory,
        iconURL: URL? = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
    ) {
        let fm = FileManager.default
        let dir = directory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var wanted: [String: Workflow] = [:]   // app file name -> workflow
        for workflow in workflows {
            var base = workflow.name
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if base.isEmpty { base = "Workflow" }
            if wanted["\(base).app"] != nil { base += " (\(workflow.id.uuidString.prefix(4)))" }
            wanted["\(base).app"] = workflow
        }

        var changed = false
        let existing = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for url in existing where url.pathExtension == "app" && isLauncher(url) {
            let matchesID = wanted[url.lastPathComponent].map { installedID(at: url) == $0.id.uuidString } ?? false
            let keep = matchesID && !needsIconUpdate(at: url, expectedIcon: iconURL)
            if !keep {
                try? fm.removeItem(at: url)
                changed = true
            }
        }
        for (fileName, workflow) in wanted {
            let url = dir.appendingPathComponent(fileName)
            if fm.fileExists(atPath: url.path) { continue }
            if write(workflow, named: String(fileName.dropLast(4)), to: url, iconURL: iconURL) { changed = true }
        }

        if changed {
            // Nudge Spotlight so new launchers show up without waiting for the next index pass.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/mdimport")
            process.arguments = [dir.path]
            try? process.run()
        }
    }

    private static func isLauncher(_ app: URL) -> Bool {
        installedID(at: app) != nil
    }

    private static func installedID(at app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plist),
              let id = dict["CFBundleIdentifier"] as? String,
              id.hasPrefix(bundlePrefix) else { return nil }
        return String(id.dropFirst(bundlePrefix.count))
    }

    private static func needsIconUpdate(at app: URL, expectedIcon: URL?) -> Bool {
        guard let expectedIcon, FileManager.default.fileExists(atPath: expectedIcon.path) else {
            return false
        }
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOf: plistURL),
              (dict["CFBundleIconFile"] as? String) == "AppIcon" else {
            return true
        }
        let iconDest = app.appendingPathComponent("Contents/Resources/AppIcon.icns")
        guard FileManager.default.fileExists(atPath: iconDest.path) else {
            return true
        }
        return !FileManager.default.contentsEqual(atPath: iconDest.path, andPath: expectedIcon.path)
    }

    private static func write(_ workflow: Workflow, named name: String, to app: URL, iconURL: URL?) -> Bool {
        let fm = FileManager.default
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        let id = workflow.id.uuidString
        let hasIcon = iconURL.map { fm.fileExists(atPath: $0.path) } ?? false
        let iconEntry = hasIcon ? "\n    <key>CFBundleIconFile</key><string>AppIcon</string>" : ""
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleName</key><string>\(xmlEscape(name))</string>
            <key>CFBundleDisplayName</key><string>\(xmlEscape(name))</string>
            <key>CFBundleIdentifier</key><string>\(bundlePrefix)\(id)</string>
            <key>CFBundleExecutable</key><string>launch</string>\(iconEntry)
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleVersion</key><string>1</string>
            <key>LSUIElement</key><true/>
        </dict>
        </plist>
        """
        let script = """
        #!/bin/sh
        exec /usr/bin/open -b \(appBundleID) "\(urlScheme)://run/\(id)"
        """

        do {
            try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
            if hasIcon, let iconURL {
                let resources = contents.appendingPathComponent("Resources", isDirectory: true)
                try fm.createDirectory(at: resources, withIntermediateDirectories: true)
                let destIcon = resources.appendingPathComponent("AppIcon.icns")
                if fm.fileExists(atPath: destIcon.path) { try? fm.removeItem(at: destIcon) }
                try fm.copyItem(at: iconURL, to: destIcon)
            }
            try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
            let exe = macOS.appendingPathComponent("launch")
            try script.write(to: exe, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        } catch {
            try? fm.removeItem(at: app)
            return false
        }

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = FileHandle.nullDevice
        try? sign.run()
        sign.waitUntilExit()

        let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        if fm.isExecutableFile(atPath: lsregisterPath) {
            let lsregister = Process()
            lsregister.executableURL = URL(fileURLWithPath: lsregisterPath)
            lsregister.arguments = ["-f", app.path]
            lsregister.standardOutput = FileHandle.nullDevice
            lsregister.standardError = FileHandle.nullDevice
            try? lsregister.run()
            lsregister.waitUntilExit()
        }
        return true
    }

    private static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
