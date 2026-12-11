import Foundation
import FocusCutCore

/// 子命令的实现。
///
/// 已实现的（inspect / validate / measure-sync / measure-cuts / make-sample）只依赖
/// `FocusCutCore` 的纯逻辑，不碰系统框架；依赖采集、渲染、ASR、LLM 的三个子命令
/// （transcribe / rough-cut / export）明确返回非零退出码，不假装成功。
enum Commands {

    // MARK: - make-sample

    static func makeSample(_ options: CLIOptions) throws -> Int32 {
        let out = try options.require("out")
        let root = URL(fileURLWithPath: out, isDirectory: true)
        let expectation = try SampleGenerator.generate(at: root)

        print("已生成合成工程包：\(root.path)")
        print("  轨道数：\(expectation.trackCount)")
        print("  源时长：\(expectation.sourceDurationUs) 微秒")
        print("  已知切点：\(expectation.cutPointsUs.map(String.init).joined(separator: ", ")) 微秒")
        print("  已知静音段：\(expectation.silencesUs.count) 段")
        print("  已知答案：expected.json")
        return 0
    }

    // MARK: - inspect

    static func inspect(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()

        print("工程包：\(package.root.path)")
        print("  schemaVersion：\(project.schemaVersion)")
        print("  state：\(project.state.rawValue)")
        print("  创建时间：\(project.createdAt)")
        print("  源时长：\(project.sourceDurationUs) 微秒")
        print("  画布：\(project.canvas.width)×\(project.canvas.height) @ \(project.canvas.fps)fps")
        print("  样式：wallpaper=\(project.style.wallpaper) padding=\(project.style.paddingPx)px "
            + "corner=\(project.style.cornerRadiusPx)px portrait=\(project.style.portraitMode) "
            + "iosBezel=\(project.style.iosBezelEnabled)")
        print("  轨道（\(project.tracks.count) 条）：")
        for track in project.tracks {
            let device = track.device.map { " device=\($0)" } ?? ""
            let exists = FileManager.default.fileExists(atPath: package.trackURL(track).path)
            print("    \(track.id)  type=\(track.type.rawValue)\(device) "
                + "file=\(track.file) startOffsetUs=\(track.startOffsetUs) "
                + "media=\(exists ? "存在" : "缺失")")
        }

        // 合成样本额外打印已知答案，非合成样本没有这个文件。
        if let expected = try? package.loadExpected() {
            print("  已知答案（合成样本）：轨道数=\(expected.trackCount) "
                + "切点=\(expected.cutPointsUs.map(String.init).joined(separator: ","))")
        }
        return 0
    }

    // MARK: - validate

    static func validate(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let data = try package.loadTimelineData()

        let result = EDLValidator.validate(data: data, sourceDurationUs: project.sourceDurationUs)
        try Output.printJSON(result)

        if result.isValid {
            print("校验通过：0 个错误")
            return 0
        }
        print("校验失败：\(result.errors.count) 个错误")
        return 1
    }

    // MARK: - measure-sync

    static func measureSync(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()

        var measurements: [SyncMeasurement] = []
        for track in project.tracks {
            let wave = try package.loadWave(for: track)
            measurements.append(AudioMeasurement.measureTrack(track, wave: wave))
        }

        let report = SyncReport(tracks: measurements, toleranceUs: AudioMeasurement.syncToleranceUs)
        try Output.printJSON(report)

        // 有 expected.json 时，把实测值和已知答案逐轨对照——验证工具本身也要验证。
        var mismatch = false
        if let expected = try? package.loadExpected() {
            for measurement in measurements {
                guard let known = expected.startOffsetsUs[measurement.trackId] else {
                    print("不一致：expected.json 里没有轨道 \(measurement.trackId) 的已知偏移")
                    mismatch = true
                    continue
                }
                if measurement.declaredOffsetUs != known {
                    print("不一致：轨道 \(measurement.trackId) 的声明偏移 "
                        + "\(measurement.declaredOffsetUs) 与 expected.json 的 \(known) 不符")
                    mismatch = true
                }
                if let measured = measurement.measuredOffsetUs, abs(measured - known) > report.toleranceUs {
                    print("不一致：轨道 \(measurement.trackId) 的实测偏移 "
                        + "\(measured) 与 expected.json 的 \(known) 相差超过 \(report.toleranceUs) 微秒")
                    mismatch = true
                }
            }
        }

        if report.hasFailure || mismatch {
            print("偏移测量未通过")
            return 1
        }
        print("偏移测量通过：\(measurements.count) 条轨道，容差 \(report.toleranceUs) 微秒")
        return 0
    }

    // MARK: - measure-cuts

    static func measureCuts(_ options: CLIOptions) throws -> Int32 {
        let package = try package(from: options)
        let project = try package.loadProject()
        let timeline = try JSONDecoder().decode(Timeline.self, from: package.loadTimelineData())

        guard let mic = project.tracks.first(where: { $0.type == .microphone }) else {
            Output.printError("工程里没有麦克风轨道，无法测量切点")
            return 2
        }

        // 切点 = 相邻两段之间的边界；只看 keep↔cut 的交界，
        // 因为 keep↔keep 的交界不是真正的剪切点。
        let cutPoints = Self.cutPoints(in: timeline)
        let wave = try package.loadWave(for: mic)
        let report = AudioMeasurement.measureCuts(cutPointsUs: cutPoints, wave: wave)
        try Output.printJSON(report)

        if report.hasFailure {
            print("切点测量未通过：有切点超过 \(report.limitDb) dB")
            return 1
        }
        print("切点测量通过：\(report.cuts.count) 个切点，上限 \(report.limitDb) dB")
        return 0
    }

    /// 找出真正的剪切点：相邻两段状态不同的边界。
    static func cutPoints(in timeline: Timeline) -> [Int64] {
        var points: [Int64] = []
        let segments = timeline.segments
        for index in 1..<max(segments.count, 1) where segments.count > 1 {
            if segments[index].status != segments[index - 1].status {
                points.append(segments[index].sourceStartUs)
            }
        }
        return points
    }

    // MARK: - 工具

    private static func package(from options: CLIOptions) throws -> ProjectPackage {
        let path = try options.require("project")
        return ProjectPackage(root: URL(fileURLWithPath: path, isDirectory: true))
    }
}
