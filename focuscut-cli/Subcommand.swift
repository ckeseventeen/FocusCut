import Foundation
import FocusCutCore

/// 子命令定义（spec.md §7.4）。
enum Subcommand: String, CaseIterable {
    case inspect
    case validate
    case measureSync = "measure-sync"
    case measureCuts = "measure-cuts"
    case transcribe
    case roughCut = "rough-cut"
    case export
    case makeSample = "make-sample"

    var summary: String {
        switch self {
        case .inspect: return "打印工程包结构、状态、轨道清单"
        case .validate: return "校验 timeline.json，输出结构化错误"
        case .measureSync: return "测量各轨时间偏移，输出 JSON"
        case .measureCuts: return "测量切点处音频峰值跳变，输出 JSON"
        case .transcribe: return "对 mic.wav 跑转写，写 transcript.json"
        case .roughCut: return "调用 LLM 生成粗剪 EDL 并过校验"
        case .export: return "导出成片，可选 --measure 输出耗时 JSON"
        case .makeSample: return "生成合成样本工程包（已知正确答案）"
        }
    }

    /// 落地该子命令的任务卡。
    var ownerTask: String {
        switch self {
        case .inspect, .validate, .measureSync, .measureCuts, .makeSample: return "T-04"
        case .transcribe, .roughCut: return "W3（T-19 / T-20）"
        case .export: return "W2（T-14）"
        }
    }

    /// 是否已实现。
    var isImplemented: Bool {
        true
    }

    /// 该子命令接受的值选项。
    var valueOptions: Set<String> {
        switch self {
        case .makeSample: return ["out"]
        case .inspect, .validate, .measureSync, .measureCuts:
            return ["project"]
        case .transcribe:
            return ["project", "engine", "language"]
        case .roughCut:
            return ["project", "model", "endpoint", "account"]
        case .export:
            return ["project", "format", "preset", "out"]
        }
    }

    /// 该子命令接受的开关。
    var flagOptions: Set<String> {
        switch self {
        case .roughCut: return ["offline"]
        case .export: return ["measure"]
        default: return []
        }
    }

    /// 参数说明，用于 `--help`。
    var usage: String {
        switch self {
        case .makeSample:
            return """
            用法：focuscut-cli make-sample --out <目录>

            选项：
              --out <目录>    必填。生成合成工程包的目标目录（已存在会被覆盖）

            生成的工程包含 4 条轨道、已知位置的静音段和 known-good 的 timeline.json，
            并写出 expected.json 记录已知答案，供 measure-sync / measure-cuts 对照。
            """
        case .inspect:
            return """
            用法：focuscut-cli inspect --project <工程包目录>

            选项：
              --project <目录>  必填。.focuscut 工程包根目录

            输出工程包结构、状态、画布、样式和各轨道的文件名与偏移。
            """
        case .validate:
            return """
            用法：focuscut-cli validate --project <工程包目录>

            选项：
              --project <目录>  必填。.focuscut 工程包根目录

            校验 data/timeline.json，输出结构化 JSON（错误码 + 路径 + 说明）。
            通过时退出码为 0；有任何错误时退出码为 1，且不修改磁盘上的任何文件。
            """
        case .measureSync:
            return """
            用法：focuscut-cli measure-sync --project <工程包目录>

            选项：
              --project <目录>  必填。.focuscut 工程包根目录

            从各轨音频实测起始偏移，与 project.json 的声明值对比，输出 JSON。
            误差超过 \(AudioMeasurement.syncToleranceUs) 微秒时退出码为 1。
            """
        case .measureCuts:
            return """
            用法：focuscut-cli measure-cuts --project <工程包目录>

            选项：
              --project <目录>  必填。.focuscut 工程包根目录

            测量 timeline.json 里每个切点两侧 \(AudioMeasurement.cutWindowUs) 微秒窗口内的
            峰值跳变，输出 JSON。任一切点超过 \(AudioMeasurement.cutJumpLimitDb) dB 时退出码为 1。
            """
        case .transcribe:
            return """
            用法：focuscut-cli transcribe --project <工程包目录> [--engine auto|apple|whisper|silence] [--language zh-CN]

            选项：
              --project <目录>  必填。.focuscut 工程包根目录
              --engine <引擎>   可选。auto（默认）/ apple / whisper / silence
              --language <语言> 可选。默认 zh-CN

            对 media/mic.wav 提取字级时间戳与静音段，原子写入 data/transcript.json 并输出 JSON 摘要。
            """
        case .roughCut:
            return """
            用法：focuscut-cli rough-cut --project <工程包目录> [--offline] [--model <名>] [--endpoint <URL>]

            选项：
              --project <目录>  必填。.focuscut 工程包根目录
              --offline         可选。纯本地一键去静音，不上传文稿、不请求网络
              --model <名>      可选。云端模型名（默认 gpt-4o-mini）
              --endpoint <URL>  可选。OpenAI 兼容接口地址
              --account <名>    可选。系统钥匙串中的账户标识（默认 default）

            生成通过 EDLValidator 校验的 timeline.json（保留 history 快照），输出 JSON 摘要。
            """
        case .export:
            return """
            用法：focuscut-cli export --project <工程包目录> [--format mp4|gif|fcpxml] [--preset 1080p|4k] [--out <路径>] [--measure]

            选项：
              --project <目录>  必填。.focuscut 工程包根目录
              --format <格式>   可选。mp4（默认）/ gif / fcpxml
              --preset <规格>   可选。1080p（默认 60fps）/ 4k（60fps），仅 mp4 生效
              --out <路径>      可选。输出文件路径（默认写入工程包 derived/ 目录）
              --measure         可选。输出导出耗时、字节数与帧率测量 JSON
            """
        }
    }
}

/// 输出工具。
enum Output {

    /// 把对象编码成缩进 JSON 打印到标准输出。
    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    }

    /// 打印状态摘要到标准错误（不污染 stdout 的 JSON 输出）。
    static func printStatus(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// 打印错误到标准错误。
    static func printError(_ message: String) {
        FileHandle.standardError.write(Data(("错误：" + message + "\n").utf8))
    }
}
