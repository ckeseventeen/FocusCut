import Foundation
import FocusCutCore
import FocusCutRender
import FocusCutAI

extension Commands {

    // MARK: - transcribe

    static func transcribe(_ options: CLIOptions) async throws -> Int32 {
        let package = try package(from: options)
        let rawEngine = options.optional("engine") ?? "auto"
        guard let engine = TranscriptionEngine(rawValue: rawEngine) else {
            throw CLIError.unknownOption("engine=\(rawEngine)（可选 auto / apple / whisper / silence）")
        }
        let language = options.optional("language") ?? "zh-CN"

        let summary = try await TranscriptionService.transcribe(
            package: package,
            engine: engine,
            language: language
        )
        try Output.printJSON(summary)
        Output.printStatus("转写完成（引擎=\(summary.engine)，词数=\(summary.wordCount)，静音段=\(summary.silenceCount)）")
        return 0
    }

    // MARK: - rough-cut

    static func roughCut(_ options: CLIOptions) async throws -> Int32 {
        let package = try package(from: options)

        if options.has("offline") {
            let report = try RoughCutService.runOfflineSilenceCut(package: package)
            try Output.printJSON(report)
            Output.printStatus(report.summary)
            return 0
        }

        if options.has("fillers") {
            let report = try RoughCutService.runOfflineFillerCut(package: package)
            try Output.printJSON(report)
            Output.printStatus(report.summary)
            return 0
        }

        let model = options.optional("model") ?? "gpt-4o-mini"
        let account = options.optional("account") ?? "default"
        let endpointString = options.optional("endpoint") ?? "https://api.openai.com/v1/chat/completions"
        guard let endpoint = URL(string: endpointString) else {
            Output.printError("无效的 endpoint URL：\(endpointString)")
            return 2
        }

        do {
            let client = OpenAICompatibleLLMClient(
                endpoint: endpoint,
                model: model,
                keychainAccount: account
            )
            let report = try await RoughCutService.runLLMRoughCut(
                package: package,
                provider: client
            )
            try Output.printJSON(report)
            Output.printStatus("LLM 粗剪完成：\(report.summary)")
            return 0
        } catch let error as LLMError {
            Output.printError(error.description)
            return 1
        }
    }

    // MARK: - export

    static func export(_ options: CLIOptions) async throws -> Int32 {
        let package = try package(from: options)
        let format = (options.optional("format") ?? "mp4").lowercased()
        let presetArg = (options.optional("preset") ?? "1080p").lowercased()

        let exportPreset: ExportFormatPreset
        switch format {
        case "mp4":
            switch presetArg {
            case "1080p": exportPreset = .mp4_1080p60
            case "4k": exportPreset = .mp4_4k60
            case "3x4": exportPreset = .mp4_3x4
            default:
                Output.printError("未知 mp4 规格 '--preset \(presetArg)'，可选 1080p / 4k / 3x4")
                return 2
            }
        case "wav":
            exportPreset = .wav
        case "gif":
            exportPreset = .gif
        case "fcpxml":
            exportPreset = .fcpxml
        case "srt":
            exportPreset = .srt
        default:
            Output.printError("未知导出格式 '--format \(format)'，可选 mp4 / wav / gif / fcpxml / srt")
            return 2
        }

        let outputURL: URL?
        if let rawOut = options.optional("out") {
            let trimmed = rawOut.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                Output.printError("选项 '--out' 不能为空路径")
                return 2
            }
            outputURL = URL(fileURLWithPath: trimmed)
        } else {
            outputURL = nil
        }
        let report = try await ExportService.export(
            package: package,
            preset: exportPreset,
            outputURL: outputURL
        )

        try Output.printJSON(report)
        let measureNote = options.has("measure") ? "（含耗时测量）" : ""
        Output.printStatus("导出完成\(measureNote)：\(report.outputPath)（\(report.outputBytes) 字节，\(report.exportDurationMs)ms）")
        return 0
    }
}
