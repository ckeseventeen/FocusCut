import Foundation

/// 导出面板的状态（ui.md §2「导出面板」）。
///
/// 骨架阶段：状态流转是真的，导出本身不接——真实导出由 W2 的 T-14 落地。
@MainActor
@Observable
final class ExportModel {

    /// 导出规格。
    enum Spec: String, CaseIterable, Identifiable, Equatable {
        case hd1080
        case uhd4k60

        var id: String { rawValue }

        var title: String {
            switch self {
            case .hd1080: return "1080p"
            case .uhd4k60: return "4K 60fps"
            }
        }

        var detail: String {
            switch self {
            case .hd1080: return "1920 × 1080 · 30fps · H.264"
            case .uhd4k60: return "3840 × 2160 · 60fps · HEVC"
            }
        }
    }

    /// 导出阶段。
    enum Phase: Equatable {
        /// 还没开始。
        case idle
        /// 导出中：已完成 / 总量 / 预计剩余（都是微秒）。
        case running(doneUs: Int64, totalUs: Int64, remainingUs: Int64)
        /// 失败，附原因；可重试。
        case failed(String)
        /// 完成。
        case finished
    }

    /// 时间线时长（微秒），导出总量由它决定。
    let timelineDurationUs: Int64

    var spec: Spec = .hd1080
    private(set) var phase: Phase = .idle

    init(timelineDurationUs: Int64) {
        self.timelineDurationUs = timelineDurationUs
    }

    /// 预计文件大小（字节）。骨架阶段是占位公式，T-14 实测后替换。
    var estimatedBytes: Int64 {
        SkeletonPlaceholders.estimatedExportBytes(spec: spec, durationUs: timelineDurationUs)
    }

    /// 进度比例 `0...1`，只用于画进度条，不代表时间。
    var progress: Double {
        guard case .running(let doneUs, let totalUs, _) = phase, totalUs > 0 else {
            return phase == .finished ? 1 : 0
        }
        return min(1, Double(doneUs) / Double(totalUs))
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    func start() {
        phase = .running(doneUs: 0, totalUs: timelineDurationUs, remainingUs: timelineDurationUs)
    }

    func cancel() {
        guard isRunning else { return }
        phase = .idle
    }

    /// 失败后重试（ui.md §2：导出失败显示原因和「重试」）。
    func retry() {
        start()
    }

    /// 导出层写入进度（W2 的 T-14 调用）。
    func updateProgress(doneUs: Int64, remainingUs: Int64) {
        guard isRunning else { return }
        phase = .running(
            doneUs: min(max(0, doneUs), timelineDurationUs),
            totalUs: timelineDurationUs,
            remainingUs: max(0, remainingUs)
        )
    }

    /// 导出层报告失败。
    func markFailed(reason: String) {
        phase = .failed(reason)
    }

    /// 导出层报告完成。
    func markFinished() {
        phase = .finished
    }
}
