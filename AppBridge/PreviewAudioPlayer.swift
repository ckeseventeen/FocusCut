import Foundation
import AVFoundation
import CoreMedia
import os

/// 剪辑台双轨预览音频播放器：同时播放麦克风人声与系统/视频原声，并按 `startOffsetUs` 与样式音量精确对齐。
///
/// 音频文件（`.wav`）使用 `AVAudioPlayer`，视频容器原声（`.mov`/`.mp4`）回退 `AVPlayer`；
/// 仅只读读取 `media/` 原始文件（D4），不写入任何磁盘产物。
@MainActor
final class PreviewAudioPlayer {

    private static let logger = Logger(subsystem: "local.focuscut.app", category: "PreviewAudioPlayer")
    private static let resyncThresholdUs: Int64 = 35_000

    private var micPlayer: AVAudioPlayer?
    private var micOffsetUs: Int64 = 0
    private var micPath: String?

    private var sysPlayer: AVAudioPlayer?
    private var sysVideoPlayer: AVPlayer?
    private var sysVideoDurationUs: Int64 = 0
    private var sysOffsetUs: Int64 = 0
    private var sysPath: String?

    private var isUserPlaying: Bool = false
    private var playGeneration: UInt64 = 0
    private var isSysVideoSeeking: Bool = false
    private var lastAppliedMix: (micVol: Float, sysVol: Float, sysMuted: Bool)?

    /// 计算轨道在给定源时间 `sourceUs` 下应处的媒体偏移微秒；若早于起录偏移或已播完则返回 `nil`。
    static func mediaTimeUs(forSourceUs sourceUs: Int64, offsetUs: Int64, durationUs: Int64) -> Int64? {
        let relative = sourceUs - offsetUs
        guard relative >= 0 else { return nil }
        if durationUs > 0 && relative >= durationUs {
            return nil
        }
        return relative
    }

    func load(package: ProjectPackage?, project: Project?, style: Style? = nil, globalMuted: Bool = false) {
        guard let package, let project else {
            unload()
            return
        }

        let micTrack = project.tracks.first { $0.type == .microphone }
        let sysTrack = Self.resolveSystemAudioTrack(in: project, micTrack: micTrack, package: package)

        let nextMicPath = micTrack.map { package.trackURL($0).path }
        let nextSysPath = sysTrack.map { package.trackURL($0).path }

        if nextMicPath != micPath || nextSysPath != sysPath {
            unload()
            if let micTrack, let path = nextMicPath, FileManager.default.fileExists(atPath: path) {
                if let player = makePlayer(at: URL(fileURLWithPath: path), label: "人声轨") {
                    micPlayer = player
                    micPath = path
                    micOffsetUs = micTrack.startOffsetUs
                }
            }
            if let sysTrack, let path = nextSysPath, FileManager.default.fileExists(atPath: path) {
                let url = URL(fileURLWithPath: path)
                if MediaTrackImageLoader.isVideoTrack(sysTrack) {
                    let player = AVPlayer(url: url)
                    player.automaticallyWaitsToMinimizeStalling = false
                    sysVideoPlayer = player
                    sysVideoDurationUs = project.sourceDurationUs
                    sysPath = path
                    sysOffsetUs = sysTrack.startOffsetUs
                } else if let player = makePlayer(at: url, label: "系统音轨") {
                    sysPlayer = player
                    sysPath = path
                    sysOffsetUs = sysTrack.startOffsetUs
                }
            }
            lastAppliedMix = nil
        } else {
            micOffsetUs = micTrack?.startOffsetUs ?? 0
            sysOffsetUs = sysTrack?.startOffsetUs ?? 0
        }

        if let style {
            updateMix(style: style, globalMuted: globalMuted)
        }
    }

    func updateMix(style: Style, globalMuted: Bool) {
        let micVol: Float = (globalMuted || style.micMuted) ? 0 : Float(min(max(0, style.micVolume), 1.5))
        let sysVol: Float = (globalMuted || style.systemAudioMuted) ? 0 : Float(min(max(0, style.systemAudioVolume), 1.5))
        let sysMuted = (globalMuted || style.systemAudioMuted)
        if let last = lastAppliedMix,
           last.micVol == micVol,
           last.sysVol == sysVol,
           last.sysMuted == sysMuted {
            return
        }
        micPlayer?.volume = micVol
        sysPlayer?.volume = sysVol
        sysVideoPlayer?.isMuted = sysMuted
        sysVideoPlayer?.volume = min(1.0, sysVol)
        lastAppliedMix = (micVol: micVol, sysVol: sysVol, sysMuted: sysMuted)
    }

    func unload() {
        isUserPlaying = false
        playGeneration &+= 1
        isSysVideoSeeking = false
        lastAppliedMix = nil

        micPlayer?.stop()
        micPlayer = nil
        micPath = nil
        micOffsetUs = 0

        sysPlayer?.stop()
        sysPlayer = nil
        sysVideoPlayer?.pause()
        sysVideoPlayer = nil
        sysVideoDurationUs = 0
        sysPath = nil
        sysOffsetUs = 0
    }

    var isPlaying: Bool {
        (micPlayer?.isPlaying ?? false)
            || (sysPlayer?.isPlaying ?? false)
            || ((sysVideoPlayer?.rate ?? 0) > 0)
    }

    func play(fromSourceUs sourceUs: Int64) {
        isUserPlaying = true
        playGeneration &+= 1
        isSysVideoSeeking = false
        let generation = playGeneration

        if let micPlayer {
            startOrPauseAudio(player: micPlayer, offsetUs: micOffsetUs, sourceUs: sourceUs)
        }
        if let sysPlayer {
            startOrPauseAudio(player: sysPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
        }
        if let sysVideoPlayer {
            startOrPauseVideo(player: sysVideoPlayer, offsetUs: sysOffsetUs, durationUs: sysVideoDurationUs, sourceUs: sourceUs, generation: generation)
        }
    }

    func pause() {
        isUserPlaying = false
        playGeneration &+= 1
        isSysVideoSeeking = false
        micPlayer?.pause()
        sysPlayer?.pause()
        sysVideoPlayer?.pause()
    }

    func sync(toSourceUs sourceUs: Int64) {
        guard isUserPlaying else { return }
        let generation = playGeneration
        if let micPlayer {
            syncAudio(player: micPlayer, offsetUs: micOffsetUs, sourceUs: sourceUs)
        }
        if let sysPlayer {
            syncAudio(player: sysPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
        }
        if let sysVideoPlayer {
            syncVideo(player: sysVideoPlayer, offsetUs: sysOffsetUs, durationUs: sysVideoDurationUs, sourceUs: sourceUs, generation: generation)
        }
    }

    private func startOrPauseAudio(player: AVAudioPlayer, offsetUs: Int64, sourceUs: Int64) {
        let durationUs = Int64((player.duration * 1_000_000).rounded())
        guard let mediaUs = Self.mediaTimeUs(forSourceUs: sourceUs, offsetUs: offsetUs, durationUs: durationUs) else {
            if player.isPlaying { player.pause() }
            return
        }
        player.currentTime = min(Double(mediaUs) / 1_000_000, max(0, player.duration))
        if !player.isPlaying { player.play() }
    }

    private func syncAudio(player: AVAudioPlayer, offsetUs: Int64, sourceUs: Int64) {
        let durationUs = Int64((player.duration * 1_000_000).rounded())
        guard let mediaUs = Self.mediaTimeUs(forSourceUs: sourceUs, offsetUs: offsetUs, durationUs: durationUs) else {
            if player.isPlaying { player.pause() }
            return
        }
        let currentUs = Int64((player.currentTime * 1_000_000).rounded())
        if !player.isPlaying || abs(currentUs - mediaUs) > Self.resyncThresholdUs {
            player.currentTime = min(Double(mediaUs) / 1_000_000, max(0, player.duration))
            if !player.isPlaying { player.play() }
        }
    }

    private func startOrPauseVideo(player: AVPlayer, offsetUs: Int64, durationUs: Int64, sourceUs: Int64, generation: UInt64) {
        guard let mediaUs = Self.mediaTimeUs(forSourceUs: sourceUs, offsetUs: offsetUs, durationUs: durationUs) else {
            player.pause()
            return
        }
        seekVideoAndPlay(player: player, mediaUs: mediaUs, generation: generation)
    }

    private func syncVideo(player: AVPlayer, offsetUs: Int64, durationUs: Int64, sourceUs: Int64, generation: UInt64) {
        guard let mediaUs = Self.mediaTimeUs(forSourceUs: sourceUs, offsetUs: offsetUs, durationUs: durationUs) else {
            if player.rate > 0 { player.pause() }
            isSysVideoSeeking = false
            return
        }
        guard !isSysVideoSeeking else { return }
        let currentSec = CMTimeGetSeconds(player.currentTime())
        let currentUs = currentSec.isFinite ? Int64((currentSec * 1_000_000).rounded()) : 0
        if player.rate == 0 || abs(currentUs - mediaUs) > Self.resyncThresholdUs {
            seekVideoAndPlay(player: player, mediaUs: mediaUs, generation: generation)
        }
    }

    private func seekVideoAndPlay(player: AVPlayer, mediaUs: Int64, generation: UInt64) {
        isSysVideoSeeking = true
        player.pause()
        let target = CMTime(seconds: Double(mediaUs) / 1_000_000, preferredTimescale: 600)
        let handler = Self.makeSeekCompletion { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.playGeneration == generation else { return }
                self.isSysVideoSeeking = false
                guard finished, self.isUserPlaying else { return }
                if let activeVideo = self.sysVideoPlayer, activeVideo.rate == 0 {
                    activeVideo.play()
                }
            }
        }
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: handler)
    }

    nonisolated private static func makeSeekCompletion(
        _ body: @escaping @Sendable (Bool) -> Void
    ) -> @Sendable (Bool) -> Void {
        body
    }

    private func makePlayer(at url: URL, label: String) -> AVAudioPlayer? {
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            return player
        } catch {
            Self.logger.error("预览\(label)载入失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func resolveSystemAudioTrack(in project: Project, micTrack: Track?, package: ProjectPackage) -> Track? {
        if let sysAudio = project.tracks.first(where: { $0.type == .systemAudio }) {
            return sysAudio
        }
        let alreadyExtractedPrimary = micTrack?.device == "视频原声"
        if alreadyExtractedPrimary { return nil }
        let visualTrack = project.tracks.first {
            ($0.type == .macScreen || $0.type == .iosScreen)
                && MediaTrackImageLoader.isVideoTrack($0)
        }
        if let visualTrack, FileManager.default.fileExists(atPath: package.trackURL(visualTrack).path) {
            return visualTrack
        }
        return nil
    }
}
