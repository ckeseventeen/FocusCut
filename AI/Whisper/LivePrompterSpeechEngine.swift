import Foundation
import AVFoundation
import Speech
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 脱离 `@MainActor` 隔离域的实时语音桥接层：
/// 避免 `AVAudioInputNode.installTap`（CoreAudio 实时线程）和 `SFSpeechRecognizer.recognitionTask`
/// （主线程/任意队列回调）继承 `@MainActor` 隔离检查而触发 Swift 6 `SIGABRT`。
private enum LiveSpeechBridge {

    nonisolated static func installTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
    }

    nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onPartialTranscript: @escaping @Sendable (String) -> Void,
        onEnded: @escaping @Sendable (Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    onPartialTranscript(text)
                }
            }
            if error != nil || (result?.isFinal ?? false) {
                onEnded(error != nil)
            }
        }
    }
}

/// 录制期实时离线语音识别流（驱动隐身提词器锚点跟随与自由发挥悬停回接）。
///
/// 全程使用 `requiresOnDeviceRecognition = true`，并通过 `contextualStrings`
/// 注入当前脚本的技术术语；支持 `isFinal` / ~60 秒超时后自动重启续接与暂停恢复。
@MainActor
public final class LivePrompterSpeechEngine {

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var restartTask: Task<Void, Never>?

    private var isRunning = false
    private var isPaused = false
    private var generation: UInt64 = 0
    private var consecutiveErrorRestarts = 0

    private var activeLanguageCode: String = "zh-CN"
    private var activeContextualTerms: [String] = []
    private var activeOnPartial: (@Sendable (String) -> Void)?
    private var activeOnStreamReset: (@Sendable () -> Void)?
    private var activeOnListeningStateChanged: (@Sendable (Bool) -> Void)?

    public init() {}

    public static var isAuthorizationNotDetermined: Bool {
        SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    public static func requestAuthorization() async -> Bool {
        await OnDeviceSpeechTranscriber.requestSpeechAuthorization() == .authorized
    }

    /// 启动实时离线语音识别。若无权限或当前语言不支持离线识别，返回 `false` 以便上层降级为匀速滚屏。
    public func start(
        languageCode: String = "zh-CN",
        contextualTerms: [String] = [],
        onPartialTranscript: @escaping @Sendable (String) -> Void,
        onStreamReset: (@Sendable () -> Void)? = nil,
        onListeningStateChanged: (@Sendable (Bool) -> Void)? = nil
    ) -> Bool {
        stop()

        activeLanguageCode = languageCode
        activeContextualTerms = contextualTerms
        activeOnPartial = onPartialTranscript
        activeOnStreamReset = onStreamReset
        activeOnListeningStateChanged = onListeningStateChanged
        isRunning = true
        isPaused = false
        consecutiveErrorRestarts = 0

        let ok = beginRecognitionSession()
        if !ok {
            isRunning = false
            activeOnPartial = nil
            activeOnStreamReset = nil
            activeOnListeningStateChanged = nil
        }
        return ok
    }

    /// 录制暂停时停止转发识别结果并挂起当前音频采集会话。
    public func pause() {
        guard isRunning, !isPaused else { return }
        isPaused = true
        generation &+= 1
        restartTask?.cancel()
        restartTask = nil
        teardownActiveSession()
    }

    /// 录制恢复时重建实时离线语音会话。
    public func resume() {
        guard isRunning, isPaused else { return }
        isPaused = false
        consecutiveErrorRestarts = 0
        activeOnStreamReset?()
        if beginRecognitionSession() {
            activeOnListeningStateChanged?(true)
        } else {
            let callback = activeOnListeningStateChanged
            stop()
            callback?(false)
        }
    }

    public func stop() {
        guard isRunning || audioEngine != nil || restartTask != nil else { return }
        isRunning = false
        isPaused = false
        generation &+= 1
        restartTask?.cancel()
        restartTask = nil
        teardownActiveSession()
        activeOnPartial = nil
        activeOnStreamReset = nil
        activeOnListeningStateChanged = nil
    }

    private func beginRecognitionSession() -> Bool {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return false
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: activeLanguageCode)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            return false
        }

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        if !activeContextualTerms.isEmpty {
            request.contextualStrings = Array(activeContextualTerms.prefix(50))
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return false
        }

        LiveSpeechBridge.installTap(on: inputNode, format: format, request: request)

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return false
        }

        generation &+= 1
        let sessionGen = generation
        let onPartial = activeOnPartial
        self.audioEngine = engine
        self.recognitionRequest = request

        self.recognitionTask = LiveSpeechBridge.startRecognitionTask(
            recognizer: recognizer,
            request: request,
            onPartialTranscript: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.generation == sessionGen,
                          self.isRunning,
                          !self.isPaused else { return }
                    self.consecutiveErrorRestarts = 0
                    onPartial?(text)
                }
            },
            onEnded: { [weak self] hadError in
                Task { @MainActor [weak self] in
                    self?.handleSessionEnded(generation: sessionGen, hadError: hadError)
                }
            }
        )
        return true
    }

    private func handleSessionEnded(generation endedGen: UInt64, hadError: Bool) {
        guard generation == endedGen, isRunning, !isPaused else { return }
        teardownActiveSession()

        let shouldRestart: Bool
        let delayNs: UInt64
        if hadError {
            guard consecutiveErrorRestarts < 4 else {
                let callback = activeOnListeningStateChanged
                stop()
                callback?(false)
                return
            }
            consecutiveErrorRestarts += 1
            shouldRestart = true
            delayNs = 300_000_000
        } else {
            shouldRestart = true
            delayNs = 60_000_000
        }

        guard shouldRestart else { return }
        let expectedGen = generation
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self,
                  !Task.isCancelled,
                  self.generation == expectedGen,
                  self.isRunning,
                  !self.isPaused else { return }
            self.activeOnStreamReset?()
            if !self.beginRecognitionSession() {
                let callback = self.activeOnListeningStateChanged
                self.stop()
                callback?(false)
            }
        }
    }

    private func teardownActiveSession() {
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
    }
}
