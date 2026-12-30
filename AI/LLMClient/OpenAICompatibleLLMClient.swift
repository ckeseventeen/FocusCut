import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 粗剪执行结果摘要（供 CLI 与 UI 返回）。
public struct RoughCutReport: Codable, Equatable, Sendable {
    public let mode: String
    public let segmentCount: Int
    public let cutCount: Int
    public let zoomCount: Int
    public let timelineDurationUs: Int64
    public let summary: String

    public init(
        mode: String,
        segmentCount: Int,
        cutCount: Int,
        zoomCount: Int,
        timelineDurationUs: Int64,
        summary: String
    ) {
        self.mode = mode
        self.segmentCount = segmentCount
        self.cutCount = cutCount
        self.zoomCount = zoomCount
        self.timelineDurationUs = timelineDurationUs
        self.summary = summary
    }
}

/// 兼容 OpenAI / Gemini / Claude 代理网关的云端大模型粗剪客户端（D11 / D15）。
public final class OpenAICompatibleLLMClient: LLMProvider {

    public let endpoint: URL
    public let model: String
    public let keychainAccount: String
    private let limiter: LLMUsageLimiter

    public init(
        endpoint: URL = URL(string: "https://api.openai.com/v1/chat/completions")!,
        model: String = "gpt-4o-mini",
        keychainAccount: String = "default",
        limiter: LLMUsageLimiter = .shared
    ) {
        self.endpoint = endpoint
        self.model = model
        self.keychainAccount = keychainAccount
        self.limiter = limiter
    }

    public func generateRoughCut(_ request: RoughCutRequest) async throws -> RoughCutSuggestion {
        try validateEndpointSecurity()

        let apiKey: String?
        do {
            apiKey = try KeychainAPIKeyStore.loadThrowing(account: keychainAccount)
        } catch {
            throw LLMError.networkFailed("读取系统钥匙串失败：\(error.localizedDescription)")
        }
        guard let apiKey, !apiKey.isEmpty else {
            throw LLMError.missingAPIKey
        }

        try await limiter.consumeQuota()

        let wordListing = request.transcript.words.enumerated().map { idx, w in
            "[\(idx)](\(w.startUs)-\(w.endUs)): \(w.text)"
        }.joined(separator: "\n")

        let systemPrompt = """
        你是 FocusCut 文本粗剪助手。只返回严格 JSON，格式如下：
        {"summary":"一句总结","actions":[{"type":"cut_word_range","startIndex":0,"endIndex":2,"reason":"口误重说"},{"type":"replace_text","wordIndex":5,"corrected":"ScreenCaptureKit"}]}
        只删除口误、重复句和无意义填充词，绝不虚构不存在的下标。
        """

        let userPrompt = """
        指令：\(request.instructions)
        字级文稿（共 \(request.transcript.words.count) 词）：
        \(wordListing)
        """

        let body: [String: Any] = [
            "model": model,
            "response_format": ["type": "json_object"],
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt]
            ]
        ]

        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 45
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: urlRequest)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LLMError.networkFailed(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw LLMError.networkFailed("非 HTTP 响应，拒绝解析")
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.networkFailed("HTTP \(http.statusCode)：\(text.prefix(200))")
        }

        let contentText = try extractMessageContent(from: data)
        guard let jsonData = contentText.data(using: .utf8) else {
            throw LLMError.invalidResponse("响应内容非 UTF-8")
        }

        do {
            return try JSONDecoder().decode(RoughCutSuggestion.self, from: jsonData)
        } catch {
            throw LLMError.invalidResponse(error.localizedDescription)
        }
    }

    private func validateEndpointSecurity() throws {
        let scheme = endpoint.scheme?.lowercased()
        if scheme == "https" {
            return
        }
        if scheme == "http" {
            let host = endpoint.host?.lowercased() ?? ""
            if host == "localhost" || host == "127.0.0.1" || host == "::1" {
                return
            }
        }
        throw LLMError.networkFailed("仅允许 HTTPS 接口（或本机 localhost 代理），禁止明文外发 API Key")
    }

    private func extractMessageContent(from data: Data) throws -> String {
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable {
                    let content: String?
                }
                let message: Message
            }
            let choices: [Choice]
        }
        let decoded: ChatResponse
        do {
            decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        } catch {
            throw LLMError.invalidResponse("响应外层结构非法：\(error.localizedDescription)")
        }
        guard let content = decoded.choices.first?.message.content, !content.isEmpty else {
            throw LLMError.invalidResponse("缺少非空 choices[0].message.content")
        }
        return Self.stripMarkdownJSONFence(content)
    }

    /// 剥离部分兼容网关返回的 ```json ... ``` 围栏，并在首尾含说明文字时提取最外层 JSON 对象。
    public static func stripMarkdownJSONFence(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            var lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeFirst()
            }
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeLast()
            }
            let unwrapped = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !unwrapped.isEmpty {
                return extractOuterJSONObject(unwrapped)
            }
        }
        return extractOuterJSONObject(trimmed)
    }

    private static func extractOuterJSONObject(_ text: String) -> String {
        var inString = false
        var escaped = false
        var depth = 0
        var startIndex: String.Index?
        var firstBalanced: String?

        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 { startIndex = idx }
                depth += 1
            } else if ch == "}", depth > 0 {
                depth -= 1
                if depth == 0, let start = startIndex {
                    let candidate = String(text[start...idx])
                    if firstBalanced == nil { firstBalanced = candidate }
                    if let data = candidate.data(using: .utf8),
                       (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
                        return candidate
                    }
                    startIndex = nil
                }
            }
            idx = text.index(after: idx)
        }
        return firstBalanced ?? text
    }
}

/// 统一粗剪服务：支持纯离线一键去静音（B3）与云端 LLM 语义粗剪（带校验前置与快照留存）。
public enum RoughCutService {

    /// 调用大模型语义粗剪：仅对可重试响应/校验错误重试并回传上次报错，落盘放在重试循环之外（D8 校验不通过绝不覆盖磁盘）。
    public static func runLLMRoughCut(
        package: ProjectPackage,
        provider: any LLMProvider,
        instructions: String = "删去口误、重复句和多余停顿，并修正专业名词拼写。"
    ) async throws -> RoughCutReport {
        let project = try package.loadProject()
        let transcript = try package.loadTranscript()
        let defaultLayout = Self.defaultLayout(for: project)

        let timelineExisted = FileManager.default.fileExists(atPath: package.timelineJSON.path)
        let baseTimeline: Timeline
        if timelineExisted {
            baseTimeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())
        } else {
            baseTimeline = Timeline(segments: [
                Segment(
                    id: "seg_0001",
                    sourceStartUs: 0,
                    sourceEndUs: project.sourceDurationUs,
                    status: .keep,
                    layout: defaultLayout,
                    audioFadeUs: AppConstants.audioCrossfadeUs
                )
            ])
        }

        let script = try? package.loadScript()
        let telemetry = try? package.loadPrompterTelemetry()
        let effectiveInstructions = script.map {
            ScriptAlignedRoughCut.buildAugmentedInstructions(
                script: $0,
                telemetry: telemetry,
                baseInstructions: instructions
            )
        } ?? instructions

        var currentInstructions = effectiveInstructions
        var lastError: Error?
        var appliedResult: (timeline: Timeline, transcript: Transcript, summary: String)?

        for attempt in 0...AppConstants.llmMaxRetries {
            try Task.checkCancellation()
            let request = RoughCutRequest(
                sourceDurationUs: project.sourceDurationUs,
                transcript: transcript,
                currentTimeline: baseTimeline,
                instructions: currentInstructions
            )
            do {
                let suggestion = try await provider.generateRoughCut(request)
                let (newTimeline, newTranscript) = try RoughCutApplier.apply(
                    suggestion,
                    to: transcript,
                    baseTimeline: baseTimeline,
                    sourceDurationUs: project.sourceDurationUs,
                    defaultLayout: defaultLayout
                )
                appliedResult = (newTimeline, newTranscript, suggestion.summary)
                break
            } catch {
                guard Self.shouldRetry(error), attempt < AppConstants.llmMaxRetries else {
                    throw error
                }
                lastError = error
                if let llmError = error as? LLMError {
                    switch llmError {
                    case .invalidResponse, .edlValidationFailed:
                        currentInstructions = effectiveInstructions
                            + "\n上次返回未通过校验，请修正后重新输出严格 JSON：\(error.localizedDescription)"
                    case .networkFailed:
                        try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 300_000_000)
                    case .missingAPIKey, .callLimitExceeded:
                        throw error
                    }
                }
            }
        }

        guard let finalResult = appliedResult else {
            throw lastError ?? LLMError.invalidResponse("粗剪重试次数耗尽")
        }

        let timelineChanged = !timelineExisted || finalResult.timeline != baseTimeline
        let transcriptChanged = finalResult.transcript != transcript
        if timelineChanged || transcriptChanged {
            let store = TimelineSnapshotStore(package: package)
            try store.commit(
                finalResult.timeline,
                sourceDurationUs: project.sourceDurationUs,
                transcript: transcriptChanged ? finalResult.transcript : nil
            )
        }

        let cuts = finalResult.timeline.segments.filter { $0.status == .cut }.count
        return RoughCutReport(
            mode: "llm",
            segmentCount: finalResult.timeline.segments.count,
            cutCount: cuts,
            zoomCount: finalResult.timeline.zooms.count,
            timelineDurationUs: finalResult.timeline.timelineDurationUs,
            summary: finalResult.summary
        )
    }

    static func defaultLayout(for project: Project) -> Layout {
        let hasIOSOnly = project.tracks.contains { $0.type == .iosScreen }
            && !project.tracks.contains { $0.type == .macScreen }
        return hasIOSOnly ? .iosShowcase : .macWithPip
    }

    private static func shouldRetry(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let llmError = error as? LLMError else { return false }
        switch llmError {
        case .missingAPIKey, .callLimitExceeded:
            return false
        case .invalidResponse, .edlValidationFailed:
            return true
        case .networkFailed(let reason):
            if reason.hasPrefix("HTTP 4") || reason.contains("仅允许 HTTPS") || reason.contains("读取系统钥匙串失败") {
                return false
            }
            return true
        }
    }
}
