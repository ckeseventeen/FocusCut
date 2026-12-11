import Foundation
import FocusCutCore

/// focuscut-cli：AI 自验证的主要通道（spec.md §7.4）。
///
/// 退出码约定：
/// - 0：成功
/// - 1：业务失败（校验不通过、测量超差）
/// - 2：参数错误（未知子命令 / 选项）
/// - 3：子命令尚未实现

func printRootHelp() {
    print("focuscut-cli — FocusCut 命令行入口（schemaVersion \(AppConstants.schemaVersion)）")
    print("")
    print("用法：focuscut-cli <子命令> [选项]")
    print("")
    print("子命令：")
    let width = Subcommand.allCases.map(\.rawValue.count).max() ?? 0
    for command in Subcommand.allCases {
        let padded = command.rawValue.padding(toLength: width, withPad: " ", startingAt: 0)
        let status = command.isImplemented ? "" : "（尚未实现）"
        print("  \(padded)  \(command.summary)\(status)")
    }
    print("")
    print("通用选项：")
    print("  -h, --help  打印帮助；加在子命令后面可看该子命令的参数")
    print("")
    print("示例：")
    print("  focuscut-cli make-sample --out /tmp/fc-sample")
    print("  focuscut-cli inspect --project /tmp/fc-sample")
    print("  focuscut-cli validate --project /tmp/fc-sample")
    print("  focuscut-cli measure-sync --project /tmp/fc-sample")
    print("  focuscut-cli measure-cuts --project /tmp/fc-sample")
}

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

guard command.isImplemented else {
    Output.printError(CLIError.notImplemented(command: command.rawValue, ownerTask: command.ownerTask).description)
    exit(3)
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
    case .transcribe, .roughCut, .export:
        // 上面已通过 isImplemented 拦截，这里不会到。
        Output.printError(CLIError.notImplemented(command: command.rawValue, ownerTask: command.ownerTask).description)
        exit(3)
    }
    exit(code)
} catch let error as CLIError {
    Output.printError(error.description)
    exit(2)
} catch {
    Output.printError(String(describing: error))
    exit(1)
}
