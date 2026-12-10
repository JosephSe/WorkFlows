import Foundation

struct ShellResult {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

private final class ProcessController: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var terminated = false

    func attach(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        self.process = process
        return true
    }

    func terminate() {
        let target: Process?
        lock.lock()
        cancelled = true
        if let process, process.isRunning, !terminated {
            terminated = true
            target = process
        } else {
            target = nil
        }
        lock.unlock()

        guard let target else { return }
        target.terminate()
        let pid = target.processIdentifier
        if pid > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if target.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    func detach() {
        lock.lock()
        process = nil
        lock.unlock()
    }
}

enum Shell {
    /// A GUI app inherits a bare PATH, so look in the usual Homebrew locations ourselves.
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    static func locate(_ tool: String) -> String? {
        searchPaths
            .map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs `executable` off the main thread. stdout+stderr go to a temp file rather than a pipe,
    /// so a backgrounded child holding the descriptor open can't hang us. Killed after `timeout`.
    static func run(_ executable: String, _ args: [String] = [], timeout: TimeInterval = 30) async -> ShellResult {
        if Task.isCancelled {
            return ShellResult(status: -1, output: "cancelled")
        }
        let controller = ProcessController()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    FileManager.default.createFile(atPath: outURL.path, contents: nil)
                    defer { try? FileManager.default.removeItem(at: outURL) }

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = args
                    if let handle = try? FileHandle(forWritingTo: outURL) {
                        process.standardOutput = handle
                        process.standardError = handle
                    }

                    guard controller.attach(process) else {
                        continuation.resume(returning: ShellResult(status: -1, output: "cancelled"))
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        controller.detach()
                        continuation.resume(returning: ShellResult(status: -1, output: error.localizedDescription))
                        return
                    }

                    let killer = DispatchWorkItem { controller.terminate() }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    process.waitUntilExit()
                    killer.cancel()
                    controller.detach()

                    let data = (try? Data(contentsOf: outURL)) ?? Data()
                    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: ShellResult(status: process.terminationStatus, output: text))
                }
            }
        } onCancel: {
            controller.terminate()
        }
    }

    /// Runs a Homebrew-style tool by name; status 127 if it isn't installed.
    static func tool(_ name: String, _ args: [String], timeout: TimeInterval = 30) async -> ShellResult {
        guard let path = locate(name) else {
            return ShellResult(status: 127, output: "\(name) not found")
        }
        return await run(path, args, timeout: timeout)
    }
}
