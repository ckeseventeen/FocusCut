import Foundation
import AVFoundation
import Speech
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 录制期实时离线语音识别流（驱动隐身提词器锚点跟随与自由发挥悬停回接）。
///
/// 全程使用 `requiresOnDeviceRecognition = true`，并通过 `contextualStrings`
/// 注入当前脚本的技术术语，避免中英混排代码名词误识别。
@MainActor
public final class LivePrompterSpeechEngine {

    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isRunning = false

    public init() {}

    /// 启动实时离线语音识别。若无权限或当前语言不支持离线识别，静默返回 `false` 以便上层降级为匀速滚屏。
    public func start(
        languageCode: String = "zh-CN",
        contextualTerms: [String] = [],
        onPartialTranscript: @escaping @Sendable (String) -> Void
    ) -> Bool {
        stop()

        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return false
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: languageCode)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            return false
        }

        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        if !contextualTerms.isEmpty {
            request.contextualStrings = Array(contextualTerms.prefix(50))
        }

        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            return false
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            return false
        }

        self.audioEngine = engine
        self.recognitionRequest = request
        self.isRunning = true

        self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    onPartialTranscript(text)
                }
            }
            if error != nil || (result?.isFinal ?? false) {
                Task { @MainActor [weak self] in
                    self?.stop()
                }
            }
        }
        return true
    }

    public func stop() {
        guard isRunning || audioEngine != nil else { return }
        isRunning = false
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        audioEngine = nil
        recognitionRequest = nil
        recognitionTask = nil
    }
}
