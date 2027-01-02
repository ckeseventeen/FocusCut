import Foundation
import Speech
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 本地 Whisper CLI（`whisper-cli` / `mlx_whisper`）转写器。
public struct WhisperCLITranscriber: AudioTranscriber {

    private struct WhisperJSONOutput: Decodable {
        struct Segment: Decodable {
            struct Token: Decodable {
                let text: String
                let offsets: Offsets?
                struct Offsets: Decodable {
                    let from: Int64
                    let to: Int64
                }
            }
            let offsets: Token.Offsets?
            let text: String?
            let tokens: [Token]?
        }
        let transcription: [Segment]?
    }

    public init() {}

    /// 探测本机可用的 Whisper 命令行二进制路径（UserDefaults 配置 > 环境变量 > Homebrew/usr/local）。
    public static func locateBinary(customPath: String? = nil) -> URL? {
        if let customPath, !customPath.isEmpty, FileManager.default.isExecutableFile(atPath: customPath) {
            return URL(fileURLWithPath: customPath)
        }
        if let stored = UserDefaults.standard.string(forKey: AppConstants.whisperBinaryPathDefaultsKey),
           !stored.isEmpty,
           FileManager.default.isExecutableFile(atPath: stored) {
            return URL(fileURLWithPath: stored)
        }
        if let env = ProcessInfo.processInfo.environment["FOCUSCUT_WHISPER_BIN"],
           FileManager.default.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        let candidates = [
            "/opt/homebrew/bin/whisper-cli",
            "/usr/local/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    public static func locateModel(customPath: String? = nil) -> URL? {
        if let customPath, !customPath.isEmpty, FileManager.default.fileExists(atPath: customPath) {
            return URL(fileURLWithPath: customPath)
        }
        if let stored = UserDefaults.standard.string(forKey: AppConstants.whisperModelPathDefaultsKey),
           !stored.isEmpty,
           FileManager.default.fileExists(atPath: stored) {
            return URL(fileURLWithPath: stored)
        }
        if let env = ProcessInfo.processInfo.environment["FOCUSCUT_WHISPER_MODEL"],
           FileManager.default.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cacheDir = home.appendingPathComponent(".cache/whisper", isDirectory: true)
        let preferredNames = [
            "ggml-large-v3-turbo-q5_0.bin",
            "ggml-large-v3-turbo.bin",
            "ggml-large-v3-q5_0.bin",
            "ggml-large-v3.bin",
            "ggml-medium-q5_0.bin",
            "ggml-medium.bin",
            "ggml-small.bin",
            "ggml-base.bin"
        ]
        for name in preferredNames {
            let url = cacheDir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let items = try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil),
           let anyModel = items.first(where: { $0.pathExtension == "bin" && $0.lastPathComponent.hasPrefix("ggml-") }) {
            return anyModel
        }
        return nil
    }

    public func transcribe(
        package: ProjectPackage,
        language: String = "zh",
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Transcript {
        try Task.checkCancellation()
        guard let binURL = Self.locateBinary(), let modelURL = Self.locateModel() else {
            throw TranscriptionError.engineFailed("本机未检测到 whisper-cli 或模型文件")
        }

        let project = try package.loadProject()
        guard let micTrack = project.tracks.first(where: { $0.type == .microphone }) else {
            throw TranscriptionError.missingMicrophoneTrack
        }
        let wavURL = package.trackURL(micTrack)
        guard FileManager.default.fileExists(atPath: wavURL.path) else {
            throw TranscriptionError.missingAudioFile(wavURL.path)
        }

        let wave = try package.loadWave(for: micTrack)
        let startOffsetUs = max(0, micTrack.startOffsetUs)
        let maxDurationUs = project.sourceDurationUs > 0
            ? project.sourceDurationUs
            : (startOffsetUs + wave.durationUs)
        let silencesTask = Task.detached(priority: .utility) {
            OnDeviceSpeechTranscriber.shiftAndClamp(
                SilenceDetector.detect(in: wave),
                offsetUs: startOffsetUs,
                maxDurationUs: maxDurationUs
            )
        }
        defer { silencesTask.cancel() }
        onProgress?(0, wave.durationUs)

        try FileManager.default.createDirectory(at: package.derivedDirectory, withIntermediateDirectories: true)
        let outBase = package.derivedDirectory.appendingPathComponent("whisper_out_\(UUID().uuidString)")
        let jsonURL = URL(fileURLWithPath: outBase.path + ".json")
        defer { try? FileManager.default.removeItem(at: jsonURL) }

        let whisperLanguage = language == "auto"
            ? "auto"
            : (language.split(separator: "-").first.map(String.init) ?? language)
        var arguments = [
            "-m", modelURL.path,
            "-f", wavURL.path,
            "-l", whisperLanguage,
            "-ojf",
            "-of", outBase.path
        ]
        if whisperLanguage == "zh" {
            arguments.append(contentsOf: ["--prompt", "以下是普通话的句子。"])
        }

        let runner = WhisperSubprocessRunner()
        let (exitCode, stderrText) = try await withTaskCancellationHandler {
            try await runner.run(executableURL: binURL, arguments: arguments)
        } onCancel: {
            Task { await runner.terminate() }
        }
        guard exitCode == 0 else {
            let detail = stderrText.isEmpty ? "" : "（\(stderrText.prefix(200))）"
            throw TranscriptionError.engineFailed("whisper-cli 退出码 \(exitCode)\(detail)")
        }

        let data = try Data(contentsOf: jsonURL)
        let decoded = try JSONDecoder().decode(WhisperJSONOutput.self, from: data)
        var words: [Word] = []

        for seg in decoded.transcription ?? [] {
            let validTokens = (seg.tokens ?? []).compactMap { tok -> WhisperRawToken? in
                let clean = tok.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty, !clean.hasPrefix("["), let off = tok.offsets else { return nil }
                return WhisperRawToken(text: tok.text, fromMs: off.from, toMs: off.to)
            }
            let hasBrokenUTF8 = validTokens.contains { $0.text.contains("\u{FFFD}") }
            if !validTokens.isEmpty && !hasBrokenUTF8 {
                words.append(contentsOf: WhisperTokenMerger.mergeTokens(
                    validTokens,
                    startOffsetUs: startOffsetUs,
                    maxDurationUs: maxDurationUs,
                    confidence: 0.90
                ))
            } else if let text = seg.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty,
                      let off = seg.offsets {
                let pieceTiming = DemoStepTiming(
                    stepIndex: 0,
                    chapter: nil,
                    narrate: text,
                    startUs: off.from * 1_000,
                    audioDurationUs: max(20_000, (off.to - off.from) * 1_000),
                    endUs: off.to * 1_000
                )
                let fallbackTokens = DemoTimelineBuilder.buildTranscript(timings: [pieceTiming]).words.map {
                    WhisperRawToken(text: $0.text, fromMs: $0.startUs / 1_000, toMs: $0.endUs / 1_000)
                }
                words.append(contentsOf: WhisperTokenMerger.mergeTokens(
                    fallbackTokens,
                    startOffsetUs: startOffsetUs,
                    maxDurationUs: maxDurationUs,
                    confidence: 0.88
                ))
            }
        }

        let silences = await silencesTask.value
        onProgress?(wave.durationUs, wave.durationUs)
        return Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: language.split(separator: "-").first.map(String.init) ?? language,
            model: modelURL.deletingPathExtension().lastPathComponent,
            words: words,
            silences: silences
        )
    }
}

private actor WhisperSubprocessRunner {
    private var runningPID: Int32?
    private var isCancelled = false

    func run(executableURL: URL, arguments: [String]) async throws -> (Int32, String) {
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }
        let (exitCode, errText) = try await Self.executeDetached(
            executableURL: executableURL,
            arguments: arguments,
            onStarted: { [self] pid in
                Task { await self.registerPID(pid) }
            }
        )
        runningPID = nil
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }
        return (exitCode, errText)
    }

    func terminate() {
        isCancelled = true
        if let pid = runningPID, pid > 0 {
            _ = Darwin.kill(pid, SIGTERM)
        }
    }

    private func registerPID(_ pid: Int32) {
        if isCancelled {
            _ = Darwin.kill(pid, SIGTERM)
        } else {
            runningPID = pid
        }
    }

    nonisolated private static func executeDetached(
        executableURL: URL,
        arguments: [String],
        onStarted: @escaping @Sendable (Int32) -> Void
    ) async throws -> (Int32, String) {
        let errURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("focuscut_whisper_err_\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errURL) }
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer { try? errHandle.close() }

        let exitCode: Int32 = try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = executableURL
            proc.arguments = arguments
            // 重定向 stdin/stdout 到 /dev/null，stderr 写临时文件，避免长录音触发管道缓冲区阻塞。
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errHandle
            proc.terminationHandler = { finishedProc in
                cont.resume(returning: finishedProc.terminationStatus)
            }
            do {
                try proc.run()
                onStarted(proc.processIdentifier)
            } catch {
                proc.terminationHandler = nil
                cont.resume(throwing: error)
            }
        }
        let errData = (try? Data(contentsOf: errURL)) ?? Data()
        let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (exitCode, errText)
    }
}

/// 纯静音包络兜底转写器（不依赖语音权限，对纯正弦波测试音频或离线无声轨提取真实静音区）。
public struct SilenceFallbackTranscriber: AudioTranscriber {

    public init() {}

    public func transcribe(
        package: ProjectPackage,
        language: String = "zh",
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Transcript {
        let project = try package.loadProject()
        guard let micTrack = project.tracks.first(where: { $0.type == .microphone }) else {
            throw TranscriptionError.missingMicrophoneTrack
        }
        let wavURL = package.trackURL(micTrack)
        guard FileManager.default.fileExists(atPath: wavURL.path) else {
            throw TranscriptionError.missingAudioFile(wavURL.path)
        }

        let wave = try package.loadWave(for: micTrack)
        onProgress?(0, wave.durationUs)
        let startOffsetUs = max(0, micTrack.startOffsetUs)
        let maxDurationUs = project.sourceDurationUs > 0
            ? project.sourceDurationUs
            : (startOffsetUs + wave.durationUs)
        let silences = OnDeviceSpeechTranscriber.shiftAndClamp(
            SilenceDetector.detect(in: wave),
            offsetUs: startOffsetUs,
            maxDurationUs: maxDurationUs
        )
        onProgress?(wave.durationUs, wave.durationUs)

        return Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: language,
            model: "silence_envelope",
            words: [],
            silences: silences
        )
    }
}

/// 统一转写调度器：执行转写、保存 `derived/silence_map.json` 并原子写入 `data/transcript.json`。
public enum TranscriptionService {

    public static func transcribe(
        package: ProjectPackage,
        engine: TranscriptionEngine = .auto,
        language: String = "zh-CN",
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> TranscriptionSummary {
        let resolvedEngine: TranscriptionEngine
        switch engine {
        case .auto:
            if WhisperCLITranscriber.locateBinary() != nil && WhisperCLITranscriber.locateModel() != nil {
                resolvedEngine = .whisperCLI
            } else if SFSpeechRecognizer.authorizationStatus() == .authorized {
                resolvedEngine = .appleOnDevice
            } else if SFSpeechRecognizer.authorizationStatus() == .notDetermined,
                      OnDeviceSpeechTranscriber.hasSpeechUsageDescription {
                let status = await OnDeviceSpeechTranscriber.requestSpeechAuthorization()
                resolvedEngine = (status == .authorized) ? .appleOnDevice : .silenceFallback
            } else {
                resolvedEngine = .silenceFallback
            }
        default:
            resolvedEngine = engine
        }

        let transcript: Transcript
        switch resolvedEngine {
        case .whisperCLI:
            transcript = try await WhisperCLITranscriber().transcribe(
                package: package,
                language: language,
                onProgress: onProgress
            )
        case .appleOnDevice:
            let appleLocale = language == "auto" ? Locale.current.identifier : language
            transcript = try await OnDeviceSpeechTranscriber().transcribe(
                package: package,
                language: appleLocale,
                onProgress: onProgress
            )
        case .silenceFallback, .auto:
            transcript = try await SilenceFallbackTranscriber().transcribe(
                package: package,
                language: language,
                onProgress: onProgress
            )
        }

        try Task.checkCancellation()
        try package.writeJSON(transcript, to: package.transcriptJSON)
        try package.writeJSON(
            transcript.silences,
            to: package.derivedDirectory.appendingPathComponent("silence_map.json")
        )

        let project = try package.loadProject()
        return TranscriptionSummary(
            engine: resolvedEngine.rawValue,
            model: transcript.model,
            language: transcript.language,
            wordCount: transcript.words.count,
            silenceCount: transcript.silences.count,
            durationUs: project.sourceDurationUs,
            transcriptPath: package.transcriptJSON.path
        )
    }
}
