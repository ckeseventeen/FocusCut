import Foundation

/// 导出面板的状态（支持输出规格、保存位置另存为、进度与失败重试）。
@MainActor
@Observable
final class ExportModel {

    enum Spec: String, CaseIterable, Identifiable, Equatable {
        case hd1080
        case uhd4k60
        case vertical3x4
        case wav
        case gif
        case fcpxml
        case srt

        var id: String { rawValue }

        var title: String {
            switch self {
            case .hd1080: return "1080p 60fps"
            case .uhd4k60: return "4K 60fps"
            case .vertical3x4: return "3:4 竖版"
            case .wav: return "纯净音频 WAV"
            case .gif: return "GIF 动图"
            case .fcpxml: return "FCPXML"
            case .srt: return "SRT 字幕"
            }
        }

        var detail: String {
            switch self {
            case .hd1080: return "1920 × 1080 · 60fps · H.264"
            case .uhd4k60: return "3840 × 2160 · 60fps · HEVC"
            case .vertical3x4: return "1080 × 1440 · 小红书 / 抖音"
            case .wav: return "48kHz 24-bit · 纯口播 / 数字人配音"
            case .gif: return "960px · 15fps · 循环"
            case .fcpxml: return "FCP / DaVinci 时间线"
            case .srt: return "成片时间轴 · 标准 .srt"
            }
        }

        var fileExtension: String {
            switch self {
            case .hd1080, .uhd4k60, .vertical3x4: return "mp4"
            case .wav: return "wav"
            case .gif: return "gif"
            case .fcpxml: return "fcpxml"
            case .srt: return "srt"
            }
        }
    }

    enum Phase: Equatable {
        case idle
        case running(doneUs: Int64, totalUs: Int64, remainingUs: Int64)
        case failed(String)
        case finished
    }

    private(set) var timelineDurationUs: Int64
    var spec: Spec = .hd1080 {
        didSet {
            guard spec != oldValue, !isRunning else { return }
            if phase != .idle {
                phase = .idle
                outputFileURL = nil
            }
            if let current = destinationURL {
                destinationURL = current.deletingPathExtension().appendingPathExtension(spec.fileExtension)
            }
        }
    }
    var destinationURL: URL?
    var normalizeLoudness: Bool = true
    private(set) var phase: Phase = .idle
    private(set) var outputFileURL: URL?

    var onStartExport: ((Spec) -> Void)?
    var onCancelExport: (() -> Void)?
    var onRevealOutput: ((URL) -> Void)?
    var onChooseDestination: ((Spec) -> Void)?

    init(timelineDurationUs: Int64, destinationURL: URL? = nil) {
        self.timelineDurationUs = timelineDurationUs
        self.destinationURL = destinationURL
    }

    var supportsAudioLoudness: Bool {
        spec == .hd1080 || spec == .uhd4k60 || spec == .vertical3x4 || spec == .wav
    }

    var estimatedBytes: Int64 {
        SkeletonPlaceholders.estimatedExportBytes(spec: spec, durationUs: timelineDurationUs)
    }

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

    var destinationDisplayPath: String {
        guard let destinationURL else { return "工程包 derived 目录" }
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        if let desktop, destinationURL.deletingLastPathComponent().standardizedFileURL == desktop.standardizedFileURL {
            return "桌面 / \(destinationURL.lastPathComponent)"
        }
        return destinationURL.lastPathComponent
    }

    func updateTimelineDuration(_ us: Int64) {
        let clamped = max(0, us)
        guard clamped != timelineDurationUs else { return }
        timelineDurationUs = clamped
    }

    func chooseDestination() {
        guard !isRunning else { return }
        onChooseDestination?(spec)
    }

    func updateDestinationURL(_ url: URL) {
        destinationURL = url
    }

    func start() {
        guard !isRunning else { return }
        outputFileURL = nil
        phase = .running(doneUs: 0, totalUs: timelineDurationUs, remainingUs: timelineDurationUs)
        onStartExport?(spec)
    }

    func cancel() {
        guard isRunning else { return }
        onCancelExport?()
        phase = .idle
    }

    func retry() { start() }

    func revealOutput() {
        guard let outputFileURL else { return }
        onRevealOutput?(outputFileURL)
    }

    func updateProgress(doneUs: Int64, remainingUs: Int64) {
        guard isRunning else { return }
        phase = .running(
            doneUs: min(max(0, doneUs), timelineDurationUs),
            totalUs: timelineDurationUs,
            remainingUs: max(0, remainingUs)
        )
    }

    func markFailed(reason: String) { phase = .failed(reason) }

    func markFinished(outputURL: URL? = nil) {
        outputFileURL = outputURL
        phase = .finished
    }
}
