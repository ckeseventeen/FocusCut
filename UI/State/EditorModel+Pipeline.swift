import Foundation
import CoreGraphics

extension EditorModel {

    /// 计算当前播放头位置对应的平滑光标、点击波纹和键盘快捷键角标。
    func cursorState(atUs us: Int64) -> CursorState? {
        CursorSmoother.state(
            atUs: us,
            events: mouseEvents,
            precomputedSamples: smoothedCursorSamples
        )
    }

    func updatePreviewFrameImage(_ image: CGImage?) {
        setPreviewImageSilently(image)
    }

    func updateWaveformBins(_ bins: [Float]) {
        setWaveformBinsSilently(bins)
    }

    func replaceTranscript(_ updated: Transcript) {
        setTranscriptSilently(updated)
    }

    func replaceTimelineFromDisk(_ updated: Timeline) {
        recordExternalTimelineCommit(updated)
        dismissValidationErrors()
        onPlayheadOrStyleChanged?()
    }

    func reportPipelineError(_ message: String) {
        setPipelineMessageSilently(message)
    }

    func clearPipelineMessage() {
        setPipelineMessageSilently(nil)
    }

    // MARK: - 管线操作入口

    func requestTranscribe() {
        if let onRequestTranscribe {
            onRequestTranscribe()
        } else {
            startTranscribing()
        }
    }

    /// 一键去静音（先尝试通过桥接层落盘；若在骨架夹具模式则在内存执行，均走 EDLValidator）。
    func requestOfflineSilenceCut() {
        if let onRequestOfflineSilenceCut {
            onRequestOfflineSilenceCut()
        } else {
            applyOfflineSilenceCutInMemory()
        }
    }

    /// 本地一键脚本对齐粗剪（对照提词器脚本去 NG、纠术语、保护自由发挥区间）。
    func requestScriptRoughCut() {
        if let onRequestScriptRoughCut {
            onRequestScriptRoughCut()
        } else {
            setPipelineMessageSilently("当前为演示夹具，请先打开或录制带脚本的真实工程")
        }
    }

    /// 本地一键去口头禅（默认仅清理明确犹豫词与口吃重复，并保护操作重叠词）。
    func requestFillerCut() {
        if let onRequestFillerCut {
            onRequestFillerCut()
        } else {
            applyFillerCutInMemory()
        }
    }

    func applyFillerCutInMemory() {
        let suggestion = FillerWordDetector.buildRoughCutSuggestion(
            from: transcript,
            mouseEvents: mouseEvents
        )
        guard !suggestion.actions.isEmpty else {
            setPipelineMessageSilently(suggestion.summary)
            return
        }
        guard let result = try? RoughCutApplier.apply(
            suggestion,
            to: transcript,
            baseTimeline: timeline,
            sourceDurationUs: project.sourceDurationUs
        ) else {
            setPipelineMessageSilently("口头禅清理未通过 EDL 校验，原内容已保留")
            return
        }
        commit(result.timeline, style: nil)
        setPipelineMessageSilently(suggestion.summary)
    }

    func applyOfflineSilenceCutInMemory() {
        let silences = transcript.silences
        guard !silences.isEmpty else {
            setPipelineMessageSilently("当前文稿中暂无可自动裁切的静音段")
            return
        }
        let generated = AutoSilenceCutter.buildTimeline(
            sourceDurationUs: project.sourceDurationUs,
            silences: silences,
            words: transcript.words,
            minCutSilenceUs: AppConstants.autoCutMinSilenceUs
        )
        let keepRanges = generated.segments.filter { $0.status == .keep }.map(\.range)
        let preservedZooms = timeline.zooms.filter { z in keepRanges.contains { $0.contains(z.range) } }
        let finalTimeline = Timeline(
            schemaVersion: AppConstants.schemaVersion,
            segments: generated.segments,
            zooms: preservedZooms
        )
        commit(finalTimeline, style: nil)
    }

    /// 触发 LLM 粗剪前的隐私确认提示（D11：调用 LLM 前明确告知将上传文稿全文并允许取消）。
    func requestLLMRoughCutConsent() {
        isPendingLLMConsent = true
    }

    func cancelLLMRoughCut() {
        isPendingLLMConsent = false
    }

    func confirmLLMRoughCut() {
        isPendingLLMConsent = false
        onRequestLLMRoughCut?()
    }
}
