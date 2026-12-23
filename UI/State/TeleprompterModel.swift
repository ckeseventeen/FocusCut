import Foundation

/// 隐身提词器与脚本状态模型（UI 与 AppBridge 共享，零底层音视频 framework 依赖）。
@MainActor
@Observable
final class TeleprompterModel {

    var isEnabled: Bool = false {
        didSet {
            if isEnabled != oldValue {
                onHUDStateChanged?()
            }
        }
    }

    var rawMarkdown: String = """
    # 产品演示脚本
    欢迎来到 FocusCut 演示，今天我们来看多源分轨录屏与 AI 文本粗剪。
    先打开 ScreenCaptureKit 录制，原始素材保存在 media 目录永不修改。
    ## 剪辑与导出
    所有剪辑决策原子写入 timeline.json，支持一键去静音与硬件导出。
    """ {
        didSet {
            rebuildDocument()
        }
    }

    var mode: PrompterMode = .script {
        didSet {
            guard mode != oldValue else { return }
            document.mode = mode
            onHUDStateChanged?()
            onModeChanged?()
        }
    }

    var wordsPerMinute: Int = AppConstants.prompterDefaultWPM
    var isClickThroughEnabled: Bool = true {
        didSet {
            if isClickThroughEnabled != oldValue {
                onHUDStateChanged?()
            }
        }
    }

    private(set) var document: ScriptDocument
    private(set) var trackerState: PrompterTrackerState = .tracking(sentenceIndex: 0)
    private(set) var lastMatchedAnchor: String?
    private(set) var speechListeningActive: Bool = false

    private var alignmentEngine: PrompterAlignmentEngine

    var currentRecordingTimeUsProvider: (() -> Int64)?
    var onHUDStateChanged: (() -> Void)?
    var onModeChanged: (() -> Void)?

    init() {
        let initialDoc = ScriptDocument.parse(markdown: """
        # 产品演示脚本
        欢迎来到 FocusCut 演示，今天我们来看多源分轨录屏与 AI 文本粗剪。
        先打开 ScreenCaptureKit 录制，原始素材保存在 media 目录永不修改。
        ## 剪辑与导出
        所有剪辑决策原子写入 timeline.json，支持一键去静音与硬件导出。
        """, mode: .script)
        self.document = initialDoc
        self.alignmentEngine = PrompterAlignmentEngine(document: initialDoc, startTimeUs: 0)
    }

    var currentSentenceIndex: Int {
        trackerState.currentSentenceIndex
    }

    var currentSentence: ScriptSentence? {
        guard document.sentences.indices.contains(currentSentenceIndex) else { return nil }
        return document.sentences[currentSentenceIndex]
    }

    var nextSentence: ScriptSentence? {
        let idx = currentSentenceIndex + 1
        guard document.sentences.indices.contains(idx) else { return nil }
        return document.sentences[idx]
    }

    var progressRatio: Double {
        guard !document.sentences.isEmpty else { return 0 }
        return Double(currentSentenceIndex + 1) / Double(document.sentences.count)
    }

    private func resolvedTimeUs(_ explicit: Int64?) -> Int64 {
        explicit ?? currentRecordingTimeUsProvider?() ?? 0
    }

    func rebuildDocument(preservingProgress: Bool = false) {
        let previousIndex = currentSentenceIndex
        document = ScriptDocument.parse(markdown: rawMarkdown, mode: mode)
        alignmentEngine = PrompterAlignmentEngine(document: document, startTimeUs: 0)
        if preservingProgress, !document.sentences.isEmpty {
            let clamped = min(max(0, previousIndex), document.sentences.count - 1)
            trackerState = alignmentEngine.jump(to: clamped, atUs: 0)
        } else {
            trackerState = alignmentEngine.state
        }
        lastMatchedAnchor = nil
    }

    func startSession(atUs startUs: Int64 = 0) {
        alignmentEngine = PrompterAlignmentEngine(document: document, startTimeUs: startUs)
        trackerState = alignmentEngine.state
        lastMatchedAnchor = nil
    }

    func resetSpeechStream() {
        alignmentEngine.resetSpeechStream()
    }

    func handleSpokenTranscript(_ text: String, atUs timeUs: Int64) {
        guard mode != .autoScroll else { return }
        let update = alignmentEngine.processSpokenSegment(text, atUs: timeUs)
        trackerState = update.state
        if let anchor = update.matchedAnchor {
            lastMatchedAnchor = anchor
        }
    }

    func handleCumulativeSpokenTranscript(_ fullText: String, atUs timeUs: Int64) {
        guard mode != .autoScroll else { return }
        let update = alignmentEngine.processCumulativeTranscript(fullText, atUs: timeUs)
        trackerState = update.state
        if let anchor = update.matchedAnchor {
            lastMatchedAnchor = anchor
        }
    }

    func advanceSentence(atUs timeUs: Int64? = nil) {
        let target = min(max(0, document.sentences.count - 1), currentSentenceIndex + 1)
        trackerState = alignmentEngine.jump(to: target, atUs: resolvedTimeUs(timeUs))
    }

    func previousSentence(atUs timeUs: Int64? = nil) {
        let target = max(0, currentSentenceIndex - 1)
        trackerState = alignmentEngine.jump(to: target, atUs: resolvedTimeUs(timeUs))
    }

    func toggleManualPause(atUs timeUs: Int64? = nil) {
        let effectiveUs = resolvedTimeUs(timeUs)
        if case .manualPaused = trackerState {
            trackerState = alignmentEngine.setManualPaused(false, atUs: effectiveUs)
        } else {
            trackerState = alignmentEngine.setManualPaused(true, atUs: effectiveUs)
        }
    }

    func setSpeechListeningActive(_ active: Bool) {
        speechListeningActive = active
    }

    func finishSession(atUs endUs: Int64) -> (script: ScriptDocument, telemetry: PrompterTelemetry) {
        let telemetry = alignmentEngine.finish(atUs: endUs)
        speechListeningActive = false
        return (document, telemetry)
    }
}
