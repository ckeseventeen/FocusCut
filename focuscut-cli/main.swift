import Foundation
import FocusCutCore

/// focuscut-cli：AI 自验证的主要通道（spec.md §7.4）。
///
/// T-01 阶段只实现 `--help` 与子命令分发骨架，各子命令的具体逻辑由后续任务卡落地。
/// 一律用 `exit(1)` 表示失败，方便脚本判断。

/// 子命令清单。名称与顺序必须与 spec.md §7.4 一致，`--help` 的输出会被 verify.sh 校验。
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
        case .makeSample: return "T-04"
        case .inspect, .validate, .measureSync, .measureCuts: return "T-04"
        case .transcribe, .roughCut: return "W3"
        case .export: return "W3"
        }
    }
}

func printHelp() {
    print("focuscut-cli — FocusCut 命令行入口（schemaVersion \(AppConstants.schemaVersion)）")
    print("")
    print("用法：focuscut-cli <子命令> [选项]")
    print("")
    print("子命令：")
    let width = Subcommand.allCases.map(\.rawValue.count).max() ?? 0
    for cmd in Subcommand.allCases {
        let padded = cmd.rawValue.padding(toLength: width, withPad: " ", startingAt: 0)
        print("  \(padded)  \(cmd.summary)")
    }
    print("")
    print("通用选项：")
    print("  -h, --help  打印本帮助")
    print("")
    print("示例：")
    print("  focuscut-cli make-sample --out /tmp/fc-sample")
    print("  focuscut-cli validate --project /tmp/fc-sample")
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("错误：" + message + "\n").utf8))
    exit(code)
}

let arguments = Array(CommandLine.arguments.dropFirst())

guard let first = arguments.first else {
    printHelp()
    exit(0)
}

switch first {
case "-h", "--help", "help":
    printHelp()
    exit(0)
default:
    guard let command = Subcommand(rawValue: first) else {
        fail("未知子命令 '\(first)'。运行 focuscut-cli --help 查看可用子命令。", code: 2)
    }
    // T-01 只搭骨架：分发已通，具体逻辑由对应任务卡实现。
    fail("子命令 '\(command.rawValue)' 尚未实现（由 \(command.ownerTask) 落地）。", code: 3)
}
