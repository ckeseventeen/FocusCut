import SwiftUI
import AppKit

/// 权限就地提示（ui.md §3「未授权」）。
///
/// 只在用到该功能的地方提示一句并给跳转按钮，不在首屏挂全局警告条（D10）。
struct PermissionNoticeView: View {

    let kind: PermissionKind

    var body: some View {
        InlineNotice(
            kind: .warning,
            message: "\(kind.deniedHint)。\(kind.alternative)。",
            actionTitle: "打开系统设置",
            action: { SystemSettingsOpener.open() }
        )
    }
}

/// 打开系统设置。
///
/// 骨架阶段只打开 App 本体；跳到具体权限面板是 W4 的 T-26 的事。
enum SystemSettingsOpener {

    static func open() {
        let url = URL(fileURLWithPath: "/System/Applications/System Settings.app")
        NSWorkspace.shared.open(url)
    }
}
