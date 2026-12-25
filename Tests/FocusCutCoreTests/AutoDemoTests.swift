import Foundation
import Testing
@testable import FocusCutCore

@Suite("AI 脚本自动演示录屏与时间轴拼装测试")
struct AutoDemoTests {

    @Test("DemoScriptValidator 准确拦截缺失字段并放行合法桌面/网页/数字人脚本")
    func validateDemoScripts() {
        let validScript = DemoScript(
            title: "FocusCut 自动演示",
            mode: .webStage,
            voiceover: DemoVoiceoverConfig(provider: .macosSay, voice: "Tingting"),
            avatar: DemoAvatarConfig(enabled: true, mode: .externalCommand, commandTemplate: "make-avatar {audio} {output}"),
            steps: [
                DemoStep(chapter: "1. 开场", narrate: "欢迎体验自动演示", action: .webOpen, url: "https://example.com"),
                DemoStep(narrate: "点击按钮", action: .webClick, target: DemoTarget(selector: "#go"), zoom: true),
                DemoStep(action: .click, target: DemoTarget(ocrText: "导出成片"))
            ]
        )
        #expect(DemoScriptValidator.validate(validScript).isEmpty)

        let brokenScript = DemoScript(
            title: "",
            mode: .desktop,
            fps: 120,
            voiceover: DemoVoiceoverConfig(provider: .externalCommand, commandTemplate: ""),
            avatar: DemoAvatarConfig(enabled: true, mode: .videoFile, videoPath: ""),
            steps: [
                DemoStep(action: .click, target: nil),
                DemoStep(action: .hotkey, keys: [])
            ]
        )
        let errors = DemoScriptValidator.validate(brokenScript)
        #expect(errors.count >= 5)
    }

    @Test("DemoTimelineBuilder 精确拼装分步配音 WAV、零错字逐字稿、章节标记与平滑光标轨迹")
    func assembleAudioTranscriptTelemetryAndPointer() {
        let clipA = PCMWaveFile(sampleRate: 48_000, channels: 1, bitsPerSample: 24, samples: [Int32](repeating: 1_000_000, count: 48_000))
        let clipB = PCMWaveFile(sampleRate: 24_000, channels: 1, bitsPerSample: 24, samples: [Int32](repeating: -2_000_000, count: 24_000))

        let assembled = DemoTimelineBuilder.assembleNarrationTrack(
            clips: [(startUs: 500_000, wave: clipA), (startUs: 2_500_000, wave: clipB)],
            totalDurationUs: 4_000_000
        )
        #expect(assembled.sampleRate == 48_000)
        #expect(assembled.durationUs == 4_000_000)
        // 0.25s 处静音，0.8s 处为 clipA，2.8s 处为重采样后的 clipB
        #expect(assembled.samples[12_000] == 0)
        #expect(assembled.samples[38_400] == 1_000_000)
        #expect(assembled.samples[134_400] == -2_000_000)

        let timings = [
            DemoStepTiming(stepIndex: 0, chapter: "1. 开场", narrate: "你好 FocusCut 演示", startUs: 500_000, audioDurationUs: 1_000_000, endUs: 1_700_000),
            DemoStepTiming(stepIndex: 1, chapter: "2. 结尾", narrate: "自动导出完成", startUs: 2_500_000, audioDurationUs: 1_000_000, endUs: 3_800_000)
        ]
        let transcript = DemoTimelineBuilder.buildTranscript(timings: timings)
        #expect(transcript.words.contains { $0.text == "FocusCut" })
        #expect(transcript.words.first?.startUs == 500_000)
        #expect(transcript.words.last?.endUs == 3_500_000)
        #expect(transcript.silences.count == 2)

        let telemetry = DemoTimelineBuilder.buildTelemetry(timings: timings)
        #expect(telemetry.chapterMarkers.count == 2)
        #expect(telemetry.chapterMarkers[0].title == "1. 开场")
        #expect(telemetry.chapterMarkers[1].timeUs == 2_500_000)

        let trail = DemoTimelineBuilder.smoothPointerEvents(
            from: (0.1, 0.2),
            to: (0.8, 0.7),
            startUs: 1_000_000,
            durationUs: 400_000,
            steps: 10
        )
        #expect(trail.count == 11)
        #expect(abs((trail.first?.x ?? 0) - 0.1) < 0.001)
        #expect(abs((trail.last?.x ?? 0) - 0.8) < 0.001)
        let allMove = trail.allSatisfy { $0.type == .move }
        #expect(allMove)
    }
}
