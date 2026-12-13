import SwiftUI
import AppKit

/// 权限就地提示（ui.md §3「未授权」+ D10）。
///
/// 未决定态优先给出「立即请求授权」触发系统原生授权框；已拒绝时给出「打开系统设置」与「重新检测」。
struct PermissionNoticeView: View {

    let kind: PermissionKind
    var status: PermissionStatus = .denied
    var onRequest: (() -> Void)? = nil
    var onRefresh: (() -> Void)? = nil

    var body: some View {
        if status == .notDetermined, let onRequest {
            InlineNotice(
                kind: .info,
                message: "首次使用\(kind.title)需要系统授权",
                actionTitle: "立即请求授权",
                action: onRequest,
                secondaryActionTitle: onRefresh != nil ? "重新检测" : nil,
                secondaryAction: onRefresh
            )
        } else {
            InlineNotice(
                kind: .warning,
                message: "\(kind.deniedHint)。\(kind.alternative)。",
                actionTitle: "打开系统设置",
                action: { SystemSettingsOpener.open(kind: kind) },
                secondaryActionTitle: onRefresh != nil ? "重新检测" : nil,
                secondaryAction: onRefresh
            )
        }
    }
}

/// 打开系统设置并尽量直达对应权限隐私面板（D10）。
enum SystemSettingsOpener {

    static func open(kind: PermissionKind? = nil) {
        if let kind {
            let anchor: String = switch kind {
            case .screenRecording: "Privacy_ScreenCapture"
            case .camera: "Privacy_Camera"
            case .microphone: "Privacy_Microphone"
            case .accessibility: "Privacy_Accessibility"
            }
            if let deepURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
               NSWorkspace.shared.open(deepURL) {
                return
            }
        }
        let fallback = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(fallback)
    }
}
