import Foundation
import FocusCutCore

/// 子命令定义（spec.md §7.4 + Oil Studio BYOA Agent 协议扩展）。
enum Subcommand: String, CaseIterable {
    case inspect
    case validate
    case measureSync = "measure-sync"
    case measureCuts = "measure-cuts"
    case transcribe
    case roughCut = "rough-cut"
    case export
    case makeSample = "make-sample"
    case context
    case plan
    case audit
    case subtitles
    case chapters
    case idle
    case frame
    case storyboard
    case cutPreview = "cut-preview"
    case declareClick = "declare-click"
    case scanPii = "scan-pii"
    case autoDemo = "auto-demo"
    case demoSession = "demo-session"
    case callout

    var summary: String {
        switch self {
        case .inspect: return "打印工程包结构、状态、轨道清单"
        case .validate: return "校验 timeline.json，输出结构化错误"
        case .measureSync: return "测量各轨时间偏移，输出 JSON"
        case .measureCuts: return "测量切点处音频峰值跳变，输出 JSON"
        case .transcribe: return "对 mic.wav 跑转写，写 transcript.json"
        case .roughCut: return "调用 LLM 或离线去静音生成粗剪 EDL"
        case .export: return "导出成片（mp4 / wav / gif / fcpxml / srt）"
        case .makeSample: return "生成合成样本工程包（已知正确答案）"
        case .context: return "导出带双指纹的只读工程上下文 JSON"
        case .plan: return "校验或提交带双指纹护栏的 Agent 剪辑提案"
        case .audit: return "只读工程体检（媒体/EDL/爆音/缩放/打码）"
        case .subtitles: return "生成并诊断成片字幕（支持导出 .srt）"
        case .chapters: return "自动生成视频章节与 YouTube 时间戳"
        case .idle: return "检测或裁剪无操作长空档"
        case .frame: return "导出指定时刻画面帧（可选去缩放与 OCR）"
        case .storyboard: return "导出 1600px 音画审片长图 PNG"
        case .cutPreview: return "导出切点前后接缝试听 WAV"
        case .declareClick: return "向 mouse_events.jsonl 追加申报式点击/打点"
        case .scanPii: return "采样源画面 OCR 自动扫描邮箱/IP/密钥并生成打码提案"
        case .autoDemo: return "按操作脚本自动操控电脑/网页舞台录屏、配音、挂数字人小窗并剪辑"
        case .demoSession: return "供 AI Computer Use 实时调用的平滑桌面操控与数字人挂轨原语"
        case .callout: return "向 data/callouts.json 新增/列出/清空同步 UI 高亮标注框"
        }
    }

    var isImplemented: Bool { true }

    /// 该子命令接受的值选项。
    var valueOptions: Set<String> {
        switch self {
        case .makeSample: return ["out"]
        case .inspect, .validate, .measureSync, .measureCuts, .audit:
            return ["project"]
        case .transcribe:
            return ["project", "engine", "language"]
        case .roughCut:
            return ["project", "model", "endpoint", "account"]
        case .export:
            return ["project", "format", "preset", "out"]
        case .context:
            return ["project", "out"]
        case .plan:
            return ["project", "file"]
        case .subtitles:
            return ["project", "out"]
        case .chapters:
            return ["project", "format", "out"]
        case .idle:
            return ["project", "threshold-ms", "keep-ms"]
        case .frame:
            return ["project", "source-ms", "output-ms", "out"]
        case .storyboard:
            return ["project", "from-ms", "to-ms", "every-ms", "out"]
        case .cutPreview:
            return ["project", "cut-index", "out"]
        case .declareClick:
            return ["project", "t-ms", "x", "y", "type", "key-combo"]
        case .scanPii:
            return ["project", "from-ms", "to-ms", "every-ms", "style", "out"]
        case .autoDemo:
            return ["script", "out", "avatar", "avatar-cmd", "voice", "tts-cmd", "stage-script", "export-mp4", "export-srt"]
        case .demoSession:
            return ["action", "project", "ocr", "x", "y", "text", "keys", "delta-y", "avatar", "avatar-cmd", "shape", "corner"]
        case .callout:
            return ["project", "from-ms", "to-ms", "x", "y", "w", "h", "text", "color", "style"]
        }
    }

    /// 该子命令接受的开关。
    var flagOptions: Set<String> {
        switch self {
        case .roughCut: return ["offline", "fillers"]
        case .export: return ["measure"]
        case .plan: return ["validate", "submit", "apply", "apply-all"]
        case .subtitles: return ["clean", "srt"]
        case .idle: return ["apply"]
        case .frame: return ["zoom-none", "ocr"]
        case .declareClick: return ["recluster"]
        case .autoDemo: return ["dry-run"]
        case .callout: return ["list", "clear"]
        default: return []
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
