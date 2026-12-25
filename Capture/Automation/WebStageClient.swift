import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

public enum WebStageError: Error, LocalizedError, Sendable {
    case stageScriptNotFound
    case compileFailed(String)
    case startTimeout
    case requestFailed(String)

    public var errorDescription: String? {
        switch self {
        case .stageScriptNotFound:
            return "未找到无边框网页舞台脚本 skills/focuscut/scripts/record_stage.swift"
        case .compileFailed(let msg):
            return "编译无边框网页舞台失败：\(msg)"
        case .startTimeout:
            return "无边框网页舞台启动超时，未收到 STAGE_READY 信号"
        case .requestFailed(let msg):
            return "网页舞台操作失败：\(msg)"
        }
    }
}

/// 极简无边框 WebKit 舞台的进程与 HTTP 客户端（用于纯净网页演示录屏）。
public actor WebStageClient {

    private var process: Process?
    private var port: Int?
    private let loopbackSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    public init() {}

    /// 启动无边框网页舞台窗口，返回本机控制端口与对应窗口 ID（供 ScreenCaptureKit 精准单窗采集）。
    public func launch(
        initialURL: String,
        width: Int = 1280,
        height: Int = 720,
        scriptPath: String? = nil
    ) async throws -> (port: Int, windowID: UInt32?) {
        let binaryURL = try ensureCompiledStageBinary(explicitScriptPath: scriptPath)

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = [
            "--url", initialURL,
            "--width", String(max(320, width)),
            "--height", String(max(240, height))
        ]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        self.process = proc

        let resolvedPort = try await readReadyPort(from: outPipe.fileHandleForReading, timeoutSeconds: 10)
        self.port = resolvedPort

        // 等待窗口上屏并查询 ScreenCaptureKit 窗口 ID
        var windowID: UInt32?
        for _ in 0..<20 {
            if let catalog = try? await ScreenCaptureSource.availableCatalog(),
               let match = catalog.windows.first(where: { $0.title == "FocusCut Stage" }) {
                windowID = match.id
                break
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        return (resolvedPort, windowID)
    }

    public func open(url: String) async throws {
        _ = try await post(path: "/open", payload: ["url": url])
    }

    public func click(selector: String) async throws -> (x: Double, y: Double) {
        let dict = try await post(path: "/click", payload: ["selector": selector])
        let u = (dict["u"] as? Double) ?? (dict["u"] as? NSNumber)?.doubleValue ?? 0.5
        let v = (dict["v"] as? Double) ?? (dict["v"] as? NSNumber)?.doubleValue ?? 0.5
        return (max(0.0, min(1.0, u)), max(0.0, min(1.0, v)))
    }

    public func type(selector: String, text: String) async throws -> (x: Double, y: Double) {
        let dict = try await post(path: "/type", payload: ["selector": selector, "text": text])
        let u = (dict["u"] as? Double) ?? (dict["u"] as? NSNumber)?.doubleValue ?? 0.5
        let v = (dict["v"] as? Double) ?? (dict["v"] as? NSNumber)?.doubleValue ?? 0.5
        return (max(0.0, min(1.0, u)), max(0.0, min(1.0, v)))
    }

    public func scroll(y: Double) async throws {
        _ = try await post(path: "/scroll", payload: ["y": y])
    }

    public func quit() async {
        if port != nil {
            _ = try? await post(path: "/quit", payload: [:])
        }
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        port = nil
    }

    private func post(path: String, payload: [String: Any]) async throws -> [String: Any] {
        guard let port else { throw WebStageError.requestFailed("舞台尚未启动") }
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            throw WebStageError.requestFailed("非法请求路径 \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 15

        let (data, _) = try await loopbackSession.data(for: request)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WebStageError.requestFailed("舞台返回非 JSON 数据")
        }
        if (obj["ok"] as? Bool) == false {
            let errMsg = (obj["error"] as? String) ?? "unknown_error"
            throw WebStageError.requestFailed(errMsg)
        }
        return obj
    }

    private func ensureCompiledStageBinary(explicitScriptPath: String?) throws -> URL {
        let scriptURL = try locateStageScript(explicitPath: explicitScriptPath)
        let cacheBin = FileManager.default.temporaryDirectory.appendingPathComponent("focuscut-stage-v2")
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: cacheBin.path),
           let srcDate = (try? fm.attributesOfItem(atPath: scriptURL.path)[.modificationDate]) as? Date,
           let binDate = (try? fm.attributesOfItem(atPath: cacheBin.path)[.modificationDate]) as? Date,
           binDate >= srcDate {
            return cacheBin
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        proc.arguments = ["-O", scriptURL.path, "-o", cacheBin.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw WebStageError.compileFailed(msg)
        }
        return cacheBin
    }

    private func locateStageScript(explicitPath: String?) throws -> URL {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let explicitPath, !explicitPath.isEmpty {
            candidates.append(URL(fileURLWithPath: explicitPath))
        }
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("skills/focuscut/scripts/record_stage.swift"))
        candidates.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("FocusCut/skills/focuscut/scripts/record_stage.swift"))
        candidates.append(fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/plugins/video-creator/skills/focuscut/scripts/record_stage.swift"))

        for url in candidates where fm.fileExists(atPath: url.path) {
            return url
        }
        throw WebStageError.stageScriptNotFound
    }

    private func readReadyPort(from handle: FileHandle, timeoutSeconds: Double) async throws -> Int {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var buffer = Data()
        while Date() < deadline {
            let chunk = handle.availableData
            if !chunk.isEmpty {
                buffer.append(chunk)
                let text = String(decoding: buffer, as: UTF8.self)
                if let range = text.range(of: "STAGE_READY ") {
                    let after = text[range.upperBound...].split(separator: "\n").first.map(String.init) ?? ""
                    if let data = after.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let p = obj["port"] as? Int {
                        return p
                    }
                }
            } else {
                try await Task.sleep(nanoseconds: 80_000_000)
            }
        }
        throw WebStageError.startTimeout
    }
}
