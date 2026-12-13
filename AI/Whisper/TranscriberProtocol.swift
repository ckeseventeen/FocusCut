import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 可选的转写引擎模式。
public enum TranscriptionEngine: String, CaseIterable, Codable, Sendable {
    case auto
    case appleOnDevice = "apple"
    case whisperCLI = "whisper"
    case silenceFallback = "silence"
}

/// 转写执行后的结构化摘要（供 CLI 输出 JSON 与 UI 状态更新）。
public struct TranscriptionSummary: Codable, Equatable, Sendable {
    public let engine: String
    public let model: String
    public let language: String
    public let wordCount: Int
    public let silenceCount: Int
    public let durationUs: Int64
    public let transcriptPath: String

    public init(
        engine: String,
        model: String,
        language: String,
        wordCount: Int,
        silenceCount: Int,
        durationUs: Int64,
        transcriptPath: String
    ) {
        self.engine = engine
        self.model = model
        self.language = language
        self.wordCount = wordCount
        self.silenceCount = silenceCount
        self.durationUs = durationUs
        self.transcriptPath = transcriptPath
    }
}

/// 转写异常。
public enum TranscriptionError: Error, Sendable, CustomStringConvertible {
    case missingMicrophoneTrack
    case missingAudioFile(String)
    case notAuthorized
    case onDeviceUnavailable
    case engineFailed(String)

    public var description: String {
        switch self {
        case .missingMicrophoneTrack:
            return "工程缺少麦克风轨道"
        case .missingAudioFile(let path):
            return "找不到音频文件：\(path)"
        case .notAuthorized:
            return "缺少语音识别权限（请在系统设置中授权，或改用 --engine silence）"
        case .onDeviceUnavailable:
            return "当前语言或系统暂不支持离线语音识别"
        case .engineFailed(let reason):
            return "转写执行失败：\(reason)"
        }
    }
}

/// 统一转写器协议。
public protocol AudioTranscriber: Sendable {
    func transcribe(
        package: ProjectPackage,
        language: String,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Transcript
}
