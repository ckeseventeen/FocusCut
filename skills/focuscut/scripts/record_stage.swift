import AppKit
import Foundation
import Network
import WebKit

/// 极简无边框 WebKit 演示舞台（无地址栏、无自动化控制条/气泡），通过本机 127.0.0.1 HTTP 接收指令。
///
/// 编译：swiftc -O skills/focuscut/scripts/record_stage.swift -o /tmp/focuscut-stage
/// 运行：/tmp/focuscut-stage --url https://example.com
final class StageWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var isKeyWindow: Bool { true }
    override var occlusionState: NSWindow.OcclusionState { [.visible] }
}

final class StageHost: NSObject {
    private let window: StageWindow
    private let webView: WKWebView
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local.focuscut.stage.network")

    init(width: CGFloat = 1280, height: CGFloat = 720) throws {
        let size = NSSize(width: width, height: height)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        window = StageWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(IPv4Address("127.0.0.1")!), port: .any)
        listener = try NWListener(using: params)
        super.init()

        window.title = "FocusCut Stage"
        window.titleVisibility = .hidden
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .normal
        window.collectionBehavior = [.stationary]
        window.contentView = webView

        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: self?.queue ?? .global())
            self?.receive(conn, buffer: Data())
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state, let port = self?.listener.port?.rawValue {
                print("STAGE_READY {\"port\":\(port)}")
                fflush(stdout)
            }
        }
    }

    func start(url: URL) {
        window.center()
        window.orderFrontRegardless()
        loadPage(url)
        listener.start(queue: queue)
    }

    private func loadPage(_ url: URL) {
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, _ in
            guard let self else { conn.cancel(); return }
            var acc = buffer
            if let data { acc.append(data) }
            if let range = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(decoding: acc[..<range.lowerBound], as: UTF8.self)
                let bodyStart = range.upperBound
                let contentLen = Self.contentLength(in: headerText)
                if acc.count - bodyStart >= contentLen {
                    let path = Self.requestPath(in: headerText)
                    let bodyData = acc[bodyStart..<(bodyStart + contentLen)]
                    let json = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
                    DispatchQueue.main.async {
                        self.handle(path: path, body: json) { response in
                            self.sendJSON(response, on: conn)
                        }
                    }
                    return
                }
            }
            if isComplete { conn.cancel() } else { self.receive(conn, buffer: acc) }
        }
    }

    private func handle(path: String, body: [String: Any], reply: @escaping ([String: Any]) -> Void) {
        switch path {
        case "/open":
            if let raw = body["url"] as? String, let url = URL(string: raw) {
                loadPage(url)
                reply(["ok": true, "url": raw])
            } else {
                reply(["ok": false, "error": "missing_url"])
            }
        case "/click":
            guard let selector = body["selector"] as? String else {
                reply(["ok": false, "error": "missing_selector"])
                return
            }
            let escaped = Self.jsLiteral(selector)
            let js = """
            (() => {
              const el = document.querySelector(\(escaped));
              if (!el) return null;
              el.scrollIntoView({block: 'center', inline: 'center'});
              const r = el.getBoundingClientRect();
              el.click();
              return { u: (r.left + r.width / 2) / window.innerWidth, v: (r.top + r.height / 2) / window.innerHeight };
            })()
            """
            webView.evaluateJavaScript(js) { res, err in
                if let err { reply(["ok": false, "error": err.localizedDescription]) }
                else if let dict = res as? [String: Any] { reply(["ok": true, "u": dict["u"] ?? 0.5, "v": dict["v"] ?? 0.5]) }
                else { reply(["ok": false, "error": "selector_not_found"]) }
            }
        case "/type":
            guard let selector = body["selector"] as? String,
                  let text = body["text"] as? String else {
                reply(["ok": false, "error": "missing_selector_or_text"])
                return
            }
            let escSel = Self.jsLiteral(selector)
            let escText = Self.jsLiteral(text)
            let js = """
            (() => {
              const el = document.querySelector(\(escSel));
              if (!el) return null;
              el.scrollIntoView({block: 'center', inline: 'center'});
              el.focus();
              if ('value' in el) {
                el.value = \(escText);
                el.dispatchEvent(new Event('input', { bubbles: true }));
                el.dispatchEvent(new Event('change', { bubbles: true }));
              } else {
                el.textContent = \(escText);
              }
              const r = el.getBoundingClientRect();
              return { u: (r.left + r.width / 2) / window.innerWidth, v: (r.top + r.height / 2) / window.innerHeight };
            })()
            """
            webView.evaluateJavaScript(js) { res, err in
                if let err { reply(["ok": false, "error": err.localizedDescription]) }
                else if let dict = res as? [String: Any] { reply(["ok": true, "u": dict["u"] ?? 0.5, "v": dict["v"] ?? 0.5]) }
                else { reply(["ok": false, "error": "selector_not_found"]) }
            }
        case "/scroll":
            let y = (body["y"] as? NSNumber)?.doubleValue ?? 0
            webView.evaluateJavaScript("window.scrollTo({top:\(y),behavior:'smooth'})") { _, err in
                reply(err == nil ? ["ok": true] : ["ok": false, "error": err!.localizedDescription])
            }
        case "/eval":
            guard let js = body["js"] as? String else {
                reply(["ok": false, "error": "missing_js"])
                return
            }
            webView.evaluateJavaScript(js) { res, err in
                if let err { reply(["ok": false, "error": err.localizedDescription]) }
                else { reply(["ok": true, "result": res.map { String(describing: $0) } ?? ""]) }
            }
        case "/quit":
            reply(["ok": true])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) }
        default:
            reply(["ok": false, "error": "unknown_route"])
        }
    }

    private func sendJSON(_ obj: [String: Any], on conn: NWConnection) {
        let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(data)
        conn.send(content: payload, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { conn.cancel() }
        })
    }

    private static func jsLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let s = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return s
    }

    private static func contentLength(in headers: String) -> Int {
        for line in headers.split(separator: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                return Int(line.split(separator: ":").dropFirst().joined().trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private static func requestPath(in headers: String) -> String {
        guard let first = headers.split(separator: "\r\n").first else { return "/" }
        let parts = first.split(separator: " ")
        return parts.count >= 2 ? String(parts[1]) : "/"
    }
}

let args = CommandLine.arguments
var initialURL = URL(string: "about:blank")!
var stageW: CGFloat = 1280
var stageH: CGFloat = 720
if let idx = args.firstIndex(of: "--url"), args.indices.contains(idx + 1), let parsed = URL(string: args[idx + 1]) {
    initialURL = parsed
}
if let idx = args.firstIndex(of: "--width"), args.indices.contains(idx + 1), let w = Double(args[idx + 1]), w >= 320 {
    stageW = CGFloat(w)
}
if let idx = args.firstIndex(of: "--height"), args.indices.contains(idx + 1), let h = Double(args[idx + 1]), h >= 240 {
    stageH = CGFloat(h)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let host = try StageHost(width: stageW, height: stageH)
host.start(url: initialURL)
app.run()
