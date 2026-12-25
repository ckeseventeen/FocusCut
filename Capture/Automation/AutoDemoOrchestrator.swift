import Foundation
#if canImport(FocusCutCore)
import FocusCutCore
#endif

/// 自动演示录屏与后期编排回执。
public struct AutoDemoReport: Codable, Equatable, Sendable {
    public let packagePath: String
    public let mode: DemoExecutionMode
    public let stepCount: Int
    public let sourceDurationUs: Int64
    public let timelineDurationUs: Int64
    public let zoomCount: Int
    public let chapterCount: Int
    public let voiceoverAttached: Bool
    public let avatarAttached: Bool
    public let stepTimings: [DemoStepTiming]
}

public enum AutoDemoError: Error, LocalizedError, Sendable {
    case invalidScript([String])
    case stepExecutionFailed(index: Int, detail: String)
    case shellCommandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidScript(let errs):
            return "演示脚本校验失败：\n" + errs.joined(separator: "\n")
        case .stepExecutionFailed(let idx, let detail):
            return "第 \(idx + 1) 步执行失败：\(detail)"
        case .shellCommandFailed(let msg):
            return "Shell 步骤执行失败：\(msg)"
        }
    }
}

/// AI 脚本驱动全自动演示录屏 + 旁白卡点 + 可选数字人小窗 + 自动后期剪辑编排器。
public enum AutoDemoOrchestrator {

    public static func run(
        script: DemoScript,
        packageRoot: URL,
        stageScriptPath: String? = nil,
        onProgress: (@Sendable (String) -> Void)? = nil
    ) async throws -> AutoDemoReport {
        let issues = DemoScriptValidator.validate(script)
        guard issues.isEmpty else { throw AutoDemoError.invalidScript(issues) }
        await DesktopActionDriver.ensureWindowServerConnection()

        let tempWorkDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-autodemo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempWorkDir) }

        // 1. 录前预合成全部分步旁白 WAV，拿精确时长
        onProgress?("1/5 预合成旁白配音（provider=\(script.voiceover.provider.rawValue)）…")
        let synthMap = try await DemoAudioAssembler.synthesizeSteps(
            script.steps,
            config: script.voiceover,
            workingDirectory: tempWorkDir.appendingPathComponent("tts", isDirectory: true)
        )

        // 2. 启动无边框网页舞台（若 mode == .webStage）
        var webStage: WebStageClient?
        var captureScope: CaptureScope = .fullDisplay(displayID: nil)
        if script.mode == .webStage {
            onProgress?("2/5 启动无边框 Web 演示舞台…")
            let client = WebStageClient()
            let initial = script.initialURL
                ?? script.steps.first(where: { $0.action == .webOpen })?.url
                ?? "about:blank"
            let (_, winID) = try await client.launch(
                initialURL: initial,
                width: script.stageWidth,
                height: script.stageHeight,
                scriptPath: stageScriptPath
            )
            webStage = client
            if let winID {
                captureScope = .window(windowID: winID, title: "FocusCut Stage")
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        } else if script.countdownSeconds > 0 {
            onProgress?("2/5 桌面模式倒计时 \(script.countdownSeconds) 秒（鼠标移至屏幕左上角可随时急停）…")
            try await Task.sleep(nanoseconds: UInt64(script.countdownSeconds) * 1_000_000_000)
        }

        // 3. 启动 FocusCut 原生 60fps 屏幕录制
        onProgress?("3/5 启动 60fps 屏幕录制并按旁白节拍执行 \(script.steps.count) 个步骤…")
        let baseCanvas = script.preset.canvas
        let canvas = Canvas(width: baseCanvas.width, height: baseCanvas.height, fps: script.fps)
        let initialStyle = Style(
            wallpaper: "gradient_midnight",
            paddingPx: 48,
            cornerRadiusPx: 18,
            portraitMode: script.avatar.enabled ? script.avatar.portraitMode : "off",
            iosBezelEnabled: false,
            cursorEnabled: script.postProcess.cursorEnabled,
            clickEffectEnabled: script.postProcess.clickEffectEnabled,
            keystrokeOverlayEnabled: script.postProcess.keystrokeOverlayEnabled,
            portraitCorner: script.avatar.portraitCorner,
            portraitScale: script.avatar.portraitScale,
            portraitShape: script.avatar.portraitShape,
            portraitMirrored: script.avatar.portraitMirrored,
            subtitlesBurnEnabled: script.postProcess.burnSubtitles,
            chapterBarEnabled: script.postProcess.chapterBar,
            cursorIdleFadeEnabled: true,
            portraitShrinkOnZoom: script.postProcess.portraitShrinkOnZoom
        )
        let request = RecordingRequest(
            packageRoot: packageRoot,
            configuration: CaptureConfiguration(
                scope: captureScope,
                hideSystemCursor: true,
                captureSystemAudio: script.captureSystemAudio,
                recordKeystrokes: script.mode == .desktop,
                canvas: canvas
            ),
            includeMacScreen: true,
            includeIOSScreen: false,
            includeCamera: false,
            includeMicrophone: false,
            preflightDurationMinutes: max(5, Int((estimateTotalMs(script: script, synthMap: synthMap) / 60_000) + 2)),
            bypassDiskSoftWarning: true,
            initialStyle: initialStyle
        )

        let session = RecordingSession()
        do {
            _ = try await session.start(request, onStopShortcut: {})
        } catch {
            await webStage?.quit()
            throw error
        }

        var syntheticEvents: [MouseEvent] = []
        var stepTimings: [DemoStepTiming] = []
        var narrationClips: [(startUs: Int64, wave: PCMWaveFile)] = []
        var pointerPos: (x: Double, y: Double) = (0.5, 0.5)

        do {
            try await Task.sleep(nanoseconds: 350_000_000)
            for (index, step) in script.steps.enumerated() {
                let stepStartUs = await session.currentRecordedDurationUs()
                let stepAudio = synthMap[index]
                let audioDurUs = stepAudio?.durationUs ?? 0
                if let stepAudio {
                    narrationClips.append((startUs: stepStartUs, wave: stepAudio.wave))
                }
                onProgress?("  · 步骤 \(index + 1)/\(script.steps.count) [\(step.action.rawValue)] \(step.chapter ?? step.narrate?.prefix(18).description ?? "")")

                do {
                    let (newPos, emitted) = try await AutoDemoStepExecutor.execute(
                        step,
                        mode: script.mode,
                        webStage: webStage,
                        currentPointer: pointerPos,
                        session: session
                    )
                    pointerPos = newPos
                    syntheticEvents.append(contentsOf: emitted)
                } catch {
                    throw AutoDemoError.stepExecutionFailed(index: index, detail: error.localizedDescription)
                }

                // 按旁白时长 + 缓冲对齐本步节奏，音画严格合拍
                let minDurationUs = max(audioDurUs + 220_000, (step.waitMs ?? 450) * 1_000)
                let targetEndUs = stepStartUs + minDurationUs + (step.pauseAfterMs ?? 250) * 1_000
                let nowUs = await session.currentRecordedDurationUs()
                if targetEndUs > nowUs {
                    try await Task.sleep(nanoseconds: UInt64(targetEndUs - nowUs) * 1_000)
                }
                let actualEndUs = await session.currentRecordedDurationUs()
                stepTimings.append(DemoStepTiming(
                    stepIndex: index,
                    chapter: step.chapter,
                    narrate: step.narrate,
                    startUs: stepStartUs,
                    audioDurationUs: audioDurUs,
                    endUs: actualEndUs
                ))
            }
            try await Task.sleep(nanoseconds: 450_000_000)
        } catch {
            _ = try? await session.stop()
            await webStage?.quit()
            throw error
        }

        let recordedProject = try await session.stop()
        await webStage?.quit()

        // 4. 写回事件、合成配音、精确逐字稿、章节遥测与可选数字人小窗
        onProgress?("4/5 合成同步配音、精确逐字稿、章节标记与可选数字人小窗…")
        let package = ProjectPackage(root: packageRoot)
        let mergedEvents = try mergeMouseEvents(syntheticEvents, into: package)
        let (voiceoverAttached, attachedMicURL) = try await attachNarration(
            script: script,
            clips: narrationClips,
            totalDurationUs: recordedProject.sourceDurationUs,
            tempWorkDir: tempWorkDir,
            package: package
        )

        let transcript = DemoTimelineBuilder.buildTranscript(
            timings: stepTimings,
            language: script.voiceover.language,
            model: "autodemo_\(script.voiceover.provider.rawValue)"
        )
        if !transcript.words.isEmpty || !transcript.silences.isEmpty {
            try package.writeJSON(transcript, to: package.transcriptJSON)
        }
        let telemetry = DemoTimelineBuilder.buildTelemetry(timings: stepTimings)
        if !telemetry.chapterMarkers.isEmpty {
            try package.savePrompterTelemetry(telemetry)
        }

        let avatarAttached = try await attachAvatarIfEnabled(
            config: script.avatar,
            audioURL: attachedMicURL,
            tempWorkDir: tempWorkDir,
            package: package
        )

        // 5. 自动后期：样式应用、点击缩放、空档收紧与章节统计
        onProgress?("5/5 自动后期编排（点击缩放 / 去空档 / 章节条 / 字幕）…")
        var finalProject = try package.loadProject()
        finalProject.style.subtitlesBurnEnabled = script.postProcess.burnSubtitles && !transcript.words.isEmpty
        finalProject.style.chapterBarEnabled = script.postProcess.chapterBar && !telemetry.chapterMarkers.isEmpty
        finalProject.style.cursorEnabled = script.postProcess.cursorEnabled
        finalProject.style.clickEffectEnabled = script.postProcess.clickEffectEnabled
        finalProject.style.keystrokeOverlayEnabled = script.postProcess.keystrokeOverlayEnabled
        finalProject.style.portraitShrinkOnZoom = script.postProcess.portraitShrinkOnZoom
        if avatarAttached {
            finalProject.style.portraitMode = script.avatar.portraitMode
            finalProject.style.portraitShape = script.avatar.portraitShape
            finalProject.style.portraitCorner = script.avatar.portraitCorner
            finalProject.style.portraitScale = script.avatar.portraitScale
            finalProject.style.portraitMirrored = script.avatar.portraitMirrored
        }
        try package.writeJSON(finalProject, to: package.projectJSON)

        let finalTimeline = try applyPostProcessTimeline(
            package: package,
            project: finalProject,
            events: mergedEvents,
            transcript: transcript,
            postProcess: script.postProcess
        )
        let chapters = ChapterGenerator.generate(
            timeline: finalTimeline,
            transcript: transcript.words.isEmpty ? nil : transcript,
            script: nil,
            telemetry: telemetry.chapterMarkers.isEmpty ? nil : telemetry
        )
        let timelineDurUs = finalTimeline.segments
            .filter { $0.status == .keep && $0.range.isOrdered }
            .reduce(Int64(0)) { $0 + $1.range.durationUs }

        return AutoDemoReport(
            packagePath: packageRoot.path,
            mode: script.mode,
            stepCount: script.steps.count,
            sourceDurationUs: finalProject.sourceDurationUs,
            timelineDurationUs: timelineDurUs,
            zoomCount: finalTimeline.zooms.count,
            chapterCount: chapters.count,
            voiceoverAttached: voiceoverAttached,
            avatarAttached: avatarAttached,
            stepTimings: stepTimings
        )
    }

    // MARK: - 私有辅助

    private static func mergeMouseEvents(_ synthetic: [MouseEvent], into package: ProjectPackage) throws -> [MouseEvent] {
        var all = (try? package.loadMouseEvents()) ?? []
        all.append(contentsOf: synthetic)
        all.sort { $0.tUs < $1.tUs }
        let text = try MouseEventJSONL.encode(all)
        try package.writeAtomically(Data(text.utf8), to: package.mouseEventsJSONL)
        return all
    }

    private static func attachNarration(
        script: DemoScript,
        clips: [(startUs: Int64, wave: PCMWaveFile)],
        totalDurationUs: Int64,
        tempWorkDir: URL,
        package: ProjectPackage
    ) async throws -> (Bool, URL?) {
        if script.voiceover.provider == .audioFile,
           let path = script.voiceover.audioFilePath, !path.isEmpty {
            let src = URL(fileURLWithPath: path)
            let updated = try await MediaImporter.attachTrack(from: src, role: .microphone, into: package)
            let micURL = updated.tracks.first(where: { $0.type == .microphone }).map { package.trackURL($0) }
            return (true, micURL)
        }
        guard !clips.isEmpty else { return (false, nil) }
        let assembled = DemoTimelineBuilder.assembleNarrationTrack(clips: clips, totalDurationUs: totalDurationUs)
        let assembledURL = tempWorkDir.appendingPathComponent("narration_assembled.wav")
        try assembled.encoded().write(to: assembledURL, options: .atomic)
        let updated = try await MediaImporter.attachTrack(from: assembledURL, role: .microphone, into: package)
        let micURL = updated.tracks.first(where: { $0.type == .microphone }).map { package.trackURL($0) }
        return (true, micURL)
    }

    private static func attachAvatarIfEnabled(
        config: DemoAvatarConfig,
        audioURL: URL?,
        tempWorkDir: URL,
        package: ProjectPackage
    ) async throws -> Bool {
        guard config.enabled else { return false }
        let avatarSourceURL: URL
        switch config.mode {
        case .videoFile:
            guard let raw = config.videoPath, !raw.isEmpty else { return false }
            avatarSourceURL = URL(fileURLWithPath: raw)
        case .externalCommand:
            guard let template = config.commandTemplate, !template.isEmpty else { return false }
            let inputAudio = audioURL ?? package.mediaDirectory.appendingPathComponent("mic.wav")
            let generatedURL = tempWorkDir.appendingPathComponent("avatar_generated.mp4")
            avatarSourceURL = try DemoAudioAssembler.generateExternalAvatarVideo(
                template: template,
                audioURL: inputAudio,
                projectRoot: package.root,
                outputVideoURL: generatedURL
            )
        }
        _ = try await MediaImporter.attachTrack(from: avatarSourceURL, role: .camera, into: package)
        return true
    }

    private static func applyPostProcessTimeline(
        package: ProjectPackage,
        project: Project,
        events: [MouseEvent],
        transcript: Transcript,
        postProcess: DemoPostProcessConfig
    ) throws -> Timeline {
        let baseData = try package.loadTimelineData()
        var timeline = try JSONDecoder().decode(Timeline.self, from: baseData)

        if postProcess.trimIdleGaps {
            let trimmed = IdleGapDetector.buildTimeline(
                sourceDurationUs: project.sourceDurationUs,
                baseTimeline: timeline,
                mouseEvents: events,
                words: transcript.words,
                silences: transcript.silences,
                thresholdUs: 2_200_000,
                keepPaddingUs: 550_000
            )
            if EDLValidator.validate(timeline: trimmed.timeline, sourceDurationUs: project.sourceDurationUs).isValid {
                timeline = trimmed.timeline
            }
        }

        if postProcess.autoZoom {
            let keepRanges = timeline.segments.filter { $0.status == .keep && $0.range.isOrdered }.map(\.range)
            timeline.zooms = ZoomClusterer.generateZooms(
                from: events,
                sourceDurationUs: project.sourceDurationUs,
                keepRanges: keepRanges
            )
        }

        let store = TimelineSnapshotStore(package: package)
        try store.commit(timeline, sourceDurationUs: project.sourceDurationUs)
        return timeline
    }

    private static func estimateTotalMs(
        script: DemoScript,
        synthMap: [Int: DemoAudioAssembler.SynthesizedStepAudio]
    ) -> Int64 {
        script.steps.enumerated().reduce(Int64(2_000)) { acc, pair in
            let audioMs = (synthMap[pair.offset]?.durationUs ?? 0) / 1_000
            let stepMs = max(audioMs + 250, pair.element.waitMs ?? 500) + (pair.element.pauseAfterMs ?? 250)
            return acc + stepMs
        }
    }
}
