import Foundation
import FocusCutCore

/// focuscut-cli：AI 自验证的主要通道（spec.md §7.4）。
///
/// 退出码约定：
/// - 0：成功
/// - 1：业务失败（校验不通过、测量超差、缺少 Key）
/// - 2：参数错误（未知子命令 / 选项）
@main
struct FocusCutCLI {

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())

        guard let first = arguments.first else {
            printRootHelp()
            exit(0)
        }

        if first == "-h" || first == "--help" || first == "help" {
            printRootHelp()
            exit(0)
        }

        guard let command = Subcommand(rawValue: first) else {
            Output.printError(CLIError.unknownCommand(first).description)
            exit(2)
        }

        let rest = Array(arguments.dropFirst())

        if rest.contains("-h") || rest.contains("--help") {
            print(command.usage)
            exit(0)
        }

        do {
            let options = try CLIOptions.parse(
                rest,
                valueOptions: command.valueOptions,
                flagOptions: command.flagOptions
            )

            guard options.positional.isEmpty else {
                Output.printError(CLIError.tooManyArguments(options.positional.joined(separator: " ")).description)
                exit(2)
            }

            let code: Int32
            switch command {
            case .makeSample: code = try Commands.makeSample(options)
            case .inspect: code = try Commands.inspect(options)
            case .validate: code = try Commands.validate(options)
            case .measureSync: code = try Commands.measureSync(options)
            case .measureCuts: code = try Commands.measureCuts(options)
            case .transcribe: code = try await Commands.transcribe(options)
            case .roughCut: code = try await Commands.roughCut(options)
            case .export: code = try await Commands.export(options)
            case .context: code = try Commands.context(options)
            case .plan: code = try Commands.plan(options)
            case .audit: code = try Commands.audit(options)
            case .subtitles: code = try Commands.subtitles(options)
            case .chapters: code = try Commands.chapters(options)
            case .idle: code = try Commands.idle(options)
            case .frame: code = try await Commands.frame(options)
            case .storyboard: code = try await Commands.storyboard(options)
            case .cutPreview: code = try Commands.cutPreview(options)
            case .declareClick: code = try Commands.declareClick(options)
            case .scanPii: code = try await Commands.scanPii(options)
            case .autoDemo: code = try await Commands.autoDemo(options)
            case .demoSession: code = try await Commands.demoSession(options)
            case .callout: code = try Commands.callout(options)
            }
            exit(code)
        } catch let error as CLIError {
            Output.printError(error.description)
            exit(2)
        } catch {
            Output.printError(String(describing: error))
            exit(1)
        }
    }

    private static func printRootHelp() {
        print("focuscut-cli — FocusCut 命令行入口（schemaVersion \(AppConstants.schemaVersion)）")
        print("")
        print("用法：focuscut-cli <子命令> [选项]")
        print("")
        print("子命令：")
        let width = Subcommand.allCases.map(\.rawValue.count).max() ?? 0
        for command in Subcommand.allCases {
            let padded = command.rawValue.padding(toLength: width, withPad: " ", startingAt: 0)
            print("  \(padded)  \(command.summary)")
        }
        print("")
        print("通用选项：")
        print("  -h, --help  打印帮助；加在子命令后面可看该子命令的参数")
        print("")
        print("示例：")
        print("  focuscut-cli make-sample --out /tmp/fc-sample")
        print("  focuscut-cli transcribe --project /tmp/fc-sample --engine silence")
        print("  focuscut-cli rough-cut --project /tmp/fc-sample --offline")
        print("  focuscut-cli export --project /tmp/fc-sample --format mp4 --preset 1080p --measure")
    }
}
