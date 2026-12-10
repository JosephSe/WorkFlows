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

    private func accept(_ connection: NWConnection, token: String) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self, let data, error == nil, let request = String(data: data, encoding: .utf8) else {
                    connection.cancel()
                    return
                }
                let response = await self.respond(to: request, token: token)
                connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func respond(to request: String, token: String) async -> Data {
        let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: String(parts[1])) else {
            return http(400, "text/plain", "Bad request")
        }
        let method = String(parts[0])
        let path = components.path
        let given = components.queryItems?.first { $0.name == "t" }?.value ?? ""
        guard given == token else { return http(403, "text/plain", "Forbidden") }

        if method == "GET", path == "/" { return http(200, "text/html; charset=utf-8", page(token: token)) }
        if method == "GET", path == "/api/state" { return http(200, "application/json", stateJSON()) }
        if method == "POST", path.hasPrefix("/api/do/") {
            let action = String(path.dropFirst("/api/do/".count)).removingPercentEncoding ?? ""
            let result = await manager.performRemote(action)
            return http(result == nil ? 200 : 422, "application/json", json(["ok": result == nil, "message": result ?? "Done"]))
        }
        return http(404, "text/plain", "Not found")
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
        const T = "\(token)";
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
