import Foundation
import AVFoundation
import CoreMedia
import os

/// 剪辑台双轨预览音频播放器：同时播放麦克风人声与系统/视频原声，并按样式独立响应音量与静音开关。
///
/// 音频文件（`.wav`）使用 `AVAudioPlayer`，视频容器原声（`.mov`/`.mp4`）回退 `AVPlayer`；
/// 仅只读读取 `media/` 原始文件（D4），不写入任何磁盘产物。
@MainActor
final class PreviewAudioPlayer {

    private static let logger = Logger(subsystem: "local.focuscut.app", category: "PreviewAudioPlayer")
    private static let resyncThresholdUs: Int64 = 150_000

    private var micPlayer: AVAudioPlayer?
    private var micOffsetUs: Int64 = 0
    private var micPath: String?

    private var sysPlayer: AVAudioPlayer?
    private var sysVideoPlayer: AVPlayer?
    private var sysOffsetUs: Int64 = 0
    private var sysPath: String?

    /// 载入工程的主麦克风轨与辅系统/视频原声轨（规避外部导入已提取「视频原声」造成的重复加载）。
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
                    sysVideoPlayer = AVPlayer(url: url)
                    sysPath = path
                    sysOffsetUs = sysTrack.startOffsetUs
                } else if let player = makePlayer(at: url, label: "系统音轨") {
                    sysPlayer = player
                    sysPath = path
                    sysOffsetUs = sysTrack.startOffsetUs
                }
            }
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
        micPlayer?.volume = micVol
        sysPlayer?.volume = sysVol
        sysVideoPlayer?.isMuted = (globalMuted || style.systemAudioMuted)
        sysVideoPlayer?.volume = min(1.0, sysVol)
    }

    func unload() {
        micPlayer?.stop()
        micPlayer = nil
        micPath = nil
        micOffsetUs = 0

        sysPlayer?.stop()
        sysPlayer = nil
        sysVideoPlayer?.pause()
        sysVideoPlayer = nil
        sysPath = nil
        sysOffsetUs = 0
    }

    var isPlaying: Bool {
        (micPlayer?.isPlaying ?? false)
            || (sysPlayer?.isPlaying ?? false)
            || ((sysVideoPlayer?.rate ?? 0) > 0)
    }

    func play(fromSourceUs sourceUs: Int64) {
        if let micPlayer {
            seek(player: micPlayer, offsetUs: micOffsetUs, sourceUs: sourceUs)
            if !micPlayer.isPlaying { micPlayer.play() }
        }
        if let sysPlayer {
            seek(player: sysPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
            if !sysPlayer.isPlaying { sysPlayer.play() }
        }
        if let sysVideoPlayer {
            seekVideo(player: sysVideoPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
            if sysVideoPlayer.rate == 0 { sysVideoPlayer.play() }
        }
    }

    func pause() {
        micPlayer?.pause()
        sysPlayer?.pause()
        sysVideoPlayer?.pause()
    }

    func sync(toSourceUs sourceUs: Int64) {
        syncPlayer(micPlayer, offsetUs: micOffsetUs, sourceUs: sourceUs)
        syncPlayer(sysPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
        if let sysVideoPlayer, sysVideoPlayer.rate > 0 {
            let mediaUs = sourceUs - sysOffsetUs
            let currentSec = CMTimeGetSeconds(sysVideoPlayer.currentTime())
            let currentUs = currentSec.isFinite ? Int64((currentSec * 1_000_000).rounded()) : 0
            if abs(currentUs - mediaUs) > Self.resyncThresholdUs {
                seekVideo(player: sysVideoPlayer, offsetUs: sysOffsetUs, sourceUs: sourceUs)
            }
        }
    }

    private func syncPlayer(_ player: AVAudioPlayer?, offsetUs: Int64, sourceUs: Int64) {
        guard let player, player.isPlaying else { return }
        let mediaUs = sourceUs - offsetUs
        let currentUs = Int64((player.currentTime * 1_000_000).rounded())
        if abs(currentUs - mediaUs) > Self.resyncThresholdUs {
            seek(player: player, offsetUs: offsetUs, sourceUs: sourceUs)
        }
    }

    private func seek(player: AVAudioPlayer, offsetUs: Int64, sourceUs: Int64) {
        let mediaUs = max(0, sourceUs - offsetUs)
        let seconds = Double(mediaUs) / 1_000_000
        player.currentTime = min(seconds, max(0, player.duration))
    }

    private func seekVideo(player: AVPlayer, offsetUs: Int64, sourceUs: Int64) {
        let mediaUs = max(0, sourceUs - offsetUs)
        let target = CMTime(seconds: Double(mediaUs) / 1_000_000, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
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
        // 导入视频时已将原声抽出为 device == "视频原声" 的 mic.wav，不重复叠放。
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
