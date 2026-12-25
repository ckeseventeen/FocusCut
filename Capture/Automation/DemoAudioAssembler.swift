import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

public enum DemoAudioError: Error, LocalizedError, Sendable {
    case synthesisFailed(String)
    case avatarGenerationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .synthesisFailed(let msg):
            return "旁白语音合成失败：\(msg)"
        case .avatarGenerationFailed(let msg):
            return "外部数字人视频生成失败：\(msg)"
        }
    }
}

/// 分步旁白合成与外部数字人命令行钩子执行器。
public enum DemoAudioAssembler {

    public struct SynthesizedStepAudio: Sendable {
        public let stepIndex: Int
        public let wave: PCMWaveFile
        public var durationUs: Int64 { wave.durationUs }
    }

    /// 预合成脚本中全部带 `narrate` 的步骤音频（录前离线完成，录制期零等待）。
    public static func synthesizeSteps(
        _ steps: [DemoStep],
        config: DemoVoiceoverConfig,
        workingDirectory: URL
    ) async throws -> [Int: SynthesizedStepAudio] {
        guard config.provider == .macosSay || config.provider == .externalCommand else {
            return [:]
        }
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        var result: [Int: SynthesizedStepAudio] = [:]

        for (index, step) in steps.enumerated() {
            let text = (step.narrate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let wavURL = workingDirectory.appendingPathComponent(String(format: "step_%03d.wav", index))

            switch config.provider {
            case .macosSay:
                try synthesizeWithMacOSSay(
                    text: text,
                    voice: config.voice,
                    rate: config.rate,
                    outputWavURL: wavURL
                )
            case .externalCommand:
                guard let template = config.commandTemplate, !template.isEmpty else {
                    throw DemoAudioError.synthesisFailed("未配置 voiceover.commandTemplate")
                }
                let rawOut = workingDirectory.appendingPathComponent(String(format: "step_%03d_raw.wav", index))
                let cmd = template
                    .replacingOccurrences(of: "{text}", with: shellQuote(text))
                    .replacingOccurrences(of: "{output}", with: shellQuote(rawOut.path))
                    .replacingOccurrences(of: "{voice}", with: shellQuote(config.voice ?? ""))
                    .replacingOccurrences(of: "{language}", with: shellQuote(config.language))
                try runShellCommand(cmd, failureBuilder: DemoAudioError.synthesisFailed)
                guard FileManager.default.fileExists(atPath: rawOut.path) else {
                    throw DemoAudioError.synthesisFailed("外部 TTS 未产出文件：\(rawOut.path)")
                }
                guard try await MediaAudioExtractor.extractIfPresent(from: rawOut, to: wavURL) != nil else {
                    throw DemoAudioError.synthesisFailed("无法解码外部 TTS 音频：\(rawOut.path)")
                }
            case .none, .audioFile:
                continue
            }

            let data = try Data(contentsOf: wavURL)
            let wave = try PCMWaveFile(data: data)
            result[index] = SynthesizedStepAudio(stepIndex: index, wave: wave)
        }
        return result
    }

    /// 调用外部数字人生成命令，把完整配音 WAV 转为对口型小窗视频。
    public static func generateExternalAvatarVideo(
        template: String,
        audioURL: URL,
        projectRoot: URL,
        outputVideoURL: URL
    ) throws -> URL {
        let cmd = template
            .replacingOccurrences(of: "{audio}", with: shellQuote(audioURL.path))
            .replacingOccurrences(of: "{output}", with: shellQuote(outputVideoURL.path))
            .replacingOccurrences(of: "{project}", with: shellQuote(projectRoot.path))
        try runShellCommand(cmd, failureBuilder: DemoAudioError.avatarGenerationFailed)
        guard FileManager.default.fileExists(atPath: outputVideoURL.path) else {
            throw DemoAudioError.avatarGenerationFailed("外部命令执行成功但未找到输出视频：\(outputVideoURL.path)")
        }
        return outputVideoURL
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func synthesizeWithMacOSSay(
        text: String,
        voice: String?,
        rate: Int?,
        outputWavURL: URL
    ) throws {
        let aiffURL = outputWavURL.deletingPathExtension().appendingPathExtension("aiff")
        defer { try? FileManager.default.removeItem(at: aiffURL) }

        var sayArgs: [String] = []
        if let voice, !voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sayArgs += ["-v", voice]
        }
        if let rate, rate >= 80, rate <= 450 {
            sayArgs += ["-r", String(rate)]
        }
        sayArgs += ["-o", aiffURL.path, text]

        let sayProc = Process()
        sayProc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        sayProc.arguments = sayArgs
        let errPipe = Pipe()
        sayProc.standardError = errPipe
        try sayProc.run()
        sayProc.waitUntilExit()
        guard sayProc.terminationStatus == 0 else {
            let err = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw DemoAudioError.synthesisFailed("macOS say 失败：\(err)")
        }

        let conv = Process()
        conv.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        conv.arguments = ["-f", "WAVE", "-d", "LEI24@\(AppConstants.defaultAudioSampleRate)", "-c", "1", aiffURL.path, outputWavURL.path]
        let convErr = Pipe()
        conv.standardError = convErr
        try conv.run()
        conv.waitUntilExit()
        guard conv.terminationStatus == 0 else {
            let err = String(decoding: convErr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw DemoAudioError.synthesisFailed("afconvert 转 48kHz WAV 失败：\(err)")
        }
    }

    private static func runShellCommand(
        _ command: String,
        failureBuilder: (String) -> Error
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", command]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let err = String(decoding: errData, as: UTF8.self)
            throw failureBuilder("退出码 \(proc.terminationStatus)：\(err)")
        }
    }
}
