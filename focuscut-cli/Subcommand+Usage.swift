import Foundation
import FocusCutCore

extension Subcommand {

    /// 参数说明，用于 `--help`。
    var usage: String {
        switch self {
        case .makeSample:
            return "用法：focuscut-cli make-sample --out <目录>\n生成含 4 条轨道与 expected.json 的合成工程包。"
        case .inspect:
            return "用法：focuscut-cli inspect --project <工程包目录>\n输出工程包结构、状态、画布、样式与轨道。"
        case .validate:
            return "用法：focuscut-cli validate --project <工程包目录>\n校验 data/timeline.json 并输出结构化错误 JSON。"
        case .measureSync:
            return "用法：focuscut-cli measure-sync --project <工程包目录>\n实测各轨起始偏移，容差 \(AudioMeasurement.syncToleranceUs) 微秒。"
        case .measureCuts:
            return "用法：focuscut-cli measure-cuts --project <工程包目录>\n测量切点峰值跳变，上限 \(AudioMeasurement.cutJumpLimitDb) dB。"
        case .transcribe:
            return "用法：focuscut-cli transcribe --project <工程包目录> [--engine auto|apple|whisper|silence] [--language zh-CN]"
        case .roughCut:
            return "用法：focuscut-cli rough-cut --project <工程包目录> [--offline] [--fillers] [--model <名>] [--endpoint <URL>] [--account <名>]"
        case .export:
            return "用法：focuscut-cli export --project <工程包目录> [--format mp4|wav|gif|fcpxml|srt] [--preset 1080p|4k|3x4] [--out <路径>] [--measure]"
        case .context:
            return "用法：focuscut-cli context --project <工程包目录> [--out <文件.json>]\n输出带双指纹的完整只读工程上下文 JSON。"
        case .plan:
            return """
            用法：focuscut-cli plan --project <工程包目录> --file <提案.json> [--validate | --submit] [--apply] [--apply-all]

            退出码：0=成功，1=校验失败，2=参数错误，4=双指纹不匹配（工程已变化）。
            """
        case .audit:
            return "用法：focuscut-cli audit --project <工程包目录>\n只读体检媒体、EDL、切点爆音、缩放节奏、打码与口头禅/空档残留。"
        case .subtitles:
            return "用法：focuscut-cli subtitles --project <工程包目录> [--clean] [--srt] [--out <路径>]\n输出字幕 JSON 或标准 .srt。"
        case .chapters:
            return "用法：focuscut-cli chapters --project <工程包目录> [--format json|youtube] [--out <路径>]"
        case .idle:
            return "用法：focuscut-cli idle --project <工程包目录> [--threshold-ms 1500] [--keep-ms 400] [--apply]"
        case .frame:
            return "用法：focuscut-cli frame --project <工程包目录> [--source-ms <ms> | --output-ms <ms>] [--zoom-none] [--ocr] [--out <png>]"
        case .storyboard:
            return "用法：focuscut-cli storyboard --project <工程包目录> [--from-ms 0] [--to-ms 20000] [--every-ms 3000] [--out <png>]"
        case .cutPreview:
            return "用法：focuscut-cli cut-preview --project <工程包目录> --cut-index <0..N> [--out <wav>]"
        case .declareClick:
            return "用法：focuscut-cli declare-click --project <工程包目录> --t-ms <ms> --x <0..1> --y <0..1> [--type left_down|move|left_up|key_down|zoom_bookmark] [--key-combo ⌘K] [--recluster]"
        case .scanPii:
            return "用法：focuscut-cli scan-pii --project <工程包目录> [--from-ms 0] [--to-ms <ms>] [--every-ms 5000] [--style mosaic|blur|solid] [--out <提案.json>]\n按源画面 OCR 自动扫描邮箱、IPv4、API Key、手机号与 UUID，可选写出可直接交给 plan --validate 的双指纹打码提案。"
        case .autoDemo:
            return "用法：focuscut-cli auto-demo --script <demo.json> [--out <工程.focuscut>] [--avatar <数字人.mp4> | --avatar-cmd <命令模板>] [--voice <音色>] [--tts-cmd <TTS命令模板>] [--export-mp4 <成片.mp4>] [--export-srt <字幕.srt>] [--dry-run]\n按声明式脚本自动完成分步配音合成、60fps 演示录屏、可选数字人小窗合轨与自动剪辑。"
        case .demoSession:
            return "用法：focuscut-cli demo-session --action locate-ocr|move-click|type|hotkey|scroll|attach-avatar [选项]\n供 AI Computer Use 实时调用的平滑桌面操控原语，及为已有工程挂载数字人小窗。"
        case .callout:
            return "用法：focuscut-cli callout --project <工程包目录> [--list | --clear | --from-ms <ms> --to-ms <ms> --x <0..1> --y <0..1> --w <0..1> --h <0..1> [--text <说明>] [--color #38BDF8] [--style highlight_box|badge]]"
        }
    }
}
