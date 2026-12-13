import Foundation
import AVFoundation
import os

/// 剪辑台预览音频播放（播放麦克风/配音轨，跟随播放头并在跳过剪除段时自动重定位）。
///
/// 只读取 `media/` 原始音频，不写任何文件（D4）。
@MainActor
final class PreviewAudioPlayer {

    private static let logger = Logger(subsystem: "local.focuscut.app", category: "PreviewAudioPlayer")
    /// 播放头与音频时钟偏差超过该值时重新定位（微秒）。
    private static let resyncThresholdUs: Int64 = 150_000

    private var player: AVAudioPlayer?
    private var loadedPath: String?
    private var startOffsetUs: Int64 = 0

    /// 载入工程的音频轨；没有可播放音频时清空。
    func load(package: ProjectPackage?, project: Project?) {
        guard let package, let project,
              let track = project.tracks.first(where: { $0.type == .microphone })
                ?? project.tracks.first(where: { $0.type == .systemAudio }) else {
            unload()
            return
        }
        let url = package.trackURL(track)
        guard url.path != loadedPath else {
            startOffsetUs = track.startOffsetUs
            return
        }
        unload()
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let created = try AVAudioPlayer(contentsOf: url)
            created.prepareToPlay()
            player = created
            loadedPath = url.path
            startOffsetUs = track.startOffsetUs
        } catch {
            Self.logger.error("预览音频载入失败：\(error.localizedDescription, privacy: .public)")
            player = nil
            loadedPath = nil
        }
    }

    func unload() {
        player?.stop()
        player = nil
        loadedPath = nil
        startOffsetUs = 0
    }

    var isPlaying: Bool { player?.isPlaying ?? false }

    /// 从给定源时间开始播放。
    func play(fromSourceUs sourceUs: Int64) {
        guard let player else { return }
        seek(player: player, sourceUs: sourceUs)
        if !player.isPlaying {
            player.play()
        }
    }

    func pause() {
        player?.pause()
    }

    /// 播放中播放头变化时调用：偏差过大（剪除段跳转、手动拖动）则重新定位。
    func sync(toSourceUs sourceUs: Int64) {
        guard let player, player.isPlaying else { return }
        let mediaUs = sourceUs - startOffsetUs
        let currentUs = Int64((player.currentTime * 1_000_000).rounded())
        if abs(currentUs - mediaUs) > Self.resyncThresholdUs {
            seek(player: player, sourceUs: sourceUs)
        }
    }

    private func seek(player: AVAudioPlayer, sourceUs: Int64) {
        let mediaUs = max(0, sourceUs - startOffsetUs)
        let seconds = Double(mediaUs) / 1_000_000
        player.currentTime = min(seconds, max(0, player.duration))
    }
}
