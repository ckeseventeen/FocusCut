import Foundation
import FocusCutCore
import FocusCutRender

extension Commands {

    // MARK: - frame

    static func frame(_ options: CLIOptions) async throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let timeline = try loadTimeline(package: package, project: project)

        let sourceUs: Int64
        if let outputMsStr = options.optional("output-ms"), let outputMs = Int64(outputMsStr) {
            sourceUs = FocusCutVideoCompositor.sourceTimeUs(forCompositionUs: outputMs * 1_000, timeline: timeline)
        } else if let sourceMsStr = options.optional("source-ms"), let sourceMs = Int64(sourceMsStr) {
            sourceUs = max(0, min(project.sourceDurationUs, sourceMs * 1_000))
        } else {
            sourceUs = 0
        }

        let defaultOut = package.derivedDirectory.appendingPathComponent("frame_\(sourceUs / 1_000)ms.png")
        let outURL = options.optional("out").map { URL(fileURLWithPath: $0) } ?? defaultOut
        let result = try await FrameAuditRenderer.exportFrame(
            package: package,
            sourceUs: sourceUs,
            disableZoom: options.has("zoom-none"),
            runOCR: options.has("ocr"),
            outputURL: outURL
        )
        try Output.printJSON(result)
        Output.printStatus("已导出审片帧：\(result.path)")
        return 0
    }

    // MARK: - storyboard

    static func storyboard(_ options: CLIOptions) async throws -> Int32 {
        let package = try package(from: options)
        let fromMs = options.optional("from-ms").flatMap(Int64.init) ?? 0
        let toMs = options.optional("to-ms").flatMap(Int64.init) ?? (fromMs + 20_000)
        let everyMs = options.optional("every-ms").flatMap(Int64.init) ?? 3_000
        let defaultOut = package.derivedDirectory.appendingPathComponent("storyboard_\(fromMs)-\(toMs)ms.png")
        let outURL = options.optional("out").map { URL(fileURLWithPath: $0) } ?? defaultOut

        let result = try await FrameAuditRenderer.exportStoryboard(
            package: package,
            fromUs: max(0, fromMs * 1_000),
            toUs: max(0, toMs * 1_000),
            everyUs: max(1_000, everyMs * 1_000),
            outputURL: outURL
        )
        try Output.printJSON(result)
        Output.printStatus("已导出审片长图：\(result.path)（\(result.width)×\(result.height)）")
        return 0
    }

    // MARK: - cut-preview

    static func cutPreview(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let rawIndex = try options.require("cut-index")
        guard let cutIndex = Int(rawIndex), cutIndex >= 0 else {
            Output.printError("cut-index 必须为非负整数")
            return 2
        }
        let defaultOut = package.derivedDirectory.appendingPathComponent("cut_preview_\(cutIndex).wav")
        let outURL = options.optional("out").map { URL(fileURLWithPath: $0) } ?? defaultOut
        let path = try FrameAuditRenderer.exportCutPreviewWAV(
            package: package,
            cutIndex: cutIndex,
            outputURL: outURL
        )
        struct PreviewReceipt: Codable { let ok: Bool; let cutIndex: Int; let path: String }
        try Output.printJSON(PreviewReceipt(ok: true, cutIndex: cutIndex, path: path))
        Output.printStatus("已导出切点接缝试听 WAV：\(path)")
        return 0
    }
}
