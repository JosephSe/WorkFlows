import Foundation
import Network
import AppKit
import CoreImage

/// Remote Control: a small web page served on the local network. Open it on a phone or tablet to
/// apply layouts to the Mac's active window and to run workflows. Every request needs the secret
/// token, which is part of the address shown in the Window Manager.
@MainActor
final class RemoteServer {
    private var listener: NWListener?
    private var running: (port: Int, token: String)?
    private let manager: WindowManager

    init(manager: WindowManager) { self.manager = manager }

    func configure(enabled: Bool, port: Int, token: String) {
        if !enabled {
            listener?.cancel()
            listener = nil
            running = nil
            return
        }
        if let running, running.port == port, running.token == token { return }
        listener?.cancel()
        listener = nil

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else { return }
        do {
            let listener = try NWListener(using: .tcp, on: nwPort)
            listener.stateUpdateHandler = { [weak self] state in
                guard case .failed(let error) = state else { return }
                Task { @MainActor in
                    guard let self, self.listener === listener else { return }
                    listener.cancel()
                    self.listener = nil
                    self.running = nil
                    self.manager.report("Remote Control couldn't start on port \(port): \(error.localizedDescription)")
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection, token: token) }
            }
            listener.start(queue: .main)
            self.listener = listener
            running = (port, token)
        } catch {
            manager.report("Remote Control couldn't start on port \(port): \(error.localizedDescription)")
        }
    }

    static func address(port: Int, token: String) -> String {
        var host = ProcessInfo.processInfo.hostName
        if !host.contains(".") { host += ".local" }
        return "http://\(host):\(port)/?t=\(token)"
    }

    static func qrCode(for text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    // MARK: Connections

    private static let headerEnd = Data("\r\n\r\n".utf8)
    private static let maxRequestBytes = 65_536

    private func accept(_ connection: NWConnection, token: String) {
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            connection.cancel()
        }
        connection.start(queue: .main)
        receiveRequest(on: connection, token: token, buffer: Data(), timeout: timeout)
    }

    private func receiveRequest(on connection: NWConnection, token: String, buffer: Data, timeout: Task<Void, Never>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, error == nil else {
                    timeout.cancel()
                    connection.cancel()
                    return
                }
                var nextBuffer = buffer
                if let data { nextBuffer.append(data) }

                if nextBuffer.count > Self.maxRequestBytes {
                    timeout.cancel()
                    let response = self.http(400, "text/plain", "Bad request")
                    connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                    completion: .contentProcessed { _ in connection.cancel() })
                    return
                }

                let hasHeaders = nextBuffer.range(of: Self.headerEnd) != nil
                if hasHeaders || (isComplete && !nextBuffer.isEmpty) {
                    timeout.cancel()
                    guard let request = String(data: nextBuffer, encoding: .utf8) else {
                        connection.cancel()
                        return
                    }
                    let response = await self.respond(to: request, token: token)
                    connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                    completion: .contentProcessed { _ in connection.cancel() })
                } else if isComplete {
                    timeout.cancel()
                    connection.cancel()
                } else {
                    self.receiveRequest(on: connection, token: token, buffer: nextBuffer, timeout: timeout)
                }
            }
        }
    }

    enum RemoteRoute: Equatable, Sendable {
        case badRequest
        case forbidden
        case notFound
        case page
        case state
        case action(String)
    }

    nonisolated static func parseRequest(_ request: String, token: String) -> RemoteRoute {
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: String(parts[1])) else {
            return .badRequest
        }
        let method = String(parts[0])
        let path = components.path
        let given = components.queryItems?.first { $0.name == "t" }?.value ?? ""
        guard given == token else { return .forbidden }

        if method == "GET", path == "/" { return .page }
        if method == "GET", path == "/api/state" { return .state }
        if method == "POST", path.hasPrefix("/api/do/") {
            let action = String(path.dropFirst("/api/do/".count)).removingPercentEncoding ?? ""
            return .action(action)
        }
        return .notFound
    }

    private func respond(to request: String, token: String) async -> Data {
        switch Self.parseRequest(request, token: token) {
        case .badRequest:
            return http(400, "text/plain", "Bad request")
        case .forbidden:
            return http(403, "text/plain", "Forbidden")
        case .notFound:
            return http(404, "text/plain", "Not found")
        case .page:
            return http(200, "text/html; charset=utf-8", page(token: token))
        case .state:
            return http(200, "application/json", stateJSON())
        case .action(let action):
            let result = await manager.performRemote(action)
            return http(result == nil ? 200 : 422, "application/json", json(["ok": result == nil, "message": result ?? "Done"]))
        }
    }

    private func stateJSON() -> String {
        let store = manager.store
        let layouts = store.allLayouts.map { ["id": $0.id, "name": $0.name] }
        let workflows = AppDelegate.store.workflows.map { ["id": $0.id.uuidString, "name": $0.name] }
        let positions = QuickPosition.allCases.map { ["id": $0.rawValue, "name": $0.title] }
        return json(["layouts": layouts, "workflows": workflows, "positions": positions])
    }

    private func json(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    private func http(_ status: Int, _ type: String, _ body: String) -> Data {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 422: "Unprocessable Entity"][status] ?? "OK"
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + bytes
    }

    static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let array = String(data: data, encoding: .utf8),
              array.count >= 2 else {
            return "\"\""
        }
        return String(array.dropFirst().dropLast()).replacingOccurrences(of: "<", with: "\\u003c")
    }

    private func page(token: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <title>WorkFlows Remote</title>
        <style>
        :root { color-scheme: light dark; --bg:#f2f2f7; --card:#fff; --ink:#111; --accent:#0a84ff; }
        @media (prefers-color-scheme: dark) { :root { --bg:#000; --card:#1c1c1e; --ink:#f5f5f7; } }
        body { margin:0; font:16px -apple-system,system-ui,sans-serif; background:var(--bg); color:var(--ink); padding:16px; }
        h2 { font-size:13px; text-transform:uppercase; letter-spacing:.06em; opacity:.6; margin:22px 4px 8px; }
        .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(130px,1fr)); gap:10px; }
        button { font:inherit; color:var(--ink); background:var(--card); border:0; border-radius:12px; padding:14px 8px; }
        button:active { background:var(--accent); color:#fff; }
        #toast { position:fixed; left:16px; right:16px; bottom:16px; padding:12px; border-radius:12px; background:#000c; color:#fff;
                 text-align:center; opacity:0; transition:opacity .2s; pointer-events:none; }
        </style></head><body>
        <h2>Layouts for the active window</h2><div class="grid" id="layouts"></div>
        <h2>Move without resizing</h2><div class="grid" id="positions"></div>
        <h2>Window</h2><div class="grid" id="extras"></div>
        <h2>Workflows</h2><div class="grid" id="workflows"></div>
        <div id="toast"></div>
        <script>
        const T = encodeURIComponent(\(Self.jsStringLiteral(token)));
        const toast = document.getElementById('toast');
        function say(text) { toast.textContent = text; toast.style.opacity = 1; setTimeout(() => toast.style.opacity = 0, 1800); }
        async function act(id) {
          try {
            const r = await fetch('/api/do/' + encodeURIComponent(id) + '?t=' + T, { method: 'POST' });
            say((await r.json()).message);
          } catch (e) { say('Mac not reachable'); }
        }
        function fill(el, items, idFor) {
          for (const item of items) {
            const b = document.createElement('button');
            b.textContent = item.name; b.onclick = () => act(idFor(item)); el.appendChild(b);
          }
        }
        fetch('/api/state?t=' + T).then(r => r.json()).then(s => {
          fill(layouts, s.layouts, i => 'layout:' + i.id);
          fill(positions, s.positions, i => 'pos:' + i.id);
          fill(extras, [{name:'Capture to Desktop', id:'capture:desktop'},
                        {name:'Capture to Clipboard', id:'capture:clipboard'}, {name:'Apply Auto Layout', id:'autolayout'}], i => i.id);
          fill(workflows, s.workflows, i => 'workflow:' + i.id);
        });
        </script></body></html>
        """
    }
}
