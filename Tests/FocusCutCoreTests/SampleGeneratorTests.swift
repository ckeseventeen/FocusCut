import Foundation
import Testing
@testable import FocusCutCore

/// 合成样本与测量的测试（T-04）。
@Suite("SampleGeneratorTests")
struct SampleGeneratorTests {

    /// 临时目录，测试结束自动清理。
    private static func makeTemporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-sample-\(UUID().uuidString)")
    }

    /// 完整合成样本只生成一次，五个端到端测试共享。
    ///
    /// 逐帧渲染 4 条 20 秒的 48kHz 音频约 1.5 秒，每个测试各生成一次会让整个 suite 超过 7 秒。
    /// 共享一个只读样本不改变测试语义——这些测试都不写样本。
    private static let sharedSample: Result<(root: URL, package: ProjectPackage), Error> = {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("fc-sample-shared-\(UUID().uuidString)")
        do {
            try SampleGenerator.generate(at: root)
            return .success((root, ProjectPackage(root: root)))
        } catch {
            return .failure(error)
        }
    }()

    /// 取共享样本（进程退出后由系统临时目录回收）。
    private static func shared() throws -> (root: URL, package: ProjectPackage) {
        try sharedSample.get()
    }

    // MARK: - WAV 读写

    @Test("WAV 往返一致：样本值、采样率、位深、声道数都还原")
    func waveRoundTrip() throws {
        let original = PCMWaveFile(
            sampleRate: 48_000,
            channels: 1,
            bitsPerSample: 24,
            samples: [0, 1, -1, 8_388_607, -8_388_608, 123_456, -654_321]
        )
        let decoded = try PCMWaveFile(data: original.encoded())
        #expect(decoded.sampleRate == 48_000)
        #expect(decoded.channels == 1)
        #expect(decoded.bitsPerSample == 24)
        #expect(decoded.samples == original.samples)
    }

    @Test("WAV 峰值测量取绝对值最大者")
    func wavePeak() {
        let wave = PCMWaveFile(
            sampleRate: 48_000, channels: 1, bitsPerSample: 24,
            samples: [100, -500, 300, -900, 200]
        )
        #expect(wave.peak(inFrames: 0..<5) == 900)
        #expect(wave.peak(inFrames: 0..<2) == 500)
        #expect(wave.peak(inFrames: 0..<0) == 0)
    }

    @Test("WAV 区间越界时自动裁剪")
    func wavePeakClampsRange() {
        let wave = PCMWaveFile(
            sampleRate: 48_000, channels: 1, bitsPerSample: 24,
            samples: [100, 200, 300]
        )
        #expect(wave.peak(inFrames: -5..<10) == 300)
        #expect(wave.peak(inFrames: 2..<100) == 300)
    }

    @Test("非法 WAV 被拒绝")
    func invalidWaveRejected() {
        #expect(throws: PCMWaveError.self) {
            try PCMWaveFile(data: Data("not a wav".utf8))
        }
        #expect(throws: PCMWaveError.self) {
            try PCMWaveFile(data: Data(repeating: 0, count: 100))
        }
    }

    // MARK: - 合成音频

    @Test("合成音频的起始偏移可被精确测出")
    func syntheticAudioStartOffset() {
        let spec = SyntheticAudioSpec(
            durationUs: 1_000_000,
            startOffsetUs: 42_000
        )
        let wave = SyntheticAudio.render(spec)
        let measured = AudioMeasurement.measureStartOffset(wave: wave)
        #expect(measured != nil)
        // 允许一帧的量化误差：42ms 在 48kHz 下是 2016 帧。
        if let measured {
            #expect(abs(measured - 42_000) <= 21)
        }
    }

    @Test("合成音频在已知位置有静音段")
    func syntheticAudioSilences() {
        let silence = TimeRange(startUs: 300_000, endUs: 500_000)
        let spec = SyntheticAudioSpec(durationUs: 1_000_000, startOffsetUs: 0, silences: [silence])
        let wave = SyntheticAudio.render(spec)

        let threshold = Int32(Double(wave.fullScale) * AudioMeasurement.voiceThresholdRatio)

        // 静音段内全部低于阈值。
        let silenceFrames = wave.frameIndex(forUs: 300_000)..<wave.frameIndex(forUs: 500_000)
        #expect(wave.peak(inFrames: silenceFrames) < threshold)

        // 静音段外高于阈值。
        let voiceFrames = wave.frameIndex(forUs: 100_000)..<wave.frameIndex(forUs: 200_000)
        #expect(wave.peak(inFrames: voiceFrames) > threshold)
    }

    @Test("整段静音时 measureStartOffset 返回 nil，不谎报 0")
    func silentTrackReturnsNil() {
        let spec = SyntheticAudioSpec(
            durationUs: 500_000,
            startOffsetUs: 0,
            toneAmplitude: 0.0,
            silenceAmplitude: 0.0
        )
        let wave = SyntheticAudio.render(spec)
        #expect(AudioMeasurement.measureStartOffset(wave: wave) == nil)
    }

    // MARK: - 切点测量

    @Test("落在静音段内的切点峰值跳变为 0")
    func cutInsideSilenceHasNoJump() {
        let silence = TimeRange(startUs: 3_000_000, endUs: 3_500_000)
        let spec = SyntheticAudioSpec(durationUs: 5_000_000, startOffsetUs: 0, silences: [silence])
        let wave = SyntheticAudio.render(spec)

        let report = AudioMeasurement.measureCuts(cutPointsUs: [3_250_000], wave: wave)
        #expect(report.cuts.count == 1)
        #expect(report.cuts[0].jumpDb == 0)
        #expect(report.cuts[0].withinLimit)
        #expect(!report.hasFailure)
    }

    @Test("落在有声段内的切点跳变超限，工具会报出来")
    func cutInsideVoiceExceedsLimit() {
        let spec = SyntheticAudioSpec(durationUs: 5_000_000, startOffsetUs: 0)
        let wave = SyntheticAudio.render(spec)

        // 在有声段里人为制造一个突变：把 2.5s 之后的样本改成低电平。
        let cutFrame = wave.frameIndex(forUs: 2_500_000)
        var samples = wave.samples
        for frame in cutFrame..<samples.count {
            samples[frame] = samples[frame] / 100
        }
        let mutated = PCMWaveFile(
            sampleRate: wave.sampleRate, channels: wave.channels,
            bitsPerSample: wave.bitsPerSample, samples: samples
        )

        let report = AudioMeasurement.measureCuts(cutPointsUs: [2_500_000], wave: mutated)
        #expect(report.hasFailure)
        #expect(report.cuts[0].jumpDb > AudioMeasurement.cutJumpLimitDb)
        #expect(!report.cuts[0].withinLimit)
    }

    @Test("dBFS 换算：满幅为 0 dB，静音为 -120 dB")
    func decibelConversion() {
        #expect(abs(AudioMeasurement.decibels(peak: 8_388_607, fullScale: 8_388_607)) < 0.001)
        #expect(AudioMeasurement.decibels(peak: 0, fullScale: 8_388_607) == -120.0)
        // 半幅约 -6.02 dB
        let half = AudioMeasurement.decibels(peak: 4_194_304, fullScale: 8_388_607)
        #expect(abs(half - (-6.02)) < 0.01)
    }

    @Test("切点提取：只取状态不同的相邻段边界")
    func cutPointExtraction() {
        let timeline = Timeline(
            segments: [
                Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_000, status: .keep),
                Segment(id: "s2", sourceStartUs: 1_000, sourceEndUs: 2_000, status: .cut),
                Segment(id: "s3", sourceStartUs: 2_000, sourceEndUs: 3_000, status: .keep),
                Segment(id: "s4", sourceStartUs: 3_000, sourceEndUs: 4_000, status: .keep)
            ]
        )
        // s1→s2 和 s2→s3 是切点；s3→s4 都是 keep，不是切点。
        #expect(AudioMeasurement.cutPoints(in: timeline) == [1_000, 2_000])
    }

    @Test("全是 keep 段时没有切点")
    func noCutPointsWhenAllKeep() {
        let timeline = Timeline(
            segments: [
                Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 1_000, status: .keep),
                Segment(id: "s2", sourceStartUs: 1_000, sourceEndUs: 2_000, status: .keep)
            ]
        )
        #expect(AudioMeasurement.cutPoints(in: timeline).isEmpty)
    }

    @Test("拼接切点测量：有声段尾接静音段头会被准确拦截")
    func spliceVoiceToSilenceExceedsLimit() {
        let silence = TimeRange(startUs: 8_000_000, endUs: 8_600_000)
        let spec = SyntheticAudioSpec(durationUs: 10_000_000, startOffsetUs: 0, silences: [silence])
        let wave = SyntheticAudio.render(spec)

        let badTimeline = Timeline(segments: [
            Segment(id: "s1", sourceStartUs: 0, sourceEndUs: 2_500_000, status: .keep),
            Segment(id: "s2", sourceStartUs: 2_500_000, sourceEndUs: 8_300_000, status: .cut),
            Segment(id: "s3", sourceStartUs: 8_300_000, sourceEndUs: 10_000_000, status: .keep)
        ])

        let report = AudioMeasurement.measureSplices(timeline: badTimeline, wave: wave)
        #expect(report.cuts.count == 1)
        #expect(report.hasFailure)
        #expect(report.cuts[0].jumpDb > AudioMeasurement.cutJumpLimitDb)
    }

    // MARK: - 样本生成

    @Test("生成的样本是一个合法工程包")
    func generatedSampleIsValid() throws {
        let (_, package) = try Self.shared()
        let project = try package.loadProject()

        #expect(project.state == .ready)
        #expect(project.tracks.count == 4)

        // 生成的 EDL 必须通过校验器。
        let result = EDLValidator.validate(
            data: try package.loadTimelineData(),
            sourceDurationUs: project.sourceDurationUs
        )
        #expect(result.isValid, "合成样本的 EDL 没通过校验：\(result.errors)")
    }

    @Test("生成的样本与 expected.json 一致")
    func generatedSampleMatchesExpectation() throws {
        let (_, package) = try Self.shared()
        let loaded = try package.loadExpected()

        #expect(loaded == SampleSpec.expectation)
        #expect(loaded.trackCount == 4)
        #expect(loaded.cutPointsUs == [3_250_000, 8_300_000])

        let project = try package.loadProject()
        #expect(project.tracks.count == loaded.trackCount)
        for track in project.tracks {
            #expect(loaded.startOffsetsUs[track.id] == track.startOffsetUs)
        }
    }

    @Test("measure-sync 在合成样本上与已知答案误差 ≤ 1ms")
    func measureSyncMatchesExpectation() throws {
        let (_, package) = try Self.shared()
        let project = try package.loadProject()
        let expected = try package.loadExpected()

        var measurements: [SyncMeasurement] = []
        for track in project.tracks {
            let wave = try package.loadWave(for: track)
            measurements.append(AudioMeasurement.measureTrack(track, wave: wave))
        }

        for measurement in measurements {
            #expect(measurement.withinTolerance, "轨道 \(measurement.trackId) 偏移超差")
            guard let measured = measurement.measuredOffsetUs,
                  let known = expected.startOffsetsUs[measurement.trackId] else {
                Issue.record("轨道 \(measurement.trackId) 缺少测量值或已知答案")
                continue
            }
            #expect(abs(measured - known) <= AudioMeasurement.syncToleranceUs)
        }

        let report = SyncReport(tracks: measurements, toleranceUs: AudioMeasurement.syncToleranceUs)
        #expect(!report.hasFailure)
    }

    @Test("measure-cuts 在合成样本上跳变 ≤ 3 dB")
    func measureCutsWithinLimit() throws {
        let (_, package) = try Self.shared()
        let project = try package.loadProject()
        let timeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())

        let mic = try #require(project.tracks.first { $0.type == .microphone })
        let wave = try package.loadWave(for: mic)
        let report = AudioMeasurement.measureSplices(timeline: timeline, wave: wave)

        #expect(!report.hasFailure)
        #expect(report.cuts.count == 1)
        for cut in report.cuts {
            #expect(cut.jumpDb <= AudioMeasurement.cutJumpLimitDb)
        }
    }

    @Test("measure-sync 报告本身可以编码成合法 JSON")
    func syncReportIsValidJSON() throws {
        let (_, package) = try Self.shared()
        let project = try package.loadProject()

        var measurements: [SyncMeasurement] = []
        for track in project.tracks {
            measurements.append(AudioMeasurement.measureTrack(track, wave: try package.loadWave(for: track)))
        }
        let report = SyncReport(tracks: measurements, toleranceUs: AudioMeasurement.syncToleranceUs)

        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(SyncReport.self, from: data)
        #expect(decoded == report)
    }

    @Test("原子写入：目标已存在时被完整覆盖")
    func atomicWriteOverwrites() throws {
        let root = Self.makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let package = ProjectPackage(root: root)
        let target = root.appendingPathComponent("test.json")

        try package.writeAtomically(Data("旧内容".utf8), to: target)
        try package.writeAtomically(Data("新内容".utf8), to: target)

        let content = try String(contentsOf: target, encoding: .utf8)
        #expect(content == "新内容")

        // 不留临时文件。
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }
}
