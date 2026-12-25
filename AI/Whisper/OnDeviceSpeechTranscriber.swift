import Foundation
import Speech
import os
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 基于 macOS 原生 `Speech` 框架的离线语音转写器（强制 `requiresOnDeviceRecognition = true`，文稿不出本机）。
public struct OnDeviceSpeechTranscriber: AudioTranscriber {

    public init() {}

    public static var hasSpeechUsageDescription: Bool {
        let value = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String
        return value?.isEmpty == false
    }

    public static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        guard hasSpeechUsageDescription else {
            return .denied
        }
        return await requestSpeechAuthorizationDetached()
    }

    nonisolated private static func requestSpeechAuthorizationDetached() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }

    public func transcribe(
        package: ProjectPackage,
        language: String = "zh-CN",
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> Transcript {
        try Task.checkCancellation()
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
        let silences = Self.shiftAndClamp(
            SilenceDetector.detect(in: wave),
            offsetUs: startOffsetUs,
            maxDurationUs: maxDurationUs
        )
        let totalUs = wave.durationUs
        onProgress?(0, totalUs)

        let status = await Self.requestSpeechAuthorization()
        guard status == .authorized else {
            throw TranscriptionError.notAuthorized
        }

        let resolvedLanguage = Self.resolvedLocaleIdentifier(for: language)
        let localSilences = SilenceDetector.detect(in: wave)
        let chunks = SpeechChunkPlanner.planChunks(durationUs: totalUs, silences: localSilences)
        var allWords: [Word] = []

        if chunks.count <= 1 {
            let runner = SpeechRecognitionRunner()
            allWords = try await withTaskCancellationHandler {
                try await runner.run(
                    url: wavURL,
                    language: resolvedLanguage,
                    startOffsetUs: startOffsetUs,
                    maxDurationUs: maxDurationUs,
                    totalUs: totalUs,
                    onProgress: onProgress
                )
            } onCancel: {
                Task { await runner.cancel() }
            }
        } else {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("fc-speech-chunks-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            for (idx, chunk) in chunks.enumerated() {
                try Task.checkCancellation()
                let sliceWave = Self.sliceWave(wave, range: chunk)
                guard sliceWave.frameCount > 0 else { continue }
                let chunkURL = tempDir.appendingPathComponent(String(format: "chunk_%03d.wav", idx))
                try sliceWave.encoded().write(to: chunkURL, options: .atomic)

                let chunkStartGlobalUs = startOffsetUs + chunk.startUs
                let chunkMaxUs = min(maxDurationUs, startOffsetUs + chunk.endUs)
                let runner = SpeechRecognitionRunner()
                let chunkWords = try await withTaskCancellationHandler {
                    try await runner.run(
                        url: chunkURL,
                        language: resolvedLanguage,
                        startOffsetUs: chunkStartGlobalUs,
                        maxDurationUs: chunkMaxUs,
                        totalUs: chunk.durationUs,
                        onProgress: { doneUs, _ in
                            onProgress?(min(totalUs, chunk.startUs + doneUs), totalUs)
                        }
                    )
                } onCancel: {
                    Task { await runner.cancel() }
                }
                allWords.append(contentsOf: chunkWords)
                onProgress?(min(totalUs, chunk.endUs), totalUs)
            }
            allWords.sort { $0.startUs < $1.startUs }
        }
        onProgress?(totalUs, totalUs)

        return Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: resolvedLanguage.split(separator: "-").first.map(String.init) ?? resolvedLanguage,
            model: "apple_speech_on_device",
            words: allWords,
            silences: silences
        )
    }

    private static func sliceWave(_ wave: PCMWaveFile, range: TimeRange) -> PCMWaveFile {
        let rate = Int64(max(1, wave.sampleRate))
        let ch = max(1, wave.channels)
        let startFrame = max(0, min(wave.frameCount, Int((range.startUs * rate) / 1_000_000)))
        let endFrame = max(startFrame, min(wave.frameCount, Int((range.endUs * rate) / 1_000_000)))
        let slice = Array(wave.samples[(startFrame * ch)..<(endFrame * ch)])
        return PCMWaveFile(sampleRate: wave.sampleRate, channels: ch, bitsPerSample: wave.bitsPerSample, samples: slice)
    }

    static func resolvedLocaleIdentifier(for language: String) -> String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "auto" else {
            return Locale.preferredLanguages.first ?? Locale.current.identifier
        }
        return trimmed
    }

    static func shiftAndClamp(
        _ silences: [Silence],
        offsetUs: Int64,
        maxDurationUs: Int64
    ) -> [Silence] {
        guard maxDurationUs > 0 else { return [] }
        return silences.compactMap { s in
            let start = max(0, min(maxDurationUs, s.startUs + offsetUs))
            let end = max(0, min(maxDurationUs, s.endUs + offsetUs))
            guard start < end else { return nil }
            return Silence(startUs: start, endUs: end)
        }
    }
}

/// 独立于 actor 隔离域之外的 `Speech` 回调桥接层。
///
/// `SFSpeechRecognizer` 会在主线程触发 ObjC `resultHandler` 闭包；若该闭包定义在 `actor` 方法内，
/// Swift 6 会插入 `swift_task_checkIsolated` 断言导致主线程触发 `SIGABRT`。
enum SpeechRecognitionCallbackBridge {

    nonisolated static func makeResultHandler(
        startOffsetUs: Int64,
        maxDurationUs: Int64,
        totalUs: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?,
        onComplete: @escaping @Sendable (Result<[Word], Error>) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        return { result, error in
            if let error {
                let message = error.localizedDescription
                onComplete(.failure(TranscriptionError.engineFailed(message)))
                return
            }
            guard let result else {
                onComplete(.success([]))
                return
            }

            let segments = result.bestTranscription.segments
            if let last = segments.last,
               last.timestamp.isFinite,
               last.duration.isFinite {
                let progressUs = Int64(((last.timestamp + last.duration) * 1_000_000.0).rounded())
                onProgress?(min(totalUs, max(0, progressUs)), totalUs)
            }

            if result.isFinal {
                let words: [Word] = segments.compactMap { seg in
                    guard seg.timestamp.isFinite, seg.duration.isFinite, maxDurationUs > 0 else { return nil }
                    let rawStart = Int64((seg.timestamp * 1_000_000.0).rounded()) + startOffsetUs
                    let durUs = max(10_000, Int64((seg.duration * 1_000_000.0).rounded()))
                    guard rawStart < maxDurationUs else { return nil }
                    let clampedStart = max(0, rawStart)
                    let clampedEnd = min(maxDurationUs, clampedStart + durUs)
                    guard clampedStart < clampedEnd else { return nil }
                    return Word(
                        text: seg.substring,
                        startUs: clampedStart,
                        endUs: clampedEnd,
                        confidence: Double(seg.confidence)
                    )
                }
                onComplete(.success(words))
            }
        }
    }

    nonisolated static func startRecognitionTask(
        url: URL,
        language: String,
        handler: @escaping @Sendable (SFSpeechRecognitionResult?, Error?) -> Void
    ) throws -> SFSpeechRecognitionTask {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.onDeviceUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false
        return recognizer.recognitionTask(with: request, resultHandler: handler)
    }
}

private actor SpeechRecognitionRunner {
    private var activeTask: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<[Word], Error>?
    private var isCancelled = false
    private var isFinished = false

    func run(
        url: URL,
        language: String,
        startOffsetUs: Int64,
        maxDurationUs: Int64,
        totalUs: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> [Word] {
        if isCancelled || Task.isCancelled {
            throw CancellationError()
        }

        let handler = SpeechRecognitionCallbackBridge.makeResultHandler(
            startOffsetUs: startOffsetUs,
            maxDurationUs: maxDurationUs,
            totalUs: totalUs,
            onProgress: onProgress
        ) { [self] result in
            Task { await self.complete(with: result) }
        }

        return try await withCheckedThrowingContinuation { cont in
            if isCancelled {
                cont.resume(throwing: CancellationError())
                return
            }
            self.continuation = cont
            do {
                let task = try SpeechRecognitionCallbackBridge.startRecognitionTask(
                    url: url,
                    language: language,
                    handler: handler
                )
                self.activeTask = task
            } catch {
                self.continuation = nil
                self.isFinished = true
                cont.resume(throwing: error)
            }
        }
    }

    func cancel() {
        isCancelled = true
        activeTask?.cancel()
        activeTask = nil
        if !isFinished, let cont = continuation {
            isFinished = true
            continuation = nil
            cont.resume(throwing: CancellationError())
        }
    }

    func complete(with result: Result<[Word], Error>) {
        guard !isFinished else { return }
        isFinished = true
        activeTask = nil
        let cont = continuation
        continuation = nil
        if isCancelled {
            cont?.resume(throwing: CancellationError())
            return
        }
        switch result {
        case .success(let words):
            cont?.resume(returning: words)
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }
}
