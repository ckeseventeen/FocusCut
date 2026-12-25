import Foundation
import FocusCutCore
import FocusCutCapture
import FocusCutRender

extension Commands {

    // MARK: - auto-demo

    static func autoDemo(_ options: CLIOptions) async throws -> Int32 {
        let scriptPath = try options.require("script")
        let data = try Data(contentsOf: URL(fileURLWithPath: scriptPath))
        var script = try JSONDecoder().decode(DemoScript.self, from: data)

        // CLI 参数便捷覆写（无需改 JSON 即可挂数字人小窗或换配音命令）
        if let avatarPath = options.optional("avatar"), !avatarPath.isEmpty {
            script.avatar.enabled = true
            script.avatar.mode = .videoFile
            script.avatar.videoPath = avatarPath
        }
        if let avatarCmd = options.optional("avatar-cmd"), !avatarCmd.isEmpty {
            script.avatar.enabled = true
            script.avatar.mode = .externalCommand
            script.avatar.commandTemplate = avatarCmd
        }
        if let voice = options.optional("voice"), !voice.isEmpty {
            script.voiceover.voice = voice
        }
        if let ttsCmd = options.optional("tts-cmd"), !ttsCmd.isEmpty {
            script.voiceover.provider = .externalCommand
            script.voiceover.commandTemplate = ttsCmd
        }

        let errors = DemoScriptValidator.validate(script)
        if !errors.isEmpty {
            struct ValidationOut: Codable { let ok: Bool; let errors: [String] }
            try Output.printJSON(ValidationOut(ok: false, errors: errors))
            Output.printError("演示脚本校验失败（\(errors.count) 项错误）")
            return 1
        }

        if options.has("dry-run") {
            struct DryRunOut: Codable {
                let ok: Bool
                let title: String
                let mode: DemoExecutionMode
                let stepCount: Int
                let narratedSteps: Int
                let chapters: [String]
                let voiceoverProvider: DemoVoiceoverProvider
                let avatarEnabled: Bool
            }
            let out = DryRunOut(
                ok: true,
                title: script.title,
                mode: script.mode,
                stepCount: script.steps.count,
                narratedSteps: script.steps.filter { !($0.narrate ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count,
                chapters: script.steps.compactMap(\.chapter),
                voiceoverProvider: script.voiceover.provider,
                avatarEnabled: script.avatar.enabled
            )
            try Output.printJSON(out)
            Output.printStatus("脚本校验通过（dry-run）：共 \(out.stepCount) 步，\(out.narratedSteps) 句旁白，数字人小窗=\(out.avatarEnabled)")
            return 0
        }

        let outPath = options.optional("out") ?? defaultAutoDemoPackagePath(title: script.title)
        let packageURL = URL(fileURLWithPath: outPath, isDirectory: true)
        let report = try await AutoDemoOrchestrator.run(
            script: script,
            packageRoot: packageURL,
            stageScriptPath: options.optional("stage-script"),
            onProgress: { msg in Output.printStatus(msg) }
        )

        let package = ProjectPackage(root: packageURL)
        if let srtOut = options.optional("export-srt"), !srtOut.isEmpty {
            let srtURL = URL(fileURLWithPath: srtOut)
            _ = try await ExportService.export(package: package, preset: .srt, outputURL: srtURL)
            Output.printStatus("已同步导出 SRT 字幕：\(srtURL.path)")
        }
        if let mp4Out = options.optional("export-mp4"), !mp4Out.isEmpty {
            let mp4URL = URL(fileURLWithPath: mp4Out)
            let preset: ExportFormatPreset = script.preset == .uhd4k ? .mp4_4k60 : .mp4_1080p60
            Output.printStatus("正在导出自动剪辑成片：\(mp4URL.path)…")
            let receipt = try await ExportService.export(package: package, preset: preset, outputURL: mp4URL)
            Output.printStatus("成片导出完成：\(receipt.outputPath)（\(receipt.outputBytes) 字节）")
        }

        try Output.printJSON(report)
        Output.printStatus("自动演示录屏与剪辑完成：\(report.packagePath)")
        return 0
    }

    // MARK: - demo-session（供 AI Computer Use 实时接管 / 数字人小窗挂轨）

    static func demoSession(_ options: CLIOptions) async throws -> Int32 {
        let action = try options.require("action").lowercased()
        if action != "attach-avatar" {
            await DesktopActionDriver.ensureWindowServerConnection()
        }
        switch action {
        case "locate-ocr":
            let query = try options.require("ocr")
            let point = try await DesktopActionDriver.locateTextByOCR(query)
            struct PointOut: Codable { let ok: Bool; let query: String; let x: Double; let y: Double }
            try Output.printJSON(PointOut(ok: true, query: query, x: point.x, y: point.y))
            return 0

        case "move-click":
            let target = DemoTarget(
                x: options.optional("x").flatMap(Double.init),
                y: options.optional("y").flatMap(Double.init),
                ocrText: options.optional("ocr")
            )
            let dest = try await DesktopActionDriver.resolveTarget(target)
            try await DesktopActionDriver.smoothMove(to: dest)
            try await DesktopActionDriver.click(at: dest)
            struct ClickOut: Codable { let ok: Bool; let x: Double; let y: Double }
            try Output.printJSON(ClickOut(ok: true, x: dest.x, y: dest.y))
            return 0

        case "type":
            let text = try options.require("text")
            try await DesktopActionDriver.typeText(text)
            struct TypeOut: Codable { let ok: Bool; let length: Int }
            try Output.printJSON(TypeOut(ok: true, length: text.count))
            return 0

        case "hotkey":
            let rawKeys = try options.require("keys")
            let keys = rawKeys.split(separator: "+").map { String($0) }
            let combo = try await DesktopActionDriver.sendHotkey(keys)
            struct KeyOut: Codable { let ok: Bool; let combo: String }
            try Output.printJSON(KeyOut(ok: true, combo: combo))
            return 0

        case "scroll":
            let delta = options.optional("delta-y").flatMap(Double.init) ?? -320
            try await DesktopActionDriver.scroll(deltaY: delta)
            struct ScrollOut: Codable { let ok: Bool; let deltaY: Double }
            try Output.printJSON(ScrollOut(ok: true, deltaY: delta))
            return 0

        case "attach-avatar":
            let package = try package(from: options)
            let project = try package.loadProject()
            let avatarURL: URL
            if let videoPath = options.optional("avatar"), !videoPath.isEmpty {
                avatarURL = URL(fileURLWithPath: videoPath)
            } else if let cmd = options.optional("avatar-cmd"), !cmd.isEmpty {
                guard let micTrack = project.tracks.first(where: { $0.type == .microphone }) else {
                    Output.printError("工程缺少配音轨道（microphone），无法驱动外部数字人生成")
                    return 1
                }
                let outVideo = package.derivedDirectory.appendingPathComponent("avatar_pip.mp4")
                try FileManager.default.createDirectory(at: package.derivedDirectory, withIntermediateDirectories: true)
                avatarURL = try DemoAudioAssembler.generateExternalAvatarVideo(
                    template: cmd,
                    audioURL: package.trackURL(micTrack),
                    projectRoot: package.root,
                    outputVideoURL: outVideo
                )
            } else {
                Output.printError("attach-avatar 需要提供 --avatar <视频路径> 或 --avatar-cmd <生成命令模板>")
                return 2
            }
            var updated = try await MediaImporter.attachTrack(from: avatarURL, role: .camera, into: package)
            if let shape = options.optional("shape"), !shape.isEmpty { updated.style.portraitShape = shape }
            if let corner = options.optional("corner"), !corner.isEmpty { updated.style.portraitCorner = corner }
            try package.writeJSON(updated, to: package.projectJSON)
            struct AvatarOut: Codable { let ok: Bool; let projectPath: String; let portraitShape: String; let portraitCorner: String }
            try Output.printJSON(AvatarOut(
                ok: true,
                projectPath: package.root.path,
                portraitShape: updated.style.portraitShape,
                portraitCorner: updated.style.portraitCorner
            ))
            Output.printStatus("已为工程挂载数字人小窗轨道：\(package.root.path)")
            return 0

        default:
            Output.printError("不支持的 demo-session 动作 '\(action)'（可选：locate-ocr / move-click / type / hotkey / scroll / attach-avatar）")
            return 2
        }
    }

    // MARK: - callout

    static func callout(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        if options.has("clear") {
            try package.saveCallouts([])
            Output.printStatus("已清空工程 UI 高亮标注框")
            try Output.printJSON([CalloutAnnotation]())
            return 0
        }
        var existing = try package.loadCallouts()
        if options.has("list") {
            try Output.printJSON(existing)
            return 0
        }

        let fromMs = try options.require("from-ms")
        let toMs = try options.require("to-ms")
        let xStr = try options.require("x")
        let yStr = try options.require("y")
        let wStr = try options.require("w")
        let hStr = try options.require("h")
        guard let startMs = Int64(fromMs), let endMs = Int64(toMs),
              let x = Double(xStr), let y = Double(yStr),
              let w = Double(wStr), let h = Double(hStr) else {
            Output.printError("from-ms/to-ms/x/y/w/h 必须为合法数值")
            return 2
        }
        let style = CalloutStyle(rawValue: options.optional("style") ?? "highlight_box") ?? .highlightBox
        let item = CalloutAnnotation(
            id: String(format: "callout_%04d", existing.count + 1),
            sourceStartUs: max(0, startMs * 1_000),
            sourceEndUs: max(0, endMs * 1_000),
            x: x,
            y: y,
            width: w,
            height: h,
            style: style,
            text: options.optional("text") ?? "",
            colorHex: options.optional("color") ?? "#38BDF8"
        )
        guard item.isValid else {
            Output.printError("标注框时间或归一化坐标越界，请检查 0 <= x,y <= 1 且 x+w <= 1, y+h <= 1")
            return 2
        }
        existing.append(item)
        try package.saveCallouts(existing)
        try Output.printJSON(item)
        Output.printStatus("已添加 UI 高亮标注框：\(item.id)（共 \(existing.count) 个）")
        return 0
    }

    private static func defaultAutoDemoPackagePath(title: String) -> String {
        let slug = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<> "))
            .filter { !$0.isEmpty }
            .joined(separator: "_")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let name = slug.isEmpty ? "autodemo_\(formatter.string(from: Date()))" : "\(formatter.string(from: Date()))_\(slug)"
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name).focuscut", isDirectory: true)
            .path
    }
}
