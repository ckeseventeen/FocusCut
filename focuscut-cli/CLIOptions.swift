import Foundation

/// 命令行参数解析。
///
/// 手写而不是引入 swift-argument-parser：CLI 只有「子命令 + 少量选项」这一种形状，
/// 引入依赖会多一层解析规则和版本约束，收益不大。
struct CLIOptions {

    /// 位置参数（子命令名之后的裸参数）。
    let positional: [String]

    /// 选项表，键不含前导 `--`。
    let options: [String: String]

    /// 开关集合，键不含前导 `--`。
    let flags: Set<String>

    /// 是否请求帮助。
    let wantsHelp: Bool

    /// 取一个必填选项。
    func require(_ name: String) throws -> String {
        guard let value = options[name], !value.isEmpty else {
            throw CLIError.missingOption(name)
        }
        return value
    }

    /// 取一个可选选项。
    func optional(_ name: String) -> String? {
        options[name]
    }

    /// 是否有某个开关。
    func has(_ name: String) -> Bool {
        flags.contains(name)
    }

    /// 解析参数数组（不含进程名）。
    ///
    /// 规则：`--name value`、`--name=value`、`--flag`、`-h` / `--help`。
    /// 不认识的开关一律报错，不静默忽略——静默忽略会让「我以为加了参数」变成「其实没生效」。
    static func parse(
        _ arguments: [String],
        valueOptions: Set<String>,
        flagOptions: Set<String>
    ) throws -> CLIOptions {
        var positional: [String] = []
        var options: [String: String] = [:]
        var flags: Set<String> = []
        var wantsHelp = false

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            index += 1

            if argument == "-h" || argument == "--help" {
                wantsHelp = true
                continue
            }

            guard argument.hasPrefix("--") else {
                positional.append(argument)
                continue
            }

            let body = String(argument.dropFirst(2))
            let name: String
            var inlineValue: String?

            if let equals = body.firstIndex(of: "=") {
                name = String(body[body.startIndex..<equals])
                inlineValue = String(body[body.index(after: equals)...])
            } else {
                name = body
            }

            if flagOptions.contains(name) {
                guard inlineValue == nil else {
                    throw CLIError.unexpectedValue(option: name)
                }
                flags.insert(name)
                continue
            }

            guard valueOptions.contains(name) else {
                throw CLIError.unknownOption(name)
            }

            if let inlineValue {
                options[name] = inlineValue
            } else {
                guard index < arguments.count else {
                    throw CLIError.missingValue(option: name)
                }
                options[name] = arguments[index]
                index += 1
            }
        }

        return CLIOptions(
            positional: positional,
            options: options,
            flags: flags,
            wantsHelp: wantsHelp
        )
    }
}

/// 命令行解析错误。
enum CLIError: Error, CustomStringConvertible {
    case unknownCommand(String)
    case unknownOption(String)
    case missingOption(String)
    case missingValue(option: String)
    case unexpectedValue(option: String)
    case tooManyArguments(String)
    case notImplemented(command: String, ownerTask: String)

    var description: String {
        switch self {
        case .unknownCommand(let name):
            return "未知子命令 '\(name)'。运行 focuscut-cli --help 查看可用子命令。"
        case .unknownOption(let name):
            return "未知选项 '--\(name)'。运行 focuscut-cli <子命令> --help 查看可用选项。"
        case .missingOption(let name):
            return "缺少必填选项 '--\(name)'。"
        case .missingValue(let option):
            return "选项 '--\(option)' 需要一个值。"
        case .unexpectedValue(let option):
            return "选项 '--\(option)' 是开关，不能带值。"
        case .tooManyArguments(let list):
            return "多余的参数：\(list)"
        case .notImplemented(let command, let ownerTask):
            return "子命令 '\(command)' 尚未实现（由 \(ownerTask) 落地）。"
        }
    }
}
