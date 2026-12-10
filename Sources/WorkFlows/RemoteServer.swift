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
        case manifest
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
        if method == "GET", path == "/manifest.json" { return .manifest }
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
        case .manifest:
            return http(200, "application/manifest+json; charset=utf-8", manifestJSON(token: token))
        case .state:
            return http(200, "application/json", await stateJSON())
        case .action(let action):
            let result = await manager.performRemote(action)
            return http(result == nil ? 200 : 422, "application/json", json(["ok": result == nil, "message": result ?? "Done"]))
        }
    }

    private func manifestJSON(token: String) -> String {
        let escapedToken = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        let iconSVG = "data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 128 128'><rect width='128' height='128' rx='28' fill='%230a84ff'/><path d='M72 22L36 72h26l-6 34 36-50H66z' fill='white'/></svg>"
        return json([
            "name": "WorkFlows Remote",
            "short_name": "WorkFlows",
            "display": "standalone",
            "start_url": "/?t=\(escapedToken)",
            "background_color": "#000000",
            "theme_color": "#0a84ff",
            "icons": [
                ["src": iconSVG, "sizes": "512x512", "type": "image/svg+xml"]
            ],
        ])
    }

    private func stateJSON() async -> String {
        let volResult = await Shell.run("/usr/bin/osascript", ["-e", "output volume of (get volume settings)"])
        let parsedVol = Int(volResult.output.trimmingCharacters(in: .whitespacesAndNewlines))
        let volume = max(0, min(100, parsedVol ?? 50))

        let store = manager.store
        let layouts: [[String: Any]] = store.allLayouts.map {
            let p = $0.preview
            return [
                "id": $0.id,
                "name": $0.name,
                "preview": ["x": Double(p.minX), "y": Double(p.minY), "w": Double(p.width), "h": Double(p.height)],
            ]
        }
        let workflows: [[String: Any]] = AppDelegate.store.workflows.map {
            [
                "id": $0.id.uuidString,
                "name": $0.name,
                "stepCount": $0.steps.filter(\.isEnabled).count,
            ]
        }
        let positions = QuickPosition.allCases.map { ["id": $0.rawValue, "name": $0.title] }
        let activeApp = WindowEngine.targetWindow().flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName } ?? ""
        let runningWorkflow = AppDelegate.runner.runningName ?? ""

        return json([
            "layouts": layouts,
            "workflows": workflows,
            "positions": positions,
            "activeApp": activeApp,
            "runningWorkflow": runningWorkflow,
            "volume": volume,
        ])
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
        let escapedToken = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="theme-color" content="#0a84ff">
        <link rel="manifest" href="/manifest.json?t=\(escapedToken)">
        <title>WorkFlows Remote</title>
        <style>
        :root { color-scheme: light dark; --bg:#f2f2f7; --card:#fff; --ink:#111; --muted:rgba(60,60,67,.65); --border:rgba(0,0,0,.08); --accent:#0a84ff; }
        @media (prefers-color-scheme: dark) { :root { --bg:#000; --card:#1c1c1e; --ink:#f5f5f7; --muted:rgba(235,235,245,.6); --border:rgba(255,255,255,.12); } }
        * { box-sizing:border-box; -webkit-tap-highlight-color:transparent; }
        body { margin:0; font:15px -apple-system,system-ui,sans-serif; background:var(--bg); color:var(--ink);
               padding:calc(14px + env(safe-area-inset-top)) 16px calc(32px + env(safe-area-inset-bottom)); }
        .status-bar { display:flex; align-items:center; justify-content:space-between; gap:8px; background:var(--card);
                      border:1px solid var(--border); border-radius:14px; padding:10px 14px; margin-bottom:14px; }
        .badge { display:inline-flex; align-items:center; gap:6px; font-size:13px; font-weight:600; }
        .dot { width:8px; height:8px; border-radius:50%; background:var(--accent); }
        .pill { font-size:12px; font-weight:600; color:#fff; background:var(--accent); padding:4px 10px; border-radius:999px; }
        .vol-card { background:var(--card); border:1px solid var(--border); border-radius:14px; padding:12px 14px;
                    display:flex; align-items:center; gap:12px; }
        .vol-card input[type=range] { flex:1; accent-color:var(--accent); }
        .vol-val { font-variant-numeric:tabular-nums; font-weight:600; min-width:38px; text-align:right; font-size:13px; }
        h2 { font-size:12px; text-transform:uppercase; letter-spacing:.06em; color:var(--muted); margin:20px 4px 8px; }
        .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(135px,1fr)); gap:10px; }
        button.card { font:inherit; color:var(--ink); background:var(--card); border:1px solid var(--border);
                      border-radius:14px; padding:12px 10px; display:flex; flex-direction:column; align-items:center;
                      justify-content:center; gap:8px; min-height:58px; text-align:center; cursor:pointer; }
        button.card:active { background:var(--accent); color:#fff; border-color:var(--accent); transform:scale(0.98); }
        button.card:active .thumb-bg { stroke:rgba(255,255,255,.55); fill:rgba(255,255,255,.15); }
        button.card:active .thumb-fill { fill:#fff; }
        button.card:active .sub { color:rgba(255,255,255,.85); }
        .title { font-size:14px; font-weight:500; line-height:1.2; }
        .sub { font-size:11px; color:var(--muted); }
        #toast { position:fixed; left:16px; right:16px; bottom:calc(16px + env(safe-area-inset-bottom)); padding:12px 14px;
                 border-radius:14px; background:rgba(20,20,24,.92); color:#fff; text-align:center; font-size:14px;
                 font-weight:500; opacity:0; transition:opacity .2s; pointer-events:none; }
        </style></head><body>
        <div class="status-bar">
          <span class="badge"><span class="dot"></span><span id="activeApp">Ready</span></span>
          <span class="pill" id="runningPill" style="display:none"></span>
        </div>
        <div class="vol-card">
          <span>Volume</span>
          <input id="volSlider" type="range" min="0" max="100" value="50">
          <span class="vol-val" id="volLabel">50%</span>
        </div>
        <h2>Workflows</h2><div class="grid" id="workflows"></div>
        <h2>Layouts for Active Window</h2><div class="grid" id="layouts"></div>
        <h2>Window Actions</h2><div class="grid" id="extras"></div>
        <h2>Move Without Resizing</h2><div class="grid" id="positions"></div>
        <div id="toast"></div>
        <script>
        const T = encodeURIComponent(\(Self.jsStringLiteral(token)));
        const toast = document.getElementById('toast');
        const activeAppEl = document.getElementById('activeApp');
        const runningPillEl = document.getElementById('runningPill');
        const volSlider = document.getElementById('volSlider');
        const volLabel = document.getElementById('volLabel');
        let draggingVol = false;
        let volTimer = null;
        let lastRenderKey = '';

        function say(text) {
          toast.textContent = text;
          toast.style.opacity = 1;
          setTimeout(() => { toast.style.opacity = 0; }, 1800);
        }

        async function act(id) {
          try {
            const r = await fetch('/api/do/' + encodeURIComponent(id) + '?t=' + T, { method: 'POST' });
            const j = await r.json();
            if (j.message && !id.startsWith('volume:')) say(j.message);
            setTimeout(refreshState, 250);
          } catch (e) { say('Mac not reachable'); }
        }

        volSlider.addEventListener('pointerdown', () => { draggingVol = true; });
        volSlider.addEventListener('pointerup', () => { draggingVol = false; });
        volSlider.addEventListener('input', () => {
          volLabel.textContent = volSlider.value + '%';
          clearTimeout(volTimer);
          volTimer = setTimeout(() => act('volume:' + volSlider.value), 150);
        });

        function makeLayoutSVG(p) {
          const ns = 'http://www.w3.org/2000/svg';
          const svg = document.createElementNS(ns, 'svg');
          svg.setAttribute('viewBox', '0 0 48 30');
          svg.setAttribute('width', '48');
          svg.setAttribute('height', '30');
          const bg = document.createElementNS(ns, 'rect');
          bg.setAttribute('x', '1'); bg.setAttribute('y', '1');
          bg.setAttribute('width', '46'); bg.setAttribute('height', '28');
          bg.setAttribute('rx', '4'); bg.setAttribute('fill', 'rgba(128,128,128,0.14)');
          bg.setAttribute('stroke', 'rgba(128,128,128,0.35)'); bg.setAttribute('stroke-width', '1');
          bg.setAttribute('class', 'thumb-bg');
          svg.appendChild(bg);
          if (p) {
            const fg = document.createElementNS(ns, 'rect');
            fg.setAttribute('x', (2 + p.x * 44).toFixed(1));
            fg.setAttribute('y', (2 + p.y * 26).toFixed(1));
            fg.setAttribute('width', Math.max(2, p.w * 44).toFixed(1));
            fg.setAttribute('height', Math.max(2, p.h * 26).toFixed(1));
            fg.setAttribute('rx', '2'); fg.setAttribute('fill', '#0a84ff');
            fg.setAttribute('class', 'thumb-fill');
            svg.appendChild(fg);
          }
          return svg;
        }

        function fillCards(el, items, idFor, kind) {
          el.innerHTML = '';
          for (const item of items) {
            const b = document.createElement('button');
            b.className = 'card';
            if (kind === 'layout' && item.preview) {
              b.appendChild(makeLayoutSVG(item.preview));
            }
            const t = document.createElement('span');
            t.className = 'title';
            t.textContent = item.name;
            b.appendChild(t);
            if (kind === 'workflow' && typeof item.stepCount === 'number') {
              const s = document.createElement('span');
              s.className = 'sub';
              s.textContent = item.stepCount + (item.stepCount === 1 ? ' step' : ' steps');
              b.appendChild(s);
            }
            b.onclick = () => act(idFor(item));
            el.appendChild(b);
          }
        }

        async function refreshState() {
          try {
            const r = await fetch('/api/state?t=' + T);
            if (!r.ok) return;
            const s = await r.json();
            activeAppEl.textContent = s.activeApp ? ('Active: ' + s.activeApp) : 'No active window';
            if (s.runningWorkflow) {
              runningPillEl.style.display = 'inline-block';
              runningPillEl.textContent = 'Running: ' + s.runningWorkflow;
            } else {
              runningPillEl.style.display = 'none';
            }
            if (!draggingVol && typeof s.volume === 'number') {
              volSlider.value = s.volume;
              volLabel.textContent = s.volume + '%';
            }
            const key = JSON.stringify([s.layouts, s.workflows, s.positions]);
            if (key !== lastRenderKey) {
              lastRenderKey = key;
              fillCards(workflows, s.workflows, i => 'workflow:' + i.id, 'workflow');
              fillCards(layouts, s.layouts, i => 'layout:' + i.id, 'layout');
              fillCards(extras, [
                { name: 'Undo Move', id: 'undo' },
                { name: 'Capture to Desktop', id: 'capture:desktop' },
                { name: 'Capture to Clipboard', id: 'capture:clipboard' },
                { name: 'Apply Auto Layout', id: 'autolayout' }
              ], i => i.id, 'extra');
              fillCards(positions, s.positions, i => 'pos:' + i.id, 'pos');
            }
          } catch (e) {}
        }

        refreshState();
        setInterval(refreshState, 4000);
        </script></body></html>
        """
    }
}
