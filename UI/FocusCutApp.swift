import SwiftUI

/// FocusCut App 入口。
///
/// T-01 阶段只有最小骨架：验证 App target 能编译、签名与 Info.plist 配置正确。
/// 菜单栏录制器与剪辑台由 W4 的界面任务卡落地（见 docs/ui.md）。
///
/// 注意：App target 直接编译 `FocusCutCore/` 的源码（见 project.yml 顶部说明），
/// 所以这里不需要 `import FocusCutCore`，常量直接可见。
@main
struct FocusCutApp: App {
    var body: some Scene {
        WindowGroup("FocusCut") {
            PlaceholderView()
        }
    }
}

private struct PlaceholderView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("FocusCut")
                .font(.largeTitle.weight(.semibold))
            Text("工程骨架已就绪（schemaVersion \(AppConstants.schemaVersion)）")
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 420, minHeight: 260)
    }
}
