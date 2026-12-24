import Foundation
import CoreGraphics

/// 剪辑台的状态（ui.md §1-§3 + D5 / D8）。
@MainActor
@Observable
final class EditorModel {

    enum LoadState: Equatable {
        case empty
        case transcribing(doneUs: Int64, totalUs: Int64)
        case ready
        case failed(String)
    }

    struct Snapshot: Equatable {
        let timeline: Timeline
        let style: Style
    }

    enum UndoRecord: Equatable {
        case memory(Snapshot)
        case timelineDisk
        case styleDisk(before: Style, after: Style)
    }

    struct PreviewZoom: Equatable {
        let scale: Double
        let target: TargetPoint
    }

    let project: Project
    let package: ProjectPackage?
    let snapshotStore: TimelineSnapshotStore?

    var timeline: Timeline
    private(set) var transcript: Transcript
    var style: Style
    private(set) var loadState: LoadState
    private(set) var mouseEvents: [MouseEvent]
    private(set) var smoothedCursorSamples: [CursorSample]
    private(set) var previewFrameImage: CGImage?
    var pipelineMessage: String?
    var isPendingLLMConsent: Bool = false
    var isAudioMuted: Bool = false
    private(set) var waveformBins: [Float] = []
    var selectedZoomID: String?
    var isPickingZoomTarget: Bool = false

    var onRequestTranscribe: (() -> Void)?
    var onCancelTranscribe: (() -> Void)?
    var onRequestOfflineSilenceCut: (() -> Void)?
    var onRequestScriptRoughCut: (() -> Void)?
    var onRequestFillerCut: (() -> Void)?
    var onRequestLLMRoughCut: (() -> Void)?
    var onPlayheadOrStyleChanged: (() -> Void)?
    var onPlaybackChanged: ((Bool, Int64) -> Void)?
    var onAudioSync: ((Int64) -> Void)?
    var onToggleMute: ((Bool) -> Void)?
    var onMixChanged: ((Style, Bool) -> Void)?

    /// 播放头（源时间，微秒）。写入时钳制到 `[0, sourceDurationUs]`。
    var playheadUs: Int64 {
        get { storedPlayheadUs }
        set {
            let clamped = min(max(0, newValue), project.sourceDurationUs)
            if clamped != storedPlayheadUs {
                storedPlayheadUs = clamped
                onPlayheadOrStyleChanged?()
            }
        }
    }

    private(set) var selectedWordRange: Range<Int>?
    var validationErrors: [EDLValidationError] = []

    private var storedPlayheadUs: Int64 = 0
    private var selectionAnchor: Int?
    var undoJournal: [UndoRecord] = []
    var redoJournal: [UndoRecord] = []

    init(
        project: Project,
        timeline: Timeline,
        transcript: Transcript,
        loadState: LoadState = .ready,
        package: ProjectPackage? = nil,
        mouseEvents: [MouseEvent] = SampleSpec.mouseEvents
    ) {
        self.project = project
        self.package = package
        let store = package.map { TimelineSnapshotStore(package: $0) }
        self.snapshotStore = store
        self.timeline = timeline
        self.transcript = transcript
        self.style = project.style
        self.loadState = loadState
        self.mouseEvents = mouseEvents
        self.smoothedCursorSamples = CursorSmoother.smoothedSamples(from: mouseEvents)
        if let store, let diskCount = try? store.listSnapshots().count, diskCount > 0 {
            self.undoJournal = Array(repeating: .timelineDisk, count: diskCount)
        }
    }

    // MARK: - 派生状态

    var words: [Word] { transcript.words }
    var canUndo: Bool { !undoJournal.isEmpty }
    var canRedo: Bool { !redoJournal.isEmpty }
    var isRealProject: Bool { package != nil }

    func toggleAudioMute() {
        isAudioMuted.toggle()
        onToggleMute?(isAudioMuted)
    }

    var projectWithCurrentStyle: Project {
        var copy = project
        copy.style = style
        return copy
    }

    var timelineDurationUs: Int64 { timeline.timelineDurationUs }

    var projectTitle: String {
        if let name = package?.root.deletingPathExtension().lastPathComponent, !name.isEmpty {
            return name
        }
        return "负载均衡原理讲解"
    }

    var canvasBadgeText: String {
        let resolution = project.canvas.height >= 2160 ? "4K" : "\(project.canvas.height)p"
        return "\(resolution) · \(project.canvas.fps)fps"
    }

    var currentSegmentIndex: Int? {
        timeline.segments.firstIndex { $0.range.contains(playheadUs) }
    }

    func segmentIndex(containingWordAt index: Int) -> Int? {
        guard words.indices.contains(index) else { return nil }
        return timeline.segments.firstIndex { $0.range.contains(words[index].startUs) }
    }

    func isWordCut(_ index: Int) -> Bool {
        guard let segmentIndex = segmentIndex(containingWordAt: index) else { return false }
        return timeline.segments[segmentIndex].status == .cut
    }

    func isWordSelected(_ index: Int) -> Bool {
        selectedWordRange?.contains(index) ?? false
    }

    func isWordAtPlayhead(_ index: Int) -> Bool {
        guard words.indices.contains(index) else { return false }
        return words[index].range.contains(playheadUs)
    }

    var currentLayout: Layout? {
        guard let index = currentSegmentIndex else { return nil }
        return timeline.segments[index].layout
    }

    // MARK: - 选区与跳转

    func jump(toWordAt index: Int) {
        select(wordAt: index, extend: false)
    }

    func select(wordAt index: Int, extend: Bool) {
        guard words.indices.contains(index) else { return }
        if extend, let anchor = selectionAnchor {
            selectedWordRange = min(anchor, index)..<max(anchor, index) + 1
        } else {
            selectionAnchor = index
            selectedWordRange = index..<index + 1
        }
        playheadUs = words[index].startUs
    }

    func selectWordRange(from startIndex: Int, to endIndex: Int) {
        guard words.indices.contains(startIndex), words.indices.contains(endIndex) else { return }
        selectionAnchor = startIndex
        selectedWordRange = min(startIndex, endIndex)..<max(startIndex, endIndex) + 1
    }

    func clearSelection() {
        selectedWordRange = nil
        selectionAnchor = nil
    }

    var defaultLayout: Layout {
        let hasIOSOnly = project.tracks.contains { $0.type == .iosScreen }
            && !project.tracks.contains { $0.type == .macScreen }
        return hasIOSOnly ? .iosShowcase : .macWithPip
    }

    // MARK: - 编辑

    func cutSelection() {
        guard let range = selectedWordRange,
              range.lowerBound < range.upperBound,
              words.indices.contains(range.lowerBound),
              words.indices.contains(range.upperBound - 1) else { return }

        let suggestion = RoughCutSuggestion(
            actions: [.cutWordRange(
                startIndex: range.lowerBound,
                endIndex: range.upperBound - 1,
                reason: "文稿剪除"
            )],
            summary: "文稿剪除"
        )
        do {
            let (updatedTimeline, _) = try RoughCutApplier.apply(
                suggestion,
                to: transcript,
                baseTimeline: timeline,
                sourceDurationUs: project.sourceDurationUs,
                defaultLayout: defaultLayout
            )
            commit(updatedTimeline, style: nil)
            if validationErrors.isEmpty {
                clearSelection()
            }
        } catch LLMError.edlValidationFailed(let errs) {
            validationErrors = errs
        } catch {
            pipelineMessage = "剪除选中词失败：\(error.localizedDescription)"
        }
    }

    func restore(segmentID: String) {
        applyEdit { timeline in
            guard let index = timeline.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            timeline.segments[index].status = .keep
            if timeline.segments[index].layout == nil {
                timeline.segments[index].layout = defaultLayout
            }
            if timeline.segments[index].audioFadeUs == nil {
                timeline.segments[index].audioFadeUs = AppConstants.audioCrossfadeUs
            }
        }
    }

    func toggleLayout(segmentID: String) {
        applyEdit { timeline in
            guard let index = timeline.segments.firstIndex(where: { $0.id == segmentID }),
                  timeline.segments[index].status == .keep else { return }
            let current = timeline.segments[index].layout ?? defaultLayout
            timeline.segments[index].layout = current == .macWithPip ? .iosShowcase : .macWithPip
        }
    }

    func nudgeZoom(id: String, toStartUs: Int64) {
        applyEdit { timeline in
            clampAndMoveZoom(id: id, toStartUs: toStartUs, in: &timeline)
        }
    }

    func setZoomTarget(id: String, point: TargetPoint) {
        applyEdit { timeline in
            guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
            timeline.zooms[index].targetPoint = TargetPoint(
                x: min(max(SchemaLimits.targetPointMin, point.x), SchemaLimits.targetPointMax),
                y: min(max(SchemaLimits.targetPointMin, point.y), SchemaLimits.targetPointMax)
            )
        }
    }

    func previewNudgeZoom(id: String, toStartUs: Int64) {
        guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
        let oldStart = timeline.zooms[index].sourceStartUs
        clampAndMoveZoom(id: id, toStartUs: toStartUs, in: &timeline)
        if timeline.zooms[index].sourceStartUs != oldStart {
            onPlayheadOrStyleChanged?()
        }
    }

    private func clampAndMoveZoom(id: String, toStartUs: Int64, in timeline: inout Timeline) {
        guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
        let zoom = timeline.zooms[index]
        let duration = zoom.sourceEndUs - zoom.sourceStartUs
        let fittingKeeps = timeline.segments.filter {
            $0.status == .keep && $0.range.durationUs >= duration
        }
        let targetKeep = fittingKeeps.min(by: { lhs, rhs in
            distanceToKeep(toStartUs, duration: duration, keep: lhs.range)
                < distanceToKeep(toStartUs, duration: duration, keep: rhs.range)
        })
        let start: Int64
        if let keep = targetKeep?.range {
            start = min(max(keep.startUs, toStartUs), keep.endUs - duration)
        } else {
            start = min(max(0, toStartUs), max(0, project.sourceDurationUs - duration))
        }
        timeline.zooms[index].sourceStartUs = start
        timeline.zooms[index].sourceEndUs = start + duration
    }

    private func distanceToKeep(_ startUs: Int64, duration: Int64, keep: TimeRange) -> Int64 {
        let maxStart = keep.endUs - duration
        if startUs < keep.startUs { return keep.startUs - startUs }
        if startUs > maxStart { return startUs - maxStart }
        return 0
    }

    func commitZoomDrag(from originalTimeline: Timeline) {
        let finalTimeline = timeline
        guard finalTimeline != originalTimeline else { return }
        timeline = originalTimeline
        commit(finalTimeline, style: nil)
    }

    func previewStyle(_ transform: (inout Style) -> Void) {
        var candidate = style
        transform(&candidate)
        guard candidate != style else { return }
        style = candidate
        onPlayheadOrStyleChanged?()
        onMixChanged?(candidate, isAudioMuted)
    }

    func commitStyleDrag(from originalStyle: Style) {
        let finalStyle = style
        guard finalStyle != originalStyle else { return }
        style = originalStyle
        commit(timeline, style: finalStyle)
    }

    func updateStyle(_ transform: (inout Style) -> Void) {
        applyEdit(style: transform)
        onMixChanged?(style, isAudioMuted)
    }

    // MARK: - 转写状态

    func startTranscribing() {
        loadState = .transcribing(doneUs: 0, totalUs: project.sourceDurationUs)
    }

    func cancelTranscribing() {
        onCancelTranscribe?()
        loadState = .empty
    }

    func updateTranscribing(doneUs: Int64) {
        guard case .transcribing = loadState else { return }
        loadState = .transcribing(
            doneUs: min(max(0, doneUs), project.sourceDurationUs),
            totalUs: project.sourceDurationUs
        )
    }

    func failTranscribing(reason: String) {
        loadState = .failed(reason)
    }

    func finishTranscribing() {
        loadState = .ready
    }

    func dismissValidationErrors() {
        validationErrors = []
    }

    // MARK: - 物理弹簧缩放求值（T-03）

    func previewZoom(atUs us: Int64) -> PreviewZoom {
        let evaluated = ZoomEvaluator.evaluate(atUs: us, zooms: timeline.zooms)
        return PreviewZoom(scale: evaluated.scale, target: evaluated.target)
    }

    func setTimelineSilently(_ updated: Timeline) {
        timeline = updated
    }

    func setTranscriptSilently(_ updated: Transcript) {
        transcript = updated
    }

    func setPreviewImageSilently(_ image: CGImage?) {
        previewFrameImage = image
    }

    func setPipelineMessageSilently(_ message: String?) {
        pipelineMessage = message
    }

    func setWaveformBinsSilently(_ bins: [Float]) {
        waveformBins = bins
    }
}
