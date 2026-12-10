import AppKit

/// Helpers that ask the system what's available, to populate the pickers in the editor.
enum Discovery {
    /// Regular (Dock-visible) apps that are running right now.
    static func runningApps() async -> [Choice] {
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap(\.localizedName)
        return Set(names).sorted().map { Choice(label: $0, value: $0) }
    }

    static func pairedBluetoothDevices() async -> [Choice] {
        let json = await Shell.tool("blueutil", ["--paired", "--format", "json"])
        if json.ok {
            let parsed = parseBluetoothJSON(json.output)
            if !parsed.isEmpty || json.output.trimmingCharacters(in: .whitespacesAndNewlines) == "[]" {
                return parsed
            }
        }

        // Older blueutil without --format: lines like
        //   address: aa-bb-cc, not connected, not favourite, paired, name: "Foo", recent access date: ...
        let plain = await Shell.tool("blueutil", ["--paired"])
        guard plain.ok else { return [] }
        return parseBluetoothPlain(plain.output)
    }

    static func parseBluetoothJSON(_ output: String) -> [Choice] {
        guard let data = output.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return items.compactMap { item in
            guard let address = item["address"] as? String else { return nil }
            return Choice(label: (item["name"] as? String) ?? address, value: address)
        }
    }

    static func parseBluetoothPlain(_ output: String) -> [Choice] {
        output.split(separator: "\n").compactMap { line in
            let parts = line.components(separatedBy: ", ")
            guard let addressPart = parts.first(where: { $0.hasPrefix("address: ") }) else { return nil }
            let address = String(addressPart.dropFirst("address: ".count))
            let name = parts.first(where: { $0.hasPrefix("name: ") })
                .map { String($0.dropFirst("name: ".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            return Choice(label: name ?? address, value: address)
        }
    }

    static func audioOutputs() async -> [Choice] {
        let result = await Shell.tool("SwitchAudioSource", ["-a", "-t", "output"])
        guard result.ok else { return [] }
        return parseAudioOutputs(result.output)
    }

    static func currentAudioOutput() async -> String? {
        let result = await Shell.tool("SwitchAudioSource", ["-c", "-t", "output"])
        guard result.ok else { return nil }
        return cleanAudioDeviceName(result.output)
    }

    static func parseAudioOutputs(_ output: String) -> [Choice] {
        output.split(separator: "\n").compactMap { line in
            guard let name = cleanAudioDeviceName(String(line)) else { return nil }
            return Choice(label: name, value: name)
        }
    }

    private static func cleanAudioDeviceName(_ raw: String) -> String? {
        // Output may be "Name" or "Name (output)" depending on version; strip the suffix.
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for suffix in [" (output)", " (input)", " (system)"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name.isEmpty ? nil : name
    }

    static func shortcuts() async -> [Choice] {
        let result = await Shell.run("/usr/bin/shortcuts", ["list"])
        guard result.ok else { return [] }
        return result.output.split(separator: "\n").map { Choice(label: String($0), value: String($0)) }
    }
}

enum Browser {
    static let known = ["Google Chrome", "Microsoft Edge", "Safari", "Firefox", "Arc", "Brave Browser", "Vivaldi", "Opera"]

    /// Installed browsers from the known list, plus whatever is currently selected.
    static func options(including current: String) -> [String] {
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var result = known.filter { name in
            name == "Safari" || dirs.contains { fm.fileExists(atPath: "\($0)/\(name).app") }
        }
        if !current.isEmpty && !result.contains(current) { result.append(current) }
        return result
    }
}
