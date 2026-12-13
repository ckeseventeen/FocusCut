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
        return await withCheckedContinuation { cont in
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

        let runner = SpeechRecognitionRunner()
        let words = try await withTaskCancellationHandler {
            try await runner.run(
                url: wavURL,
                language: language,
                startOffsetUs: startOffsetUs,
                maxDurationUs: maxDurationUs,
                totalUs: totalUs,
                onProgress: onProgress
            )
        } onCancel: {
            Task { await runner.cancel() }
        }
        onProgress?(totalUs, totalUs)

        return Transcript(
            schemaVersion: AppConstants.schemaVersion,
            language: language.split(separator: "-").first.map(String.init) ?? language,
            model: "apple_speech_on_device",
            words: words,
            silences: silences
        )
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
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.onDeviceUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = false

        return try await withCheckedThrowingContinuation { cont in
            if isCancelled {
                cont.resume(throwing: CancellationError())
                return
            }
            self.continuation = cont
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    let message = error.localizedDescription
                    Task { self.complete(with: .failure(TranscriptionError.engineFailed(message))) }
                    return
                }
                guard let result else {
                    Task { self.complete(with: .success([])) }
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
                    Task { self.complete(with: .success(words)) }
                }
            }
            self.activeTask = task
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

    private func complete(with result: Result<[Word], Error>) {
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
