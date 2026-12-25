import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 导出音频混音与自动闪避管线（从 `VideoExporter` 独立拆分以保持单文件 ≤ 400 行）。
enum ExportAudioMixer {

    static func prepareProcessedAudio(
        package: ProjectPackage,
        project: Project,
        timeline: Timeline,
        normalizeLoudness: Bool
    ) async throws -> PCMWaveFile? {
        var micSources: [AudioCrossfadeRenderer.Source] = []
        var bgSources: [AudioCrossfadeRenderer.Source] = []
        let micGain = project.style.micMuted ? 0.0 : max(0.0, project.style.micVolume)
        let sysGain = project.style.systemAudioMuted ? 0.0 : max(0.0, project.style.systemAudioVolume)

        let audioTracks = project.tracks.filter { $0.type == .microphone || $0.type == .systemAudio }
        for track in audioTracks {
            let gain = track.type == .microphone ? micGain : sysGain
            guard gain > 0.001 else { continue }
            let url = package.trackURL(track)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw VideoExportError.cannotCreateWriter("缺少声明的音频轨文件：\(track.file)")
            }
            let wave: PCMWaveFile?
            if track.file.lowercased().hasSuffix(".wav") {
                wave = try package.loadWave(for: track)
            } else {
                wave = try await AudioTrackDecoder.decode(from: url)
            }
            if let wave {
                let src = AudioCrossfadeRenderer.Source(wave: wave, startOffsetUs: track.startOffsetUs, gain: gain)
                if track.type == .microphone { micSources.append(src) } else { bgSources.append(src) }
            }
        }

        let extractedPrimaryAudio = project.tracks.contains {
            $0.type == .microphone && $0.device == "视频原声"
        }
        let primaryVisualType = [TrackType.macScreen, .iosScreen, .camera]
            .first { type in project.tracks.contains { $0.type == type && MediaTrackImageLoader.isVideoTrack($0) } }
        if sysGain > 0.001 {
            for track in project.tracks where
                [.macScreen, .iosScreen, .camera].contains(track.type)
                    && MediaTrackImageLoader.isVideoTrack(track)
            {
                if extractedPrimaryAudio && track.type == primaryVisualType { continue }
                let url = package.trackURL(track)
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw VideoExportError.cannotCreateWriter("缺少声明的视频轨文件：\(track.file)")
                }
                if let wave = try await AudioTrackDecoder.decode(from: url) {
                    bgSources.append(.init(wave: wave, startOffsetUs: track.startOffsetUs, gain: sysGain))
                }
            }
        }

        let allSources = micSources + bgSources
        guard !allSources.isEmpty else { return nil }

        let rendered: PCMWaveFile
        if project.style.autoDuckBgmEnabled, !micSources.isEmpty, !bgSources.isEmpty {
            let speechWave = AudioCrossfadeRenderer.render(timeline: timeline, sources: micSources)
            let rawBgWave = AudioCrossfadeRenderer.render(timeline: timeline, sources: bgSources)
            let duckedBg = AudioDuckingMixer.duck(background: rawBgWave, againstSpeech: speechWave)
            rendered = sumEqualLengthWaves(speechWave, duckedBg)
        } else {
            rendered = AudioCrossfadeRenderer.render(timeline: timeline, sources: allSources)
        }

        return normalizeLoudness ? AudioLoudnessNormalizer.normalize(rendered).wave : rendered
    }

    private static func sumEqualLengthWaves(_ a: PCMWaveFile, _ b: PCMWaveFile) -> PCMWaveFile {
        let frames = max(a.frameCount, b.frameCount)
        let channels = max(a.channels, b.channels)
        var out = [Int32](repeating: 0, count: frames * channels)
        for f in 0..<frames {
            for c in 0..<channels {
                let sa = f < a.frameCount ? Double(a.samples[f * a.channels + min(c, a.channels - 1)]) : 0.0
                let sb = f < b.frameCount ? Double(b.samples[f * b.channels + min(c, b.channels - 1)]) : 0.0
                out[f * channels + c] = Int32(max(-8_388_608.0, min(8_388_607.0, (sa + sb).rounded())))
            }
        }
        return PCMWaveFile(sampleRate: a.sampleRate, channels: channels, bitsPerSample: a.bitsPerSample, samples: out)
    }
}
