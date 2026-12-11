import Foundation

/// 剪辑台的状态。
///
/// 骨架阶段：数据来自夹具，但**编辑动作是真的**——每次改动都走 `EDLValidator`（D8 校验前置），
/// 校验不过就拒绝并把结构化错误显示出来，原状态保持不变。
/// 不落盘：W2 的 T-14 之后才接工程包读写。
@MainActor
@Observable
final class EditorModel {

    /// 文稿区的加载状态（ui.md §3 的空状态 / 加载中 / 出错）。
    enum LoadState: Equatable {
        /// 还没有转写。
        case empty
        /// 转写中：已转写时长 / 总时长。
        case transcribing(doneUs: Int64, totalUs: Int64)
        /// 可编辑。
        case ready
        /// 转写失败，附原因。
        case failed(String)
    }

    /// 撤销栈里的一份快照。
    ///
    /// 骨架阶段是**内存快照**；基于 `timeline.history/` 的落盘快照是 W5 的 T-27。
    struct Snapshot: Equatable {
        let timeline: Timeline
        let style: Style
    }

    /// 预览在某个时间点的缩放状态（骨架阶段的近似，弹簧插值由 T-03 落地后替换）。
    struct PreviewZoom: Equatable {
        let scale: Double
        let target: TargetPoint
    }

    let project: Project
    private(set) var timeline: Timeline
    private(set) var transcript: Transcript
    private(set) var style: Style
    private(set) var loadState: LoadState

    /// 播放头（源时间，微秒）。写入时钳制到 `[0, sourceDurationUs]`。
    var playheadUs: Int64 {
        get { storedPlayheadUs }
        set { storedPlayheadUs = min(max(0, newValue), project.sourceDurationUs) }
    }

    /// 划选的词（按 `transcript.words` 下标，左闭右开）。
    private(set) var selectedWordRange: Range<Int>?
    /// 最近一次被拒的编辑产生的校验错误；通过后清空。
    private(set) var validationErrors: [EDLValidationError] = []

    private var storedPlayheadUs: Int64 = 0
    private var selectionAnchor: Int?
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    init(project: Project, timeline: Timeline, transcript: Transcript, loadState: LoadState = .ready) {
        self.project = project
        self.timeline = timeline
        self.transcript = transcript
        self.style = project.style
        self.loadState = loadState
    }

    // MARK: - 派生状态

    var words: [Word] { transcript.words }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// 时间线总时长（微秒），由 segments 推导，不落盘（D3）。
    var timelineDurationUs: Int64 { timeline.timelineDurationUs }

    /// 播放头所在的段下标。
    var currentSegmentIndex: Int? {
        timeline.segments.firstIndex { $0.range.contains(playheadUs) }
    }

    /// 词所在的段下标。
    func segmentIndex(containingWordAt index: Int) -> Int? {
        guard words.indices.contains(index) else { return nil }
        return timeline.segments.firstIndex { $0.range.contains(words[index].startUs) }
    }

    /// 词是否落在被剪掉的段里（文稿区显示删除线）。
    func isWordCut(_ index: Int) -> Bool {
        guard let segmentIndex = segmentIndex(containingWordAt: index) else { return false }
        return timeline.segments[segmentIndex].status == .cut
    }

    /// 词是否在划选范围内。
    func isWordSelected(_ index: Int) -> Bool {
        selectedWordRange?.contains(index) ?? false
    }

    /// 词是否覆盖播放头。
    func isWordAtPlayhead(_ index: Int) -> Bool {
        guard words.indices.contains(index) else { return false }
        return words[index].range.contains(playheadUs)
    }

    /// 播放头所在段的布局；`cut` 段没有布局。
    var currentLayout: Layout? {
        guard let index = currentSegmentIndex else { return nil }
        return timeline.segments[index].layout
    }

    // MARK: - 选区与跳转

    /// 单击词：预览跳到该词对应的时间点（ui.md §2）。
    func jump(toWordAt index: Int) {
        select(wordAt: index, extend: false)
    }

    /// 选中词；`extend` 为真时从锚点扩展成连续区间（代替拖拽划选）。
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

    func clearSelection() {
        selectedWordRange = nil
        selectionAnchor = nil
    }

    // MARK: - 编辑

    /// 把划选的词所在的段标记为 cut（ui.md §2：删字即删画面）。
    ///
    /// 校验不过时（例如段里有一个缩放区间，剪掉后 zoom 无处可归）整笔改动被拒绝，
    /// 原状态不变，错误显示在文稿区顶部。
    func cutSelection() {
        guard let range = selectedWordRange else { return }
        let targets = Set(range.compactMap { segmentIndex(containingWordAt: $0) })
        guard !targets.isEmpty else { return }

        applyEdit { timeline in
            for index in targets {
                timeline.segments[index].status = .cut
                timeline.segments[index].layout = nil
            }
        }
    }

    /// 恢复一个被剪掉的段（ui.md §2：单击灰色删除线的文字）。
    func restore(segmentID: String) {
        applyEdit { timeline in
            guard let index = timeline.segments.firstIndex(where: { $0.id == segmentID }) else { return }
            timeline.segments[index].status = .keep
            if timeline.segments[index].layout == nil {
                timeline.segments[index].layout = .macWithPip
            }
            if timeline.segments[index].audioFadeUs == nil {
                timeline.segments[index].audioFadeUs = AppConstants.audioCrossfadeUs
            }
        }
    }

    /// 切换段的画面布局（ui.md §2：点时间条上的布局点）。
    func toggleLayout(segmentID: String) {
        applyEdit { timeline in
            guard let index = timeline.segments.firstIndex(where: { $0.id == segmentID }),
                  timeline.segments[index].status == .keep else { return }
            let current = timeline.segments[index].layout ?? .macWithPip
            timeline.segments[index].layout = current == .macWithPip ? .iosShowcase : .macWithPip
        }
    }

    /// 拖动缩放块：把区间整体平移到新的起点，时长不变。
    ///
    /// 拖出所属 keep 段会被校验器拒绝——这正是 D8 要拦的情况。
    func nudgeZoom(id: String, toStartUs: Int64) {
        applyEdit { timeline in
            guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
            let duration = timeline.zooms[index].sourceEndUs - timeline.zooms[index].sourceStartUs
            let start = min(max(0, toStartUs), project.sourceDurationUs - duration)
            timeline.zooms[index].sourceStartUs = start
            timeline.zooms[index].sourceEndUs = start + duration
        }
    }

    /// 调整缩放的目标点。
    func setZoomTarget(id: String, point: TargetPoint) {
        applyEdit { timeline in
            guard let index = timeline.zooms.firstIndex(where: { $0.id == id }) else { return }
            timeline.zooms[index].targetPoint = TargetPoint(
                x: min(max(SchemaLimits.targetPointMin, point.x), SchemaLimits.targetPointMax),
                y: min(max(SchemaLimits.targetPointMin, point.y), SchemaLimits.targetPointMax)
            )
        }
    }

    /// 改样式：壁纸、圆角、人像模式、套壳开关（ui.md §2：预览实时更新）。
    func updateStyle(_ transform: (inout Style) -> Void) {
        applyEdit(style: transform)
    }

    // MARK: - 转写状态

    /// 开始转写（ui.md §3「空状态」的主操作）。
    func startTranscribing() {
        loadState = .transcribing(doneUs: 0, totalUs: project.sourceDurationUs)
    }

    /// 取消转写，回到空状态。
    func cancelTranscribing() {
        loadState = .empty
    }

    /// 转写层写入进度（W3 的 T-19 调用）。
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

    // MARK: - 撤销 / 重做

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(Snapshot(timeline: timeline, style: style))
        timeline = snapshot.timeline
        style = snapshot.style
        validationErrors = []
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(Snapshot(timeline: timeline, style: style))
        timeline = snapshot.timeline
        style = snapshot.style
        validationErrors = []
    }

    /// 丢弃校验错误提示。
    func dismissValidationErrors() {
        validationErrors = []
    }

    // MARK: - 预览缩放（骨架近似）

    /// 播放头处的缩放倍数与目标点。
    ///
    /// 骨架阶段用 smoothstep 近似推入推出；T-03 的弹簧插值落地后替换这里。
    func previewZoom(atUs us: Int64) -> PreviewZoom {
        let resting = PreviewZoom(scale: AppConstants.zoomMinScale, target: TargetPoint(x: 0.5, y: 0.5))
        guard let zoom = timeline.zooms.first(where: { $0.range.contains(us) }) else { return resting }

        let into = us - zoom.sourceStartUs
        let outOf = zoom.sourceEndUs - us
        let edge = min(into, outOf)
        let factor = min(1, Double(max(0, edge)) / Double(AppConstants.zoomTransitionUs))
        let eased = factor * factor * (3 - 2 * factor)

        return PreviewZoom(
            scale: AppConstants.zoomMinScale + (zoom.scale - AppConstants.zoomMinScale) * eased,
            target: TargetPoint(
                x: 0.5 + (zoom.targetPoint.x - 0.5) * eased,
                y: 0.5 + (zoom.targetPoint.y - 0.5) * eased
            )
        )
    }

    // MARK: - 私有

    /// 编辑时间线：先在候选副本上改，再校验，通过才提交并压撤销栈（D8）。
    private func applyEdit(timeline transform: (inout Timeline) -> Void) {
        var candidate = timeline
        transform(&candidate)
        commit(candidate, style: nil)
    }

    /// 编辑样式：样式不进 `timeline.json`，不需要校验，但同样进撤销栈。
    private func applyEdit(style transform: (inout Style) -> Void) {
        var candidate = style
        transform(&candidate)
        commit(timeline, style: candidate)
    }

    /// 提交一笔改动。校验不过时整笔丢弃，原状态不变（D8）。
    private func commit(_ candidateTimeline: Timeline, style candidateStyle: Style?) {
        let result = EDLValidator.validate(
            timeline: candidateTimeline,
            sourceDurationUs: project.sourceDurationUs
        )
        guard result.isValid else {
            validationErrors = result.errors
            return
        }

        undoStack.append(Snapshot(timeline: timeline, style: style))
        redoStack.removeAll()
        timeline = candidateTimeline
        if let candidateStyle {
            style = candidateStyle
        }
        validationErrors = []
    }
}
